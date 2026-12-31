#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the launcher with a stand-in for Wine that reports its timer slack, the CPU latency request in force and the
# flush period of gdiplus (PRNUX_TIMER_SLACK_NS, PRNUX_CPU_WAKE_US, latency/latency.c, PRNUX_SURFACE_FLUSH_MS).
set -eu
cd "$(dirname "$0")/.."
for tool in python3 cc; do
    command -v "$tool" > /dev/null 2>&1 || { echo "cpu_latency: skipped (no $tool)"; exit 0; }
done
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PRNUX_CONFIG="$tmp/config" PRNUX_HOME="$tmp/app" PP_DIR="$tmp/app/Premiere 2027"
export WINEPREFIX="$tmp/prefix" WINE_BIN_DIR="$tmp/bin" PRNUX_LOG_DIR="$tmp/logs" RESULT="$tmp/result"
export PRNUX_PRIORITY=0 PRNUX_AUDIO_CHECK=0 PRNUX_PANEL_FIX=0 PRNUX_THREAD_HINTS=0 PRNUX_PREMIERE_SETTINGS=0
export PRNUX_VULKAN=system PRNUX_RESTART=1 PRNUX_DARK_MENU=0
unset PRNUX_UI_TEXT PRNUX_TIMER_SLACK_NS PRNUX_CPU_WAKE_US
mkdir -p "$WINE_BIN_DIR" "$PP_DIR"
touch "$PP_DIR/Adobe Premiere Pro.exe"
ln -s /bin/false "$WINE_BIN_DIR/wineserver"
cat > "$WINE_BIN_DIR/wine" <<'FAKE'
#!/bin/bash
printf "Adobe Premiere" > /proc/self/comm
sleep 1
{
    echo "slack=$(cat /proc/self/timerslack_ns)"
    echo "ui_text=${PRNUX_UI_TEXT:-}"
    echo "flush=${PRNUX_SURFACE_FLUSH_MS:-}"
    echo "dma=$(python3 -I -c 'import struct; print(struct.unpack("i", open("/dev/cpu_dma_latency", "rb").read(4))[0])' 2> /dev/null || echo unreadable)"
} > "$RESULT"
FAKE
chmod +x "$WINE_BIN_DIR/wine"
helper="$PRNUX_HOME/lib/premierenux-latency"
bash latency/build.sh "$helper"
fail=0
check() { if grep -q -- "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; sed 's/^/     /' "$3"; fail=1; fi; }

scripts/launch_premiere.sh > /dev/null 2>&1
LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
check "Premiere's processes get 1 ns of timer slack" '^slack=1$' "$RESULT"
check "cpu.log names the timer slack" 'timer slack 1 ns' "$LOGD/cpu.log"
check "gdiplus hands drawings on every 1 ms" '^flush=1$' "$RESULT"
if [ -w /dev/cpu_dma_latency ]; then
    check "the CPUs stay out of deep idle states while Premiere runs" '^dma=0$' "$RESULT"
    check "cpu.log says so" 'idle states that wake up in more than 0 us are off' "$LOGD/cpu.log"
else
    check "cpu.log says why the deep idle states stay" 'cpu_dma_latency' "$LOGD/cpu.log"
fi
sleep 3
pgrep -f "^$helper watch" > /dev/null && { echo "FAIL the request outlives the launcher"; fail=1; } || echo "ok   the request ends with the launcher"

PRNUX_TIMER_SLACK_NS=0 PRNUX_CPU_WAKE_US=off scripts/launch_premiere.sh > /dev/null 2>&1
LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
check "PRNUX_TIMER_SLACK_NS=0 leaves the default" '^slack=50000$' "$RESULT"
check "small label smoothing defaults on" '^ui_text=1$' "$RESULT"
PRNUX_UI_TEXT=0 PRNUX_SURFACE_FLUSH_MS=4 scripts/launch_premiere.sh > /dev/null 2>&1
check "small label smoothing can be disabled" '^ui_text=0$' "$RESULT"
check "PRNUX_SURFACE_FLUSH_MS stays the user's" '^flush=4$' "$RESULT"
check "PRNUX_CPU_WAKE_US=off leaves the idle states" 'keep their deep idle states' "$LOGD/cpu.log"

for hints in 0 1; do
    PRNUX_TIMER_SLACK_NS=1234 PRNUX_THREAD_HINTS=$hints scripts/launch_premiere.sh >/dev/null 2>&1
    LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
    check "native timer slack" '^slack=1234$' "$RESULT"
    if [ -w /dev/cpu_dma_latency ]; then
        check "native CPU request" '^dma=0$' "$RESULT"
    fi
    check "native CPU request log" 'cpu_dma_latency' "$LOGD/cpu.log"
    if [ "$hints" = 1 ]; then
        check "combined watcher" 'Adobe Premiere: nice' "$LOGD/latency.log"
    else
        [ ! -e "$LOGD/latency.log" ]
    fi
done
PRNUX_CPU_WAKE_US=off PRNUX_THREAD_HINTS=1 scripts/launch_premiere.sh >/dev/null 2>&1
LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
check "thread hints without an idle-state request" 'Adobe Premiere: nice' "$LOGD/latency.log"
check "native CPU request disabled" 'keep their deep idle states' "$LOGD/cpu.log"

# Without the helper Premiere still starts, with the kernel's own timer slack.
rm "$helper"
unset PRNUX_CPU_WAKE_US
rm -f "$RESULT"
scripts/launch_premiere.sh >/dev/null 2>&1
LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
check "a start without the helper" '^slack=50000$' "$RESULT"
check "cpu.log says that it is missing" 'no .*premierenux-latency' "$LOGD/cpu.log"

[ "$fail" = 0 ] && echo "cpu_latency: passed" || echo "cpu_latency: FAILED"
exit "$fail"
