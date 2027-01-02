#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unpack a ZIP with Premiere Pro: unzip_media.py ZIP NEW_FOLDER

Prints the path of what it holds: Adobe's Set-up.exe, or the folder with Adobe Premiere Pro.exe. Progress goes to
standard error. Only the needed folder is unpacked, and nothing is written outside NEW_FOLDER."""
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import sys
from zipfile import BadZipFile, ZipFile

MEMBERS = 400000
SPARE = 2 * 1024**3


def wanted(names):
    """The folder in the ZIP to unpack, and the file or folder in it to use. Adobe's setup comes first."""
    for file in ("set-up.exe", "adobe premiere pro.exe"):
        found = [PurePosixPath(n) for n in names if PurePosixPath(n).name.lower() == file]
        depth = min((len(p.parts) for p in found), default=0)
        found = [p for p in found if len(p.parts) == depth]
        if len(found) > 1:
            raise ValueError(f"The ZIP holds more than one {found[0].name}. Unpack it and choose the one you want.")
        if not found:
            continue
        folder = found[0].parent
        if file == "set-up.exe":
            return folder, found[0]
        # A copy of a Windows drive also brings the components that Premiere needs beside its own folder.
        whole = [p.lower() for p in folder.parts[-3:-1]] == ["program files", "adobe"]
        return folder.parents[2] if whole else folder, folder
    raise ValueError("There is no Set-up.exe and no Adobe Premiere Pro.exe in this ZIP.")


def size(number):
    return f"{number / 1024**3:.1f} GB"


def unpack(source, target):
    with ZipFile(source) as archive:
        entries = archive.infolist()
        root, result = wanted([e.filename for e in entries if not e.is_dir()])
        entries = [e for e in entries if PurePosixPath(e.filename).is_relative_to(root)]
        seen = set()
        for entry in entries:
            path = PurePosixPath(entry.filename)
            if (path.is_absolute() or ".." in path.parts or "\\" in entry.filename or "\0" in entry.filename
                    or stat.S_ISLNK(entry.external_attr >> 16) or not entry.is_dir() and str(path).casefold() in seen or len(entries) > MEMBERS):
                raise ValueError(f"Unsafe name in the ZIP: {entry.filename}")
            seen.add(str(path).casefold())
            if entry.flag_bits & 1:
                raise ValueError("This ZIP has a password. Unpack it yourself and choose its Set-up.exe.")
        total = sum(e.file_size for e in entries)
        free = shutil.disk_usage(target.parent).free
        if total + SPARE > free:
            raise ValueError(f"Not enough disk space: the ZIP needs {size(total + SPARE)} in {target.parent}, {size(free)} is free.")
        target.mkdir(parents=True)
        # Windows packs files over 2 GB with Deflate64, which Python cannot read.
        if any(e.compress_type not in (0, 8, 12, 14) for e in entries):
            tool = next((t for t in ("7z", "bsdtar", "unzip") if shutil.which(t)), None)
            if not tool:
                raise ValueError("This ZIP needs 7-Zip. Install the package 7zip (or p7zip-full) and try again.")
            print(f"Unpacking {size(total)} with {tool}", file=sys.stderr)
            command = {"7z": ["7z", "x", "-y", "-bd", f"-o{target}", source], "bsdtar": ["bsdtar", "-xf", source, "-C", target],
                       "unzip": ["unzip", "-q", source, "-d", target]}[tool]
            subprocess.run(command, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
        else:
            done = shown = 0
            for entry in entries:
                path = target / entry.filename
                if entry.is_dir():  # Premiere has empty folders too
                    path.mkdir(parents=True, exist_ok=True)
                    continue
                path.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(entry) as read, open(path, "xb") as write:
                    shutil.copyfileobj(read, write, 1024 * 1024)
                done += entry.file_size
                if total and done * 10 // total > shown:
                    shown = done * 10 // total
                    print(f"Unpacking {size(total)}: {shown * 10}%", file=sys.stderr, flush=True)
        return target / result


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    try:
        print(unpack(os.path.abspath(sys.argv[1]), Path(os.path.abspath(sys.argv[2]))))
    except (OSError, ValueError, BadZipFile, RuntimeError, NotImplementedError, EOFError) as error:
        sys.exit(f"Cannot unpack {sys.argv[1]}: {error}")
    except subprocess.CalledProcessError:
        sys.exit(f"Cannot unpack {sys.argv[1]}: the file is damaged or incomplete.")
