#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Builds premierenux_images.so and premierenux-images with the system's C compiler (gcc or clang).
#   build.sh [FOLDER]     (default: this folder)
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-$HERE}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "error: no C compiler found (cc, gcc or clang)" >&2; exit 1; }
mkdir -p "$OUT"
# new files under new names: a running Premiere keeps the old ones mapped
"$CC" -std=gnu11 -O2 -Wall -Wextra -fPIC -shared -fvisibility=hidden -o "$OUT/premierenux_images.so.new" \
    "$HERE/premierenux_images.c" -ldl
"$CC" -std=gnu11 -O2 -Wall -Wextra -o "$OUT/premierenux-images.new" "$HERE/premierenux-images.c"
mv -f "$OUT/premierenux_images.so.new" "$OUT/premierenux_images.so"
mv -f "$OUT/premierenux-images.new" "$OUT/premierenux-images"
echo "built $OUT/premierenux_images.so and premierenux-images"
