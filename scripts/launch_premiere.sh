#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Starts Adobe Premiere Pro under Wine. Logs go to $PRNUX_LOG_DIR/premiere_<time>/ (the folder name is also in
# $PRNUX_LOG_DIR/LATEST). PRNUX_WINEDEBUG=... turns Wine's debug channels on; PRNUX_RESTART=1 stops a running copy first.
# Before the start premiere_settings.py writes the settings Premiere needs under Wine (PRNUX_PREMIERE_SETTINGS=0 leaves
# them alone, PRNUX_SCR_DIALOG=1 keeps the System Compatibility Report at start), and premiere_extensions.py checks the
# extension panels and UXP plug-ins: PlayerDebugMode for extensions without a signature (PRNUX_EXT_CHECK=0 leaves the
# check out). Beside Premiere a helper lowers abandoned popups (PRNUX_PANEL_FIX=0 turns that
# off). Wine loads premierenux_drop.so, which lets a dialog that Premiere opens for dropped files take clicks and keys,
# and the eyedroppers take colors from the screen on Xwayland (PRNUX_DROP_FIX=0 leaves it out, PRNUX_SCREEN_READ=0 only
# the latter). Premiere runs in a systemd scope of its own that comes first for CPU and disk time and keeps it in memory
# (PRNUX_PRIORITY=0 leaves it out), and the native helper (fallback premiere_latency.py) gives its interface, playback, display and audio threads a
# short time slice (PRNUX_THREAD_HINTS=0 leaves that out). PRNUX_AUDIO_LATENCY=MS asks the sound server for a buffer of
# MS milliseconds (as PULSE_LATENCY_MSEC does). Under a tr_TR locale Premiere runs with en_US.UTF-8 (PRNUX_LOCALE_FIX=0
# keeps tr_TR). Wine draws through its X11 driver, on Xwayland under a Wayland desktop; PRNUX_DISPLAY=wayland takes
# Wine's Wayland driver, and with no X server it is taken anyway (display.log in the log folder says which). The drop
# library, the present layer, the popup helper and the media worker belong to the X11 driver and stay off with the
# Wayland one.
#
#   launch_premiere.sh [SECONDS] [--ext-location DIR]... [--home | FILE...]
#
# SECONDS stops Premiere after that many seconds (default 0: no limit). FILE is a project (or media) for Premiere to
# open, as the menu entry passes a .prproj that is opened from the file manager. --ext-location DIR (repeatable) links
# plug-ins, CEP extensions and their data from DIR (a Windows root or a folder in it) into the prefix; the links stay.
set -u
# DXVK: a queue of one frame, no wait for the vertical blank, and Direct3D names the NVIDIA GPU as what it is (DXVK can
# report it as an AMD one). A DXVK_CONFIG from the environment replaces this.
export DXVK_CONFIG="${DXVK_CONFIG:-dxgi.maxFrameLatency = 1; dxgi.syncInterval = 0; dxgi.hideNvidiaGpu = False}"
case ${BASH_SOURCE[0]} in
    /*) HERE=${BASH_SOURCE[0]%/*} ;;
    *) HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) ;;
esac
. "$HERE/common.sh"
# Desktop entries and NuxApps share one network policy. Apply it before
# starting Wine so a new wineserver and all editor children inherit it.
if [ -e "$WINEPREFIX/.nuxapps-premiere.offline" ] && [ "${NUX_NETWORK_MODE:-}" != offline ]; then
    net="$HOME/.local/share/nuxapps/nux-run"
    if [ ! -x "$net" ]; then
        echo "Offline mode requires the NuxApps network helper. Open NuxApps first." >&2
        exit 125
    fi
    exec "$net" offline "$BASH" "${BASH_SOURCE[0]}" "$@"
fi
notify_user() {
    if [ "${PRNUX_NOTIFY:-1}" = 1 ] && command -v notify-send >/dev/null; then
        timeout 2 notify-send "Premiere Pro" "$1" 2>/dev/null || true
    fi
}
launch_error() {
    echo "$1" >&2
    notify_user "$1"
    exit "${2:-1}"
}
# One local C helper handles timer slack, CPU wake-up and thread scheduling.
# Older installations keep the Python paths until a native build is available.
latency_helper="$PRNUX_HOME/lib/premierenux-latency"
if [ "${PRNUX_NATIVE_LATENCY:-1}" != 1 ] || [ ! -x "$latency_helper" ]; then latency_helper=; fi
# Timer slack: Linux lets a timer of an ordinary thread fire up to 50 us late, to group wake-ups. The launcher sets 1 ns
# for itself (prctl PR_SET_TIMERSLACK) and runs again, and the wineserver, Premiere and every process they start inherit
# it: a thread that sleeps 2 ms woke 54 us late at the median, 1 ns slack 4 us (docs/performance.md).
# PRNUX_TIMER_SLACK_NS=0 leaves the kernel's default.
case "${PRNUX_TIMER_SLACK_NS:-1}" in
    0 | '' | *[!0-9]*) ;;
    *)
        if [ -z "${PRNUX_TIMER_SLACK_SET:-}" ] && [ -n "$latency_helper" ]; then
            export PRNUX_TIMER_SLACK_SET="${PRNUX_TIMER_SLACK_NS:-1}"
            exec "$latency_helper" timer "$PRNUX_TIMER_SLACK_SET" "$BASH" "${BASH_SOURCE[0]}" "$@"
        elif [ -z "${PRNUX_TIMER_SLACK_SET:-}" ] && command -v python3 > /dev/null 2>&1; then
            export PRNUX_TIMER_SLACK_SET="${PRNUX_TIMER_SLACK_NS:-1}"
            exec python3 -I -c 'import ctypes, os, sys
ctypes.CDLL(None, use_errno=True).prctl(29, int(os.environ["PRNUX_TIMER_SLACK_SET"]), 0, 0, 0)
os.execv(sys.argv[1], sys.argv[1:])' "$BASH" "${BASH_SOURCE[0]}" "$@"
        fi ;;
esac
# Hold a shared lock across launch and playback so a plug-in installer cannot
# exchange the prefix underneath a live Wine session.
plugin_lock=
session_lock=
if command -v flock >/dev/null && [ -d "$WINEPREFIX" ]; then
    lock_prefix=$(realpath -e -- "$WINEPREFIX") || launch_error "Cannot open $WINEPREFIX"
    if ! exec {plugin_lock}>>"$lock_prefix.plugins.lock" || ! flock -sn "$plugin_lock"; then
        launch_error "This prefix is busy. Wait for the installation or update to finish."
    fi
fi
if [[ ${PRNUX_COMPOSER:-1} == 1 && -z ${PRNUX_COMPOSER_ACTIVE:-} && -f $PRNUX_HOME/composer/composer.py ]]; then
    exec python3 -I "$PRNUX_HOME/composer/composer.py" premiere "$BASH" "$HERE/launch_premiere.sh" "$@"
fi
SECS=0
POS=0
EXT_LOCATIONS=()
FILES=()
HOME_MODE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --ext-location)
            if [ $# -lt 2 ] || [ -z "$2" ]; then echo "--ext-location needs a folder" >&2; exit 2; fi
            EXT_LOCATIONS+=("$2"); shift 2 ;;
        --ext-location=*)
            loc=${1#*=}
            if [ -z "$loc" ]; then echo "--ext-location needs a folder" >&2; exit 2; fi
            EXT_LOCATIONS+=("$loc"); shift ;;
        --home)
            HOME_MODE=1; shift ;;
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
# A local project goes straight to the editing workspace, skipping the Home screen. An explicit file wins.
# Never turn a missing path or a timed diagnostic run into an implicit project open.
if [ "$POS" = 0 ] && [ "$HOME_MODE" = 0 ] && [ "$SECS" = 0 ]; then
    case "${PRNUX_START_PROJECT:-}" in
        /*.[pP][rR][pP][rR][oO][jJ])
            if [ -f "$PRNUX_START_PROJECT" ] && [ -r "$PRNUX_START_PROJECT" ]; then
                if path=$(realpath -e -- "$PRNUX_START_PROJECT" 2> /dev/null); then
                    FILES+=("Z:${path//\//\\}")
                fi
            fi ;;
    esac
fi

[ -f "$PP_DIR/Adobe Premiere Pro.exe" ] || launch_error "Adobe Premiere Pro.exe not found in $PP_DIR"
for tool in wine wineserver; do
    [ -x "$WINE_BIN_DIR/$tool" ] || launch_error "Missing Wine runner at $WINE_BIN_DIR/$tool. Run install.sh again."
done
# NuxFX and Premiere can run side by side. Never tear down their shared wineserver.
shared=0
if [ -f "$WINEPREFIX/.nuxfx-shared" ]; then
    shared=1
    [ "${PRNUX_RESTART:-0}" != 1 ] || launch_error "Close Premiere before restarting it in a shared prefix."
fi
# The process does not exist yet during startup. Serialize even that interval,
# before another shortcut can stop the first launcher's wineserver.
if [ -n "${plugin_lock:-}" ]; then
    exec {session_lock}<"$WINEPREFIX" || launch_error "Cannot open $WINEPREFIX"
    if ! flock -n "$session_lock"; then
        if [ "${PRNUX_RESTART:-0}" = 1 ] && [ -n "$(prnux_prefix_pids 'Adobe Premiere Pro[.]exe' | head -n 1)" ]; then
            "$WINE_BIN_DIR/wineserver" -k >/dev/null 2>&1 || true
            flock -w 8 "$session_lock" || launch_error "The previous Premiere session is still closing."
        else
            launch_error "Premiere Pro is starting or already running. Open projects with File > Open Project."
        fi
    fi
fi
loader_dir=
cleanup_session() {
    if [ -n "$loader_dir" ]; then
        unlink "$loader_dir/app" 2>/dev/null || true
        rmdir "$loader_dir" 2>/dev/null || true
    fi
    if [ -n "${session_lock:-}" ]; then flock -u "$session_lock"; fi
    if [ -n "${plugin_lock:-}" ]; then flock -u "$plugin_lock"; fi
}
trap cleanup_session EXIT
if [ "${PRNUX_RESTART:-0}" != 1 ] && [ -n "$(prnux_prefix_pids 'Adobe Premiere Pro[.]exe' | head -n 1)" ]; then
    launch_error "Premiere Pro already runs in this prefix. Open projects with File > Open Project."
fi
[ -d "$PRNUX_LOG_DIR" ] || mkdir -p -- "$PRNUX_LOG_DIR" || launch_error "Cannot create $PRNUX_LOG_DIR"
printf -v stamp '%(%Y%m%d_%H%M%S)T' -1
LOGD=$(mktemp -d "$PRNUX_LOG_DIR/premiere_${stamp}_XXXXXX") ||
    launch_error "Cannot write logs in $PRNUX_LOG_DIR"
if ! printf '%s\n' "$LOGD" > "$LOGD/LATEST" || ! mv -fT -- "$LOGD/LATEST" "$PRNUX_LOG_DIR/LATEST"; then
    launch_error "Cannot update $PRNUX_LOG_DIR/LATEST"
fi
# A wineserver that is left in the prefix (or the one of a copy to restart) stops first, and the start waits for its end
# in place of a fixed second; with none (the usual case) there is nothing to wait for.
if [ "$shared" = 0 ] && "$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1; then
    timeout 8 "$WINE_BIN_DIR/wineserver" -w > /dev/null 2>&1 || {
        launch_error "The wineserver of $WINEPREFIX did not stop within 8 s."
    }
fi
# Wine scans the prefix fonts on first start. Premiere uses Tahoma for small
# panel labels as well as menus. The runner disables smoothing at those sizes.
export PRNUX_UI_TEXT="${PRNUX_UI_TEXT:-1}"
fonts="$WINEPREFIX/drive_c/windows/Fonts"
if [[ $PRNUX_UI_TEXT != 1 || ! -f "$fonts/tahoma.ttf" || ! -f "$fonts/tahomabd.ttf" ]]; then
    font_helper="$PRNUX_HOME/lib/premierenux-fonts"
    if [ "${PRNUX_NATIVE_LAUNCH:-1}" = 1 ] && [ -x "$font_helper" ] &&
            [ ! "$HERE/ui_fonts.py" -nt "$font_helper" ] &&
            "$font_helper" "$WINE_BIN_DIR" "$WINEPREFIX" "$PRNUX_UI_TEXT"; then
        :
    elif command -v python3 >/dev/null && [ -f "$HERE/ui_fonts.py" ]; then
        python3 -I "$HERE/ui_fonts.py" "$WINE_BIN_DIR" "$WINEPREFIX" "$PRNUX_UI_TEXT" ||
            echo "Could not update Wine font smoothing" >&2
    fi
fi
case "${PRNUX_AUDIO_LATENCY:-}" in
    '' | *[!0-9]*) ;;
    *) export PULSE_LATENCY_MSEC="${PULSE_LATENCY_MSEC:-$PRNUX_AUDIO_LATENCY}" ;;
esac
# en_US.UTF-8 in place of a tr_TR locale (prnux_locale_fix in common.sh says why; PRNUX_LOCALE_FIX=0 keeps tr_TR)
LOCALE_FIX=$(prnux_locale_fix)
[ -n "$LOCALE_FIX" ] && export LANG="$LOCALE_FIX" LC_ALL="$LOCALE_FIX"
WAYLAND_SESSION=${WAYLAND_DISPLAY:-} # prnux_env takes it away for the X11 driver
prnux_env
if [ "$(prnux_vulkan_mode)" = dzn ] && [ ! -f "$VK_ICD_FILENAMES" ]; then
    launch_error "dzn ICD not found: $VK_ICD_FILENAMES (run install.sh again)"
fi

# The display driver that prnux_env chose (prnux_display_mode in common.sh). Wine 11.17's Wayland driver takes no drops;
# the one of wine-speed/ does, and is known by a message in it.
DISPLAY_MODE=$(prnux_display_mode)
if [ "$DISPLAY_MODE" = wayland ]; then
    WL_SOCKET=$(prnux_wayland_socket) || WL_SOCKET="${WAYLAND_DISPLAY:-wayland-0}, not found"
    if LC_ALL=C grep -qaF 'the source sent no data within' "$WINE_BIN_DIR/../lib/wine/x86_64-unix/winewayland.so" \
            2> /dev/null; then
        if LC_ALL=C grep -qaF -- '-> frame %u' "$WINE_BIN_DIR/../lib/wine/x86_64-unix/winewayland.so"; then
            echo "display: Wayland ($WL_SOCKET), Wine's Wayland driver with the drag and drop and the window frames" \
                "of wine-speed/"
        else
            echo "display: Wayland ($WL_SOCKET), Wine's Wayland driver with the drag and drop of wine-speed/; an" \
                "earlier one, which draws its own title bars (install.sh puts the new one in)"
        fi
    else
        echo "display: Wayland ($WL_SOCKET), Wine's Wayland driver; this runner's driver takes no drops" \
            "(install.sh puts the one of wine-speed/ in)"
    fi
else
    echo "display: X11 (${DISPLAY:-none}), Wine's X11 driver${WAYLAND_SESSION:+ on Xwayland}"
fi > "$LOGD/display.log"

# Plug-ins and extensions linked from --ext-location folders. One that cannot be linked (a real folder of that name in
# the prefix, a missing source) is reported, and Premiere starts with the others.
EXT_LOG="$LOGD/extensions.log"
if [ "${#EXT_LOCATIONS[@]}" -gt 0 ]; then
    if ! command -v python3 > /dev/null 2>&1; then echo "--ext-location needs python3" >&2; exit 1; fi
    if python3 "$HERE/premiere_ext.py" --register "$WINEPREFIX/drive_c/users/${USER:-$(id -un)}" \
            "${EXT_LOCATIONS[@]}" > "$EXT_LOG" 2>&1; then
        cat "$EXT_LOG"
    else
        cat "$EXT_LOG" >&2
        echo "--ext-location: not everything was linked (above); Premiere starts anyway" >&2
    fi
fi
# Extension panels (CEP) and UXP plug-ins (premiere_extensions.py says what CEP and UXP load). CEP opens an extension
# without a signature, or one whose files differ from its signature, only with PlayerDebugMode: the check turns it on
# (regedit) when such an extension is there, or CEP refused one at the last start, and it is off. A UXP plug-in that the
# user's list of UXP plug-ins leaves out is entered in it. extensions.log in the log folder has a line for each one; a
# signature is read again only after a file of the extension changed (PRNUX_EXT_CHECK=0 leaves the check out).

# Premiere's menu bar is a Windows menu that Wine draws in the prefix's system colors, a white band over the dark
# interface, and a window that Premiere leaves for Windows to fill shows the white window color (a strip under the
# Program monitor): dark_menu.py gives both Premiere's dark grey, and the menus flat drop-downs. Windows' own dialogs
# (Import, message boxes) get a dark face, on which their light labels show (PRNUX_DARK_MENU=0 leaves the colors as
# they are). regedit runs only when user.reg has other values.

# Premiere's settings for Wine (premiere_settings.py says what each one is for). Its settings folders are named after the
# major version: 26.0 for Premiere Pro 2026, 27.0 for 2027. The sound output gets 20 ms of latency with the winmm.dll and
# winepulse.so of wine-speed/, which give buffers back as soon as they have played, and 30 ms with others.
prepared_types=
if command -v python3 > /dev/null 2>&1; then
    user_dir="$WINEPREFIX/drive_c/users/${USER:-$(id -un)}"
    prepare="$PRNUX_HOME/lib/premierenux-prepare"
    # A scripts-only update may have changed the compiled defaults.
    for source in dark_menu premiere_settings prepare_media premiere_extensions launch_prepare; do
        if [ "$HERE/$source.py" -nt "$prepare" ]; then prepare=; break; fi
    done
    # Only the unchanged case returns success. All writes, including CEP
    # and UXP updates, remain in the regular preparation routines.
    if [ "${PRNUX_NATIVE_LAUNCH:-1}" = 1 ] && [ -x "$prepare" ] &&
            prepared_types=$("$prepare" "$user_dir" auto 2>> "$LOGD/prepare.log"); then
        echo 'native: settings already prepared' >> "$LOGD/prepare.log"
        if [ "${PRNUX_EXT_CHECK:-1}" = 1 ]; then
            echo "extensions: none apart from Premiere's own" >> "$EXT_LOG"
        fi
        if [ "${PRNUX_DARK_MENU:-1}" = 1 ]; then : > "$LOGD/menu.log"; fi
        : > "$LOGD/settings.log"
    else
        MME_MS=30
        if LC_ALL=C grep -qa 'due back by the audio clock' "$WINE_BIN_DIR/../lib/wine/x86_64-windows/winmm.dll" 2> /dev/null &&
           LC_ALL=C grep -qa 'steady clock offset' "$WINE_BIN_DIR/../lib/wine/x86_64-unix/winepulse.so" 2> /dev/null; then
            MME_MS=20
        fi
        prepared_types=$(python3 -IB "$HERE/launch_prepare.py" "$LOGD" "$user_dir" "$MME_MS" \
            2>> "$LOGD/prepare.log") || prepared_types=
    fi
    if [ -s "$LOGD/cep.reg" ]; then
        wine regedit /s "$LOGD/cep.reg" >> "$EXT_LOG" 2>&1 || echo "CEP: regedit failed" >> "$EXT_LOG"
        rm -f "$LOGD/cep.reg"
    fi
    if [ -s "$LOGD/menu.reg" ]; then
        wine regedit /s "$LOGD/menu.reg" >> "$LOGD/menu.log" 2>&1 && echo "menu: dark menu and window colors, flat menus set" >> "$LOGD/menu.log"
        rm -f "$LOGD/menu.reg"
    fi
fi

# Sound: pick a server that answers before Wine opens its audio. Without one Premiere stops at a modal box.
if [ "${PRNUX_AUDIO_CHECK:-1}" = 1 ]; then
    prnux_audio_setup
    case "$PRNUX_AUDIO" in
        ok)
            echo "audio: $PRNUX_AUDIO_INFO" > "$LOGD/audio.log"
            echo "audio: $PRNUX_AUDIO_INFO"
            ;;
        none)
            MSG="no sound server answers (PulseAudio, or PipeWire with pipewire-pulse): Premiere will ask about the audio hardware"
            echo "audio: $MSG" | tee "$LOGD/audio.log" >&2
            notify_user "$MSG"
            ;;
    esac
fi

# A wrapper can opt in for a dedicated local projects directory. No disk crawl.
mask_cache() {
    [ -n "${PRNUX_MASK_ROOT:-}" ] && [ "$SECS" = 0 ] || return 0
    local cache="$PRNUX_HOME/backups/object-masks"
    [ "$1" != restore ] || [ -d "$cache" ] || return 0
    python3 -I "$HERE/mask_cache.py" "$1" "$PRNUX_MASK_ROOT" "$cache" >> "$LOGD/masks.log" 2>&1 || true
}
mask_cache restore

# Wine's X11 driver hands dropped files to Premiere while it handles the drop message, and until that returns the thread
# reads no X events: a dialog opened for the drop ("File Import Failure") takes no input and Premiere stops responding.
# premierenux_drop.so (x11-drop/ in the repository) lets the dialog read X events, and mends file lists with LF line
# ends. The Wayland driver of wine-speed/ needs neither. On Xwayland the X11 driver reads the screen as black, so every
# color that Premiere's eyedroppers took was black; the library has the read get the X windows on the screen
# (PRNUX_SCREEN_READ=0 leaves that out). ld.so splits LD_PRELOAD at spaces.
PRELOAD=${LD_PRELOAD:-}
export PRNUX_STRIP_FIX="${PRNUX_STRIP_FIX:-1}"
# Neither LD_PRELOAD nor XDG_DATA_DIRS supports escaping separators.
# Keep a private link for the lifetime of the session, including Wine children.
loader_home=$PRNUX_HOME
if [[ $DISPLAY_MODE == x11 && $PRNUX_HOME == *[[:space:]:]* ]]; then
    if loader_dir=$(mktemp -d /tmp/premierenux-loader.XXXXXXXX) &&
            ln -s -- "$PRNUX_HOME" "$loader_dir/app"; then
        loader_home=$loader_dir/app
    else
        echo "Cannot create a temporary path for the X11 helpers" >&2
    fi
fi
DROP_LIB="$loader_home/lib/premierenux_drop.so"
if [ "${PRNUX_DROP_FIX:-1}" = 1 ] && [ "$DISPLAY_MODE" = x11 ] && [ -f "$DROP_LIB" ]; then
    case "$DROP_LIB" in
        *[[:space:]:]*) echo "premierenux_drop.so is left out: LD_PRELOAD cannot hold the path $DROP_LIB" >&2 ;;
        *) PRELOAD="$DROP_LIB${PRELOAD:+:$PRELOAD}" ;;
    esac
fi
# Premiere takes a new pinned buffer from CUDA for each frame it shows and uploads the frame to OpenGL from plain memory.
# Both are slow for large frames. premierenux_frames.so (frame-buffers/ in the repository) hands the last buffers out
# again and uploads through buffer objects (docs/performance.md, "Large frames on their way to the monitor").
export PRNUX_CUDA_CACHE="${PRNUX_CUDA_CACHE:-1}" PRNUX_GL_UPLOAD="${PRNUX_GL_UPLOAD:-1}"
FRAMES_LIB="$loader_home/lib/premierenux_frames.so"
if [ "$PRNUX_CUDA_CACHE$PRNUX_GL_UPLOAD" != 00 ] && [ -f "$FRAMES_LIB" ] && [ -f "$WINEPREFIX/drive_c/windows/system32/nvcuda.dll" ]; then
    case "$FRAMES_LIB" in
        *[[:space:]:]*) echo "premierenux_frames.so is left out: LD_PRELOAD cannot hold the path $FRAMES_LIB" >&2 ;;
        *) PRELOAD="$FRAMES_LIB${PRELOAD:+:$PRELOAD}" ;;
    esac
fi
# On AMD GPUs Premiere's OpenCL renderer can run on the GPU through Mesa's Rusticl. GPUSniffer.exe rejects Rusticl
# because its platform vendor is "Mesa/X.org"; premierenux_opencl.so (opencl/ in the repository) reports the platform
# as AMD's OpenCL 2.0, and the device under it stays the real AMD GPU. The projects the launcher opens get the OpenCL
# renderer set (premiere_renderer.py), since Premiere saves the renderer in the project file.
# PRNUX_OPENCL=0 leaves the shim out, PRNUX_OPENCL_RENDERER=0 leaves project files alone.
OPENCL_LIB="$loader_home/lib/premierenux_opencl.so"
opencl_on=0
if [ "${PRNUX_OPENCL:-1}" = 0 ]; then
    echo "opencl: the OpenCL platform shim is off (PRNUX_OPENCL=0)" > "$LOGD/opencl.log"
elif ! prnux_amd_gpu; then
    :
elif [ ! -f "$OPENCL_LIB" ]; then
    echo "opencl: no $OPENCL_LIB (install.sh builds it with a C compiler)" > "$LOGD/opencl.log"
else
    case "$OPENCL_LIB" in
        *[[:space:]:]*) echo "premierenux_opencl.so is left out: LD_PRELOAD cannot hold the path $OPENCL_LIB" >&2 ;;
        *)
            PRELOAD="$PRELOAD${PRELOAD:+:}$OPENCL_LIB"
            opencl_on=1
            echo "opencl: AMD platform strings for Rusticl ($OPENCL_LIB)" > "$LOGD/opencl.log"
            ;;
    esac
fi
if [ "$opencl_on" = 1 ] && [ "${#FILES[@]}" -gt 0 ] && [ "${PRNUX_OPENCL_RENDERER:-1}" != 0 ] &&
        [ -f "$HERE/premiere_renderer.py" ] && command -v python3 > /dev/null 2>&1; then
    for file in "${FILES[@]}"; do
        case "${file,,}" in
            *.prproj)
                project=${file#Z:}
                project=${project//\\//}
                python3 -I "$HERE/premiere_renderer.py" "$project" >> "$LOGD/opencl.log" 2>&1 || true ;;
        esac
    done
fi

# A window that DXVK or vkd3d-proton shows inside another one (a child window, as Premiere's monitors are on the DirectX
# display path) gets its Vulkan images through an X window off the screen: Wine copies each one right after the present,
# and the X server sometimes draws the new image there only after that copy, so the frame shows with the next present,
# or not at all. The Vulkan layer of vk-present/ has such a present return once the image is there
# (docs/performance.md, "Frames on time"). The loader finds it in XDG_DATA_DIRS.
PRESENT_SHARE="$loader_home/share"
if [ "${PRNUX_PRESENT_FIX:-1}" != 1 ]; then
    echo "present: the layer is off (PRNUX_PRESENT_FIX=${PRNUX_PRESENT_FIX})" > "$LOGD/present.log"
elif [ "$DISPLAY_MODE" != x11 ]; then
    echo "present: the layer is for Wine's X11 driver, and Premiere runs on the Wayland one" > "$LOGD/present.log"
elif [ ! -f "$PRESENT_SHARE/vulkan/implicit_layer.d/premierenux_present.json" ]; then
    echo "present: no layer in $PRESENT_SHARE (install.sh builds it with a C compiler)" > "$LOGD/present.log"
else
    case "$PRESENT_SHARE" in
        *:*) echo "present: XDG_DATA_DIRS cannot hold the path $PRESENT_SHARE" > "$LOGD/present.log" ;;
        *)
            export XDG_DATA_DIRS="$PRESENT_SHARE:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}" PREMIERENUX_PRESENT=1
            echo "present: layer premierenux_present ($PRESENT_SHARE/vulkan/implicit_layer.d)" > "$LOGD/present.log" ;;
    esac
fi

# Priority. KDE and GNOME run every application in a systemd scope of its own, and the kernel shares CPU time (disk time
# too, with the BFQ scheduler) out among the scopes by weight (100 each), whatever the nice values inside them. Next to
# a compiler that kept ten threads busy, Premiere then dropped 798 of 1222 frames while it read a clip from a hard disk;
# with CPUWeight 1000 it dropped none, and none in this scope. MemorySwapMax keeps all but 2 GiB of Premiere in RAM: its idle memory would otherwise go to swap first,
# which costs time when Premiere touches it again, and makes it the application with the most swap, the one that
# systemd-oomd stops when memory and swap run out. systemd 254 and later would expand "${...}" in the command; older ones
# know neither that switch nor ManagedOOMPreference, so they get the three weights and limits alone. When the kernel's
# OOM killer ends one process of a scope, systemd stops the whole scope (DefaultOOMPolicy=stop): BCC Particle Illusion's
# window, a program of its own, grew to 15 GB and took Premiere down with it. OOMPolicy=continue keeps the rest running.
SCOPE=()
weights="-p CPUWeight=1000 -p IOWeight=1000 -p MemorySwapMax=2G"
protection=
if [ -f "$WINEPREFIX/drive_c/windows/system32/prnux-video.dll" ] && [ "${PRNUX_NVDEC:-1}" = 1 ]; then
    export PRNUX_NVDEC=1
    # Decoding, conversion, display and sound all share this scope. Bias
    # it towards short playback deadlines when other scopes saturate the
    # machine. MemoryLow is soft reclaim protection, not a reservation.
    weights="-p CPUWeight=10000 -p IOWeight=4000 -p MemorySwapMax=2G"
    if [ -r /proc/meminfo ] && awk '/^MemTotal:/ { large = $2 >= 30 * 1024 * 1024 } END { exit !large }' /proc/meminfo; then
        protection="-p MemoryLow=10G"
    fi
fi
if [ "${PRNUX_PRIORITY:-1}" = 1 ] && command -v systemd-run > /dev/null 2>&1; then
    for props in "--expand-environment=no $weights $protection -p ManagedOOMPreference=avoid -p OOMPolicy=continue" \
                 "--expand-environment=no $weights -p ManagedOOMPreference=avoid" \
                 "$weights"; do
        read -r -a opts <<< "$props"
        if timeout -k 1 2 systemd-run --user --scope --quiet --collect "${opts[@]}" true > /dev/null 2>&1; then
            SCOPE=(systemd-run --user --scope --quiet --collect --unit="premierenux-$$"
                   --description="Adobe Premiere Pro (PremiereNux)" "${opts[@]}" --)
            break
        else
            # Older versions reject unsupported properties immediately. A hung
            # user manager will not respond to simpler properties either.
            case $? in 124|137) break ;; esac
        fi
    done
    if [ "${#SCOPE[@]}" -gt 0 ]; then
        echo "priority: premierenux-$$.scope with ${opts[*]}" > "$LOGD/priority.log"
    else
        echo "priority: systemd-run --user --scope does not work here, so Premiere has no scope of its own" \
            > "$LOGD/priority.log"
    fi
fi
# Deep idle states: while Premiere runs, the native helper (fallback cpu_latency.py) keeps a request on /dev/cpu_dma_latency that holds every core in
# the idle states that wake up within PRNUX_CPU_WAKE_US microseconds (default 0: polling alone, the shortest wake-up and
# the most power; 2 also allows C1E on Intel; off leaves them). A thread that sleeps 2 ms woke 10 us late at the 99th
# percentile with this and the timer slack, 100 to 650 us without (docs/performance.md).
cpu_pid=
# For an untimed launch the thread watcher can own the same QoS descriptor.
native_watch=0
if [ -n "$latency_helper" ] && [ "$SECS" = 0 ] && [ "${PRNUX_THREAD_HINTS:-1}" = 1 ]; then
    native_watch=1
fi
if [ -n "${PRNUX_TIMER_SLACK_SET:-}" ]; then echo "cpu: timer slack ${PRNUX_TIMER_SLACK_SET} ns for Premiere's processes"
else echo "cpu: the kernel's timer slack (PRNUX_TIMER_SLACK_NS=${PRNUX_TIMER_SLACK_NS:-1})"; fi > "$LOGD/cpu.log"
case "${PRNUX_CPU_WAKE_US:-0}" in
    '' | *[!0-9]*) echo "cpu: the CPUs keep their deep idle states (PRNUX_CPU_WAKE_US=${PRNUX_CPU_WAKE_US:-})" \
                       >> "$LOGD/cpu.log" ;;
    *)
        if [ -n "$latency_helper" ]; then
            if [ "$native_watch" = 0 ]; then
                "$latency_helper" hold "$$" "${PRNUX_CPU_WAKE_US:-0}" >> "$LOGD/cpu.log" 2>&1 &
                cpu_pid=$!
            fi
        elif command -v python3 > /dev/null 2>&1; then
            python3 -I "$HERE/cpu_latency.py" "${PRNUX_CPU_WAKE_US:-0}" "$$" >> "$LOGD/cpu.log" 2>&1 &
            cpu_pid=$!
        fi ;;
esac
# wine-speed/'s gdiplus.dll hands what GDI drew to the screen every PRNUX_SURFACE_FLUSH_MS ms (its own default is 2):
# 1 ms showed a test program's frames 0.8 to 1.0 ms after the drawing in place of 1.3 to 1.7 (median), for 2 to 3 ms
# more CPU time per second (docs/performance.md, "Drawing by GDI").
export PRNUX_SURFACE_FLUSH_MS="${PRNUX_SURFACE_FLUSH_MS:-1}"
# Wine waits on events, mutexes and semaphores in the kernel when it can open /dev/ntsync (Linux 6.14 and newer, module
# ntsync), else each wait is a round trip to the wineserver (docs/performance.md, "Waiting and scheduling").
if [ -r /dev/ntsync ]; then echo "sync: ntsync (/dev/ntsync)" > "$LOGD/sync.log"
else echo "sync: through the wineserver (no /dev/ntsync: sudo modprobe ntsync, or install.sh)" > "$LOGD/sync.log"; fi

# Premiere's Import (Wine's file dialog with wine-speed/comdlg32-import.patch) also lists the files that Premiere does
# not import itself (WebM, FLAC, Opus, ASS, SVG, ...; prepare_media.py --types) and returns editing copies of the ones
# chosen, which prepare_media.py makes in PRNUX_MEDIA_OUTPUT, else in $PRNUX_HOME/editing-copies (docs/media.md,
# "Files that Premiere does not import"). PRNUX_IMPORT_CONVERT=0 leaves the dialog as it is.
if [ "${PRNUX_IMPORT_CONVERT:-1}" = 0 ]; then
    unset PRNUX_IMPORT_CONVERT PRNUX_IMPORT_TYPES
    echo "import: Premiere's Import lists the files that Premiere imports itself (PRNUX_IMPORT_CONVERT=0)" \
        > "$LOGD/import.log"
elif command -v ffmpeg > /dev/null 2>&1 && command -v ffprobe > /dev/null 2>&1 &&
        [ -n "$prepared_types" ]; then
    PRNUX_IMPORT_TYPES=$prepared_types
    export PRNUX_IMPORT_CONVERT="$HERE/import_media.sh" PRNUX_IMPORT_TYPES
    echo "import: editing copies of ${PRNUX_IMPORT_TYPES//;/ } in ${PRNUX_MEDIA_OUTPUT:-$PRNUX_HOME/editing-copies}" \
        > "$LOGD/import.log"
else
    unset PRNUX_IMPORT_CONVERT PRNUX_IMPORT_TYPES
    echo "import: no editing copies in Premiere's Import: they need ffmpeg, ffprobe and python3" > "$LOGD/import.log"
fi
# Premiere's Import Presets takes one preset file. In that dialog more than one .prfpset file can be chosen, and
# join_presets.py makes one file of them for Premiere (docs/media.md, "Importing many presets at once").
# PRNUX_IMPORT_JOIN=0 leaves the dialog for one file.
if [ "${PRNUX_IMPORT_JOIN:-1}" != 0 ] && command -v python3 > /dev/null 2>&1; then
    export PRNUX_IMPORT_JOIN="$HERE/join_presets.sh" PRNUX_JOIN_TYPES=prfpset PRNUX_JOIN_OUTPUT="$PRNUX_HOME/joined-presets"
    echo "import: more than one preset file at a time in Import Presets" >> "$LOGD/import.log"
else
    unset PRNUX_IMPORT_JOIN PRNUX_JOIN_TYPES PRNUX_JOIN_OUTPUT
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
    media_pid=
    # Only a wrapper with its own private socket and a writable output directory opts in. The worker hands the files
    # it made to Premiere as an X11 drop.
    if [ -n "${PRNUX_MEDIA_SOCKET:-}" ] && [ -n "${PRNUX_MEDIA_OUTPUT:-}" ]; then
        if [ "$DISPLAY_MODE" = x11 ]; then
            python3 -I "$HERE/media_drop.py" "$premiere_pid" > "$LOGD/media.log" 2>&1 &
            media_pid=$!
        else
            echo "media: the conversion of dropped files works with Wine's X11 driver alone (PRNUX_DISPLAY=x11)" \
                > "$LOGD/media.log"
        fi
    fi
    latency_pid=
    if [ "$native_watch" = 1 ]; then
        "$latency_helper" watch "$premiere_pid" "${PRNUX_CPU_WAKE_US:-0}" > "$LOGD/latency.log" 2>> "$LOGD/cpu.log" &
        latency_pid=$!
    elif [ "${PRNUX_THREAD_HINTS:-1}" = 1 ] && command -v python3 > /dev/null 2>&1; then
        python3 -I "$HERE/premiere_latency.py" "$premiere_pid" > "$LOGD/latency.log" 2>&1 &
        latency_pid=$!
    fi
    panel_pid=
    panel_mode=${PRNUX_PANEL_FIX:-1}
    if [[ $DISPLAY_MODE == x11 && -n ${DISPLAY:-} && ( $panel_mode == 1 || $panel_mode == python ) ]]; then
        panel_helper="$PRNUX_HOME/lib/premierenux-panels"
        if [ "$panel_mode" = 1 ] && [ -x "$panel_helper" ]; then
            "$panel_helper" "$premiere_pid" > "$LOGD/panels.log" 2>&1 &
            panel_pid=$!
        elif command -v python3 >/dev/null; then
            python3 "$HERE/premiere_panels.py" "$premiere_pid" > "$LOGD/panels.log" 2>&1 &
            panel_pid=$!
        fi
    fi
    wait "$premiere_pid"
    rc=$?
    if [ -n "$media_pid" ]; then
        kill "$media_pid" 2> /dev/null || true
        wait "$media_pid" 2> /dev/null || true
    fi
    if [ -n "$latency_pid" ]; then
        kill "$latency_pid" 2> /dev/null || true
        wait "$latency_pid" 2> /dev/null || true
    fi
    if [ -n "$panel_pid" ]; then
        kill "$panel_pid" 2> /dev/null || true
        wait "$panel_pid" 2> /dev/null || true
    fi
fi
if [ -n "$cpu_pid" ]; then
    kill "$cpu_pid" 2> /dev/null || true
    wait "$cpu_pid" 2> /dev/null || true
fi
echo "rc=$rc" > "$LOGD/rc"
[ "$shared" = 1 ] || "$WINE_BIN_DIR/wineserver" -k > /dev/null 2>&1 || true
if [ "$rc" = 0 ]; then mask_cache save; fi
echo "log directory: $LOGD (rc=$rc)"
if [ "$rc" != 0 ] && [ "$SECS" = 0 ]; then
    notify_user "Premiere exited with code $rc. See $LOGD/err.log"
fi
exit "$rc"
