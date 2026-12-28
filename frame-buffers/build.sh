#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Builds premierenux_frames.so with the system's C compiler (gcc or clang).
#   build.sh [OUTPUT.so]     (default: ./premierenux_frames.so)
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-$HERE/premierenux_frames.so}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "error: no C compiler found (cc, gcc or clang)" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"
# a new file under a new name: a running Premiere keeps the old one mapped
"$CC" -O2 -Wall -Wextra -fPIC -shared -fvisibility=hidden -pthread -o "$OUT.new" "$HERE/premierenux_frames.c" -ldl
mv -f "$OUT.new" "$OUT"
echo "built $OUT"
