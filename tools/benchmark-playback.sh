#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Times playback/prnux-video.c on NVDEC, without Premiere. The clip is opened read-only.
#   tools/benchmark-playback.sh [CLIP.mp4 [OTHER_PRNUX_VIDEO.c]]
# CLIP: 1920x1080 H.264, 8-bit BT.709, 1,250 frames or more (default: a generated one). With another version of
# the reader, both decode the clip in alternation and every compared frame must have the same pixels.
set -eu
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
[ $# -le 2 ] || { sed -n '4,8s/^# \{0,1\}//p' "$0" >&2; exit 2; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export WINEPREFIX="$tmp" PRNUX_THREAD_HINTS=0 PRNUX_NVDEC=1 PRNUX_VIDEO_TRACE=0
mkdir -p "$tmp/dosdevices/c:"
clip="$tmp/dosdevices/c:/clip.mp4"
if [ $# -ge 1 ]; then
    ln -s -- "$(realpath -e -- "$1")" "$clip"
else
    ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=1920x1080:rate=60 -frames:v 1300 \
        -c:v libx264 -g 120 -bf 0 -preset ultrafast -colorspace bt709 -color_range tv "$clip"
fi
read -r -a flags <<< "$(pkg-config --cflags --libs libavcodec libavformat libswscale libavutil)"
build() { "${CC:-cc}" -std=gnu11 -Wall -Wextra -O3 -pthread "$@" "$here/benchmark-playback.c" "${flags[@]}"; }
build -o "$tmp/new"
run() { echo "$1"; timeout 60 "$tmp/$2" 2> "$tmp/log" || { cat "$tmp/log" >&2; exit 1; }; }
if [ $# = 2 ]; then
    build -DREADER="\"$(realpath -e -- "$2")\"" -o "$tmp/old"
    for v in old new; do timeout 60 "$tmp/$v" sums > "$tmp/$v.txt" 2> "$tmp/log" || { cat "$tmp/log" >&2; exit 1; }; done
    [ -s "$tmp/new.txt" ] && cmp "$tmp/old.txt" "$tmp/new.txt"
    echo "$(wc -l < "$tmp/new.txt") frames compared, same pixels"
    run "$2" old
    run playback/prnux-video.c new
    run playback/prnux-video.c new
    run "$2" old
else
    run playback/prnux-video.c new
fi
