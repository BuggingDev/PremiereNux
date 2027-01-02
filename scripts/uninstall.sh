#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Removes what install.sh put on this machine: the install folder (Wine runner, prefix with Premiere, drivers, logs),
# the menu entries (also the one that opens .zxp and .ccx files), the right-click actions of the file managers, the
# file types of .prproj, .zxp, .ccx, .aex, .prm and .vst3 files and the copy on the desktop, the settings file and its
# files in /etc (vm.max_map_count, the ntsync module at boot, the nice limit).
# Files that Premiere's users saved in the prefix (Documents, Desktop, Videos, Music, Pictures, Downloads of the Wine
# user) are moved to ~/PremiereNux-user-files-<time>/ first. Windows files, system packages, winetricks' download cache
# and the prefixes of install.sh --setup are left alone.
#
# After Effects that NuxFX installed in the same prefix would go with it: the script stops and names NuxFX's own
# scripts/uninstall.sh, unless --with-after-effects is given.
#
#   uninstall.sh [-y|--yes] [--with-after-effects]
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
YES=0; WITH_AE=0
for arg in "$@"; do
    case "$arg" in
        -y|--yes) YES=1 ;;
        --with-after-effects) WITH_AE=1 ;;
        *) echo "usage: uninstall.sh [-y|--yes] [--with-after-effects]" >&2; exit 2 ;;
    esac
done

if [ -t 1 ]; then B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; N=$'\033[0m'; else B=""; G=""; Y=""; N=""; fi
say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
ask_yn() {
    local a
    [ "$YES" = 1 ] && return 0
    read -r -p "$1 [y/N] " a < /dev/tty || die "no terminal for questions (use --yes)"
    case "$a" in [yYeE]*) return 0 ;; *) return 1 ;; esac
}

# NuxApps has no terminal for sudo's question; the desktop asks there.
as_root() {
    if [ ! -t 0 ] && command -v pkexec > /dev/null 2>&1; then pkexec "$@"; else sudo "$@"; fi
}

case "$PRNUX_HOME" in ""|/|"$HOME"|"$HOME/") die "refusing to remove '$PRNUX_HOME'" ;; esac
[ -d "$PRNUX_HOME" ] || [ -f "$PRNUX_CONFIG" ] || { say "nothing to remove: no $PRNUX_HOME"; exit 0; }
[ -d "$PRNUX_HOME/wineprefix" ] || [ -d "$PRNUX_HOME/runner" ] || [ -x "$PRNUX_HOME/scripts/launch_premiere.sh" ] \
    || die "$PRNUX_HOME does not look like a PremiereNux installation (no runner, wineprefix or scripts)"

AE=""
for f in "$WINEPREFIX/drive_c/Program Files/Adobe/Adobe After Effects"*/"Support Files/AfterFX.exe"; do
    [ -f "$f" ] && AE=${f%/Support Files/AfterFX.exe}
done
[ -z "$AE" ] || [ "$WITH_AE" = 1 ] || die "After Effects is installed in the same Wine and would be removed too. Remove it" \
    "first with scripts/uninstall.sh of NuxFX, or pass --with-after-effects."
[ -z "$(prnux_prefix_pids 'Adobe Premiere Pro[.]exe'; prnux_prefix_pids 'AfterFX[.]exe')" ] || die "Close Premiere Pro and After Effects first."

APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
SYSCTL=/etc/sysctl.d/99-premierenux.conf
ETC_FILES=""
for f in "$SYSCTL" /etc/modules-load.d/premierenux-ntsync.conf /etc/security/limits.d/99-premierenux.conf; do
    # After Effects needs the same limit, and NuxFX does not write a file of its own where this one is enough.
    [ "$f" = "$SYSCTL" ] && [ "$WITH_AE" = 0 ] && [ -f "${AEGNUX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/aegnux/aegnux.conf}" ] && continue
    [ -f "$f" ] && ETC_FILES="$ETC_FILES $f"
done
# the menu entry belongs to this installation when it starts a script from this install folder
MENU=""
launcher="$PRNUX_HOME/scripts/launch_premiere.sh"
quoted=$(python3 -I "$HERE/file_menus.py" exec "$launcher" 2>/dev/null) || quoted="\"$launcher\""
our_launcher() {
    grep -qxF -e "Exec=$launcher %f" -e "Exec=$quoted %f" "$1" 2>/dev/null
}
our_launcher "$APPS/premierenux.desktop" 2> /dev/null && MENU="$APPS/premierenux.desktop"
# Older installations registered a hidden plug-in entry directly in install.sh.
PLUGIN_MENU=""
! grep -qF 'written by PremiereNux (scripts/file_menus.py)' "$APPS/premierenux-plugin.desktop" 2> /dev/null &&
    grep -qF "Exec=\"$PRNUX_HOME/scripts/install_plugin.sh\"" "$APPS/premierenux-plugin.desktop" 2> /dev/null \
    && PLUGIN_MENU="$APPS/premierenux-plugin.desktop"
# the entries of companion apps (scripts/companion_apps.py) that start them with this installation
APP_MENUS=()
for f in "$APPS"/premierenux-app-*.desktop; do
    grep -qF "Exec=\"$PRNUX_HOME/scripts/run_app.sh\"" "$f" 2> /dev/null && APP_MENUS+=("$f")
done
# the right-click actions of the file managers (scripts/file_menus.py)
FILE_MENUS=()
if command -v python3 > /dev/null 2>&1; then
    while IFS= read -r f; do FILE_MENUS+=("$f"); done \
        < <(python3 -I "$HERE/file_menus.py" status "$PRNUX_HOME/scripts/install_plugin.sh")
fi
# The project type and, on older releases, the ZXP and CCX types.
MIME_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/mime"
MIME_FILE=""
grep -qF 'application/x-premiere-project' "$MIME_DIR/packages/premierenux.xml" 2> /dev/null \
    && MIME_FILE="$MIME_DIR/packages/premierenux.xml"
SETUP_BASE="${XDG_DATA_HOME:-$HOME/.local/share}/premierenux-setup"
DESK=$(prnux_desktop_dir)
ICON=""
[ -n "$DESK" ] && our_launcher "$DESK/premierenux.desktop" 2> /dev/null && ICON="$DESK/premierenux.desktop"
say "${B}PremiereNux $PRNUX_VERSION uninstall${N}"
[ -n "$AE" ] && say "  After Effects    $AE"
say "  install folder   $PRNUX_HOME ($(du -sh "$PRNUX_HOME" 2> /dev/null | cut -f1))"
[ -n "$MENU" ] && say "  menu entry       $MENU"
[ -n "$PLUGIN_MENU" ] && say "  menu entry       $PLUGIN_MENU"
for f in "${APP_MENUS[@]}"; do say "  menu entry       $f"; done
for f in "${FILE_MENUS[@]}"; do say "  right-click      $f"; done
[ -n "$ICON" ] && say "  desktop shortcut $ICON"
[ -n "$MIME_FILE" ] && say "  file types       $MIME_FILE"
[ -f "$PRNUX_CONFIG" ] && say "  settings         $PRNUX_CONFIG"
[ -n "$ETC_FILES" ] && say "  /etc files       ${ETC_FILES# } (needs sudo)"

# what the Wine user saved inside the prefix
KEEP=()
for u in "$WINEPREFIX"/drive_c/users/*; do
    [ -d "$u" ] || continue
    case "$(basename "$u")" in Public|"All Users") continue ;; esac
    for d in Documents Desktop Videos Music Pictures Downloads; do
        [ -d "$u/$d" ] && [ -n "$(find "$u/$d" -mindepth 1 -print -quit 2> /dev/null)" ] && KEEP+=("$u/$d")
    done
done
# the editing copies of Premiere's Import, which projects link to
[ -d "$PRNUX_HOME/editing-copies" ] && [ -n "$(find "$PRNUX_HOME/editing-copies" -mindepth 1 -maxdepth 1 ! -name '.*' \
    -print -quit 2> /dev/null)" ] && KEEP+=("$PRNUX_HOME/editing-copies")
# projects that were saved somewhere else on its drive C:
while IFS= read -r -d '' f; do KEEP+=("$f"); done < <(C="$WINEPREFIX/drive_c"; find "$C" \( -path "$C/Program Files*" \
    -o -path "$C/ProgramData" -o -path "$C/windows" -o -path "$C/users" \) -prune -o -type f \( -iname '*.prproj' \
    -o -iname '*.aep' -o -iname '*.aepx' \) -print0 2> /dev/null)
[ ${#KEEP[@]} -gt 0 ] && say "  user files       moved to ~/PremiereNux-user-files-<time>/ first: $(for k in "${KEEP[@]}"; do printf '%s ' "$(basename "$k")"; done)"
say "  not touched      Windows files, system packages," \
    "winetricks' downloads (${XDG_CACHE_HOME:-$HOME/.cache}/winetricks)"
[ -d "$SETUP_BASE" ] && say "  not touched      $SETUP_BASE ($(du -sh "$SETUP_BASE" 2> /dev/null | cut -f1):" \
    "the Wine prefixes in which install.sh --setup ran Adobe's setup; remove them when you no longer need them)"
ask_yn "Remove all of this?" || { say "cancelled"; exit 1; }

"$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1 || true
if [ ${#KEEP[@]} -gt 0 ]; then
    SAVE="$HOME/PremiereNux-user-files-$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$SAVE" || die "cannot create $SAVE"
    for k in "${KEEP[@]}"; do
        dest="$SAVE/$(basename "$(dirname "$k")")/$(basename "$k")"
        mkdir -p "$(dirname "$dest")"
        mv "$k" "$dest" || die "cannot move $k to $dest; nothing else was removed"
    done
    say "  ${G}ok${N}    user files are in $SAVE"
fi
if [ ${#FILE_MENUS[@]} -gt 0 ]; then
    python3 -I "$HERE/file_menus.py" remove "$PRNUX_HOME/scripts/install_plugin.sh" > /dev/null \
        || say "  ${Y}warn${N}  a file manager action could not be removed"
fi
rm -rf "$PRNUX_HOME"
rm -f "$PRNUX_CONFIG"
rmdir "$(dirname "$PRNUX_CONFIG")" 2> /dev/null || true
if [ -n "$MENU$PLUGIN_MENU" ] || [ ${#APP_MENUS[@]} -gt 0 ]; then
    rm -f ${MENU:+"$MENU"} ${PLUGIN_MENU:+"$PLUGIN_MENU"} "${APP_MENUS[@]}"
    command -v update-desktop-database > /dev/null 2>&1 && update-desktop-database "$APPS" > /dev/null 2>&1
fi
[ -n "$ICON" ] && rm -f "$ICON"
if [ -n "$MIME_FILE" ]; then
    rm -f "$MIME_FILE"
    command -v update-mime-database > /dev/null 2>&1 && update-mime-database "$MIME_DIR" > /dev/null 2>&1
fi
for f in $ETC_FILES; do
    if as_root rm -f "$f"; then say "  ${G}ok${N}    removed $f (what it set stays until the next boot or login)"
    else say "  ${Y}warn${N}  $f is still there; remove it with: sudo rm $f"; fi
done
say "  ${G}ok${N}    PremiereNux is removed"
