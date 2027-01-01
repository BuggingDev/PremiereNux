#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks wine-speed/ without Wine:
#  - gdiplus-fast.patch, gdiplus-text.patch and gdiplus-draw.patch: the region and pixel functions they change run next
#    to the original ones of Wine 11.17 (with staging/) on random input, and every result must match
#    (wine-speed/check/). Needs the Wine 11.17 source tarball and a C compiler. gdiplus-flush.patch applies after
#    gdiplus-fast.patch and gdiplus-text.patch, and gdiplus-draw.patch after the three.
#  - font_cache.py: on a copy of the runner's win32u.so, when the installed runner (or PRNUX_HOME's) has the one that
#    install.sh knows.
#  - window_text.py: it leaves a DLL without GetWindowTextA, and a file that is no DLL, as they are; on a copy of the
#    runner's user32.dll it gives the one that install.sh pins, when the installed runner has the one it knows.
#  - winepulse-clock.patch and winmm-clock.patch (with staging/): they apply to Wine 11.17's files. Needs the tarball.
#  - winewayland-dnd.patch and winewayland-frame.patch: they apply to Wine 11.17's files, and the file lists of the
#    first (text/uri-list and CF_HDROP) give what check/uricheck.c expects. Needs the tarball and a C compiler.
#  - comdlg32-state.patch (with staging/): it applies to Wine 11.17's files. Needs the tarball.
#  - winex11-alpha.patch and winex11-splash.patch (with staging/): they apply to Wine 11.17's files. Needs the tarball.
#  - mlang-font.patch: it applies to Wine 11.17's file. Needs the tarball.
#  - ucrtbase-locale.patch and ucrtbase-strlen.patch: they apply to Wine 11.17's files. Needs the tarball.
#  - dxgi-composition.patch: it applies to Wine 11.17's files. Needs the tarball.
#  - gdiplus.dll, winmm.dll, comdlg32.dll, winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll, mlang.dll,
#    ucrtbase.dll: the SHA-256 values that install.sh pins, and the strings in them by which doctor.sh and launch_premiere.sh know them in a runner.
#  - the installer's wine-speed/ step, on copies of the runner's own files when they are here.
#   tests/wine_speed.sh [wine-11.17.tar.xz]      (default: $WORK/wine-11.17.tar.xz, as wine-speed/build.sh keeps it)
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
pin() { sed -n "s/^$1=//p" install.sh | head -n 1; }
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

# the files in the repository are the ones install.sh accepts, and git has them (.gitignore leaves other DLLs out)
for f in gdiplus.dll:GDIPLUS_SHA winmm.dll:WINMM_SHA comdlg32.dll:COMDLG32_SHA winepulse.so:WINEPULSE_SHA \
    winewayland.so:WINEWAYLAND_SHA winex11.so:WINEX11_SHA dxgi.dll:DXGI_SHA dcomp.dll:DCOMP_SHA \
    mlang.dll:MLANG_SHA ucrtbase.dll:UCRTBASE_SHA; do
    name=${f%%:*} var=${f#*:}
    if [ "$(sha256sum "wine-speed/$name" 2> /dev/null | cut -c1-64)" = "$(pin "$var")" ]; then
        echo "wine_speed: $name has the SHA-256 of install.sh"
    else
        echo "wine_speed: FAILED: wine-speed/$name differs from $var in install.sh"; fail=1
    fi
    if git rev-parse --is-inside-work-tree > /dev/null 2>&1 &&
        ! git ls-files --error-unmatch "wine-speed/$name" > /dev/null 2>&1; then
        echo "wine_speed: FAILED: git does not have wine-speed/$name (see .gitignore)"; fail=1
    fi
done

# doctor.sh and launch_premiere.sh know these files in a runner by strings in them (Wine's trace messages); the launcher
# sets 20 ms of MME latency for Premiere only with winepulse.so and winmm.dll, and tells whether Wine's Wayland driver
# takes drops
marks=1
while IFS=: read -r name text scripts; do
    if ! LC_ALL=C grep -qaF "$text" "wine-speed/$name"; then
        echo "wine_speed: FAILED: wine-speed/$name lacks \"$text\""; marks=0
    fi
    for s in $scripts; do
        grep -qF "'$text'" "scripts/$s" || { echo "wine_speed: FAILED: scripts/$s does not look for \"$text\""; marks=0; }
    done
done << 'EOF'
winepulse.so:steady clock offset:doctor.sh launch_premiere.sh
winmm.dll:by the audio clock:doctor.sh
winmm.dll:due back by the audio clock:doctor.sh launch_premiere.sh
winewayland.so:the source sent no data within:doctor.sh launch_premiere.sh
EOF
if [ "$marks" = 1 ]; then
    echo "wine_speed: doctor.sh and launch_premiere.sh find their strings in winepulse.so, winmm.dll and winewayland.so"
else
    fail=1
fi

# font_cache.py on a copy of the runner's win32u.so
W32U="${PRNUX_HOME:-$HOME/.local/share/premierenux}/runner/lib/wine/x86_64-unix/win32u.so"
if [ -f "$W32U" ] && command -v python3 > /dev/null 2>&1; then
    cp "$W32U" "$t/win32u.so"
    case "$(sha256sum "$t/win32u.so" | cut -c1-64)" in
        "$(pin WIN32U_FAST_SHA)") echo "wine_speed: the runner's win32u.so keeps 64 fonts already (install.sh set it)" ;;
        "$(pin WIN32U_STOCK_SHA)")
            python3 -I scripts/font_cache.py "$t/win32u.so" 64 > /dev/null
            if [ "$(sha256sum "$t/win32u.so" | cut -c1-64)" = "$(pin WIN32U_FAST_SHA)" ] &&
               python3 -I scripts/font_cache.py "$t/win32u.so" 64 | grep -q 'already'; then
                echo "wine_speed: font_cache.py gives the win32u.so that install.sh pins, and leaves it so"
            else
                echo "wine_speed: FAILED: font_cache.py did not give WIN32U_FAST_SHA"; fail=1
            fi ;;
        *) echo "wine_speed: font_cache.py skipped (the runner's win32u.so is not the one install.sh knows)" ;;
    esac
else
    echo "wine_speed: font_cache.py skipped (no installed runner, or no python3)"
fi

# window_text.py fails, and changes nothing, where it does not find GetWindowTextA's code; on a copy of the runner's
# user32.dll it gives the one that install.sh pins
if command -v python3 > /dev/null 2>&1; then
    cp wine-speed/gdiplus.dll "$t/other.dll"
    printf 'no DLL' > "$t/text.dll"
    before=$(cat "$t/other.dll" "$t/text.dll" | sha256sum)
    if python3 -I scripts/window_text.py "$t/other.dll" 2> /dev/null ||
       python3 -I scripts/window_text.py "$t/text.dll" 2> /dev/null ||
       [ "$(cat "$t/other.dll" "$t/text.dll" | sha256sum)" != "$before" ] || compgen -G "$t/*.window-text-*" > /dev/null; then
        echo "wine_speed: FAILED: window_text.py took a file without GetWindowTextA's code"; fail=1
    else
        echo "wine_speed: window_text.py leaves a DLL without GetWindowTextA, and a file that is no DLL, alone"
    fi
fi
U32="${PRNUX_HOME:-$HOME/.local/share/premierenux}/runner/lib/wine/x86_64-windows/user32.dll"
if [ -f "$U32" ] && command -v python3 > /dev/null 2>&1; then
    cp "$U32" "$t/user32.dll"
    case "$(sha256sum "$t/user32.dll" | cut -c1-64)" in
        "$(pin USER32_FIX_SHA)") echo "wine_speed: the runner's user32.dll has window_text.py's change already" ;;
        "$(pin USER32_STOCK_SHA)")
            python3 -I scripts/window_text.py "$t/user32.dll" > /dev/null
            if [ "$(sha256sum "$t/user32.dll" | cut -c1-64)" = "$(pin USER32_FIX_SHA)" ] &&
               python3 -I scripts/window_text.py "$t/user32.dll" | grep -q 'already' &&
               [ "$(python3 -I scripts/window_text.py --show "$t/user32.dll")" = fixed ]; then
                echo "wine_speed: window_text.py gives the user32.dll that install.sh pins, and leaves it so"
            else
                echo "wine_speed: FAILED: window_text.py did not give USER32_FIX_SHA"; fail=1
            fi ;;
        *) echo "wine_speed: window_text.py skipped (the runner's user32.dll is not the one install.sh knows)" ;;
    esac
else
    echo "wine_speed: window_text.py on the runner's user32.dll skipped (no installed runner, or no python3)"
fi

# the installer's step on copies of the runner's own files (from the installed runner, or its backups): it puts the
# faster ones in and keeps the originals, a second run changes nothing, and --stock-wine puts the originals back
stock_copy() { # NAME SUBDIR SHA: prints a copy of the runner's own file that has this SHA-256
    local f
    for f in "$INST/runner/lib/wine/$2/$1" "$INST/backups/runner-stock/$1"; do
        [ -f "$f" ] && [ "$(sha256sum "$f" | cut -c1-64)" = "$3" ] && { printf '%s\n' "$f"; return 0; }
    done
    return 1
}
INST="${PRNUX_HOME:-$HOME/.local/share/premierenux}"
if SG=$(stock_copy gdiplus.dll x86_64-windows "$(pin GDIPLUS_STOCK_SHA)") &&
   SM=$(stock_copy winmm.dll x86_64-windows "$(pin WINMM_STOCK_SHA)") &&
   SC=$(stock_copy comdlg32.dll x86_64-windows "$(pin COMDLG32_STOCK_SHA)") &&
   SP=$(stock_copy winepulse.so x86_64-unix "$(pin WINEPULSE_STOCK_SHA)") &&
   SL=$(stock_copy winewayland.so x86_64-unix "$(pin WINEWAYLAND_STOCK_SHA)") &&
   SX=$(stock_copy winex11.so x86_64-unix "$(pin WINEX11_STOCK_SHA)") &&
   SD=$(stock_copy dxgi.dll x86_64-windows "$(pin DXGI_STOCK_SHA)") &&
   SO=$(stock_copy dcomp.dll x86_64-windows "$(pin DCOMP_STOCK_SHA)") &&
   SN=$(stock_copy mlang.dll x86_64-windows "$(pin MLANG_STOCK_SHA)") &&
   SR=$(stock_copy ucrtbase.dll x86_64-windows "$(pin UCRTBASE_STOCK_SHA)") &&
   SW=$(stock_copy win32u.so x86_64-unix "$(pin WIN32U_STOCK_SHA)") &&
   SU=$(stock_copy user32.dll x86_64-windows "$(pin USER32_STOCK_SHA)") && command -v python3 > /dev/null 2>&1; then
    h="$t/home"
    mkdir -p "$h/runner/bin" "$h/runner/lib/wine/x86_64-windows" "$h/runner/lib/wine/x86_64-unix"
    cp "$SG" "$h/runner/lib/wine/x86_64-windows/gdiplus.dll"
    cp "$SM" "$h/runner/lib/wine/x86_64-windows/winmm.dll"
    cp "$SC" "$h/runner/lib/wine/x86_64-windows/comdlg32.dll"
    cp "$SP" "$h/runner/lib/wine/x86_64-unix/winepulse.so"
    cp "$SL" "$h/runner/lib/wine/x86_64-unix/winewayland.so"
    cp "$SX" "$h/runner/lib/wine/x86_64-unix/winex11.so"
    cp "$SD" "$h/runner/lib/wine/x86_64-windows/dxgi.dll"
    cp "$SO" "$h/runner/lib/wine/x86_64-windows/dcomp.dll"
    cp "$SN" "$h/runner/lib/wine/x86_64-windows/mlang.dll"
    cp "$SR" "$h/runner/lib/wine/x86_64-windows/ucrtbase.dll"
    cp "$SW" "$h/runner/lib/wine/x86_64-unix/win32u.so"
    cp "$SU" "$h/runner/lib/wine/x86_64-windows/user32.dll"
    awk '/^step "Faster drawing/ { p = 1 } /^# install_mesa/ { p = 0 } p' install.sh > "$t/speed.sh"
    run_step() { # STOCK_WINE
        (
            step() { :; }
            good() { echo "ok $*"; }
            note() { echo "note $*"; }
            have() { command -v "$1" > /dev/null 2>&1; }
            run() { shift; "$@"; }
            soft() { shift; "$@"; }
            eval "$(LC_ALL=C grep -E '^(GDIPLUS|WINMM|COMDLG32|WINEPULSE|WINEWAYLAND|WINEX11|DXGI|DCOMP|MLANG|UCRTBASE|WIN32U|USER32)_[A-Z_]*SHA=' install.sh)"
            HERE=$PWD PRNUX_HOME=$h WINE_BIN_DIR=$h/runner/bin DL=$t/dl STOCK_WINE=$1 BUILD_SPEED=0
            # shellcheck disable=SC1091
            . "$t/speed.sh"
        ) > "$t/step.out" 2>&1
    }
    L=$h/runner/lib/wine
    sums() { sha256sum "$L/x86_64-windows/gdiplus.dll" "$L/x86_64-windows/winmm.dll" \
                 "$L/x86_64-windows/comdlg32.dll" "$L/x86_64-unix/winepulse.so" "$L/x86_64-unix/winewayland.so" \
                 "$L/x86_64-unix/winex11.so" "$L/x86_64-windows/dxgi.dll" "$L/x86_64-windows/dcomp.dll" \
                 "$L/x86_64-windows/mlang.dll" "$L/x86_64-windows/ucrtbase.dll" \
                 "$L/x86_64-unix/win32u.so" "$L/x86_64-windows/user32.dll" | cut -c1-64 | tr '\n' ' '; }
    fast="$(pin GDIPLUS_SHA) $(pin WINMM_SHA) $(pin COMDLG32_SHA) $(pin WINEPULSE_SHA) $(pin WINEWAYLAND_SHA)"
    fast="$fast $(pin WINEX11_SHA) $(pin DXGI_SHA) $(pin DCOMP_SHA) $(pin MLANG_SHA) $(pin UCRTBASE_SHA)"
    fast="$fast $(pin WIN32U_FAST_SHA) $(pin USER32_FIX_SHA) "
    stock="$(pin GDIPLUS_STOCK_SHA) $(pin WINMM_STOCK_SHA) $(pin COMDLG32_STOCK_SHA) $(pin WINEPULSE_STOCK_SHA)"
    stock="$stock $(pin WINEWAYLAND_STOCK_SHA) $(pin WINEX11_STOCK_SHA) $(pin DXGI_STOCK_SHA) $(pin DCOMP_STOCK_SHA)"
    stock="$stock $(pin MLANG_STOCK_SHA) $(pin UCRTBASE_STOCK_SHA)"
    stock="$stock $(pin WIN32U_STOCK_SHA) $(pin USER32_STOCK_SHA) "
    backups() { (cd "$h/backups/runner-stock" && sha256sum gdiplus.dll winmm.dll comdlg32.dll winepulse.so \
                 winewayland.so winex11.so dxgi.dll dcomp.dll mlang.dll ucrtbase.dll win32u.so user32.dll \
                 | cut -c1-64 | tr '\n' ' '); }
    run_step 0
    step_ok=1
    [ "$(sums)" = "$fast" ] || step_ok=0
    [ "$(backups)" = "$stock" ] || step_ok=0
    run_step 0
    [ "$(grep -c 'of wine-speed/ is in the runner' "$t/step.out")" = 10 ] || step_ok=0
    grep -q 'keeps 64 unused fonts' "$t/step.out" || step_ok=0
    grep -q 'GetWindowTextA gives an empty text' "$t/step.out" || step_ok=0
    [ "$(sums)" = "$fast" ] || step_ok=0
    # a file of an earlier wine-speed/ (here any other file) gives way to this one, and the backup stays
    printf 'earlier' >> "$L/x86_64-windows/gdiplus.dll"
    printf 'earlier' >> "$L/x86_64-unix/winepulse.so"
    printf 'earlier' >> "$L/x86_64-windows/comdlg32.dll"
    run_step 0
    [ "$(sums)" = "$fast" ] || step_ok=0
    [ "$(backups)" = "$stock" ] || step_ok=0
    run_step 1
    [ "$(sums)" = "$stock" ] || step_ok=0
    if [ "$step_ok" = 1 ]; then
        echo "wine_speed: the installer's step puts the twelve files in, keeps the originals, replaces files of an" \
             "earlier wine-speed/, and --stock-wine puts them back"
    else
        sed 's/^/wine_speed: /' "$t/step.out"; echo "wine_speed: FAILED: the installer's step"; fail=1
    fi
else
    echo "wine_speed: the installer's step skipped (no runner's own gdiplus.dll, winmm.dll, comdlg32.dll," \
         "winepulse.so, winewayland.so, winex11.so, dxgi.dll, dcomp.dll, mlang.dll," \
         "ucrtbase.dll, win32u.so and user32.dll here, or no python3)"
fi

# the changed functions against the original ones
TARBALL=${1:-${WORK:+$WORK/wine-11.17.tar.xz}}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
if [ -z "$TARBALL" ] || [ ! -f "$TARBALL" ]; then
    echo "wine_speed: the gdiplus check skipped (give the Wine 11.17 source: tests/wine_speed.sh wine-11.17.tar.xz)"
elif ! command -v "$CC" > /dev/null 2>&1 || ! command -v python3 > /dev/null 2>&1 || ! command -v patch > /dev/null 2>&1; then
    echo "wine_speed: the gdiplus check skipped (needs a C compiler, python3 and patch)"
else
    G=dlls/gdiplus
    mkdir -p "$t/a"
    tar -xJf "$TARBALL" -C "$t/a" --strip-components=1 "wine-11.17/$G/region.c" "wine-11.17/$G/graphics.c" \
        "wine-11.17/$G/gdiplus_private.h" "wine-11.17/$G/gdiplus.c" "wine-11.17/$G/image.c" \
        "wine-11.17/$G/imageattributes.c" "wine-11.17/$G/font.c"
    for p in wine-speed/staging/*gdiplus*.patch; do patch -d "$t/a" -p1 --quiet < "$p"; done
    cp -r "$t/a" "$t/b"
    patch -d "$t/b" -p1 --quiet < wine-speed/gdiplus-fast.patch
    patch -d "$t/b" -p1 --quiet < wine-speed/gdiplus-text.patch
    if patch -d "$t/b" -p1 --quiet --forward < wine-speed/gdiplus-flush.patch > /dev/null; then
        echo "wine_speed: gdiplus-flush.patch applies after gdiplus-fast.patch and gdiplus-text.patch"
    else
        echo "wine_speed: FAILED: wine-speed/gdiplus-flush.patch does not apply"; fail=1
    fi
    if patch -d "$t/b" -p1 --quiet --forward < wine-speed/gdiplus-draw.patch > /dev/null; then
        echo "wine_speed: gdiplus-draw.patch applies after gdiplus-flush.patch"
        patch -d "$t/b" -p1 --quiet --forward < wine-speed/gdiplus-labels.patch || fail=1
        patch -d "$t/b" -p1 --quiet --forward < wine-speed/gdiplus-timeline.patch || fail=1
        patch -d "$t/b" -p1 --quiet --forward < wine-speed/gdiplus-fonts.patch || fail=1
        patch -d "$t/b" -p1 --quiet --forward < wine-speed/gdiplus-fontlist.patch || fail=1
    else
        echo "wine_speed: FAILED: wine-speed/gdiplus-draw.patch does not apply"; fail=1
    fi
    A=$t/a/$G
    B=$t/b/$G
    python3 -I wine-speed/check/extract.py "$t/extracted.h" "$A/region.c:cmp_edges" "$A/region.c:grow_capacity_geometric" \
        "$A/region.c:edge_list_reserve" "$A/region.c:rgn_round" "$A/region.c:line_to_edge_list" \
        "$B/region.c:sort_edges" "$B/region.c:merge_scans" \
        "$A/region.c:edge_list_to_rgndata:old_edge_list_to_rgndata" \
        "$B/region.c:edge_list_to_rgndata:new_edge_list_to_rgndata" "$A/region.c:span_list_reserve" \
        "$A/region.c:edge_list_to_spans_alternate" "$A/region.c:edge_list_to_spans_winding" \
        "$A/region.c:rect_to_spans" "$B/region.c:flat_path_to_rect" \
        "$A/gdiplus_private.h:color_over" "$A/gdiplus_private.h:color_over_fgpremult" \
        "$B/graphics.c:is_32bpp_blend_format" "$B/graphics.c:get_32bpp_pixel" "$B/graphics.c:make_32bpp_pixel" \
        "$B/graphics.c:blend_32bpp_pixel" \
        "$A/graphics.c:alpha_blend_bmp_pixels:old_alpha_blend_bmp_pixels" \
        "$B/graphics.c:alpha_blend_bmp_pixels:new_alpha_blend_bmp_pixels" \
        "$A/graphics.c:bitmap_scanline_span_fill:old_bitmap_scanline_span_fill" \
        "$B/graphics.c:bitmap_scanline_span_fill:new_bitmap_scanline_span_fill" "$B/graphics.c:bitmap_span_fill_color"
    "$CC" -std=gnu11 -O2 -w -I"$t" -o "$t/gdipcheck" wine-speed/check/gdipcheck.c -lm
    if "$t/gdipcheck" 4000 40000 0 400000 > "$t/out.txt"; then
        sed 's/^/wine_speed: /' "$t/out.txt"
    else
        sed 's/^/wine_speed: /' "$t/out.txt" | tail -n 30; echo "wine_speed: FAILED: the patched functions differ"; fail=1
    fi
fi

# the sound clock patches apply, after the staging patches of these files
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    mkdir -p "$t/c"
    tar -xJf "$TARBALL" -C "$t/c" --strip-components=1 wine-11.17/dlls/winepulse.drv/pulse.c \
        wine-11.17/dlls/winmm/waveform.c wine-11.17/dlls/winmm/mci.c
    applied=1
    for p in wine-speed/staging/*winepulse*.patch wine-speed/staging/*winmm*.patch wine-speed/winepulse-clock.patch \
        wine-speed/winmm-clock.patch; do
        patch -d "$t/c" -p1 --quiet --forward < "$p" > /dev/null ||
            { echo "wine_speed: FAILED: $p does not apply"; applied=0; fail=1; }
    done
    [ "$applied" = 0 ] ||
        echo "wine_speed: winepulse-clock.patch and winmm-clock.patch apply to Wine 11.17 with staging/"
fi

# the file dialog's patch applies, after the staging patch of comdlg32
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    mkdir -p "$t/f"
    tar -xJf "$TARBALL" -C "$t/f" --strip-components=1 wine-11.17/dlls/comdlg32/filedlg.c \
        wine-11.17/dlls/comdlg32/itemdlg.c
    applied=1
    for p in wine-speed/staging/*comdlg32*.patch wine-speed/comdlg32-state.patch wine-speed/comdlg32-import.patch; do
        patch -d "$t/f" -p1 --quiet --forward < "$p" > /dev/null ||
            { echo "wine_speed: FAILED: $p does not apply"; applied=0; fail=1; }
    done
    [ "$applied" = 0 ] || echo "wine_speed: comdlg32-state.patch and comdlg32-import.patch apply to Wine 11.17 with staging/"
fi

# the X11 driver's patch applies, after the staging patches of that driver
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    mkdir -p "$t/x"
    tar -xJf "$TARBALL" -C "$t/x" --strip-components=1 wine-11.17/dlls/winex11.drv wine-11.17/dlls/wintab32/context.c
    applied=1
    for p in wine-speed/staging/*winex11*.patch wine-speed/staging/*wintab32*.patch \
        wine-speed/winex11-alpha.patch wine-speed/winex11-splash.patch wine-speed/winex11-focus.patch; do
        patch -d "$t/x" -p1 --quiet --forward < "$p" > /dev/null ||
            { echo "wine_speed: FAILED: $p does not apply"; applied=0; fail=1; }
    done
    [ "$applied" = 0 ] || echo "wine_speed: winex11-alpha.patch, winex11-splash.patch and winex11-focus.patch apply to Wine 11.17 with staging/"
fi

# the composition patch applies to dxgi, dcomp and the private dxgi interfaces
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    mkdir -p "$t/c"
    tar -xJf "$TARBALL" -C "$t/c" --strip-components=1 wine-11.17/dlls/dxgi wine-11.17/dlls/dcomp \
        wine-11.17/include/wine/winedxgi.idl
    if patch -d "$t/c" -p1 --quiet --forward < wine-speed/dxgi-composition.patch > /dev/null; then
        echo "wine_speed: dxgi-composition.patch applies to Wine 11.17"
    else
        echo "wine_speed: FAILED: wine-speed/dxgi-composition.patch does not apply"; fail=1
    fi
fi

# the font patch applies to mlang
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    mkdir -p "$t/m"
    tar -xJf "$TARBALL" -C "$t/m" --strip-components=1 wine-11.17/dlls/mlang/mlang.c
    if patch -d "$t/m" -p1 --quiet --forward < wine-speed/mlang-font.patch > /dev/null; then
        echo "wine_speed: mlang-font.patch applies to Wine 11.17"
    else
        echo "wine_speed: FAILED: wine-speed/mlang-font.patch does not apply"; fail=1
    fi
fi

# the two patches of the C library apply
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    mkdir -p "$t/r"
    tar -xJf "$TARBALL" -C "$t/r" --strip-components=1 wine-11.17/dlls/msvcrt
    for p in locale strlen; do
        if patch -d "$t/r" -p1 --quiet --forward < "wine-speed/ucrtbase-$p.patch" > /dev/null; then
            echo "wine_speed: ucrtbase-$p.patch applies to Wine 11.17"
        else
            echo "wine_speed: FAILED: wine-speed/ucrtbase-$p.patch does not apply"; fail=1
        fi
    done
fi

# the Wayland driver's patch applies, and its file lists give what check/uricheck.c expects
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ] && command -v patch > /dev/null 2>&1; then
    WL=dlls/winewayland.drv
    mkdir -p "$t/d" "$t/u"
    tar -xJf "$TARBALL" -C "$t/d" --strip-components=1 "wine-11.17/$WL"
    if ! patch -d "$t/d" -p1 --quiet --forward < wine-speed/winewayland-dnd.patch > /dev/null; then
        echo "wine_speed: FAILED: wine-speed/winewayland-dnd.patch does not apply"; fail=1
    elif ! patch -d "$t/d" -p1 --quiet --forward < wine-speed/winewayland-frame.patch > /dev/null; then
        echo "wine_speed: FAILED: wine-speed/winewayland-frame.patch does not apply after winewayland-dnd.patch"; fail=1
    elif ! command -v "$CC" > /dev/null 2>&1 || ! command -v python3 > /dev/null 2>&1; then
        echo "wine_speed: winewayland-dnd.patch and winewayland-frame.patch apply to Wine 11.17 (the file lists not" \
             "checked: no C compiler or python3)"
    else
        echo "wine_speed: winewayland-dnd.patch and winewayland-frame.patch apply to Wine 11.17"
        F=$t/d/$WL/wayland_data_device.c
        python3 -I wine-speed/check/extract.py "$t/u/extracted.h" "$F:hex_value" "$F:ascii_equal" "$F:uri_to_dos_path" \
            "$F:import_uri_list" "$F:export_hdrop"
        if "$CC" -std=gnu11 -O2 -w -I"$t/u" -o "$t/uricheck" wine-speed/check/uricheck.c && "$t/uricheck" > "$t/uri.txt"
        then
            echo "wine_speed: the file lists of winewayland-dnd.patch: $(grep -c '^ok' "$t/uri.txt") checks passed"
        else
            sed 's/^/wine_speed: /' "$t/uri.txt" 2> /dev/null
            echo "wine_speed: FAILED: the file lists of winewayland-dnd.patch"; fail=1
        fi
    fi
fi

[ "$fail" = 0 ] && echo "wine_speed: all passed"
exit "$fail"
