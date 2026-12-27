#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Extension and plug-in packages on a made-up prefix, without Wine. install_plugin.sh installs .zxp, .ccx and .vst3
# packages in place (also from an archive), refuses one that is not for this Premiere or that has a path outside its
# folder, replaces an older version, lists, removes and restores. premiere_extensions.py check finds the extensions that
# need PlayerDebugMode (no signature, a changed file, a file that the signature does not list, a refusal in CEP's log)
# and enters a UXP plug-in that the user's list of UXP plug-ins leaves out.
set -eu
cd "$(dirname "$0")/.."
command -v python3 > /dev/null 2>&1 || { echo "premiere_extensions: skipped (no python3)"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
export WINEPREFIX="$t/home/wineprefix" PRNUX_CONFIG=/nonexistent WINE_BIN_DIR="$t/runner/bin" PP_DIR="$t/pp"
export USER=tester PYTHONDONTWRITEBYTECODE=1
unset PRNUX_PLUGIN_LOCK
drive="$WINEPREFIX/drive_c"
u="$drive/users/tester"
cep="$drive/Program Files (x86)/Common Files/Adobe/CEP/extensions"
uxp="$u/AppData/Roaming/Adobe/UXP"
vst3="$drive/Program Files/Common Files/VST3"
backups="$t/home/plugin-backups"
pkg="$t/pkg"
mkdir -p "$u/AppData/Roaming" "$u/AppData/Local/Temp" "$WINE_BIN_DIR" "$PP_DIR/AMT" "$pkg"
printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/system.reg"
reg_debug() { # the user.reg of the prefix, with PlayerDebugMode $1 (none for -)
    {
        printf 'WINE REGISTRY Version 2\n\n[Software\\\\Adobe\\\\CSXS.12] 1797396458\n#time=1dd8d1893640c36\n'
        printf '"LogLevel"="1"\n'
        [ "$1" = - ] || printf '"PlayerDebugMode"="%s"\n' "$1"
        printf '\n[Software\\\\Adobe\\\\Other] 1797396458\n"PlayerDebugMode"="1"\n\n'
    } > "$WINEPREFIX/user.reg"
}
reg_debug -
printf '<Data key="ProductVersion">27.0.1</Data>\n' > "$PP_DIR/AMT/application.xml"
tool=scripts/install_plugin.sh
ok() { "$@" > "$t/out" 2>&1 || { echo "FAIL: $*"; cat "$t/out"; exit 1; }; }
fails() { if "$@" > "$t/out" 2>&1; then echo "FAIL, expected a refusal: $*"; cat "$t/out"; exit 1; fi; }
says() { grep -qF -- "$1" "$t/out" || { echo "FAIL: no \"$1\" in:"; cat "$t/out"; exit 1; }; }
check() { # runs the launcher's check; $1 is its exit status, 0 when it wrote the .reg file
    rm -f "$t/reg"
    local rc=0
    python3 -I scripts/premiere_extensions.py check "$WINEPREFIX" "$PP_DIR" "$t/reg" "$t/cache.json" > "$t/out" 2>&1 \
        || rc=$?
    [ "$rc" = "$1" ] || { echo "FAIL: check exited with $rc, expected $1"; cat "$t/out"; exit 1; }
}
backup_of() { sed -n 's/^Backup[^/]*\(\/.*\)$/\1/p' "$t/out" | head -n 1 | sed 's/ (--restore.*//'; }

# packages: CEP extensions (.zxp) with or without a signature, UXP plug-ins (.ccx), PlugPlug.dll of CEP 12.2
cat > "$t/make.py" <<'PY'
import base64, hashlib, json, struct, sys, zipfile
kind, out = sys.argv[1], sys.argv[2]
opt = dict(a.split("=", 1) for a in sys.argv[3:])
if kind in ("plugplug", "premiere"):
    # A minimal PE with a resource section on a non-page-aligned boundary.
    # Deliberately distinct file and product versions exercise both fields.
    data = bytearray(2048)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 60, 128)
    struct.pack_into("<4sHH", data, 128, b"PE\0\0", 0x8664, 1)
    struct.pack_into("<H", data, 148, 240)
    struct.pack_into("<8s8xII", data, 392, b".rsrc", 512, 1024)
    struct.pack_into("<3H", data, 1056, 92, 52, 0)
    data[1062:1094] = "VS_VERSION_INFO\0".encode("utf-16-le")
    struct.pack_into("<6I", data, 1096, 0xfeef04bd, 0x10000, (12 << 16) | 2, 1,
                     (26 << 16) | 5, (2 << 16) | 5)
    with open(out, "wb") as f:
        f.write(data)
elif kind == "zxp":
    bundle, version = opt["id"], opt.get("version", "1.0.0")
    files = {"mimetype": b"application/vnd.adobe.air-ucf-package+zip",
             "CSXS/manifest.xml": ("""<?xml version="1.0" encoding="UTF-8"?>
<ExtensionManifest Version="7.0" ExtensionBundleId="%s" ExtensionBundleVersion="%s" ExtensionBundleName="%s">
  <ExtensionList><Extension Id="%s.panel" Version="%s"/></ExtensionList>
  <ExecutionEnvironment>
    <HostList><Host Name="%s" Version="%s"/></HostList>
    <RequiredRuntimeList><RequiredRuntime Name="CSXS" Version="%s"/></RequiredRuntimeList>
  </ExecutionEnvironment>
</ExtensionManifest>
""" % (bundle, version, opt.get("name", "Test"), bundle, version, opt.get("host", "PPRO"),
       opt.get("range", "[22.0,99.9]"), opt.get("csxs", "9.0"))).encode(),
             "index.html": b"<html>" + version.encode() + b"</html>", "js/main.js": b"var x = 1;"}
    with zipfile.ZipFile(out, "w") as z:
        for name, data in files.items():
            z.writestr(name, data)
        if opt.get("signed"):
            refs = "".join('<Reference URI="%s"><DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>'
                           '<DigestValue>%s</DigestValue></Reference>' % (n, base64.b64encode(
                               hashlib.sha256(d).digest()).decode()) for n, d in files.items())
            z.writestr("META-INF/signatures.xml", '<signatures><Signature xmlns="http://www.w3.org/2000/09/xmldsig#">'
                       '<SignedInfo><Reference URI="#PackageContents"><DigestValue>x</DigestValue></Reference>'
                       '</SignedInfo><Object><Manifest Id="PackageContents">%s</Manifest></Object></Signature>'
                       '</signatures>' % refs)
        if opt.get("evil"):
            z.writestr("../../outside.txt", b"x")
elif kind == "ccx":
    host = [{"app": opt.get("app", "premierepro"), "minVersion": opt.get("min", "25.0.0")}]
    man = {"id": opt["id"], "name": opt.get("name", "UXP Test"), "version": opt.get("version", "1.0.0"),
           "manifestVersion": 5, "host": host if opt.get("list") else host[0], "main": "index.html"}
    with zipfile.ZipFile(out, "w") as z:
        z.writestr("manifest.json", json.dumps(man))
        z.writestr("index.html", "<html></html>")
PY
make() { python3 "$t/make.py" "$@"; }
make plugplug "$PP_DIR/PlugPlug.dll"
make premiere "$PP_DIR/Adobe Premiere Pro.exe"
version() { python3 -IB scripts/premiere_extensions.py version "$PP_DIR"; }
[ "$(version)" = 27.0.1 ]
mv "$PP_DIR/AMT/application.xml" "$t/full.xml"
[ "$(version)" = 26.5.2 ]
printf '<Data key="Specifier">premierepro-26.0</Data>\n' > "$PP_DIR/AMT/application.xml"
[ "$(version)" = 26.5.2 ]
rc=0
detected=$(python3 -IB scripts/premiere_extensions.py launch-check "$WINEPREFIX" "$PP_DIR" "$t/reg" 2>"$t/log") || rc=$?
[ "$rc" = 1 ] && [ "$detected" = 26.5.2 ] || exit 1
grep -q 'extensions:' "$t/log"
truncate -s 1350 "$PP_DIR/Adobe Premiere Pro.exe"
[ "$(version)" = 26.0 ]
rm "$PP_DIR/AMT/application.xml"
[ -z "$(version)" ]
mv "$t/full.xml" "$PP_DIR/AMT/application.xml"

# a CEP extension without a signature: installed for all users, and the check turns PlayerDebugMode on for CEP 12
make zxp "$pkg/one.zxp" id=com.test.one name="Test One"
ok "$tool" "$pkg/one.zxp"
says "Installed the extension Test One 1.0.0 (com.test.one) in C:\\Program Files (x86)\\Common Files\\Adobe\\CEP\\extensions\\com.test.one."
says "It has no signature"
[ -f "$cep/com.test.one/CSXS/manifest.xml" ] && [ -f "$cep/com.test.one/js/main.js" ]
[ -z "$(find "$cep" -name '.premierenux-*')" ]
check 0
says "CEP com.test.one 1.0.0: not loaded, no signature"
says "PlayerDebugMode=1 for CSXS.12, for com.test.one"
grep -qx '\[HKEY_CURRENT_USER\\Software\\Adobe\\CSXS.12\]'$'\r' "$t/reg"
grep -q '^"PlayerDebugMode"="1"'$'\r' "$t/reg"
[ "$(grep -c CSXS "$t/reg")" = 1 ]
reg_debug 0
check 0
reg_debug 1
check 1
says "CEP com.test.one 1.0.0: no signature: it opens, PlayerDebugMode is on"
reg_debug -
# CEP version unknown: every version from 9 to 12 gets it
mv "$PP_DIR/PlugPlug.dll" "$PP_DIR/PlugPlug.off"
check 0
[ "$(grep -c CSXS "$t/reg")" = 4 ]
mv "$PP_DIR/PlugPlug.off" "$PP_DIR/PlugPlug.dll"

# a newer version replaces it in place, and --restore brings the old one back (and a second --restore the new one)
make zxp "$pkg/one2.zxp" id=com.test.one version=1.1.0 name="Test One"
ok "$tool" "$pkg/one2.zxp"
says "in place of version 1.0.0"
grep -q 'ExtensionBundleVersion="1.1.0"' "$cep/com.test.one/CSXS/manifest.xml"
b=$(backup_of)
ok "$tool" --restore "$b"
grep -q 'ExtensionBundleVersion="1.0.0"' "$cep/com.test.one/CSXS/manifest.xml"
ok "$tool" --restore "$b"
grep -q 'ExtensionBundleVersion="1.1.0"' "$cep/com.test.one/CSXS/manifest.xml"

# refused, and nothing changed: not for Premiere, not for this Premiere, a newer CEP, a path outside, no manifest
make zxp "$pkg/ae.zxp" id=com.test.ae host=AEFT
fails "$tool" "$pkg/ae.zxp"
says "is not for Premiere: it is for AEFT. Nothing was changed."
make zxp "$pkg/old.zxp" id=com.test.old range="[13.0,24.9]"
fails "$tool" "$pkg/old.zxp"
says "for Premiere [13.0,24.9], and this one is 27.0.1"
make zxp "$pkg/new.zxp" id=com.test.new csxs=13.0
fails "$tool" "$pkg/new.zxp"
says "needs CEP 13.0, and this Premiere has CEP 12"
make zxp "$pkg/evil.zxp" id=com.test.evil evil=1
fails "$tool" "$pkg/evil.zxp"
says "path outside its folder"
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1], "w").writestr("readme.txt", "x")' "$pkg/none.zxp"
fails "$tool" "$pkg/none.zxp"
says "it is not a CEP extension"
[ "$(ls "$cep")" = com.test.one ] && [ ! -e "$t/outside.txt" ] && [ ! -e "$t/home/outside.txt" ]

# a signed extension: as signed, with a changed file, with a file that its signature does not list
make zxp "$pkg/signed.zxp" id=com.test.signed signed=1
ok "$tool" "$pkg/signed.zxp"
if grep -q 'no signature\|differ' "$t/out"; then cat "$t/out"; exit 1; fi
ok "$tool" --list
grep -A1 'Test (com.test.signed) 1.0.0' "$t/out" | grep -q '^     signed$'
# A warm launch leaves the cache alone. Replacement with preserved metadata
# must invalidate the result even for a same-length edit.
check 0
ln "$t/cache.json" "$t/first-cache"
check 0
[ "$t/first-cache" -ef "$t/cache.json" ]
js="$cep/com.test.signed/js/main.js"
printf 'var x = 2;' > "$t/new.js"
touch -r "$js" "$t/new.js"
mv "$t/new.js" "$js"
check 0
says "1 file changed (js/main.js)"
[ ! "$t/first-cache" -ef "$t/cache.json" ]
ok "$tool" --list
says "its files differ from its signature, 1 file changed (js/main.js)"
echo "var x = 1;" | head -c 10 > "$cep/com.test.signed/js/main.js"
echo log > "$cep/com.test.signed/js/debug.log"
ok "$tool" --list
says "1 file not in the signature (js/debug.log)"
check 0
says "for com.test.one, com.test.signed"
rm "$cep/com.test.signed/js/debug.log"
python3 -c 'import json, sys; c = json.load(open(sys.argv[1])); assert c and all(v["state"] in ("signed", "changed") for v in c.values())' "$t/cache.json"
# CEP's log names an extension that it refused: PlayerDebugMode as well
ok "$tool" --remove com.test.one
check 1
printf '2026-12-18 05:23:50:089 : ERROR Signature verification failed for extension com.test.gone.panel\n' \
    > "$u/AppData/Local/Temp/CEP12-PPRO.log"
check 1
printf '2026-12-18 05:23:50:089 : ERROR Signature verification failed for extension com.test.signed.panel\n' \
    > "$u/AppData/Local/Temp/CEP12-PPRO.log"
check 0
says "CEP: com.test.signed was refused at the last start"
says "PlayerDebugMode=1 for CSXS.12, for com.test.signed"
rm "$u/AppData/Local/Temp/CEP12-PPRO.log"
check 1

# --remove: a backup that --restore puts back; nothing of that name; a linked extension stays
ok "$tool" --remove com.test.signed
says "Removed the extension Test 1.0.0 from C:\\Program Files (x86)\\Common Files\\Adobe\\CEP\\extensions\\com.test.signed."
[ ! -e "$cep/com.test.signed" ]
ok "$tool" --restore "$(backup_of)"
[ -f "$cep/com.test.signed/META-INF/signatures.xml" ]
fails "$tool" --remove com.test.nothing
says "Nothing named com.test.nothing is installed"
make zxp "$pkg/linked.zxp" id=com.test.linked
mkdir -p "$t/linked/com.test.linked/CSXS" "$u/AppData/Roaming/Adobe/CEP/extensions"
python3 -c 'import sys, zipfile; open(sys.argv[2], "wb").write(zipfile.ZipFile(sys.argv[1]).read("CSXS/manifest.xml"))' \
    "$pkg/linked.zxp" "$t/linked/com.test.linked/CSXS/manifest.xml"
ln -s "$t/linked/com.test.linked" "$u/AppData/Roaming/Adobe/CEP/extensions/com.test.linked"
fails "$tool" --remove com.test.linked
says "--ext-location"
fails "$tool" "$pkg/linked.zxp"
says "--ext-location"
[ -L "$u/AppData/Roaming/Adobe/CEP/extensions/com.test.linked" ]
rm "$u/AppData/Roaming/Adobe/CEP/extensions/com.test.linked"
# the lock that the launcher holds while Premiere runs
if command -v flock > /dev/null 2>&1; then
    fails flock "$WINEPREFIX.plugins.lock" "$tool" --remove com.test.signed
    [ -d "$cep/com.test.signed" ]
fi

# UXP plug-ins: in the user's External folder; with Adobe's list, entered in it with hostMinVersion
make ccx "$pkg/u1.ccx" id=com.test.uxp name="UXP One"
ok "$tool" "$pkg/u1.ccx"
says "Installed the UXP plug-in UXP One 1.0.0 (com.test.uxp) in C:\\users\\tester\\AppData\\Roaming\\Adobe\\UXP\\Plugins\\External\\com.test.uxp_1.0.0."
[ -f "$uxp/Plugins/External/com.test.uxp_1.0.0/manifest.json" ] && [ ! -e "$uxp/PluginsInfo" ]
ok "$tool" --list
grep -A1 'UXP One (com.test.uxp) 1.0.0' "$t/out" | grep -q 'for the user'
mkdir -p "$uxp/PluginsInfo/v1"
printf '{"plugins":[]}' > "$uxp/PluginsInfo/v1/premierepro.json"
ok "$tool" --list
says "premierepro.json leaves it out: the launcher enters it"
check 1
says "UXP: com.test.uxp 1.0.0 entered in the user's list"
python3 - "$uxp/PluginsInfo/v1/premierepro.json" <<'PY'
import json, sys
p = json.load(open(sys.argv[1]))["plugins"]
assert p == [{"hostMinVersion": "25.0.0", "name": "UXP One", "path": "$localPlugins\\External\\com.test.uxp_1.0.0",
              "pluginId": "com.test.uxp", "status": "enabled", "type": "uxp", "versionString": "1.0.0"}], p
PY
make ccx "$pkg/u2.ccx" id=com.test.uxp name="UXP One" version=1.1.0 min=26.0 list=1
ok "$tool" "$pkg/u2.ccx"
says "in place of version 1.0.0"
[ ! -e "$uxp/Plugins/External/com.test.uxp_1.0.0" ] && [ -d "$uxp/Plugins/External/com.test.uxp_1.1.0" ]
python3 - "$uxp/PluginsInfo/v1/premierepro.json" <<'PY'
import json, sys
p = json.load(open(sys.argv[1]))["plugins"]
assert [(e["versionString"], e["hostMinVersion"], e["path"]) for e in p] == [
    ("1.1.0", "26.0.0", "$localPlugins\\External\\com.test.uxp_1.1.0")], p
PY
make ccx "$pkg/ps.ccx" id=com.test.ps app=PS
fails "$tool" "$pkg/ps.ccx"
says "is not for Premiere: it is for ps"
make ccx "$pkg/later.ccx" id=com.test.later min=28.0
fails "$tool" "$pkg/later.ccx"
says "for Premiere 28.0 and later, and this one is 27.0.1"
ok "$tool" --remove com.test.uxp
[ ! -e "$uxp/Plugins/External/com.test.uxp_1.1.0" ]
grep -q '"plugins":\[\]' "$uxp/PluginsInfo/v1/premierepro.json"
ok "$tool" --restore "$(backup_of)"
grep -q 'com.test.uxp_1.1.0' "$uxp/PluginsInfo/v1/premierepro.json"
# a list that UXP cannot read goes out of the way
printf '{"plugins":' > "$uxp/PluginsInfo/v1/premierepro.json"
check 1
says "premierepro.json is not valid JSON; it is now premierepro.json.unreadable-"
[ ! -e "$uxp/PluginsInfo/v1/premierepro.json" ]

# VST3 plug-ins: a file, a bundle folder, the file in a bundle (its bundle goes), not a Windows plug-in
printf 'MZplain' > "$pkg/Plain.vst3"
ok "$tool" "$pkg/Plain.vst3"
[ "$(cat "$vst3/Plain.vst3")" = MZplain ]
mkdir -p "$pkg/Bundle.vst3/Contents/x86_64-win" "$pkg/Bundle.vst3/Contents/Resources"
printf 'MZbundle' > "$pkg/Bundle.vst3/Contents/x86_64-win/Bundle.vst3"
printf '{}' > "$pkg/Bundle.vst3/Contents/Resources/moduleinfo.json"
ok "$tool" "$pkg/Bundle.vst3"
[ -f "$vst3/Bundle.vst3/Contents/Resources/moduleinfo.json" ]
ok "$tool" "$pkg/Bundle.vst3/Contents/x86_64-win/Bundle.vst3"
says "in place of the one there"
[ "$(cat "$vst3/Bundle.vst3/Contents/x86_64-win/Bundle.vst3")" = MZbundle ]
printf 'ELF' > "$pkg/Linux.vst3"
fails "$tool" "$pkg/Linux.vst3"
says "is not a Windows VST3 plug-in"
ok "$tool" --list
grep -q '^  ok Bundle.vst3$' "$t/out" && grep -q '^  ok Plain.vst3$' "$t/out"

# archives: a package comes before an installer; a VST3 bundle comes whole, without the files of other systems
if command -v 7zz > /dev/null 2>&1 || command -v 7z > /dev/null 2>&1; then
    make zxp "$pkg/panel.zxp" id=com.test.panel signed=1
    python3 - "$pkg" <<'PY'
import sys, zipfile
from pathlib import Path
root = Path(sys.argv[1])
with zipfile.ZipFile(root / "kit.zip", "w") as z:
    z.write(root / "one.zxp", "Kit/Panel.zxp")
    z.writestr("Kit/Setup.exe", b"MZ")
    z.writestr("__MACOSX/Kit/._Panel.zxp", b"x")
with zipfile.ZipFile(root / "vst.zip", "w") as z:
    z.writestr("Arch/Zip.vst3/Contents/x86_64-win/Zip.vst3", b"MZ64")
    z.writestr("Arch/Zip.vst3/Contents/x86-win/Zip.vst3", b"MZ32")
    z.writestr("Arch/Zip.vst3/Contents/Resources/moduleinfo.json", b"{}")
    z.writestr("Arch/Zip.vst3/desktop.ini", b"x")
    z.writestr("Arch/readme.txt", b"x")
with zipfile.ZipFile(root / "empty.zip", "w") as z:
    z.writestr("readme.txt", b"x")

def panel(z, folder="", source="panel.zxp"):
    with zipfile.ZipFile(root / source) as package:
        for name in package.namelist():
            z.writestr(folder + name, package.read(name))

with zipfile.ZipFile(root / "presets.mbr", "w") as z:
    z.writestr("pack.info", b"version = 5.3\r\napps = AE\r\nbadgeText = LEGACY")
with zipfile.ZipFile(root / "presets.zip", "w") as z:
    z.write(root / "presets.mbr", "Presets.mbr")
with zipfile.ZipFile(root / "loose.zip", "w") as z:
    panel(z, "Kit/Panel 4/")
    z.write(root / "presets.mbr", "Packs/Transitions.mbr")
    z.writestr("Kit/PC/settings.reg", "ignore")
    z.writestr("Kit/Adobe Setup.exe", b"MZ")
    z.writestr("__MACOSX/Kit/Panel 4/CSXS/manifest.xml", b"ignore")
with zipfile.ZipFile(root / "root.zip", "w") as z:
    panel(z)
    z.writestr("other.mbr", b"unknown format")
with zipfile.ZipFile(root / "panels.zip", "w") as z:
    panel(z, "One/")
    panel(z, "One/Two/", "ae.zxp")
for archive, name in (("escape", "../outside.txt"), ("case", "INDEX.HTML"), ("link", "link.js")):
    with zipfile.ZipFile(root / (archive + ".zip"), "w") as z:
        panel(z, "Panel/")
        info = zipfile.ZipInfo("Panel/" + name)
        if archive == "link":
            info.external_attr = 0o120777 << 16
        z.writestr(info, "../outside")
PY
    [ "$("$tool" --inspect "$pkg/kit.zip")" = Kit/Panel.zxp ]
    [ "$("$tool" --inspect "$pkg/vst.zip")" = Arch/Zip.vst3 ]
    ok "$tool" "$pkg/vst.zip"
    [ "$(cat "$vst3/Zip.vst3/Contents/x86_64-win/Zip.vst3")" = MZ64 ]
    [ -f "$vst3/Zip.vst3/Contents/Resources/moduleinfo.json" ] && [ -f "$vst3/Zip.vst3/desktop.ini" ]
    [ ! -e "$vst3/readme.txt" ] && [ ! -e "$vst3/Arch" ]
    fails "$tool" "$pkg/empty.zip"
    says "The archive has no plug-in, extension or installer"

    # A loose panel gets the same host, signature and restore checks as a ZXP.
    [ "$("$tool" --inspect "$pkg/loose.zip")" = "Kit/Panel 4/CSXS/manifest.xml" ]
    [ ! -e "$cep/com.test.panel" ]
    ok "$tool" "$pkg/loose.zip"
    says "Installed the extension Test 1.0.0 (com.test.panel)"
    says "After Effects only"
    if grep -q 'PlayerDebugMode' "$t/out"; then cat "$t/out"; exit 1; fi
    [ -f "$cep/com.test.panel/js/main.js" ]
    [ "$(find "$cep/com.test.panel" -type f | wc -l)" = 5 ]
    ok "$tool" --restore "$(backup_of)"
    [ ! -e "$cep/com.test.panel" ]
    fails "$tool" "$pkg/presets.mbr"
    says "After Effects only"
    fails "$tool" "$pkg/presets.zip"
    says "After Effects only"
    fails "$tool" --inspect "$pkg/panels.zip"
    says "One/CSXS/manifest.xml"
    fails "$tool" --member "One/Two/CSXS/manifest.xml" "$pkg/panels.zip"
    says "not for Premiere"
    [ ! -e "$cep/com.test.ae" ]
    ok "$tool" --member "One/CSXS/manifest.xml" "$pkg/panels.zip"
    [ ! -e "$cep/com.test.panel/Two" ]
    ok "$tool" --restore "$(backup_of)"
    fails "$tool" "$pkg/escape.zip"
    says "outside the package"
    fails "$tool" "$pkg/case.zip"
    says "two files named"
    fails "$tool" "$pkg/link.zip"
    says "has a link"
    [ ! -e "$cep/com.test.panel" ]
    ok "$tool" "$pkg/root.zip"
    says "installed separately"
    [ -f "$cep/com.test.panel/CSXS/manifest.xml" ]
    [ ! -e "$cep/com.test.panel/other.mbr" ]

    # The 7z format reports directories via Attributes instead of Folder.
    seven=$(command -v 7zz || command -v 7z)
    (cd "$cep" && "$seven" a "$pkg/panel.7z" com.test.panel > /dev/null)
    ok "$tool" "$pkg/panel.7z"
    says "in place of version 1.0.0"
    [ -f "$cep/com.test.panel/js/main.js" ]
fi
[ -z "$(find "$drive" -name '.premierenux-new-*')" ]
grep -qx 'WINE REGISTRY Version 2' "$WINEPREFIX/system.reg"
echo "Extension and plug-in package tests passed"
