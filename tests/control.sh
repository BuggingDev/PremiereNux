#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
if ! command -v node >/dev/null || ! pkg-config --exists jansson glib-2.0; then
    echo 'Skip Nux Control (needs Node, Jansson and GLib)'
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" XDG_CONFIG_HOME="$tmp/config" NUXFX_REPO="$tmp/standalone"
app="$tmp/prefix/drive_c/Test App"
mkdir -p "$app/xml" "$app/CEP/extensions/demo"
touch "$app/CEP/extensions/demo/file"
control/install.sh "$tmp/prefix"
control/install.sh "$tmp/prefix"
node tests/control.cjs "$HOME/.local/lib/nuxcontrol/agent" "$XDG_CONFIG_HOME/nuxcontrol"
node tests/control_preview.cjs
if ! bwrap --dev-bind / / -- true 2>/dev/null; then
    echo 'Skip module masking (needs bubblewrap with user namespaces)'
    exit 0
fi
echo ':root { --accent:#f00; } menu:hover { background:var(--accent); }
builtin[id="demo"] { display:none; }' > "$tmp/demo.css"
run_profile() {
    "$HOME/.local/lib/nuxcontrol/profile" "$1" "$tmp/demo.css" "$tmp" "$tmp/prefix/drive_c" "$app" bash -ec "$2" _ "$app"
}
run_profile pp 'test "${NUX_COLORS:174:6}" = ff0000; test ! -e "$1/CEP/extensions/demo/file"'
echo 'preview { --memory-mb: 4096; } nuxlink { display:none; }' >> "$tmp/demo.css"
run_profile ae 'test "$AEGNUX_MEMORY_MB" = 4096; test "$NUX_HIDE_LINK" = 1'
test -e "$app/CEP/extensions/demo/file"
for rule in 'button {color:red;}' 'builtin[id="../bad"] {display:none}' 'unknown {height:12px}' 'a {'; do
    echo "$rule" > "$tmp/demo.css"
    if run_profile pp true; then exit 1; fi
done
echo 'Native profiles, mount isolation, preview budget and invalid CSS passed'

# Check the adapter selection without needing a real Windows installation.
lib="$HOME/.local/lib/nuxcontrol"
mkdir -p "$lib/paint" "$tmp/prefix/drive_c/windows/system32"
touch "$lib/paint/nux_gdip.dll" "$app/nuxfx_d2d1.dll"
printf 'original' > "$app/d2d1.dll"
printf 'original' > "$tmp/prefix/drive_c/windows/system32/gdiplus.dll"
printf 'adapter' > "$lib/paint/gdiplus.dll"
printf 'adapter' > "$lib/ae-paint.dll"
cat > "$tmp/demo.css" <<'CSS'
:root { --pink: #FAc; }
paint[color="#1D1D1D"], paint[color="#303030"] { color: var(--pink); }
paint[color="#1d1d1d"] { color: #11223388; }
CSS
run_profile pp 'test "$NUX_PP_PAINTS" = 1d1d1d11223388303030ffaaccff; grep -qx adapter "$1/../windows/system32/gdiplus.dll"'
run_profile ae 'test "$NUX_AE_PAINTS" = 1d1d1d11223388303030ffaaccff; grep -qx adapter "$1/d2d1.dll"'
grep -qx original "$app/d2d1.dll"
grep -qx original "$tmp/prefix/drive_c/windows/system32/gdiplus.dll"
echo 'Native paint profiles passed'
