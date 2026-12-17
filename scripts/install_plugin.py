#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install one MediaCore plug-in package in an offline copy of the configured prefix."""
import argparse
import ctypes
import fcntl
import getpass
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys
import tempfile
import time

MEDIA = Path("drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore")
MODULES = {".prm", ".aex"}
SETUPS = {".exe", ".msi"}
ARCHIVES = {".zip", ".rar", ".7z"}
ADOBE = re.compile(r"(?i)(?:^|[^a-z0-9])(adobe|ae|after[ ._-]*effects|premiere|ppro)(?![a-z])")
OTHER = re.compile(r"(?i)(?:^|[^a-z0-9])(avx|ofx|avid|photoshop|ps|vegas|resolve)(?![a-z])")


def choose(names, member=None):
    if member:
        if member not in names:
            raise ValueError("No such package in archive")
        return member
    setups = [n for n in names if Path(n).suffix.lower() in SETUPS and not OTHER.search(n)]
    preferred = [n for n in setups if ADOBE.search(n)]
    candidates = preferred or setups or [n for n in names if Path(n).suffix.lower() in MODULES]
    if len(candidates) != 1:
        raise ValueError("Select one installer with --member. Available files\n" + "\n".join(names[:20]))
    return candidates[0]


def password(gui):
    if gui:
        return dialog("--password", "--title=Archive password")
    return getpass.getpass("Archive password: ")


def dialog(*args):
    result = sp.run(["zenity", *args], text=True, stdout=sp.PIPE)
    if result.returncode:
        raise SystemExit(1)
    return result.stdout.rstrip("\n")


def confirm(name):
    dialog("--question", "--no-markup", "--title=Premiere • Install plug-in",
           "--text=Install " + name + "?\nOnly install software you trust.")
    if shutil.which("notify-send"):
        sp.run(["notify-send", "Premiere", "Installing plug-in…"])


def unpack(source, folder, args):
    if source.suffix.lower() not in ARCHIVES:
        if source.suffix.lower() not in MODULES | SETUPS:
            raise ValueError("Choose an EXE, MSI, PRM, AEX, ZIP, RAR or 7z file")
        if args.gui and not args.inspect:
            confirm(source.name)
        return source
    tool = shutil.which("7zz") or shutil.which("7z")
    if not tool:
        raise ValueError("Archive support requires 7-Zip (7zz or 7z)")
    secret = b""
    for attempt in range(2):
        listing = sp.run([tool, "l", "-slt", "-ba", "--", source], input=secret, capture_output=True)
        if not listing.returncode:
            break
        if attempt or b"password" not in (listing.stderr + listing.stdout).lower():
            raise ValueError("Cannot open archive. Check its format and password")
        secret = (password(args.gui) + "\n").encode()
    files = {}
    for item in listing.stdout.decode().split("\n\n"):
        attrs = dict(line.split(" = ", 1) for line in item.splitlines() if " = " in line)
        name = attrs.get("Path", "")
        if Path(name).suffix.lower() in SETUPS | MODULES and attrs.get("Folder") != "+":
            if name in files:
                raise ValueError("Duplicate archive entry")
            files[name] = attrs
    member = choose(list(files), args.member)
    info = files[member]
    if args.inspect:
        print(member)
        return None
    if args.gui:
        confirm(Path(member).name)
    if info.get("Encrypted") == "+" and not secret:
        secret = (password(args.gui) + "\n").encode()
    # Never recreate archive paths, links or auxiliary executables on disk.
    dest = folder / Path(member).name
    if int(info["Size"]) > shutil.disk_usage(folder).free:
        raise ValueError("Insufficient space for package")
    with dest.open("xb") as out:
        result = sp.run([tool, "x", "-so", "-spd", "--", source, member], input=secret,
                        stdout=out, stderr=sp.PIPE)
    if result.returncode or dest.stat().st_size != int(info["Size"]):
        raise ValueError("Extraction failed. Check archive integrity and password")
    return dest


def media_dir(prefix):
    root = prefix
    for part in MEDIA.parts:
        root /= part
        if root.is_symlink():
            raise ValueError("Refusing a linked MediaCore path")
    return root


def inventory(prefix):
    root = media_dir(prefix)
    result = {}
    for directory, _, files in os.walk(root):
        for name in files:
            path = Path(directory) / name
            if path.suffix.lower() in MODULES and not path.is_symlink() and path.is_file():
                st = path.stat()
                if st.st_size:
                    result[path.relative_to(root)] = (st.st_size, st.st_mtime_ns)
    return result


def run_setup(installer, stage, runner, interactive):
    with installer.open("rb") as f:
        inno = b"Inno Setup Setup Data" in f.read(4 * 1024 * 1024)
    msi = installer.suffix.lower() == ".msi"
    quiet = not interactive and (inno or msi)
    name = "setup.msi" if msi else "setup.exe"
    cmd = ["msiexec", "/i", name] if msi else [name]
    if quiet:
        cmd += ["/qn", "/norestart"] if msi else ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/SP-"]
    # Only the candidate prefix is writable outside the private filesystem.
    # No host home, other package files, session bus, or network interfaces.
    guest = str(Path.home())
    box = ["bwrap", "--unshare-all", "--new-session", "--die-with-parent", "--clearenv",
           "--ro-bind", "/usr", "/usr", "--ro-bind", "/etc", "/etc", "--ro-bind", "/sys", "/sys",
           "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp", "--tmpfs", "/run",
           "--dir", guest, "--bind", stage, "/prefix", "--ro-bind", runner, "/runner",
           "--ro-bind", installer, "/kit/" + name, "--chdir", "/kit",
           "--setenv", "HOME", guest, "--setenv", "USER", os.environ["USER"],
           "--setenv", "LANG", "en_US.UTF-8", "--setenv", "WINEPREFIX", "/prefix",
           "--setenv", "WINEDEBUG", "-all", "--setenv", "WINEDLLOVERRIDES", "winemenubuilder.exe=d",
           "--setenv", "PATH", "/runner/bin:/usr/bin:/bin"]
    for entry in ("bin", "lib", "lib64", "sbin"):
        path = Path("/") / entry
        if path.is_symlink():
            box += ["--symlink", os.readlink(path), path]
        elif path.is_dir():
            box += ["--ro-bind", path, path]
    if quiet:
        if not shutil.which("Xvfb"):
            raise ValueError("Install Xvfb or use --interactive")
        box += ["--dir", "/tmp/.X11-unix", "--dir", "/var/lib/xkb", "--setenv", "DISPLAY", ":79"]
    else:
        display = os.environ.get("DISPLAY", "")
        match = re.fullmatch(r":(\d+)(?:\.\d+)?", display)
        if not match:
            raise ValueError("Interactive setup needs a local X11 display")
        sock = "/tmp/.X11-unix/X" + match[1]
        box += ["--ro-bind", sock, sock, "--setenv", "DISPLAY", display]
        auth = Path(os.environ.get("XAUTHORITY", str(Path.home() / ".Xauthority")))
        if auth.is_file():
            box += ["--ro-bind", auth, "/run/auth", "--setenv", "XAUTHORITY", "/run/auth"]
    script = """
        if [ "$DISPLAY" = :79 ] && [ ! -S /tmp/.X11-unix/X79 ]; then
            Xvfb :79 -extension GLX -screen 0 1280x800x24 -nolisten tcp -displayfd 3 3>/tmp/ready &
            server=$!
            for i in {1..100}; do
                kill -0 "$server" || exit 1
                [ -s /tmp/ready ] && break
                sleep .05
            done
            [ -s /tmp/ready ] || exit 1
        fi
        wine "$@"
        timeout 60 wineserver -w
    """
    sp.run([*box, "/bin/bash", "-ec", script, "setup", *cmd], check=True, timeout=1800)


def exchange(src, dst):
    # Atomic exchange on the same filesystem. Even interruption leaves both copies intact.
    libc = ctypes.CDLL(None, use_errno=True)
    if not hasattr(libc, "renameat2"):
        raise ValueError("Atomic directory exchange is unavailable")
    if libc.renameat2(-100, os.fsencode(src), -100, os.fsencode(dst), 2):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def install(package, prefix, runner, interactive):
    with package.open("rb") as f:
        if package.suffix.lower() != ".msi" and f.read(2) != b"MZ":
            raise ValueError("Expected a Windows executable or plug-in")
    before = inventory(prefix)
    backups = prefix.parent / "plugin-backups"
    backups.mkdir(mode=0o700, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=backups))
    try:
        sp.run(["cp", "-a", "--reflink=auto", str(prefix) + "/.", stage], check=True)
        if package.suffix.lower() in MODULES:
            root = media_dir(stage)
            root.mkdir(parents=True, exist_ok=True)
            target = root / package.name
            if target.is_symlink():
                raise ValueError("Cannot replace a linked plug-in")
            shutil.copyfile(package, target)
        else:
            run_setup(package, stage, runner, interactive)
        after = inventory(stage)
        if before.keys() - after.keys():
            raise ValueError("Setup removed existing plug-ins. Original prefix retained")
        changed = sum(before.get(key) != value for key, value in after.items())
        if not changed:
            raise ValueError("No new or updated MediaCore plug-ins found. Original prefix retained")
    except BaseException:
        shutil.rmtree(stage)
        raise
    exchange(stage, prefix)
    return f"Installed or updated {changed} plug-in files. Backup\n{stage}"


def main(args):
    prefix = Path(os.environ["WINEPREFIX"]).absolute()
    runner = Path(os.environ["WINE_BIN_DIR"]).resolve().parent
    if args.restore and (args.source or args.inspect or args.gui):
        raise ValueError("Use --restore with a backup path alone")
    if args.gui and not shutil.which("zenity"):
        if shutil.which("notify-send"):
            sp.run(["notify-send", "Premiere", "Install Zenity to use the plug-in picker"])
        raise ValueError("GUI requires Zenity")
    if not args.source and args.gui:
        args.source = dialog("--file-selection", "--title=Premiere • Install plug-in",
                             "--file-filter=Packages | *.zip *.rar *.7z *.exe *.msi *.prm *.aex", "--file-filter=All | *")
    if not args.inspect and (prefix.is_symlink() or not (prefix / "system.reg").is_file()):
        raise ValueError("Select an existing PremiereNux prefix")
    lock_path = os.getenv("PRNUX_PLUGIN_LOCK", str(prefix) + ".plugins.lock")
    with open(lock_path if not args.inspect else os.devnull, "a") as lock:
        if not args.inspect:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError("Close Premiere and any running installer first") from None
        if args.restore:
            path = Path(args.restore).absolute()
            if (path.parent != prefix.parent / "plugin-backups" or path.is_symlink()
                    or not (path / "system.reg").is_file()):
                raise ValueError("Choose a backup from this installation")
            exchange(path, prefix)
            return f"Restored. Previous prefix saved at {path}"
        if not args.source or not Path(args.source).is_file():
            raise ValueError("Select a package file")
        source = Path(args.source).resolve()
        with tempfile.TemporaryDirectory(dir=prefix.parent if not args.inspect else None) as folder:
            package = unpack(source, Path(folder), args)
            if args.inspect:
                if package:
                    print(package.name)
                return
            return install(package, prefix, runner, args.interactive)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?")
    parser.add_argument("--member", help="exact package path inside an archive")
    parser.add_argument("--inspect", action="store_true", help="print the selected filename without installing")
    parser.add_argument("--interactive", action="store_true", help="show Inno Setup or MSI instead of quiet setup")
    parser.add_argument("--restore", metavar="BACKUP")
    parser.add_argument("--gui", action="store_true")
    options = parser.parse_args()
    try:
        message = main(options)
    except (OSError, ValueError, sp.SubprocessError, EOFError, KeyError) as exc:
        message = str(exc)
        if isinstance(exc, sp.CalledProcessError):
            message = f"Setup exited with code {exc.returncode}. Original prefix retained."
        elif isinstance(exc, sp.TimeoutExpired):
            message = "Setup timed out. Original prefix retained."
        if options.gui and shutil.which("zenity"):
            dialog("--error", "--no-markup", "--text=" + message)
        sys.exit(message)
    if message:
        if options.gui:
            dialog("--info", "--no-markup", "--text=" + message)
        print(message)
