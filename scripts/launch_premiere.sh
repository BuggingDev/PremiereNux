#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Starts Adobe Premiere Pro under Wine. Logs go to $PRNUX_LOG_DIR/premiere_<time>/ (the folder name is also in
# $PRNUX_LOG_DIR/LATEST). PRNUX_WINEDEBUG=... turns Wine's debug channels on; PRNUX_RESTART=1 stops a running copy first.
# Before the start premiere_settings.py writes the settings Premiere needs under Wine (PRNUX_PREMIERE_SETTINGS=0 leaves
# them alone, PRNUX_SCR_DIALOG=1 keeps the System Compatibility Report at start). Beside Premiere premiere_panels.py
# moves empty popup windows out of the way (PRNUX_PANEL_FIX=0 turns that off). Wine loads premierenux_drop.so, which lets a
# dialog that Premiere opens for dropped files take clicks and keys (PRNUX_DROP_FIX=0 leaves it out).
#
#   launch_premiere.sh [SECONDS]    stop Premiere after SECONDS (default 0: no limit)
set -u
# DXVK: a queue of one frame, no wait for the vertical blank, and Direct3D names the NVIDIA GPU as what it is (DXVK can
# report it as an AMD one). A DXVK_CONFIG from the environment replaces this.
export DXVK_CONFIG="${DXVK_CONFIG:-dxgi.maxFrameLatency = 1; dxgi.syncInterval = 0; dxgi.hideNvidiaGpu = False}"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
SECS=${1:-0}

if [ -n "$(prnux_prefix_pids 'Adobe Premiere Pro[.]exe' | head -n 1)" ]; then
    if [ "${PRNUX_RESTART:-0}" = 1 ]; then
        "$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1
        sleep 2
    else
        echo "Premiere Pro already runs in this prefix. Close it, or run again with PRNUX_RESTART=1." >&2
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

cd "$PP_DIR" || exit 1
if [ "$SECS" -gt 0 ]; then
    LD_PRELOAD=$PRELOAD timeout -s TERM "$SECS" wine "Adobe Premiere Pro.exe" > "$LOGD/out.log" 2> "$LOGD/err.log" < /dev/null
    rc=$?
else
    LD_PRELOAD=$PRELOAD wine "Adobe Premiere Pro.exe" > "$LOGD/out.log" 2> "$LOGD/err.log" < /dev/null &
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
