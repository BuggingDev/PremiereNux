#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
if ! command -v ffprobe >/dev/null || ! ffmpeg -encoders 2>/dev/null | grep -q libx264; then
    echo "prepare_media: skipped (need FFmpeg with libx264)"
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp/!YENİ KLİPLER" "$tmp/other"
src="$tmp/!YENİ KLİPLER/test maç.mp4"
out="$tmp/cache"
prepare() {  # prepare [--seek] FILE
    if [ "$1" = --seek ]; then python3 -I scripts/prepare_media.py --seek "$out" "${@:2}"
    else python3 -I scripts/prepare_media.py "$out" "$@"; fi
}
codec() { ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$1"; }
ffmpeg -v error -f lavfi -i testsrc2=size=96x64:rate=120 -f lavfi -i sine -t 0.5 \
    -c:v libx264 -c:a aac "$src"
[ "$(prepare "$src")" = "$src" ]
ffmpeg -v error -i "$src" -map 0 -c copy "$tmp/remux.mkv"
remux=$(prepare "$tmp/remux.mkv")
[ "$(codec "$remux")" = $'h264\naac' ]
ffmpeg -v error -i "$src" -map 0:v -c copy -f hash - > "$tmp/orig"
ffmpeg -v error -i "$remux" -map 0:v -c copy -f hash - > "$tmp/out"
cmp "$tmp/orig" "$tmp/out"
ffmpeg -v error -i "$src" -map 0:v -map 0:a -map 0:a -c:v mpeg4 -c:a aac "$tmp/unsupported.mp4"
copy=$(prepare "$tmp/unsupported.mp4")
[ "$(codec "$copy")" = $'h264\naac\naac' ]
[ "$(prepare "$tmp/unsupported.mp4")" = "$copy" ]
cp "$tmp/unsupported.mp4" "$tmp/other/unsupported.mp4"
[ "$(prepare "$tmp/other/unsupported.mp4")" != "$copy" ]
touch -d @1000000000 "$tmp/unsupported.mp4"
[ "$(prepare "$tmp/unsupported.mp4")" != "$copy" ]
if ffmpeg -encoders 2>/dev/null | grep -q libwebp; then
    ffmpeg -v error -i "$src" -frames:v 1 -c:v libwebp "$tmp/photo.webp"
    [ "$(codec "$(prepare "$tmp/photo.webp")")" = png ]
fi
# key frames: the copies have one every 15 frames; --seek copies H.264 whose key frames are further apart than 30
gap() { ffprobe -v error -select_streams v:0 -show_entries packet=flags -of csv=p=0 "$1" |
    awk '/^K/ { if (n && NR - n > m) m = NR - n; n = NR } END { print m + 0 }'; }
[ "$(gap "$copy")" -le 15 ]
long="$tmp/long gop.mp4" short="$tmp/short.mp4"
ffmpeg -v error -f lavfi -i testsrc2=size=96x64:rate=120 -f lavfi -i sine -t 3 -c:v libx264 -g 250 -c:a aac "$long"
ffmpeg -v error -f lavfi -i testsrc2=size=96x64:rate=120 -t 1 -c:v libx264 -g 10 "$short"
[ "$(gap "$long")" -gt 30 ]
[ "$(prepare "$long")" = "$long" ]
sought=$(prepare --seek "$long")
[ "$sought" != "$long" ] && [ "$(gap "$sought")" -le 15 ] && [ "$(codec "$sought")" = $'h264\naac' ]
[ "$(prepare --seek "$long")" = "$sought" ]
[ "$(prepare --seek "$short")" = "$short" ]
[ "$(prepare --seek "$tmp/unsupported.mp4")" = "$(prepare "$tmp/unsupported.mp4")" ]
echo broken > "$tmp/broken.mp4"
if prepare "$tmp/broken.mp4" 2>/dev/null; then exit 1; fi
[ -z "$(find "$out" -name '.converting-*' -print -quit)" ]

# Another process encoding in this output directory must not block a native probe.
(
    flock -x 9
    [[ $(timeout 5 python3 -I scripts/prepare_media.py "$out" "$src" 9>&-) == "$src" ]]
) 9>"$out/.prepare.lock"
echo 'prepare_media: passed'
