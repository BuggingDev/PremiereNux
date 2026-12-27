#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Stage an optional Influx importer in one or both closed editors."""
import argparse
from contextlib import ExitStack
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

BUNDLE = Path("drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore/Autokroma Influx")
FILES = ("Influx.exe", "InfluxAdobe.prm", "InfluxAdobeHP.prm",
         "InfluxAdobeBase.dll", "ffkroma_influx.dll")
RECEIPT = ".nux-influx.json"


def unpack(source, work):
    if source.is_dir():
        return source
    tool = shutil.which("7zz") or shutil.which("7z")
    if not tool:
        raise ValueError("install 7-Zip or provide an extracted Influx directory")
    if source.suffix.lower() in (".rar", ".zip", ".7z"):
        listing = subprocess.check_output([tool, "l", "-ba", "-slt", "-p-", str(source)],
                                          text=True, errors="replace", timeout=30)
        entries = [line[7:] for line in listing.splitlines() if line.startswith("Path = ")]
        matches = [name for name in entries if re.fullmatch(
            r"(?:.*/)?Influx[-_ ]?v?\d+(?:\.\d+)+(?: Installer)?\.exe", name, re.I)]
        if len(matches) != 1:
            raise ValueError("expected exactly one Influx versioned installer in the archive")
        installer = work / "installer.exe"
        with installer.open("xb") as out:
            subprocess.run([tool, "e", "-so", "-spd", "-p-", str(source), matches[0]],
                           check=True, stdout=out, timeout=60)
        source = installer
    if source.suffix.lower() != ".exe" or not source.is_file():
        raise ValueError("choose the installer, an archive or the extracted Influx directory")
    # Extract only the MediaCore payload. Neither the installer nor helper EXEs run.
    dest = work / "app"
    result = subprocess.run([tool, "e", "-tnsis", "-y", "-p-", "-r", "-spd",
                             "-o" + str(dest), str(source), *FILES],
                            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=90)
    if result.returncode:
        raise ValueError("expected Influx 1.7+ for Windows. 1.4.2 disables itself on Adobe 2027")
    return dest


def hashes(folder):
    result = {}
    for name in FILES:
        path = folder / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"missing or redirected Influx file: {path}")
        with path.open("rb") as f:
            header = f.read(64)
            f.seek(int.from_bytes(header[60:64], "little"))
            if header[:2] != b"MZ" or f.read(6) != b"PE\0\0\x64\x86":
                raise ValueError(f"expected a Windows x64 file: {path}")
            f.seek(0)
            digest = hashlib.sha256()
            for block in iter(lambda: f.read(1024 * 1024), b""):
                digest.update(block)
            result[name] = digest.hexdigest()
    return result


def change(prefixes, source, dry_run):
    with ExitStack() as stack:
        payload = None
        if source:
            work = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="nux-influx-")))
            payload = unpack(source.resolve(), work)
            expected = hashes(payload)
            meta = (payload / "InfluxAdobe.prm").read_bytes().decode("utf-16le", "ignore")
            version = re.search(r"FileVersion\x00+(\d+)\.(\d+)\.", meta)
            if not version or tuple(map(int, version.groups())) < (1, 7):
                raise ValueError("Adobe 2027 requires Influx 1.7+ for Windows")
        pending = []
        for prefix in sorted({p.resolve() for p in prefixes}):
            dest, receipt = prefix / BUNDLE, prefix / RECEIPT
            if not (prefix / "drive_c").is_dir() or dest.resolve() != dest or receipt.is_symlink():
                raise ValueError(f"missing prefix or redirected destination: {prefix}")
            if not dry_run:
                lock = stack.enter_context(open(str(prefix) + ".plugins.lock", "a"))
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if dest.exists() or receipt.exists():
                if not receipt.is_file() or not dest.is_dir() or (
                        {p.name for p in dest.iterdir()} != set(FILES)):
                    raise ValueError(f"keep existing unmanaged files: {dest}")
                recorded = json.loads(receipt.read_text())
                if hashes(dest) != recorded:
                    raise ValueError(f"keep locally modified importer: {dest}")
                if payload:
                    if recorded != expected:
                        raise ValueError("remove the managed version before changing versions")
                    print("Already installed:", dest)
                    continue
            elif not payload:
                continue
            print("Install" if payload else "Remove", dest)
            pending.append((dest, receipt))
        if dry_run:
            return
        # Stage on the same filesystem. Roll back both destinations on any error.
        with ExitStack() as rollback:
            for dest, receipt in pending:
                dest.parent.mkdir(parents=True, exist_ok=True)
                stage = Path(stack.enter_context(tempfile.TemporaryDirectory(dir=receipt.parent)))
                if payload:
                    bundle = stage / "bundle"
                    bundle.mkdir()
                    for name in FILES:
                        shutil.copyfile(payload / name, bundle / name)
                    if hashes(bundle) != expected:
                        raise ValueError("source changed during install")
                    (stage / "hashes").write_text(json.dumps(expected, indent=2) + "\n")
                    os.link(stage / "hashes", receipt)
                    rollback.callback(receipt.unlink)
                    bundle.rename(dest)
                    rollback.callback(dest.rename, bundle)
                else:
                    dest.rename(stage / "bundle")
                    rollback.callback((stage / "bundle").rename, dest)
                    receipt.rename(stage / "hashes")
                    rollback.callback((stage / "hashes").rename, receipt)
            rollback.pop_all()


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", action="append", required=True, type=Path)
    cli.add_argument("--dry-run", action="store_true")
    action = cli.add_mutually_exclusive_group(required=True)
    action.add_argument("--install", type=Path)
    action.add_argument("--remove", action="store_true")
    args = cli.parse_args()
    change(args.prefix, args.install, args.dry_run)
    if args.install:
        print("Experimental importer. Check audio and video before using it in a project.")


if __name__ == "__main__":
    try:
        main()
    except BlockingIOError:
        sys.exit("Close both editors and plug-in installers first.")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"Influx: {error}")
