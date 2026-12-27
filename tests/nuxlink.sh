#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
python3 -IB - <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, str(Path("scripts").resolve()))
from premiere_extensions import cep_manifest, in_range
info = cep_manifest(Path("nuxlink/panel"))
assert in_range((26, 5, 2), info["hosts"]["PPRO"])
assert in_range((27, 0), info["hosts"]["PPRO"])
assert info["id"] == "org.buggingdev.nuxlink"
PY
if command -v node >/dev/null; then
    node --check nuxlink/panel/panel.js
    node tests/nuxlink.cjs
    node tests/nuxlink_panel.cjs
fi
