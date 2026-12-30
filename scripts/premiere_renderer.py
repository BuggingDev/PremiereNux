#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Sets Premiere's OpenCL renderer in a project file, so the OpenCL renderer runs on the AMD GPU.

    premiere_renderer.py PROJECT...

Premiere saves the renderer in the project, not in its preferences. A project that was saved with the software
renderer (or with the CUDA renderer, which is hidden on AMD) stays in software until the renderer changes in
File > Project Settings. launch_premiere.sh runs this script on each project it opens on an AMD GPU with
premierenux_opencl.so (PRNUX_OPENCL_RENDERER=0 leaves projects alone).

The original file is kept in $PRNUX_HOME/backups/project-renderer/ before the first change. A project without the
three renderer entries is left as it is.
"""
import gzip
import os
import re
import shutil
import sys
import time

GUID = b'BE93941A-7488-4117-8A46-7E3596950307'
NAME = b'Mercury Playback Engine GPU Acceleration (OpenCL)'
TAGS = (
    (b'BE.Prefs.AcceleratedRenderer.LastUsedIdentifier', GUID),
    (b'BE.Prefs.AcceleratedRenderer.LastUsedDisplayName', NAME),
    (b'BE.Prefs.kPrefsAcceleratedRenderer.OverridenIdentifier', GUID),
)


def backup_dir():
    home = os.environ.get('PRNUX_HOME') or os.path.join(os.path.expanduser('~'), '.local', 'share', 'premierenux')
    return os.path.join(home, 'backups', 'project-renderer')


def set_opencl(path):
    try:
        with open(path, 'rb') as f:
            raw = f.read()
        gz = raw[:2] == b'\x1f\x8b'
        data = gzip.decompress(raw) if gz else raw
        new = data
        for tag, value in TAGS:
            pat = re.compile(rb'<' + re.escape(tag) + rb'>([^<]*)</' + re.escape(tag) + rb'>')
            m = pat.search(new)
            if not m:
                print('left as is: %s (no %s entry)' % (path, tag.decode()))
                return
            if m.group(1) != value:
                new = new[:m.start(1)] + value + new[m.end(1):]
        if new == data:
            print('%s: already uses the OpenCL renderer' % path)
            return
        bakdir = backup_dir()
        os.makedirs(bakdir, exist_ok=True)
        bak = os.path.join(bakdir, time.strftime('%Y%m%d_%H%M%S') + '_' + os.path.basename(path))
        shutil.copy2(path, bak)
        out = gzip.compress(new, compresslevel=6) if gz else new
        tmp = path + '.premierenux.tmp'
        with open(tmp, 'wb') as f:
            f.write(out)
        shutil.copymode(path, tmp)
        os.replace(tmp, path)
        print('%s: renderer set to OpenCL (backup: %s)' % (path, bak))
    except (OSError, EOFError, ValueError) as e:
        print('left as is: %s (%s)' % (path, e))


def main():
    for path in sys.argv[1:]:
        set_opencl(path)


if __name__ == '__main__':
    main()
