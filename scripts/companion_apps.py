#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Windows programs that install plug-ins and run next to Premiere in its prefix (companion apps), and the registry
values that they and plug-in installers look for.

  companion_apps.py registry FILE   writes a .reg file (for regedit) with Premiere's install and plug-in folders, as its
                                    Windows setup leaves them, and the Wine settings of the companion apps
  companion_apps.py found           prints the companion apps in the prefix, one ID per line
  companion_apps.py entries         writes a menu entry for each companion app in the prefix, which also opens the links
                                    that the browser hands back after sign-in; takes away the entries of the others
  companion_apps.py exe ID          prints the Windows path of a companion app's program

A companion app is known by its program in the prefix:
  misterhorse  Mister Horse Product Manager: installs Premiere Composer and the other Mister Horse products. It draws
               with Direct2D through DirectComposition, which DXVK does not offer: it takes Wine's own dxgi, d3d11 and
               d3d10core (wined3d) and dcomp.dll of wine-speed/. Sign-in goes through the browser, which hands back a
               misterhorsepm:// link."""
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys

sys.dont_write_bytecode = True


class App:
    def __init__(self, ident, name, folder, exe, helpers=(), schemes=(), wined3d=False, comment=""):
        self.ident, self.name, self.folder, self.exe = ident, name, folder, exe
        self.helpers, self.schemes, self.wined3d, self.comment = helpers, schemes, wined3d, comment

    def program(self, prefix):
        return Path(prefix) / "drive_c" / self.folder / self.exe

    def windows_path(self):
        return "C:\\" + self.folder.replace("/", "\\") + "\\" + self.exe


APPS = [
    App("misterhorse", "Mister Horse Product Manager", "Program Files/Mister Horse Product Manager",
        "ProductManager.exe", helpers=("MisterHorseReportIssue.exe",), schemes=("misterhorsepm",), wined3d=True,
        comment="Installs Mister Horse products in Premiere (PremiereNux)"),
]
MEDIA_CORE = r"C:\Program Files\Adobe\Common\Plug-ins\7.0\MediaCore" + "\\"
ENTRY = "premierenux-app-{}.desktop"


def premiere_version(pp_dir):
    """27.0 for the folder "Adobe Premiere Pro 2027", as Premiere's setup names its registry key; None for another."""
    match = re.fullmatch(r"Adobe Premiere Pro 20(\d\d)", Path(pp_dir).name) if pp_dir else None
    return f"{int(match[1])}.0" if match else None


def reg_string(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def registry(pp_dir):
    lines = ["Windows Registry Editor Version 5.00", ""]
    version = premiere_version(pp_dir)
    if version:
        # Premiere's Windows setup leaves these; plug-in installers find Premiere and the common plug-in folder by them
        install_path = "C:\\Program Files\\Adobe\\" + Path(pp_dir).name + "\\"
        lines += [rf"[HKEY_LOCAL_MACHINE\SOFTWARE\Adobe\Premiere Pro\{version}]",
                  '"InstallPath"=' + reg_string(install_path),
                  '"PluginInstallPath"=' + reg_string(MEDIA_CORE),
                  '"CommonPluginInstallPath"=' + reg_string(MEDIA_CORE), "",
                  r"[HKEY_LOCAL_MACHINE\SOFTWARE\Adobe\Premiere Pro\CurrentVersion]",
                  '"Plug-InsDir"=' + reg_string(MEDIA_CORE), ""]
    for app in APPS:
        if not app.wined3d:
            continue
        for exe in (app.exe, *app.helpers):
            lines += [rf"[HKEY_CURRENT_USER\Software\Wine\AppDefaults\{exe}\DllOverrides]",
                      '"dxgi"="builtin"', '"d3d11"="builtin"', '"d3d10core"="builtin"', ""]
    return "\r\n".join(lines) + "\r\n"


def found(prefix):
    return [app for app in APPS if app.program(prefix).is_file()]


def entry_text(app, scripts):
    exec_line = f'"{scripts}/run_app.sh" {app.ident}' + (" %u" if app.schemes else "")
    text = ["[Desktop Entry]", "Type=Application", f"Name={app.name}", f"Comment={app.comment}",
            f"Exec={exec_line}", "Icon=applications-multimedia", "Terminal=false",
            "Categories=AudioVideo;Video;", f"StartupWMClass={app.exe.lower()}"]
    if app.schemes:
        text.append("MimeType=" + "".join(f"x-scheme-handler/{s};" for s in app.schemes))
    return "\n".join(text) + "\n"


def entries(prefix, scripts, apps_dir):
    apps_dir.mkdir(parents=True, exist_ok=True)
    present = {app.ident for app in found(prefix)}
    done = []
    for app in APPS:
        path = apps_dir / ENTRY.format(app.ident)
        if app.ident not in present:
            if path.is_file() and f'"{scripts}/run_app.sh"' in path.read_text(errors="replace"):
                path.unlink()
            continue
        tmp = path.with_name(path.name + ".new")
        tmp.write_text(entry_text(app, scripts))
        tmp.chmod(0o644)
        tmp.replace(path)
        done.append(path)
        if app.schemes and shutil.which("xdg-mime"):
            for scheme in app.schemes:
                sp.run(["xdg-mime", "default", path.name, f"x-scheme-handler/{scheme}"],
                       stdout=sp.DEVNULL, stderr=sp.DEVNULL, check=False)
    if shutil.which("update-desktop-database"):
        sp.run(["update-desktop-database", "-q", str(apps_dir)], stdout=sp.DEVNULL, stderr=sp.DEVNULL, check=False)
    return done


def main(argv):
    prefix = Path(os.environ.get("WINEPREFIX", Path.home() / ".local/share/premierenux/wineprefix"))
    if len(argv) == 2 and argv[0] == "registry":
        Path(argv[1]).write_bytes(b"\xff\xfe" + registry(os.environ.get("PP_DIR", "")).encode("utf-16-le"))
    elif argv == ["found"]:
        for app in found(prefix):
            print(app.ident)
    elif argv == ["entries"]:
        scripts = Path(__file__).resolve().parent
        apps_dir = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "applications"
        for path in entries(prefix, scripts, apps_dir):
            print(path)
    elif len(argv) == 2 and argv[0] == "exe":
        app = next((a for a in APPS if a.ident == argv[1]), None)
        if not app:
            sys.exit("unknown app: " + argv[1] + " (known: " + ", ".join(a.ident for a in APPS) + ")")
        if not app.program(prefix).is_file():
            sys.exit(f"{app.name} is not installed in {prefix}: install its setup with install_plugin.sh")
        print(app.windows_path())
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
