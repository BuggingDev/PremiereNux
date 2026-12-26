#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
for tool in cc pkg-config ffmpeg timeout; do
    command -v "$tool" >/dev/null || { echo "playback_video: skipped (no $tool)"; exit 0; }
done
if ! pkg-config --exists 'libavcodec >= 59' libavformat libavutil 'libswscale >= 6' ||
   ! ffmpeg -hide_banner -encoders 2>/dev/null | grep -q ' libx264 '; then
    echo "playback_video: skipped (requires FFmpeg 5+ headers and libx264)"
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export WINEPREFIX="$tmp" PRNUX_THREAD_HINTS=0
mkdir -p "$tmp/dosdevices/c:"
# shellcheck disable=SC2046
cc -O2 -pthread -Wall -Wextra -o "$tmp/check" tests/playback_video.c \
    $(pkg-config --cflags --libs libavcodec libavformat libswscale libavutil)
clip() {
    ffmpeg -nostdin -loglevel error -y -f lavfi -i "testsrc2=size=${1}x${2}:rate=30" \
        -frames:v "$3" -c:v libx264 -threads 3 -g 12 -bf 2 -preset ultrafast \
        -colorspace bt709 -color_range tv "$tmp/dosdevices/c:/test.MP4"
    timeout 45 "$tmp/check" "$@"
}
clip 642 360 170
clip 720 1280 8
clip 1920 1080 170
clip 2560 1440 8
clip 3840 2160 16
echo "playback_video: passed"
