#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline test of the downloader EXE route, with synthetic packages and an isolated prefix.
set -eu
cd "$(dirname "$0")/.."
python3 -I -B - <<'PY'
import hashlib
import io
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path("scripts").resolve()))
import install_plugin as installer
import premiere_extensions as pe
import spunkram as sk


def package(files):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as archive:
        for name, data in files.items():
            archive.writestr(name, data)
    return buf.getvalue()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def fails(exc, reason):
    try:
        installer.main(args)
    except exc as error:
        assert reason in str(error), error
    else:
        raise AssertionError(reason)


with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    prefix = root / "wineprefix"
    prefix.mkdir()
    (prefix / "system.reg").touch()
    os.environ.update(WINEPREFIX=str(prefix), WINE_BIN_DIR=td, PP_DIR=td, USER="tester")
    os.environ.pop("PRNUX_PLUGIN_LOCK", None)
    px = pe.Prefix(prefix)
    exe = root / "SpunkramInstaller.exe"
    exe.write_bytes(b"MZtest")
    args = SimpleNamespace(source=str(exe), inspect=False, gui=False, asteria_license=False, restore=None, remove=None,
                           list=False, interactive=False)
    targets = sk.destinations(px)
    panel = px.cep_dirs[-1] / sk.BUNDLE
    manifest = f'''<ExtensionManifest ExtensionBundleId="{sk.BUNDLE}" ExtensionBundleVersion="{sk.VERSION}">
        <Host Name="PPRO" Version="[25.0,99.9]"/></ExtensionManifest>'''
    zxp = package({"CSXS/manifest.xml": manifest, "spunkram/index.html": "test"})
    native = package({p.name: b"MZdemo" for p in targets})
    sk.INSTALLER_SIZE = exe.stat().st_size
    sk.INSTALLER_SHA256 = sha(exe.read_bytes())
    sk.PANEL = ("test.zxp", sha(zxp))
    sk.NATIVE = ("test.zip", sha(native))
    files = {sk.CDN + "test.zxp": zxp, sk.CDN + "test.zip": native}

    def fetch(request, timeout):
        return io.BytesIO(files[request.full_url])

    def fail_last(px, source, dest, backup):
        if dest == targets[-1]:
            raise OSError("simulated write failure")
        place(px, source, dest, backup)

    with patch("urllib.request.urlopen", side_effect=fetch) as network, \
            patch.object(installer, "run_setup", side_effect=AssertionError("unexpected Windows setup")):
        exe.write_bytes(b"MZfake")
        fails(ValueError, "Unrecognized")
        exe.write_bytes(b"MZtest")
        targets[0].parent.mkdir(parents=True)
        targets[0].symlink_to(root / "outside")
        fails(ValueError, "linked")
        network.assert_not_called()
        targets[0].unlink()
        targets[0].write_bytes(b"previous")
        files[sk.CDN + "test.zip"] = b"corrupt"
        fails(ValueError, "SHA-256 mismatch")
        assert not panel.exists() and targets[0].read_bytes() == b"previous"
        files[sk.CDN + "test.zip"] = native
        place = pe.place
        with patch.object(pe, "place", side_effect=fail_last):
            fails(OSError, "simulated write failure")
        assert not panel.exists() and targets[0].read_bytes() == b"previous"
        assert not any(p.exists() for p in targets[1:])
        message = installer.main(args)
        assert (panel / "spunkram/index.html").is_file()
        assert all(p.read_bytes() == b"MZdemo" for p in targets)
        backup = next(p for p in (root / "plugin-backups").iterdir() if str(p) in message)
        pe.restore(px, backup)
        assert not panel.exists() and targets[0].read_bytes() == b"previous"
        assert not any(p.exists() for p in targets[1:])
print("spunkram: passed")
PY
