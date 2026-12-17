#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# playback_report.py on a stand-in for Premiere: a process named "Adobe Premiere" with a busy playback thread and an
# idle display thread. The report must find the process by its name, give the busy thread about one core and the idle
# one none, and end with its summary, in its file too when what it prints into closes early (a tee that Ctrl+C ends).
set -eu
cd "$(dirname "$0")/.."
command -v python3 > /dev/null 2>&1 || { echo "playback_report: skipped (no python3)"; exit 0; }
tmp=$(mktemp -d)
trap 'kill "$fake" 2> /dev/null || true; rm -rf -- "$tmp"' EXIT
python3 -I - <<'PY' &
import ctypes, threading, time
libc = ctypes.CDLL(None, use_errno=True)
def name(n):
    libc.prctl(15, n.encode()[:15], 0, 0, 0)
def busy():
    name('ML::PlayModuleT')
    while True:
        pass
def idle():
    name('Display Thread')
    time.sleep(60)
name('Adobe Premiere Pro.exe')
threading.Thread(target=busy, daemon=True).start()
threading.Thread(target=idle, daemon=True).start()
time.sleep(60)
PY
fake=$!
sleep .5
DISPLAY= timeout 20 python3 -I scripts/playback_report.py --seconds 4 --out "$tmp/file" > "$tmp/out" 2>&1 || true
DISPLAY= timeout 20 python3 -I scripts/playback_report.py --seconds 3 --out "$tmp/piped" 2> "$tmp/piped.err" | head -n 1 > /dev/null
fail=0
check() { if grep -q -E -- "$2" "$tmp/out"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
check "finds the process by its name" "^Premiere: process $fake\$"
check "a line a second" '^ +3s \| '
check "the busy thread gets about one core" 'cpu (0\.9|1\.0)[0-9]: ML::PlayModuleT (0\.9|1\.0)'
check "the idle thread gets none" '^CPU time by thread \(s\): ML::PlayModuleT [0-9.]+$'
check "the summary" '^Summary of [34] s$'
if cmp -s "$tmp/out" "$tmp/file"; then echo "ok   the file holds what was printed"; else echo "FAIL the file"; fail=1; fi
if grep -q '^This report: ' "$tmp/piped" && ! grep -q -i 'error' "$tmp/piped.err"; then
    echo "ok   the file is whole when the pipe closes early"
else
    echo "FAIL the file is whole when the pipe closes early"; sed 's/^/     /' "$tmp/piped" "$tmp/piped.err"; fail=1
fi
[ "$fail" = 0 ] || sed 's/^/     /' "$tmp/out"
[ "$fail" = 0 ] && echo "playback_report: passed" || echo "playback_report: FAILED"
exit "$fail"
