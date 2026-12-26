#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run the launcher up to the Wine invocation using a private prefix and a stand-in for Wine.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PRNUX_CONFIG="$tmp/config" PRNUX_HOME="$tmp/app" PP_DIR="$tmp/app/Premiere 2027"
export WINEPREFIX="$tmp/prefix" WINE_BIN_DIR="$tmp/bin" PRNUX_LOG_DIR="$tmp/logs"
export PRNUX_PRIORITY=0 PRNUX_AUDIO_CHECK=0 PRNUX_PANEL_FIX=0 PRNUX_THREAD_HINTS=0 PRNUX_PREMIERE_SETTINGS=0
export PRNUX_VULKAN=system PRNUX_RESTART=1 RESULT="$tmp/result"
unset PRNUX_START_PROJECT
mkdir -p "$WINE_BIN_DIR" "$PP_DIR" "$WINEPREFIX"
touch "$PP_DIR/Adobe Premiere Pro.exe"
ln -s /bin/false "$WINE_BIN_DIR/wineserver"
cat > "$WINE_BIN_DIR/wine" <<'FAKE'
#!/bin/bash
printf '%s\n' "$@" > "$RESULT"
exit "${MOCK_STATUS:-0}"
FAKE
chmod +x "$WINE_BIN_DIR/wine"
check_start() {
    local want=$1
    shift
    scripts/launch_premiere.sh "$@" > /dev/null
    {
        echo 'Adobe Premiere Pro.exe'
        if [ -n "$want" ]; then printf 'Z:%s\n' "${want//\//\\}"; fi
    } | diff -u - "$RESULT"
}
start="$tmp/YENİ KLİPLER.prproj"
other="$tmp/Second.prproj"
printf 'PRNUX_START_PROJECT=%s\n' "$start" > "$PRNUX_CONFIG"
check_start ""
touch "$start" "$other"
check_start "$start"
check_start "$other" "$other"
check_start "" --home
check_start "" 5
PRNUX_START_PROJECT="" check_start ""
PRNUX_START_PROJECT="$other" check_start "$other"
# A second shortcut while the first is still starting cannot touch Wine or logs.
export PRNUX_NOTIFY=0 PRNUX_RESTART=0
last=$(cat "$PRNUX_LOG_DIR/LATEST")
exec {busy}<"$WINEPREFIX"
flock -n "$busy"
if scripts/launch_premiere.sh --home > "$tmp/duplicate" 2>&1; then exit 1; fi
grep -q 'starting or already running' "$tmp/duplicate"
[ "$(cat "$PRNUX_LOG_DIR/LATEST")" = "$last" ]
flock -u "$busy"
# Keep the previous session and return the real Wine status.
status=0
MOCK_STATUS=42 scripts/launch_premiere.sh > /dev/null || status=$?
[ "$status" = 42 ]
grep -qx 'rc=42' "$(cat "$PRNUX_LOG_DIR/LATEST")/rc"
grep -qx 'rc=0' "$last/rc"
echo 'start_project: passed'
