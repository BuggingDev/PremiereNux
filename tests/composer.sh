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
# The session ends with Premiere's status, stops its helper and leaves no interpreter or inherited lock behind.
if bwrap --dev-bind / / true 2>/dev/null; then
    mkdir -p "$tmp/fake"
    printf '%s\n' '#!/bin/sh' 'echo "helper $1"' "echo \$\$ > '$tmp/helper'" 'exec sleep 60' > "$tmp/fake/node"
    chmod +x "$tmp/fake/node"
    cat > "$tmp/run.py" <<'PY'
import os
from pathlib import Path
import sys
sys.path.insert(0, str(Path("composer").resolve()))
import composer as c
c.premiere_mounts = lambda px, stream: (stream.write(b"client"), stream.seek(0),
                                        ["--ro-bind-data", str(stream.fileno()), sys.argv[1]])[2]
sys.exit(c.launch("premiere", sys.argv[2:]))
PY
    prefix="$tmp/prefix"
    aex="$prefix/drive_c/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore/MisterHorse/PremiereComposer"
    mkdir -p "$aex" "$tmp/composer-logs"
    touch "$aex/MHPC_AeRenderHelper.aex" "$tmp/client"
    cat > "$tmp/editor" <<'SH'
#!/bin/bash
[ "$(cat "$1")" = client ] || exit 2
[ ! -e /proc/self/fd/9 ] && [ ! -e /proc/self/fd/12 ] || exit 3
[ "$(cat "/proc/$PPID/comm")" = sh ] || exit 4
for i in {1..50}; do [ -s "$2" ] && exit 7; sleep .1; done
exit 5
SH
    rc=0
    PATH="$tmp/fake:$PATH" WINEPREFIX="$prefix" PP_DIR="$prefix/drive_c/Program Files/Adobe/Adobe Premiere Pro 2027" \
        USER=tester PRNUX_LOG_DIR="$tmp/composer-logs" python3 -IB "$tmp/run.py" "$tmp/client" \
        bash "$tmp/editor" "$tmp/client" "$tmp/helper" 12>"$tmp/lock" || rc=$?
    [ "$rc" = 7 ] || { echo "composer session: status $rc in place of 7"; exit 1; }
    if kill -0 "$(cat "$tmp/helper")" 2>/dev/null; then echo "composer session: the helper still runs"; exit 1; fi
    grep -q '^helper .*socket.cjs' "$tmp/composer-logs/composer.log"
    echo "Composer session checks passed"
else
    echo "Composer session test skipped (no working bwrap)"
fi
if command -v node >/dev/null; then
    node --check composer/socket.js
    node --check composer/socket.cjs
    if node -e 'require("ws")' 2>/dev/null; then
        node tests/composer.cjs "$tmp"
    else
        echo "Composer socket test skipped (set NODE_PATH to the installed composer/node_modules)"
    fi
fi
