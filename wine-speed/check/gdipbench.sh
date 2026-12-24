#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Times text and images with several gdiplus.dll builds under Wine: runs gdipbench.exe (gdipbench.c, built by
# ../build.sh with BENCH_EXE=...) RUNS times with each DLL in turn, and prints the median microseconds per call of each.
# Every DLL must draw the same pixels (the hash that gdipbench.exe prints). As gdipdiff.sh does, it puts each DLL into
# the system32 folder of a new Wine prefix in TMPDIR, without changing the runner, and uses Wine's null display driver.
# The wine server stops after each run: one that stays keeps the image of the DLL it mapped first.
#   gdipbench.sh GDIPBENCH_EXE RUNNER_DIR DLL [DLL...]     (RUNS=5 runs of ROUNDS=200 rounds each)
# Exit status 0 when every DLL ran and drew the same. Needs python3.
set -eu
if [ $# -lt 3 ]; then
    sed -n '3,9s/^# \{0,1\}//p' "$0"
    exit 2
fi
EXE=$1 RUNNER=${2%/}
shift 2
# GDIPBENCH_FONT=/path/to/AdobeClean-Regular.ttf selects a local Adobe Clean font.
RUNS=${RUNS:-5} ROUNDS=${ROUNDS:-200}
for f in "$EXE" "$@" "$RUNNER/bin/wine" "$RUNNER/bin/wineserver"; do
    [ -f "$f" ] || { echo "gdipbench: $f not found" >&2; exit 2; }
done
command -v python3 > /dev/null 2>&1 || { echo "gdipbench: needs python3" >&2; exit 2; }

t=$(mktemp -d)
export WINEPREFIX="$t/pfx" WINEDEBUG=-all DISPLAY= WAYLAND_DISPLAY=
cleanup() {
    if [ -d "$t/pfx" ]; then
        "$RUNNER/bin/wineserver" -k 2> /dev/null || true
    fi
    rm -rf "$t"
}
trap cleanup EXIT
wine() { "$RUNNER/bin/wine" "$@"; }

WINEDLLOVERRIDES="mscoree,mshtml=" wine reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d null /f > /dev/null 2>&1
"$RUNNER/bin/wineserver" -w
sys32="$t/pfx/drive_c/windows/system32"
[ -d "$sys32" ] || { echo "gdipbench: FAILED: no Wine prefix was made" >&2; exit 1; }
cp "$EXE" "$t/pfx/drive_c/gdipbench.exe"
args=("$ROUNDS")
if [ -n "${GDIPBENCH_FONT:-}" ]; then
    cp "$GDIPBENCH_FONT" "$t/pfx/drive_c/AdobeClean-Regular.ttf"
    args+=(clean)
fi

# a copy without the mark of Wine's own DLLs, which Wine loads from system32 as a Windows DLL (gdiplus=n)
place() { # DLL
    python3 -I - "$1" "$sys32/gdiplus.dll" << 'PY'
import sys
d = bytearray(open(sys.argv[1], 'rb').read())
for mark in (b'Wine builtin DLL', b'Wine placeholder DLL'):
    if d[0x40:0x40 + len(mark)] == mark:
        d[0x40:0x40 + len(mark)] = bytes(len(mark))
open(sys.argv[2], 'wb').write(d)
PY
}

for run in $(seq "$RUNS"); do
    n=0
    for dll in "$@"; do
        n=$((n + 1))
        place "$dll"
        if ! WINEDLLOVERRIDES="gdiplus=n;mscoree,mshtml=" wine 'C:\gdipbench.exe' "${args[@]}" > "$t/out" 2> "$t/err" ||
            ! tr -d '\r' < "$t/err" | grep -qx 'gdiplus.dll native'; then
            echo "gdipbench: FAILED: $dll did not run as the gdiplus.dll of the prefix"
            tr -d '\r' < "$t/err" | tail -n 5
            exit 1
        fi
        printf '%s %s %s\n' "$n" "$run" "$(tr -d '\r' < "$t/out")" >> "$t/results"
        "$RUNNER/bin/wineserver" -k 2> /dev/null || true
        "$RUNNER/bin/wineserver" -w
    done
done
python3 -I - "$t/results" "$@" << 'PY'
import statistics, sys
names = sys.argv[2:]
text = ('measure', 'draw_bitmap', 'draw_hdc')
images = ('panel', 'sparse', 'empty', 'icon', 'strip', 'thumb')
runs, hashes = {}, set()
for line in open(sys.argv[1]):
    f = line.split()
    values = dict(zip(f[2::2], f[3::2]))
    runs.setdefault(int(f[0]), []).append(values)
    hashes.add(values['hash'])
def table(title, keys, labels):
    print(title % len(runs[1]))
    print('  %-30s' % '' + ''.join(' %8s' % label for label in labels))
    for n, name in enumerate(names, 1):
        m = [statistics.median(float(r[k]) for r in runs[n]) for k in keys]
        print('  %-30s' % name[-30:] + ''.join(' %8.2f' % v for v in m))
table('text, microseconds per call, median of %d runs (GdipMeasureString, GdipDrawString on a bitmap and on a DC):',
      text, ('measure', 'bitmap', 'DC'))
table('images, microseconds per draw, median of %d runs:', images, images)
if len(hashes) != 1:
    print('gdipbench: FAILED: the DLLs drew different pixels')
    sys.exit(1)
print('gdipbench: every DLL drew the same pixels')
PY
