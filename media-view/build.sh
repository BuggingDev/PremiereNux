#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-"$here/media-view"}
read -r -a flags <<< "$(pkg-config --cflags --libs fuse3)"
"${CC:-cc}" -O2 -Wall -Wextra "$here/media-view.c" "${flags[@]}" -o "$out.new"
mv -f "$out.new" "$out"
