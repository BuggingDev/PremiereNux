#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Runs gdipdiff.exe (gdipdiff.c, built by ../build.sh with CHECK_EXE=...) under Wine with two gdiplus.dll builds, the
# original one and the patched one, and compares what they print: every result must be the same. The runner is not
# changed: each DLL goes into the system32 folder of a new Wine prefix, as a DLL that Wine loads like a Windows one.
# The prefix (about 600 MB) is made in a temporary folder of TMPDIR (default /tmp) and removed at the end. Wine uses
# its null display driver: no display is needed, nothing shows.
#   gdipdiff.sh GDIPDIFF_EXE RUNNER_DIR ORIGINAL_DLL PATCHED_DLL [ITERATIONS [SEED...]]     (default: 80, seeds 1 2 3)
# Exit status 0 when both print the same for every seed. Needs python3.
set -eu
if [ $# -lt 4 ]; then
    sed -n '3,10s/^# \{0,1\}//p' "$0"
    exit 2
fi
EXE=$1 RUNNER=${2%/} ORIG=$3 PATCHED=$4
ITERATIONS=${5:-80}
shift $(($# < 5 ? $# : 5))
SEEDS=${*:-1 2 3}
for f in "$EXE" "$ORIG" "$PATCHED" "$RUNNER/bin/wine" "$RUNNER/bin/wineserver"; do
    [ -f "$f" ] || { echo "gdipdiff: $f not found" >&2; exit 2; }
done
command -v python3 > /dev/null 2>&1 || { echo "gdipdiff: needs python3" >&2; exit 2; }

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

# the prefix, with the null display driver
WINEDLLOVERRIDES="mscoree,mshtml=" wine reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d null /f > /dev/null 2>&1
"$RUNNER/bin/wineserver" -w
sys32="$t/pfx/drive_c/windows/system32"
[ -d "$sys32" ] || { echo "gdipdiff: FAILED: no Wine prefix was made" >&2; exit 1; }

# a copy of DLL without the mark of Wine's own DLLs, which Wine loads from system32 as a Windows DLL (gdiplus=n): Wine
# takes its own gdiplus.dll in place of a DLL with the mark. Prints the time stamp and image size of its PE header, as
# gdipdiff.exe prints them for the gdiplus.dll it has, with "native" when that has no mark.
place() { # DLL
    python3 -I - "$1" "$sys32/gdiplus.dll" << 'EOF'
import struct, sys
d = bytearray(open(sys.argv[1], 'rb').read())
for mark in (b'Wine builtin DLL', b'Wine placeholder DLL'):
    if d[0x40:0x40 + len(mark)] == mark:
        d[0x40:0x40 + len(mark)] = bytes(len(mark))
open(sys.argv[2], 'wb').write(d)
pe = struct.unpack_from('<I', d, 0x3c)[0]
print('gdiplus.dll %08x %08x native' % (struct.unpack_from('<I', d, pe + 8)[0], struct.unpack_from('<I', d, pe + 80)[0]))
EOF
}

fail=0
for seed in $SEEDS; do
    for which in orig patched; do
        if [ "$which" = orig ]; then dll=$ORIG; else dll=$PATCHED; fi
        want=$(place "$dll")
        WINEDLLOVERRIDES="gdiplus=n;mscoree,mshtml=" wine "$EXE" "$ITERATIONS" "$seed" \
            > "$t/$which.txt" 2> "$t/$which.err" || echo "the run ended with an error" > "$t/$which.status"
        "$RUNNER/bin/wineserver" -w
        # its lines end in CR LF, as the C runtime of Windows writes them
        got=$(tr -d '\r' < "$t/$which.err" | grep '^gdiplus.dll ' || true)
        if [ -f "$t/$which.status" ] || [ ! -s "$t/$which.txt" ] || [ "$got" != "$want" ]; then
            echo "gdipdiff: FAILED: seed $seed did not run with the $which gdiplus.dll ($dll)"
            echo "gdipdiff: wanted \"$want\", got \"${got:-nothing}\""
            cat "$t/$which.status" 2> /dev/null || true
            tr -d '\r' < "$t/$which.err" | grep -v '^gdiplus.dll ' | tail -n 5
            rm -f "$t/$which.status"
            fail=1
            continue 2
        fi
    done
    if ! cmp -s "$t/orig.txt" "$t/patched.txt"; then
        echo "gdipdiff: FAILED: seed $seed: the outputs differ"
        diff "$t/orig.txt" "$t/patched.txt" | head -n 6 | cut -c1-300
        fail=1
    elif grep -q DIFFERENT "$t/orig.txt"; then
        echo "gdipdiff: FAILED: seed $seed: a thread got other results next to others than alone"
        fail=1
    else
        echo "gdipdiff: seed $seed: both print the same $(wc -l < "$t/orig.txt") lines"
    fi
done
[ "$fail" = 0 ] && echo "gdipdiff: all passed"
exit "$fail"
