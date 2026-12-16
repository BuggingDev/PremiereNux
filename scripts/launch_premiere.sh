#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Starts Adobe Premiere Pro under Wine. Logs go to $PRNUX_LOG_DIR/premiere_<time>/ (the folder name is also in
# $PRNUX_LOG_DIR/LATEST). PRNUX_WINEDEBUG=... turns Wine's debug channels on; PRNUX_RESTART=1 stops a running copy first.
# Before the start premiere_settings.py writes the settings Premiere needs under Wine (PRNUX_PREMIERE_SETTINGS=0 leaves
# them alone, PRNUX_SCR_DIALOG=1 keeps the System Compatibility Report at start). Beside Premiere premiere_panels.py
# moves empty popup windows out of the way (PRNUX_PANEL_FIX=0 turns that off). Wine loads premierenux_drop.so, which lets a
# dialog that Premiere opens for dropped files take clicks and keys (PRNUX_DROP_FIX=0 leaves it out). Premiere runs in a
# systemd scope of its own that comes first for CPU and disk time and keeps it in memory (PRNUX_PRIORITY=0 leaves it out).
#
#   launch_premiere.sh [SECONDS] [--ext-location DIR]... [FILE...]
#
# SECONDS stops Premiere after that many seconds (default 0: no limit). FILE is a project (or media) for Premiere to
# open, as the menu entry passes a .prproj that is opened from the file manager. --ext-location DIR (repeatable) links
# plug-ins, CEP extensions and their data from DIR (a Windows root or a folder in it) into the prefix; the links stay.
set -u
# DXVK: a queue of one frame, no wait for the vertical blank, and Direct3D names the NVIDIA GPU as what it is (DXVK can
# report it as an AMD one). A DXVK_CONFIG from the environment replaces this.
export DXVK_CONFIG="${DXVK_CONFIG:-dxgi.maxFrameLatency = 1; dxgi.syncInterval = 0; dxgi.hideNvidiaGpu = False}"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
SECS=0
POS=0
EXT_LOCATIONS=()
FILES=()
while [ $# -gt 0 ]; do
    case "$1" in
        --ext-location)
            if [ $# -lt 2 ] || [ -z "$2" ]; then echo "--ext-location needs a folder" >&2; exit 2; fi
            EXT_LOCATIONS+=("$2"); shift 2 ;;
        --ext-location=*)
            loc=${1#*=}
            if [ -z "$loc" ]; then echo "--ext-location needs a folder" >&2; exit 2; fi
            EXT_LOCATIONS+=("$loc"); shift ;;
        *)
            # the first positional argument is SECONDS when it is a number; the rest are files
            if [ "$POS" = 0 ] && case "$1" in '' | *[!0-9]*) false ;; *) true ;; esac; then
                SECS=$1
            elif path=$(realpath -e -- "$1" 2> /dev/null); then
                # Wine's drive Z: is the Linux root, so /a/b.prproj is Z:\a\b.prproj
                FILES+=("Z:${path//\//\\}")
            else
                echo "not found: $1" >&2
            fi
            POS=$((POS + 1)); shift ;;
    esac
done

if [ -n "$(prnux_prefix_pids 'Adobe Premiere Pro[.]exe' | head -n 1)" ]; then
    if [ "${PRNUX_RESTART:-0}" = 1 ]; then
        "$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1
        sleep 2
    else
        MSG="Premiere Pro already runs in this prefix. Close it, or run again with PRNUX_RESTART=1."
        [ "${#FILES[@]}" -gt 0 ] && MSG="Premiere Pro already runs: open the project with File > Open Project."
        echo "$MSG" >&2
        command -v notify-send > /dev/null 2>&1 && notify-send "Premiere Pro" "$MSG" 2> /dev/null
        exit 1
    fi
fi
"$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1 || true
sleep 1
# Premiere 2026 hit MissingFonts during startup under tr_TR.
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    tr_TR*)
        if locale -a 2>/dev/null | grep -Eix 'en_US\.utf-?8' >/dev/null; then
            export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
        fi ;;
esac
prnux_env
if [ "$(prnux_vulkan_mode)" = dzn ] && [ ! -f "$VK_ICD_FILENAMES" ]; then
    echo "dzn ICD not found: $VK_ICD_FILENAMES (run install.sh again)" >&2
    exit 1
fi
[ -f "$PP_DIR/Adobe Premiere Pro.exe" ] || { echo "Adobe Premiere Pro.exe not found in $PP_DIR" >&2; exit 1; }

LOGD="$PRNUX_LOG_DIR/premiere_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$LOGD"
echo "$LOGD" > "$PRNUX_LOG_DIR/LATEST"

# Plug-ins and extensions; unsigned CEP extensions need debug mode.
if [ "${#EXT_LOCATIONS[@]}" -gt 0 ]; then
    if ! command -v python3 > /dev/null 2>&1; then echo "--ext-location needs python3" >&2; exit 1; fi
    EXT_LOG="$LOGD/extensions.log"
    if python3 "$HERE/premiere_ext.py" --register "$WINEPREFIX/drive_c/users/${USER:-$(id -un)}" \
            "${EXT_LOCATIONS[@]}" > "$EXT_LOG" 2>&1; then
        cat "$EXT_LOG"
    else
        cat "$EXT_LOG" >&2
        exit 1
    fi
    if grep -q '^extension ' "$EXT_LOG" && ! grep -aq '"PlayerDebugMode"="1"' "$WINEPREFIX/user.reg" 2> /dev/null; then
        REGTMP=$(mktemp)
        {
            printf 'Windows Registry Editor Version 5.00\r\n\r\n'
            for v in 9 10 11 12; do
                printf '[HKEY_CURRENT_USER\\Software\\Adobe\\CSXS.%s]\r\n"PlayerDebugMode"="1"\r\n\r\n' "$v"
            done
        } > "$REGTMP"
        wine regedit /s "$REGTMP" > "$LOGD/cep-debug.log" 2>&1 || true
        rm -f "$REGTMP"
    fi
fi

# Sound: pick a server that answers before Wine opens its audio. Without one Premiere stops at a modal box.
if [ "${PRNUX_AUDIO_CHECK:-1}" = 1 ]; then
    prnux_audio_setup
    case "$PRNUX_AUDIO" in
        ok) echo "audio: $PRNUX_AUDIO_INFO" | tee "$LOGD/audio.log" ;;
        none)
            MSG="no sound server answers (PulseAudio, or PipeWire with pipewire-pulse): Premiere will ask about the audio hardware"
            echo "audio: $MSG" | tee "$LOGD/audio.log" >&2
            command -v notify-send > /dev/null 2>&1 && notify-send "Premiere Pro" "$MSG" 2> /dev/null
            ;;
    esac
fi

# Premiere's settings for Wine (premiere_settings.py says what each one is for). Its settings folders are named after the
# major version: 26.0 for Premiere Pro 2026.
PPV=$(sed -n 's/.*<Data key="ProductVersion">\([0-9][0-9.]*\).*/\1/p' "$PP_DIR/AMT/application.xml" 2> /dev/null | head -n 1)
if command -v python3 > /dev/null 2>&1; then
    python3 "$HERE/premiere_settings.py" "$WINEPREFIX/drive_c/users/${USER:-$(id -un)}" "${PPV:+${PPV%%.*}.0}" \
        > "$LOGD/settings.log" 2>&1 || true
fi

# Wine's X11 driver hands dropped files to Premiere while it handles the drop message, and until that returns the thread
# reads no X events: a dialog opened for the drop ("File Import Failure") takes no input and Premiere stops responding.
# premierenux_drop.so (x11-drop/ in the repository) lets the dialog read X events. ld.so splits LD_PRELOAD at spaces.
PRELOAD=${LD_PRELOAD:-}
DROP_LIB="$PRNUX_HOME/lib/premierenux_drop.so"
if [ "${PRNUX_DROP_FIX:-1}" = 1 ] && [ -f "$DROP_LIB" ]; then
    case "$DROP_LIB" in
        *[[:space:]:]*) echo "premierenux_drop.so is left out: LD_PRELOAD cannot hold the path $DROP_LIB" >&2 ;;
        *) PRELOAD="$DROP_LIB${PRELOAD:+:$PRELOAD}" ;;
    esac
fi

# Priority. KDE and GNOME run every application in a systemd scope of its own, and the kernel shares CPU time (disk time
# too, with the BFQ scheduler) out among the scopes by weight (100 each), whatever the nice values inside them. Next to
# a compiler that kept ten threads busy, Premiere then dropped 798 of 1222 frames while it read a clip from a hard disk;
# with CPUWeight 1000 it dropped none, and none in this scope. MemorySwapMax keeps all but 2 GiB of Premiere in RAM: its idle memory would otherwise go to swap first,
# which costs time when Premiere touches it again, and makes it the application with the most swap, the one that
# systemd-oomd stops when memory and swap run out. systemd 254 and later would expand "${...}" in the command; older ones
# know neither that switch nor ManagedOOMPreference, so they get the three weights and limits alone.
SCOPE=()
if [ "${PRNUX_PRIORITY:-1}" = 1 ] && command -v systemd-run > /dev/null 2>&1; then
    for props in "--expand-environment=no -p CPUWeight=1000 -p IOWeight=1000 -p MemorySwapMax=2G -p ManagedOOMPreference=avoid" \
                 "-p CPUWeight=1000 -p IOWeight=1000 -p MemorySwapMax=2G"; do
        read -r -a opts <<< "$props"
        if timeout 10 systemd-run --user --scope --quiet --collect "${opts[@]}" true > /dev/null 2>&1; then
            SCOPE=(systemd-run --user --scope --quiet --collect --unit="premierenux-$$"
                   --description="Adobe Premiere Pro (PremiereNux)" "${opts[@]}" --)
            break
        fi
    done
    if [ "${#SCOPE[@]}" -gt 0 ]; then
        echo "priority: premierenux-$$.scope with ${opts[*]}" > "$LOGD/priority.log"
    else
        echo "priority: systemd-run --user --scope does not work here, so Premiere has no scope of its own" \
            > "$LOGD/priority.log"
    fi
fi

cd "$PP_DIR" || exit 1
if [ "$SECS" -gt 0 ]; then
    timeout -s TERM "$SECS" "${SCOPE[@]}" env LD_PRELOAD="$PRELOAD" wine "Adobe Premiere Pro.exe" "${FILES[@]}" \
        > "$LOGD/out.log" 2> "$LOGD/err.log" < /dev/null
    rc=$?
else
    "${SCOPE[@]}" env LD_PRELOAD="$PRELOAD" wine "Adobe Premiere Pro.exe" "${FILES[@]}" \
        > "$LOGD/out.log" 2> "$LOGD/err.log" < /dev/null &
    premiere_pid=$!
    panel_pid=
    if [ -n "${DISPLAY:-}" ] && [ "${PRNUX_PANEL_FIX:-1}" = 1 ] && python3 -c 'import Xlib' > /dev/null 2>&1; then
        python3 "$HERE/premiere_panels.py" "$premiere_pid" > "$LOGD/panels.log" 2>&1 &
        panel_pid=$!
    fi
    wait "$premiere_pid"
    rc=$?
    if [ -n "$panel_pid" ]; then
        kill "$panel_pid" 2> /dev/null || true
        wait "$panel_pid" 2> /dev/null || true
    fi
fi
echo "rc=$rc" > "$LOGD/rc"
"$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1 || true
echo "log directory: $LOGD (rc=$rc)"
