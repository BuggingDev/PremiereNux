#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks which MP4 files NukeAV leaves to Premiere's own importer (playback/route.s), and that the change of the
# plug-in can be taken back.
#   tests/nukeav_route.sh
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

python3 -IB - "$t" <<'PY'
import hashlib, sys
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, "scripts")
import nukeav_setup as setup

t = Path(sys.argv[1])
(t / "code").write_bytes(setup.ROUTE)
stock = bytearray(setup.FILE_SIZE)
for at, old, _ in setup.ROUTE_EDITS:
    stock[at:at + len(old)] = old
stock = bytes(stock)
image = setup.route(stock)
assert setup.routed(image) and not setup.routed(stock)
assert setup.unrouted(image) == stock and setup.unrouted(stock) == stock
for bad in (lambda: setup.route(image), lambda: setup.route(stock, back=True), lambda: setup.route(bytes(setup.FILE_SIZE))):
    try:
        bad()
    except ValueError:
        continue
    raise AssertionError("accepted a wrong plug-in")
plugin = t / "prefix" / setup.PLUGIN
plugin.parent.mkdir(parents=True)
plugin.write_bytes(stock)
assert setup.routing(t / "prefix") is None  # not a build we know
with patch.object(setup, "SHA256", hashlib.sha256(stock).hexdigest()):
    assert setup.routing(t / "prefix") == image
    setup.replace(plugin, image)
    assert setup.routing(t / "prefix") is None
    marker = t / "prefix" / setup.ALL_MP4
    marker.parent.mkdir()
    marker.touch()
    assert setup.routing(t / "prefix") == stock
PY

command -v as > /dev/null && command -v ld > /dev/null && command -v objcopy > /dev/null || { echo "nukeav_route: passed (no binutils for the rest)"; exit 0; }
as --64 -o "$t/route.o" playback/route.s
ld --section-start=.route=0x2829000 -e start -o "$t/route" "$t/route.o"
objcopy -j .route -O binary "$t/route" "$t/built"
cmp "$t/built" "$t/code"

if ! command -v ffmpeg > /dev/null || ! cc -o "$t/check" tests/nukeav_route.c -lavformat -lavcodec -lavutil 2> /dev/null; then
    echo "nukeav_route: passed (no FFmpeg with this layout for the files)"; exit 0
fi
v=(-f lavfi -i "testsrc2=size=320x180:rate=30:duration=1" -f lavfi -i "sine=duration=1")
make() { local name=$1; shift; ffmpeg -nostdin -v error "${v[@]}" "$@" "$t/$name"; }
x="-c:v libx264 -preset ultrafast"
make aac.mp4 $x -pix_fmt yuv420p -c:a aac
make full.mp4 $x -pix_fmt yuvj420p -c:a aac
make silent.mp4 $x -pix_fmt yuv420p -map 0:v
make tracks.mp4 $x -pix_fmt yuv420p -c:a aac -map 0:v -map 1:a -map 1:a
make aac.mov $x -pix_fmt yuv420p -c:a aac
adobe="aac.mp4 full.mp4 silent.mp4 tracks.mp4 aac.mov"
make opus.mp4 $x -pix_fmt yuv420p -c:a libopus
make mixed.mp4 $x -pix_fmt yuv420p -map 0:v -map 1:a -map 1:a -c:a:0 aac -c:a:1 libopus
make 444.mp4 $x -pix_fmt yuv444p -c:a aac
make ten.mp4 $x -pix_fmt yuv420p10le -c:a aac
make fragments.mp4 $x -pix_fmt yuv420p -c:a aac -movflags frag_keyframe+empty_moov
make aac.mkv $x -pix_fmt yuv420p -c:a aac
make sound.mp4 -map 1:a -c:a aac
make mpeg4.mp4 -c:v mpeg4 -c:a aac
nukeav="opus.mp4 mixed.mp4 444.mp4 ten.mp4 fragments.mp4 aac.mkv sound.mp4 mpeg4.mp4"
cd "$t"
for want in adobe nukeav; do
    for name in ${!want}; do
        got=$(./check code "$name")
        [ "${got% }" = "$want" ] || { echo "nukeav_route: $name went to $got, not $want"; exit 1; }
    done
done
echo "nukeav_route: passed"
