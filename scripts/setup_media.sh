# SPDX-License-Identifier: GPL-3.0-or-later
# Sourced by install.sh. Only the setup subprocess uses the system Wine prefix.
setup_media() {
    local media exe base prefix folder
    local -a matches=()
    media=$(realpath -e -- "$1") || die "Cannot locate setup media: $1"
    if [ -d "$media" ]; then
        mapfile -d '' -t matches < <(find "$media" -maxdepth 2 -type f -iname 'set-up.exe' -print0)
        case ${#matches[@]} in
            0) die "No Set-up.exe in $media or its immediate subdirectories" ;;
            1) exe=${matches[0]} ;;
            *) die "Multiple installers found. Pass --setup with the exact Set-up.exe file." ;;
        esac
    else
        exe=$media
    fi
    [ -f "$exe" ] && [ -r "$exe" ] || die "Cannot read $exe"
    local name=${exe##*/}
    [ "${name,,}" = set-up.exe ] || die "Expected Set-up.exe"
    base=${XDG_DATA_HOME:-$HOME/.local/share}/premierenux-setup
    say "  Setup: $exe"
    say "  A new Wine prefix under $base will supply the Windows files."
    if [ "$DRY" = 1 ]; then
        say "  After Adobe setup, import Premiere from drive_c. Only the media path was checked."
        exit 0
    fi
    have wine && have wineserver && have timeout || die "Install Wine, wineserver and GNU coreutils first"
    ask_yn "Run this installer with Wine?" y || die "cancelled"
    mkdir -p -- "$base" || die "Cannot create $base"
    prefix=$(mktemp -d "$base/pfx.XXXXXXXX") || die "Cannot create setup prefix"
    say "  Setup prefix: $prefix"
    say "  Use the default C: location. Close Adobe setup when finished."
    (
        # winemenubuilder would add a menu entry and .prproj type that start Premiere in this prefix, without PremiereNux
        export WINEPREFIX="$prefix" WINEDEBUG=-all WINEDLLOVERRIDES=winemenubuilder.exe=d
        unset WINEARCH WINEDLLPATH
        cd -- "${exe%/*}" || exit 1
        wine "./$name" || exit 1
        # Some bootstrap installers leave child processes running.
        timeout 1h wineserver -w || exit 1
    ) || die "Setup failed or timed out. Check $prefix before retrying."
    OPT_WIN="$prefix/drive_c"
    matches=()
    for folder in "$OPT_WIN/Program Files/Adobe"/Adobe\ Premiere\ Pro\ 20*; do
        [ -s "$folder/Adobe Premiere Pro.exe" ] && matches+=("$folder")
    done
    [ "${#matches[@]}" = 1 ] || die "Expected one Premiere installation in $OPT_WIN. Finish setup and retry with --windows \"$OPT_WIN\"."
    OPT_PP=${matches[0]}
}
