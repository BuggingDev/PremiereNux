#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the launcher up to the Wine invocation, with a stand-in for Wine, and checks the display driver it picks
# (PRNUX_DISPLAY, prnux_display_mode in scripts/common.sh): the DLL overrides, the variables, which helpers it loads and
# what display.log says.
#   tests/display_mode.sh
set -eu
cd "$(dirname "$0")/.."
command -v python3 > /dev/null 2>&1 || { echo "display_mode: skipped (no python3)"; exit 0; }
tmp=$(mktemp -d)
trap 'kill "$sock_pid" 2> /dev/null; rm -rf -- "$tmp"' EXIT
export PRNUX_CONFIG="$tmp/config" PRNUX_HOME="$tmp/app" PP_DIR="$tmp/app/Premiere 2027"
export WINEPREFIX="$tmp/prefix" WINE_BIN_DIR="$tmp/runner/bin" PRNUX_LOG_DIR="$tmp/logs"
export PRNUX_PRIORITY=0 PRNUX_AUDIO_CHECK=0 PRNUX_PANEL_FIX=0 PRNUX_THREAD_HINTS=0 PRNUX_PREMIERE_SETTINGS=0
export PRNUX_VULKAN=system PRNUX_RESTART=1 RESULT="$tmp/result" XDG_RUNTIME_DIR="$tmp/run"
unset PRNUX_START_PROJECT PRNUX_DISPLAY PRNUX_DROP_FIX PRNUX_PRESENT_FIX WAYLAND_SOCKET
mkdir -p "$WINE_BIN_DIR" "$PP_DIR" "$tmp/runner/lib/wine/x86_64-unix" "$PRNUX_HOME/lib" "$XDG_RUNTIME_DIR" \
    "$PRNUX_HOME/share/vulkan/implicit_layer.d"
touch "$PP_DIR/Adobe Premiere Pro.exe" "$PRNUX_HOME/lib/premierenux_drop.so" \
    "$PRNUX_HOME/share/vulkan/implicit_layer.d/premierenux_present.json"
ln -s /bin/false "$WINE_BIN_DIR/wineserver"
cat > "$WINE_BIN_DIR/wine" <<'FAKE'
#!/bin/bash
{
    echo "overrides=$WINEDLLOVERRIDES"
    echo "wayland=${WAYLAND_DISPLAY-unset} display=${DISPLAY-unset}"
    echo "preload=${LD_PRELOAD:-}"
    if [ -n "${LD_PRELOAD:-}" ]; then echo "target=$(realpath -e "$LD_PRELOAD")"; fi
    echo "present=${PREMIERENUX_PRESENT:-0}"
} > "$RESULT"
FAKE
chmod +x "$WINE_BIN_DIR/wine"
# a Wayland socket that nothing answers on
python3 -I -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1); time.sleep(600)' "$XDG_RUNTIME_DIR/wayland-test" &
sock_pid=$!
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-test" ] && break; sleep 0.1; done
DRV="$tmp/runner/lib/wine/x86_64-unix/winewayland.so"
fail=0

# run NAME [VAR=VALUE...]: starts the launcher with these variables; the checks below read $RESULT and the logs
run() {
    local name=$1
    shift
    rm -f "$RESULT"
    env "$@" scripts/launch_premiere.sh > /dev/null 2>&1
    LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
    CASE=$name
}
expect() { # WHAT PATTERN FILE
    if grep -q -- "$2" "$3" 2> /dev/null; then echo "ok   $CASE: $1"
    else echo "FAIL $CASE: $1 (no \"$2\" in ${3##*/})"; sed 's/^/     /' "$3" 2> /dev/null; fail=1; fi
}
expect_not() { # WHAT PATTERN FILE
    if ! grep -q -- "$2" "$3" 2> /dev/null; then echo "ok   $CASE: $1"
    else echo "FAIL $CASE: $1 (\"$2\" in ${3##*/})"; fail=1; fi
}

run "X11 desktop" DISPLAY=:7 WAYLAND_DISPLAY=wayland-test
expect "the Wayland driver is off" 'winewayland.drv=d' "$RESULT"
expect "Wine sees no Wayland socket" '^wayland=unset display=:7$' "$RESULT"
expect "the drop library is loaded" "preload=$PRNUX_HOME/lib/premierenux_drop.so" "$RESULT"
expect "the present layer is on" '^present=1$' "$RESULT"
expect "display.log names the X11 driver" '^display: X11 (:7), Wine.s X11 driver on Xwayland$' "$LOGD/display.log"

special="$tmp/İkinci kurulum: 50%"
mkdir -p "$special"
ln -s "$PRNUX_HOME/lib" "$PRNUX_HOME/share" "$special/"
run "install path with separators" DISPLAY=:7 PRNUX_HOME="$special"
expect "the loader reaches the library" "^target=$PRNUX_HOME/lib/premierenux_drop.so$" "$RESULT"
expect "the Vulkan layer stays enabled" '^present=1$' "$RESULT"
alias_path=$(sed -n 's/^preload=//p' "$RESULT")
[[ $alias_path == /tmp/premierenux-loader.*/app/lib/premierenux_drop.so && ! -e ${alias_path%/app/*} ]]

run "PRNUX_DISPLAY=x11" DISPLAY=:7 WAYLAND_DISPLAY=wayland-test PRNUX_DISPLAY=x11
expect "the Wayland driver is off" 'winewayland.drv=d' "$RESULT"

run "PRNUX_DISPLAY=wayland, the runner's own driver" DISPLAY=:7 WAYLAND_DISPLAY=wayland-test PRNUX_DISPLAY=wayland
expect "the X11 driver is off" 'winex11.drv=d' "$RESULT"
expect_not "the Wayland driver is on" 'winewayland.drv=d' "$RESULT"
expect "Wine sees the Wayland socket, the programs it starts DISPLAY" '^wayland=wayland-test display=:7$' "$RESULT"
expect "no drop library" '^preload=$' "$RESULT"
expect "no present layer" '^present=0$' "$RESULT"
expect "present.log says why" 'for Wine.s X11 driver' "$LOGD/present.log"
expect "display.log says that the driver takes no drops" "^display: Wayland ($XDG_RUNTIME_DIR/wayland-test), .*takes no drops" \
    "$LOGD/display.log"

printf 'code\0the source sent no data within %%u ms\n\0' > "$DRV"
printf 'PRNUX_DISPLAY=wayland\n' > "$PRNUX_CONFIG"
run "PRNUX_DISPLAY=wayland from the settings file, wine-speed/'s driver" DISPLAY=:7 WAYLAND_DISPLAY=wayland-test
expect "the X11 driver is off" 'winex11.drv=d' "$RESULT"
expect "display.log names an earlier driver of wine-speed/" 'drag and drop of wine-speed/; an earlier one' \
    "$LOGD/display.log"
printf 'code\0the source sent no data within %%u ms\n\0hwnd %%p style %%#x ex_style %%#x -> frame %%u\n\0' > "$DRV"
run "PRNUX_DISPLAY=wayland from the settings file, wine-speed/'s driver with frames" DISPLAY=:7 WAYLAND_DISPLAY=wayland-test
expect "display.log names the drag and drop and the frames of wine-speed/" \
    'with the drag and drop and the window frames of wine-speed/$' "$LOGD/display.log"
rm -f "$PRNUX_CONFIG"

run "PRNUX_DISPLAY=wayland with the media worker asked for" WAYLAND_DISPLAY=wayland-test PRNUX_DISPLAY=wayland \
    PRNUX_MEDIA_SOCKET="$tmp/media.sock" PRNUX_MEDIA_OUTPUT="$tmp/media"
expect "media.log says that the worker needs the X11 driver" "with Wine.s X11 driver alone" "$LOGD/media.log"

if [ -S /tmp/.X11-unix/X0 ]; then
    echo "skip auto without an X server (this machine has /tmp/.X11-unix/X0)"
else
    run "auto without an X server" -u DISPLAY WAYLAND_DISPLAY=wayland-test
    expect "the X11 driver is off" 'winex11.drv=d' "$RESULT"
fi

[ "$fail" = 0 ] && echo "display_mode: passed" || echo "display_mode: FAILED"
exit "$fail"
