#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks scripts/file_menus.py in temporary folders: the right-click action of each file manager starts the installer
# with exactly "--gui FILE" when its command line is parsed the way that file manager parses it (with GLib's parsers
# where PyGObject is installed), the action shows for plug-in files and not for others, Thunar's and COSMIC's shared
# files keep the user's own actions byte for byte, only the file managers found get an action, and remove takes away
# only what is ours.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export XDG_DATA_HOME="$tmp/data" XDG_CONFIG_HOME="$tmp/config" XDG_CONFIG_DIRS="$tmp/sysconfig" LANG=C.UTF-8
unset LANGUAGE LC_ALL LC_MESSAGES
export HOME="$tmp" XDG_CACHE_HOME="$tmp/cache" XDG_RUNTIME_DIR="$tmp/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"
mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CONFIG_DIRS" "$tmp/İ dir 90% it's \$x"
program="$tmp/İ dir 90% it's \$x/install_plugin.sh"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > "%s/argv.txt"\n' "$tmp" > "$program"
chmod 755 "$program"
tool() { python3 -I scripts/file_menus.py "$@"; }

# a user's own actions in Thunar and COSMIC, which must come back unchanged
mkdir -p "$XDG_CONFIG_HOME/Thunar" "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1"
cat > "$XDG_CONFIG_HOME/Thunar/uca.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!-- my actions -->
<actions>
<action>
	<icon>utilities-terminal</icon>
	<name>Open Terminal Here</name>
	<name xml:lang="tr">Uçbirimi Burada Aç</name>
	<unique-id>1689425732000-1</unique-id>
	<command>exo-open --working-directory %f --launch TerminalEmulator</command>
	<description>Example for a custom action &amp; more</description>
	<patterns>*</patterns>
	<startup-notify/>
	<directories/>
</action>
</actions>
EOF
cat > "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1/context_actions" <<'EOF'
[
    (
        name: "Mine",
        selection: Any,
        steps: ["echo %f"],
    ),
]
EOF
cp "$XDG_CONFIG_HOME/Thunar/uca.xml" "$tmp/uca.orig"
cp "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1/context_actions" "$tmp/cosmic.orig"

tool install "$program" --all > "$tmp/out.txt"
test "$(grep -c "left alone" "$tmp/out.txt" || true)" = 0
tool install "$program" --all > /dev/null  # a second time changes nothing
test "$(grep -c '<unique-id>premierenux-install</unique-id>' "$XDG_CONFIG_HOME/Thunar/uca.xml")" = 1
test "$(grep -c '// premierenux-install end' "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1/context_actions")" = 1
test "$(stat -c %a "$XDG_DATA_HOME/kio/servicemenus/premierenux-install.desktop")" = 755
test "$(stat -c %a "$XDG_DATA_HOME/kservices5/ServiceMenus/premierenux-install.desktop")" = 755
test "$(tool status | wc -l)" -ge 17
test -z "$(tool status "$tmp/another-install")"
tool remove "$tmp/another-install"
if command -v desktop-file-validate > /dev/null; then
    desktop-file-validate "$XDG_DATA_HOME/applications/premierenux-plugin.desktop"
fi

python3 -I - "$tmp" "$program" <<'EOF'
"""Each action, parsed as its file manager parses it, must start the program with --gui FILE."""
import os, re, runpy, shlex, shutil, subprocess, sys, time, types, warnings, xml.etree.ElementTree as ET
warnings.simplefilter("ignore")
from pathlib import Path
tmp, program = Path(sys.argv[1]), sys.argv[2]
data, config = tmp / "data", tmp / "config"
FILE = str(tmp / "My İ dir" / "Plug'in 100% $(x) %f \"q\".ZXP")
Path(FILE).parent.mkdir(); Path(FILE).write_bytes(b"PK\3\4")
try:
    import gi
    from gi.repository import GLib, Gio, GObject
except (ImportError, ValueError):
    GLib = None
fails = []

def got(label, expect=None):
    argv = tmp / "argv.txt"
    for _ in range(50):
        if argv.exists():
            break
        time.sleep(0.1)
    args = argv.read_text().split("\n")[:-1] if argv.exists() else None
    if argv.exists():
        argv.unlink()
    if args != ["--gui", expect or FILE]:
        fails.append(f"{label}: {args!r}")

def keyfile(path, group, key):
    """A GKeyFile string value (\\s \\n \\t \\r \\\\ escapes)."""
    for line in path.read_text().splitlines():
        if line.startswith("["):
            current = line.strip("[]")
        elif "=" in line and not line.startswith("#") and current == group and line.split("=", 1)[0] == key:
            return re.sub(r"\\(.)", lambda m: {"s": " ", "n": "\n", "t": "\t", "r": "\r"}.get(m[1], m[1]), line.split("=", 1)[1])
    raise KeyError(key)

def expand(cmd, codes):
    out, i = "", 0
    while i < len(cmd):
        if cmd[i] == "%" and i + 1 < len(cmd):
            out += "%" if cmd[i + 1] == "%" else codes.get(cmd[i + 1], "")
            i += 2
        else:
            out += cmd[i]
            i += 1
    return out

def quote(s):
    return GLib.shell_quote(s) if GLib else shlex.quote(s)

def shell_split(s):
    """Words as g_shell_parse_argv and the desktop entry spec take them: in double quotes a backslash escapes
    $ ` " \\ only; single quotes are literal; outside quotes a backslash escapes any character."""
    words, word, i, quote_char, started = [], "", 0, None, False
    while i < len(s):
        c = s[i]
        if quote_char == "'":
            if c == "'":
                quote_char = None
            else:
                word += c
        elif quote_char == '"':
            if c == "\\" and i + 1 < len(s) and s[i + 1] in '$`"\\':
                word += s[i + 1]
                i += 1
            elif c == '"':
                quote_char = None
            else:
                word += c
        elif c in "'\"":
            quote_char, started = c, True
        elif c == "\\" and i + 1 < len(s):
            word, started, i = word + s[i + 1], True, i + 1
        elif c in " \t\n":
            if started:
                words.append(word)
            word, started = "", False
        else:
            word, started = word + c, True
        i += 1
    if started:
        words.append(word)
    return words

def split(s):
    return GLib.shell_parse_argv(s)[1] if GLib else shell_split(s)

def desktop(exec_line, label):
    """A desktop entry's Exec (KDE, Contractor, Deepin): with GLib's launcher, else by the spec."""
    if GLib:
        k = GLib.KeyFile()
        k.set_string("Desktop Entry", "Type", "Application")
        k.set_string("Desktop Entry", "Name", "x")
        k.set_string("Desktop Entry", "Exec", exec_line)
        Gio.DesktopAppInfo.new_from_keyfile(k).launch([Gio.File.new_for_path(FILE)], None)
    else:
        subprocess.run([FILE if w == "%f" else w.replace("%%", "%") for w in shell_split(exec_line)])
    got(label)

app = data / "applications/premierenux-plugin.desktop"
desktop(keyfile(app, "Desktop Entry", "Exec"), "Open With")
assert "NoDisplay=true" not in app.read_text()
assert set(keyfile(app, "Desktop Entry", "MimeType").strip(";").split(";")) == {
    "application/x-adobe-zxp", "application/x-adobe-ccx", "application/x-adobe-aex", "application/x-adobe-prm",
    "application/x-vst3"}
if GLib:
    installed = Gio.DesktopAppInfo.new_from_filename(str(app))
    assert installed.should_show()
    if shutil.which("update-desktop-database") and shutil.which("update-mime-database"):
        for suffix in ("zxp", "ccx", "aex", "prm", "vst3"):
            kind = Gio.content_type_guess("Test." + suffix.upper(), None)[0]
            assert kind == "application/" + ("x-vst3" if suffix == "vst3" else "x-adobe-" + suffix), kind
            assert "premierenux-plugin.desktop" in [a.get_id() for a in Gio.AppInfo.get_all_for_type(kind)], kind
        assert "premierenux-plugin.desktop" not in [a.get_id() for a in Gio.AppInfo.get_all_for_type("application/zip")]

for p in ("kio/servicemenus", "kservices5/ServiceMenus"):
    desktop(keyfile(data / p / "premierenux-install.desktop", "Desktop Action premierenuxInstall", "Exec"), p)
desktop(keyfile(data / "contractor/premierenux-install.contract", "Contractor Entry", "Exec"), "contractor")
desktop(keyfile(data / "deepin/dde-file-manager/context-menus/premierenux-install.conf",
                "Menu Action PremiereNuxInstall", "Exec"), "deepin")
fma = data / "file-manager/actions/premierenux-install.desktop"
cmd = keyfile(fma, "X-Action-Profile premierenux_install", "Exec")
subprocess.run(split(expand(cmd, {"f": quote(FILE)}))); got("file-manager/actions")
assert keyfile(fma, "X-Action-Profile premierenux_install", "SelectionCount") == "=1"
assert keyfile(fma, "X-Action-Profile premierenux_install", "Matchcase") == "false"
assert "*.ZIP" in keyfile(fma, "X-Action-Profile premierenux_install", "Basenames").split(";")
nemo = data / "nemo/actions/premierenux-install.nemo_action"
assert keyfile(nemo, "Nemo Action", "Quote") == "double" and keyfile(nemo, "Nemo Action", "Selection") == "s"
cmd = keyfile(nemo, "Nemo Action", "Exec")
subprocess.run(split(expand(cmd, {"F": '"' + re.sub(r'(["\\])', r"\\\1", FILE) + '"'}))); got("nemo")
root = ET.parse(config / "Thunar/uca.xml").getroot()
ours = [a for a in root.findall("action") if a.findtext("unique-id") == "premierenux-install"]
assert len(ours) == 1 and len(root.findall("action")) == 2
subprocess.run(["/bin/sh", "-c", expand(ours[0].findtext("command"), {"f": quote(FILE)})]); got("thunar")
patterns = ours[0].findtext("patterns").split(";")
assert {"*.zxp", "*.ZXP", "*.Zxp", "*.zXp", "*.vst3", "*.VST3"} <= set(patterns), patterns
assert ours[0].find("other-files") is not None and ours[0].find("directories") is not None
text = (config / "cosmic/com.system76.CosmicFiles/v1/context_actions").read_text()
assert text.lstrip().startswith("[") and 'name: "Mine"' in text
step = re.sub(r"\\(.)", r"\1", re.search(r'steps: \[\n\s*"((?:[^"\\]|\\.)*)"', text)[1])
subprocess.run([FILE if w == "%f" else w for w in shlex.split(step)]); got("cosmic")
for var, folder in (("NAUTILUS_SCRIPT_SELECTED_FILE_PATHS", data / "nautilus/scripts"),
                    ("CAJA_SCRIPT_SELECTED_FILE_PATHS", config / "caja/scripts")):
    if not folder.exists():  # nautilus-python is installed
        continue
    script = next(folder.iterdir())
    subprocess.run([str(script)], env=dict(os.environ, **{var: FILE + "\n"}), check=True); got(var)
    subprocess.run([str(script)], env=dict(os.environ, **{var: str(tmp / "notes.txt") + "\n"}), check=True)
    time.sleep(0.3)
    if (tmp / "argv.txt").exists():
        fails.append(var + " ran for a .txt file")
        (tmp / "argv.txt").unlink()
for folder in (config / "xfe/scripts", config / "rox.sourceforge.net/SendTo"):
    script = folder / "Install in Premiere"
    subprocess.run([script, FILE], check=True)
    got(str(script))
    subprocess.run([script, FILE, FILE], check=True)
    assert not (tmp / "argv.txt").exists()
    package = tmp / "PanEl.VsT3"
    package.mkdir(exist_ok=True)
    subprocess.run([script, package.name], cwd=tmp, check=True)
    got(str(script), str(package))
custom = data / "file-manager/scripts/premierenux-install"
subprocess.run([custom, Path(FILE).as_uri()], check=True)
got("custom file URI")
subprocess.run([custom, Path(FILE).as_uri().replace("file://", "file://remote")], check=True)
assert not (tmp / "argv.txt").exists()
for suffix in ("ZiP", "7z", "rAR", "EXE", "MsI", "prm", "Aex", "VST3", "cCx", "ZxP"):
    package = tmp / ("-test name." + suffix)
    package.touch()
    subprocess.run([custom, package.name], cwd=tmp, check=True)
    got("custom " + suffix, str(package))
folder = tmp / "not an archive.zip"
folder.mkdir()
unsupported = tmp / "notes.txt"
unsupported.touch()
for bad in (folder, unsupported):
    subprocess.run([custom, bad], check=True)
    assert not (tmp / "argv.txt").exists()
subprocess.run([config / "nnn/plugins/premierenux-install", Path(FILE).name, Path(FILE).parent, "-"], check=True)
got("nnn")
fake = types.ModuleType("ranger.api.commands")
fake.Command = object
sys.modules["ranger.api.commands"] = fake
ranger = runpy.run_path(str(config / "ranger/plugins/premierenux_install.py"))["premierenux_install"]()
ranger.fm = types.SimpleNamespace(thisfile=types.SimpleNamespace(path=FILE),
                                  execute_command=lambda argv, flags: subprocess.run(argv, check=True))
ranger.execute()
got("ranger")
if shutil.which("lua"):
    # Stub Yazi's objects and check the exact strings passed to its Command API.
    subprocess.run(["lua", "-", config / "yazi/plugins/premierenux-install.yazi/main.lua", program, FILE], input="""
        ya = {sync = function(f) return f end}
        cx = {active = {current = {hovered = {url = arg[3]}}}}
        local done = false
        function Command(p)
            assert(p == arg[2])
            return {arg = function(self, a)
                assert(#a == 2 and a[1] == "--gui" and a[2] == arg[3])
                return {status = function() done = true end}
            end}
        end
        dofile(arg[1]).entry()
        assert(done)
    """, text=True, check=True)
if GLib:
    # the nautilus-python extension, with a stand-in for the Nautilus namespace
    class MenuItem:
        def __init__(self, name, label):
            self.label, self.handler = label, None
        def connect(self, _signal, handler, *args):
            self.handler = (handler, args)
    fake = types.ModuleType("gi.repository.Nautilus")
    fake.MenuProvider, fake.MenuItem = type("MenuProvider", (), {}), MenuItem
    sys.modules["gi.repository.Nautilus"] = gi.repository.Nautilus = fake
    sys.path.insert(0, str(data / "nautilus-python/extensions"))
    import premierenux_install as ext
    class Info:
        def __init__(self, path, folder=False):
            self.path, self.folder = path, folder
        def get_activation_uri(self):
            return Gio.File.new_for_path(self.path).get_uri()
        get_uri = get_activation_uri
        def is_directory(self):
            return self.folder
    menu = ext.PremiereNuxInstallMenu()
    bundle = tmp / "Synth.vst3"
    bundle.mkdir()
    for args, expect in (((None, [Info(FILE)]), FILE), (([Info(FILE)],), FILE), (([Info(str(bundle), True)],), str(bundle))):
        items = menu.get_file_items(*args)
        assert len(items) == 1 and items[0].label == "Install in Premiere"
        items[0].handler[0](items[0], *items[0].handler[1])
        got("nautilus %d" % len(args), expect)
    assert menu.get_file_items([Info(str(tmp / "a.zip"), True)]) == []
    assert menu.get_file_items([Info(str(tmp / "notes.txt"))]) == []
    assert menu.get_file_items([Info(FILE), Info(FILE)]) == []
else:
    print("file_menus: the nautilus-python extension and GLib's parsers skipped (no PyGObject)")
if fails:
    sys.exit("FAILED: " + "; ".join(fails))
EOF

# remove: our actions go, the user's actions come back byte for byte, other files and folders stay
mkdir -p "$XDG_DATA_HOME/kio/servicemenus"
echo "[Desktop Entry]" > "$XDG_DATA_HOME/kio/servicemenus/mine.desktop"
tool remove > /dev/null
cmp "$tmp/uca.orig" "$XDG_CONFIG_HOME/Thunar/uca.xml"
cmp "$tmp/cosmic.orig" "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1/context_actions"
test -z "$(tool status)"
[ -f "$XDG_DATA_HOME/kio/servicemenus/mine.desktop" ]
[ ! -e "$XDG_DATA_HOME/nemo" ] && [ ! -e "$XDG_DATA_HOME/contractor" ] && [ ! -e "$XDG_DATA_HOME/deepin" ]
[ -d "$XDG_DATA_HOME" ]

# Preserve private config permissions, compact entries, CRLF and the absence of a final newline.
uca="$XDG_CONFIG_HOME/Thunar/uca.xml"
cosmic="$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1/context_actions"
printf '<actions>\r\n<action><unique-id>mine</unique-id></action></actions>' > "$uca"
printf '[(name: "Mine", selection: Any, steps: ["echo %%f"])]' > "$cosmic"
chmod 600 "$uca" "$cosmic"
cp "$uca" "$tmp/compact-uca"
cp "$cosmic" "$tmp/compact-cosmic"
tool install "$program" --all > /dev/null
tool install "$program" --all > /dev/null
tool remove > /dev/null
test "$(stat -c %a "$uca")" = 600
test "$(stat -c %a "$cosmic")" = 600
cmp "$tmp/compact-uca" "$uca"
cmp "$tmp/compact-cosmic" "$cosmic"

# A script sharing a translated name, a symlink and an unrelated Thunar action must all survive.
mkdir -p "$XDG_DATA_HOME/nemo/actions" "$XDG_CONFIG_HOME/xfe/scripts"
mine="$XDG_CONFIG_HOME/xfe/scripts/Install in Premiere"
link="$XDG_DATA_HOME/nemo/actions/premierenux-install.nemo_action"
echo "user script" > "$mine"
ln -s "$mine" "$link"
printf '<actions><action><unique-id>premierenux-install</unique-id></action></actions>' > "$uca"
cp "$uca" "$tmp/collision"
tool install "$program" --all > "$tmp/collisions"
for name in Thunar Nemo Xfe; do grep -q "^$name: left alone" "$tmp/collisions"; done
tool remove > /dev/null
test -L "$link"
grep -qx "user script" "$mine"
cmp "$tmp/collision" "$uca"
rm "$mine" "$link"

# a broken uca.xml is left as it is
echo "<actions><action>" > "$XDG_CONFIG_HOME/Thunar/uca.xml"
cp "$XDG_CONFIG_HOME/Thunar/uca.xml" "$tmp/broken"
tool install "$program" --all | grep -q "^Thunar: left alone"
cmp "$tmp/broken" "$XDG_CONFIG_HOME/Thunar/uca.xml"
tool remove > /dev/null

# a new uca.xml starts from the system's, so that its actions stay
rm "$XDG_CONFIG_HOME/Thunar/uca.xml"
mkdir -p "$XDG_CONFIG_DIRS/Thunar"
cp "$tmp/uca.orig" "$XDG_CONFIG_DIRS/Thunar/uca.xml"
tool install "$program" --all > /dev/null
grep -q "Open Terminal Here" "$XDG_CONFIG_HOME/Thunar/uca.xml"
grep -q "premierenux-install" "$XDG_CONFIG_HOME/Thunar/uca.xml"
tool remove > /dev/null

# without --all, only the file managers that are found: here a Nemo and nothing else (Thunar has no uca.xml)
tool install "$program" --all > /dev/null
rm -rf "$XDG_CONFIG_HOME/Thunar" "$XDG_CONFIG_DIRS/Thunar"
mkdir -p "$tmp/bin"
printf '#!/bin/sh\n' > "$tmp/bin/nemo"
chmod 755 "$tmp/bin/nemo"
PATH="$tmp/bin" "$(command -v python3)" -I scripts/file_menus.py install "$program" > "$tmp/out.txt"
grep -q "^Nemo:" "$tmp/out.txt"
tool status > "$tmp/status.txt"
test "$(wc -l < "$tmp/status.txt")" = 4
grep -q "nemo/actions/premierenux-install.nemo_action$" "$tmp/status.txt"
grep -q "Mine" "$XDG_CONFIG_HOME/cosmic/com.system76.CosmicFiles/v1/context_actions"

# Without any detected file manager, keep Open With and its MIME package. Leave archive defaults intact.
printf '[Default Applications]\napplication/zip=example.desktop;\n' > "$XDG_CONFIG_HOME/mimeapps.list"
cp "$XDG_CONFIG_HOME/mimeapps.list" "$tmp/defaults"
rm "$tmp/bin/nemo"
PATH="$tmp/bin" "$(command -v python3)" -I scripts/file_menus.py install "$program" > /dev/null
test "$(tool status | wc -l)" = 3
test -f "$XDG_DATA_HOME/applications/premierenux-plugin.desktop"
cmp "$tmp/defaults" "$XDG_CONFIG_HOME/mimeapps.list"
tool remove > /dev/null

# the labels follow the language: Turkish names in the files, the Turkish label for a Turkish session
tool install "$program" --all > /dev/null
grep -qx "Name\[tr\]=Premiere’e kur" "$XDG_DATA_HOME/kio/servicemenus/premierenux-install.desktop"
grep -q 'xml:lang="tr">Premiere’e kur<' "$XDG_CONFIG_HOME/Thunar/uca.xml"
LANG=tr_TR.UTF-8 tool install "$program" --all > /dev/null
[ -x "$XDG_DATA_HOME/nautilus/scripts/Premiere’e kur" ] && [ ! -e "$XDG_DATA_HOME/nautilus/scripts/Install in Premiere" ] \
    || ! [ -e "$XDG_DATA_HOME/nautilus/scripts" ]
tool remove > /dev/null
test -z "$(tool status)"
if tool install relative/path 2> /dev/null; then exit 1; fi
echo "File manager action tests passed"
