#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# The Wine environment and the package tables are derived from scripts/common.sh of NuxFX (Copyright (C) 2026 NuxFX
# contributors, GPL-3.0-or-later), which found these settings for hosts whose GPU is reached through Direct3D 12
# (dzn, DXVK, vkd3d-proton).
#
# Shared settings of the PremiereNux scripts. A value comes from the environment, else from the config file
# (~/.config/premierenux/premierenux.conf, KEY=value lines), else from the defaults below.

PRNUX_CONFIG="${PRNUX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/premierenux/premierenux.conf}"
PRNUX_CONFIG_KEYS="PRNUX_HOME WINE_BIN_DIR WINEPREFIX PP_DIR DZN_PREFIX PRNUX_GL_PREFIX PRNUX_LOG_DIR PRNUX_NOTIFY PRNUX_DISABLE_CUDA PRNUX_OPENCL PRNUX_OPENCL_RENDERER PRNUX_HIP PRNUX_WINEDEBUG PRNUX_EXTRA_OVERRIDES PRNUX_VULKAN PRNUX_AUDIO_LATENCY PRNUX_NVDEC PRNUX_FAST_CUTS PRNUX_VIDEO_TRACE PRNUX_THREAD_HINTS PRNUX_NATIVE_LAUNCH PRNUX_NATIVE_MEDIA PRNUX_LOCALE_FIX PRNUX_START_PROJECT PRNUX_PRESENT_FIX PRNUX_CUDA_CACHE PRNUX_GPU_QUEUE PRNUX_GL_UPLOAD PRNUX_IMAGE_CACHE PRNUX_MENU_FIX PRNUX_SURFACE_FLUSH_MS PRNUX_DISPLAY PRNUX_DARK_MENU PRNUX_CRASH_DIALOG PRNUX_UI_TEXT PRNUX_CPU_WAKE_US PRNUX_TIMER_SLACK_NS PRNUX_PREVIEW_DIVISOR PRNUX_PLAYBACK_BUFFER PRNUX_STRIP_FIX PRNUX_FOCUS_GUARD PRNUX_IMPORT_CONVERT PRNUX_IMPORT_JOIN PRNUX_MEDIA_OUTPUT"
if [ -f "$PRNUX_CONFIG" ]; then
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line=${_line%$'\r'}
        case "$_line" in *=*) ;; *) continue ;; esac
        _key=${_line%%=*}
        _value=${_line#*=}
        case " $PRNUX_CONFIG_KEYS " in *" $_key "*) ;; *) continue ;; esac
        if [ -z "${!_key+x}" ]; then export "$_key=$_value"; fi
    done < "$PRNUX_CONFIG"
    unset _line _key _value
fi

PRNUX_VERSION=0.1.0
case ${BASH_SOURCE[0]} in
    /*) PRNUX_SCRIPTS_DIR=${BASH_SOURCE[0]%/*} ;;
    *) PRNUX_SCRIPTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) ;;
esac
PRNUX_HOME="${PRNUX_HOME:-$HOME/.local/share/premierenux}"
WINE_BIN_DIR="${WINE_BIN_DIR:-$PRNUX_HOME/runner/bin}"
WINEPREFIX="${WINEPREFIX:-$PRNUX_HOME/wineprefix}"
# Premiere's folder in the prefix: as the config file has it (install.sh writes it), else the newest one there
if [ -z "${PP_DIR:-}" ]; then
    for _d in "$WINEPREFIX/drive_c/Program Files/Adobe"/Adobe\ Premiere\ Pro\ 20*; do
        [ -f "$_d/Adobe Premiere Pro.exe" ] && PP_DIR=$_d
    done
    PP_DIR="${PP_DIR:-$WINEPREFIX/drive_c/Program Files/Adobe/Adobe Premiere Pro 2027}"
    unset _d
fi
DZN_PREFIX="${DZN_PREFIX:-$PRNUX_HOME/dzn}"
PRNUX_GL_PREFIX="${PRNUX_GL_PREFIX:-$PRNUX_HOME/mesa-gl}"
PRNUX_LOG_DIR="${PRNUX_LOG_DIR:-$PRNUX_HOME/logs}"
# Vulkan driver: auto (dzn when the GPU is reached through Direct3D 12, else the host's own driver), dzn or system
PRNUX_VULKAN="${PRNUX_VULKAN:-auto}"
export PRNUX_CONFIG PRNUX_HOME WINE_BIN_DIR WINEPREFIX PP_DIR DZN_PREFIX PRNUX_GL_PREFIX PRNUX_LOG_DIR PRNUX_VULKAN

# Standalone lookup for the installer, doctor and launches without extension checks.
prnux_pp_version() {
    if command -v python3 >/dev/null && [ -f "$PRNUX_SCRIPTS_DIR/premiere_extensions.py" ]; then
        python3 -IB "$PRNUX_SCRIPTS_DIR/premiere_extensions.py" version "$1" && return 0
    fi
    sed -n 's/.*<Data key="ProductVersion">\([0-9][0-9.]*\).*/\1/p' "$1/AMT/application.xml" 2>/dev/null | head -n 1
}

# True when the GPU is reachable through Direct3D 12 (/dev/dxg): Vulkan then comes from Mesa's dzn and OpenGL from Mesa's
# d3d12 driver. False on a host with a native GPU driver (NVIDIA, AMD, Intel): its own Vulkan and OpenGL are used.
is_d3d12_host() { [ -e /dev/dxg ]; }

# True when an AMD GPU (vendor 0x1002) is in the system.
prnux_amd_gpu() {
    local v id
    for v in /sys/class/drm/card[0-9]*/device/vendor; do
        [ -r "$v" ] && read -r id < "$v" && [ "$id" = 0x1002 ] && return 0
    done
    return 1
}

# The HIP DLLs for Sapphire are built, and there is an AMD GPU for them. WINEDLLPATH cannot hold a path with a colon.
prnux_hip_bridge() {
    case "$PRNUX_HOME" in *:*) return 1 ;; esac
    [ -f "$PRNUX_HOME/lib/hip/x86_64-unix/amdhip64_6.dll.so" ] && [ -f "$PRNUX_HOME/lib/hip/x86_64-unix/hipfft.dll.so" ] &&
        prnux_amd_gpu
}

# With host_gpu_integration on, Sapphire takes its frames from Premiere's OpenCL renderer. On Rusticl it then misses the
# other frames an effect asks for: S_FreezeFrame and S_Retime come out black, S_Feedback in false colors. Off, it takes
# them as it does on the CPU and still renders on the GPU, as fast. Sapphire keeps its first settings in s_config.original.
prnux_sapphire_config() {
    local config
    for config in "$WINEPREFIX/drive_c/Program Files/BorisFX"/Sapphire*/s_config.text; do
        [ -f "$config" ] && grep -q '^host_gpu_integration: *1' "$config" || continue
        sed -i 's/^host_gpu_integration: *1/host_gpu_integration: 0/' "$config" &&
            echo "hip: host_gpu_integration set to 0 in $config"
    done
    return 0
}

# Prints the path of a Linux library NAME of ROCm, from the loader's cache or ROCm's own folder.
prnux_rocm_lib() {
    local lib
    for lib in $(ldconfig -p 2> /dev/null | awk -v n="$1" 'index($1, n) == 1 && /x86-64/ { print $NF }') "/opt/rocm/lib/$1"*; do
        [ -e "$lib" ] && echo "$lib" && return 0
    done
    return 1
}

# Prints "dzn" or "system".
prnux_vulkan_mode() {
    case "$PRNUX_VULKAN" in
        dzn|system) echo "$PRNUX_VULKAN" ;;
        *) if is_d3d12_host; then echo dzn; else echo system; fi ;;
    esac
}

prnux_dzn_icd() { echo "$DZN_PREFIX/share/vulkan/icd.d/dzn_icd.x86_64.json"; }

# Prints the Wayland socket that Wine would connect to, when it is there.
prnux_wayland_socket() {
    local s=${WAYLAND_DISPLAY:-wayland-0}
    case "$s" in /*) ;; *) s="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/$s" ;; esac
    [ -S "$s" ] && printf '%s\n' "$s"
}

# Prints the display that Wine draws on: "x11" (Wine's X11 driver; Xwayland on a Wayland desktop) or "wayland" (Wine's
# Wayland driver, with the drag and drop of wine-speed/). PRNUX_DISPLAY=auto (the default) takes x11 when an X server
# is there, which every common Wayland desktop starts, and wayland when only a Wayland compositor is; x11 or wayland
# picks one.
prnux_display_mode() {
    case "${PRNUX_DISPLAY:-auto}" in
        x11 | wayland) echo "$PRNUX_DISPLAY" ;;
        *)
            if [ -n "${DISPLAY:-}" ] || [ -S /tmp/.X11-unix/X0 ] || ! prnux_wayland_socket > /dev/null; then echo x11
            else echo wayland; fi ;;
    esac
}

prnux_write_dzn_icd() {
    mkdir -p "$DZN_PREFIX/share/vulkan/icd.d"
    cat > "$(prnux_dzn_icd)" <<EOF
{
    "ICD": {
        "api_version": "1.3.318",
        "library_arch": "64",
        "library_path": "$DZN_PREFIX/lib/libvulkan_dzn.so"
    },
    "file_format_version": "1.0.1"
}
EOF
}

# The environment every Wine program of this installation runs in.
prnux_env() {
    export PATH="$WINE_BIN_DIR:$PATH"
    export WINEPREFIX
    # Sapphire 2027 on AMD: sapphire_ae.dll loads amdhip64_6.dll from the side-by-side folder
    # BorisFX.Sapphire.hip.em64t; Wine finds that DLL through the manifest, but not the amd_comgr_2.dll that
    # amdhip64_6.dll imports from the same folder (the loader search path has no assembly folders). Without it,
    # S_Vignette fails to load, Premiere retries the effect and RAM grows until the machine runs out.
    local hip_dir hip_win hip_overrides=""
    for hip_dir in "$WINEPREFIX/drive_c/Program Files/BorisFX"/Sapphire*/lib64/BorisFX.Sapphire.hip.em64t; do
        [ -f "$hip_dir/amd_comgr_2.dll" ] || continue
        hip_win="C:\\Program Files\\BorisFX\\${hip_dir#"$WINEPREFIX/drive_c/Program Files/BorisFX/"}"
        hip_win="${hip_win//\//\\}"
        case ";${WINEPATH:-};" in
            *";$hip_win;"*) ;;
            *) export WINEPATH="${WINEPATH:+$WINEPATH;}$hip_win" ;;
        esac
        # AMD's amdhip64_6.dll finds no device under Wine, and Sapphire then renders on the CPU. The DLLs of hip/ take its
        # and hipfft.dll's place and call the Linux libraries; Sapphire's own DLLs stay as they are. PRNUX_HIP=0 leaves
        # them out.
        if [ "${PRNUX_HIP:-1}" != 0 ] && prnux_hip_bridge; then
            case ":${WINEDLLPATH:-}:" in
                *":$PRNUX_HOME/lib/hip:"*) ;;
                *) export WINEDLLPATH="$PRNUX_HOME/lib/hip${WINEDLLPATH:+:$WINEDLLPATH}" ;;
            esac
            hip_overrides=";*amdhip64_6,*hipfft=b"
        fi
        break
    done
    # no Mono / Gecko prompts; no menu entries or file types from winemenubuilder, which would start Premiere without
    # this environment; PRNUX_DISABLE_CUDA=1 hides the CUDA bridge from Premiere
    local overrides="mscoree,mshtml=;winemenubuilder.exe=d$hip_overrides"
    # AE's native C runtime is only for AfterFX.exe, even in a shared prefix.
    if [ -f "$WINEPREFIX/.nuxfx-ucrt" ]; then overrides="$overrides;ucrtbase=b"; fi
    # One display driver (prnux_display_mode). Wine 11.17 takes its Wayland driver when a Wayland socket exists, also with
    # WAYLAND_DISPLAY unset, so the X11 path (Xwayland on a Wayland desktop) turns that driver off; the Wayland path
    # turns the X11 driver off and leaves DISPLAY to the programs that Premiere starts.
    if [ "$(prnux_display_mode)" = wayland ]; then
        overrides="$overrides;winex11.drv=d"
    else
        [ -z "${DISPLAY:-}" ] && [ -S /tmp/.X11-unix/X0 ] && export DISPLAY=:0
        if [ -n "${DISPLAY:-}" ]; then unset WAYLAND_DISPLAY; overrides="$overrides;winewayland.drv=d"; fi
    fi
    if [ "${PRNUX_DISABLE_CUDA:-0}" = 1 ]; then
        overrides="$overrides;nvcuda,nvcuvid=d"
        case ",${DZN_DEBUG:-}," in *,nocudauuid,*) ;; *) export DZN_DEBUG="${DZN_DEBUG:+$DZN_DEBUG,}nocudauuid" ;; esac
    fi
    [ -n "${PRNUX_EXTRA_OVERRIDES:-}" ] && overrides="$overrides;$PRNUX_EXTRA_OVERRIDES"
    [ -n "${WINEDLLOVERRIDES:-}" ] && overrides="$overrides;$WINEDLLOVERRIDES"
    export WINEDLLOVERRIDES="$overrides"
    export WINEDEBUG="${WINEDEBUG:-${PRNUX_WINEDEBUG:--all}}"
    if [ "$(prnux_vulkan_mode)" = dzn ]; then
        export VK_ICD_FILENAMES="$(prnux_dzn_icd)"
        # DXVK refuses a device without storageBuffer8BitAccess; dzn reports it with this driconf option
        local drirc_dir="$DZN_PREFIX/share/drirc.d"
        if [ -d "$DZN_PREFIX" ]; then
            mkdir -p "$drirc_dir" 2> /dev/null
            if [ ! -f "$drirc_dir/50-premierenux-dzn.conf" ]; then
                cat > "$drirc_dir/50-premierenux-dzn.conf" 2> /dev/null <<'EOF'
<driconf>
    <device driver="dzn">
        <application name="Default">
            <option name="dzn_enable_8bit_loads_stores" value="true" />
        </application>
    </device>
</driconf>
EOF
            fi
            export DRIRC_CONFIGDIR="$drirc_dir"
        fi
    fi
    if is_d3d12_host; then
        # OpenGL goes through Mesa's D3D12 Gallium driver (without it llvmpipe draws on the CPU); Mesa 25.2.8's EGL is
        # first in the library path so that the distribution's Mesa does not matter
        [ -z "${GALLIUM_DRIVER:-}" ] && export GALLIUM_DRIVER=d3d12
        if [ -f "$PRNUX_GL_PREFIX/lib/libEGL.so.1" ]; then
            case ":${LD_LIBRARY_PATH:-}:" in
                *":$PRNUX_GL_PREFIX/lib:"*) ;;
                *) export LD_LIBRARY_PATH="$PRNUX_GL_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
            esac
        fi
        # Wine turns every EGL device into a GPU; naming the driver keeps the software "vgem" node out of the list
        [ -z "${MESA_LOADER_DRIVER_OVERRIDE:-}" ] && export MESA_LOADER_DRIVER_OVERRIDE=d3d12
        # glibc's memcpy uses "rep movsb" from 4 KB up, which runs at about 45 MB/s on the shared-memory mappings of this route
        case ":${GLIBC_TUNABLES:-}:" in
            *:glibc.cpu.x86_rep_movsb_threshold=*) ;;
            *) export GLIBC_TUNABLES="${GLIBC_TUNABLES:+$GLIBC_TUNABLES:}glibc.cpu.x86_rep_movsb_threshold=0x40000000" ;;
        esac
    fi
    # a PULSE_SERVER that names a socket which is not there keeps libpulse from looking at the default place
    case "${PULSE_SERVER:-}" in
        unix:*) [ -S "${PULSE_SERVER#unix:}" ] || unset PULSE_SERVER ;;
    esac
    export LANG="${LANG:-en_US.UTF-8}"
}

# PIDs of this user's processes that match the pgrep pattern $1 and run in this prefix
prnux_prefix_pids() {
    local pid mode= helper="$PRNUX_HOME/lib/premierenux-latency"
    case "$1" in
        'Adobe Premiere Pro[.]exe') mode=premiere-pids ;;
        '.') mode=prefix-pids ;;
    esac
    if [ -n "$mode" ] && [ "${PRNUX_NATIVE_LAUNCH:-1}" = 1 ] && [ -x "$helper" ]; then
        WINEPREFIX="$WINEPREFIX" "$helper" "$mode" && return 0
    fi
    for pid in $(pgrep -u "$(id -u)" -f "$1" 2> /dev/null); do
        if tr '\0' '\n' 2> /dev/null < "/proc/$pid/environ" | grep -qxF "WINEPREFIX=$WINEPREFIX"; then
            # Match the native check even when Wine leaves the relauncher with an empty argv[0].
            if [ "$mode" = premiere-pids ] && LC_ALL=C grep -iq '/dvaapprelauncher[.]exe$' "/proc/$pid/maps" 2>/dev/null &&
                ! LC_ALL=C grep -iq '/Adobe Premiere Pro[.]exe$' "/proc/$pid/maps" 2>/dev/null; then
                continue
            fi
            echo "$pid"
        fi
    done
}

# Premiere 2026 stopped with MissingFonts during start under tr_TR and started under en_US.UTF-8, so the launcher gives
# it en_US.UTF-8 when the desktop's locale is tr_TR and en_US.UTF-8 is installed (PRNUX_LOCALE_FIX=0: never). Wine takes
# the Windows locale and the ANSI code page from LC_CTYPE: 1252 then, which has no İ ı Ş ş Ğ ğ, so a program that opens
# a file by its ANSI name cannot reach a path with one of them; Unicode names reach every path. Prints the locale for
# Premiere, nothing when the desktop's one stays.
prnux_locale_fix() {
    [ "${PRNUX_LOCALE_FIX:-1}" = 1 ] || return 0
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        tr_TR*) locale -a 2> /dev/null | grep -Eqix 'en_US\.utf-?8' && echo en_US.UTF-8 ;;
    esac
    return 0
}

# The desktop folder (XDG_DESKTOP_DIR of user-dirs.dirs: ~/Desktop, or its translation such as ~/Masaüstü); nothing
# when there is none, or when it is the home folder itself
prnux_desktop_dir() {
    local d="" conf="${XDG_CONFIG_HOME:-$HOME/.config}/user-dirs.dirs"
    if command -v xdg-user-dir > /dev/null 2>&1; then
        d=$(xdg-user-dir DESKTOP 2> /dev/null)
    elif [ -f "$conf" ]; then
        d=$(sed -n 's/^XDG_DESKTOP_DIR="\(.*\)"$/\1/p' "$conf" | tail -n 1)
        case "$d" in '$HOME'*) d="$HOME${d#'$HOME'}" ;; esac
    fi
    [ -n "$d" ] || d="$HOME/Desktop"
    case "${d%/}" in "${HOME%/}" | "") return 0 ;; esac
    if [[ ${1:-} == install && $d == "$HOME/"* && $d != */../* && $d != */.. ]]; then
        printf '%s\n' "${d%/}"
        return 0
    fi
    [ -d "$d" ] && printf '%s\n' "${d%/}"
    return 0
}

# ---------- audio ----------

# Premiere stops at a modal box "No output device is available" (its main window is dead until the box is answered) when Wine
# finds no sound output. Wine talks to a PulseAudio-protocol server (PulseAudio, or PipeWire's pipewire-pulse) or to ALSA.
# A server whose socket exists but does not answer is as bad as none, hence the time limit.

# prnux_pulse_probe SERVER: require an output, with a timeout on each query. SERVER "" uses libpulse's default
# search. Reuse the replies for the log so that startup never opens extra, unbounded connections to the server.
prnux_pulse_probe() {
    if [ -n "$1" ]; then export PULSE_SERVER="$1"; else unset PULSE_SERVER; fi
    local info sinks line name=PulseAudio count=0
    if [ "${PRNUX_NATIVE_LAUNCH:-1}" = 1 ] && [ -x "$PRNUX_HOME/lib/premierenux-audio" ]; then
        if info=$("$PRNUX_HOME/lib/premierenux-audio" 2>/dev/null); then
            PRNUX_AUDIO_INFO="$info, server ${1:-by default}"
            return 0
        else
            # A missing library can still use pactl. A failed or timed out
            # connection should move straight to the next candidate.
            case $? in 1|142) return 1 ;; esac
        fi
    fi
    info=$(LC_ALL=C timeout 4 pactl info 2> /dev/null) || return 1
    sinks=$(timeout 4 pactl list short sinks 2> /dev/null) || return 1
    [ -n "$sinks" ] || return 1
    while IFS= read -r line; do
        case "$line" in "Server Name: "*) name=${line#Server Name: }; break ;; esac
    done <<< "$info"
    while IFS= read -r line; do
        [ -z "$line" ] || count=$((count + 1))
    done <<< "$sinks"
    [ "$count" -gt 0 ] || return 1
    PRNUX_AUDIO_INFO="$name, $count output(s), server ${1:-by default}"
}

# prnux_audio_setup: looks for a sound server that answers and leaves PULSE_SERVER pointing at it (unset for libpulse's
# default one). Sets PRNUX_AUDIO to ok (a server with an output), none (nothing answers; the environment stays as it was) or
# unchecked (no pactl), and PRNUX_AUDIO_INFO to a one-line description.
prnux_audio_setup() {
    PRNUX_AUDIO=unchecked; PRNUX_AUDIO_INFO=""
    if [ "${PRNUX_NATIVE_LAUNCH:-1}" != 1 ] || [ ! -x "$PRNUX_HOME/lib/premierenux-audio" ]; then
        command -v pactl > /dev/null 2>&1 || return 0
    fi
    local rt=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} was="${PULSE_SERVER-}" was_set=0 cand key seen=" "
    [ -n "${PULSE_SERVER+x}" ] && was_set=1
    # as the environment has it, libpulse's own search, then the usual sockets of PulseAudio and pipewire-pulse
    for cand in "$was" "" "unix:$rt/pulse/native" "unix:/run/pulse/native"; do
        key=${cand:-default}
        case "$seen" in *" $key "*) continue ;; esac
        seen="$seen$key "
        case "$cand" in unix:*) [ -S "${cand#unix:}" ] || continue ;; esac
        if prnux_pulse_probe "$cand"; then
            PRNUX_AUDIO=ok
            return 0
        fi
    done
    if [ "$was_set" = 1 ]; then export PULSE_SERVER="$was"; else unset PULSE_SERVER; fi
    PRNUX_AUDIO=none
    return 1
}

# ---------- packages ----------

# Package manager family of this distribution: apt, dnf, pacman, zypper or other.
prnux_family() {
    local family=""
    [ -r /etc/os-release ] && family=$(. /etc/os-release; echo " ${ID:-} ${ID_LIKE:-} ")
    case "$family" in
        *" debian "*|*" ubuntu "*) echo apt ;;
        *" fedora "*|*" rhel "*|*" centos "*) echo dnf ;;
        *" arch "*) echo pacman ;;
        *" suse "*|*" opensuse "*) echo zypper ;;
        *) echo other ;;
    esac
}

# Shared libraries the Wine runner opens with dlopen at run time. Wine does not stop when one is missing, it switches the
# feature off (without libXcomposite.so.1 OpenGL child windows stay black, without libwayland-egl.so.1 the Wayland
# driver of PRNUX_DISPLAY=wayland does not load).
PRNUX_WINE_SONAMES="libX11.so.6 libXext.so.6 libXi.so.6 libXrandr.so.2 libXrender.so.1 libXfixes.so.3 libXcursor.so.1 libXcomposite.so.1 libXinerama.so.1 libXxf86vm.so.1 libxkbcommon.so.0 libxkbregistry.so.0 libwayland-client.so.0 libwayland-egl.so.1 libfreetype.so.6 libfontconfig.so.1 libgnutls.so.30 libEGL.so.1 libGL.so.1 libpulse.so.0 libasound.so.2"
# Shared libraries the prebuilt Mesa packages link.
PRNUX_MESA_SONAMES="libdrm.so.2 libexpat.so.1 libzstd.so.1 libz.so.1 libxcb.so.1 libX11-xcb.so.1 libxcb-dri3.so.0 libxcb-present.so.0 libxcb-xfixes.so.0 libxcb-sync.so.1 libxcb-randr.so.0 libxcb-shm.so.0 libxcb-keysyms.so.1 libxshmfence.so.1 libwayland-client.so.0"

# True when the dynamic linker knows the 64-bit shared library $1 (soname).
prnux_have_lib() {
    local ld
    ld=$(command -v ldconfig 2> /dev/null || echo /sbin/ldconfig)
    "$ld" -p 2> /dev/null | grep -q "^[[:space:]]*$1 ([^)]*x86-64"
}

# prnux_libs_missing "SONAMES": prints the sonames that the dynamic linker does not know
prnux_libs_missing() {
    local s
    for s in $1; do prnux_have_lib "$s" || echo "$s"; done
}

# Prints the package that provides shared library $1 on this distribution (dnf and zypper install by the library).
prnux_soname_pkg() {
    case "$(prnux_family):$1" in
        apt:libX11.so.6) echo libx11-6 ;;
        apt:libXext.so.6) echo libxext6 ;;
        apt:libXi.so.6) echo libxi6 ;;
        apt:libXrandr.so.2) echo libxrandr2 ;;
        apt:libXrender.so.1) echo libxrender1 ;;
        apt:libXfixes.so.3) echo libxfixes3 ;;
        apt:libXcursor.so.1) echo libxcursor1 ;;
        apt:libXcomposite.so.1) echo libxcomposite1 ;;
        apt:libXinerama.so.1) echo libxinerama1 ;;
        apt:libXxf86vm.so.1) echo libxxf86vm1 ;;
        apt:libxkbcommon.so.0) echo libxkbcommon0 ;;
        apt:libxkbregistry.so.0) echo libxkbregistry0 ;;
        apt:libfreetype.so.6) echo libfreetype6 ;;
        apt:libfontconfig.so.1) echo libfontconfig1 ;;
        apt:libgnutls.so.30) echo libgnutls30 ;;
        apt:libEGL.so.1) echo libegl1 ;;
        apt:libGL.so.1) echo libgl1 ;;
        apt:libpulse.so.0) echo libpulse0 ;;
        apt:libasound.so.2) echo libasound2 ;;
        apt:libdrm.so.2) echo libdrm2 ;;
        apt:libexpat.so.1) echo libexpat1 ;;
        apt:libzstd.so.1) echo libzstd1 ;;
        apt:libz.so.1) echo zlib1g ;;
        apt:libxcb.so.1) echo libxcb1 ;;
        apt:libX11-xcb.so.1) echo libx11-xcb1 ;;
        apt:libxcb-dri3.so.0) echo libxcb-dri3-0 ;;
        apt:libxcb-present.so.0) echo libxcb-present0 ;;
        apt:libxcb-xfixes.so.0) echo libxcb-xfixes0 ;;
        apt:libxcb-sync.so.1) echo libxcb-sync1 ;;
        apt:libxcb-randr.so.0) echo libxcb-randr0 ;;
        apt:libxcb-shm.so.0) echo libxcb-shm0 ;;
        apt:libxcb-keysyms.so.1) echo libxcb-keysyms1 ;;
        apt:libxshmfence.so.1) echo libxshmfence1 ;;
        apt:libwayland-client.so.0) echo libwayland-client0 ;;
        apt:libwayland-egl.so.1) echo libwayland-egl1 ;;
        pacman:libdrm.so.2) echo libdrm ;;
        pacman:libexpat.so.1) echo expat ;;
        pacman:libzstd.so.1) echo zstd ;;
        pacman:libz.so.1) echo zlib ;;
        pacman:libxcb.so.1|pacman:libxcb-dri3.so.0|pacman:libxcb-present.so.0|pacman:libxcb-xfixes.so.0|pacman:libxcb-sync.so.1|pacman:libxcb-randr.so.0|pacman:libxcb-shm.so.0) echo libxcb ;;
        pacman:libX11-xcb.so.1) echo libx11 ;;
        pacman:libxcb-keysyms.so.1) echo xcb-util-keysyms ;;
        pacman:libxshmfence.so.1) echo libxshmfence ;;
        pacman:libwayland-client.so.0|pacman:libwayland-egl.so.1) echo wayland ;;
        pacman:libX11.so.6) echo libx11 ;;
        pacman:libXext.so.6) echo libxext ;;
        pacman:libXi.so.6) echo libxi ;;
        pacman:libXrandr.so.2) echo libxrandr ;;
        pacman:libXrender.so.1) echo libxrender ;;
        pacman:libXfixes.so.3) echo libxfixes ;;
        pacman:libXcursor.so.1) echo libxcursor ;;
        pacman:libXcomposite.so.1) echo libxcomposite ;;
        pacman:libXinerama.so.1) echo libxinerama ;;
        pacman:libXxf86vm.so.1) echo libxxf86vm ;;
        pacman:libxkbcommon.so.0|pacman:libxkbregistry.so.0) echo libxkbcommon ;;
        pacman:libfreetype.so.6) echo freetype2 ;;
        pacman:libfontconfig.so.1) echo fontconfig ;;
        pacman:libgnutls.so.30) echo gnutls ;;
        pacman:libEGL.so.1|pacman:libGL.so.1) echo libglvnd ;;
        pacman:libpulse.so.0) echo libpulse ;;
        pacman:libasound.so.2) echo alsa-lib ;;
        dnf:*|zypper:*) echo "'$1()(64bit)'" ;;
        *) echo "$1" ;;
    esac
}

# Prints an install command for generic package names on this distribution. A name that looks like a shared library
# (libXcomposite.so.1) is turned into the package that provides it.
prnux_pkg_hint() {
    local family out p
    family=$(prnux_family)
    case "$family" in
        apt) out="sudo apt install" ;;
        dnf) out="sudo dnf install" ;;
        pacman) out="sudo pacman -S --needed" ;;
        zypper) out="sudo zypper install" ;;
        *) out="install (names may differ):" ;;
    esac
    for p in "$@"; do
        case "$p" in lib*.so.*) p=$(prnux_soname_pkg "$p") ;; esac
        case "$family:$p" in
            apt:xz) p=xz-utils ;;
            apt:awk|dnf:awk|pacman:awk|zypper:awk) p=gawk ;;
            apt:which) p=debianutils ;;
            dnf:procps|pacman:procps) p=procps-ng ;;
            apt:vulkan-loader|zypper:vulkan-loader) p=libvulkan1 ;;
            pacman:vulkan-loader) p=vulkan-icd-loader ;;
            dnf:pkg-config|pacman:pkg-config|zypper:pkg-config) p=pkgconf ;;
            pacman:pactl) p=libpulse ;;
            apt:pactl|dnf:pactl|zypper:pactl) p=pulseaudio-utils ;;
            pacman:python3) p=python ;;
            apt:libxcb-dev) p=libxcb1-dev ;;
            pacman:libxcb-dev) p=libxcb ;;
            dnf:libxcb-dev|zypper:libxcb-dev) p=libxcb-devel ;;
            pacman:libjson-c-dev) p=json-c ;;
            dnf:libjson-c-dev) p=json-c-devel ;;
            zypper:libjson-c-dev) p=libjson-c-devel ;;
            pacman:libpulse-dev) p=libpulse ;;
            dnf:libpulse-dev) p=pulseaudio-libs-devel ;;
            zypper:libpulse-dev) p=libpulse-devel ;;
            apt:zlib-dev) p=zlib1g-dev ;;
            pacman:zlib-dev) p=zlib ;;
            dnf:zlib-dev|zypper:zlib-dev) p=zlib-devel ;;
        esac
        # Debian 13 and Ubuntu 24.04 renamed libraries for the 64-bit time_t (libasound2 is a virtual package there,
        # the library is in libasound2t64): take the name that exists
        if [ "$family" = apt ] && command -v apt-cache > /dev/null 2>&1 \
            && ! apt-cache show "$p" 2> /dev/null | grep -q '^Package:' && apt-cache show "${p}t64" 2> /dev/null | grep -q '^Package:'; then
            p=${p}t64
        fi
        case " $out " in *" $p "*) ;; *) out="$out $p" ;; esac
    done
    echo "$out"
}

# The Vulkan driver package for an AMD GPU on this distribution, one line.
prnux_amd_vulkan_pkg() {
    case "$(prnux_family)" in
        pacman) echo "vulkan-radeon" ;;
        apt|dnf) echo "mesa-vulkan-drivers" ;;
        zypper) echo "libvulkan_radeon" ;;
        *) echo "" ;;
    esac
}

# Prints the packages of the fonts Premiere needs on this distribution, one line.
#   Adobe's text engine stops Premiere with "Initialization Failure: invalid map<K, T> key" when Wine sees no system fonts.
prnux_font_pkgs() {
    case "$(prnux_family)" in
        pacman) echo "noto-fonts noto-fonts-cjk noto-fonts-emoji ttf-dejavu ttf-liberation" ;;
        apt) echo "fonts-noto-core fonts-noto-cjk fonts-noto-color-emoji fonts-dejavu-core fonts-liberation" ;;
        dnf) echo "google-noto-sans-fonts google-noto-serif-fonts google-noto-sans-cjk-fonts google-noto-color-emoji-fonts dejavu-sans-fonts liberation-fonts" ;;
        zypper) echo "noto-sans-fonts noto-sans-cjk-fonts google-noto-coloremoji-fonts dejavu-fonts liberation-fonts" ;;
        *) echo "" ;;
    esac
}
