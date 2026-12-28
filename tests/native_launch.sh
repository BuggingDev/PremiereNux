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
unset PRNUX_PREVIEW_DIVISOR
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
launch
grep -q 'org.buggingdev.nuxlink' "$log/extensions.log"
unlink "$cep/NuxLink"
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
PRNUX_DARK_MENU=0 "$prepare" "$user" 30 >/dev/null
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
