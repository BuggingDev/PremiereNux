#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Session-local compatibility for Animation Composer 2.2.3 and the Wine 11.17 runner."""
import fcntl
import hashlib
import os
from pathlib import Path, PureWindowsPath
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "scripts"))
import premiere_extensions as pe  # noqa: E402

PLUGIN = "com.misterhorse.animationcomposer.premiere.uxp"
AGENT = "UnifiedPluginInstallerAgent"
KERNEL = "70a3151117bea38b7d9eeab576811fab5bd15c4922e45cc6b5a82e81c78acf89"
BUNDLE = "9debe6cab378c3476638250c3a0a4442492ee976b6f4a41a449d03b50662cca9"
MAX_CCX = 512 << 20
# socket.cjs, its two folders, then the command. Descriptor 9 is the log.
SESSION = '''node "$1" "$2" "$3" >&9 2>&9 9>&- &
helper=$!
shift 3
"$@" 9>&-
rc=$?
kill "$helper" 2>/dev/null
wait "$helper" 2>/dev/null
exit "$rc"'''


def serve(px, args):
    """Handle the two operations used by the manager, restricted to its Premiere UXP plug-in."""
    action, param = args
    backups = px.root.parent / "plugin-backups"
    if action.lower() in ("/remove", "/uninstall") and param.lower() == PLUGIN:
        if not any(i["id"] == PLUGIN for i in pe.inventory(px, kinds=("UXP",))):
            return "Already absent"
        return pe.remove(px, PLUGIN, backups)
    path = PureWindowsPath(param)
    if action.lower() != "/install" or path.anchor.lower() != "c:\\" or path.suffix.lower() != ".ccx":
        raise ValueError("Expected an Animation Composer for Premiere CCX")
    source = px.drive.joinpath(*path.parts[1:])
    root = px.temp / "mrhorsePM/I"
    if (root.resolve() != root or ".." in path.parts or source.resolve(strict=True) != source
            or root not in source.parents or not source.is_file() or source.stat().st_size > MAX_CCX):
        raise ValueError("Expected a package in the Product Manager installer folder")
    # Validate and install the same snapshot even if the manager replaces its download.
    with tempfile.TemporaryDirectory(dir=px.root.parent) as stage:
        package = Path(stage) / "composer.ccx"
        shutil.copyfile(source, package)
        with zipfile.ZipFile(package) as z:
            manifests = [m for m in z.infolist() if m.filename.lower() == "manifest.json"]
            if len(manifests) != 1 or manifests[0].file_size > 1 << 20:
                raise ValueError("Missing, ambiguous or oversized CCX manifest")
            manifest = pe.uxp_manifest(data=z.read(manifests[0]))
        if manifest.get("id") != PLUGIN:
            raise ValueError("Unexpected UXP id")
        result = pe.install(px, package, backups)
    if not any(i["id"] == PLUGIN and i["version"] == manifest["version"] and i["loads"]
               for i in pe.inventory(px, kinds=("UXP",))):
        raise ValueError("Animation Composer did not register in Premiere")
    return result


def handle(px, path, log):
    if not re.fullmatch(r"[a-f0-9]{8}\.request", path.name) or path.is_symlink() or not path.is_file():
        return
    claim = path.with_suffix(".busy")
    try:
        path.rename(claim)
    except FileNotFoundError:
        return
    try:
        if claim.stat().st_size > 32768:
            raise ValueError("Request too long")
        result = serve(px, claim.read_text(encoding="utf-16-le").splitlines())
        reply = b"0"
    except Exception as err:
        result = str(err)
        reply = b"1" + result.encode("utf-8", "replace")[:3000]
    finally:
        claim.unlink()
    print(time.strftime("%Y-%m-%d %H:%M:%S"), result, file=log, flush=True)
    temp = path.with_suffix(".sending")
    with temp.open("xb") as stream:
        stream.write(reply)
    temp.replace(path.with_suffix(".reply"))


def session(px, mode, cmd):
    logs = Path(os.environ["PRNUX_LOG_DIR"])
    logs.mkdir(parents=True, exist_ok=True)
    with (logs / "composer.log").open("a") as log:
        if mode == "manager":
            channel = px.drive / "pn-composer-setup"
            with subprocess.Popen(cmd) as proc:
                while proc.poll() is None:
                    for request in channel.glob("*.request"):
                        handle(px, request, log)
                    time.sleep(0.15)
            return proc.returncode
        config = px.temp.parent / "MisterHorse/PremiereComposer2"
        # The shell waits for Premiere in place of this interpreter, which would stay in memory for the whole session.
        os.dup2(log.fileno(), 9)
        os.execvp("sh", ["sh", "-c", SESSION, "sh", HERE / "socket.cjs", px.drive / "pn-composer-io", config, *cmd])


def ordinary(path):
    return path.is_file() and path.resolve() == path


def manager_mounts(px):
    base = px.drive / "Program Files/Common Files/Adobe/Adobe Desktop Common/RemoteComponents/UPI" / AGENT
    if os.path.lexists(base / (AGENT + ".exe")):
        return []  # Leave a real Adobe installer in charge.
    if base.resolve() != base or (px.drive / "pn-composer-setup").is_symlink():
        raise ValueError("Refusing a linked installer directory")
    return ["--ro-bind", HERE / "agent", base, "--tmpfs", px.drive / "pn-composer-setup"]


def premiere_mounts(px, stream):
    stock = Path(os.environ["WINE_BIN_DIR"]).parent / "lib/wine/x86_64-windows/kernel32.dll"
    local = px.drive / "windows/system32/kernel32.dll"
    if not all(ordinary(p) and hashlib.sha256(p.read_bytes()).hexdigest() == KERNEL for p in (stock, local)):
        raise ValueError("Animation Composer needs the matching PremiereNux Wine 11.17 x86_64 runner")
    mounts = ["--ro-bind", HERE / "kernel32.dll", stock, "--ro-bind", HERE / "kernel32.dll", local]
    client = px.uxp[1].external / (PLUGIN + "_2.2.3") / "client/dist/uxp-shell.bundle.js"
    if not ordinary(client):
        return mounts
    bundle = client.read_bytes()
    if hashlib.sha256(bundle).hexdigest() != BUNDLE:
        print("Composer UXP client changed. Skipping the socket adapter.", file=sys.stderr)
        return mounts
    if not shutil.which("node") or (px.drive / "pn-composer-io").is_symlink():
        raise ValueError("Check the Node.js installation and Composer directory")
    stream.write((HERE / "socket.js").read_bytes() + b"\n" + bundle)
    stream.seek(0)
    return mounts + ["--tmpfs", px.drive / "pn-composer-io", "--ro-bind-data", str(stream.fileno()), client]


def launch(mode, cmd):
    px = pe.Prefix(Path(os.environ["WINEPREFIX"]).resolve(), os.environ.get("PP_DIR"))
    if mode.startswith("session-"):
        return session(px, mode[8:], cmd)
    if mode == "manager":
        mounts = manager_mounts(px)
        if not mounts:
            os.execvp(cmd[0], cmd)
        lock = open(os.getenv("PRNUX_PLUGIN_LOCK", str(px.root) + ".plugins.lock"), "a")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Close Premiere and other installers first") from None
        if Path("/usr/share/glvnd/egl_vendor.d/50_mesa.json").is_file():
            os.environ.update(LIBGL_ALWAYS_SOFTWARE="1", __GLX_VENDOR_LIBRARY_NAME="mesa",
                              __EGL_VENDOR_LIBRARY_FILENAMES="/usr/share/glvnd/egl_vendor.d/50_mesa.json")
    else:
        os.environ["PRNUX_COMPOSER_ACTIVE"] = "1"
        if not (px.media_core / "MisterHorse/PremiereComposer/MHPC_AeRenderHelper.aex").is_file():
            os.execvp(cmd[0], cmd)
    # Inherit the usual desktop filesystem access. Only the named paths change in this mount namespace.
    with tempfile.TemporaryFile() as stream:
        if mode == "premiere":
            mounts = premiere_mounts(px, stream)
        wrapped = ["bwrap", "--dev-bind", "/", "/", *mounts, "--"]
        if mode == "manager" or "--ro-bind-data" in mounts:
            wrapped += [sys.executable, "-I", HERE / "composer.py", "session-" + mode]
        if mode == "premiere":
            # Replace this interpreter. Wine must not inherit the launcher's plug-in lock: a wineserver that stays
            # would hold it after the session. The launcher takes its own lock again inside.
            for fd in map(int, os.listdir("/proc/self/fd")):
                if fd > 2:
                    try:
                        os.set_inheritable(fd, fd == stream.fileno())
                    except OSError:  # the descriptor of the listing itself
                        pass
            os.execvp(wrapped[0], wrapped + cmd)
        return subprocess.call(wrapped + cmd, pass_fds=(stream.fileno(),))


if __name__ == "__main__":
    try:
        sys.exit(launch(sys.argv[1], sys.argv[2:]))
    except (OSError, ValueError) as exc:
        sys.exit("Animation Composer: " + str(exc))
