#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?output folder required}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" >/dev/null && break; done
fi
mkdir -p "$out"
tmp=$(mktemp -d "$out/.launch-XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
build() {
    local name=$1 pkg=$2 flags
    read -r -a flags <<< "$(pkg-config --cflags --libs "$pkg")"
    "$CC" -std=c11 -O2 -Wall -Wextra -I"$tmp" "$here/$name.c" "${flags[@]}" -o "$tmp/$name"
    chmod 755 "$tmp/$name"
    mv -f "$tmp/$name" "$out/premierenux-$name"
}
if pkg-config --exists json-c 2>/dev/null; then
    python3 -IB "$here/defaults.py" >"$tmp/defaults.h"
    build prepare json-c
fi
if pkg-config --exists libpulse 2>/dev/null; then
    build audio libpulse
fi
if pkg-config --exists glib-2.0 2>/dev/null; then
    python3 -IB "$here/defaults.py" fonts >"$tmp/faces.h"
    build fonts glib-2.0
    python3 -IB "$here/defaults.py" media >"$tmp/media.h"
    build import glib-2.0
fi
if pkg-config --exists libavformat libavcodec libavutil json-c 2>/dev/null; then
    python3 -IB "$here/defaults.py" formats >"$tmp/formats.h"
    build probe "libavformat libavcodec libavutil json-c"
fi
