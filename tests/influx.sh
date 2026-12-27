#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
python3 -IB - <<'PY'
import fcntl
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path("scripts").resolve()))
import influx


def rejects(operation):
    try:
        operation()
    except (ValueError, OSError):
        return
    raise AssertionError("operation unexpectedly succeeded")


with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    pp, ae, source = [base / p for p in ("A Premiere", "B AE", "payload")]
    for prefix in (pp, ae):
        (prefix / "drive_c").mkdir(parents=True)
    source.mkdir()
    header = b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0\x64\x86"
    for name in influx.FILES:
        (source / name).write_bytes(header + ("FileVersion\0\0" + "1.7.1").encode("utf-16le"))
    one, two = pp / influx.BUNDLE, ae / influx.BUNDLE
    stock = one.parent / "NukeAV.prm"
    stock.parent.mkdir(parents=True)
    stock.write_bytes(b"original")
    influx.change([pp, ae], source, True)
    assert not one.exists() and not two.exists()
    with open(str(ae) + ".plugins.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        rejects(lambda: influx.change([pp, ae], source, False))
    assert not one.exists()
    two.parent.mkdir(parents=True)
    two.symlink_to(source)
    rejects(lambda: influx.change([pp, ae], source, False))
    two.unlink()
    move = Path.rename

    def fail_last(path, target):
        if target == two:
            raise OSError("second prefix write failed")
        return move(path, target)

    with patch.object(Path, "rename", fail_last):
        rejects(lambda: influx.change([pp, ae], source, False))
    assert not one.exists() and not (pp / influx.RECEIPT).exists()
    for _ in range(2):
        influx.change([pp, ae], source, False)
    assert influx.hashes(one) == influx.hashes(two) == influx.hashes(source)
    changed = two / influx.FILES[0]
    changed.write_bytes(header)
    rejects(lambda: influx.change([pp, ae], None, False))
    assert one.is_dir() and two.is_dir()
    changed.write_bytes((source / changed.name).read_bytes())
    influx.change([pp, ae], None, False)
    assert not one.exists() and not two.exists() and stock.read_bytes() == b"original"
    (source / "InfluxAdobe.prm").write_bytes(header + "FileVersion\0\0".encode("utf-16le") +
                                            "1.4.2".encode("utf-16le"))
    rejects(lambda: influx.change([pp, ae], source, False))
PY
