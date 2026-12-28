#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install a Premiere plug-in or extension in the configured prefix, list what is installed, or remove one.

A CEP extension (.zxp), a UXP plug-in (.ccx), a VST3 plug-in (.vst3 file or bundle folder) and a MediaCore plug-in
(.prm, .aex) go in place: only what one replaces goes to a backup in plugin-backups. An installer (.exe, .msi) runs in
an offline copy of the prefix, which takes the place of the prefix when it added or updated plug-ins or extensions, or
a companion app (companion_apps.py: a program that installs plug-ins, such as Mister Horse Product Manager, which then
gets a menu entry); the old prefix is the backup. Before it runs, the copy gets the registry values by which
installers find Premiere. Asteria 2.0.6 is extracted with 7-Zip. The supported SpunkramInstaller.exe selects pinned
downloads from Motionflow. Neither installer runs.
A ZIP, RAR or 7z archive can contain one of these or an unpacked CEP panel with CSXS/manifest.xml.
--restore BACKUP undoes an install or a removal (a second --restore undoes that)."""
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
import zipfile
import zlib

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import companion_apps as ca  # noqa: E402
import premiere_extensions as pe  # noqa: E402
import asteria  # noqa: E402
import spunkram  # noqa: E402

MEDIA = Path("drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore")
MODULES = {".prm", ".aex"}
PACKAGES = {".zxp", ".ccx", ".vst3"}
SETUPS = {".exe", ".msi"}
ARCHIVES = {".zip", ".rar", ".7z"}
ADOBE = re.compile(r"(?i)(?:^|[^a-z0-9])(adobe|ae|after[ ._-]*effects|premiere|ppro)(?![a-z])")
OTHER = re.compile(r"(?i)(?:^|[^a-z0-9])(avx|ofx|avid|photoshop|ps|vegas|resolve)(?![a-z])")
JUNK = re.compile(r"(?i)(?:^|/)(?:__MACOSX/|\._)")
CEP_MANIFEST = "csxs/manifest.xml"
PRESET_NOTE = ("Motion Bro preset packs (.mbr) are installed separately. "
               "Open a Premiere-compatible pack in Motion Bro.")


class Ambiguous(ValueError):
    def __init__(self, names):
        super().__init__("Select one installer with --member. Available files\n" + "\n".join(names[:20]))
        self.names = names


def is_cep(name):
    return ("/" + name.lower()).endswith("/" + CEP_MANIFEST)


def choose(names, member=None):
    if member:
        if member not in names:
            raise ValueError("No such package in archive")
        return member
    def kind(kinds, pool):
        return [n for n in pool if (".zxp" if is_cep(n) else Path(n).suffix.lower()) in kinds]
    usable = [n for n in names if not OTHER.search(n)]
    setups = kind(SETUPS, usable)
    preferred = [n for n in setups if ADOBE.search(n)]
    # a package (extension, UXP or VST3 plug-in) needs no installer; one whose name looks like another app's comes last
    candidates = (kind(PACKAGES, usable) or preferred or setups or kind(MODULES, names) or kind(PACKAGES, names))
    if len(candidates) != 1:
        raise Ambiguous(candidates or names)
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


def member_of(name):
    """The file or folder of an archive that is a package: a VST3 bundle folder for a file in its
    Contents/<arch>-win folder, else the file itself; None for other files."""
    parts = name.split("/")
    for i in range(len(parts) - 3, -1, -1):
        if (parts[i].lower().endswith(".vst3") and parts[i + 1].lower() == "contents"
                and parts[i + 2].lower() in pe.VST3_ARCHES):
            return "/".join(parts[:i + 1])
    return name if is_cep(name) or Path(name).suffix.lower() in SETUPS | MODULES | PACKAGES else None


def preset_note(pack):
    """A legacy Motion Bro pack can declare its target app in pack.info."""
    try:
        with zipfile.ZipFile(pack) as zf:
            info = zf.getinfo("pack.info")
            if info.file_size <= 65536 and re.search(rb"(?im)^\s*apps\s*=\s*AE\s*$", zf.read(info)):
                return "The Motion Bro preset pack (.mbr) is for After Effects only. It cannot run in Premiere."
    except (OSError, KeyError, RuntimeError, EOFError, ValueError, zipfile.BadZipFile, zlib.error):
        pass
    return PRESET_NOTE


def archive_preset_note(files, folder, extract):
    packs = [n for n in files if n.lower().endswith(".mbr")]
    if not packs:
        return ""
    # Inspect a single small companion pack without asking for a second password.
    if len(packs) == 1 and files[packs[0]].get("Encrypted") != "+":
        try:
            if int(files[packs[0]]["Size"]) <= min(128 << 20, shutil.disk_usage(folder).free):
                scratch = folder / "presets.mbr"
                extract(packs[0], scratch)
                note = preset_note(scratch)
                scratch.unlink()
                return note
        except (OSError, ValueError, KeyError):
            pass  # An unreadable optional pack does not prevent a panel install.
    return PRESET_NOTE


def panel_entries(member, files):
    """Only the tree whose CSXS/manifest.xml was selected. Keep separate preset packs out of CEP."""
    root = member[:-len(CEP_MANIFEST)]
    nested = tuple(n[:-len(CEP_MANIFEST)] for n in files
                   if n.startswith(root) and is_cep(n) and len(n) > len(member))
    entries = {}
    for name, attrs in files.items():
        if not name.startswith(root) or name.startswith(nested) or name.lower().endswith(".mbr"):
            continue
        if any(p in ("", ".", "..") or ":" in p for p in name.split("/")):
            raise ValueError("The archive has a path outside the package: " + name)
        if (any(attrs.get(key) for key in ("Symbolic Link", "Hard Link", "Copy Link"))
                or re.search(r"(?:^|\s)l[rwx-]{9}", attrs.get("Attributes", ""))):
            raise ValueError("The package has a link: " + name)
        entries[name] = name[len(root):]
    return entries


def unpack(source, folder, args):
    suffix = pe.vst3_bundle(source).suffix.lower()
    if suffix == ".mbr":
        raise ValueError(preset_note(source))
    if suffix not in ARCHIVES:
        if suffix not in MODULES | SETUPS | PACKAGES:
            raise ValueError("Choose a ZXP, CCX, VST3, EXE, MSI, PRM, AEX, ZIP, RAR or 7z file")
        if args.gui and not args.inspect:
            confirm(pe.vst3_bundle(source).name)
        return (source.name if args.inspect else source), ""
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
    files, duplicates = {}, set()
    for item in listing.stdout.decode(errors="surrogateescape").split("\n\n"):
        attrs = dict(line.split(" = ", 1) for line in item.splitlines() if " = " in line)
        name = attrs.get("Path", "").replace("\\", "/")
        directory = attrs.get("Folder") == "+" or attrs.get("Attributes", "").startswith("D")
        if not name or directory or JUNK.search(name):
            continue
        if name in files:
            duplicates.add(name)
            if member_of(name) is not None:
                raise ValueError("Duplicate archive entry")
            continue
        files[name] = attrs

    def extract(entry, dest):
        with dest.open("xb") as out:
            result = sp.run([tool, "x", "-so", "-spd", "--", source, entry], input=secret, stdout=out,
                            stderr=sp.PIPE)
        if result.returncode or dest.stat().st_size != int(files[entry]["Size"]):
            raise ValueError("Extraction failed. Check archive integrity and password")

    candidates = sorted({m for m in map(member_of, files) if m is not None})
    if not candidates:
        note = archive_preset_note(files, folder, extract)
        raise ValueError(note or "The archive has no plug-in, extension or installer")
    try:
        member = choose(candidates, args.member)
    except Ambiguous as exc:
        if not args.gui or args.inspect:
            raise
        member = dialog("--list", "--title=Premiere • Install plug-in", "--text=The archive has more than one "
                        "package. Which one?", "--column=File", *exc.names)
        if member not in candidates:
            raise SystemExit(1)
    if args.inspect:
        return member, ""
    panel = is_cep(member)
    if args.gui:
        label = Path(member).parent.parent.name if panel else Path(member).name
        confirm(label or source.name)
    if panel:
        entries = panel_entries(member, files)
    else:
        entries = [member] if member in files else sorted(e for e in files if e.startswith(member + "/"))
    if duplicates.intersection(entries):
        raise ValueError("Duplicate archive entry")
    if any(files[e].get("Encrypted") == "+" for e in entries) and not secret:
        secret = (password(args.gui) + "\n").encode()
    size = sum(int(files[e]["Size"]) for e in entries)
    if panel and size > pe.MAX_UNPACKED:
        raise ValueError("Panel exceeds the package size limit")
    if (2 * size if panel else size) > shutil.disk_usage(folder).free:
        raise ValueError("Insufficient space for package")

    if panel:
        # Feed the original files to the ZXP installer for host, path, signature and backup checks.
        package, scratch = folder / "panel.zxp", folder / "entry"
        with zipfile.ZipFile(package, "x") as zf:
            for entry, relative in entries.items():
                extract(entry, scratch)
                zf.write(scratch, relative)
                scratch.unlink()
        return package, archive_preset_note(files, folder, extract)

    # A single file or a VST3 bundle gets its own files alone.
    top = folder / Path(member).name
    for entry in entries:
        rel = [p for p in entry[len(member):].split("/") if p]
        if any(p in (".", "..") for p in rel):
            raise ValueError("The archive has a path outside the package: " + entry)
        dest = top.joinpath(*rel)
        dest.parent.mkdir(parents=True, exist_ok=True)
        extract(entry, dest)
    return top, ""


def media_dir(prefix):
    root = prefix
    for part in MEDIA.parts:
        root /= part
        if root.is_symlink():
            raise ValueError("Refusing a linked MediaCore path")
    return root


def tracked(prefix):
    """The folders in which an installer adds what Premiere loads: MediaCore, CEP's extension folders, the UXP
    plug-in folders and the VST3 folder."""
    px = pe.Prefix(prefix)
    folders = [media_dir(prefix), *px.cep_dirs, *(f for s in px.uxp for f in s.folders), px.vst3]
    return [(f, f == folders[0]) for f in folders]


def inventory(prefix):
    result = {}
    for root, modules_only in tracked(prefix):
        for directory, _, files in os.walk(root):
            for name in files:
                path = Path(directory) / name
                if modules_only and path.suffix.lower() not in MODULES:
                    continue
                if not path.is_symlink() and path.is_file():
                    st = path.stat()
                    if st.st_size:
                        result[path.relative_to(prefix)] = (st.st_size, st.st_mtime_ns)
    return result


def run_setup(installer, stage, runner, interactive, reg):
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
           "--ro-bind", installer, "/kit/" + name, "--ro-bind", reg, "/kit/premierenux.reg", "--chdir", "/kit",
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
        wine regedit /S 'Z:\\kit\\premierenux.reg'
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


def app_state(prefix):
    result = {}
    for app in ca.found(prefix):
        st = app.program(prefix).stat()
        result[app.ident] = (st.st_size, st.st_mtime_ns)
    return result


def install(package, prefix, runner, interactive):
    if pe.vst3_bundle(package).suffix.lower() in PACKAGES | MODULES:
        return pe.install(pe.Prefix(prefix, os.environ.get("PP_DIR")), package, prefix.parent / "plugin-backups")
    with package.open("rb") as f:
        if package.suffix.lower() != ".msi" and f.read(2) != b"MZ":
            raise ValueError("Expected a Windows executable or plug-in")
    before = inventory(prefix)
    apps_before = app_state(prefix)
    backups = prefix.parent / "plugin-backups"
    backups.mkdir(mode=0o700, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=backups))
    try:
        sp.run(["cp", "-a", "--reflink=auto", str(prefix) + "/.", stage], check=True)
        reg = stage.with_name(stage.name + ".reg")
        pp_dir = os.environ.get("PP_DIR") or pe.premiere_dir(prefix / "drive_c") or ""
        reg.write_bytes(b"\xff\xfe" + ca.registry(str(pp_dir)).encode("utf-16-le"))
        try:
            run_setup(package, stage, runner, interactive, reg)
        finally:
            reg.unlink()
        after = inventory(stage)
        apps = [a for a in ca.found(stage) if app_state(stage)[a.ident] != apps_before.get(a.ident)]
        modules = MEDIA.parts
        if any(key.parts[:len(modules)] == modules for key in before.keys() - after.keys()):
            raise ValueError("Setup removed existing plug-ins. Original prefix retained")
        changed = sum(before.get(key) != value for key, value in after.items())
        if not changed and not apps:
            raise ValueError("No new or updated plug-ins or extensions found. Original prefix retained")
    except BaseException:
        shutil.rmtree(stage)
        raise
    exchange(stage, prefix)
    lines = []
    if changed:
        lines.append(f"Installed or updated {changed} plug-in files.")
    if apps:
        scripts = Path(__file__).resolve().parent
        apps_dir = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "applications"
        ca.entries(prefix, scripts, apps_dir)
        for app in apps:
            lines.append(f"Installed {app.name}: start it from the menu, or with {scripts}/run_app.sh {app.ident}.")
    return "\n".join(lines) + f" Backup\n{stage}"


def main(args):
    prefix = Path(os.environ["WINEPREFIX"]).absolute()
    runner = Path(os.environ["WINE_BIN_DIR"]).resolve().parent
    if args.asteria_license and (args.restore or args.list or args.remove or args.source or args.inspect or args.member):
        raise ValueError("Use --asteria-license alone or with --gui")
    if sum(map(bool, (args.restore, args.list, args.remove))) > 1 or (
            (args.restore or args.list or args.remove) and (args.source or args.inspect)):
        raise ValueError("Use --restore, --list and --remove alone")
    if args.gui and not shutil.which("zenity"):
        if shutil.which("notify-send"):
            sp.run(["notify-send", "Premiere", "Install Zenity to use the plug-in picker"])
        raise ValueError("GUI requires Zenity")
    if not args.inspect and (prefix.is_symlink() or not (prefix / "system.reg").is_file()):
        raise ValueError("Select an existing PremiereNux prefix")
    if args.list:
        text = pe.report(pe.Prefix(prefix, os.environ.get("PP_DIR")))
        if args.gui:
            sp.run(["zenity", "--text-info", "--title=Premiere • Plug-ins and extensions", "--width=900",
                    "--height=640", "--font=monospace"], input=text, text=True)
            return None
        return text
    if not args.source and args.gui and not args.restore and not args.remove and not args.asteria_license:
        args.source = dialog("--file-selection", "--title=Premiere • Install plug-in",
                             "--file-filter=Packages | *.zxp *.ccx *.vst3 *.zip *.rar *.7z *.exe *.msi *.prm *.aex",
                             "--file-filter=All | *")
    lock_path = os.getenv("PRNUX_PLUGIN_LOCK", str(prefix) + ".plugins.lock")
    with open(lock_path if not args.inspect else os.devnull, "a") as lock:
        if not args.inspect:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError("Close Premiere and any running installer first") from None
        if args.asteria_license:
            return asteria.set_license(pe.Prefix(prefix, os.environ.get("PP_DIR")), args.gui)
        if args.restore:
            path = Path(args.restore).absolute()
            if path.parent != prefix.parent / "plugin-backups" or path.is_symlink():
                raise ValueError("Choose a backup from this installation")
            if (path / "system.reg").is_file():
                if (prefix / ".nuxfx-shared").is_file() and not (path / ".nuxfx-shared").is_file():
                    raise ValueError("This backup predates the shared After Effects installation. Restore individual plug-ins instead.")
                exchange(path, prefix)
                return f"Restored. Previous prefix saved at {path}"
            if not pe.is_item_backup(path):
                raise ValueError("Choose a backup from this installation")
            px = pe.Prefix(prefix, os.environ.get("PP_DIR"))
            done = pe.restore(px, path)
            if not done:
                return "Nothing to restore"
            return "\n".join(["%s %s" % (what.capitalize(), px.shown(p)) for p, what in done] + [
                f"Backup: {path} (--restore again undoes this)"])
        if args.remove:
            return pe.remove(pe.Prefix(prefix, os.environ.get("PP_DIR")), args.remove, prefix.parent / "plugin-backups")
        source = Path(args.source or "")
        if not args.source or not (source.is_file() or (source.is_dir() and source.suffix.lower() == ".vst3")):
            raise ValueError("Select a package file")
        source = source.resolve()
        with tempfile.TemporaryDirectory(dir=prefix.parent if not args.inspect else None) as folder:
            package, note = unpack(source, Path(folder), args)
            if args.inspect:
                print(package)
                return
            data = asteria.payload(package)
            if data is not None:
                px = pe.Prefix(prefix, os.environ.get("PP_DIR"))
                with tempfile.TemporaryDirectory(dir=folder) as work:
                    message = asteria.install(px, data, Path(work), prefix.parent / "plugin-backups")
            elif spunkram.matches(package):
                if args.gui:
                    dialog("--question", "--no-markup", "--title=Spunkram Library",
                           "--text=Download Spunkram Library and Motionflow plug-ins from cdn.motionflow.pro?")
                px = pe.Prefix(prefix, os.environ.get("PP_DIR"))
                with tempfile.TemporaryDirectory(dir=folder) as work:
                    message = spunkram.install(px, Path(work), prefix.parent / "plugin-backups")
            else:
                message = install(package, prefix, runner, args.interactive)
            return message + "\n" + note if note else message


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", nargs="?", help="a .zxp, .ccx, .vst3, .prm, .aex, .exe, .msi, .zip, .rar or .7z "
                        "(an .exe or .msi may also be the setup of a companion app, see companion_apps.py)")
    parser.add_argument("--member", help="exact package path inside an archive")
    parser.add_argument("--inspect", action="store_true", help="print the selected filename without installing")
    parser.add_argument("--interactive", action="store_true", help="show Inno Setup or MSI instead of quiet setup")
    parser.add_argument("--restore", metavar="BACKUP", help="undo the install or removal that made BACKUP")
    parser.add_argument("--list", action="store_true", help="list the extensions and plug-ins in the prefix")
    parser.add_argument("--remove", metavar="NAME", help="remove an extension or plug-in (its id or folder name)")
    parser.add_argument("--asteria-license", action="store_true", help="enter an Asteria license key privately")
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
