#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Right-click "Install in Premiere" for plug-in files, in each file manager that is installed.

    file_menus.py exec PROGRAM
    file_menus.py install PROGRAM [--name TEXT] [--name-tr TEXT] [--icon ICON] [--all]
    file_menus.py remove [PROGRAM]
    file_menus.py status [PROGRAM]

PROGRAM is the absolute path of the installer, which gets "--gui FILE" (scripts/install_plugin.sh). The action shows
for .zxp .ccx .zip .rar .7z .exe .msi .aex .prm and .vst3 files, and for .vst3 bundle folders where a file manager
matches folders by name; one file at a time. Each file manager has its own way:

  Open With (XDG)               application chooser and MIME types for the five plug-in formats, always installed
  Custom commands               ~/.local/share/file-manager/scripts/premierenux-install FILE
  Dolphin, Konqueror, Krusader  ~/.local/share/kio/servicemenus (and kservices5/ServiceMenus for KDE 5 before 5.85)
  GNOME Files (Nautilus)        a nautilus-python extension; without nautilus-python, Scripts > Install in Premiere
  Nemo                          ~/.local/share/nemo/actions
  PCManFM, PCManFM-Qt, Caja     ~/.local/share/file-manager/actions (Caja with caja-actions; else Caja's Scripts menu)
  Thunar                        an action in ~/.config/Thunar/uca.xml, added to the actions that are there
  elementary Files              ~/.local/share/contractor
  Deepin file manager           ~/.local/share/deepin/dde-file-manager/context-menus
  COSMIC Files                  an action in ~/.config/cosmic/com.system76.CosmicFiles/v1/context_actions
  Xfe, ROX-Filer                Scripts or Send To
  nnn, ranger, Yazi             plug-ins for the current file

install writes them for the file managers it finds (--all: for all), and takes ours away from those it no longer
finds. Files that are ours carry the line "premierenux-install"; nothing else is changed or removed. status lists
them. Thunar, PCManFM-Qt and Nautilus read their actions at start: they show the new one after they are restarted.
"""
import itertools
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ID = "premierenux-install"
MARK = "premierenux-install: written by PremiereNux (scripts/file_menus.py)"
PLUGIN_TYPES = {
    "zxp": ("application/x-adobe-zxp", "Adobe extension panel (CEP)", "application/zip"),
    "ccx": ("application/x-adobe-ccx", "Adobe UXP plug-in (CCX)", "application/zip"),
    "aex": ("application/x-adobe-aex", "After Effects or Premiere effect plug-in", "application/vnd.microsoft.portable-executable"),
    "prm": ("application/x-adobe-prm", "Premiere plug-in", "application/vnd.microsoft.portable-executable"),
    "vst3": ("application/x-vst3", "VST3 audio plug-in", "application/vnd.microsoft.portable-executable"),
}
EXTS = (*PLUGIN_TYPES, "zip", "rar", "7z", "exe", "msi")
PLUGIN_MIME = tuple(t[0] for t in PLUGIN_TYPES.values())
# File manager filters may also offer the action on archives and Windows installers.
# Advertising those types in the desktop entry could replace the user's usual archive opener.
MIME = PLUGIN_MIME + ("application/zip", "application/vnd.rar", "application/x-rar", "application/x-rar-compressed",
                      "application/x-7z-compressed", "application/x-msi", "application/x-msdownload",
                      "application/x-ms-dos-executable", "application/vnd.microsoft.portable-executable",
                      "application/x-dosexec")
# Types that KDE and Contractor take as a ZIP, RAR or 7z (an .odt, a .docx, a .jar) get no action; ours stay.
ARCHIVE_PARENTS = ("application/zip", "application/vnd.rar", "application/x-rar", "application/x-7z-compressed")


def data_home():
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")


def config_home():
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")


def data_dirs():
    return [data_home()] + [Path(d) for d in (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share")
                            .split(":") if d]


def have(*programs):
    return any(shutil.which(p) for p in programs)


def lib_has(pattern):
    """True when a library or module matches pattern under /usr/lib*, e.g. "nautilus/extensions-*/libx.so"."""
    for root in ("/usr/lib", "/usr/lib64", "/usr/lib32", "/usr/local/lib"):
        if any(Path(root).glob(pattern)) or any(Path(root).glob("*/" + pattern)):
            return True
    return False


def ours(path):
    try:
        if path.is_symlink() or not path.is_file():
            return False
        with path.open("rb") as f:
            headers = {"# " + MARK, "-- " + MARK, "<!-- " + MARK + " -->"}
            return any(line in headers for line in f.read(512).decode("utf-8", "replace").splitlines()[:2])
    except OSError:
        return False


def write(path, text, mode=0o644, *, shared=False, legacy=False):
    """Only replace generated files, or a shared config after the caller has checked and merged it."""
    if path.is_symlink():
        raise ValueError(f"{path} is a symbolic link")
    if path.exists() and not (shared or legacy or ours(path)):
        raise ValueError(f"{path} already exists and is not a PremiereNux file")
    if shared and path.exists():
        if not path.is_file():
            raise ValueError(f"{path} is not a regular file")
        mode = stat.S_IMODE(path.stat().st_mode)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".premierenux-")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode("utf-8"))
            os.fchmod(f.fileno(), mode)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def remove_file(path, levels=2):
    """Removes path when it is ours, then its folder and the one above it (levels) while they are empty."""
    if ours(path):
        path.unlink()
        folder = path.parent
        for _ in range(levels):
            if folder == data_home() or folder == config_home():
                break
            try:
                folder.rmdir()
            except OSError:
                break
            folder = folder.parent
        return True
    return False


# Quoting. Each way of starting a program parses its command line in its own way.

def keyfile_value(text):
    """A value for a GKeyFile/KConfig key: backslashes doubled, no line breaks."""
    return text.replace("\\", "\\\\").replace("\n", " ").replace("\r", " ")


def desktop_exec(program):
    """The Exec of a desktop entry (KDE, GLib): the program in double quotes, with %% for %."""
    quoted = '"' + re.sub(r'(["`$\\])', r"\\\1", program) + '"'
    # KDE treats "=" in the first word as an environment setting. GLib checks the executable before expanding %%.
    if "=" in program or "%" in program:
        quoted = "/bin/bash " + quoted
    return keyfile_value(quoted.replace("%", "%%"))


def sh_word(program):
    """The program as one word of a POSIX shell (also for g_shell_parse_argv)."""
    return "'" + program.replace("'", "'\\''") + "'"


def patterns_any_case():
    out = []
    for ext in EXTS:
        choices = [(c, c.upper()) if c.isalpha() else (c,) for c in ext]
        out.extend("*." + "".join(chars) for chars in itertools.product(*choices))
    return out


def archive_subtypes():
    """The MIME types that the MIME database derives from a ZIP, RAR or 7z archive, other than ours."""
    parents = {}
    for d in data_dirs():
        try:
            lines = (d / "mime" / "subclasses").read_text(errors="replace").splitlines()
        except OSError:
            continue
        for line in lines:
            parts = line.split()
            if len(parts) == 2:
                parents.setdefault(parts[0], set()).add(parts[1])
    found = set()

    def derived(t, seen=()):
        for p in parents.get(t, ()):
            if p in ARCHIVE_PARENTS or (p not in seen and derived(p, seen + (t,))):
                return True
        return False

    for t in parents:
        if t not in MIME and derived(t):
            found.add(t)
    return sorted(found)


# The file managers

class Menu:
    def __init__(self, program, name, name_tr, icon):
        self.program, self.name, self.name_tr, self.icon = program, name, name_tr, icon

    def label(self):
        lang = os.environ.get("LANGUAGE") or os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES") \
            or os.environ.get("LANG") or ""
        return self.name_tr if lang.startswith("tr") and self.name_tr else self.name


def desktop_path():
    return data_home() / "applications/premierenux-plugin.desktop"


def mime_path():
    return data_home() / "mime/packages/premierenux-plugins.xml"


def refresh_database(path):
    if path == desktop_path():
        cmd = ["update-desktop-database", "-q", str(path.parent)]
    else:
        cmd = ["update-mime-database", str(path.parent.parent)]
    if shutil.which(cmd[0]) and subprocess.run(cmd).returncode:
        print(f"file_menus.py: {cmd[0]} failed", file=sys.stderr)


def desktop_install(m):
    # Show the installer even when the file manager has no custom action API. Without a file, --gui opens the picker.
    path = desktop_path()
    lines = ["[Desktop Entry]", "# " + MARK, "Type=Application", "Name=" + keyfile_value(m.name)]
    if m.name_tr:
        lines.append("Name[tr]=" + keyfile_value(m.name_tr))
    lines += ["Comment=Install a plug-in, extension, archive or Windows installer in Premiere (PremiereNux)",
              "Exec=" + desktop_exec(m.program) + " --gui %f", "Icon=" + keyfile_value(m.icon),
              "Terminal=false", "Categories=AudioVideo;Video;", "MimeType=" + ";".join(PLUGIN_MIME) + ";"]
    # Upgrades from the hidden entry originally written by install.sh.
    legacy = False
    if path.is_file() and not path.is_symlink() and not ours(path):
        old = path.read_text(encoding="utf-8")
        legacy = ("Comment=Installs an extension panel" in old and "(PremiereNux)" in old
                  and '/scripts/install_plugin.sh" --gui %f' in old and "NoDisplay=true" in old)
    write(path, "\n".join(lines) + "\n", legacy=legacy)
    refresh_database(path)
    return [path]


def mime_install(_m):
    path = mime_path()
    lines = ['<?xml version="1.0" encoding="UTF-8"?>', f"<!-- {MARK} -->",
             '<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">']
    for ext, (mime, comment, parent) in PLUGIN_TYPES.items():
        lines += [f'  <mime-type type="{mime}">', f"    <comment>{comment}</comment>",
                  f'    <sub-class-of type="{parent}"/>', f'    <glob pattern="*.{ext}" weight="60"/>', '  </mime-type>']
    write(path, "\n".join(lines + ["</mime-info>"]) + "\n")
    refresh_database(path)
    return [path]


def remove_registration(path):
    if remove_file(path, 0):
        refresh_database(path)
        return [path]
    return []


def kde_paths():
    return [data_home() / "kio/servicemenus" / (ID + ".desktop"),
            data_home() / "kservices5/ServiceMenus" / (ID + ".desktop")]


def kde_install(m):
    exclude = archive_subtypes()
    lines = ["[Desktop Entry]", "# " + MARK, "Type=Service", "Name=PremiereNux",
             "MimeType=" + ";".join(MIME) + ";", "Actions=premierenuxInstall;", "X-KDE-RequiredNumberOfUrls=1",
             "X-KDE-Priority=TopLevel", "X-KDE-Protocols=file"]
    if exclude:
        lines.append("ExcludeServiceTypes=" + ",".join(exclude))
    action = ["", "[Desktop Action premierenuxInstall]", "Name=" + keyfile_value(m.name.replace("&", "&&"))]
    if m.name_tr:
        action.append("Name[tr]=" + keyfile_value(m.name_tr.replace("&", "&&")))
    action += ["Icon=" + keyfile_value(m.icon), "Exec=" + desktop_exec(m.program) + " --gui %f"]
    new, old = kde_paths()
    # KDE starts a service menu of the user only when its file is executable
    write(new, "\n".join(lines + action) + "\n", 0o755)
    # KDE 5 before 5.85 reads only this one; later ones take it in place of the other (same name)
    write(old, "\n".join(lines[:3] + ["ServiceTypes=KonqPopupMenu/Plugin"] + lines[3:] + action) + "\n", 0o755)
    return [new, old]


NAUTILUS_EXTENSION = '''\
# {mark}
# "{name}" in the right-click menu of GNOME Files (nautilus-python 1.x and 4.x).
import os

from gi.repository import GLib, GObject, Gio, Nautilus

PROGRAM = {program!r}
NAME = {name!r}
NAME_TR = {name_tr!r}
EXTS = {exts!r}


def local_path(info):
    for uri in (info.get_activation_uri(), info.get_uri()):
        if uri:
            path = Gio.File.new_for_uri(uri).get_path()
            if path:
                return path
    return None


class PremiereNuxInstallMenu(GObject.GObject, Nautilus.MenuProvider):
    def activate(self, _item, path):
        argv = [PROGRAM, "--gui", path] if os.access(PROGRAM, os.X_OK) else ["/bin/bash", PROGRAM, "--gui", path]
        try:
            GLib.spawn_async(argv, working_directory=os.path.dirname(path))
        except GLib.Error as err:
            print("premierenux_install:", err.message)

    def get_file_items(self, *args):
        files = args[-1]  # (window, files) before Nautilus 43, (files) since
        if len(files) != 1:
            return []
        path = local_path(files[0])
        if not path:
            return []
        name = os.path.basename(path.rstrip("/")).lower()
        if not name.endswith(EXTS) or (files[0].is_directory() and not name.endswith(".vst3")):
            return []
        lang = os.environ.get("LANGUAGE") or os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES") \\
            or os.environ.get("LANG") or ""
        item = Nautilus.MenuItem(name="PremiereNux::Install", label=NAME_TR if lang.startswith("tr") else NAME)
        item.connect("activate", self.activate, path)
        return [item]

    def get_background_items(self, *args):
        return []
'''


def script_text(m, var=None, nnn=False):
    """Scripts, Send To and custom commands take a single local file or a VST3 directory."""
    selection = ""
    if var:
        # Prefer argv. Only older Scripts menus need the newline-delimited environment variable.
        selection = f'''if not args:
    args = os.environ.get({var!r}, "").splitlines()
'''
    if nnn:
        # nnn passes the hovered name, current directory and optionally the picker output file.
        selection = '''if len(args) >= 2 and args[0] and args[1]:
    args = [os.path.join(args[1], args[0])]
'''
    return f'''#!/usr/bin/env -S python3 -I
# {MARK}
import os
import sys
from urllib.parse import unquote_to_bytes, urlsplit

program = {m.program!r}
args = sys.argv[1:]
{selection}if len(args) != 1 or not args[0]:
    sys.exit()
path = args[0]
if path.startswith("file://"):
    uri = urlsplit(path)
    if uri.netloc.lower() not in ("", "localhost") or not uri.path.startswith("/"):
        sys.exit()
    path = os.fsdecode(unquote_to_bytes(uri.path))
elif "://" in path and not path.startswith("/"):
    sys.exit()
path = os.path.abspath(path)
ext = os.path.splitext(path)[1].lower()
if ext not in {tuple("." + ext for ext in EXTS)!r}:
    sys.exit()
if not (os.path.isfile(path) or (ext == ".vst3" and os.path.isdir(path))):
    sys.exit()
argv = [program, "--gui", path]
if not os.access(program, os.X_OK):
    argv.insert(0, "/bin/bash")
os.execv(argv[0], argv)
'''


def command_path():
    return data_home() / "file-manager/scripts" / ID


def command_install(m):
    # A file manager that asks for just an executable can pass the selected path as its only argument.
    path = command_path()
    write(path, script_text(m), 0o755)
    return [path]


def script_dirs():
    return {
        "nautilus": data_home() / "nautilus/scripts",
        "caja": config_home() / "caja/scripts",
        "xfe": config_home() / "xfe/scripts",
        "rox": config_home() / "rox.sourceforge.net/SendTo",
    }


def scripts_in(folder):
    if folder.is_dir():
        return [p for p in folder.iterdir() if ours(p)]
    return []


def script_dir_remove(folder, keep=None):
    removed = []
    for path in scripts_in(folder):
        if path != keep:
            path.unlink()
            removed.append(path)
    return removed


def script_install(m, manager, var=None):
    folder = script_dirs()[manager]
    label = m.label().replace("/", "-").replace("%", "").replace("_", " ")
    if label in ("", ".", ".."):
        raise ValueError("empty script name")
    path = folder / label
    write(path, script_text(m, var), 0o755)
    script_dir_remove(folder, keep=path)
    return [path]


def terminal_paths():
    return {
        "nnn": config_home() / "nnn/plugins" / ID,
        "ranger": config_home() / "ranger/plugins/premierenux_install.py",
        "yazi": config_home() / "yazi/plugins" / (ID + ".yazi/main.lua"),
    }


def terminal_install(m, manager):
    path = terminal_paths()[manager]
    if manager == "nnn":
        write(path, script_text(m, nnn=True), 0o755)
    elif manager == "ranger":
        write(path, f'''# {MARK}
from ranger.api.commands import Command


class premierenux_install(Command):
    def execute(self):
        if self.fm.thisfile:
            self.fm.execute_command([{m.program!r}, "--gui", self.fm.thisfile.path], flags="f")
''')
    elif manager == "yazi":
        write(path, f'''-- {MARK}
local hovered = ya.sync(function()
    local file = cx.active.current.hovered
    return file and tostring(file.url)
end)

return {{
    entry = function()
        local path = hovered()
        if path then
            Command({json.dumps(m.program, ensure_ascii=False)}):arg({{ "--gui", path }}):status()
        end
    end,
}}
''')
    return [path]


def nautilus_python():
    return lib_has("nautilus/extensions-*/libnautilus-python.so")


def nautilus_paths():
    return [data_home() / "nautilus-python/extensions/premierenux_install.py"]


def nautilus_install(m):
    ext = nautilus_paths()[0]
    write(ext, NAUTILUS_EXTENSION.format(mark=MARK, name=m.name, name_tr=m.name_tr or m.name, program=m.program,
                                          exts=tuple("." + e for e in EXTS)))
    if nautilus_python():
        script_dir_remove(script_dirs()["nautilus"])
        return [ext]
    return [ext] + script_install(m, "nautilus", "NAUTILUS_SCRIPT_SELECTED_FILE_PATHS")


def nautilus_remove():
    done = [p for p in nautilus_paths() if remove_file(p)]
    return done + script_dir_remove(script_dirs()["nautilus"])


def nemo_paths():
    return [data_home() / "nemo/actions" / (ID + ".nemo_action")]


def nemo_install(m):
    program = '"' + re.sub(r'(["\\])', r"\\\1", m.program) + '"'
    lines = ["[Nemo Action]", "# " + MARK, "Name=" + keyfile_value(m.name.replace("%", "%%"))]
    if m.name_tr:
        lines.append("Name[tr]=" + keyfile_value(m.name_tr.replace("%", "%%")))
    lines += ["Comment=" + keyfile_value(m.name.replace("%", "%%")),
              "Exec=" + keyfile_value(program.replace("%", "%%")) + " --gui %F",
              "Icon-Name=" + keyfile_value(m.icon), "Selection=s",
              "Extensions=" + ";".join("." + e for e in EXTS) + ";", "Quote=double"]
    path = nemo_paths()[0]
    write(path, "\n".join(lines) + "\n")
    return [path]


def fma_paths():
    return [data_home() / "file-manager/actions" / (ID + ".desktop")]


def caja_actions():
    return lib_has("caja/extensions-2.0/libcaja-actions-menu.so")


def fma_install(m):
    # Keep explicit variants too. In Turkish, caja-actions lowers "ZIP" to "zıp".
    basenames = patterns_any_case()
    lines = ["[Desktop Entry]", "# " + MARK, "Type=Action", "Name=" + keyfile_value(m.name)]
    if m.name_tr:
        lines.append("Name[tr]=" + keyfile_value(m.name_tr))
    lines += ["Icon=" + keyfile_value(m.icon.replace("%", "%%")), "Profiles=premierenux_install;", "",
              "[X-Action-Profile premierenux_install]", "Name=" + keyfile_value(m.name),
              "Exec=" + keyfile_value(sh_word(m.program).replace("%", "%%")) + " --gui %f",
              "Basenames=" + ";".join(basenames) + ";", "Matchcase=false", "MimeTypes=*;", "SelectionCount==1"]
    path = fma_paths()[0]
    write(path, "\n".join(lines) + "\n")
    return [path]


def contractor_paths():
    return [data_home() / "contractor" / (ID + ".contract")]


def contractor_install(m):
    lines = ["[Contractor Entry]", "# " + MARK, "Name=" + keyfile_value(m.name)]
    if m.name_tr:
        lines.append("Name[tr]=" + keyfile_value(m.name_tr))
    lines += ["Icon=" + keyfile_value(m.icon), "Description=" + keyfile_value(m.name),
              "MimeType=" + ";".join(MIME) + ";", "Exec=" + desktop_exec(m.program) + " --gui %f"]
    path = contractor_paths()[0]
    write(path, "\n".join(lines) + "\n")
    return [path]


def deepin_paths():
    return [data_home() / "deepin/dde-file-manager/context-menus" / (ID + ".conf")]


def deepin_install(m):
    lines = ["# " + MARK, "[Menu Entry]", "Version=1.0", "Comment=PremiereNux", "Actions=PremiereNuxInstall", "",
             "[Menu Action PremiereNuxInstall]", "Name=" + m.name.replace("\n", " ")]
    if m.name_tr:
        lines.append("Name[tr]=" + m.name_tr.replace("\n", " "))
    lines += ["X-DFM-MenuTypes=SingleFile:SingleDir", "X-DFM-SupportSuffix=" + ":".join(EXTS),
              "X-DFM-SupportSchemes=file", "Exec=" + desktop_exec(m.program) + " --gui %f"]
    path = deepin_paths()[0]
    write(path, "\n".join(lines) + "\n")
    return [path]


# Thunar keeps every custom action in one file, uca.xml: ours goes in and out by its unique-id, the rest stays as
# it is, byte for byte.

UCA_ACTION = re.compile(r"<action>(?:(?!</action>).)*?<unique-id>\s*" + re.escape(ID)
                        + r"\s*</unique-id>(?:(?!</action>).)*?</action>[ \t]*\n?", re.S)


def uca_path():
    return config_home() / "Thunar/uca.xml"


def uca_parse(text):
    root = ET.fromstring(text.encode("utf-8"))
    if root.tag != "actions":
        raise ValueError("its root is not <actions>")
    ids = []
    for action in root.findall("action"):
        key = (action.findtext("unique-id") or "").strip()
        if key == ID and action.findtext("description") != MARK:
            raise ValueError("another action uses the same unique-id")
        ids.append(key)
    return ids


def uca_esc(text):
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def thunar_install(m):
    path = uca_path()
    if path.is_file():
        text = path.read_bytes().decode("utf-8")
    else:
        # starting from the system's file keeps its actions (a file of the user hides it)
        text = None
        for d in (os.environ.get("XDG_CONFIG_DIRS") or "/etc/xdg").split(":"):
            system = Path(d) / "Thunar/uca.xml"
            if d and system.is_file():
                text = system.read_bytes().decode("utf-8")
                break
        if text is None:
            text = '<?xml version="1.0" encoding="UTF-8"?>\n<actions>\n</actions>\n'
    ids = uca_parse(text)
    before = [i for i in ids if i != ID]
    text, count = UCA_ACTION.subn("", text)
    if count != ids.count(ID):
        raise ValueError("could not identify the existing action")
    names = "\t<name>%s</name>\n" % uca_esc(m.name)
    if m.name_tr:
        names += '\t<name xml:lang="tr">%s</name>\n' % uca_esc(m.name_tr)
    block = ("<action>\n\t<icon>%s</icon>\n%s\t<unique-id>%s</unique-id>\n\t<command>%s --gui %%f</command>\n"
             "\t<description>%s</description>\n\t<patterns>%s</patterns>\n\t<directories/>\n\t<other-files/>\n"
             "\t<text-files/>\n</action>\n") % (
        uca_esc(m.icon), names, ID, uca_esc(sh_word(m.program).replace("%", "%%")), uca_esc(MARK),
        ";".join(patterns_any_case()))
    end = text.rfind("</actions>")
    if end >= 0:
        line_start = text.rfind("\n", 0, end) + 1
        if text[line_start:end].strip():
            text = text[:end] + block + text[end:]
        else:
            text = text[:line_start] + block + text[line_start:]
    else:
        text, n = re.subn(r"<actions\s*/>", lambda _: "<actions>\n" + block + "</actions>", text, count=1)
        if not n:
            raise ValueError("no <actions> element")
    after = uca_parse(text)
    if [i for i in after if i != ID] != before or after.count(ID) != 1:
        raise ValueError("adding the action would change other actions")
    write(path, text, shared=True)
    return [path]


def thunar_remove():
    path = uca_path()
    if not path.is_file():
        return []
    text = path.read_bytes().decode("utf-8")
    if MARK not in text:
        return []
    ids = uca_parse(text)
    new, count = UCA_ACTION.subn("", text)
    if not count and ID not in ids:
        return []
    if count != ids.count(ID) or uca_parse(new) != [i for i in ids if i != ID]:
        raise ValueError("could not take the action out alone")
    write(path, new, shared=True)
    return [path]


# COSMIC Files keeps its actions in one RON list; ours sits between two comment lines.

COSMIC_BEGIN = "    // " + ID
COSMIC_END = COSMIC_BEGIN + " end"


def cosmic_without_action(text):
    # Consume just the newline we inserted, preserving compact lists, blank lines and CRLF.
    start = "\n" + COSMIC_BEGIN + "\n"
    end = "\n" + COSMIC_END + "\n"
    if COSMIC_BEGIN not in text:
        return text
    if text.count(start) != 1 or text.count(end) != 1 or text.index(start) >= text.index(end):
        raise ValueError("incomplete COSMIC action markers")
    first, last = text.index(start), text.index(end)
    body = text[first + len(start):last]
    if body.count("steps:") != 1 or " --gui %f" not in body:
        raise ValueError("unrecognized COSMIC action")
    return text[:first] + text[last + len(end):]


def cosmic_path():
    return config_home() / "cosmic/com.system76.CosmicFiles/v1/context_actions"


def ron_string(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ") + '"'


def cosmic_install(m):
    path = cosmic_path()
    text = path.read_bytes().decode("utf-8") if path.is_file() else "[\n]\n"
    text = cosmic_without_action(text)
    start = re.match(r"\s*\[", text)
    if not start or not text.rstrip().endswith("]"):
        raise ValueError("it is not a list")
    block = ("%s\n    (\n        name: %s,\n        confirm: false,\n        selection: Files,\n"
             "        steps: [\n            %s,\n        ],\n    ),\n%s\n") % (
        COSMIC_BEGIN, ron_string(m.label()), ron_string(sh_word(m.program) + " --gui %f"), COSMIC_END)
    text = text[:start.end()] + "\n" + block + text[start.end():]
    write(path, text, shared=True)
    return [path]


def cosmic_remove():
    path = cosmic_path()
    if not path.is_file():
        return []
    text = path.read_bytes().decode("utf-8")
    new = cosmic_without_action(text)
    if new == text:
        return []
    write(path, new, shared=True)
    return [path]


def file_managers():
    """(name, found, install, remove) for each way."""
    entries = [
        ("Open With", lambda: True, desktop_install, lambda: remove_registration(desktop_path())),
        ("Plug-in file types", lambda: True, mime_install, lambda: remove_registration(mime_path())),
        ("Custom command", lambda: True, command_install,
         lambda: [command_path()] if remove_file(command_path()) else []),
        ("Dolphin, Konqueror, Krusader", lambda: have("dolphin", "konqueror", "krusader"), kde_install,
         lambda: [p for p in kde_paths() if remove_file(p)]),
        ("GNOME Files", lambda: have("nautilus"), nautilus_install, nautilus_remove),
        ("Nemo", lambda: have("nemo"), nemo_install, lambda: [p for p in nemo_paths() if remove_file(p)]),
        ("PCManFM, PCManFM-Qt, Caja with caja-actions",
         lambda: have("pcmanfm", "pcmanfm-qt") or (have("caja") and caja_actions()), fma_install,
         lambda: [p for p in fma_paths() if remove_file(p)]),
        ("Caja (Scripts menu)", lambda: have("caja") and not caja_actions(),
         lambda m: script_install(m, "caja", "CAJA_SCRIPT_SELECTED_FILE_PATHS"),
         lambda: script_dir_remove(script_dirs()["caja"])),
        ("Xfe", lambda: have("xfe"), lambda m: script_install(m, "xfe"),
         lambda: script_dir_remove(script_dirs()["xfe"])),
        ("ROX-Filer", lambda: have("rox", "rox-filer", "ROX-Filer"), lambda m: script_install(m, "rox"),
         lambda: script_dir_remove(script_dirs()["rox"])),
        ("Thunar", lambda: have("thunar", "Thunar"), thunar_install, thunar_remove),
        ("elementary Files", lambda: have("io.elementary.files", "pantheon-files"), contractor_install,
         lambda: [p for p in contractor_paths() if remove_file(p, 1)]),
        ("Deepin file manager", lambda: have("dde-file-manager"), deepin_install,
         lambda: [p for p in deepin_paths() if remove_file(p, 3)]),
        ("COSMIC Files", lambda: have("cosmic-files"), cosmic_install, cosmic_remove),
    ]
    for key, path in terminal_paths().items():
        entries.append((key, lambda k=key: have(k), lambda m, k=key: terminal_install(m, k),
                        lambda p=path: [p] if remove_file(p) else []))
    return entries


def install(menu, everything):
    out = []
    for name, found, add, take in file_managers():
        try:
            if everything or found():
                for path in add(menu):
                    out.append(f"{name}: {path}")
            else:
                take()
        except (OSError, ValueError, UnicodeError, ET.ParseError) as exc:
            out.append(f"{name}: left alone ({exc})")
    return out


def remove():
    out = []
    for name, _found, _add, take in file_managers():
        try:
            for path in take():
                out.append(f"{name}: {path}")
        except (OSError, ValueError, UnicodeError, ET.ParseError) as exc:
            out.append(f"{name}: left alone ({exc})")
    return out


def status():
    out = []
    paths = kde_paths() + nautilus_paths() + nemo_paths() + fma_paths() + contractor_paths() + deepin_paths()
    paths += [desktop_path(), mime_path(), command_path(), *terminal_paths().values()]
    out += [str(path) for path in paths if ours(path)]
    for folder in script_dirs().values():
        try:
            out += [str(p) for p in scripts_in(folder)]
        except OSError:
            pass
    for path, marker in ((uca_path(), MARK), (cosmic_path(), COSMIC_BEGIN)):
        try:
            if marker in path.read_text(encoding="utf-8", errors="replace"):
                out.append(str(path))
        except OSError:
            pass
    return out


def main(argv):
    if argv[:1] == ["exec"] and len(argv) == 2:
        if not os.path.isabs(argv[1]) or any(c in argv[1] for c in "\r\n"):
            sys.exit("file_menus.py: expected an absolute path without line breaks")
        print(desktop_exec(argv[1]))
        return
    if argv[:1] == ["install"] and len(argv) >= 2:
        program = argv[1]
        opts = {"--name": "Install in Premiere", "--name-tr": "Premiere’e kur", "--icon": "system-software-install"}
        everything = False
        rest = argv[2:]
        while rest:
            if rest[0] == "--all":
                everything, rest = True, rest[1:]
            elif rest[0] in opts and len(rest) > 1:
                opts[rest[0]], rest = rest[1], rest[2:]
            else:
                sys.exit(__doc__)
        if not os.path.isabs(program):
            sys.exit("file_menus.py: PROGRAM must be an absolute path")
        if any(c in value for value in [program, *opts.values()] for c in "\r\n"):
            sys.exit("file_menus.py: line breaks in menu options are not supported")
        lines = install(Menu(program, opts["--name"], opts["--name-tr"], opts["--icon"]), everything)
    elif argv[:1] in (["remove"], ["status"]) and len(argv) <= 2:
        # A newer installation may have taken over the file manager actions.
        path = desktop_path()
        if len(argv) == 2 and ours(path):
            expected = "Exec=" + desktop_exec(argv[1]) + " --gui %f"
            if expected not in path.read_text(encoding="utf-8", errors="replace").splitlines():
                return
        lines = remove() if argv[0] == "remove" else status()
    else:
        sys.exit(__doc__)
    for line in lines:
        print(line)
    if argv[0] == "remove" and any(": left alone (" in line for line in lines):
        sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1:])
