#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Runs the launcher with stand-ins for Wine and systemd-run: Premiere's scope asks for OOMPolicy=continue, so that the
# kernel's OOM killer ending one of its programs (BCC Particle Illusion's window) leaves Premiere running, and a systemd
# that does not know the property for a scope still gives Premiere its scope without it.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PRNUX_CONFIG="$tmp/config" PRNUX_HOME="$tmp/app" PP_DIR="$tmp/app/Premiere 2027"
export WINEPREFIX="$tmp/prefix" WINE_BIN_DIR="$tmp/bin" PRNUX_LOG_DIR="$tmp/logs" RESULT="$tmp/result"
export PRNUX_PRIORITY=1 PRNUX_AUDIO_CHECK=0 PRNUX_PANEL_FIX=0 PRNUX_THREAD_HINTS=0 PRNUX_PREMIERE_SETTINGS=0
export PRNUX_VULKAN=system PRNUX_RESTART=1 PRNUX_DARK_MENU=0 PRNUX_CPU_WAKE_US=off
mkdir -p "$WINE_BIN_DIR" "$PP_DIR" "$tmp/stub"
touch "$PP_DIR/Adobe Premiere Pro.exe"
ln -s /bin/false "$WINE_BIN_DIR/wineserver"
printf '#!/bin/bash\necho started > "$RESULT"\n' > "$WINE_BIN_DIR/wine"
chmod +x "$WINE_BIN_DIR/wine"
# systemd-run: refuses OOMPolicy when OLD_SYSTEMD=1, notes the scope it starts and runs the command
cat > "$tmp/stub/systemd-run" <<'FAKE'
#!/bin/bash
if [ "${TIMEOUT_SYSTEMD:-0}" = 1 ]; then
    echo timeout >> "$RESULT.attempts"
    exit 124
fi
props=()
while [ $# -gt 0 ]; do
    case "$1" in
        --) shift; break ;;
        -p) props+=("$2"); shift 2 ;;
        -*) shift ;;
        *) break ;;
    esac
done
for p in "${props[@]}"; do
    [ "$p" = OOMPolicy=continue ] && [ "${OLD_SYSTEMD:-0}" = 1 ] && exit 1
done
[ "$1" = true ] || echo "${props[*]}" > "$RESULT.scope"
exec "$@"
FAKE
chmod +x "$tmp/stub/systemd-run"
export PATH="$tmp/stub:$PATH"
fail=0
check() { if grep -q -- "$2" "$3" 2> /dev/null; then echo "ok   $1"; else echo "FAIL $1"; sed 's/^/     /' "$3" 2> /dev/null || true; fail=1; fi; }
nocheck() { if [ -f "$3" ] && ! grep -q -- "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; sed 's/^/     /' "$3" 2> /dev/null || true; fail=1; fi; }

scripts/launch_premiere.sh > /dev/null 2>&1
LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
check "Premiere starts in its scope" '^started$' "$RESULT"
check "the scope keeps running when the OOM killer ends one of its programs" 'OOMPolicy=continue' "$RESULT.scope"
check "priority.log names it" 'OOMPolicy=continue' "$LOGD/priority.log"

rm -f "$RESULT" "$RESULT.scope"
TIMEOUT_SYSTEMD=1 scripts/launch_premiere.sh > /dev/null 2>&1
[ "$(wc -l < "$RESULT.attempts")" = 1 ]
check "a stalled user manager gets just one attempt" '^started$' "$RESULT"
rm -f "$RESULT"
OLD_SYSTEMD=1 scripts/launch_premiere.sh > /dev/null 2>&1
LOGD=$(cat "$PRNUX_LOG_DIR/LATEST")
check "a systemd without OOMPolicy for scopes still starts Premiere" '^started$' "$RESULT"
check "in a scope with the other settings" 'ManagedOOMPreference=avoid' "$RESULT.scope"
nocheck "and without OOMPolicy" 'OOMPolicy' "$RESULT.scope"

mkdir -p "$WINEPREFIX/drive_c/windows/system32"
touch "$WINEPREFIX/drive_c/windows/system32/prnux-video.dll"
printf 'PRNUX_NVDEC=0\nPRNUX_VIDEO_TRACE=1\n' > "$PRNUX_CONFIG"
unset PRNUX_NVDEC PRNUX_VIDEO_TRACE
scripts/launch_premiere.sh > /dev/null 2>&1
check "config can disable native scheduling" 'CPUWeight=1000 IOWeight=1000' "$RESULT.scope"
( . scripts/common.sh; [ "$PRNUX_VIDEO_TRACE" = 1 ] && [ "$PRNUX_NVDEC" = 0 ] )
PRNUX_NVDEC=1 scripts/launch_premiere.sh > /dev/null 2>&1
check "native playback gets the CPU and disk weights" 'CPUWeight=10000 IOWeight=4000' "$RESULT.scope"
check "native playback keeps its swap limit" 'MemorySwapMax=2G' "$RESULT.scope"
PRNUX_NVDEC=0 scripts/launch_premiere.sh > /dev/null 2>&1
check "opting out restores the usual weights" 'CPUWeight=1000 IOWeight=1000' "$RESULT.scope"
nocheck "opting out leaves memory protection alone" 'MemoryLow' "$RESULT.scope"

[ "$fail" = 0 ] && echo "oom_policy: passed" || echo "oom_policy: FAILED"
exit "$fail"
