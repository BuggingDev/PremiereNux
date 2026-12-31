#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the launcher's helpers into a folder. One whose library is not there is left out, and the launcher goes on
# with what it does without it.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?output folder required}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" >/dev/null && break; done
fi
mkdir -p "$out"
tmp=$(mktemp -d "$out/.launch-XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
python3 -IB "$here/defaults.py" >"$tmp/defaults.h"
python3 -IB "$here/defaults.py" media >"$tmp/media.h"
python3 -IB "$here/defaults.py" formats >"$tmp/formats.h"
build() { # NAME [PACKAGES]
    local name=$1 pkg=${2:-} flags=()
    if [ -n "$pkg" ]; then
        # shellcheck disable=SC2086
        if ! pkg-config --exists $pkg 2>/dev/null; then
            echo "premierenux-$name is left out: it needs pkg-config and the headers of $pkg" >&2
            return 0
        fi
        # shellcheck disable=SC2086
        read -r -a flags <<< "$(pkg-config --cflags --libs $pkg)"
    fi
    "$CC" -std=c11 -O2 -Wall -Wextra -I"$tmp" "$here/$name.c" "${flags[@]}" -pthread -o "$tmp/$name"
    chmod 755 "$tmp/$name"
    mv -f "$tmp/$name" "$out/premierenux-$name"
}
build fonts
build import
build prepare json-c
build audio libpulse
build renderer zlib
build media xcb
build probe "libavformat libavcodec libavutil json-c"
