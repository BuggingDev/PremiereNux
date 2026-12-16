#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks wine-speed/ without Wine:
#  - gdiplus-fast.patch: the functions it changes run next to the original ones of Wine 11.17 (with staging/) on random
#    input, and every result must match (wine-speed/check/). Needs the Wine 11.17 source tarball and a C compiler.
#  - font_cache.py: on a copy of the runner's win32u.so, when the installed runner (or PRNUX_HOME's) has the one that
#    install.sh knows.
#  - gdiplus.dll: the SHA-256 that install.sh pins.
#  - the installer's "Faster drawing" step, on copies of the runner's own files when they are here.
#   tests/wine_speed.sh [wine-11.17.tar.xz]      (default: $WORK/wine-11.17.tar.xz, as wine-speed/build.sh keeps it)
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
pin() { sed -n "s/^$1=//p" install.sh | head -n 1; }
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

# gdiplus.dll in the repository is the one install.sh accepts, and git has it (.gitignore leaves other DLLs out)
if [ "$(sha256sum wine-speed/gdiplus.dll 2> /dev/null | cut -c1-64)" = "$(pin GDIPLUS_SHA)" ]; then
    echo "wine_speed: gdiplus.dll has the SHA-256 of install.sh"
else
    echo "wine_speed: FAILED: wine-speed/gdiplus.dll differs from GDIPLUS_SHA in install.sh"; fail=1
fi
if git rev-parse --is-inside-work-tree > /dev/null 2>&1 &&
    ! git ls-files --error-unmatch wine-speed/gdiplus.dll > /dev/null 2>&1; then
    echo "wine_speed: FAILED: git does not have wine-speed/gdiplus.dll (see .gitignore)"; fail=1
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
   SW=$(stock_copy win32u.so x86_64-unix "$(pin WIN32U_STOCK_SHA)") && command -v python3 > /dev/null 2>&1; then
    h="$t/home"
    mkdir -p "$h/runner/bin" "$h/runner/lib/wine/x86_64-windows" "$h/runner/lib/wine/x86_64-unix"
    cp "$SG" "$h/runner/lib/wine/x86_64-windows/gdiplus.dll"
    cp "$SW" "$h/runner/lib/wine/x86_64-unix/win32u.so"
    awk '/^step "Faster drawing/ { p = 1 } /^# install_mesa/ { p = 0 } p' install.sh > "$t/speed.sh"
    run_step() { # STOCK_WINE
        (
            step() { :; }
            good() { echo "ok $*"; }
            note() { echo "note $*"; }
            have() { command -v "$1" > /dev/null 2>&1; }
            run() { shift; "$@"; }
            eval "$(grep -E '^(GDIPLUS|WIN32U)_[A-Z_]*SHA=' install.sh)"
            HERE=$PWD PRNUX_HOME=$h WINE_BIN_DIR=$h/runner/bin DL=$t/dl STOCK_WINE=$1 BUILD_GDIPLUS=0
            # shellcheck disable=SC1091
            . "$t/speed.sh"
        ) > "$t/step.out" 2>&1
    }
    sums() { sha256sum "$h/runner/lib/wine/x86_64-windows/gdiplus.dll" "$h/runner/lib/wine/x86_64-unix/win32u.so" | cut -c1-64 | tr '\n' ' '; }
    run_step 0
    step_ok=1
    [ "$(sums)" = "$(pin GDIPLUS_SHA) $(pin WIN32U_FAST_SHA) " ] || step_ok=0
    [ "$(sha256sum "$h/backups/runner-stock/gdiplus.dll" | cut -c1-64)" = "$(pin GDIPLUS_STOCK_SHA)" ] || step_ok=0
    [ "$(sha256sum "$h/backups/runner-stock/win32u.so" | cut -c1-64)" = "$(pin WIN32U_STOCK_SHA)" ] || step_ok=0
    run_step 0
    grep -q 'speed patch is in the runner' "$t/step.out" && grep -q 'keeps 64 unused fonts' "$t/step.out" || step_ok=0
    [ "$(sums)" = "$(pin GDIPLUS_SHA) $(pin WIN32U_FAST_SHA) " ] || step_ok=0
    # a gdiplus.dll of an earlier wine-speed/ (here any other file) gives way to this one, and the backup stays
    printf 'earlier' >> "$h/runner/lib/wine/x86_64-windows/gdiplus.dll"
    run_step 0
    [ "$(sums)" = "$(pin GDIPLUS_SHA) $(pin WIN32U_FAST_SHA) " ] || step_ok=0
    [ "$(sha256sum "$h/backups/runner-stock/gdiplus.dll" | cut -c1-64)" = "$(pin GDIPLUS_STOCK_SHA)" ] || step_ok=0
    run_step 1
    [ "$(sums)" = "$(pin GDIPLUS_STOCK_SHA) $(pin WIN32U_STOCK_SHA) " ] || step_ok=0
    if [ "$step_ok" = 1 ]; then
        echo "wine_speed: the installer's step puts both files in, keeps the originals, replaces an earlier gdiplus.dll," \
             "and --stock-wine puts them back"
    else
        sed 's/^/wine_speed: /' "$t/step.out"; echo "wine_speed: FAILED: the installer's step"; fail=1
    fi
else
    echo "wine_speed: the installer's step skipped (no runner's own gdiplus.dll and win32u.so here, or no python3)"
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
        "wine-11.17/$G/imageattributes.c"
    for p in wine-speed/staging/*.patch; do patch -d "$t/a" -p1 --quiet < "$p"; done
    cp -r "$t/a" "$t/b"
    patch -d "$t/b" -p1 --quiet < wine-speed/gdiplus-fast.patch
    patch -d "$t/b" -p1 --quiet < wine-speed/gdiplus-text.patch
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

[ "$fail" = 0 ] && echo "wine_speed: all passed"
exit "$fail"
