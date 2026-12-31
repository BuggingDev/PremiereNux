#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 PremiereNux contributors
# Runs locale.exe (locale.c, built by ../build.sh with LOCALE_EXE=...) with a ucrtbase.dll in a new Wine prefix in
# TMPDIR, without changing the runner. Numbers are read while another thread changes the locale.
#   locale.sh LOCALE_EXE RUNNER_DIR DLL
set -eu
[ $# = 3 ] || { sed -n '4,6s/^# \{0,1\}//p' "$0"; exit 2; }
t=$(mktemp -d)
export WINEPREFIX="$t/pfx" WINEDEBUG=-all DISPLAY='' WAYLAND_DISPLAY='' WINEDLLOVERRIDES="mscoree,mshtml=;winedbg.exe=d"
trap '"$2/bin/wineserver" -k 2> /dev/null || true; rm -rf "$t"' EXIT
"$2/bin/wine" reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d null /f > /dev/null 2>&1
"$2/bin/wineserver" -w
# a copy without the mark of Wine's own DLLs, under a name of its own: the program loads it next to the runner's
python3 -I - "$3" "$WINEPREFIX/drive_c/crt.dll" << 'PY'
import sys
d = bytearray(open(sys.argv[1], 'rb').read())
mark = b'Wine builtin DLL'
if d[0x40:0x40 + len(mark)] == mark:
    d[0x40:0x40 + len(mark)] = bytes(len(mark))
open(sys.argv[2], 'wb').write(d)
PY
cp "$1" "$WINEPREFIX/drive_c/locale.exe"
if timeout 60 "$2/bin/wine" 'C:\locale.exe' 2> /dev/null; then echo "locale: passed"; else echo "locale: FAILED"; exit 1; fi
