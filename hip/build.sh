#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the HIP and hipFFT DLLs for Sapphire on AMD with the runner's winegcc.
#   build.sh FOLDER WINEGCC     (writes FOLDER/x86_64-unix/, the layout that WINEDLLPATH=FOLDER takes)
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
[ $# = 2 ] || { echo "usage: build.sh FOLDER WINEGCC" >&2; exit 2; }
mkdir -p "$1/x86_64-unix"
OUT=$(cd "$1/x86_64-unix" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "${tmp:?}"' EXIT
for part in amdhip64_6:premierenux-hip hipfft:premierenux-hipfft; do
    dll=${part%%:*}
    "$2" -O2 -Wall -Wextra -m64 -shared -fuse-ld=bfd -o "$tmp/$dll.dll" "$HERE/$dll.spec" "$HERE/${part#*:}.c" -ldl -lpthread
    # a new file under a new name: a running Premiere keeps the old one mapped
    cp "$tmp/$dll.dll.so" "$OUT/$dll.dll.so.new"
    mv -f "$OUT/$dll.dll.so.new" "$OUT/$dll.dll.so"
done
echo "built $OUT"
