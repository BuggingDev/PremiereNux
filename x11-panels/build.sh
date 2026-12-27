#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?output path required}
cc=${CC:-cc}
if [ -z "${CC:-}" ] && ! command -v cc >/dev/null; then
    if command -v gcc >/dev/null; then cc=gcc; else cc=clang; fi
fi
mkdir -p "$(dirname "$out")"
tmp=$(mktemp "$out.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
flags=(-lxcb)
if pkg-config --exists xcb xcb-damage 2>/dev/null; then
    read -r -a flags <<< "$(pkg-config --cflags --libs xcb xcb-damage)"
    flags+=(-DHAVE_XCB_DAMAGE)
elif pkg-config --exists xcb 2>/dev/null; then
    read -r -a flags <<< "$(pkg-config --cflags --libs xcb)"
fi
"$cc" -O2 -std=c11 -Wall -Wextra -o "$tmp" "$here/panels.c" "${flags[@]}"
chmod 755 "$tmp"
mv -f -- "$tmp" "$out"
