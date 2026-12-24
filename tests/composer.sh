#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Test the manager protocol in a temporary prefix, with no Wine, Adobe or Mister Horse files.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
# install.sh refuses root, also for a dry run (which changes nothing): as root, its `id -u` gets another answer
mkdir -p "$tmp/user"
if [ "$(id -u)" = 0 ]; then
    printf '#!/bin/bash\n[ "$*" = -u ] && { echo 1000; exit; }\nexec %q "$@"\n' "$(command -v id)" > "$tmp/user/id"
    chmod +x "$tmp/user/id"
fi
bash -n composer/install.sh
bash install.sh --help | grep -q -- '--composer'
plan() {
    local major=$1 pp="$tmp/Adobe Premiere Pro 20$1"
    shift
    mkdir -p "$pp/AMT"
    touch "$pp/Adobe Premiere Pro.exe"
    printf '<Data key="ProductVersion">%s.0.1</Data>\n' "$major" > "$pp/AMT/application.xml"
    PATH="$tmp/user:$PATH" PRNUX_CONFIG=/dev/null bash install.sh --yes --dry-run --no-packages --home "$tmp/install" \
        --premiere-dir "$pp" "$@" > "$tmp/plan"
    test ! -e "$tmp/install"
}
plan 27
grep -q 'Animation Composer support' "$tmp/plan"
plan 27 --no-composer
if grep -q 'Animation Composer support' "$tmp/plan"; then exit 1; fi
plan 26
if grep -q 'Animation Composer support' "$tmp/plan"; then exit 1; fi
plan 26 --composer
grep -q 'Animation Composer support' "$tmp/plan"
echo "Composer installer defaults passed"
USER=tester python3 -IB - "$tmp" <<'PY'
import io
import json
from pathlib import Path
import sys
import zipfile
sys.path.insert(0, str(Path("composer").resolve()))
import composer as c

root = Path(sys.argv[1])
prefix = root / "prefix"
drive = prefix / "drive_c"
pp = drive / "Program Files/Adobe/Adobe Premiere Pro 2027"
(pp / "AMT").mkdir(parents=True)
(pp / "AMT/application.xml").write_text('<Data key="ProductVersion">27.0.1</Data>')
px = c.pe.Prefix(prefix)
channel = px.drive / "pn-composer-setup"
channel.mkdir()
source = px.temp / "mrhorsePM/I/sub/UxpPlugins/Test Package.ccx"
source.parent.mkdir(parents=True)
log = io.StringIO()


def request(action, param, ok):
    path = channel / "0000aaaa.request"
    path.write_text(action + "\n" + param + "\n", encoding="utf-16-le")
    c.handle(px, path, log)
    response = path.with_suffix(".reply")
    result = response.read_bytes()
    response.unlink()
    assert result[:1] == (b"0" if ok else b"1"), (param, result)
    assert not list(channel.iterdir())


def package(plugin=c.PLUGIN, app="premierepro", version="2.2.3", escape=False):
    with zipfile.ZipFile(source, "w") as z:
        z.writestr("manifest.json", json.dumps(dict(id=plugin, version=version, manifestVersion=5, main="index.html",
                                                   host=dict(app=app, minVersion="25.1"))))
        z.writestr("index.html", version)
        if escape:
            z.writestr("../outside.txt", "bad")


def install(ok):
    request("/install", px.shown(source), ok)


package(plugin="other")
install(False)
package(app="aftereffects")
install(False)
package(escape=True)
install(False)
package()
outside = px.temp / "other.ccx"
outside.write_bytes(source.read_bytes())
link = source.with_name("link.ccx")
link.symlink_to(outside)
for param in [px.shown(link), px.shown(outside), "Z:\\sample.ccx", "C:\\..\\sample.ccx", px.shown(source)+"\nextra"]:
    request("/install", param, False)
assert not list(c.pe.inventory(px, kinds=("UXP",)))
install(True)
first = px.uxp[1].external / (c.PLUGIN + "_2.2.3")
assert (first / "index.html").read_text() == "2.2.3"
package(version="2.2.4")
install(True)
assert not first.exists()
request("/remove", "other", False)
assert len(c.pe.inventory(px, kinds=("UXP",))) == 1
request("/remove", c.PLUGIN, True)
assert not c.pe.inventory(px, kinds=("UXP",))
request("/uninstall", c.PLUGIN, True)
agent = Path(c.manager_mounts(px)[2]) / (c.AGENT + ".exe")
agent.parent.mkdir(parents=True)
agent.write_bytes(b"original")
assert not c.manager_mounts(px)
assert agent.read_bytes() == b"original"
print("Composer install, update, removal and rejection checks passed")
PY
if command -v node >/dev/null; then
    node --check composer/socket.js
    node --check composer/socket.cjs
    if node -e 'require("ws")' 2>/dev/null; then
        node tests/composer.cjs "$tmp"
    else
        echo "Composer socket test skipped (set NODE_PATH to the installed composer/node_modules)"
    fi
fi
