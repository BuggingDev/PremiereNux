#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks scripts/dark_menu.py, the colors that the launcher gives the prefix: the dark menus and window color, the dark
# face of Windows' own dialogs, and the button text that goes with the visual style (black where a style draws the
# buttons, light without one), on stand-ins for user.reg. A user.reg with every color already set gives no file.
set -eu
cd "$(dirname "$0")/.."
command -v python3 > /dev/null 2>&1 || { echo "dark_menu: skipped (no python3)"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
fail=0
check() { # WHAT GOT WANT
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2, expected $3"; fail=1; fi
}
# reg_file NAME THEME_ACTIVE [COLORS...]: a user.reg with the ThemeManager values (none for -) and the colors given
reg_file() {
    local name=$1 active=$2
    shift 2
    {
        printf 'WINE REGISTRY Version 2\n;; All keys relative to \\\\User\\\\S-1-5-21-0-0-0-1000\n\n#arch=win64\n\n'
        printf '[Control Panel\\\\Colors] 1797396305\n#time=1dd8d18388be34c\n'
        for c in "$@"; do printf '%s\n' "$c"; done
        printf '\n[Control Panel\\\\Desktop] 1797396305\n#time=1dd8d18388be34c\n'
        printf '"UserPreferencesMask"=hex:10,00,02,80,12,00,00,00\n\n'
        if [ "$active" != - ]; then
            printf '[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\ThemeManager] 1797396305\n'
            printf '#time=1dd8d18388be34c\n"ColorName"="NormalColor"\n'
            printf '"DllName"="C:\\\\windows\\\\resources\\\\themes\\\\light\\\\light.msstyles"\n'
            printf '"SizeName"="NormalSize"\n"ThemeActive"="%s"\n\n' "$active"
        fi
    } > "$t/$name.reg"
}
# run NAME: the exit status of dark_menu.py and the colors that it writes, one line
run() {
    rm -f "$t/out.reg"
    local rc=0
    python3 -I scripts/dark_menu.py "$t/$1.reg" "$t/out.reg" || rc=$?
    printf '%s' "$rc"
    [ -f "$t/out.reg" ] && tr -d '\r' < "$t/out.reg" | grep -E '^"(ButtonFace|ButtonText|GrayText|WindowText)"=' |
        sort | tr '\n' ' '
    return 0
}
dark='"ButtonFace"="43 43 43" "ButtonText"="0 0 0" "GrayText"="128 128 128" "WindowText"="220 220 220" '
light='"ButtonFace"="43 43 43" "ButtonText"="220 220 220" "GrayText"="128 128 128" "WindowText"="220 220 220" '

reg_file themed 1 '"ButtonFace"="245 245 245"' '"ButtonText"="0 0 0"' '"WindowText"="0 0 0"'
check "with a visual style: a dark face, black button text" "$(run themed)" "0$dark"
reg_file classic 0 '"ButtonFace"="245 245 245"' '"ButtonText"="0 0 0"'
check "with ThemeActive 0: light button text on the dark face" "$(run classic)" "0$light"
reg_file nostyle - '"ButtonFace"="245 245 245"'
check "without ThemeManager values: light button text" "$(run nostyle)" "0$light"
reg_file done 1 '"Menu"="30 30 30"' '"MenuBar"="30 30 30"' '"MenuText"="220 220 220"' '"MenuHilight"="62 62 62"' \
    '"Window"="29 29 29"' '"WindowText"="220 220 220"' '"ButtonFace"="43 43 43"' '"GrayText"="128 128 128"' \
    '"ButtonText"="0 0 0"'
check "every color set already: no file" "$(run done)" 1
sed -i 's/"ThemeActive"="1"/"ThemeActive"="0"/' "$t/done.reg"
check "the same colors after the visual style is turned off: light button text" "$(run done)" "0$light"
check "a user.reg that is missing: the colors" "$(rm -f "$t/none.reg"; run none)" "0$light"
[ "$fail" = 0 ] || { echo "dark_menu: FAILED"; exit 1; }
echo "dark_menu: passed"
