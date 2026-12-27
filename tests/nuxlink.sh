#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
python3 -IB - <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, str(Path("scripts").resolve()))
from tempfile import TemporaryDirectory
from premiere_extensions import Prefix, cep_manifest, in_range, cep_fit, debug_mode
info = cep_manifest(Path("nuxlink/panel"))
assert not in_range((6, 9), info["hosts"]["PPRO"])
assert info["csxs"] == (4, 0)
with TemporaryDirectory() as temp:
    host = Path(temp) / "Premiere"
    (host / "AMT").mkdir(parents=True)
    for major, runtime in [(7, 4), (8, 5), (9, 6), (10, 6), (11, 6), (12, 8),
                           (13, 9), (15, 11), (22, 11), (24, 11), (26, 12), (27, 12), (100, 13)]:
        (host / "AMT/application.xml").write_text(f'<Data key="ProductVersion">{major}.0.1</Data>')
        prefix = Prefix(temp, host)
        if major < 13:
            assert debug_mode(prefix)[0] == (runtime,)
        else:
            prefix.csxs = runtime
        assert not cep_fit(prefix, info)
        assert prefix.cep_dirs[1].parent.name == ("CEPServiceManager4" if major == 7 else "CEP")
assert info["id"] == "org.buggingdev.nuxlink"
PY
if command -v node >/dev/null; then
    node --check nuxlink/panel/panel.js
    node tests/nuxlink.cjs
    node tests/nuxlink_panel.cjs
fi
