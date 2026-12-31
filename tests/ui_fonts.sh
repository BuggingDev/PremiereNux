#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
runner=${PRNUX_HOME:-$HOME/.local/share/premierenux}/runner
fonts="$tmp/drive_c/windows/Fonts"
mkdir -p "$fonts" "$tmp/other/share/wine/fonts" "$tmp/other/bin"
if ! command -v cc >/dev/null; then echo "ui_fonts: skipped (needs cc)"; exit 0; fi
cc -std=c11 -Wall -Wextra launch/fonts.c -o "$tmp/helper"
update() { "$tmp/helper" "$1/bin" "$tmp" "$2"; }
echo custom > "$fonts/Tahoma.ttf"
echo unknown > "$tmp/other/share/wine/fonts/tahomabd.ttf"
update "$tmp/other" 1
update "$tmp/other" 0
grep -qx custom "$fonts/Tahoma.ttf"
[[ ! -e "$fonts/tahomabd.ttf" ]]
if [[ -f "$runner/share/wine/fonts/tahoma.ttf" ]] &&
    [[ $(sha256sum "$runner/share/wine/fonts/tahoma.ttf" | cut -c1-64) == 90f1abad4da0ce03da5d2277ee75a9600ce812d37c90eab76e0838ffa7937e55 ]]; then
    update "$runner" 1
    [[ ! -e "$fonts/tahoma.ttf" ]]
    mv "$fonts/Tahoma.ttf" "$tmp/custom"
    update "$runner" 1
    [[ $(sha256sum "$fonts/tahoma.ttf" | cut -c1-64) == 5f495747fdf899dfcf7b34732a1685571b0be2ece3380cc135684ba8473c3843 ]]
    update "$runner" 0
    [[ ! -e "$fonts/tahoma.ttf" ]]
fi
echo "ui_fonts: passed"
