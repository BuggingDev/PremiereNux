#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
export WINEPREFIX="$t/prefix" PRNUX_CONFIG="$t/config" WINE_BIN_DIR="$t/runner/bin"
unset PRNUX_PLUGIN_LOCK
mkdir -p "$WINEPREFIX/drive_c" "$WINE_BIN_DIR"
echo original >"$WINEPREFIX/system.reg"
media="$WINEPREFIX/drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore"
tool=scripts/install_plugin.sh
printf 'MZfirst' >"$t/Demo.prm"
"$tool" "$t/Demo.prm"
cmp "$t/Demo.prm" "$media/Demo.prm"
test -z "$(find "$t/plugin-backups" -name Demo.prm)"
backup=$(find "$t/plugin-backups" -mindepth 1 -maxdepth 1 -type d)
"$tool" --restore "$backup"
test ! -e "$media/Demo.prm"
"$tool" --restore "$backup"
cmp "$t/Demo.prm" "$media/Demo.prm"
if flock "$WINEPREFIX.plugins.lock" "$tool" "$t/Demo.prm" 2>/dev/null; then exit 1; fi
if "$tool" --restore "$t" 2>/dev/null; then exit 1; fi
touch "$t/empty.aex"
if "$tool" "$t/empty.aex" 2>/dev/null; then exit 1; fi
test ! -e "$media/empty.aex"
mkdir "$t/outside"
ln -s "$t/outside" "$media/dummy.aex"
echo MZ >"$t/dummy.aex"
if "$tool" "$t/dummy.aex" 2>/dev/null; then exit 1; fi
test -L "$media/dummy.aex"
if command -v 7zz >/dev/null || command -v 7z >/dev/null; then
    python3 - "$t" <<'PY'
from zipfile import ZipFile
from pathlib import Path
import sys
root = Path(sys.argv[1])
with ZipFile(root / 'suite.zip', 'w') as z:
    for name in ('Product AVX/Setup.exe', 'Product AE/Adobe Setup.exe', 'Extras/Other.exe'):
        z.writestr(name, b'MZ')
with ZipFile(root / 'multi.zip', 'w') as z:
    z.writestr('x.exe', b'MZ')
    z.writestr('y.exe', b'MZ')
with ZipFile(root / 'plug.zip', 'w') as z:
    z.writestr('folder/Filter.aex', b'MZdemo')
    z.writestr('../../unexpected', b'bad')
PY
    test "$("$tool" --inspect "$t/suite.zip")" = 'Product AE/Adobe Setup.exe'
    if "$tool" --inspect "$t/multi.zip" 2>/dev/null; then exit 1; fi
    test "$("$tool" --inspect --member y.exe "$t/multi.zip")" = 'y.exe'
    "$tool" "$t/plug.zip"
    test "$(cat "$media/Filter.aex")" = MZdemo
    test ! -e "$t/unexpected"
fi
touch "$WINEPREFIX/.nuxfx-shared"
mkdir "$t/plugin-backups/older"
echo older > "$t/plugin-backups/older/system.reg"
if "$tool" --restore "$t/plugin-backups/older" 2>/dev/null; then exit 1; fi
test -f "$WINEPREFIX/.nuxfx-shared"
grep -qx original "$WINEPREFIX/system.reg"
echo "Plug-in installer tests passed"
