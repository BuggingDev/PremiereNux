#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Use the production writers to prepare an isolated profile, then test the read-only checks.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
if ! command -v cc >/dev/null; then echo 'native_launch: no compiler'; exit 0; fi
export USER=tester PRNUX_HOME="$tmp/app" WINEPREFIX="$tmp/prefix" PP_DIR="$tmp/Premiere 2027"
export PRNUX_EXT_CHECK=1 PRNUX_DARK_MENU=1 PRNUX_PREMIERE_SETTINGS=1 PRNUX_SCR_DIALOG=0 PRNUX_IMPORT_CONVERT=1
export PRNUX_CONFIG=/dev/null PRNUX_NATIVE_LAUNCH=1 WINE_BIN_DIR="$tmp/bin" PRNUX_LOG_DIR="$tmp/logs"
export PRNUX_PRIORITY=0 PRNUX_AUDIO_CHECK=0 PRNUX_PANEL_FIX=0 PRNUX_THREAD_HINTS=0 PRNUX_CPU_WAKE_US=off
export PRNUX_RESTART=1 PRNUX_NOTIFY=0 PRNUX_TIMER_SLACK_NS=0 PRNUX_VULKAN=system
unset PRNUX_PREVIEW_DIVISOR PRNUX_PLAYBACK_BUFFER
bash launch/build.sh "$PRNUX_HOME/lib"
check_fallback() {
    local status=0
    "$@" >/dev/null || status=$?
    [ "$status" = 1 ] || { echo "expected fallback from $*, got $status"; exit 1; }
}
if pkg-config --exists libpulse 2>/dev/null; then
    PULSE_SERVER="unix:$tmp/missing" check_fallback "$PRNUX_HOME/lib/premierenux-audio"
fi
if ! pkg-config --exists json-c 2>/dev/null; then echo 'native_launch: no json-c'; exit 0; fi
prepare="$PRNUX_HOME/lib/premierenux-prepare"
user="$WINEPREFIX/drive_c/users/tester"
roaming="$user/AppData/Roaming/Adobe"
cep="$roaming/CEP/extensions"
uxp="$roaming/UXP/PluginsInfo/v1"
mkdir -p "$cep" "$uxp" "$PP_DIR/AMT" "$WINE_BIN_DIR" "$PRNUX_HOME/cache"
touch "$PP_DIR/Adobe Premiere Pro.exe"
ln -s /bin/true "$WINE_BIN_DIR/wine"
ln -s /bin/false "$WINE_BIN_DIR/wineserver"
python3 -IB scripts/prepare_media.py --types > "$tmp/types"
python3 -IB - <<'PY' > "$WINEPREFIX/user.reg"
from pathlib import Path
import sys
sys.path.insert(0, str(Path("scripts").resolve()))
import dark_menu
text = dark_menu.changes("").replace("[HKEY_CURRENT_USER\\", "[").replace("\\", "\\\\")
text += '\n' + r'[Software\\Microsoft\\Windows\\CurrentVersion\\ThemeManager]' + '\n"ThemeActive"="0"\n'
text += '\n' + r'[Software\\Wine\\WineDbg] 1' + '\n#time=1\n"ShowCrashDialog"=dword:00000000\n'
assert dark_menu.changes(text) is None
print(text)
PY
for version in 26 27; do
    echo "<Data key=\"ProductVersion\">$version.0.1</Data>" > "$PP_DIR/AMT/application.xml"
    check_fallback "$prepare" "$user" 30
    python3 -IB scripts/premiere_settings.py "$user" "$version.0" 30 >/dev/null
    "$prepare" "$user" 30 > "$tmp/actual"
    cmp "$tmp/types" "$tmp/actual"
    check_fallback "$prepare" "$user" 20
    PRNUX_PREVIEW_DIVISOR=2 check_fallback "$prepare" "$user" 30
done
# A profile change must go through the writer once, then stay on the native path.
for buffer in 1 0; do
    PRNUX_PLAYBACK_BUFFER=$buffer check_fallback "$prepare" "$user" 30
    PRNUX_PLAYBACK_BUFFER=$buffer python3 -IB scripts/premiere_settings.py "$user" 27.0 30 >/dev/null
    PRNUX_PLAYBACK_BUFFER=$buffer "$prepare" "$user" 30 >/dev/null
    # A profile written by the older launcher may have queue limits but no prefetch settings.
    db="$roaming/Premiere Pro/27.0/Debug Database.txt"
    sed -i '/^SpeculativePrefetcher\./d' "$db"
    PRNUX_PLAYBACK_BUFFER=$buffer check_fallback "$prepare" "$user" 30
    PRNUX_PLAYBACK_BUFFER=$buffer python3 -IB scripts/premiere_settings.py "$user" 27.0 30 >/dev/null
    "$prepare" "$user" 30 >/dev/null
done
# Wine's crash dialog: off, on and missing, with the switch and without it
PRNUX_CRASH_DIALOG=1 check_fallback "$prepare" "$user" 30
sed -i.ok 's/"ShowCrashDialog"=dword:00000000/"ShowCrashDialog"=dword:00000001/' "$WINEPREFIX/user.reg"
PRNUX_DARK_MENU=0 check_fallback "$prepare" "$user" 30
PRNUX_CRASH_DIALOG=1 "$prepare" "$user" 30 >/dev/null
sed -i '/ShowCrashDialog/d' "$WINEPREFIX/user.reg"
check_fallback "$prepare" "$user" 30
PRNUX_CRASH_DIALOG=1 "$prepare" "$user" 30 >/dev/null
mv "$WINEPREFIX/user.reg.ok" "$WINEPREFIX/user.reg"
"$prepare" "$user" 30 >/dev/null
mkdir -p "$tmp/lib/wine"/x86_64-{windows,unix}
winmm="$tmp/lib/wine/x86_64-windows/winmm.dll"
pulse="$tmp/lib/wine/x86_64-unix/winepulse.so"
truncate -s 32760 "$winmm"
echo 'due back by the audio clock' >> "$winmm"
"$prepare" "$user" auto >/dev/null
echo 'steady clock offset' > "$pulse"
check_fallback "$prepare" "$user" auto
rm "$pulse"
PRNUX_IMPORT_CONVERT=0 "$prepare" "$user" 30 > "$tmp/empty"
[ ! -s "$tmp/empty" ]
launch() {
    scripts/launch_premiere.sh --home >/dev/null
    log=$(cat "$PRNUX_LOG_DIR/LATEST")
}
launch
grep -q '^native:' "$log/prepare.log"
PRNUX_NATIVE_LAUNCH=0 launch
[ ! -s "$log/prepare.log" ]
echo '{}' > "$uxp/premierepro.json"
check_fallback "$prepare" "$user" 30
rm "$uxp/premierepro.json"
ln -s "$PWD/nuxlink/panel" "$cep/NuxLink"
check_fallback "$prepare" "$user" 30
PRNUX_EXT_CHECK=0 "$prepare" "$user" 30 >/dev/null
# regedit is a stand-in here: the first start asks for PlayerDebugMode and must not be remembered.
launch
grep -q 'org.buggingdev.nuxlink' "$log/extensions.log"
state="$PRNUX_HOME/cache/extensions.state"
[ ! -e "$state" ]
cp "$WINEPREFIX/user.reg" "$tmp/user.reg"
for n in 4 5 6 7 8 9 10 11 12 13; do
    printf '\n[Software\\\\Adobe\\\\CSXS.%s] 1\n#time=1\n"PlayerDebugMode"="1"\n' "$n"
done >> "$WINEPREFIX/user.reg"
cp nuxlink/panel/CSXS/manifest.xml "$tmp/manifest.xml"
# replayed: the next start leaves Python out and logs the same lines
replayed() {
    launch
    cp "$log/extensions.log" "$tmp/python.log"
    [ ! -s "$log/prepare.log" ] || { echo "a stale extension check was used: $1"; exit 1; }
    launch
    grep -q '^native:' "$log/prepare.log" || { echo "Python ran again: $1"; exit 1; }
    cmp "$tmp/python.log" "$log/extensions.log"
}
if PP_VERSIONED=$(python3 -IB - <<'PY'
import struct
from pathlib import Path
import os
# The smallest PlugPlug.dll with a file version: CEP 12
tag = "VS_VERSION_INFO\0".encode("utf-16-le")
fixed = b"\xbd\x04\xef\xfe" + struct.pack("<I4H4H", 0x10000, 0, 12, 0, 0, 0, 12, 0, 0) + bytes(28)
block = struct.pack("<3H", 6 + len(tag) + 2 + 52, 52, 0) + tag
block = bytes(16) + block
block += bytes(-(0x200 + len(block)) % 4) + fixed[:52]
pe = b"MZ" + bytes(58) + struct.pack("<I", 64) + b"PE\0\0" + struct.pack("<HHIIIHH", 0x8664, 1, 0, 0, 0, 0, 0)
pe += b".rsrc\0\0\0" + struct.pack("<4I", len(block), 0, len(block), 0x200) + bytes(16)
path = Path(os.environ["PP_DIR"]) / "PlugPlug.dll"
path.write_bytes(pe.ljust(0x200, b"\0") + block)
import sys
sys.path.insert(0, str(Path("scripts").resolve()))
import premiere_extensions
print(premiere_extensions.cep_version(path.parent))
PY
); then [ "$PP_VERSIONED" = 12 ]; else exit 1; fi
replayed "first check"
unlink "$cep/NuxLink"
mkdir -p "$cep/panel/CSXS"
cp "$tmp/manifest.xml" "$cep/panel/CSXS/"
replayed "a panel in place of a link"
sed -i 's/ExtensionBundleVersion="1.1.0"/ExtensionBundleVersion="1.1.9"/' "$cep/panel/CSXS/manifest.xml"
replayed "changed manifest"
grep -q '1\.1\.9' "$log/extensions.log"
echo x > "$cep/panel/new.js"
replayed "new file"
mkdir -p "$roaming/UXP/Plugins/External/tool"
echo '{"id":"tool","version":"1.0","name":"Tool","host":{"app":"premierepro","minVersion":"25.0"}}' \
    > "$roaming/UXP/Plugins/External/tool/manifest.json"
replayed "UXP plug-in"
grep -q '^UXP tool 1.0' "$log/extensions.log"
echo '{"plugins":[]}' > "$uxp/premierepro.json"
launch  # enters the plug-in in the list
grep -q "entered in the user's list" "$log/extensions.log"
[ ! -e "$state" ]
replayed "UXP list"
# a plug-in outside the folders that the helper reads
python3 -IB - "$uxp/premierepro.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
data["plugins"].append({"pluginId": "far", "path": "C:\\far", "hostMinVersion": "25.0.0"})
json.dump(data, open(sys.argv[1], "w"))
PY
launch
[ ! -e "$state" ]
rm -r "$roaming/UXP/Plugins/External/tool" "$uxp/premierepro.json"
replayed "UXP plug-in removed"
# folders behind a link inside an extension are not looked at, so nothing is remembered
ln -s "$tmp" "$cep/panel/elsewhere"
launch; launch
[ ! -s "$log/prepare.log" ] && [ ! -e "$state" ]
unlink "$cep/panel/elsewhere"
replayed "link removed"
# PlayerDebugMode turned off since
cp "$tmp/user.reg" "$WINEPREFIX/user.reg"
check_fallback "$prepare" "$user" 30
# A signed panel needs no PlayerDebugMode, until CEP says in its log that it refused one.
rm "$cep/panel/new.js"
mkdir "$cep/panel/META-INF"
printf '<Signature><Reference URI="CSXS/manifest.xml"><DigestMethod Algorithm="x#sha256"/><DigestValue>%s</DigestValue></Reference></Signature>' \
    "$(openssl dgst -sha256 -binary "$cep/panel/CSXS/manifest.xml" | base64)" > "$cep/panel/META-INF/signatures.xml"
replayed "signed panel"
grep -q ': signed$' "$log/extensions.log"
mkdir -p "$user/AppData/Local/Temp"
echo 'all fine' > "$user/AppData/Local/Temp/CEP12-PPRO.log"
"$prepare" "$user" 30 >/dev/null
echo 'Signature verification failed for extension org.buggingdev.nuxlink.panel' > "$user/AppData/Local/Temp/CEP12-PPRO.log"
check_fallback "$prepare" "$user" 30
launch
grep -q 'was refused at the last start' "$log/extensions.log"
[ ! -e "$state" ]
rm -r "$cep/panel" "$user/AppData/Local/Temp"
rm -f "$PP_DIR/PlugPlug.dll"
echo '{}' > "$PRNUX_HOME/cache/extensions.json"
echo '{"gone":{}}' > "$PRNUX_HOME/cache/extensions.json"
check_fallback "$prepare" "$user" 30
launch
grep -qx '{}' "$PRNUX_HOME/cache/extensions.json"
echo 'broken' >> "$roaming/Premiere Pro/27.0/SCRPriorState.json"
check_fallback "$prepare" "$user" 30
rm "$roaming/Premiere Pro/27.0/SCRPriorState.json"
check_fallback "$prepare" "$user" 30
PRNUX_SCR_DIALOG=1 "$prepare" "$user" 30 >/dev/null
launch
"$prepare" "$user" 30 >/dev/null
: > "$WINEPREFIX/user.reg"
check_fallback "$prepare" "$user" 30
PRNUX_DARK_MENU=0 check_fallback "$prepare" "$user" 30
PRNUX_CRASH_DIALOG=1 check_fallback "$prepare" "$user" 30
PRNUX_DARK_MENU=0 PRNUX_CRASH_DIALOG=1 "$prepare" "$user" 30 >/dev/null
echo 'native_launch: passed'

# After Effects can hold a shared plug-in lock. Premiere must leave its Wine server running.
touch "$WINEPREFIX/.nuxfx-shared"
unlink "$WINE_BIN_DIR/wineserver"
printf '%s\n' '#!/bin/bash' 'touch "$WINEPREFIX/server-called"' 'exit 1' > "$WINE_BIN_DIR/wineserver"
chmod +x "$WINE_BIN_DIR/wineserver"
export PRNUX_RESTART=0
(
    flock -s 8
    launch
    [ ! -f "$WINEPREFIX/server-called" ]
) 8>>"$WINEPREFIX.plugins.lock"
echo "shared prefix launch: passed"
