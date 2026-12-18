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

# sound alone: a WAV that keeps the samples' format (16-bit FLAC: 16-bit PCM, Opus: 32-bit float)
ffmpeg -v error -f lavfi -i sine=sample_rate=44100 -t 0.5 -c:a flac -sample_fmt s16 "$tmp/tone.flac"
wav=$(prepare "$tmp/tone.flac")
[ "${wav##*.}" = wav ] && [ "$(codec "$wav")" = pcm_s16le ]
if ffmpeg -encoders 2>/dev/null | grep -q libopus; then
    ffmpeg -v error -f lavfi -i sine=sample_rate=48000 -t 0.5 -c:a libopus "$tmp/tone.opus"
    [ "$(codec "$(prepare "$tmp/tone.opus")")" = pcm_f32le ]
fi
# subtitles: SRT
printf 'WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nHello\n' > "$tmp/talk.vtt"
srt=$(prepare "$tmp/talk.vtt")
[ "${srt##*.}" = srt ] && grep -q '^00:00:01,000 --> 00:00:02,500' "$srt" && grep -q '^Hello' "$srt"
printf '%s\n' '[Script Info]' 'ScriptType: v4.00+' '' '[Events]' \
    'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text' \
    'Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,Merhaba' > "$tmp/talk.ass"
grep -q '^Merhaba' "$(prepare "$tmp/talk.ass")"
# pictures that FFmpeg reads and Premiere does not: PNG
if ffmpeg -encoders 2>/dev/null | grep -q ' qoi '; then
    ffmpeg -v error -f lavfi -i testsrc2=size=32x32 -frames:v 1 "$tmp/pic.qoi"
    [ "$(codec "$(prepare "$tmp/pic.qoi")")" = png ]
fi
if ffmpeg -decoders 2>/dev/null | grep -q librsvg; then
    printf '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="30"><rect width="40" height="30"/></svg>' \
        > "$tmp/pic.svg"
    [ "$(codec "$(prepare "$tmp/pic.svg")")" = png ]
fi

# the types for Premiere's Import: those that Premiere lacks or does not open under Wine
types=";$(python3 -I scripts/prepare_media.py --types);"
[[ $types == *';webm;'* && $types == *';flac;'* && $types == *';avi;'* && $types == *';vtt;'* ]]
[[ $types != *';mp4;'* && $types != *';wav;'* && $types != *';png;'* && $types != *';srt;'* ]]
# --import: a line for each requested file, in order; a cancel file stops it
job="$tmp/job"
mkdir "$job"
printf '%s\0' "$src" "$tmp/tone.flac" "$tmp/broken.mp4" > "$job/request"
PRNUX_MEDIA_OUTPUT="$tmp/copies" python3 -I scripts/prepare_media.py --import "$job" 2> /dev/null
mapfile -t lines < "$job/result"
[ "${#lines[@]}" = 3 ] && [ "${lines[0]}" = same ] && [[ ${lines[1]} == copy$'\t'"$tmp/copies/tone-"*.wav ]]
[[ ${lines[2]} == error$'\t'*'could not read it'* ]] && [ -f "${lines[1]#copy$'\t'}" ]
rm "$job/result"
touch "$job/cancel"
PRNUX_MEDIA_OUTPUT="$tmp/copies" timeout 10 python3 -I scripts/prepare_media.py --import "$job" 2> /dev/null
[ "$(cut -f1 "$job/result" | sort -u)" = error ]

# Another process encoding in this output directory must not block a native probe.
(
    flock -x 9
    [[ $(timeout 5 python3 -I scripts/prepare_media.py "$out" "$src" 9>&-) == "$src" ]]
) 9>"$out/.prepare.lock"
echo 'prepare_media: passed'
