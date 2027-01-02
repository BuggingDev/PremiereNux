#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Runs scripts/uninstall.sh on a made-up installation in a temporary home folder. It must remove the install folder,
# the settings file and the menu entries, file types and desktop copy of that installation, move what the Wine user
# saved in the prefix out first, and leave alone: the folders that Wine's links in the prefix point to (the home
# folder's Documents, the Z: drive), the entries of other programs and the prefixes of install.sh --setup. It must
# refuse to remove a home folder or a folder that is not an installation. sudo is a stand-in that only writes down
# what it was asked to run, so nothing in /etc is touched.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
home="$tmp/my home"
data="$home/.local/share"
prnux="$data/premierenux"
apps="$data/applications"
desk="$home/Masaüstü"
users="$prnux/wineprefix/drive_c/users"
bin="$tmp/bin"
mkdir -p "$bin" "$prnux/runner/bin" "$prnux/scripts" "$prnux/wineprefix/dosdevices" "$apps" "$desk" \
    "$home/.config/premierenux" "$data/mime/packages" "$home/Documents" "$tmp/outside" \
    "$data/premierenux-setup/pfx.test" "$users/tester/Videos" "$users/tester/Music" "$users/tester/Desktop/sub" \
    "$users/Public/Documents"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/sudo.log"\n' "$tmp" > "$bin/sudo"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/wineserver.log"\n' "$tmp" > "$prnux/runner/bin/wineserver"
printf '#!/bin/sh\n' > "$prnux/scripts/launch_premiere.sh"
cp "$bin/sudo" "$bin/pkexec"
chmod +x "$bin/sudo" "$bin/pkexec" "$prnux/runner/bin/wineserver" "$prnux/scripts/launch_premiere.sh"
[ "$(PATH="$bin:$PATH" command -v sudo)" = "$bin/sudo" ]

# the prefix: Wine links the user's Documents to the home folder's, and Z: to / (here to a folder of the test)
echo mine > "$home/Documents/mine.txt"
ln -s "$home/Documents" "$users/tester/Documents"
echo outside > "$tmp/outside/sentinel"
ln -s "$tmp/outside" "$prnux/wineprefix/dosdevices/z:"
echo clip > "$users/tester/Videos/clip.mp4"
echo note > "$users/tester/Desktop/sub/note.txt"
echo public > "$users/Public/Documents/public.txt"
mkdir -p "$prnux/wineprefix/drive_c/My Work"
echo project > "$prnux/wineprefix/drive_c/My Work/film.prproj"
printf 'PRNUX_HOME=%s\nWINE_BIN_DIR=%s\nWINEPREFIX=%s\n' "$prnux" "$prnux/runner/bin" "$prnux/wineprefix" \
    > "$home/.config/premierenux/premierenux.conf"
printf 'XDG_DESKTOP_DIR="$HOME/Masaüstü"\n' > "$home/.config/user-dirs.dirs"
printf '[Desktop Entry]\nExec=%s/scripts/launch_premiere.sh %%f\n' "$prnux" > "$apps/premierenux.desktop"
printf '[Desktop Entry]\nExec="%s/scripts/launch_premiere.sh" %%f\n' "$prnux" > "$desk/premierenux.desktop"
printf '[Desktop Entry]\nExec=other %%f\n' > "$apps/other.desktop"
printf '<mime-info><mime-type type="application/x-premiere-project"/></mime-info>\n' \
    > "$data/mime/packages/premierenux.xml"
printf '<mime-info><mime-type type="application/x-other"/></mime-info>\n' > "$data/mime/packages/other.xml"

uninstall() { # PRNUX_HOME (empty: the one of the settings file)
    env -u PRNUX_HOME -u PRNUX_CONFIG -u WINE_BIN_DIR -u WINEPREFIX -u PP_DIR -u XDG_DATA_HOME -u XDG_CONFIG_HOME \
        -u XDG_CACHE_HOME ${1:+PRNUX_HOME="$1"} HOME="$home" PATH="$bin:$PATH" bash scripts/uninstall.sh --yes \
        < /dev/null > "$tmp/out" 2>&1
}

# refusals: a home folder, a folder that is not an installation
if uninstall "$home"; then
    echo "uninstall.sh removed a home folder" >&2; exit 1
fi
grep -q "refusing to remove" "$tmp/out"
mkdir -p "$tmp/other"
echo keep > "$tmp/other/file"
if uninstall "$tmp/other"; then
    echo "uninstall.sh removed a folder that is not an installation" >&2; exit 1
fi
grep -q "does not look like a PremiereNux installation" "$tmp/out"
[ -f "$tmp/other/file" ] && [ -d "$prnux/wineprefix" ] && [ ! -e "$tmp/sudo.log" ]

# After Effects in the same prefix is not removed in passing
ae="$prnux/wineprefix/drive_c/Program Files/Adobe/Adobe After Effects 2027/Support Files"
mkdir -p "$ae"
touch "$ae/AfterFX.exe"
if uninstall ""; then
    echo "uninstall.sh removed After Effects without a word" >&2; exit 1
fi
grep -q "After Effects is installed in the same Wine" "$tmp/out"
[ -f "$ae/AfterFX.exe" ] && [ -f "$home/.config/premierenux/premierenux.conf" ]
rm -r "${ae%/Support Files}"

# right-click actions of the file managers for this installation, and a user's own Thunar action that stays
mkdir -p "$home/.config/Thunar"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<actions>\n<action>\n\t<name>Mine</name>\n\t<unique-id>1-1</unique-id>\n\t<command>true</command>\n</action>\n</actions>\n' \
    > "$home/.config/Thunar/uca.xml"
cp "$home/.config/Thunar/uca.xml" "$tmp/uca.orig"
env -u XDG_DATA_HOME -u XDG_CONFIG_HOME XDG_CONFIG_DIRS="$tmp/none" HOME="$home" \
    python3 -I scripts/file_menus.py install "$prnux/scripts/install_plugin.sh" --all > /dev/null
[ -x "$data/kio/servicemenus/premierenux-install.desktop" ]

uninstall "" || { cat "$tmp/out" >&2; exit 1; }
grep -q "right-click .*kio/servicemenus/premierenux-install.desktop" "$tmp/out"
grep -q "right-click .*Thunar/uca.xml" "$tmp/out"
[ ! -e "$data/kio/servicemenus/premierenux-install.desktop" ] && [ ! -e "$data/nemo/actions" ]
cmp -s "$tmp/uca.orig" "$home/.config/Thunar/uca.xml"
grep -q "file types .*premierenux.xml" "$tmp/out"
grep -q "premierenux-setup .*install.sh --setup ran" "$tmp/out"
[ ! -e "$prnux" ] && [ ! -e "$home/.config/premierenux" ]
[ ! -e "$apps/premierenux.desktop" ] && [ ! -e "$apps/premierenux-plugin.desktop" ] && [ -f "$apps/other.desktop" ]
[ ! -e "$desk/premierenux.desktop" ]
[ ! -e "$data/mime/packages/premierenux.xml" ] && [ -f "$data/mime/packages/other.xml" ]
[ ! -e "$data/mime/packages/premierenux-plugins.xml" ]
[ ! -e "$data/file-manager/scripts/premierenux-install" ]
[ ! -e "$home/.config/nnn/plugins/premierenux-install" ]
[ ! -e "$home/.config/yazi/plugins/premierenux-install.yazi/main.lua" ]
[ ! -e "$home/.config/ranger/plugins/premierenux_install.py" ]
[ -d "$data/premierenux-setup/pfx.test" ]
# what the links pointed to is still there; the Wine user's own files were moved, empty folders and Public were not
[ "$(cat "$home/Documents/mine.txt")" = mine ] && [ "$(cat "$tmp/outside/sentinel")" = outside ]
set -- "$home"/PremiereNux-user-files-*
[ $# = 1 ] && [ -d "$1" ]
[ "$(cat "$1/tester/Videos/clip.mp4")" = clip ] && [ "$(cat "$1/tester/Desktop/sub/note.txt")" = note ]
[ "$(cat "$1/My Work/film.prproj")" = project ]
[ ! -e "$1/tester/Documents" ] && [ ! -e "$1/tester/Music" ] && [ ! -e "$1/Public" ]
grep -qx -- "-k" "$tmp/wineserver.log"
# sudo was asked to remove the installer's files in /etc that this machine has, and nothing else
expected=""
for f in /etc/sysctl.d/99-premierenux.conf /etc/modules-load.d/premierenux-ntsync.conf \
    /etc/security/limits.d/99-premierenux.conf; do
    [ -f "$f" ] && expected="${expected}rm -f $f"$'\n'
done
[ "$(cat "$tmp/sudo.log" 2> /dev/null || true)" = "${expected%$'\n'}" ]

# nothing left: nothing to do
uninstall ""
grep -q "nothing to remove" "$tmp/out"
# An installation predating file_menus.py still has a hidden desktop entry.
mkdir -p "$prnux/runner"
printf '[Desktop Entry]\nExec="%s/scripts/install_plugin.sh" --gui %%f\nNoDisplay=true\n' "$prnux" > "$apps/premierenux-plugin.desktop"
uninstall ""
[ ! -e "$apps/premierenux-plugin.desktop" ]
echo "uninstall: passed"
