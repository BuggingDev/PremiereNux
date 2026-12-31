#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 PremiereNux contributors
# Runs fontlist.exe (fontlist.c, built by ../build.sh with FONTLIST_EXE=...) with a gdiplus.dll in a new Wine prefix in
# TMPDIR, without changing the runner. One installed font cannot be read, the first, the second or the third one.
#   fontlist.sh FONTLIST_EXE RUNNER_DIR DLL
set -eu
[ $# = 3 ] || { sed -n '4,6s/^# \{0,1\}//p' "$0"; exit 2; }
t=$(mktemp -d)
export WINEPREFIX="$t/pfx" WINEDEBUG=-all DISPLAY='' WAYLAND_DISPLAY='' WINEDLLOVERRIDES="mscoree,mshtml=;winedbg.exe=d"
trap '"$2/bin/wineserver" -k 2> /dev/null || true; rm -rf "$t"' EXIT
"$2/bin/wine" reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d null /f > /dev/null 2>&1
"$2/bin/wineserver" -w
# a copy without the mark of Wine's own DLLs, which Wine loads from system32 as a Windows DLL (as in gdipbench.sh)
python3 -I - "$3" "$WINEPREFIX/drive_c/windows/system32/gdiplus.dll" << 'PY'
import sys
d = bytearray(open(sys.argv[1], 'rb').read())
mark = b'Wine builtin DLL'
if d[0x40:0x40 + len(mark)] == mark:
    d[0x40:0x40 + len(mark)] = bytes(len(mark))
open(sys.argv[2], 'wb').write(d)
PY
export WINEDLLOVERRIDES="gdiplus=n;mscoree,mshtml=;winedbg.exe=d"
cp "$1" "$WINEPREFIX/drive_c/fontlist.exe"
fail=0
for n in 1 2 3; do
    timeout 60 "$2/bin/wine" 'C:\fontlist.exe' $n 2> "$t/err" || { echo "font $n unreadable: FAILED"; fail=1; }
    grep -a 'Unhandled' "$t/err" || true
    grep -qa '^gdiplus.dll native' "$t/err" || { echo "the runner's own gdiplus.dll ran, not $3"; fail=1; }
done
[ "$fail" = 0 ] && echo "fontlist: passed"
exit "$fail"
