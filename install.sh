#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# One-command installer: asks first (where the Windows files are), shows the plan, then installs without further input:
# system packages, Wine runner (with the faster drawing, the even sound clock and the Wayland drag and drop of
# wine-speed/), GPU driver parts, Wine
# prefix, DXVK, vkd3d-proton, the JSON shim, the drop library, the present layer and Premiere Pro 2024, 2026 or 2027.
# Safe to run again: finished parts are skipped. Parts of the procedure (Wine runner, dzn, DXVK, vkd3d-proton,
# nvidia-libs, the package tables) are those of NuxFX's installer (Copyright (C) 2026 NuxFX contributors,
# GPL-3.0-or-later).
#
#   ./install.sh [options]
#     -y, --yes              take every default (needs Windows files it can find, or --windows / --premiere-dir)
#     --setup PATH           run Set-up.exe from a file, a ZIP or an extracted media directory with system Wine
#     --windows DIR          root of a Windows installation: a mounted Windows partition, or a folder that has its layout
#                            (Program Files/Adobe/..., Program Files (x86)/..., Windows/System32/...)
#     --premiere-dir DIR     the "Adobe Premiere Pro 2027" (or 2026, 2024) folder alone (has Adobe Premiere Pro.exe)
#     --home DIR             install folder (default ~/.local/share/premierenux)
#     --no-packages          do not install system packages
#     --cuda                 install the CUDA bridge (nvidia-libs) and let Premiere use it; off by default (see README)
#     --no-webview           do not copy the Microsoft Edge WebView2 runtime (the Home screen panels need it)
#     --no-desktop-icon      do not put a shortcut to Premiere on the desktop (the menu entry is made anyway)
#     --no-dzn               do not install dzn and Mesa's OpenGL driver (default when /dev/dxg is missing)
#     --build-shim           build the JSON shim from winrt-json/ instead of using the shipped one (needs mingw-w64)
#     --composer             require Animation Composer support (on by default for Premiere 2027)
#     --no-composer          skip installing or updating the Composer helpers
#     --build-wine-speed     build gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll
#                            mlang.dll and ucrtbase.dll from wine-speed/ in place of the shipped ones (downloads Wine's source; also
#                            --build-gdiplus)
#     --stock-wine           keep the runner's own gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so,
#                            winex11.so, dxgi.dll, dcomp.dll, mlang.dll, ucrtbase.dll, font cache, user32.dll and opencl.dll (puts them back after wine-speed/)
#     --force                redo parts that look finished
#     --dry-run              show the plan and change nothing
#     -h, --help             this text
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

YES=0; DRY=0; FORCE=0; PACKAGES=1; CUDA=0; WEBVIEW=1; DZN=auto; BUILD_SHIM=0; BUILD_SPEED=0; STOCK_WINE=0
DESKTOP_ICON=1
COMPOSER=auto
OPT_SETUP=""; OPT_HOME=""; OPT_WIN=""; OPT_PP=""
while [ $# -gt 0 ]; do
    case "$1" in
        -y|--yes) YES=1 ;;
        --setup)
            [ -n "${2:-}" ] || { echo "--setup requires a file or directory" >&2; exit 2; }
            OPT_SETUP=$2; shift ;;
        --windows) OPT_WIN=${2:-}; shift ;;
        --premiere-dir) OPT_PP=${2:-}; shift ;;
        --home) OPT_HOME=${2:-}; shift ;;
        --no-packages) PACKAGES=0 ;;
        --cuda) CUDA=1 ;;
        --no-webview) WEBVIEW=0 ;;
        --no-desktop-icon) DESKTOP_ICON=0 ;;
        --no-dzn) DZN=0 ;;
        --build-shim) BUILD_SHIM=1 ;;
        --composer) COMPOSER=1 ;;
        --no-composer) COMPOSER=0 ;;
        --build-wine-speed | --build-gdiplus) BUILD_SPEED=1 ;;
        --stock-wine) STOCK_WINE=1 ;;
        --force) FORCE=1 ;;
        --dry-run) DRY=1 ;;
        -h|--help) sed -n '10,/^set -u/{ /^set -u/!p; }' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done
[ -n "$OPT_HOME" ] && export PRNUX_HOME="$OPT_HOME"
. "$HERE/scripts/common.sh"

# Pinned downloads: the releases everything was tested with, checked by SHA-256.
# Wine 11.17 or newer: Premiere Pro 2026 needs the gdiplus fix of 11.17 (11.12 replaces the family name of a private font by
# its full name, so "Adobe Clean" is not found: "Initialization Failure: ... FontFamilyNotFound Font: Adobe Clean")
WINE_VER=11.17
WINE_URL="https://github.com/Kron4ek/Wine-Builds/releases/download/$WINE_VER/wine-$WINE_VER-staging-tkg-amd64-wow64.tar.xz"
WINE_SHA=d5270a1e2737311c84f0820276523764d993fc04322729da768efc84c971e2d7
DXVK_URL="https://github.com/doitsujin/dxvk/releases/download/v3.0.1/dxvk-3.0.1.tar.gz"
DXVK_SHA=bebb6284db590535b7b005c102ebf6850c98842cff0fded9aacb74babae14c49
VKD3D_URL="https://github.com/HansKristian-Work/vkd3d-proton/releases/download/v3.0.1/vkd3d-proton-3.0.1.tar.zst"
VKD3D_SHA=3cf2315522af5e43605ef6d3c41dad91387040bf97199934f3f7ab76caaa2f0c
NVLIBS_URL="https://github.com/SveSop/nvidia-libs/releases/download/v1.0.2/nvidia-libs-v1.0.2.tar.xz"
NVLIBS_SHA=01e8bb6368d088e22d8e8f1d02497214e8db436476021725ef0c0707b7cb1738
WT_URL="https://raw.githubusercontent.com/Winetricks/winetricks/20250102/src/winetricks"
WT_SHA=53194dead910f8a5eb1deacaa4773d4e48f5873633d18ab1ecd6fdb0cb92243b
# Mesa 25.2.8 with the dzn patches of NuxFX (Vulkan on Direct3D 12) and its OpenGL driver: the prebuilt packages of
# NuxFX's release below, used only on hosts with /dev/dxg (--no-dzn leaves them out)
MESA_BASE="https://github.com/BuggingDev/NuxFX/releases/download/mesa-25.2.8-sc92933ff"
DZN_ASSET=nuxfx-mesa-dzn-25.2.8-sc92933ff732a-x86_64.tar.zst
DZN_SHA=31567cc2de0e440140fdac8dcda0f1743c3090df99321a31199abdeb9be1da62
GL_ASSET=nuxfx-mesa-gl-25.2.8-sc92933ff732a-x86_64.tar.zst
GL_SHA=3f77277a007cedbb9403a1980d745f2b413486ddf7c48003dfd3dedc85be6b32
# winrt-json/premierenux_json.dll as built from winrt-json/premierenux_json.c (build.sh prints the hash)
SHIM_SHA=9beafdb145d4ff27de9624cef9dccf98fddc8a164f451a9c88ae7114723c84af
# wine-speed/: gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll, mlang.dll,
# ucrtbase.dll and win32u.so as the runner above has them, the first ten as wine-speed/build.sh builds them (it prints
# the hashes), and win32u.so after scripts/font_cache.py (64 unused fonts)
GDIPLUS_STOCK_SHA=24e93266ecd45c576931f6f363446f651f00b562019d17ab98323478068ab7bd
GDIPLUS_SHA=e606373ce353bb656697fc596ba873dce6aa376d6622c68455893d57fadc5d85
WINMM_STOCK_SHA=254b04685cf111a1640f34a38c98afacb7f6bf9ceb53485baec8f818c80dad11
WINMM_SHA=3f9ed3fd321d6de1c3ee761c8f44b6472deea065321a0f76680775b1a7f1c877
COMDLG32_STOCK_SHA=615dba168f358ecab5c2fb32996a0caed7dcb74216e1529d19bdc810c9b0f91e
COMDLG32_SHA=db31bcadac1cd607e8b6a7ff2d4210c23420c7df556e668e6c0a4495bd85571c
WINEPULSE_STOCK_SHA=d27baefb40e6f67207de3d5a1e24ffbd5d18191be4d8425c7a9ad0f85972d1d4
WINEPULSE_SHA=6871e68e00390ed5776b8aabb8fb002b8f458a5e107e592a7ccb9d8487145208
WINEWAYLAND_STOCK_SHA=09551d399652a500e968617ee463801ef6bd32b3795f1aa7316e568bbc583d7d
WINEWAYLAND_SHA=9411ca3a6b36a65077ab28821bcc8c9c85f70b293b66bab83f5cfe9e321aa98d
WINEX11_STOCK_SHA=8801fcefdd442a59a6cc5ac892f51144a9c39b4cfc851b62a33130fa67345306
WINEX11_SHA=73778f560579643ca46f39391d1122da4574011edd0c690a1484db3adadd912e
DXGI_STOCK_SHA=c11c174a7382c4f28264d8d83013a36eec10c1f53ade64fab6a53e8c956c239f
DXGI_SHA=df47c3a80ca4918972f245cbc8fb851eb04c50711c1fdd8e7f9ed6baec7a1d89
DCOMP_STOCK_SHA=bcf5f4cc4428f7074fe48d0dc9ba1b3503627a78b4fdeceb55951e8197ef770d
DCOMP_SHA=3ae031162b5a2931193261930d52e5cf7d94f07dab24ea72d2e2de4fe2c89289
MLANG_STOCK_SHA=2c75b2b16ad3dc08604e6305bdacabaa3483a4ebaa13c3869a57d7731a261607
MLANG_SHA=ca174deafbf0a5c5f677a6c92d5efbe76db2b08244f70231f20f6c80308c6d60
UCRTBASE_STOCK_SHA=f4e21a47ac748d44bf51cd94ce307092483d5d8d204af6ee1d4b96cc858155b1
UCRTBASE_SHA=bfbed75fb19dad793680b3810068ba61d98e4257525851bfab76917c59d18c8e
WIN32U_STOCK_SHA=3938b040e1db56a760bddcb185083ea1912c2ad11a5f60a779081fb4b7f748f1
WIN32U_FAST_SHA=c522bc34d50d77292340b832ad9a72adb77433d886165dcc174374b7a6092628
# user32.dll as the runner above has it, and after scripts/window_text.py (GetWindowTextA of a handle that is no window)
USER32_STOCK_SHA=24771ee78c548a2b6ff1ab032495aa0be277728c9ea2fda5bc23d65bae278161
USER32_FIX_SHA=5c03b462eda63934cde92e6469b584d2a3d9dbd377a0be70559a5d1c2b371656
# opencl.dll as the runner above has it, and after scripts/opencl_queue.py (clCreateCommandQueueWithProperties)
OPENCL_STOCK_SHA=6dc4e5138ffb59a09b6391938a29c0a892a782324c0e26f37ccd17364075d080
OPENCL_FIX_SHA=1cb356f2bb7ed6f0d893c14ce0cd9e1b5ff89bf83a5bad92e43ca4161edfc47b

if [ -t 1 ]; then B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; N=$'\033[0m'; else B=""; G=""; Y=""; R=""; N=""; fi
say()   { printf '%s\n' "$*"; }
head1() { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
good()  { printf '  %sok%s    %s\n' "$G" "$N" "$*"; }
note()  { printf '  %s!%s     %s\n' "$Y" "$N" "$*"; }
die()   { printf '%serror:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
have()  { command -v "$1" > /dev/null 2>&1; }

ask_yn() { # "question" default(y|n)
    local a
    if [ "$YES" = 1 ]; then [ "$2" = y ]; return; fi
    read -r -p "$1 [$( [ "$2" = y ] && echo Y/n || echo y/N )] " a < /dev/tty || die "no terminal for questions (use --yes)"
    case "${a:-$2}" in [yYeE]*) return 0 ;; *) return 1 ;; esac
}

# Windows partitions that are mounted here (also a dual-boot disk): they have a "Program Files" folder.
windows_drives() {
    local d
    for d in /mnt/* /media/*/* /run/media/*/*; do
        [ -d "$d/Program Files" ] && printf '%s\n' "$d"
    done
}

[ "$(id -u)" = 0 ] && die "do not run the installer as root: Wine would create a root-owned prefix (it asks for sudo where it needs it)"
[ "$(uname -m)" = x86_64 ] || die "x86_64 only"
if is_d3d12_host && [ "$DZN" = auto ]; then DZN=1; elif [ "$DZN" = auto ]; then DZN=0; fi
FAMILY=$(prnux_family)

T0=$(date +%s)
head1 "PremiereNux $PRNUX_VERSION: Adobe Premiere Pro on Linux (Wine, DXVK, vkd3d-proton)"
say "  Host:    $( . /etc/os-release 2> /dev/null; echo "${PRETTY_NAME:-Linux}" ) (packages: $FAMILY)"
say "  GPU:     $([ "$DZN" = 1 ] && echo "reached through Direct3D 12 (/dev/dxg): Vulkan through dzn, OpenGL through Mesa's D3D12 driver" || echo "the host's own Vulkan driver")"
say "  Install: $PRNUX_HOME"

if [ -n "$OPT_SETUP" ]; then
    [ -z "$OPT_WIN$OPT_PP" ] || die "--setup conflicts with --windows and --premiere-dir"
    . "$HERE/scripts/setup_media.sh"
    # An update gets the same options again. Do not run Adobe's setup a second time for that, and do without media
    # that was deleted since.
    SETUP_ID=$(setup_media_id "$OPT_SETUP")
    if [ "$FORCE" = 0 ] && [ -f "$PP_DIR/Adobe Premiere Pro.exe" ] &&
        { [ -z "$SETUP_ID" ] || [ "$SETUP_ID" = "$(cat "$PRNUX_HOME/.setup-media" 2> /dev/null)" ]; }; then
        good "Premiere Pro from $OPT_SETUP is already installed"
        SETUP_ID=""
    else
        setup_media "$OPT_SETUP"
    fi
fi

# ---------- questions ----------

head1 "1. Windows files"
say "  Premiere Pro (2024, 2026 or 2027) and a few Adobe and Microsoft components are taken from a Windows installation (not downloaded)."
WIN=${OPT_WIN%/}
PP_SRC=""
if [ -n "$OPT_PP" ]; then
    PP_SRC=${OPT_PP%/}
    if [ -z "$WIN" ]; then case "$PP_SRC" in */Program\ Files/Adobe/*) WIN=${PP_SRC%/Program Files/Adobe/*} ;; esac; fi
elif [ -f "$PP_DIR/Adobe Premiere Pro.exe" ] && [ "$FORCE" = 0 ] && [ -z "$WIN" ]; then
    PP_SRC=$PP_DIR
    good "Premiere Pro is already in $PP_DIR (kept; use --force to copy it again)"
else
    if [ -n "$WIN" ]; then DRIVES=("$WIN"); else mapfile -t DRIVES < <(windows_drives); fi
    CANDS=()
    for drive in "${DRIVES[@]}"; do
        for d in "$drive/Program Files/Adobe"/Adobe\ Premiere\ Pro\ 20*; do
            [ -f "$d/Adobe Premiere Pro.exe" ] && CANDS+=("$d")
        done
    done
    if [ ${#CANDS[@]} -gt 0 ]; then
        say "  Found:"
        # the newest version is the default: the launcher writes the settings that 26 (2026) and 27 (2027) need
        i=1; DEF=1; DEF_V=""
        for d in "${CANDS[@]}"; do
            v=$(prnux_pp_version "$d")
            say "    $i) $d  (version ${v:-unknown})"
            if [ -n "$v" ] && { [ -z "$DEF_V" ] || [ "$(printf '%s\n%s\n' "$DEF_V" "$v" | sort -V | tail -n 1)" = "$v" ]; }; then
                DEF=$i; DEF_V=$v
            fi
            i=$((i + 1))
        done
        if [ "$YES" = 1 ] || [ ${#CANDS[@]} -eq 1 ]; then sel=$DEF; else read -r -p "  Choose [$DEF] " sel < /dev/tty || die "no terminal (use --windows or --premiere-dir)"; fi
        sel=${sel:-$DEF}
        PP_SRC=${CANDS[$((sel - 1))]:-}
    else
        say "  No Premiere Pro found. Mount the Windows partition, or copy the folders listed in the README into one"
        say "  directory (keeping the Windows folder names) and give it with --windows DIR."
        [ "$YES" = 1 ] && die "pass --windows DIR or --premiere-dir DIR"
        read -r -p "  Windows root folder: " a < /dev/tty || die "no terminal"
        WIN=${a%/}
        PP_SRC=$(ls -d "$WIN/Program Files/Adobe"/Adobe\ Premiere\ Pro\ 20*/ 2> /dev/null | sort | tail -n 1)
        PP_SRC=${PP_SRC%/}
    fi
    if [ -z "$WIN" ] && [ -n "$PP_SRC" ]; then case "$PP_SRC" in */Program\ Files/Adobe/*) WIN=${PP_SRC%/Program Files/Adobe/*} ;; esac; fi
fi
[ -f "$PP_SRC/Adobe Premiere Pro.exe" ] || die "Adobe Premiere Pro.exe not found in: ${PP_SRC:-(none)}"
PP_V=$(prnux_pp_version "$PP_SRC")
good "Premiere Pro folder: $PP_SRC (version ${PP_V:-unknown})"
case "$PP_V" in 24.4.*|25.*|26.*|27.*) ;; *) note "PremiereNux knows Premiere Pro 24.4, 25, 26 and 27; version ${PP_V:-unknown} may not start" ;; esac
PP_MAJOR=$(printf '%s' "$PP_V" | cut -d. -f1)
case "$PP_MAJOR" in ''|*[!0-9]*) PP_MAJOR=0 ;; esac
# The folder keeps its name in the prefix: Premiere's AMT data holds the path
# (C:\Program Files\Adobe\Adobe Premiere Pro 2027\AMT\...). A folder with another name gets the one that Adobe's
# installer gives this version (27 is 2027).
PP_NAME=$(basename "$PP_SRC")
case "$PP_NAME" in
    "Adobe Premiere Pro"*) ;;
    *) if [ "$PP_MAJOR" -ge 22 ]; then PP_NAME="Adobe Premiere Pro 20$PP_MAJOR"; else PP_NAME="Adobe Premiere Pro 2024"; fi ;;
esac
PP_DIR="$(dirname "$PP_DIR")/$PP_NAME"
if [[ $COMPOSER == auto && $PP_MAJOR != 27 && $PP_NAME != "Adobe Premiere Pro 2027" ]]; then
    COMPOSER=0
fi

# where the other components come from (a Windows root), and where they go (inside the prefix)
PFX="$WINEPREFIX/drive_c"
ADC64_SRC="$WIN/Program Files/Common Files/Adobe/Adobe Desktop Common";  ADC64_DST="$PFX/Program Files/Common Files/Adobe/Adobe Desktop Common"
ADC32_SRC="$WIN/Program Files (x86)/Common Files/Adobe/Adobe Desktop Common"; ADC32_DST="$PFX/Program Files (x86)/Common Files/Adobe/Adobe Desktop Common"
WV_DST="$PFX/Program Files/Common Files/Adobe/Microsoft/EdgeWebView"
WV_SRC=""
[ -n "$WIN" ] && WV_SRC=$(ls -d "$WIN/Program Files (x86)/Microsoft/EdgeWebView/Application"/[0-9]*/ 2> /dev/null | sort -V | tail -n 1)
WV_SRC=${WV_SRC%/}
MSXML_SRC="$WIN/Windows"
comp_state() { # DESCRIPTION SRC_EXISTS(0|1) DST_EXISTS(0|1)
    if [ "$2" = 1 ]; then good "$1"
    elif [ "$3" = 1 ]; then good "$1 (already in the prefix)"
    else note "$1: not found; Premiere may fail or show empty windows"; fi
}
head1 "2. Components taken from Windows"
[ -n "$WIN" ] && say "  Windows root: $WIN"
c() { [ -d "$1" ] && echo 1 || echo 0; }
f() { [ -f "$1" ] && echo 1 || echo 0; }
comp_state "Adobe Desktop Common (NGL components)" "$(c "$ADC64_SRC")" "$(c "$ADC64_DST/NGL")"
comp_state "Adobe Desktop Common x86 (inter-app messaging, IPC broker)" "$(c "$ADC32_SRC")" "$(c "$ADC32_DST/IPCBox")"
if [ "$WEBVIEW" = 1 ]; then comp_state "Microsoft Edge WebView2 runtime ${WV_SRC:+$(basename "$WV_SRC")} (Home screen panels)" "$([ -n "$WV_SRC" ] && f "$WV_SRC/msedgewebview2.exe" || echo 0)" "$(f "$WV_DST/msedgewebview2.exe")"; fi
comp_state "msxml3.dll and msxml3r.dll (Premiere's start needs the native ones)" "$([ "$(f "$MSXML_SRC/System32/msxml3.dll")$(f "$MSXML_SRC/System32/msxml3r.dll")" = 11 ] && echo 1 || echo 0)" "$(f "$PFX/windows/system32/msxml3r.dll")"
[ "$WEBVIEW" = 1 ] || WV_SRC=""
# The Object Mask tool (AI) of Premiere Pro 25 and newer loads its models from a folder of the Windows installation,
# "Common Files/Adobe/Premiere Pro/<major.minor>/<module id>/ObjectMask" (380 MB with 26, 870 MB with 27); without it
# the tool does nothing. The folder is named after the version (27.0 for 27.0.1); an update within the year can keep the
# folder of the first release, so <major.minor> is looked for first, then any <major>.*. The folder in the prefix gets
# the same name.
ML_BASE="Program Files/Common Files/Adobe/Premiere Pro"
ml_find() { # ROOT: prints the first <id>/ObjectMask folder of this Premiere's major version under ROOT/ML_BASE
    local d
    for d in "$1/$ML_BASE/$(printf '%s' "$PP_V" | cut -d. -f1,2)"/*/ObjectMask "$1/$ML_BASE/$PP_MAJOR".*/*/ObjectMask; do
        [ -d "$d" ] && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}
ML_SRC=""; ML_ID=""; ML_HAVE=""
if [ "$PP_MAJOR" -ge 25 ]; then
    [ -n "$WIN" ] && ML_SRC=$(ml_find "$WIN")
    ML_HAVE=$(ml_find "$PFX")
fi
if [ -n "$ML_SRC" ]; then
    ML_ID=$(basename "$(dirname "$ML_SRC")")
    ML_REL="$ML_BASE/$(basename "$(dirname "$(dirname "$ML_SRC")")")"
elif [ -n "$ML_HAVE" ]; then
    ML_REL=${ML_HAVE#"$PFX/"}; ML_REL=${ML_REL%/*/ObjectMask}
else
    ML_REL="$ML_BASE/$(printf '%s' "$PP_V" | cut -d. -f1,2)"
fi
ML_DST="$PFX/$ML_REL"
if [ "$PP_MAJOR" -ge 25 ]; then
    if [ -n "$ML_SRC" ]; then good "Object Mask models (the AI tool)"
    elif compgen -G "$ML_DST/*/ObjectMask" > /dev/null; then good "Object Mask models (already in the prefix)"
    else note "Object Mask models: \"$ML_REL/<id>/ObjectMask\" not found in the Windows files; the tool will do nothing"; fi
fi

# ---------- GPU facts ----------

# libcuda comes with the GPU driver: in the linker cache, or (Direct3D 12 route) in a folder of its own under /usr/lib
HAVE_CUDA=0
for l in $(ldconfig -p 2> /dev/null | sed -n 's/.*libcuda\.so\.1 .*=> //p') $(find /usr/lib /usr/lib64 -maxdepth 3 -name libcuda.so.1 2> /dev/null); do
    [ -e "$l" ] && HAVE_CUDA=1 && break
done
[ "$CUDA" = 1 ] && [ "$HAVE_CUDA" = 0 ] && { CUDA=0; note "no libcuda found: the CUDA bridge is skipped"; }

# A Wine program with a large working set needs many memory mappings; some distributions still ship the kernel default.
MAPS=$(cat /proc/sys/vm/max_map_count 2> /dev/null || echo 0)
RAISE_MAPS=0
if [ "$PACKAGES" = 1 ] && [ "$MAPS" -lt 1048576 ] 2> /dev/null; then RAISE_MAPS=1; fi

# Wine waits on events, mutexes and semaphores in the kernel when it can open /dev/ntsync (Linux 6.14 and newer, module
# ntsync); without it each wait is a round trip to the wineserver. Many distributions build the module but load it only
# when asked: it is loaded now and at every boot.
NTSYNC_CONF=/etc/modules-load.d/premierenux-ntsync.conf
LOAD_NTSYNC=0
if [ "$PACKAGES" = 1 ] && modinfo -F filename ntsync 2> /dev/null | grep -q '\.ko'; then
    if [ ! -e /dev/ntsync ] || ! grep -qsx ntsync /etc/modules-load.d/*.conf /run/modules-load.d/*.conf \
        /usr/local/lib/modules-load.d/*.conf /usr/lib/modules-load.d/*.conf; then LOAD_NTSYNC=1; fi
fi
ntsync_plan() {
    if [ "$LOAD_NTSYNC" = 1 ]; then echo "module ntsync loaded, now and at each boot (sudo, $NTSYNC_CONF)"
    elif [ -e /dev/ntsync ]; then echo "/dev/ntsync is there: Wine waits in the kernel"
    elif modinfo ntsync > /dev/null 2>&1; then echo "module ntsync not loaded (--no-packages): Wine waits through the wineserver"
    else echo "not in this kernel (Linux 6.14 and newer have it): Wine waits through the wineserver"; fi
}
# Wine gives a thread the nice value of its Windows priority (time-critical: the lowest one allowed) only when the user
# may lower nice values (RLIMIT_NICE above 20); most distributions allow none, and then Premiere's audio and playback
# threads count no more than its background work. A limit of -11, the one of Arch Linux's "realtime" group, takes effect
# at the next login.
NICE_CONF=/etc/security/limits.d/99-premierenux.conf
NICE_HARD=$(ulimit -H -e 2> /dev/null || echo 0)
case "$NICE_HARD" in unlimited) NICE_HARD=40 ;; ''|*[!0-9]*) NICE_HARD=0 ;; esac
SET_NICE=0
if [ "$PACKAGES" = 1 ] && [ "$NICE_HARD" -le 20 ] && [ -d /etc/security/limits.d ] && [ ! -f "$NICE_CONF" ]; then SET_NICE=1; fi
nice_plan() {
    if [ "$SET_NICE" = 1 ]; then echo "nice down to -11 for $(id -un), from the next login (sudo, $NICE_CONF)"
    elif [ "$NICE_HARD" -gt 20 ]; then echo "Wine sets nice values from Windows priorities (down to $((20 - NICE_HARD)))"
    elif [ -f "$NICE_CONF" ]; then echo "$NICE_CONF is there: from the next login"
    else echo "left alone: Premiere's threads all run at the same nice value"; fi
}

# ---------- plan ----------

# the desktop folder for the shortcut (empty: none, or --no-desktop-icon)
DESK=""; DESK_DONE=""
[ "$DESKTOP_ICON" = 1 ] && DESK=$(prnux_desktop_dir install)
if [ -n "$DESK" ]; then DESK_PLAN="$DESK/premierenux.desktop"
elif [ "$DESKTOP_ICON" = 0 ]; then DESK_PLAN="skipped (--no-desktop-icon)"
else DESK_PLAN="skipped: no desktop folder (XDG_DESKTOP_DIR)"; fi
head1 "Plan"
say "  Install folder    $PRNUX_HOME"
[ "$COMPOSER" != 0 ] && say "  Animation Composer support (build the Wine and CCX helpers, install the Node.js dependency)"
say "  Premiere Pro      $PP_SRC  ($(du -sh "$PP_SRC" 2> /dev/null | cut -f1))"
say "  System packages   $([ "$PACKAGES" = 1 ] && echo "Wine libraries, fonts, python3, a C compiler (sudo)" || echo skipped)"
say "  Memory mappings   vm.max_map_count $MAPS$([ "$RAISE_MAPS" = 1 ] && echo ", raised to 1048576 (sudo, /etc/sysctl.d/99-premierenux.conf)" || echo ", left alone")"
say "  NTSync            $(ntsync_plan)"
say "  Thread priority   $(nice_plan)"
say "  Wine runner       $WINE_VER (Wine TkG staging, checked by SHA-256)"
say "  wine-speed/       $([ "$STOCK_WINE" = 1 ] && echo "off: the runner's own gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll, mlang.dll, ucrtbase.dll, font cache, user32.dll and opencl.dll (--stock-wine)" || echo "faster drawing and frames on time (gdiplus.dll, font cache of 64), an even sound clock (winmm.dll, winepulse.so), the file dialog's own controls in their state (comdlg32.dll), drops on Wine's Wayland driver (winewayland.so), OpenGL windows with alpha on Wine's X11 driver (winex11.so), DirectComposition for Wine's own Direct3D (dxgi.dll, dcomp.dll)$([ "$BUILD_SPEED" = 1 ] && echo ", built here"), Sapphire's Preset Browser that hands its choice back (user32.dll)")"
say "  dzn + OpenGL      $([ "$DZN" = 1 ] && echo "Mesa 25.2.8 prebuilt packages of NuxFX" || echo skipped)"
say "  DXVK / vkd3d      3.0.1 / 3.0.1"
say "  CUDA bridge       $([ "$CUDA" = 1 ] && echo "nvidia-libs 1.0.2" || echo "off (Premiere renders in software; --cuda for its CUDA renderer on an NVIDIA GPU)")"
say "  WinRT JSON shim   winrt-json/ (Premiere needs IMap<HSTRING, IJsonValue> on JsonObject)"
say "  Drop library      x11-drop/, built here (a dialog opened for dropped files takes no input without it, and the eyedroppers take black on Xwayland)"
say "  OpenCL renderer   opencl/, built here (on an AMD GPU Rusticl is shown as an AMD OpenCL platform, so Premiere's OpenCL renderer runs on the GPU)"
prnux_amd_gpu && say "  Sapphire on AMD   hip/, built here (Boris FX Sapphire renders on the GPU through the system's HIP runtime)"
say "  Present layer     vk-present/, built here (a frame that DXVK shows in a child window comes with its present)"
say "  Desktop shortcut  $DESK_PLAN"
[ "$PP_MAJOR" -ge 25 ] && say "  Object Mask       $([ -n "$ML_SRC" ] && echo "models from $ML_SRC ($(du -sh "$ML_SRC" 2> /dev/null | cut -f1))" || echo "models not found in the Windows files")"
[ "$DRY" = 1 ] && { say; say "dry run: nothing changed"; exit 0; }
if [ -f "$WINEPREFIX/.nuxfx-shared" ]; then
    exec {shared_lock}>>"$(realpath -e -- "$WINEPREFIX").plugins.lock" && flock -xn "$shared_lock" ||
        die "Close both editors and plug-in installers before updating the shared prefix."
    [ -z "$(prnux_prefix_pids 'AfterFX[.]exe')" ] || die "Close After Effects before updating PremiereNux."
fi
# the wineserver of a running Premiere would keep "waiting for the wineserver" below from ever finishing
if [ -n "$(prnux_prefix_pids 'Adobe Premiere Pro[.]exe' | head -n 1)" ]; then
    die "Premiere Pro runs from this prefix: close it (or run $WINE_BIN_DIR/wineserver -k) and start the installer again"
fi
ask_yn "Start the installation?" y || { say "cancelled"; exit 1; }

# ---------- install ----------

mkdir -p "$PRNUX_HOME/downloads" "$PRNUX_LOG_DIR"
LOG="$PRNUX_LOG_DIR/install_$(date +%Y%m%d_%H%M%S).log"
say "  log: $LOG"
STEP=0; TOTAL=19
step() { STEP=$((STEP + 1)); head1 "[$STEP/$TOTAL] $*"; }

# run DESCRIPTION CMD...: output goes to the log; on failure the tail is shown (stdin is closed, the log is capped)
run() {
    local desc=$1; shift
    printf '  %s ... ' "$desc"
    echo "### $desc: $*" >> "$LOG"
    "$@" < /dev/null 2>&1 | head -c 200000000 >> "$LOG"
    if [ "${PIPESTATUS[0]}" = 0 ]; then printf '%sdone%s\n' "$G" "$N"; else
        printf '%sFAILED%s\n' "$R" "$N"; tail -n 25 "$LOG" >&2
        die "step failed: $desc (full log: $LOG)"
    fi
}
# soft DESCRIPTION CMD...: a failure is only a note
soft() {
    local desc=$1; shift
    printf '  %s ... ' "$desc"
    echo "### $desc: $*" >> "$LOG"
    if "$@" < /dev/null >> "$LOG" 2>&1; then printf '%sdone%s\n' "$G" "$N"; else printf '%sfailed%s (the installation goes on)\n' "$Y" "$N"; fi
}

fetch() { # URL FILE SHA256
    local url=$1 file=$2 sha=$3
    if [ -f "$file" ] && [ "$(sha256sum "$file" | cut -c1-64)" = "$sha" ]; then good "$(basename "$file") already downloaded"; return 0; fi
    printf '  downloading %s\n' "$(basename "$file")"
    curl -fL --retry 3 --connect-timeout 20 -C - -sS -o "$file" "$url" || true
    if [ ! -f "$file" ]; then
        case "$url" in */releases/download/mesa-*) note "these Mesa packages are only needed when the GPU is reached through Direct3D 12; a host with its own GPU driver can skip them (--no-dzn)" ;; esac
        die "download failed: $url"
    fi
    [ "$(sha256sum "$file" | cut -c1-64)" = "$sha" ] || { rm -f "$file"; die "SHA-256 mismatch for $(basename "$file"); removed it"; }
    good "$(basename "$file") verified"
}

DL="$PRNUX_HOME/downloads"
# the wineserver writes the registry files when it exits; the vkd3d-proton installer looks for system.reg
settle() { run "waiting for the wineserver" "$WINE_BIN_DIR/wineserver" -w; }
# copy_tree SRC DEST: rsync without modes (files from a Windows drive arrive read-only), then make them writable
copy_tree() { mkdir -p "$2" && rsync -rlt --exclude Installer "$1/" "$2/" && chmod -R u+rwX,go+rX "$2"; }
# the package managers ask "Proceed?" and the installer closes stdin: the commands get their non-interactive flags here
noninteractive() {
    sed -e 's/^sudo apt install/sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y/' \
        -e 's/^sudo dnf install/sudo dnf install -y/' \
        -e 's/^sudo pacman -S --needed/sudo pacman -S --needed --noconfirm/' \
        -e 's/^sudo zypper install/sudo zypper --non-interactive install/'
}

step "System packages"
if [ "$PACKAGES" = 1 ]; then
    BASE=(git curl tar gzip xz zstd cabextract pkg-config awk procps which rsync vulkan-loader fontconfig pactl python3 gcc)
    WINE_LIBS=$(prnux_libs_missing "$PRNUX_WINE_SONAMES" | tr '\n' ' ')
    MESA_LIBS=""
    [ "$DZN" = 1 ] && MESA_LIBS=$(prnux_libs_missing "$PRNUX_MESA_SONAMES" | tr '\n' ' ')
    MISSING_ANY=0
    for t in git curl tar gzip xz zstd cabextract awk pgrep which rsync fc-list pactl python3; do have "$t" || MISSING_ANY=1; done
    # the launcher's C helpers (launch/, x11-panels/) are built against these
    for dev in xcb:libxcb-dev json-c:libjson-c-dev libpulse:libpulse-dev zlib:zlib-dev; do
        pkg-config --exists "${dev%%:*}" 2>/dev/null && continue
        BASE+=("${dev#*:}")
        MISSING_ANY=1
    done
    # the drop library (x11-drop/) is built with the C compiler
    have cc || have gcc || have clang || MISSING_ANY=1
    if [[ $COMPOSER != 0 ]]; then
        for tool in node npm bwrap clang lld-link ld.lld llvm-dlltool llvm-strip make flex bison patch pkg-config flock; do
            have "$tool" && continue
            MISSING_ANY=1
            case "$tool" in
                node) BASE+=(nodejs) ;;
                bwrap) BASE+=(bubblewrap) ;;
                lld-link|ld.lld) BASE+=(lld) ;;
                llvm-*) BASE+=(llvm) ;;
                flock) BASE+=(util-linux) ;;
                *) BASE+=("$tool") ;;
            esac
        done
    fi
    prnux_have_lib libvulkan.so.1 || MISSING_ANY=1
    # an AMD GPU needs Mesa's RADV driver (radeon_icd*.json): the Vulkan loader alone is not enough
    if [ "$DZN" = 0 ] && prnux_amd_gpu && ! compgen -G '/usr/share/vulkan/icd.d/*radeon*.json' > /dev/null &&
       ! compgen -G '/etc/vulkan/icd.d/*radeon*.json' > /dev/null; then
        AMD_VK=$(prnux_amd_vulkan_pkg)
        if [ -n "$AMD_VK" ]; then BASE+=("$AMD_VK"); MISSING_ANY=1; fi
    fi
    [ -n "$WINE_LIBS$MESA_LIBS" ] && MISSING_ANY=1
    # shellcheck disable=SC2206
    BASE+=($WINE_LIBS $MESA_LIBS)
    CMD=$(prnux_pkg_hint "${BASE[@]}")
    if [ "$FAMILY" = other ]; then
        note "this distribution is not known to the installer; install what is missing yourself: ${BASE[*]}"
    elif [ "$MISSING_ANY" = 1 ]; then
        say "  needs: $CMD"
        if ask_yn "  Run this with sudo?" y; then
            [ "$FAMILY" = apt ] && soft "updating the package lists" sudo apt-get update
            run "installing packages" env DEBIAN_FRONTEND=noninteractive bash -c "$(printf '%s\n' "$CMD" | noninteractive)"
        else
            note "skipped; the steps below may fail"
        fi
    else
        good "everything needed is installed"
    fi
    STILL=$(prnux_libs_missing "$PRNUX_WINE_SONAMES" | tr '\n' ' ')
    [ -z "$STILL" ] || note "still missing: $STILL (Wine switches the matching feature off)"
    # Adobe's text engine throws "invalid map<K, T> key" when Wine sees no system fonts
    if [ "$(fc-list 2> /dev/null | wc -l)" -gt 100 ]; then
        good "fonts: $(fc-list : family 2> /dev/null | sort -u | wc -l) families"
    elif [ "$FAMILY" != other ]; then
        FCMD=$(prnux_pkg_hint $(prnux_font_pkgs))
        say "  fonts: $FCMD"
        if ask_yn "  Run this with sudo?" y; then
            soft "installing fonts" env DEBIAN_FRONTEND=noninteractive bash -c "$(printf '%s\n' "$FCMD" | noninteractive)"
            fc-cache -f > /dev/null 2>&1
        fi
        [ "$(fc-list 2> /dev/null | wc -l)" -gt 100 ] || note "Wine sees few fonts: Premiere stops with 'Initialization Failure' unless a broad set (Noto, DejaVu, Liberation) is installed"
    fi
else
    note "skipped (--no-packages)"
fi
if [ "$RAISE_MAPS" = 1 ]; then
    soft "raising vm.max_map_count" sudo sh -c "mkdir -p /etc/sysctl.d && echo 'vm.max_map_count=1048576' > /etc/sysctl.d/99-premierenux.conf && sysctl -w vm.max_map_count=1048576"
fi
if [ "$LOAD_NTSYNC" = 1 ]; then
    soft "loading the ntsync module, now and at each boot" sudo sh -c "mkdir -p /etc/modules-load.d && echo ntsync > $NTSYNC_CONF && modprobe ntsync"
fi
if [ "$SET_NICE" = 1 ]; then
    soft "letting Wine use thread priorities (nice down to -11, from the next login)" \
        sudo sh -c "printf '# PremiereNux: Wine sets nice values from Windows thread priorities\n%s - nice -11\n' '$(id -un)' > $NICE_CONF"
fi

step "Wine runner"
RUNNER_V=""
[ -x "$WINE_BIN_DIR/wine" ] && RUNNER_V=$("$WINE_BIN_DIR/wine" --version 2> /dev/null)
case "$RUNNER_V" in "wine-$WINE_VER."*|"wine-$WINE_VER "*) RUNNER_OK=1 ;; *) RUNNER_OK=0 ;; esac
if [ "$RUNNER_OK" = 1 ] && [ "$FORCE" = 0 ]; then
    good "found: $RUNNER_V"
else
    if [ -n "$RUNNER_V" ]; then
        [ "$WINE_BIN_DIR" = "$PRNUX_HOME/runner/bin" ] || die "the runner in $WINE_BIN_DIR is $RUNNER_V; $WINE_VER is needed"
        note "replacing the runner ($RUNNER_V) by $WINE_VER"
        rm -rf "$PRNUX_HOME/runner"
    fi
    fetch "$WINE_URL" "$DL/wine-$WINE_VER.tar.xz" "$WINE_SHA"
    mkdir -p "$PRNUX_HOME/runner"
    run "unpacking the runner" tar -xJf "$DL/wine-$WINE_VER.tar.xz" -C "$PRNUX_HOME/runner" --strip-components=1
    [ -x "$WINE_BIN_DIR/wine" ] || die "the runner has no bin/wine in $WINE_BIN_DIR"
fi
[ -e "$WINE_BIN_DIR/wine64" ] || ln -s wine "$WINE_BIN_DIR/wine64"

step "Faster drawing, an even sound clock, drops on Wayland, OpenGL windows with alpha and Sapphire's tools (wine-speed/)"
# Premiere draws its interface through gdiplus, on one thread that also handles the input: Wine's gdiplus with the speed
# patch of wine-speed/, and win32u.so keeping 64 unused fonts in place of 10, take away two thirds of that thread's
# work during playback. That gdiplus also hands what was drawn to the X server every 2 ms (a thread that Wine lacks,
# where Windows' compositor does it), so a frame that a display thread draws shows at once. winepulse.so and winmm.dll
# of wine-speed/ move the sound clock that a player times its video by (waveOutGetPosition, IAudioClock) in steps of
# 1 ms in place of 10, hand Premiere's sound buffers on and back as they play (the launcher then sets 20 ms of MME
# latency in place of 30), and give Wine's sound threads the priority they ask for (docs/performance.md). Wine's
# Wayland driver takes no drops and draws every title bar itself, in the classic Windows look; winewayland.so of
# wine-speed/ takes drops and files on the clipboard, and has the compositor draw the frames (PRNUX_DISPLAY=wayland,
# docs/how-it-works.md). comdlg32.dll of wine-speed/ draws the controls that a program adds to the file dialog anew when
# it enables or disables them (the Import Folder button of Premiere's Import dialog looked enabled while it was not),
# opens the dialog large, takes a selection of many files at once, and makes editing copies of the files that Premiere
# does not import when the launcher names a converter (docs/media.md). With NVIDIA's EGL, Wine's X11 driver has no
# OpenGL window format with alpha; winex11.so of wine-speed/ adds them, after the formats that programs got before, so
# that BCC Title Studio's Composite view draws (docs/how-it-works.md). dxgi.dll and dcomp.dll of wine-speed/ give Wine's
# own Direct3D the composition swapchains and DirectComposition that a program drawing with Direct2D through them needs
# (Mister Horse Product Manager, which takes them in place of DXVK's alone: scripts/companion_apps.py); DXVK programs,
# Premiere among them, do not load them. ucrtbase.dll of wine-speed/ lets a thread read a number while another one
# changes the locale; Wine's own used freed memory then, and some starts of Premiere ended (docs/how-it-works.md).
# scripts/window_text.py changes one instruction of user32.dll: GetWindowTextA gives an empty text for a handle that is
# no window, as on Windows, in place of a text that an earlier call left in the heap. Sapphire's plug-ins find the box
# that they show while their Preset Browser is open by its title; with the stale text they took handle 0 for it, and
# Premiere and the Preset Browser waited for each other (docs/how-it-works.md).
# scripts/opencl_queue.py adds clCreateCommandQueueWithProperties to opencl.dll: Premiere's OpenCL renderer needs it on
# AMD GPUs, and the launcher lets Premiere take the GPU only when it is there.
# Only the installer's own runner changes, only files known by their SHA-256, and the runner's own files stay in
# backups/runner-stock (--stock-wine puts them back).
RT_LIB="$PRNUX_HOME/runner/lib/wine"
W32U="$RT_LIB/x86_64-unix/win32u.so"
U32="$RT_LIB/x86_64-windows/user32.dll"
OCL="$RT_LIB/x86_64-windows/opencl.dll"
STOCK="$PRNUX_HOME/backups/runner-stock"
# NAME, its folder in lib/wine, the SHA-256 of the runner's own and of wine-speed/'s
SPEED_FILES="gdiplus.dll x86_64-windows $GDIPLUS_STOCK_SHA $GDIPLUS_SHA
winmm.dll x86_64-windows $WINMM_STOCK_SHA $WINMM_SHA
comdlg32.dll x86_64-windows $COMDLG32_STOCK_SHA $COMDLG32_SHA
winepulse.so x86_64-unix $WINEPULSE_STOCK_SHA $WINEPULSE_SHA
winewayland.so x86_64-unix $WINEWAYLAND_STOCK_SHA $WINEWAYLAND_SHA
winex11.so x86_64-unix $WINEX11_STOCK_SHA $WINEX11_SHA
dxgi.dll x86_64-windows $DXGI_STOCK_SHA $DXGI_SHA
dcomp.dll x86_64-windows $DCOMP_STOCK_SHA $DCOMP_SHA
mlang.dll x86_64-windows $MLANG_STOCK_SHA $MLANG_SHA
ucrtbase.dll x86_64-windows $UCRTBASE_STOCK_SHA $UCRTBASE_SHA"
sha_of() { sha256sum "$1" 2> /dev/null | cut -c1-64; }
# put_file SRC DEST: a new file renamed over the old one, so that a Wine that runs keeps the one it has open
put_file() { cp -f "$1" "$2.prnux-new" && chmod --reference="$2" "$2.prnux-new" && mv -f "$2.prnux-new" "$2"; }
if [ "$WINE_BIN_DIR" != "$PRNUX_HOME/runner/bin" ]; then
    note "skipped: the runner in $WINE_BIN_DIR is not the installer's own"
elif [ "$STOCK_WINE" = 1 ]; then
    while read -r name dir stock_sha sha <&3; do
        if [ "$(sha_of "$RT_LIB/$dir/$name")" != "$stock_sha" ] && [ "$(sha_of "$STOCK/$name")" = "$stock_sha" ]; then
            run "putting the runner's own $name back" put_file "$STOCK/$name" "$RT_LIB/$dir/$name"
        fi
    done 3<<< "$SPEED_FILES"
    if [ "$(sha_of "$W32U")" != "$WIN32U_STOCK_SHA" ] && [ "$(sha_of "$STOCK/win32u.so")" = "$WIN32U_STOCK_SHA" ]; then
        run "putting the runner's own win32u.so back" put_file "$STOCK/win32u.so" "$W32U"
    fi
    if [ "$(sha_of "$U32")" != "$USER32_STOCK_SHA" ] && [ "$(sha_of "$STOCK/user32.dll")" = "$USER32_STOCK_SHA" ]; then
        run "putting the runner's own user32.dll back" put_file "$STOCK/user32.dll" "$U32"
    fi
    if [ "$(sha_of "$OCL")" != "$OPENCL_STOCK_SHA" ] && [ "$(sha_of "$STOCK/opencl.dll")" = "$OPENCL_STOCK_SHA" ]; then
        run "putting the runner's own opencl.dll back" put_file "$STOCK/opencl.dll" "$OCL"
    fi
    good "the runner keeps its own gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll, mlang.dll, ucrtbase.dll, font cache, user32.dll and opencl.dll (--stock-wine)"
else
    mkdir -p "$STOCK"
    built=0
    while read -r name dir stock_sha sha <&3; do
        dest="$RT_LIB/$dir/$name"
        CUR=$(sha_of "$dest")
        [ "$CUR" = "$stock_sha" ] && cp -f "$dest" "$STOCK/$name"
        if [ "$CUR" = "$sha" ] && [ "$BUILD_SPEED" = 0 ]; then
            good "$name of wine-speed/ is in the runner"
        elif [ "$(sha_of "$STOCK/$name")" != "$stock_sha" ]; then
            note "the runner's $name is not the one this installer knows: left as it is"
        elif [ "$BUILD_SPEED" = 1 ]; then
            if [ "$built" = 0 ]; then
                mkdir -p "$DL/wine-speed"
                run "building gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll, mlang.dll and ucrtbase.dll from wine-speed/ (downloads Wine's source)" \
                    env WORK="$DL/wine-speed" bash "$HERE/wine-speed/build.sh" "$DL/wine-speed"
                built=1
            fi
            run "putting the $name built here into the runner" put_file "$DL/wine-speed/$name" "$dest"
        elif [ "$(sha_of "$HERE/wine-speed/$name")" = "$sha" ]; then
            run "putting wine-speed/$name into the runner (checked by SHA-256)" put_file "$HERE/wine-speed/$name" "$dest"
        else
            note "wine-speed/$name does not have the SHA-256 that this installer pins: the runner keeps its own (--build-wine-speed builds one)"
        fi
    done 3<<< "$SPEED_FILES"
    CUR=$(sha_of "$W32U")
    [ "$CUR" = "$WIN32U_STOCK_SHA" ] && cp -f "$W32U" "$STOCK/win32u.so"
    if [ "$CUR" = "$WIN32U_FAST_SHA" ]; then
        good "Wine keeps 64 unused fonts (win32u.so)"
    elif [ "$CUR" != "$WIN32U_STOCK_SHA" ]; then
        note "the runner's win32u.so is not the one this installer knows: its font cache is left as it is"
    elif ! have python3; then
        note "python3 is missing: Wine's font cache stays at 10 fonts, and Premiere's interface loads fonts again on each redraw"
    else
        run "raising Wine's font cache from 10 to 64 fonts (win32u.so)" python3 -I "$HERE/scripts/font_cache.py" "$W32U" 64
        if [ "$(sha_of "$W32U")" != "$WIN32U_FAST_SHA" ]; then
            put_file "$STOCK/win32u.so" "$W32U"
            note "win32u.so did not come out as expected: the runner's own is back"
        fi
    fi
    CUR=$(sha_of "$U32")
    [ "$CUR" = "$USER32_STOCK_SHA" ] && cp -f "$U32" "$STOCK/user32.dll"
    if [ "$CUR" = "$USER32_FIX_SHA" ]; then
        good "GetWindowTextA gives an empty text for a handle that is no window (user32.dll)"
    elif [ "$CUR" != "$USER32_STOCK_SHA" ]; then
        note "the runner's user32.dll is not the one this installer knows: its GetWindowTextA is left as it is"
    elif ! have python3; then
        note "python3 is missing: user32.dll stays as it is, and Sapphire's Preset Browser can leave Premiere waiting"
    else
        soft "making GetWindowTextA give an empty text for a handle that is no window (user32.dll)" \
            python3 -I "$HERE/scripts/window_text.py" "$U32"
        if [ "$(sha_of "$U32")" != "$USER32_FIX_SHA" ]; then
            put_file "$STOCK/user32.dll" "$U32"
            note "user32.dll did not come out as expected: the runner's own is back"
        fi
    fi
    CUR=$(sha_of "$OCL")
    [ "$CUR" = "$OPENCL_STOCK_SHA" ] && cp -f "$OCL" "$STOCK/opencl.dll"
    if [ "$CUR" = "$OPENCL_FIX_SHA" ]; then
        good "opencl.dll has clCreateCommandQueueWithProperties"
    elif [ "$CUR" != "$OPENCL_STOCK_SHA" ]; then
        note "the runner's opencl.dll is not the one this installer knows: it is left as it is"
    elif ! have python3; then
        note "python3 is missing: opencl.dll stays as it is, and Premiere renders in software on AMD GPUs"
    else
        soft "adding clCreateCommandQueueWithProperties to opencl.dll" python3 -I "$HERE/scripts/opencl_queue.py" "$OCL"
        if [ "$(sha_of "$OCL")" != "$OPENCL_FIX_SHA" ]; then
            put_file "$STOCK/opencl.dll" "$OCL"
            note "opencl.dll did not come out as expected: the runner's own is back"
        fi
    fi
fi

# install_mesa dzn|gl: unpacks a prebuilt Mesa package after checking what it holds, and that its libraries load here
install_mesa() {
    local comp=$1 asset sha prefix check file stage parent bad l
    if [ "$comp" = dzn ]; then asset=$DZN_ASSET; sha=$DZN_SHA; prefix=$DZN_PREFIX; check="lib/libvulkan_dzn.so"
    else asset=$GL_ASSET; sha=$GL_SHA; prefix=$PRNUX_GL_PREFIX; check="lib/libEGL.so.1"; fi
    fetch "$MESA_BASE/$asset" "$DL/$asset" "$sha"
    file="$DL/$asset"
    tar --zstd -tf "$file" | grep -qE '^/|(^|/)\.\.(/|$)' && die "$asset holds unsafe file names"
    tar --zstd -tvf "$file" | cut -c1 | grep -qv '[-dl]' && die "$asset holds special files"
    parent=$(dirname "$prefix"); mkdir -p "$parent"
    stage=$(mktemp -d "$parent/.premierenux-unpack.XXXXXX") || die "cannot write in $parent"
    tar --zstd -xf "$file" -C "$stage" || { rm -rf "$stage"; die "cannot unpack $asset"; }
    chmod 755 "$stage"
    for l in $check; do
        [ -f "$stage/$l" ] || { rm -rf "$stage"; die "$asset has no $l"; }
        bad=$(LD_LIBRARY_PATH="$stage/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd -r "$stage/$l" 2>&1 | grep -E 'not found|undefined symbol' | head -n 4 | tr '\n' ';')
        [ -z "$bad" ] || { rm -rf "$stage"; die "$l does not load on this system: $bad"; }
    done
    rm -rf "$prefix"
    mv "$stage" "$prefix"
    printf '%s\n' "$sha" > "$prefix/.asset-sha256"
    [ "$comp" = dzn ] && prnux_write_dzn_icd
    return 0
}
# a package of another build than the pinned one (an older release) is replaced
mesa_current() { # PREFIX SHA
    [ "$(cat "$1/.asset-sha256" 2> /dev/null)" = "$2" ]
}

step "Vulkan driver (dzn)"
if [ "$DZN" = 1 ]; then
    if [ -f "$(prnux_dzn_icd)" ] && [ -f "$DZN_PREFIX/lib/libvulkan_dzn.so" ] && mesa_current "$DZN_PREFIX" "$DZN_SHA" && [ "$FORCE" = 0 ]; then
        good "found: $(prnux_dzn_icd)"
    else
        [ -f "$DZN_PREFIX/lib/libvulkan_dzn.so" ] && note "the installed dzn is not the pinned build; replacing it"
        install_mesa dzn; good "installed: $(prnux_dzn_icd)"
    fi
else
    good "not needed: the host's own Vulkan driver is used"
fi
step "OpenGL driver (Mesa EGL and d3d12)"
if [ "$DZN" = 1 ]; then
    if [ -f "$PRNUX_GL_PREFIX/lib/libEGL.so.1" ] && mesa_current "$PRNUX_GL_PREFIX" "$GL_SHA" && [ "$FORCE" = 0 ]; then
        good "found: $PRNUX_GL_PREFIX"
    else
        [ -f "$PRNUX_GL_PREFIX/lib/libEGL.so.1" ] && note "the installed OpenGL driver is not the pinned build; replacing it"
        install_mesa gl; good "installed: $PRNUX_GL_PREFIX"
    fi
else
    good "not needed: the host's own OpenGL driver is used"
fi

# keep the locations for the other scripts
mkdir -p "$(dirname "$PRNUX_CONFIG")"; touch "$PRNUX_CONFIG"
for kv in "PRNUX_HOME=$PRNUX_HOME" "WINE_BIN_DIR=$WINE_BIN_DIR" "WINEPREFIX=$WINEPREFIX" "PP_DIR=$PP_DIR" "DZN_PREFIX=$DZN_PREFIX" "PRNUX_GL_PREFIX=$PRNUX_GL_PREFIX"; do
    sed -i "/^${kv%%=*}=/d" "$PRNUX_CONFIG"
    printf '%s\n' "$kv" >> "$PRNUX_CONFIG"
done
# With the CUDA bridge visible Premiere picks its CUDA renderer. Its Program monitor stays blank (white or black) on the
# DirectX display path, which the launcher turns off for Premiere Pro 25 and newer (scripts/premiere_settings.py).
sed -i '/^PRNUX_DISABLE_CUDA=/d' "$PRNUX_CONFIG"
[ "$CUDA" = 1 ] || echo "PRNUX_DISABLE_CUDA=1" >> "$PRNUX_CONFIG"

prnux_env
SYS32="$PFX/windows/system32"
SYS64="$PFX/windows/syswow64"

prefix_complete() {
    [ -f "$WINEPREFIX/system.reg" ] && [ -f "$SYS32/kernel32.dll" ] && [ -f "$SYS64/kernel32.dll" ]
}

step "Wine prefix"
if prefix_complete && [ "$FORCE" = 0 ]; then
    good "found: $WINEPREFIX"
else
    if [ -n "$(ls -A "$WINEPREFIX" 2> /dev/null)" ] && ! prefix_complete; then
        mv "$WINEPREFIX" "$WINEPREFIX.unfinished-$(date +%Y%m%d_%H%M%S)" && note "the prefix was incomplete (an interrupted install?); it is kept aside"
    fi
    mkdir -p "$WINEPREFIX"
    run "creating the prefix" wineboot -i
    run "setting Windows 10" wine reg add 'HKCU\Software\Wine' /v Version /d win10 /f
    settle
fi

step "Visual C++ runtime, d3dcompiler, core fonts"
if grep -qx vcrun2022 "$WINEPREFIX/winetricks.log" 2> /dev/null && grep -qx d3dcompiler_47 "$WINEPREFIX/winetricks.log" 2> /dev/null && [ "$FORCE" = 0 ]; then
    good "found"
else
    fetch "$WT_URL" "$DL/winetricks-20250102" "$WT_SHA"
    mkdir -p "$PRNUX_HOME/bin"
    install -m 755 "$DL/winetricks-20250102" "$PRNUX_HOME/bin/winetricks"
    # the pinned winetricks need not ask GitHub for its newest version on each run
    export WINETRICKS_LATEST_VERSION_CHECK=disabled
    run "winetricks vcrun2022 d3dcompiler_47 (slow)" "$PRNUX_HOME/bin/winetricks" -q vcrun2022 d3dcompiler_47
    # the forum guide asks for corefonts too; the Arial/Times substitutes of the Liberation fonts cover the lookups,
    # so a download problem is not fatal
    soft "winetricks corefonts" "$PRNUX_HOME/bin/winetricks" -q corefonts
    settle
fi

step "DXVK and vkd3d-proton"
if [ -f "$SYS32/dxgi.dll" ] && ! grep -aq "Wine builtin DLL" "$SYS32/dxgi.dll" && [ -f "$SYS32/d3d12.dll" ] && ! grep -aq "Wine builtin DLL" "$SYS32/d3d12.dll" && [ "$FORCE" = 0 ]; then
    good "found"
else
    fetch "$DXVK_URL" "$DL/dxvk-3.0.1.tar.gz" "$DXVK_SHA" &
    dxvk_pid=$!
    fetch "$VKD3D_URL" "$DL/vkd3d-proton-3.0.1.tar.zst" "$VKD3D_SHA" &
    vkd3d_pid=$!
    download_failed=0
    wait "$dxvk_pid" || download_failed=1
    wait "$vkd3d_pid" || download_failed=1
    [ "$download_failed" = 0 ] || die "DXVK or vkd3d-proton download failed"
    run "unpacking DXVK" tar -xzf "$DL/dxvk-3.0.1.tar.gz" -C "$DL"
    for dll in d3d9 d3d10core d3d11 dxgi; do
        cp "$DL/dxvk-3.0.1/x64/$dll.dll" "$SYS32/"
        cp "$DL/dxvk-3.0.1/x32/$dll.dll" "$SYS64/"
        run "override $dll" wine reg add 'HKCU\Software\Wine\DllOverrides' /v "$dll" /d "native,builtin" /f
    done
    rm -rf "$DL/vkd3d-proton-3.0.1"
    run "unpacking vkd3d-proton" tar --zstd -xf "$DL/vkd3d-proton-3.0.1.tar.zst" -C "$DL"
    settle
    run "installing vkd3d-proton" bash -c "cd '$DL/vkd3d-proton-3.0.1' && ./setup_vkd3d_proton.sh install"
    settle
fi

step "CUDA bridge"
if [ "$CUDA" = 1 ]; then
    if [ -f "$SYS32/nvcuda.dll" ] && [ "$FORCE" = 0 ]; then
        good "found"
    else
        fetch "$NVLIBS_URL" "$DL/nvidia-libs-v1.0.2.tar.xz" "$NVLIBS_SHA"
        mkdir -p "$WINEPREFIX/nvidia-libs"
        run "unpacking nvidia-libs" tar -xJf "$DL/nvidia-libs-v1.0.2.tar.xz" -C "$WINEPREFIX/nvidia-libs"
        run "installing nvidia-libs" "$WINEPREFIX/nvidia-libs/nvidia-libs-v1.0.2/setup_nvlibs.sh" install
        settle
    fi
else
    good "skipped"
fi

step "Windows components Premiere needs"
# a component comes from the Windows root when it is there; otherwise the copy already in the prefix stays
comp_copy() { # DESCRIPTION SRC DST
    if [ -d "$2" ]; then run "$1 ($(du -sh "$2" 2> /dev/null | cut -f1))" copy_tree "$2" "$3"
    elif [ -d "$3" ]; then good "$1: kept (already in the prefix)"
    else note "$1: not found"; fi
}
# Premiere's start needs the native msxml3 pair of Windows: the Win7 build of winetricks is unloaded again by Wine and
# has no resource DLL (msxml3r.dll)
if [ -f "$MSXML_SRC/System32/msxml3.dll" ] && [ -f "$MSXML_SRC/System32/msxml3r.dll" ]; then
    cp -f "$MSXML_SRC/System32/msxml3.dll" "$MSXML_SRC/System32/msxml3r.dll" "$SYS32/"
    [ -f "$MSXML_SRC/SysWOW64/msxml3.dll" ] && cp -f "$MSXML_SRC/SysWOW64/msxml3.dll" "$MSXML_SRC/SysWOW64/msxml3r.dll" "$SYS64/"
fi
if [ -f "$SYS32/msxml3r.dll" ]; then run "msxml3 override (native, builtin)" wine reg add 'HKCU\Software\Wine\DllOverrides' /v msxml3 /d "native,builtin" /f; fi
# Adobe's fonts: Creative Cloud installs them system-wide on Windows
FONTS="$PFX/windows/Fonts"
mkdir -p "$FONTS"
NF=0
for f in "$WIN"/Windows/Fonts/Adobe*.otf "$WIN"/Windows/Fonts/Minion*.otf "$WIN"/Windows/Fonts/Myriad*.otf \
         "$WIN"/Windows/Fonts/SourceCodePro*.ttf "$WIN"/Windows/Fonts/SourceSansPro*.ttf "$PP_SRC"/pdfl/Fonts/*.otf; do
    [ -f "$f" ] && { cp -f "$f" "$FONTS/"; NF=$((NF + 1)); }
done
good "$NF Adobe font files copied into the prefix"
comp_copy "Adobe Desktop Common (NGL)" "$ADC64_SRC" "$ADC64_DST"
comp_copy "Adobe Desktop Common x86 (IPC broker)" "$ADC32_SRC" "$ADC32_DST"
if [ "$WEBVIEW" = 1 ]; then comp_copy "Edge WebView2 runtime" "$WV_SRC" "$WV_DST"; fi

step "Object Mask models"
if [ "$PP_MAJOR" -lt 25 ]; then
    good "not needed: Object Mask came with Premiere Pro 25"
elif [ -n "$ML_SRC" ] && ! { [ -d "$ML_DST/$ML_ID/ObjectMask" ] && [ "$FORCE" = 0 ]; }; then
    run "copying $(du -sh "$ML_SRC" 2> /dev/null | cut -f1) to the prefix" copy_tree "$ML_SRC" "$ML_DST/$ML_ID/ObjectMask"
elif compgen -G "$ML_DST/*/ObjectMask" > /dev/null; then
    good "found: $ML_DST"
else
    note "Object Mask needs the folder \"$ML_REL/<id>/ObjectMask\" of your Windows files and it was not found"
    say "         run again with --windows DIR (DIR holds \"Program Files\"), or copy that folder to $ML_DST/<id>/"
fi

step "WinRT JsonObject shim"
SHIM_FILE="$HERE/winrt-json/premierenux_json.dll"
if [ "$BUILD_SHIM" = 0 ] && [ "$(sha256sum "$SHIM_FILE" 2> /dev/null | cut -c1-64)" = "$SHIM_SHA" ]; then
    cp -f "$SHIM_FILE" "$SYS32/premierenux_json.dll"
    good "premierenux_json.dll (checked by SHA-256)"
else
    have x86_64-w64-mingw32-gcc || die "building the shim needs the MinGW-w64 cross compiler ($(prnux_pkg_hint mingw-w64))"
    run "building premierenux_json.dll" bash "$HERE/winrt-json/build.sh" "$SYS32/premierenux_json.dll"
fi
run "registering Windows.Data.Json.JsonObject" wine reg add 'HKLM\Software\Microsoft\WindowsRuntime\ActivatableClassId\Windows.Data.Json.JsonObject' /v DllPath /t REG_SZ /d 'C:\windows\system32\premierenux_json.dll' /f
settle

step "Premiere Pro files"
if [ "$PP_SRC" = "$PP_DIR" ] || { [ -f "$PP_DIR/Adobe Premiere Pro.exe" ] && [ "$FORCE" = 0 ]; }; then
    good "already in $PP_DIR"
else
    run "copying $(du -sh "$PP_SRC" 2> /dev/null | cut -f1) to $PP_DIR" copy_tree "$PP_SRC" "$PP_DIR"
fi
# Premiere loads icuin.dll / icuuc.dll; the Windows install only has the versioned names (the forum guide: duplicate, do not rename)
for base in icuin icuuc; do
    src=$(ls "$PP_DIR"/${base}[0-9]*.dll 2> /dev/null | head -n 1)
    [ -n "$src" ] && [ ! -f "$PP_DIR/$base.dll" ] && cp "$src" "$PP_DIR/$base.dll" && good "$(basename "$src") also as $base.dll"
done
chmod -R u+rwX,go+rX "$PP_DIR" 2> /dev/null || true

# Premiere's Windows setup leaves registry values by which plug-in installers find it and its common plug-in folder; the
# companion apps of scripts/companion_apps.py (Mister Horse Product Manager) get their Wine settings
if have python3 && python3 -I "$HERE/scripts/companion_apps.py" registry "$DL/premierenux.reg"; then
    run "registry values for plug-in installers and companion apps" wine regedit /S "$(winepath -w "$DL/premierenux.reg")"
    settle
fi

step "Scripts and menu entry"
mkdir -p "$PRNUX_HOME/scripts"
cp "$HERE"/scripts/*.sh "$HERE"/scripts/*.py "$PRNUX_HOME/scripts/"
chmod 755 "$PRNUX_HOME"/scripts/*.sh "$PRNUX_HOME"/scripts/*.py
# scripts of earlier versions whose work the C helpers do now
rm -f "$PRNUX_HOME"/scripts/{cpu_latency,premiere_latency,premiere_panels,ui_fonts,media_drop,premiere_renderer}.py
if [[ $COMPOSER == 1 ]]; then
    run "building Animation Composer support" bash "$HERE/composer/install.sh"
elif [[ $COMPOSER == auto ]]; then
    if ! bash "$HERE/composer/install.sh" >> "$LOG" 2>&1; then
        note "Animation Composer setup failed. See $LOG and retry with bash composer/install.sh before installing the plug-in."
    else
        good "Animation Composer support installed"
    fi
fi
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$APPS"
# Adobe setup in a prefix of its own (--setup) once ran with winemenubuilder: Wine added an "Adobe Premiere Pro" menu
# entry and a .prproj type that start Premiere in that prefix, without these scripts. Entries that name it go.
SETUP_BASE="${XDG_DATA_HOME:-$HOME/.local/share}/premierenux-setup"
while IFS= read -r -d '' entry; do
    if grep -q -F "$SETUP_BASE/" "$entry"; then
        rm -f -- "$entry" && good "removed $entry (it started Premiere in the setup prefix)"
    fi
done < <(find "$APPS" -maxdepth 1 -name 'wine-*.desktop' -print0 2> /dev/null
         find "$APPS/wine" -name '*.desktop' -print0 2> /dev/null)
# .prproj files open through the launcher. The glob outweighs a type that winemenubuilder made for them.
MIME_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/mime"
mkdir -p "$MIME_DIR/packages"
cat > "$MIME_DIR/packages/premierenux.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-premiere-project">
    <comment>Adobe Premiere Pro project</comment>
    <glob pattern="*.prproj" weight="60"/>
  </mime-type>
</mime-info>
XML
LAUNCH_EXEC=$(python3 -I "$HERE/scripts/file_menus.py" exec "$PRNUX_HOME/scripts/launch_premiere.sh") || die "Cannot format the desktop command"
PLUGIN_EXEC=$(python3 -I "$HERE/scripts/file_menus.py" exec "$PRNUX_HOME/scripts/install_plugin.sh") || die "Cannot format the desktop command"
cat > "$APPS/premierenux.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$PP_NAME
Comment=Adobe Premiere Pro under Wine (PremiereNux)
Exec=$LAUNCH_EXEC %f
Icon=video-x-generic
Terminal=false
Categories=AudioVideo;Video;AudioVideoEditing;
MimeType=application/x-premiere-project;
StartupWMClass=adobe premiere pro.exe
Actions=Home;LowLatency;Buffered;Steady;CPU;Plugin;Plugins;

[Desktop Action Home]
Name=Start without opening a project
Name[tr]=Proje açmadan başlat
Exec=$LAUNCH_EXEC --home

[Desktop Action Plugin]
Name=Install Premiere plug-in
Name[tr]=Premiere eklentisi kur
Exec=$PLUGIN_EXEC --gui

[Desktop Action Plugins]
Name=Premiere plug-ins and extensions
Name[tr]=Premiere eklentileri ve uzantıları
Exec=$PLUGIN_EXEC --list --gui

[Desktop Action LowLatency]
Name=Try 10 ms audio latency
Name[tr]=10 ms ses gecikmesini dene
Exec=/usr/bin/env PULSE_LATENCY_MSEC=10 $LAUNCH_EXEC

[Desktop Action Buffered]
Name=Try 20 ms audio latency
Name[tr]=20 ms ses gecikmesini dene
Exec=/usr/bin/env PULSE_LATENCY_MSEC=20 $LAUNCH_EXEC

[Desktop Action Steady]
Name=Try 40 ms audio latency (busy CPU)
Name[tr]=40 ms ses gecikmesini dene (yoğun işlemci)
Exec=/usr/bin/env PULSE_LATENCY_MSEC=40 $LAUNCH_EXEC

[Desktop Action CPU]
Name=Use software rendering
Name[tr]=Yazılımla işle
Exec=/usr/bin/env PRNUX_DISABLE_CUDA=1 $LAUNCH_EXEC
EOF
# file_menus.py also registers the plug-in types and refreshes both databases after all entries are in place.
if have python3; then
    while IFS= read -r entry; do good "menu entry: $entry"; done < <(python3 -I "$PRNUX_HOME/scripts/companion_apps.py" entries)
    while IFS= read -r line; do
        case "$line" in
            *": left alone ("*) note "$line" ;;
            *) good "file manager: $line" ;;
        esac
    done < <(python3 -I "$PRNUX_HOME/scripts/file_menus.py" install "$PRNUX_HOME/scripts/install_plugin.sh")
else
    note "python3 is missing: plug-in installation from file managers is unavailable"
    if have update-mime-database; then update-mime-database "$MIME_DIR" > /dev/null 2>&1 || true; fi
    if have update-desktop-database; then update-desktop-database -q "$APPS" 2> /dev/null || true; fi
fi
good "menu entry: $APPS/premierenux.desktop (it also opens .prproj files)"
# The same entry on the desktop. KDE and most file managers start a desktop file from there only when it is executable;
# GNOME's desktop icons and Xfce also want it marked as trusted (gio metadata, ignored where gvfs does not run).
if [ -n "$DESK" ]; then
    ICON="$DESK/premierenux.desktop"
    if mkdir -p -- "$DESK" && install -m 755 "$APPS/premierenux.desktop" "$ICON"; then
        if have gio; then
            gio set "$ICON" metadata::trusted true > /dev/null 2>&1 || true
            sum=$(sha256sum "$ICON" | cut -c1-64)
            gio set -t string "$ICON" metadata::xfce-exe-checksum "$sum" > /dev/null 2>&1 || true
        fi
        good "desktop shortcut: $ICON"
        DESK_DONE=1
    else
        note "could not write the desktop shortcut $ICON"
    fi
fi

step "Drop library"
# Wine's X11 driver hands dropped files to Premiere inside its handler of the drop message; a dialog that Premiere opens
# there takes no input without this library (x11-drop/premierenux_drop.c). On Xwayland the driver reads the screen as
# black, and so do Premiere's eyedroppers without it. The launcher loads it with LD_PRELOAD.
DROP_LIB="$PRNUX_HOME/lib/premierenux_drop.so"
if have cc || have gcc || have clang; then
    soft "building native startup checks" bash "$HERE/launch/build.sh" "$PRNUX_HOME/lib"
    soft "building the native latency helper" bash "$HERE/latency/build.sh" "$PRNUX_HOME/lib/premierenux-latency"
    soft "building the native X11 popup helper" bash "$HERE/x11-panels/build.sh" "$PRNUX_HOME/lib/premierenux-panels"
    soft "building premierenux_drop.so" bash "$HERE/x11-drop/build.sh" "$DROP_LIB"
    soft "building premierenux_frames.so" bash "$HERE/frame-buffers/build.sh" "$PRNUX_HOME/lib/premierenux_frames.so"
    soft "building premierenux_images.so" bash "$HERE/image-maps/build.sh" "$PRNUX_HOME/lib"
    soft "building premierenux_menus.so" bash "$HERE/menu-fix/build.sh" "$PRNUX_HOME/lib/premierenux_menus.so"
    soft "building premierenux_opencl.so" bash "$HERE/opencl/build.sh" "$PRNUX_HOME/lib/premierenux_opencl.so"
    if prnux_amd_gpu; then
        soft "building the HIP DLLs for Sapphire" bash "$HERE/hip/build.sh" "$PRNUX_HOME/lib/hip" "$WINE_BIN_DIR/winegcc"
        prnux_rocm_lib libamdhip64.so > /dev/null && prnux_rocm_lib libhipfft.so > /dev/null ||
            note "Boris FX Sapphire renders on the CPU without AMD's HIP runtime and hipFFT (Arch: hip-runtime-amd hipfft)"
    fi
else
    note "no C compiler: a dialog that Premiere opens for dropped files will take no input, and the eyedroppers take black on Xwayland ($(prnux_pkg_hint gcc))"
fi

step "NukeAV H.264 and Opus importer"
run "installing direct MP4 playback and setting NukeAV's audio-cache policy" \
    python3 -I "$PRNUX_HOME/scripts/nukeav_setup.py" --prefix "$WINEPREFIX"
# NukeAV alone loses frames at 1080p60 and exports 1080p H.264 at about a fifth of the speed (docs/performance.md), so
# an NVIDIA card gets the reader of playback/ along with it. NukeAV stays as it is where the build fails.
if [ "$HAVE_CUDA" = 1 ]; then
    if have gcc && have as && have objcopy && have pkg-config && pkg-config --exists libavformat libavcodec libavutil; then
        soft "building the NVDEC reader for NukeAV" python3 -IB "$HERE/playback/install.py" --prefix "$WINEPREFIX" \
            --winegcc "$WINE_BIN_DIR/winegcc"
    else
        note "no compiler or FFmpeg development files: NukeAV decodes HEVC and Opus recordings without NVDEC (playback/README.md)"
    fi
fi

step "Present layer"
# A window that DXVK or vkd3d-proton shows inside another one (a child window, as Premiere's monitors are on the DirectX
# display path) gets its Vulkan images through an X window off the screen. Wine copies each one right after the
# present, and the X server sometimes draws the new image there only after that copy: the frame then shows late or not
# at all. The Vulkan layer of vk-present/ has such a present return once the image is drawn; the launcher turns it on.
PRESENT_LIB="$PRNUX_HOME/lib/premierenux_present.so"
if have cc || have gcc || have clang; then
    soft "building premierenux_present.so" bash "$HERE/vk-present/build.sh" "$PRESENT_LIB" \
        "$PRNUX_HOME/share/vulkan/implicit_layer.d"
else
    note "no C compiler: a frame that DXVK shows in a child window can come late, or not at all ($(prnux_pkg_hint gcc))"
fi

step "Audio"
# Without a sound output Wine reports no device and Premiere stops at a modal box "No output device is available".
# The launcher looks for a server that answers each time it starts (PRNUX_AUDIO_CHECK=0 skips that).
AUDIO=$( prnux_audio_setup; echo "$PRNUX_AUDIO|$PRNUX_AUDIO_INFO" )
case "${AUDIO%%|*}" in
    ok) good "sound server answers: ${AUDIO#*|}" ;;
    none) note "no sound server answers. Start PulseAudio, or PipeWire with its pulse server (pipewire-pulse), before you start Premiere; without one it stops at 'No output device is available'" ;;
    *) note "pactl is not installed, so the sound server was not checked ($(prnux_pkg_hint pactl))" ;;
esac
STILL=$(prnux_libs_missing "libpulse.so.0 libasound.so.2" | tr '\n' ' ')
[ -z "$STILL" ] || note "missing audio libraries: $STILL"

step "Check"
FAIL=0
chk() { if "$@" > /dev/null 2>&1; then good "$CHK_DESC"; else note "$CHK_DESC: FAILED"; FAIL=1; fi; }
CHK_DESC="Wine runner starts"; chk "$WINE_BIN_DIR/wine" --version
[ "$DZN" = 1 ] && { CHK_DESC="dzn driver file"; chk test -f "$DZN_PREFIX/lib/libvulkan_dzn.so"; }
CHK_DESC="Adobe Premiere Pro.exe in the prefix"; chk test -f "$PP_DIR/Adobe Premiere Pro.exe"
CHK_DESC="JSON shim in the prefix"; chk test -f "$SYS32/premierenux_json.dll"
CHK_DESC="Adobe Desktop Common in the prefix"; chk test -d "$ADC64_DST/NGL"
[ "$PP_MAJOR" -ge 25 ] && { CHK_DESC="Object Mask models in the prefix"; chk bash -c 'compgen -G "$1" > /dev/null' _ "$ML_DST/*/ObjectMask"; }
CHK_DESC="fonts visible to Wine (fc-list)"; chk sh -c '[ "$(fc-list | wc -l)" -gt 100 ]'
if [ -r /dev/ntsync ]; then good "NTSync: Wine waits in the kernel (/dev/ntsync)"
elif [ "$LOAD_NTSYNC" = 1 ]; then note "NTSync: the ntsync module did not load ($LOG), so Wine waits through the wineserver"
else note "NTSync: $(ntsync_plan)"; fi

ELAPSED=$(( $(date +%s) - T0 ))
if [ "$ELAPSED" -lt 90 ]; then head1 "Done in $ELAPSED s"; else head1 "Done in $(( (ELAPSED + 30) / 60 )) min"; fi
[ -z "${SETUP_ID:-}" ] || printf '%s\n' "$SETUP_ID" > "$PRNUX_HOME/.setup-media"
say "  Start:      $PRNUX_HOME/scripts/launch_premiere.sh   (or the \"$PP_NAME\" menu entry${DESK_DONE:+ or desktop shortcut})"
say "  Problems:   $PRNUX_HOME/scripts/doctor.sh   (prints what a bug report needs)"
say "  Remove:     $PRNUX_HOME/scripts/uninstall.sh"
say "  Log:        $LOG"
[ "$FAIL" = 0 ] || exit 1
