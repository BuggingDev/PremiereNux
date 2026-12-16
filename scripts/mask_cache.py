#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Keep Premiere's original Object Mask files for an exact copy of a saved project.

Only inspect a configured local projects folder. Never merge a previous track with
an existing mask folder. ZIP_STORED streams the files and checks CRC on restore.
"""
import hashlib
import os
import re
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

LIMIT = 512 * 1024 * 1024
ARCHIVE = re.compile(r'(\d+)-[a-f0-9]{64}\.zip')
MASK = re.compile(r'[a-fA-F0-9-]+\.prmf', re.I)


def signature(project):
    digest = hashlib.sha256()
    with project.open('rb') as f:
        for block in iter(lambda: f.read(1048576), b''):
            digest.update(block)
    return f'{project.stat().st_size}-{digest.hexdigest()}.zip'


def save(folder, target):
    files = list(folder.iterdir())
    if not files or any(not MASK.fullmatch(p.name) or p.is_symlink() or not p.is_file()
                        or not p.stat().st_size for p in files):
        return
    total = sum(p.stat().st_size + 2 * len(p.name) + 100 for p in files)
    if total + 22 > LIMIT or shutil.disk_usage(target.parent).free < total + LIMIT:
        print('Skipped large mask folder or low disk space', folder)
        return
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        staged = Path(tmp) / 'data.zip'
        with zipfile.ZipFile(staged, 'x') as archive:
            for path in files:
                archive.write(path, path.name)
        os.replace(staged, target)
    print('Saved masks', folder)


def restore(folder, source):
    with zipfile.ZipFile(source) as archive:
        entries = archive.infolist()
        if not entries or any(not MASK.fullmatch(item.filename) or not item.file_size
                              or item.compress_type != zipfile.ZIP_STORED for item in entries):
            return
        if sum(item.file_size for item in entries) > LIMIT:
            return
        with tempfile.TemporaryDirectory(dir=folder.parent) as tmp:
            staged = Path(tmp) / 'masks'
            staged.mkdir()
            for item in entries:
                with archive.open(item) as src, (staged / item.filename).open('xb') as dest:
                    shutil.copyfileobj(src, dest)
            if not os.path.lexists(folder):
                staged.rename(folder)
                print('Restored masks', folder)


def run(action, root, cache):
    if not root.is_dir() or root.is_symlink() or cache.is_symlink():
        return
    if action == 'restore':
        if not cache.is_dir():
            return
        sizes = {p.name.split('-', 1)[0] for p in cache.iterdir() if ARCHIVE.fullmatch(p.name)}
        if not sizes:
            return
    for project in root.iterdir():
        if project.suffix.lower() != '.prproj' or project.is_symlink() or not project.is_file():
            continue
        folder = project.with_name(project.stem + ' Masks')
        try:
            if action == 'restore':
                # Avoid hashing unrelated projects at startup.
                if os.path.lexists(folder) or str(project.stat().st_size) not in sizes:
                    continue
                source = cache / signature(project)
                if not source.is_symlink() and source.is_file():
                    restore(folder, source)
            elif action == 'save' and folder.is_dir() and not folder.is_symlink() and project.stat().st_size:
                cache.mkdir(mode=0o700, parents=True, exist_ok=True)
                target = cache / signature(project)
                if not os.path.lexists(target):
                    save(folder, target)
        except (OSError, ValueError, zipfile.BadZipFile, RuntimeError) as e:
            print('Skipped', project, e)
    if action == 'save' and cache.is_dir():
        archives = [p for p in cache.iterdir() if ARCHIVE.fullmatch(p.name) and not p.is_symlink() and p.is_file()]
        used = 0
        for path in sorted(archives, key=lambda p: p.stat().st_mtime_ns, reverse=True):
            used += path.stat().st_size
            if used > LIMIT:
                path.unlink()


if __name__ == '__main__':
    run(sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]))
