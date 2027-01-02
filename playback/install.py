#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the optional NVDEC path for NukeAV 5.1.4 in a PremiereNux prefix."""
import argparse
import fcntl
from hashlib import sha256
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "scripts"))
from nukeav_setup import route, unrouted, wants_route  # noqa: E402

PLUGIN = "drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore/NukeAV.prm"
STOCK = "a95a6dc9a696af121532acbd92ec54fa60f5ddf526d0c033ec97c0d8c4d0115a"
NATIVE = "1f9366950ba0734fa4cef7ddf01d66eb1a6a567bbbe16ff2610bdb369c5d0b7c"
# Our build before it declared an opaque alpha channel
PREVIOUS = {"99ba2b341f6b0c1652ba89a2935e13bf98523b907fab4c2c1009fefac086f6bb"}


def replace(path, data, mode):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        try:
            temp.write(data)
            temp.flush()
            os.fchmod(temp.fileno(), mode)
            os.fsync(temp.fileno())
            os.replace(temp.name, path)
        finally:
            Path(temp.name).unlink(missing_ok=True)


def run(*args):
    subprocess.run(args, cwd=HERE, check=True)


def build_image(stock, tmp):
    if sha256(stock).hexdigest() != STOCK:
        raise ValueError("expected unmodified Windows NukeAV 5.1.4")
    image = bytearray(stock)
    run("as", "--64", "-o", tmp / "bridge.o", "nukeav.s")
    run("ld", "-T", "nukeav.ld", "-o", tmp / "bridge", tmp / "bridge.o")

    # Both additions fit in the file alignment padding of executable
    # sections. Keep raw sizes, image size and the import table unchanged.
    for name, header, offset, space, entry, target, branch in (
        (".hint", 0x220, 0x1bf15b0, 80, 0x38a70, 0x1bf21b0, bytes.fromhex("0f84")),
        (".text", 0x248, 0x1bf2130, 208, 0x24568, 0x1bf3b30, bytes.fromhex("e9")),
    ):
        run("objcopy", "-j", name, "-O", "binary", tmp / "bridge", tmp / "code")
        code = (tmp / "code").read_bytes()
        if not 0 < len(code) <= space or any(image[offset:offset + space]):
            raise ValueError("unexpected NukeAV section padding")
        image[offset:offset + len(code)] = code
        raw_size = struct.unpack_from("<I", image, header + 16)[0]
        struct.pack_into("<I", image, header + 8, raw_size)
        rel = struct.pack("<i", target - entry - len(branch) - 4)
        start = entry - 0xc00
        image[start:start + 6] = (branch + rel).ljust(6, bytes([0x90]))
    start = 0x4d3b4 - 0xc00
    image[start:start + 7] = bytes([0xe9]) + struct.pack("<i", 0x1bf3be9 - 0x4d3b9) + bytes([0x90] * 2)
    # NukeAV and the reader write an opaque alpha channel for footage without
    # one, yet NukeAV declares alphaNone (5). Premiere then copies each frame
    # pixel by pixel to fill it again, about 40 ms at 3840x2160. alphaOpaque (6)
    # tells it that the channel is ready. Footage with alpha stays alphaStraight (1).
    for entry, old, new in (
        (0x3d061, "3401c0e002fec0", "6bc0fb04066690"),  # al = 6 - 5 * has_alpha, cached metadata
        (0x3e186, "40b705", "40b706"),  # mov dil, 6
    ):
        start, old = entry - 0xc00, bytes.fromhex(old)
        if image[start:start + len(old)] != old:
            raise ValueError("unexpected NukeAV alpha code")
        image[start:start + len(old)] = bytes.fromhex(new)
    digest = sha256(image).hexdigest()
    if digest != NATIVE:
        raise ValueError(f"unexpected NukeAV build {digest}")
    return image


def build_module(winegcc, tmp):
    run(winegcc, "-O3", "-m64", "-shared", "-fuse-ld=bfd", "-o", tmp / "prnux-video.dll",
        "prnux-video.spec", "prnux-video.c", "-lavformat", "-lavcodec",
        "-lavutil", "-lpthread", "-lm")
    return (tmp / "prnux-video.dll.so").read_bytes()


def install(prefix, winegcc, restore):
    plugin = prefix / PLUGIN
    module = prefix / "drive_c/windows/system32/prnux-video.dll"
    backup = prefix / "premierenux-playback/NukeAV-5.1.4.original"
    receipt = backup.with_suffix(".sha256")
    if any(p.is_symlink() or not p.resolve().is_relative_to(prefix)
           for p in (plugin, module, backup, receipt)):
        raise ValueError("expected regular files in this prefix")
    # Which MP4 files NukeAV leaves to Premiere's own importer is a layer of its own (nukeav_setup.py).
    layer = route if wants_route(prefix) else bytes
    installed = plugin.read_bytes()
    current = unrouted(installed)
    digest = sha256(current).hexdigest()
    if digest not in (STOCK, NATIVE, *PREVIOUS):
        raise ValueError("unknown NukeAV version, leaving it alone")
    if module.exists() and (not receipt.is_file() or
                            sha256(module.read_bytes()).hexdigest() != receipt.read_text().strip()):
        raise ValueError("unmanaged prnux-video.dll")
    original = current if digest == STOCK else backup.read_bytes()
    if sha256(original).hexdigest() != STOCK:
        raise ValueError("invalid NukeAV backup")
    mode = plugin.stat().st_mode & 0o777
    if restore:
        if installed != layer(original):
            replace(plugin, layer(original), mode)
        module.unlink(missing_ok=True)
        receipt.unlink(missing_ok=True)
        return
    with tempfile.TemporaryDirectory() as folder:
        tmp = Path(folder)
        image = build_image(original, tmp)
        binary = build_module(winegcc, tmp)
        backup.parent.mkdir(exist_ok=True)
        if backup.exists():
            if sha256(backup.read_bytes()).hexdigest() != STOCK:
                raise ValueError("unmanaged backup file")
        else:
            replace(backup, original, 0o600)
        replace(module, binary, 0o755)
        replace(receipt, sha256(binary).hexdigest().encode(), 0o600)
        if installed != layer(bytes(image)):
            replace(plugin, layer(bytes(image)), mode)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, required=True)
    parser.add_argument("--winegcc", type=Path)
    parser.add_argument("--restore", action="store_true")
    args = parser.parse_args()
    prefix = args.prefix.resolve(strict=True)
    compiler = args.winegcc or prefix.parent / "runner/bin/winegcc"
    with open(str(prefix) + ".plugins.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        install(prefix, compiler.absolute(), args.restore)
