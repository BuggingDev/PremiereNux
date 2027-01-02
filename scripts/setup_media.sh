# SPDX-License-Identifier: GPL-3.0-or-later
# Sourced by install.sh. Only the setup subprocess uses the system Wine prefix.
# AdobeIPCBroker can keep the setup prefix alive indefinitely. Only skip the
# remaining wait after setup exits successfully and the product is present.
setup_broker_idle() {
    local app pid name broker=0
    local -a apps=("$WINEPREFIX/drive_c/Program Files/Adobe"/Adobe\ Premiere\ Pro\ 20*)
    [[ ${#apps[@]} == 1 ]] || return 1
    app=${apps[0]}
    [[ -s "$app/Adobe Premiere Pro.exe" && -s "$app/AMT/application.xml" ]] || return 1
    while read -r pid; do
        IFS= read -r name < "/proc/$pid/comm" || return 1
        case "$name" in
            AdobeIPCBroker.|AdobeIPCBroker.exe) broker=1 ;;
            wineserver|services.exe|explorer.exe|winedevice.exe|svchost.exe|plugplay.exe|lsass.exe|rpcss.exe) ;;
            *) return 1 ;;
        esac
    done < <(prnux_prefix_pids '.')
    [[ $broker == 1 ]]
}

# What identifies the media of --setup, to see that the same one was installed already.
setup_media_id() {
    realpath -e -- "$1" 2> /dev/null && stat -L -c '%s %Y' -- "$1" 2> /dev/null
}

# Unpacks a ZIP of Adobe's setup, or of a Premiere folder, which needs no setup.
unpack_media() {
    local found
    mkdir -p -- "$2" || die "Cannot create $2"
    SETUP_UNPACKED=$(mktemp -d "$2/media.XXXXXXXX") || die "Cannot create a folder in $2"
    trap 'rm -rf -- "$SETUP_UNPACKED"' EXIT
    found=$(python3 -IB "$HERE/scripts/unzip_media.py" "$1" "$SETUP_UNPACKED/zip" 2>&1 | tee >(cat >&2) | tail -n 1; exit "${PIPESTATUS[0]}") \
        || die "${found:-Cannot unpack $1}"
    media=$found
}

setup_media() {
    local media exe base prefix folder
    local -a matches=()
    media=$(realpath -e -- "$1") || die "Cannot locate setup media: $1"
    base=${XDG_DATA_HOME:-$HOME/.local/share}/premierenux-setup
    case "$media" in
        *.[zZ][iI][pP]) # not ${media,,}: Turkish turns ZIP into zıp
            [ "$DRY" = 0 ] || { say "  The ZIP is unpacked under $base first. Only its path was checked."; exit 0; }
            unpack_media "$media" "$base"
            if [ -f "$media/Adobe Premiere Pro.exe" ]; then OPT_PP=$media; return; fi ;;
    esac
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
        if timeout 10s wineserver -w; then
            exit 0
        elif [[ $? != 124 ]]; then
            exit 1
        fi
        if setup_broker_idle; then
            say "  Adobe setup finished. Continuing while AdobeIPCBroker runs in the setup prefix."
        else
            timeout 3590s wineserver -w || exit 1
        fi
    ) || die "Setup failed or timed out. Check $prefix before retrying."
    OPT_WIN="$prefix/drive_c"
    matches=()
    for folder in "$OPT_WIN/Program Files/Adobe"/Adobe\ Premiere\ Pro\ 20*; do
        [ -s "$folder/Adobe Premiere Pro.exe" ] && matches+=("$folder")
    done
    [ "${#matches[@]}" = 1 ] || die "Expected one Premiere installation in $OPT_WIN. Finish setup and retry with --windows \"$OPT_WIN\"."
    OPT_PP=${matches[0]}
}
