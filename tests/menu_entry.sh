#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the installer's "Scripts and menu entry" step in a temporary data folder: the Wine entries that start Premiere
# in the setup prefix go, other Wine entries stay, and a .prproj file gets the menu entry.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
data="$tmp/user data"
apps="$data/applications"
setup="$data/premierenux-setup/pfx-1"
mkdir -p "$apps/wine/Programs"
printf '[Desktop Entry]\nExec=env WINEPREFIX="%s" wine start /ProgIDOpen Premiere.prproj %%f\n' "$setup" \
    > "$apps/wine-extension-prproj.desktop"
printf '[Desktop Entry]\nExec=env WINEPREFIX="%s" wine "Adobe Premiere Pro 2026.lnk"\n' "$setup" \
    > "$apps/wine/Programs/Adobe Premiere Pro 2026.desktop"
printf '[Desktop Entry]\nExec=env WINEPREFIX="/home/x/.wine" wine notepad %%f\n' > "$apps/wine-extension-txt.desktop"
printf '[Desktop Entry]\nExec=env WINEPREFIX="/home/x/.wine" wine other.exe\n' > "$apps/wine/Programs/Other App.desktop"

awk '/^step "Scripts and menu entry"/ { p = 1 } /^step "Drop library"/ { p = 0 } p' install.sh > "$tmp/step.sh"
grep -q 'premierenux.desktop' "$tmp/step.sh"
(
    step() { :; }
    good() { :; }
    have() { command -v "$1" > /dev/null 2>&1; }
    HERE=$PWD PRNUX_HOME="$tmp/home" PP_NAME="Adobe Premiere Pro 2026"
    export XDG_DATA_HOME=$data
    # shellcheck disable=SC1091
    . "$tmp/step.sh"
)

[ ! -e "$apps/wine-extension-prproj.desktop" ]
[ ! -e "$apps/wine/Programs/Adobe Premiere Pro 2026.desktop" ]
[ -f "$apps/wine-extension-txt.desktop" ]
[ -f "$apps/wine/Programs/Other App.desktop" ]
grep -qxF "Exec=$tmp/home/scripts/launch_premiere.sh %f" "$apps/premierenux.desktop"
grep -qx 'MimeType=application/x-premiere-project;' "$apps/premierenux.desktop"
grep -q 'pattern="\*.prproj" weight="60"' "$data/mime/packages/premierenux.xml"
[ -x "$tmp/home/scripts/launch_premiere.sh" ]
if command -v update-mime-database > /dev/null 2>&1; then
    [ -f "$data/mime/application/x-premiere-project.xml" ]
fi
echo "Menu entry tests passed"
