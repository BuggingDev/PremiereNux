#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install NukeAV and configure direct MP4/Opus playback for PremiereNux."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request


VERSION = "5.1.4"
URL = ("https://github.com/AnarchByte0/NukeAV/releases/download/v" + VERSION
       + "/NukeAV-" + VERSION + "-Windows.prm")
SHA256 = "a95a6dc9a696af121532acbd92ec54fa60f5ddf526d0c033ec97c0d8c4d0115a"
NVDEC_SHA256 = "99ba2b341f6b0c1652ba89a2935e13bf98523b907fab4c2c1009fefac086f6bb"
PLUGIN = Path("drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore/NukeAV.prm")
SETTINGS = {"override_mp4": "true", "enable_audio_cache": "false", "force_software_decode": "false"}


def digest(path):
    value = hashlib.sha256()
    with Path(path).open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def roaming_dir(prefix, username=None):
    users = Path(prefix) / "drive_c/users"
    names = [username, os.environ.get("WINE_USER"), os.environ.get("USER"), os.environ.get("LOGNAME")]
    for name in dict.fromkeys(n for n in names if n):
        candidate = users / name / "AppData/Roaming"
        if candidate.is_dir():
            return candidate
    candidates = sorted(p / "AppData/Roaming" for p in users.iterdir()
                        if p.is_dir() and (p / "AppData/Roaming").is_dir())
    if len(candidates) == 1:
        return candidates[0]
    raise FileNotFoundError("could not identify the Wine user's AppData/Roaming folder")


def configure(prefix, username=None):
    path = roaming_dir(prefix, username) / "NukeAV/config.txt"
    try:
        original = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        original = "# NukeAV settings managed by PremiereNux\n"

    lines = original.splitlines()
    found = set()
    for i, line in enumerate(lines):
        key, sep, _ = line.partition("=")
        if sep and not line.lstrip().startswith("#") and key.strip() in SETTINGS:
            key = key.strip()
            lines[i] = f"{key}={SETTINGS[key]}"
            found.add(key)
    for key, value in SETTINGS.items():
        if key not in found:
            lines.append(f"{key}={value}")
    updated = "\n".join(lines).rstrip() + "\n"
    if updated == original:
        return path, False

    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode & 0o777 if path.exists() else 0o600
    fd, temp_name = tempfile.mkstemp(prefix=".config-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(updated)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(temp_name, mode)
        os.replace(temp_name, path)
    finally:
        if os.path.exists(temp_name):
            os.unlink(temp_name)
    return path, True


def download(path):
    request = urllib.request.Request(URL, headers={"User-Agent": "PremiereNux"})
    error = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(request, timeout=60) as response, Path(path).open("wb") as out:
                shutil.copyfileobj(response, out, 1024 * 1024)
            break
        except (OSError, urllib.error.URLError) as exc:
            error = exc
            Path(path).unlink(missing_ok=True)
            if attempt == 2:
                raise
            time.sleep(1 << attempt)
    if error is not None and not Path(path).is_file():
        raise error
    if digest(path) != SHA256:
        Path(path).unlink(missing_ok=True)
        raise ValueError("NukeAV release SHA-256 did not match the pinned value")


def ensure_plugin(prefix):
    target = Path(prefix) / PLUGIN
    if target.is_file() and not target.is_symlink() and digest(target) in (SHA256, NVDEC_SHA256):
        return False

    installer = Path(__file__).resolve().with_name("install_plugin.sh")
    if not installer.is_file():
        raise FileNotFoundError("install_plugin.sh is missing next to nukeav_setup.py")
    with tempfile.TemporaryDirectory(prefix="premierenux-nukeav-") as folder:
        source = Path(folder) / "NukeAV.prm"
        download(source)
        env = os.environ.copy()
        env["WINEPREFIX"] = str(Path(prefix).absolute())
        subprocess.run([str(installer), str(source)], env=env, check=True)
    if not target.is_file() or digest(target) != SHA256:
        raise RuntimeError("NukeAV did not install at the expected MediaCore path")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", default=os.environ.get("WINEPREFIX"))
    parser.add_argument("--user", help="Wine profile folder name")
    parser.add_argument("--configure-only", action="store_true", help="only update NukeAV's own config.txt")
    args = parser.parse_args()
    if not args.prefix:
        parser.error("--prefix or WINEPREFIX is required")
    prefix = Path(args.prefix).absolute()
    if not args.configure_only and ensure_plugin(prefix):
        print(f"installed NukeAV {VERSION}")
    path, changed = configure(prefix, args.user)
    print(("configured " if changed else "already configured ") + str(path))


if __name__ == "__main__":
    main()
