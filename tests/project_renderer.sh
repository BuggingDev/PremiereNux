#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# launch/renderer.c on made-up projects: plain and gzip files, a missing entry, damaged files, the backup.
set -eu
cd "$(dirname "$0")/.."
if ! command -v cc >/dev/null || ! pkg-config --exists zlib 2>/dev/null; then
    echo "project_renderer: skipped (needs cc and the headers of zlib)"
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cc -std=c11 -g -Wall -Wextra -fsanitize=address,undefined launch/renderer.c -lz -o "$tmp/renderer" 2>/dev/null ||
    cc -std=c11 -Wall -Wextra launch/renderer.c -lz -o "$tmp/renderer"
python3 -IB - "$tmp" <<'PY'
import gzip
import os
from pathlib import Path
import random
import subprocess
import sys

tmp = Path(sys.argv[1])
home = tmp / "app"
guid = b"BE93941A-7488-4117-8A46-7E3596950307"
name = b"Mercury Playback Engine GPU Acceleration (OpenCL)"
tags = (b"BE.Prefs.AcceleratedRenderer.LastUsedIdentifier", b"BE.Prefs.AcceleratedRenderer.LastUsedDisplayName",
        b"BE.Prefs.kPrefsAcceleratedRenderer.OverridenIdentifier")


def project(values, fill=b""):
    return b"<?xml?>\n<P>" + fill + b"".join(b"<%s>%s</%s>" % (t, v, t) for t, v in zip(tags, values)) + \
        fill + b"</P>\n"


def run(data, path=tmp / "Kısa film.prproj"):
    path.write_bytes(data)
    path.chmod(0o640)
    os.utime(path, (1000, 2000))
    out = subprocess.run([tmp / "renderer", path], env=dict(os.environ, PRNUX_HOME=str(home)), stdout=subprocess.PIPE,
                         check=True).stdout.decode()
    return path.read_bytes(), out, path


noise = random.Random(1).randbytes(3 << 20).replace(b"<", b"x")
want = project((guid, name, guid), noise)
old = project((b"", b"Mercury Playback Engine Software Only", b"0"), noise)
for raw in (old, gzip.compress(old), gzip.compress(old[:50]) + gzip.compress(old[50:]) + b"\0" * 9):
    data, out, path = run(raw)
    assert (gzip.decompress(data) if raw[:2] == b"\x1f\x8b" else data) == want
    assert "renderer set to OpenCL" in out and path.stat().st_mode & 0o777 == 0o640
    copy, = (home / "backups/project-renderer").iterdir()
    assert copy.read_bytes() == raw and copy.stat().st_mtime == 2000 and copy.name.endswith("_Kısa film.prproj")
    copy.unlink()
    assert run(data)[0] == data and "already uses" in run(data)[1]
broken = gzip.compress(old)
for raw in (broken[:-9], broken[:2000] + b"\0\0\0" + broken[2003:], broken + b"tail", b"", b"\x1f\x8b\x08",
            old.replace(tags[2], b"other"), old[:-len(noise) - 20], b"<" + tags[0] + b">"):
    data, out, _ = run(raw)
    assert data == raw and out.startswith("left as is: "), (len(raw), out)
assert not list((home / "backups/project-renderer").iterdir()) and not list(tmp.glob("*.tmp"))
print("project_renderer: passed")
PY
