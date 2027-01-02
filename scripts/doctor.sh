#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Prints what is needed to understand a problem: the installation, Wine, the plug-ins and extensions, the drives and
# locale, the graphics route, sound, fonts and the last run.
# Changes nothing. Paste the output into a bug report.
#
#   doctor.sh
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
if [ -t 1 ]; then G=$'\033[32m'; Y=$'\033[33m'; N=$'\033[0m'; else G=""; Y=""; N=""; fi
ok()   { printf '  %sok%s    %s\n' "$G" "$N" "$*"; }
warn() { printf '  %s!%s     %s\n' "$Y" "$N" "$*"; }
sec()  { printf '\n== %s ==\n' "$*"; }

sec "PremiereNux $PRNUX_VERSION"
printf '  host:     %s, kernel %s\n' "$( . /etc/os-release 2> /dev/null; echo "${PRETTY_NAME:-Linux}")" "$(uname -r)"
printf '  install:  %s\n  settings: %s%s\n' "$PRNUX_HOME" "$PRNUX_CONFIG" "$([ -f "$PRNUX_CONFIG" ] || echo ' (missing)')"

sec "Wine"
if [ -x "$WINE_BIN_DIR/wine" ]; then ok "runner: $("$WINE_BIN_DIR/wine" --version 2> /dev/null)"; else warn "no runner in $WINE_BIN_DIR (run install.sh)"; fi
if [ -f "$WINEPREFIX/system.reg" ]; then ok "prefix: $WINEPREFIX"; else warn "no prefix in $WINEPREFIX"; fi
[ -f "$WINEPREFIX/drive_c/windows/system32/premierenux_json.dll" ] && ok "JSON shim installed" || warn "JSON shim missing: Premiere shows empty windows"
# wine-speed/ (install.sh): Premiere's interface thread draws through gdiplus and loads fonts through win32u
RT_LIB="$(dirname "$WINE_BIN_DIR")/lib/wine"
if grep -qa flat_path_to_rect "$RT_LIB/x86_64-windows/gdiplus.dll" 2> /dev/null; then ok "gdiplus.dll with the speed patch (wine-speed/)"
elif [ -f "$RT_LIB/x86_64-windows/gdiplus.dll" ]; then warn "the runner's own gdiplus.dll: Premiere's interface draws slower (install.sh without --stock-wine puts the faster one in)"; fi
# and its sound through winmm (MME) and winepulse: wine-speed/'s move the sound clock evenly, and hand the buffers on
# and back as the sound plays (the launcher sets 20 ms of MME latency with these two, 30 with others)
if ! LC_ALL=C grep -qa 'steady clock offset' "$RT_LIB/x86_64-unix/winepulse.so" 2> /dev/null ||
   ! LC_ALL=C grep -qa 'by the audio clock' "$RT_LIB/x86_64-windows/winmm.dll" 2> /dev/null; then
    [ ! -f "$RT_LIB/x86_64-unix/winepulse.so" ] || warn "the runner's own winmm.dll or winepulse.so: the sound clock moves in steps of 10 ms that come 5 to 16 ms apart, Wine's sound threads run without their priority, and Premiere's sound needs 30 ms of latency (install.sh without --stock-wine puts the even one in)"
elif LC_ALL=C grep -qa 'due back by the audio clock' "$RT_LIB/x86_64-windows/winmm.dll"; then ok "an even sound clock, buffers handed on as they play (20 ms of MME latency): winmm.dll and winepulse.so of wine-speed/"
else warn "an earlier winmm.dll of wine-speed/: it gives buffers back only every 10 ms, so Premiere's sound keeps 30 ms of latency (install.sh puts the new one in)"; fi
# and on Wine's Wayland driver (PRNUX_DISPLAY=wayland) drops come through wine-speed/'s winewayland.so; the runner's own takes none
DISPLAY_MODE=$(prnux_display_mode)
if LC_ALL=C grep -qa 'the source sent no data within' "$RT_LIB/x86_64-unix/winewayland.so" 2> /dev/null; then ok "drag and drop on Wine's Wayland driver: winewayland.so of wine-speed/"
elif [ "$DISPLAY_MODE" = wayland ] && [ -f "$RT_LIB/x86_64-unix/winewayland.so" ]; then warn "the runner's own winewayland.so: Premiere takes no dropped files on Wine's Wayland driver (install.sh without --stock-wine puts the one of wine-speed/ in)"; fi
if command -v python3 > /dev/null 2>&1 && FONTS=$(python3 -I "$HERE/font_cache.py" --show "$RT_LIB/x86_64-unix/win32u.so" 2> /dev/null); then
    if [ "$FONTS" -gt 10 ]; then ok "Wine keeps $FONTS unused fonts"
    else warn "Wine keeps $FONTS unused fonts: Premiere's interface loads fonts again on each redraw (install.sh raises it to 64)"; fi
fi
# Sapphire's plug-ins find the box they show while their Preset Browser is open by its title (scripts/window_text.py)
if command -v python3 > /dev/null 2>&1 && U32=$(python3 -I "$HERE/window_text.py" --show "$RT_LIB/x86_64-windows/user32.dll" 2> /dev/null); then
    if [ "$U32" = fixed ]; then ok "GetWindowTextA gives an empty text for a handle that is no window (user32.dll)"
    else warn "Wine's own GetWindowTextA: Sapphire's Preset Browser can leave Premiere waiting (install.sh without --stock-wine changes user32.dll)"; fi
fi
DROP_LIB="$PRNUX_HOME/lib/premierenux_drop.so"
if [ "$DISPLAY_MODE" = wayland ]; then ok "drop library: not needed on Wine's Wayland driver"
elif [ ! -f "$DROP_LIB" ]; then warn "drop library missing: a dialog that Premiere opens for dropped files takes no input (install.sh builds it with a C compiler)"
elif [ "${PRNUX_DROP_FIX:-1}" = 0 ]; then warn "PRNUX_DROP_FIX=0: the drop library is left out"
else ok "drop library: a dialog that Premiere opens for dropped files takes input"
fi
if [ "${PRNUX_MENU_FIX:-1}" = 0 ]; then warn "PRNUX_MENU_FIX=0: Wine can end Premiere when a menu changes while it is open"
elif [ ! -f "$PRNUX_HOME/lib/premierenux_menus.so" ]; then warn "menu library missing: Wine can end Premiere when a menu changes while it is open (install.sh builds it with a C compiler)"
else ok "menu library: a menu can change while it is open"
fi

sec "Premiere Pro"
if [ -f "$PP_DIR/Adobe Premiere Pro.exe" ]; then
    PPV=$(prnux_pp_version "$PP_DIR")
    ok "$PP_DIR (version $PPV)"
    # the Object Mask tool (Premiere Pro 25 and newer) loads its models from a folder of the Windows installation
    case "${PPV%%.*}" in
        ''|*[!0-9]*) ;;
        *) if [ "${PPV%%.*}" -ge 25 ]; then
               if compgen -G "$WINEPREFIX/drive_c/Program Files/Common Files/Adobe/Premiere Pro/${PPV%%.*}.*/*/ObjectMask" > /dev/null; then
                   ok "Object Mask models are in the prefix"
               else
                   warn "Object Mask models are missing: the tool does nothing (run install.sh with --windows DIR)"
               fi
           fi ;;
    esac
else
    warn "Adobe Premiere Pro.exe not found in $PP_DIR"
fi
PPMAJOR=${PPV:-0}
PPMAJOR=${PPMAJOR%%.*}
case "$PPMAJOR" in ''|*[!0-9]*) PPMAJOR=0 ;; esac
# the launcher writes Premiere's settings for Wine with python3
if command -v python3 > /dev/null 2>&1; then
    if [ "$PPMAJOR" -ge 26 ] && [ "${PRNUX_PREMIERE_SETTINGS:-1}" != 0 ]; then ok "the launcher writes Premiere's settings for Wine (premiere_settings.py)"
    elif [ "$PPMAJOR" -ge 26 ]; then warn "PRNUX_PREMIERE_SETTINGS=0: Premiere's settings for Wine are not written"; fi
else
    warn "python3 missing: Premiere's settings for Wine are not written ($(prnux_pkg_hint python3))"
fi
# the C helpers (launch/, latency/, x11-panels/), and what is left out without each one
helper_missing() { # NAME WHAT PACKAGES...
    [ -x "$PRNUX_HOME/lib/premierenux-$1" ] && return 1
    warn "premierenux-$1 missing: $2 ($(prnux_pkg_hint gcc "${@:3}"), then ./update.sh)"
}
helper_missing prepare "each start checks Premiere's settings with Python" pkg-config libjson-c-dev
helper_missing fonts "small labels keep Wine's rough text"
if [ "${PRNUX_IMAGE_CACHE:-1}" = 0 ]; then ok "copies of Premiere's programs disabled (PRNUX_IMAGE_CACHE=0)"
elif ! helper_missing images "Premiere's programs take about 1.4 GB more memory"; then
    if [ -s "$PRNUX_HOME/cache/images/index" ]; then
        ok "Premiere's programs are mapped: $(wc -l < "$PRNUX_HOME/cache/images/index") copies," \
            "$(du -sm "$PRNUX_HOME/cache/images" 2> /dev/null | cut -f1) MB on the disk"
    else ok "Premiere's programs are mapped from the next start on: the launcher makes the copies after Premiere's end"; fi
fi
if [ "${PRNUX_PANEL_FIX:-1}" = 0 ]; then ok "X11 popup helper disabled"
elif ! helper_missing panels "empty popup windows can stay on top" pkg-config libxcb-dev; then ok "X11 popup helper available"; fi

# the extension panels (CEP), UXP plug-ins, MediaCore and VST3 plug-ins, and whether Premiere loads each one
if command -v python3 > /dev/null 2>&1 && [ -f "$WINEPREFIX/system.reg" ]; then
    sec "Plug-ins and extensions"
    python3 -I "$HERE/premiere_extensions.py" list "$WINEPREFIX" "$PP_DIR" 2>&1 | sed 's/^./  &/'
fi

sec "Drives and locale"
# Premiere reaches the Linux tree through Z: (Z:\mnt\data\clip.mp4); Wine gives a disk that udisks2 calls removable
# (a USB disk) a letter of its own while it is mounted, and a file dropped from such a disk arrives with that letter
if [ -d "$WINEPREFIX/dosdevices" ]; then
    DRIVES=""
    for d in "$WINEPREFIX"/dosdevices/?:; do
        [ -L "$d" ] || continue
        t=$(readlink "$d")
        [ "$t" = ../drive_c ] && t="(the prefix)"
        DRIVES="$DRIVES  $(basename "$d" | tr '[:lower:]' '[:upper:]') $t"
    done
    printf '  drives:   %s\n' "${DRIVES#  }"
    [ -L "$WINEPREFIX/dosdevices/z:" ] || warn "the prefix has no drive Z: (/), so Premiere reaches no file outside it (winecfg's Drives tab adds it)"
fi
LOC="${LC_ALL:-${LC_CTYPE:-${LANG:-C}}}"
LOCALE_FIX=$(prnux_locale_fix)
if [ -n "$LOCALE_FIX" ]; then
    printf '  locale:   %s; Premiere runs with %s (PRNUX_LOCALE_FIX=0 keeps %s), so Windows code page 1252:\n' "$LOC" "$LOCALE_FIX" "$LOC"
    printf '            a program that opens files by ANSI name cannot reach a path with İ ı Ş ş Ğ ğ (Unicode names can)\n'
else
    printf '  locale:   %s\n' "$LOC"
fi

sec "Graphics"
GPUV=""
for v in /sys/class/drm/card[0-9]*/device/vendor; do [ -r "$v" ] && GPUV=$(tr -d '\n' < "$v") && break; done
case "$GPUV" in
    0x1002) ok "GPU: AMD (amdgpu)" ;;
    0x10de) ok "GPU: NVIDIA" ;;
    0x8086) ok "GPU: Intel" ;;
esac
printf '  route:    %s\n' "$(prnux_vulkan_mode) ($(is_d3d12_host && echo 'GPU through Direct3D 12' || echo "the host's own driver"))"
if [ "$DISPLAY_MODE" = wayland ]; then
    WL_SOCKET=$(prnux_wayland_socket) || WL_SOCKET="${WAYLAND_DISPLAY:-wayland-0} (not found)"
    printf '  display:  Wayland %s, Wine'"'"'s Wayland driver (PRNUX_DISPLAY=%s)\n' "$WL_SOCKET" "${PRNUX_DISPLAY:-auto}"
    for l in libwayland-client.so.0 libwayland-egl.so.1 libxkbcommon.so.0 libxkbregistry.so.0; do
        prnux_have_lib "$l" || warn "$l missing: Wine's Wayland driver does not load ($(prnux_pkg_hint "$l"))"
    done
else
    printf '  display:  %s\n' "${DISPLAY:-none}${WAYLAND_DISPLAY:+ (Wayland session: $WAYLAND_DISPLAY, Wine runs on Xwayland; PRNUX_DISPLAY=wayland takes its Wayland driver)}"
fi
if [ "${PRNUX_DISABLE_CUDA:-0}" = 1 ]; then
    if [ "$GPUV" = 0x10de ]; then ok "CUDA bridge hidden: Premiere renders in software (install.sh --cuda for its CUDA renderer)"
    elif [ "$GPUV" = 0x1002 ] && [ "${PRNUX_OPENCL:-1}" != 0 ] && [ "${PRNUX_OPENCL_RENDERER:-1}" != 0 ] &&
            [ -f "$PRNUX_HOME/lib/premierenux_opencl.so" ]; then
        if LC_ALL=C grep -qa clCreateCommandQueueWithProperties "$WINE_BIN_DIR/../lib/wine/x86_64-windows/opencl.dll" 2> /dev/null; then
            ok "OpenCL renderer: Rusticl is shown as an AMD OpenCL platform, and projects opened by the launcher use it"
        else warn "Premiere renders in software: the runner's opencl.dll lacks clCreateCommandQueueWithProperties (install.sh without --stock-wine adds it)"; fi
    elif [ "$GPUV" = 0x1002 ] && [ -f "$PRNUX_HOME/lib/premierenux_opencl.so" ]; then
        ok "OpenCL renderer: off (PRNUX_OPENCL=${PRNUX_OPENCL:-1}, PRNUX_OPENCL_RENDERER=${PRNUX_OPENCL_RENDERER:-1}): Premiere renders in software"
    else ok "CUDA bridge hidden: Premiere renders in software (CUDA rendering needs an NVIDIA GPU; AMD GPUs use DXVK on RADV)"; fi
elif [ "$PPMAJOR" -ge 26 ] && [ "${PRNUX_PREMIERE_SETTINGS:-1}" != 0 ] && command -v python3 > /dev/null 2>&1; then
    ok "CUDA bridge visible: Premiere uses its CUDA renderer; the launcher's settings keep the Program monitor drawn"
else warn "CUDA bridge visible: Premiere may pick the GPU renderer, and the Program monitor can stay blank"; fi
# Boris FX Sapphire on AMD: the DLLs of hip/ on the system's HIP runtime
if [ "$GPUV" = 0x1002 ] && compgen -G "$WINEPREFIX/drive_c/Program Files/BorisFX/Sapphire*/lib64/BorisFX.Sapphire.hip.em64t" > /dev/null; then
    if [ "${PRNUX_HIP:-1}" = 0 ]; then warn "Sapphire renders on the CPU (PRNUX_HIP=0)"
    elif ! prnux_hip_bridge; then warn "Sapphire renders on the CPU: no HIP DLLs in $PRNUX_HOME/lib/hip (install.sh builds them)"
    elif ! prnux_rocm_lib libamdhip64.so > /dev/null; then warn "Sapphire renders on the CPU: no HIP runtime (Arch: hip-runtime-amd)"
    elif ! prnux_rocm_lib libhipfft.so > /dev/null; then warn "Sapphire renders on the CPU: no hipFFT (Arch: hipfft)"
    elif [ ! -r /dev/kfd ] || [ ! -w /dev/kfd ]; then warn "Sapphire renders on the CPU: no access to /dev/kfd (the render group has it on most distributions)"
    else ok "Sapphire renders on the GPU (HIP)"; fi
fi
# hardware encoding of editing copies (scripts/prepare_media.py)
if command -v ffmpeg > /dev/null 2>&1; then
    if [ -e /dev/nvidia0 ] && ffmpeg -hide_banner -encoders 2> /dev/null | grep -q h264_nvenc; then
        ok "editing copies: NVENC hardware encoding"
    elif { compgen -G '/dev/dri/renderD*' > /dev/null && ffmpeg -hide_banner -encoders 2> /dev/null | grep -q h264_vaapi; } &&
            [ -d /sys/class/drm ] &&
            { [ "$GPUV" = 0x1002 ] || [ "$GPUV" = 0x8086 ]; }; then
        ok "editing copies: VAAPI hardware encoding"
    else
        ok "editing copies: software encoding"
    fi
fi
if command -v vulkaninfo > /dev/null 2>&1; then
    ( prnux_env; vulkaninfo --summary 2> /dev/null | sed -n 's/^[[:space:]]*deviceName[[:space:]]*=[[:space:]]*/  vulkan:   /p' | sort -u | head -n 4 )
else
    warn "vulkaninfo not installed (vulkan-tools): the Vulkan device was not listed"
fi

sec "Priority and memory"
# the launcher's scope: CPU and disk time first, at most 2 GiB of Premiere in swap
if [ "${PRNUX_PRIORITY:-1}" = 0 ]; then
    warn "PRNUX_PRIORITY=0: Premiere shares CPU and disk time evenly, and a busy CPU makes it drop frames"
elif ! command -v systemd-run > /dev/null 2>&1; then
    warn "systemd-run not found: Premiere gets no scope of its own, and a busy CPU makes it drop frames"
elif timeout 10 systemd-run --user --scope --quiet --collect -p CPUWeight=1000 -p IOWeight=1000 -p MemorySwapMax=2G true \
        > /dev/null 2>&1; then
    ok "Premiere gets a scope of its own: first for CPU and disk time, at most 2 GiB of it in swap"
    UCG="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.subtree_control"
    if [ -r "$UCG" ]; then
        for c in cpu io memory; do
            grep -qw "$c" "$UCG" || warn "your session's cgroups have no $c controller, so that part of the scope does nothing"
        done
    fi
else
    warn "systemd-run --user --scope does not work here: Premiere gets no scope of its own"
fi
# Wine waits on events, mutexes and semaphores in the kernel with /dev/ntsync, else each wait is a round trip to the
# wineserver
if [ -r /dev/ntsync ]; then ok "NTSync: Wine waits in the kernel (/dev/ntsync)"
elif modinfo ntsync > /dev/null 2>&1; then warn "NTSync is not loaded: each wait of Wine goes through the wineserver (sudo modprobe ntsync; install.sh loads it at boot)"
else warn "no NTSync in kernel $(uname -r) (Linux 6.14 and newer): each wait of Wine goes through the wineserver"; fi
# Wine sets nice values from Windows thread priorities only when the user may lower them (RLIMIT_NICE above 20)
NICE_HARD=$(ulimit -H -e 2> /dev/null || echo 0)
case "$NICE_HARD" in unlimited) NICE_HARD=40 ;; ''|*[!0-9]*) NICE_HARD=0 ;; esac
if [ "$NICE_HARD" -gt 20 ]; then ok "Wine sets nice values from Windows thread priorities (down to $((20 - NICE_HARD)))"
else warn "nice values cannot go below 0 here (RLIMIT_NICE $NICE_HARD): Wine leaves Windows thread priorities out, and Premiere's playback threads count no more than its background work (install.sh sets a limit)"; fi
# premierenux-latency: a short time slice (Linux 6.12 and newer) and a minimum utilization for the interface, playback,
# display and audio threads; both are tried on a short-lived process here
if [ "${PRNUX_THREAD_HINTS:-1}" = 0 ]; then warn "PRNUX_THREAD_HINTS=0: Premiere's interface, playback, display and audio threads get no hints"
elif ! helper_missing latency "Premiere's threads get no hints, and its timers and the CPUs wake up late"; then
    if read -r slice util < <("$PRNUX_HOME/lib/premierenux-latency" probe); then
        ok "latency helper: scheduling slice ${slice} ns, minimum utilization $util"
        [ "$slice" = 500000 ] || warn "thread hints: the kernel did not apply a 0.5 ms slice"
        [ "$util" = 512 ] || warn "thread hints: the kernel did not apply the minimum utilization"
    else warn "latency helper: scheduling hints unavailable"; fi
fi
PREFS="$WINEPREFIX/drive_c/users/${USER:-$(id -un)}/Documents/Adobe/Premiere Pro/${PPMAJOR}.0/Profile-${USER:-$(id -un)}/Adobe Premiere Pro Prefs"
if [ "$PPMAJOR" -ge 26 ] && [ -f "$PREFS" ] &&
   ! grep -q '<BE.Prefs.MediaIntelligence.AnalyzeImportedMediaForMISO>false<' "$PREFS"; then
    printf '  note:     media analysis is on: Premiere decodes every imported clip once more in the background, and\n'
    printf '            playback from the same disk stutters meanwhile ("Media analysis" in the Import view turns it off)\n'
fi
# entries that Wine made while Adobe setup ran in its own prefix (install.sh removes them)
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
SETUP_BASE="${XDG_DATA_HOME:-$HOME/.local/share}/premierenux-setup"
STALE=$( { find "$APPS" -maxdepth 1 -name 'wine-*.desktop' -print0; find "$APPS/wine" -name '*.desktop' -print0; } 2> /dev/null |
        xargs -0 -r grep -l -F "$SETUP_BASE/" 2> /dev/null | wc -l)
[ "$STALE" -gt 0 ] && warn "$STALE Wine menu entries or file types start Premiere in the setup prefix, without PremiereNux (install.sh removes them)"

sec "Sound"
prnux_audio_setup
case "$PRNUX_AUDIO" in
    ok) ok "sound server answers: $PRNUX_AUDIO_INFO" ;;
    none) warn "no sound server answers (PulseAudio, or PipeWire with pipewire-pulse): Premiere stops at 'No output device is available'" ;;
    *) warn "pactl is not installed, so the sound server cannot be checked ($(prnux_pkg_hint pactl))" ;;
esac

sec "Fonts"
NFONT=$(fc-list 2> /dev/null | wc -l)
if [ "$NFONT" -gt 100 ]; then ok "$NFONT fonts visible"; else warn "only $NFONT fonts visible: Premiere stops with 'Initialization Failure' (install Noto, DejaVu, Liberation)"; fi

sec "Full-resolution playback"
if [ -f "$WINEPREFIX/drive_c/windows/system32/prnux-video.dll" ]; then
    if [ "${PRNUX_NVDEC:-1}" = 0 ]; then
        printf '  playback: native module installed but disabled by PRNUX_NVDEC=0\n'
    else
        printf '  playback: native playback module installed (hardware decode via NVDEC or VAAPI, trace %s)\n' "${PRNUX_VIDEO_TRACE:-0}"
    fi
elif [ "$GPUV" = 0x10de ] || [ "$GPUV" = 0x1002 ] || [ "$GPUV" = 0x8086 ]; then
    printf '  playback: optional native playback module absent (python3 playback/install.py --prefix %s)\n' "$WINEPREFIX"
else
    printf '  playback: optional native playback module absent\n'
fi

sec "Last run"
LAST=$(cat "$PRNUX_LOG_DIR/LATEST" 2> /dev/null)
if [ -n "$LAST" ] && [ -d "$LAST" ]; then
    printf '  log:      %s (%s)\n' "$LAST" "$(cat "$LAST/rc" 2> /dev/null || echo 'still running or killed')"
    [ -f "$LAST/audio.log" ] && printf '  audio:    %s\n' "$(sed 's/^audio: //' "$LAST/audio.log" | head -n 1)"
    [ -f "$LAST/priority.log" ] && printf '  priority: %s\n' "$(sed 's/^priority: //' "$LAST/priority.log" | head -n 1)"
    [ -f "$LAST/sync.log" ] && printf '  sync:     %s\n' "$(sed 's/^sync: //' "$LAST/sync.log" | head -n 1)"
    [ -s "$LAST/latency.log" ] && sed 's/^/  threads:  /' "$LAST/latency.log" | head -n 4
    [ -s "$LAST/settings.log" ] && sed 's/^/  settings: /' "$LAST/settings.log" | head -n 6
    [ -f "$LAST/panels.log" ] && printf '  windows:  %s empty popup window(s) moved behind Premiere\n' "$(grep -c '^Lowering' "$LAST/panels.log")"
    # Show only decoder metadata. A file path or clip name need not go into the report.
    awk '/^PremiereNux: (h264|hevc)_(cuvid|nvdec|vaapi) [0-9]+x[0-9]+ BT.709 full-size playback/ { mode=$0; stats="" }
         /^prdecode: pos=/ { stats=$0 }
         END { if (mode) print "  decoder:  " substr(mode, 14); if (stats) print "  delivery: " substr(stats, 11) }' \
        "$LAST/err.log" 2> /dev/null
    grep -a '^premierenux_drop: ' "$LAST/err.log" 2> /dev/null | sort -u | sed 's/^premierenux_drop: /  drop:     /' | head -n 3
    grep -a '^premierenux_frames: ' "$LAST/err.log" 2> /dev/null | sort -u | sed 's/^premierenux_frames: /  frames:   /' | head -n 3
    for pat in 'Initialization Failure' 'c0000005' 'invalid map' 'E_NOINTERFACE'; do
        n=$(grep -ac "$pat" "$LAST/err.log" 2> /dev/null || true)
        if [ "${n:-0}" -gt 0 ]; then warn "err.log mentions '$pat' $n time(s)"; fi
    done
else
    printf '  no run yet\n'
fi
