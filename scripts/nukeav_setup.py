#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install NukeAV and configure direct MP4/Opus playback for PremiereNux."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import time
import urllib.error
import urllib.request


VERSION = "5.1.4"
URL = ("https://github.com/AnarchByte0/NukeAV/releases/download/v" + VERSION
       + "/NukeAV-" + VERSION + "-Windows.prm")
SHA256 = "a95a6dc9a696af121532acbd92ec54fa60f5ddf526d0c033ec97c0d8c4d0115a"
# playback/install.py's build, and the one before it declared an opaque alpha channel
NVDEC_SHA256 = ("1f9366950ba0734fa4cef7ddf01d66eb1a6a567bbbe16ff2610bdb369c5d0b7c",
                "99ba2b341f6b0c1652ba89a2935e13bf98523b907fab4c2c1009fefac086f6bb")
LATEST_API_URL = "https://api.github.com/repos/AnarchByte0/NukeAV/releases/latest"
PLUGIN = Path("drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore/NukeAV.prm")
# With this file in the prefix NukeAV reads every MP4 itself, as it did before the routing.
ALL_MP4 = Path("premierenux-playback/all-mp4")
SETTINGS = {"override_mp4": "true", "enable_audio_cache": "false", "force_software_decode": "false"}

# playback/route.s: NukeAV leaves the MP4 files that Premiere's own importer reads to it. The code gets a section of
# its own at the end of the file, and the check after NukeAV's choice of streams jumps there.
ROUTE = bytes.fromhex(
    "89c121d183f9ff746d83f8ff746d488b8d380200004c8b41084d8b004181386d6f762c75564c8b41308b492c4d8b084983c0084d8b5110418b"
    "1285d2741883fa01752f41817a0402500100752e41837a40017527eb1541837a041b751e41837a2c00740741837a2c0c751049837938007e09"
    "ffc975b6e9303182fde9713182fd")
ROUTE_AT, ROUTE_RAW, FILE_SIZE = 0x2829000, 0x200, 0x2347a00
ROUTE_EDITS = (  # offset in the file, NukeAV 5.1.4, routed
    (0x118 + 6, struct.pack("<H", 6), struct.pack("<H", 7)),  # sections
    (0x118 + 24 + 56, struct.pack("<I", ROUTE_AT), struct.pack("<I", ROUTE_AT + 0x1000)),  # image size
    (0x310, bytes(40), struct.pack("<8sIIIIIIHHI", b".prnux", len(ROUTE), ROUTE_AT, ROUTE_RAW, FILE_SIZE,
                                   0, 0, 0, 0, 0x60000020)),
    (0x4c1a4 - 0xc00, bytes.fromhex("21d083f8ff7546"),
     b"\xe9" + struct.pack("<i", ROUTE_AT - 0x4c1a9) + b"\x90\x90"),
)


def routed(image):
    return len(image) == FILE_SIZE + ROUTE_RAW and all(image[at:at + len(new)] == new for at, _, new in ROUTE_EDITS)


def route(image, back=False):
    """Return the plug-in (stock or with the NVDEC reader) with the routing of playback/route.s, or without it."""
    if routed(image) != back or (not back and len(image) != FILE_SIZE):
        raise ValueError("expected NukeAV 5.1.4 " + ("with" if back else "without") + " the MP4 routing")
    image = bytearray(image[:FILE_SIZE])
    for at, old, new in ROUTE_EDITS:
        if back:
            old, new = new, old
        if image[at:at + len(old)] != old:
            raise ValueError("unexpected NukeAV code")
        image[at:at + len(new)] = new
    return bytes(image) if back else bytes(image) + ROUTE.ljust(ROUTE_RAW, b"\0")


def unrouted(image):
    return route(image, back=True) if routed(image) else image


def wants_route(prefix):
    return not (Path(prefix) / ALL_MP4).exists()


def routing(prefix):
    """Return the plug-in's new bytes where its routing differs from the user's choice, else None."""
    image = (Path(prefix) / PLUGIN).read_bytes()
    base = unrouted(image)
    if hashlib.sha256(base).hexdigest() not in (SHA256, NVDEC_SHA256[0]):
        return None  # another NukeAV: leave it alone
    wanted = route(base) if wants_route(prefix) else base
    return wanted if wanted != image else None


def replace(path, data):
    path = Path(path)
    mode = path.stat().st_mode & 0o777
    fd, temp_name = tempfile.mkstemp(prefix=".nukeav-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(temp_name, mode)
        os.replace(temp_name, path)
    finally:
        if os.path.exists(temp_name):
            os.unlink(temp_name)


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


def resolve_latest_release():
    """Return (version, url, sha256) for the latest NukeAV Windows release."""
    request = urllib.request.Request(
        LATEST_API_URL,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "PremiereNux",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        release = json.load(response)

    tag = str(release.get("tag_name") or "").strip()
    version = tag.removeprefix("v") or tag
    for asset in release.get("assets") or []:
        name = str(asset.get("name") or "")
        if not (name.startswith("NukeAV-") and name.endswith("-Windows.prm")):
            continue
        url = str(asset.get("browser_download_url") or "")
        if not url.startswith("https://github.com/AnarchByte0/NukeAV/releases/download/"):
            raise ValueError(f"unexpected NukeAV download URL: {url}")
        raw_digest = str(asset.get("digest") or "")
        if not raw_digest.startswith("sha256:"):
            raise ValueError(f"latest NukeAV release asset {name} is missing a sha256 digest")
        sha256 = raw_digest.removeprefix("sha256:").lower()
        if len(sha256) != 64 or any(c not in "0123456789abcdef" for c in sha256):
            raise ValueError(f"invalid sha256 digest for {name}: {raw_digest}")
        return version, url, sha256

    raise ValueError("no NukeAV-*-Windows.prm asset found in the latest release")


def download(path, url=URL, expected_sha256=SHA256):
    request = urllib.request.Request(url, headers={"User-Agent": "PremiereNux"})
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
    if digest(path) != expected_sha256:
        Path(path).unlink(missing_ok=True)
        raise ValueError("NukeAV release SHA-256 did not match the expected value")


def ensure_plugin(prefix, version=VERSION, url=URL, expected_sha256=SHA256):
    target = Path(prefix) / PLUGIN
    if target.is_file() and not target.is_symlink():
        current = hashlib.sha256(unrouted(target.read_bytes())).hexdigest()
        if current == expected_sha256:
            return False
        if current in NVDEC_SHA256:
            if expected_sha256 == SHA256:
                return False
            raise ValueError("Restore stock NukeAV with playback/install.py --restore before upgrading.")

    installer = Path(__file__).resolve().with_name("install_plugin.sh")
    if not installer.is_file():
        raise FileNotFoundError("install_plugin.sh is missing next to nukeav_setup.py")
    with tempfile.TemporaryDirectory(prefix="premierenux-nukeav-") as folder:
        source = Path(folder) / "NukeAV.prm"
        download(source, url=url, expected_sha256=expected_sha256)
        env = os.environ.copy()
        env["WINEPREFIX"] = str(Path(prefix).absolute())
        subprocess.run([str(installer), str(source)], env=env, check=True)
    if not target.is_file() or digest(target) != expected_sha256:
        raise RuntimeError(f"NukeAV {version} did not install at the expected MediaCore path")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", default=os.environ.get("WINEPREFIX"))
    parser.add_argument("--user", help="Wine profile folder name")
    parser.add_argument("--configure-only", action="store_true", help="only update NukeAV's own config.txt")
    parser.add_argument(
        "--latest",
        action="store_true",
        help="fetch the latest NukeAV release instead of the pinned version (verifies GitHub's sha256 digest)",
    )
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument("--all-mp4", action="store_true", help="let NukeAV read every MP4, also plain H.264/AAC")
    choice.add_argument("--adobe-mp4", action="store_true",
                        help="leave plain H.264/AAC MP4 files to Premiere's own importer again (the default)")
    args = parser.parse_args()
    if not args.prefix:
        parser.error("--prefix or WINEPREFIX is required")
    prefix = Path(args.prefix).absolute()
    if not args.configure_only:
        version, url, expected_sha256 = resolve_latest_release() if args.latest else (VERSION, URL, SHA256)
        if ensure_plugin(prefix, version=version, url=url, expected_sha256=expected_sha256):
            print(f"installed NukeAV {version}")
    if args.all_mp4:
        (prefix / ALL_MP4).parent.mkdir(exist_ok=True)
        (prefix / ALL_MP4).touch()
    elif args.adobe_mp4:
        (prefix / ALL_MP4).unlink(missing_ok=True)
    plugin = prefix / PLUGIN
    if plugin.is_file() and not plugin.is_symlink():
        image = routing(prefix)
        if image is not None:
            replace(plugin, image)
            print("plain H.264/AAC MP4 files: " + ("Premiere's own importer" if wants_route(prefix) else "NukeAV"))
    path, changed = configure(prefix, args.user)
    print(("configured " if changed else "already configured ") + str(path))


if __name__ == "__main__":
    main()
