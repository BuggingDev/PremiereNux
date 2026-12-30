#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Refresh PremiereNux scripts and playback helpers from the local checkout."""
import argparse
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from playback import install as playback


def validate(path, root):
    if path.resolve() != path or not path.is_relative_to(root) or (path.exists() and not path.is_file()):
        raise ValueError(f"expected a regular file under {root}: {path}")


def scripts(home):
    for path in sorted((ROOT / "scripts").iterdir()):
        if path.suffix not in (".py", ".sh"):
            continue
        validate(path, ROOT)
        data = path.read_bytes()
        if path.suffix == ".py":
            compile(data, str(path), "exec")
        else:
            subprocess.run(["bash", "-n", path], check=True)
        yield home / "scripts" / path.name, data, 0o755


# The shipped PremiereNux builds before the timeline, text and font updates. Leave stock
# Wine, custom builds and runners outside this installation untouched.
PREVIOUS_GDIPLUS = {
    "2a6da8e583fcdff03a921179ebfd186f37c0534f9a8a0ee850a970affcd3f646",
    "9c151beebe7c22b7ded24b06adadb9420dc29127fd41ce80e506eef6228160ad",
    "d2caae72f124bffc808d49f6beef08edbc69d3950db6553b3b7e5f33813f9efc",
}
STOCK_MLANG = "2c75b2b16ad3dc08604e6305bdacabaa3483a4ebaa13c3869a57d7731a261607"


def pinned(name, variable):
    source = ROOT / "wine-speed" / name
    validate(source, ROOT)
    data = source.read_bytes()
    if f"{variable}={sha256(data).hexdigest()}" not in (ROOT / "install.sh").read_text().splitlines():
        raise ValueError(f"{name} does not match the pin in install.sh")
    return data


def digest(path):
    if not path.is_file() or path.resolve() != path:
        return None
    return sha256(path.read_bytes()).hexdigest()


def drawing_library(home):
    runner = home / "runner"
    if Path(os.environ.get("WINE_BIN_DIR", "")).absolute() != runner / "bin":
        return
    folder = runner / "lib/wine/x86_64-windows"
    path = folder / "gdiplus.dll"
    known = digest(path)
    if known is None:
        return
    data = pinned("gdiplus.dll", "GDIPLUS_SHA")
    if known in PREVIOUS_GDIPLUS:
        yield path, data, stat.S_IMODE(path.stat().st_mode)
    elif known != sha256(data).hexdigest():
        return
    # This runner has our GDI+ build, so it takes the font mapping build too.
    # Keep the runner's own file where install.sh --stock-wine looks for it.
    path = folder / "mlang.dll"
    if digest(path) == STOCK_MLANG:
        mode = stat.S_IMODE(path.stat().st_mode)
        yield home / "backups/runner-stock/mlang.dll", path.read_bytes(), mode
        yield path, pinned("mlang.dll", "MLANG_SHA"), mode


def helpers(home, prefix, temp):
    for folder, name in (("latency", "premierenux-latency"), ("x11-drop", "premierenux_drop.so"),
                         ("frame-buffers", "premierenux_frames.so"), ("vk-present", "premierenux_present.so"),
                         ("opencl", "premierenux_opencl.so")):
        out = temp / name
        subprocess.run(["bash", ROOT / folder / "build.sh", out], stdout=subprocess.DEVNULL, check=True)
        yield home / "lib" / name, out.read_bytes(), 0o755
    subprocess.run(["bash", ROOT / "launch/build.sh", temp], check=True)
    for name in ("premierenux-prepare", "premierenux-audio", "premierenux-fonts", "premierenux-import", "premierenux-probe"):
        if (temp / name).is_file():
            yield home / "lib" / name, (temp / name).read_bytes(), 0o755
    if shutil.which("pkg-config") and not subprocess.run(["pkg-config", "--exists", "xcb"]).returncode:
        panel = temp / "premierenux-panels"
        subprocess.run(["bash", ROOT / "x11-panels/build.sh", panel], check=True)
        yield home / "lib" / panel.name, panel.read_bytes(), 0o755
    else:
        print("Skipping the native popup helper build (requires pkg-config and libxcb headers).")
    manifest = "premierenux_present.json"
    layer = json.loads((temp / manifest).read_bytes())
    layer["layer"]["library_path"] = str(home / "lib/premierenux_present.so")
    yield home / "share/vulkan/implicit_layer.d" / manifest, (json.dumps(layer, indent=4) + "\n").encode(), 0o644

    yield from drawing_library(home)
    yield from playback_files(prefix, temp)


def playback_files(prefix, temp):
    # Refresh only our own installed Winelib decoder and our own earlier NukeAV
    # build. Never patch a stock plug-in on update.
    receipt = prefix / "premierenux-playback/NukeAV-5.1.4.sha256"
    if not receipt.exists():
        return
    module = prefix / "drive_c/windows/system32/prnux-video.dll"
    plugin = prefix / playback.PLUGIN
    for path in (receipt, module, plugin):
        validate(path, prefix)
    built = sha256(plugin.read_bytes()).hexdigest()
    if built in playback.PREVIOUS:
        original = receipt.with_suffix(".original")
        validate(original, prefix)
        yield plugin, bytes(playback.build_image(original.read_bytes(), temp)), stat.S_IMODE(plugin.stat().st_mode)
    elif built != playback.NATIVE:
        raise ValueError("NukeAV has changed. Check playback/README.md before rebuilding the decoder.")
    if sha256(module.read_bytes()).hexdigest() != receipt.read_text().strip():
        raise ValueError("the installed decoder differs from its receipt")
    binary = playback.build_module(Path(os.environ["WINE_BIN_DIR"]).absolute() / "winegcc", temp)
    yield module, binary, 0o755
    yield receipt, sha256(binary).hexdigest().encode(), 0o600


def apply(changes):
    # Keep the previous inodes on the same filesystem until every replacement
    # succeeds. Restoring by rename also works if the disk fills up.
    backups = []
    retained = set()
    try:
        for path, data, mode in changes:
            path.parent.mkdir(parents=True, exist_ok=True)
            backup = None
            if path.exists():
                backup = Path(tempfile.mkdtemp(dir=path.parent)) / "old"
                try:
                    os.link(path, backup)
                except BaseException:
                    backup.parent.rmdir()
                    raise
            backups.append((path, backup))
            playback.replace(path, data, mode)
    except BaseException:
        for path, backup in reversed(backups):
            try:
                if backup is None:
                    path.unlink(missing_ok=True)
                else:
                    os.replace(backup, path)
            except OSError as error:
                print(f"Could not roll back {path}: {error}", file=sys.stderr)
                if backup:
                    retained.add(backup)
                    print(f"Original retained at {backup}", file=sys.stderr)
        raise
    finally:
        for _, backup in backups:
            if backup and backup not in retained:
                backup.unlink(missing_ok=True)
                backup.parent.rmdir()


def update(home, prefix, args):
    changes = []
    with tempfile.TemporaryDirectory() as folder:
        files = list(scripts(home))
        # Refresh the timestamp even if a change in a source file left
        # the compiled defaults identical (including after --scripts-only).
        inputs = {
            "premierenux-prepare": ("dark_menu", "premiere_settings", "prepare_media", "premiere_extensions", "launch_prepare"),
            "premierenux-fonts": ("ui_fonts",),
            "premierenux-import": ("prepare_media",),
            "premierenux-probe": ("prepare_media",),
        }
        changed_scripts = set()
        if not args.scripts_only:
            files.extend(helpers(home, prefix, Path(folder)))
        for path, data, mode in files:
            validate(path, prefix if path.is_relative_to(prefix) else home)
            if path.is_file() and stat.S_IMODE(path.stat().st_mode) == mode and path.read_bytes() == data:
                if not any(name in changed_scripts or
                           (home / "scripts" / (name + ".py")).stat().st_mtime_ns > path.stat().st_mtime_ns
                           for name in inputs.get(path.name, ())):
                    continue
            if path.suffix == ".py":
                changed_scripts.add(path.stem)
            changes.append((path, data, mode))
            print(f"  {path}")
    if not changes:
        print("Already up to date.")
    elif args.dry_run:
        print(f"Would update {len(changes)} files.")
    else:
        apply(changes)
        print(f"Updated {len(changes)} files.")


def main():
    parser = argparse.ArgumentParser(prog="update.sh", description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="build and compare without installing")
    parser.add_argument("--scripts-only", action="store_true", help="skip native builds")
    args = parser.parse_args()
    home = Path(os.environ["PRNUX_HOME"]).resolve()
    prefix = Path(os.environ["WINEPREFIX"]).resolve()
    if (home == ROOT or not (home / "scripts/launch_premiere.sh").is_file()
            or not (prefix / "system.reg").is_file()):
        raise ValueError(f"no existing installation at {home} with prefix {prefix}. Run ./install.sh first.")
    if args.dry_run:
        update(home, prefix, args)
        return
    if os.geteuid() == 0:
        raise ValueError("run as the user who installed PremiereNux")
    with open(str(prefix) + ".plugins.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("close Premiere and wait for any plug-in installation to finish") from None
        update(home, prefix, args)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"update.sh: {error}")
