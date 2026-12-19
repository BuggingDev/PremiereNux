#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
# The view lists every type that Premiere imports or prepare_media.py converts.
python3 -IB - <<'PY'
import re
import sys
sys.path.insert(0, 'scripts')
import prepare_media
source = open('media-view/media-view.c').read()
start = source.index('suffixes[] = {')
listed = set(re.findall(r'"([^"]+)"', source[start:source.index('NULL', start)]))
missing = (prepare_media.PREMIERE | prepare_media.KINDS | {'mbr'}) - listed
assert not missing, 'media-view.c lacks ' + ' '.join(sorted(missing))
PY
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
printf sub > "$tmp/src/!YENİ KLİPLER/talk.ASS"
printf lut > "$tmp/src/look.cube"
printf pack > "$tmp/src/!YENİ KLİPLER/Geçiş Paketi (Legacy).MBR"
printf archive > "$tmp/src/!YENİ KLİPLER/Geçiş Paketi (Legacy).zip"
printf program > "$tmp/src/setup.exe"
printf hidden > "$tmp/src/.secret/hidden.png"
ln -s "$tmp/src/file.txt" "$tmp/src/link.png"
ln -s "$tmp/src/!YENİ KLİPLER" "$tmp/src/alias"
"$tmp/program" -o ro,auto_unmount "$tmp/view"
view="$tmp/view$tmp/src"
[ "$(cat "$view/!YENİ KLİPLER/!maç.MP4")" = video ]
[ "$(cat "$view/!YENİ KLİPLER/talk.ASS")" = sub ] && [ "$(cat "$view/look.cube")" = lut ]
[ "$(cat "$view/!YENİ KLİPLER/Geçiş Paketi (Legacy).MBR")" = pack ]
[ ! -w "$view/!YENİ KLİPLER/Geçiş Paketi (Legacy).MBR" ]
[ ! -e "$view/!YENİ KLİPLER/Geçiş Paketi (Legacy).zip" ]
[ "$(LC_ALL=C ls -1 "$view/!YENİ KLİPLER")" = $'!maç.MP4\nGeçiş Paketi (Legacy).MBR\ntalk.ASS' ]
[ ! -e "$view/file.txt" ] && [ ! -e "$view/setup.exe" ]
[ ! -e "$view/link.png" ]
[ ! -e "$view/alias/!maç.MP4" ]
[ ! -e "$view/.secret/hidden.png" ]
[ ! -w "$view/!YENİ KLİPLER/!maç.MP4" ]
[ "$(LC_ALL=C ls -1 "$view")" = $'!YENİ KLİPLER\nlook.cube' ]
echo 'media_view: passed'
