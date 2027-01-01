#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise the installed layout and compare the helpers with their original paths.
set -eu
cd "$(dirname "$0")/.."
if ! command -v cc >/dev/null; then
    echo 'native_media: no compiler'
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp -r scripts "$tmp/"
bash launch/build.sh "$tmp/lib"
bash latency/build.sh "$tmp/lib/premierenux-latency"
python3 -IB - "$tmp" <<'PY'
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
sys.path.insert(0, str(root / "scripts"))
import prepare_media as media
prefix = root / "prefix with spaces"
prefix.mkdir()
env = dict(os.environ, WINEPREFIX=str(prefix), PRNUX_HOME=str(root), PRNUX_MEDIA_OUTPUT=str(root / "out"))
# Hold a harmless stand-in open without racing its process name.
cmd = ["Adobe Premiere Pro.exe", "-c", "print('ready',flush=True); input()"]
child = subprocess.Popen(cmd, executable=sys.executable, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
try:
    assert child.stdout.readline() == b"ready\n"
    for mode in ["premiere-pids", "prefix-pids"]:
        helper = [root / "lib/premierenux-latency", mode]
        assert str(child.pid) in subprocess.check_output(helper, env=env, text=True).splitlines()
        assert not subprocess.check_output(helper, env=dict(env, WINEPREFIX=str(prefix) + "2"))
finally:
    child.communicate(b"\n", timeout=5)

# A Wine relaunch helper can remain in a shared prefix after Premiere
# exits. Its target path alone must not block the next launch. Map the
# images in stand-ins so both PID detectors see real /proc entries.
editor = "Adobe Premiere Pro.exe"
helper = "dvaapprelauncher.exe"
for name in (editor, helper):
    (prefix / name).write_bytes(b"test")
standin = """
import mmap, sys
images = []
for path in sys.argv[1:-1]:
    with open(path, 'rb') as f:
        images.append(mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ))
print('ready', flush=True)
input()
"""
for files in ([helper], [editor], [helper, editor]):
    cmd = [sys.executable, "-c", standin, *(str(prefix / name) for name in files), editor]
    child = subprocess.Popen(cmd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        assert child.stdout.readline() == b"ready\n"
        for native in ("1", "0"):
            config = dict(env, PRNUX_CONFIG="/dev/null", PRNUX_NATIVE_LAUNCH=native)
            for pattern in ("Adobe Premiere Pro[.]exe", "."):
                check = ['bash', '-c', '. "$PRNUX_HOME/scripts/common.sh"; prnux_prefix_pids "$1"', 'check', pattern]
                pids = subprocess.check_output(check, env=config, text=True).splitlines()
                assert (str(child.pid) in pids) == (pattern == "." or editor in files), (native, pattern, files)
    finally:
        child.communicate(b"\n", timeout=5)

fonts = prefix / "drive_c/windows/Fonts"
fonts.mkdir(parents=True)
for name in ("Tahoma.ttf", "tahomabd.ttf"):
    (fonts / name).write_bytes(b"custom")
for mode in ("1", "0"):
    subprocess.run([root / "lib/premierenux-fonts", root / "bin", prefix, mode], check=True)
assert sorted(p.read_bytes() for p in fonts.iterdir()) == [b"custom", b"custom"]

job = root / "job"
job.mkdir()
request, result = job / "request", job / "result"
out = root / "out"
out.mkdir()
helper = [root / "lib/premierenux-import", job]
paths = [root / s for s in ("✳ İ ş.flac", "a ___#b.OPUS", "x"*47 + " #abc.avi", "native.wav")]
for path in paths:
    path.touch()
request.write_bytes(b"".join(os.fsencode(p) + b"\0" for p in paths))
ready = []
for path, name in zip(paths, ["clip", "a_____b", "x"*47 + "_"]):
    target = out / (name + "-" + media.identity(path) + ".mp4")
    target.write_bytes(b"cached")
    ready.append(target)
subprocess.run(helper, check=True, env=env)
expected = result.read_bytes()
result.unlink()
subprocess.run([sys.executable, "-IB", root / "scripts/prepare_media.py", "--import", job], env=env, check=True)
assert result.read_bytes() == expected and expected.endswith(b"same\n")
result.unlink()

def miss():
    assert subprocess.run(helper, env=env).returncode == 1
    assert not result.exists() and not (job / ".result").exists()

(job / "cancel").touch()
miss()
(job / "cancel").unlink()
ready[0].unlink()
ready[0].symlink_to(ready[1])
miss()
ready[0].unlink()
ready[0].touch()
miss()
ready[0].write_bytes(b"cached")
paths[0].write_bytes(b"changed")
miss()
request.write_bytes(b"/unterminated")
miss()
PY
if pkg-config --exists json-c libavformat libavcodec libavutil && command -v ffprobe >/dev/null &&
        ffmpeg -encoders 2>/dev/null | grep -q libx264; then
    # Run codec, seek, malformed input, cancellation and source-change cases with the C worker installed.
    mkdir "$tmp/tests"
    cp tests/prepare_media.sh "$tmp/tests/"
    PRNUX_NATIVE_MEDIA=1 bash "$tmp/tests/prepare_media.sh"
    python3 -IB tools/benchmark-native.py --runs 2
fi
echo 'native_media: passed'
