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
export WINEPREFIX="$tmp" PRNUX_THREAD_HINTS=0 PRNUX_FAST_CUTS=1
mkdir -p "$tmp/dosdevices/c:"
# shellcheck disable=SC2046
cc -O2 -pthread -Wall -Wextra -o "$tmp/check" tests/playback_video.c \
    $(pkg-config --cflags --libs libavcodec libavformat libswscale libavutil)
extra=(-threads 3)
clip() {
    ffmpeg -nostdin -loglevel error -y -f lavfi -i "testsrc2=size=${1}x${2}:rate=30" \
        -frames:v "$3" -c:v "${CODEC:-libx264}" "${extra[@]}" -g 12 -bf "${BF:-2}" -preset ultrafast \
        -colorspace bt709 -color_range tv "$tmp/dosdevices/c:/test.MP4"
    if [ "$1" = 642 ]; then cp "$tmp/dosdevices/c:/test.MP4" "$tmp/dosdevices/c:/other.MP4"; fi
    timeout 45 "$tmp/check" "$@"
}
clip 642 360 170
# Shift frame 95 by 0.6 frames so it falls in slot 96, leaving a timestamp
# gap at the first scrub target without changing the clip's overall rate.
sync=(-fps_mode passthrough)
if ! ffmpeg -hide_banner -h full 2>/dev/null | grep -q -- '-fps_mode'; then
    sync=(-vsync 0)  # FFmpeg 5.0
fi
ffmpeg -nostdin -loglevel error -y -f lavfi -i "testsrc2=size=642x360:rate=30" \
    -vf 'settb=1/300,setpts=PTS+6*eq(N\,95)' -enc_time_base 1/300 "${sync[@]}" \
    -frames:v 170 -c:v libx264 -threads 3 -g 12 -bf 2 -preset ultrafast \
    -colorspace bt709 -color_range tv "$tmp/dosdevices/c:/test.MP4"
TEST_GAP=1 timeout 45 "$tmp/check" 642 360 170
# Same AVC configuration and timestamps, different pixels at every position.
ffmpeg -nostdin -loglevel error -y -f lavfi -i "testsrc2=size=642x360:rate=30" \
    -vf negate -frames:v 170 -c:v libx264 -threads 3 -g 12 -bf 0 -preset ultrafast \
    -colorspace bt709 -color_range tv "$tmp/dosdevices/c:/cut.MP4"
TEST_CUT=1 BF=0 clip 642 360 170  # without reordered frames
cp "$tmp/dosdevices/c:/test.MP4" "$tmp/dosdevices/c:/other.MP4"
PRNUX_FAST_CUTS=0 TEST_OPT_OUT=1 timeout 45 "$tmp/check" 642 360 170
clip 720 1280 8
clip 1920 1080 170
clip 2560 1440 8
clip 3840 2160 16
if ffmpeg -hide_banner -encoders 2>/dev/null | grep -q ' libx265 '; then
    CODEC=libx265
    extra=(-x265-params log-level=error)
    clip 1920 1080 24
    BF=0 clip 7680 4320 6
fi
echo "playback_video: passed"
