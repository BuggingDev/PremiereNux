#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Compare the shared launch path with the standalone helpers on a private prefix.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export USER=tester PRNUX_HOME="$tmp/home" WINEPREFIX="$tmp/prefix" PP_DIR="$tmp/Premiere 2027"
export PRNUX_EXT_CHECK=1 PRNUX_DARK_MENU=1 PRNUX_PREMIERE_SETTINGS=1 PRNUX_SCR_DIALOG=0 PRNUX_IMPORT_CONVERT=1
user="$WINEPREFIX/drive_c/users/tester"
cep="$user/AppData/Roaming/Adobe/CEP/extensions"
mkdir -p "$cep" "$PP_DIR/AMT" "$tmp/logs" "$tmp/disabled" "$tmp/broken" "$PRNUX_HOME"
ln -s "$PWD/nuxlink/panel" "$cep/NuxLink"
echo '<Data key="ProductVersion">27.0.1</Data>' > "$PP_DIR/AMT/application.xml"
printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/user.reg"
python3 -IB scripts/premiere_extensions.py check "$WINEPREFIX" "$PP_DIR" "$tmp/cep.reg" >/dev/null
python3 -IB scripts/dark_menu.py "$WINEPREFIX/user.reg" "$tmp/menu.reg"
python3 -IB scripts/prepare_media.py --types > "$tmp/types"
python3 -IB scripts/launch_prepare.py "$tmp/logs" "$user" 20 > "$tmp/actual"
cmp "$tmp/types" "$tmp/actual"
cmp "$tmp/cep.reg" "$tmp/logs/cep.reg"
cmp "$tmp/menu.reg" "$tmp/logs/menu.reg"
grep -q 'org.buggingdev.nuxlink' "$tmp/logs/extensions.log"
grep -q '^"ShowCrashDialog"=dword:00000000' "$tmp/logs/crash.reg"
grep -qF '[HKEY_CURRENT_USER\Software\Wine\WineDbg]' "$tmp/logs/crash.reg"
[ -s "$user/Documents/Adobe/Premiere Pro/27.0/Profile-tester/Adobe Premiere Pro Prefs" ]
PRNUX_EXT_CHECK=0 PRNUX_DARK_MENU=0 PRNUX_IMPORT_CONVERT=0 PRNUX_PREMIERE_SETTINGS=0 PRNUX_SCR_DIALOG=1 PRNUX_CRASH_DIALOG=1 \
    python3 -IB scripts/launch_prepare.py "$tmp/disabled" "$tmp/other" 30 > "$tmp/empty"
[ ! -s "$tmp/empty" ] && [ ! -e "$tmp/other" ] || exit 1
[ ! -e "$tmp/disabled/cep.reg" ] && [ ! -e "$tmp/disabled/menu.reg" ] &&
    [ ! -e "$tmp/disabled/crash.reg" ] || exit 1
# A failed extension check cannot block settings, menus or Import.
python3 -IB - "$tmp/broken" "$tmp/other" <<'PY' > "$tmp/actual"
from pathlib import Path
import sys
sys.path.insert(0, str(Path("scripts").resolve()))
import launch_prepare, premiere_extensions
def fail(*args):
    raise RuntimeError("bad extension")
premiere_extensions.check_cached = fail
launch_prepare.prepare(Path(sys.argv[1]), sys.argv[2], 30)
PY
grep -q 'bad extension' "$tmp/broken/extensions.log"
cmp "$tmp/types" "$tmp/actual"
cmp "$tmp/menu.reg" "$tmp/broken/menu.reg"
[ -s "$tmp/other/Documents/Adobe/Premiere Pro/27.0/Profile-other/Adobe Premiere Pro Prefs" ]
echo 'launch preparation: passed'
