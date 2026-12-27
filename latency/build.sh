#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?output path required}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" >/dev/null && break; done
fi
mkdir -p "$(dirname "$out")"
tmp=$(mktemp "$out.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
"$CC" -std=c11 -O2 -Wall -Wextra -o "$tmp" "$here/latency.c"
chmod 755 "$tmp"
mv -f -- "$tmp" "$out"
