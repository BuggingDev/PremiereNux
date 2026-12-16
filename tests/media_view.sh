#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
if ! command -v fusermount3 >/dev/null || ! pkg-config --exists fuse3 || [ ! -w /dev/fuse ]; then
    echo 'media_view: skipped (FUSE 3 required)'
    exit 0
fi
tmp=$(mktemp -d)
cleanup() {
    if mountpoint -q "$tmp/view"; then fusermount3 -u "$tmp/view" || return 1; fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
mkdir -p "$tmp/view" "$tmp/src/!YENİ KLİPLER" "$tmp/src/.secret"
bash media-view/build.sh "$tmp/program"
printf video > "$tmp/src/!YENİ KLİPLER/!maç.MP4"
printf data > "$tmp/src/file.txt"
printf hidden > "$tmp/src/.secret/hidden.png"
ln -s "$tmp/src/file.txt" "$tmp/src/link.png"
ln -s "$tmp/src/!YENİ KLİPLER" "$tmp/src/alias"
"$tmp/program" -o ro,auto_unmount "$tmp/view"
view="$tmp/view$tmp/src"
[ "$(cat "$view/!YENİ KLİPLER/!maç.MP4")" = video ]
[ ! -e "$view/file.txt" ]
[ ! -e "$view/link.png" ]
[ ! -e "$view/alias/!maç.MP4" ]
[ ! -e "$view/.secret/hidden.png" ]
[ ! -w "$view/!YENİ KLİPLER/!maç.MP4" ]
[ "$(ls -1 "$view")" = '!YENİ KLİPLER' ]
echo 'media_view: passed'
