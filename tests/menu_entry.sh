#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the installer's "Scripts and menu entry" step in a temporary data folder: the Wine entries that start Premiere
# in the setup prefix go, other Wine entries stay, a .prproj file gets the menu entry, and the desktop gets a copy of it
# that may be started (executable). Also checks how common.sh finds the desktop folder.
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
desk="$tmp/Masaüstü"
[ ! -e "$desk" ]
run_step() {
    (
        step() { :; }
        good() { :; }
        note() { echo "note: $*" >&2; }
        have() { command -v "$1" > /dev/null 2>&1; }
        HERE=$PWD PRNUX_HOME="${2:-$tmp/home}" PP_NAME="Adobe Premiere Pro 2026" COMPOSER=0 DESK=$1
        export XDG_DATA_HOME=$data XDG_CONFIG_HOME="$tmp/step-config" XDG_CONFIG_DIRS="$tmp/none"
        # shellcheck disable=SC1091
        . "$tmp/step.sh"
    )
}
# Upgrade the old hidden entry written by earlier releases.
cat > "$apps/premierenux-plugin.desktop" <<EOF
[Desktop Entry]
Comment=Installs an extension panel (.zxp) or UXP plug-in (.ccx) in Premiere (PremiereNux)
Exec="$tmp/home/scripts/install_plugin.sh" --gui %f
NoDisplay=true
EOF
run_step ""
[ ! -e "$desk/premierenux.desktop" ]
run_step "$desk"

[ ! -e "$apps/wine-extension-prproj.desktop" ]
[ ! -e "$apps/wine/Programs/Adobe Premiere Pro 2026.desktop" ]
[ -f "$apps/wine-extension-txt.desktop" ]
[ -f "$apps/wine/Programs/Other App.desktop" ]
grep -qxF "Exec=\"$tmp/home/scripts/launch_premiere.sh\" %f" "$apps/premierenux.desktop"
grep -qx 'MimeType=application/x-premiere-project;' "$apps/premierenux.desktop"
grep -q 'pattern="\*.prproj" weight="60"' "$data/mime/packages/premierenux.xml"
# .zxp, .ccx, .aex, .prm and .vst3 files open with the plug-in installer; the menu entry lists what is installed
for ext in zxp ccx aex prm vst3; do
    grep -qF "pattern=\"*.$ext\" weight=\"60\"" "$data/mime/packages/premierenux-plugins.xml"
done
grep -qxF "Exec=\"$tmp/home/scripts/install_plugin.sh\" --gui %f" "$apps/premierenux-plugin.desktop"
grep -qx 'MimeType=application/x-adobe-zxp;application/x-adobe-ccx;application/x-adobe-aex;application/x-adobe-prm;application/x-vst3;' \
    "$apps/premierenux-plugin.desktop"
if grep -qx 'NoDisplay=true' "$apps/premierenux-plugin.desktop"; then exit 1; fi
[ -x "$data/file-manager/scripts/premierenux-install" ]
grep -qxF "Exec=\"$tmp/home/scripts/install_plugin.sh\" --list --gui" "$apps/premierenux.desktop"
[ -x "$tmp/home/scripts/premiere_extensions.py" ]
[ -x "$tmp/home/scripts/launch_premiere.sh" ]
# right-click actions go only to the scratch folders, and name this installation's plug-in installer
[ -x "$tmp/home/scripts/file_menus.py" ]
while IFS= read -r f; do
    case "$f" in "$data"/*|"$tmp/step-config"/*) ;; *) echo "right-click action outside the test folders: $f" >&2; exit 1 ;; esac
    [ "$f" = "$data/mime/packages/premierenux-plugins.xml" ] || grep -qF "$tmp/home/scripts/install_plugin.sh" "$f"
done < <(XDG_DATA_HOME=$data XDG_CONFIG_HOME="$tmp/step-config" python3 -I scripts/file_menus.py status)
# the desktop copy: the same entry, executable, and written again over an older one
cmp -s "$apps/premierenux.desktop" "$desk/premierenux.desktop"
[ "$(stat -c %a "$desk/premierenux.desktop")" = 755 ]
echo old > "$desk/premierenux.desktop"
chmod 644 "$desk/premierenux.desktop"
run_step "$desk"
cmp -s "$apps/premierenux.desktop" "$desk/premierenux.desktop"
[ "$(stat -c %a "$desk/premierenux.desktop")" = 755 ]

run_step "$desk" "$tmp/Kurulum Yeri %50"
special="/bin/bash \"$tmp/Kurulum Yeri %%50/scripts"
grep -qxF "Exec=$special/launch_premiere.sh\" %f" "$apps/premierenux.desktop"
grep -qxF "Exec=$special/launch_premiere.sh\" --home" "$desk/premierenux.desktop"
grep -qxF "Exec=$special/install_plugin.sh\" --gui" "$desk/premierenux.desktop"

# prnux_desktop_dir: XDG_DESKTOP_DIR of user-dirs.dirs (with xdg-user-dir, and without it), nothing for a missing folder
# or the home folder itself
home="$tmp/user"
mkdir -p "$home/Masaüstü" "$tmp/config" "$tmp/bin"
ln -s "$(command -v sed)" "$(command -v tail)" "$tmp/bin/"
desktop_dir() {
    printf 'XDG_DESKTOP_DIR="%s"\n' "$1" > "$tmp/config/user-dirs.dirs"
    (
        export HOME=$home XDG_CONFIG_HOME="$tmp/config" PRNUX_CONFIG=/nonexistent
        # shellcheck disable=SC1091
        . scripts/common.sh
        [ "$2" = with ] || PATH="$tmp/bin"
        prnux_desktop_dir "${3:-}"
    )
}
for how in with without; do
    if [ "$how" = with ] && ! command -v xdg-user-dir > /dev/null 2>&1; then continue; fi
    [ "$(desktop_dir '$HOME/Masaüstü' "$how")" = "$home/Masaüstü" ]
    [ "$(desktop_dir "$home/Masaüstü/" "$how")" = "$home/Masaüstü" ]
    [ -z "$(desktop_dir '$HOME/Desktop' "$how")" ]
    [ "$(desktop_dir '$HOME/Desktop' "$how" install)" = "$home/Desktop" ]
    [ ! -e "$home/Desktop" ]
    [ -z "$(desktop_dir '$HOME/' "$how" install)" ]
    [ -z "$(desktop_dir '$HOME/' "$how")" ]
done
if command -v update-mime-database > /dev/null 2>&1; then
    [ -f "$data/mime/application/x-premiere-project.xml" ]
    [ -f "$data/mime/application/x-adobe-zxp.xml" ] && [ -f "$data/mime/application/x-adobe-ccx.xml" ]
fi
echo "Menu entry tests passed"
