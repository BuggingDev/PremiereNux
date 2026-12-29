#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Opens and renders a NuxLink job in a real Blender. BLENDER=/path/to/blender picks the program.
set -eu
cd "$(dirname "$0")/.."
blender="${BLENDER:-$(command -v blender || true)}"
python3 -IB scripts/nuxlink_blender.py --help >/dev/null
if [ -z "$blender" ] || ! command -v ffmpeg >/dev/null; then
    echo "skipped: opening and rendering a job (needs Blender 4.2 or newer and FFmpeg)"
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Brightness counts the source pictures, so a wrong speed or trim shows.
ffmpeg -v error -f lavfi -i "color=black:s=320x180:r=60:d=4,format=gray,geq=lum='16+N*0.9'" -pix_fmt yuv420p \
    -c:v libx264 -crf 4 "$work/ramp ş%20.mp4"
ffmpeg -v error -f lavfi -i "color=0x0000ff:s=320x180:r=24:d=3" -pix_fmt yuv420p -c:v libx264 -crf 4 "$work/blue.mp4"
ffmpeg -v error -f lavfi -i "color=red:s=320x180" -frames:v 1 "$work/still.png"
echo "not a film" > "$work/broken.mp4"
export BLENDER_USER_RESOURCES="$work/settings" PYTHONDONTWRITEBYTECODE=1
"$blender" -noaudio --background --factory-startup --python-exit-code 3 --python tests/nuxlink_blender.py -- "$work" \
    > "$work/log" 2>&1 || { tail -40 "$work/log"; exit 1; }
grep -E "NUXLINK-TEST-OK|^render_complete" "$work/log"

# The installer: add, load in a new Blender, remove.
python3 -IB scripts/nuxlink_blender.py --blender "$blender"
# A running Blender would save its own settings over the change.
"$blender" -noaudio --background --python-expr "import time; time.sleep(5)" >/dev/null 2>&1 &
running=$!
sleep 2
if python3 -IB scripts/nuxlink_blender.py --blender "$blender" --remove 2>"$work/refused"; then exit 1; fi
grep -q "close Blender first" "$work/refused"
wait "$running"
check() {
    "$blender" -noaudio --background --python-exit-code 3 --python-expr \
        "import bpy; assert ('bl_ext.user_default.nuxlink' in bpy.context.preferences.addons) is $1" >"$work/log" 2>&1 ||
        { tail -20 "$work/log"; exit 1; }
}
check True
python3 -IB scripts/nuxlink_blender.py --blender "$blender" --remove
check False
test -f nuxlink/blender/__init__.py
