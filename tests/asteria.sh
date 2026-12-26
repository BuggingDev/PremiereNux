#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Synthetic NSIS payload. No vendor files, network, real keys, Wine or desktop needed.
set -eu
cd "$(dirname "$0")/.."
python3 -I -B - <<'PY'
import hashlib
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path("scripts").resolve()))
import asteria
import install_plugin as installer
import premiere_extensions as pe


def fails(reason):
    try:
        installer.main(args)
    except ValueError as exc:
        assert reason in str(exc), exc
    else:
        raise AssertionError(reason)


def extract(cmd, **kwargs):
    assert cmd[:3] == ["7z", "x", "-tNsis"]
    assert Path(cmd[cmd.index("--") + 1]).read_bytes() == data
    dest = Path(next(a[2:] for a in cmd if a.startswith("-o")))
    panel = dest / asteria.PANEL
    (panel / "CSXS").mkdir(parents=True)
    (panel / "CSXS/manifest.xml").write_text(
        f'<ExtensionManifest ExtensionBundleId="{asteria.BUNDLE}" ExtensionBundleVersion="{asteria.VERSION}">'
        '<Host Name="PPRO" Version="[0.0,99.9]"/></ExtensionManifest>')
    (panel / "index.html").write_text("test")
    for member in (asteria.EFFECT, *asteria.TOOLS):
        (dest / member).parent.mkdir(exist_ok=True)
        (dest / member).write_bytes(b"fixture")


with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    prefix = root / "prefix"
    prefix.mkdir()
    (prefix / "system.reg").touch()
    os.environ.update(WINEPREFIX=str(prefix), WINE_BIN_DIR=td, PP_DIR=td, USER="tester")
    os.environ.pop("PRNUX_PLUGIN_LOCK", None)
    px = pe.Prefix(prefix)
    exe = root / "Asteria.exe"
    args = SimpleNamespace(asteria_license=False, source=str(exe), inspect=False, gui=False,
                           restore=None, member=None, remove=None, list=False, interactive=False)
    data = bytes(8) + b"NullsoftInst" + b"test"
    asteria.SIZE, asteria.SHA256 = len(data), hashlib.sha256(data).hexdigest()
    stub = b"MZ".ljust(asteria.OFFSET, b"\0")
    exe.write_bytes(stub + data[:-1] + b"!")
    fails("2.0.6")
    exe.write_bytes(stub + data + b"unused trailer")
    with patch("shutil.which", return_value="7z"), patch("subprocess.run", side_effect=extract):
        message = installer.main(args)
    assert (px.cep_dirs[0] / asteria.BUNDLE / "index.html").is_file()
    assert (px.media_core / "Asteria.aex").is_file()
    for name in asteria.TOOLS:
        assert (px.drive / "Program Files/Asteria" / name).is_file()

    args.source, args.asteria_license = None, True
    key = px.user / "AppData/Roaming/Asteria/license-key.txt"
    key.parent.mkdir(parents=True)
    key.symlink_to(root / "outside")
    fails("linked")
    key.unlink()
    with patch("os.isatty", return_value=True), patch("getpass.getpass", return_value="invalid"):
        fails("format")
    assert not key.exists()
    dummy = "AS-" + "TESTING"
    with patch("os.isatty", return_value=True), patch("getpass.getpass", return_value=dummy):
        assert dummy not in installer.main(args)
    assert key.stat().st_mode & 0o777 == 0o600 and key.read_text().strip() == dummy
    fails("already")
    backup, = (root / "plugin-backups").iterdir()
    assert str(backup) in message and dummy not in (backup / "item.json").read_text()
    assert len(pe.restore(px, backup)) == 4
    assert not (px.media_core / "Asteria.aex").exists() and key.is_file()
    fails("Install Asteria first")
print("asteria: passed")
PY
