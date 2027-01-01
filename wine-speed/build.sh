#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Builds the files of wine-speed/ from the source of Wine 11.17, with the patches of wine-staging 11.17 that the TkG
# staging runner has for them (staging/: gdiplus-Performance-Improvements, winepulse-PulseAudio_Support,
# winepulse-aux_channels, winmm-mciSendCommandA, comdlg32-lpstrFileTitle, winex11-Window_Style and
# wintab32-improvements):
#   gdiplus.dll    with gdiplus-fast.patch, gdiplus-text.patch, gdiplus-flush.patch and gdiplus-draw.patch
#   winmm.dll      with winmm-clock.patch
#   comdlg32.dll   with comdlg32-state.patch (the controls that a program adds to the file dialog look as enabled or
#                  disabled as it makes them) and comdlg32-import.patch (the dialog opens large, takes a selection of
#                  many files at once, and returns editing copies of the files that the program does not import)
#   winepulse.so   with winepulse-clock.patch; Linux code, compiled with glibc-compat.h so that it needs no newer glibc
#                  than the runner's own libraries
#   winewayland.so with winewayland-dnd.patch (drag and drop and files on the clipboard for Wine's Wayland driver) and
#                  winewayland-frame.patch (window frames from the compositor); Linux code, compiled as winepulse.so is
#   winex11.so     with winex11-alpha.patch (OpenGL window formats with alpha on Wine's X11 driver) and
#                  winex11-splash.patch (windows open above a splash screen); Linux code,
#                  compiled as winepulse.so is, in a second build folder that is configured with X11 as the runner is
#                  winex11-focus.patch keeps Premiere from reclaiming focus in the background
#   dxgi.dll       with dxgi-composition.patch (composition swapchains, for a program that draws through
#                  DirectComposition on Wine's own Direct3D)
#   dcomp.dll      with dxgi-composition.patch (a DirectComposition device that shows such a swapchain in a window)
#   mlang.dll      with mlang-font.patch (a font for each text without opening the system's fonts one by one)
#   ucrtbase.dll   with ucrtbase-locale.patch (a number can be read while another thread changes the locale) and
#                  ucrtbase-strlen.patch (strlen and wcslen by eight bytes)
# It downloads the Wine source (checked by SHA-256), and needs make, a C compiler, flex, bison, the development files of
# libpulse, Wayland, xkbcommon and EGL (Debian and Ubuntu: libpulse-dev libwayland-dev libxkbcommon-dev
# libxkbregistry-dev libegl-dev; Fedora: pulseaudio-libs-devel wayland-devel libxkbcommon-devel mesa-libEGL-devel;
# Arch Linux: libpulse wayland libxkbcommon libglvnd), of X11, OpenGL and Vulkan (Debian and Ubuntu: libx11-dev
# libxext-dev libxrender-dev libxcomposite-dev libxrandr-dev libxi-dev libxinerama-dev libxcursor-dev libxfixes-dev
# libxxf86vm-dev libgl-dev libvulkan-dev; Fedora: libX11-devel libXext-devel libXrender-devel libXcomposite-devel
# libXrandr-devel libXi-devel libXinerama-devel libXcursor-devel libXfixes-devel libXxf86vm-devel mesa-libGL-devel
# vulkan-loader-devel; Arch Linux: libx11 libxext libxrender libxcomposite libxrandr libxi libxinerama libxcursor
# libxfixes libxxf86vm libglvnd vulkan-icd-loader) and a compiler for Windows code: the MinGW-w64 cross compiler
# (Arch Linux: mingw-w64-gcc; Debian and Ubuntu: gcc-mingw-w64-x86-64) or clang with lld.
#   build.sh [DIR]     (default: this folder; the ten files are written there)
# WORK=DIR keeps the download there for the next run (a path without spaces; the source and the build are made there
# too and removed at the end, unless they fail). Default: a temporary folder. JOBS=N sets the parallel jobs of make.
# CHECK_EXE=FILE also builds check/gdipdiff.c into FILE, a Windows program for check/gdipdiff.sh; BENCH_EXE=FILE builds
# check/gdipbench.c, for check/gdipbench.sh; AVCLOCK_EXE=FILE builds check/avclock.c, for check/avclock.sh;
# FONTLIST_EXE=FILE builds check/fontlist.c, for check/fontlist.sh; LOCALE_EXE=FILE builds check/locale.c, for
# check/locale.sh.
# The SHA-256 values that it prints belong into GDIPLUS_SHA, WINMM_SHA, COMDLG32_SHA, WINEPULSE_SHA,
# WINEWAYLAND_SHA, WINEX11_SHA, DXGI_SHA, DCOMP_SHA, MLANG_SHA and UCRTBASE_SHA of ../install.sh when the shipped files are
# replaced; they depend on the compilers.
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-$HERE}
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
mkdir -p "$OUT"
abs_exe() { case "$1" in /* | "") printf '%s\n' "$1" ;; *) printf '%s\n' "$PWD/$1" ;; esac; }
CHECK_EXE=$(abs_exe "${CHECK_EXE:-}")
BENCH_EXE=$(abs_exe "${BENCH_EXE:-}")
AVCLOCK_EXE=$(abs_exe "${AVCLOCK_EXE:-}")
FONTLIST_EXE=$(abs_exe "${FONTLIST_EXE:-}")
LOCALE_EXE=$(abs_exe "${LOCALE_EXE:-}")
WINE_SRC_URL=https://dl.winehq.org/wine/source/11.x/wine-11.17.tar.xz
WINE_SRC_SHA=8e752e29bba2901ad9f915139345c6ee67184b099d425704d915971ca5c055fc
die() { echo "error: $*" >&2; exit 1; }

for t in make flex bison patch curl tar xz sha256sum pkg-config; do
    command -v "$t" > /dev/null 2>&1 || die "$t not found"
done
CC=${CC:-$(command -v gcc > /dev/null 2>&1 && echo gcc || echo clang)}
command -v "$CC" > /dev/null 2>&1 || die "no C compiler (gcc or clang)"
if ! command -v x86_64-w64-mingw32-gcc > /dev/null 2>&1; then
    { command -v clang > /dev/null 2>&1 && command -v ld.lld > /dev/null 2>&1; } ||
        die "no compiler for Windows code: install the MinGW-w64 cross compiler, or clang with lld"
fi
pkg-config --exists libpulse ||
    die "no development files of libpulse (Debian and Ubuntu: libpulse-dev; Fedora: pulseaudio-libs-devel; Arch Linux: libpulse)"
for m in wayland-client wayland-egl xkbcommon xkbregistry egl; do
    pkg-config --exists "$m" || die "no development files of $m (Debian and Ubuntu: libwayland-dev libxkbcommon-dev" \
        "libxkbregistry-dev libegl-dev; Fedora: wayland-devel libxkbcommon-devel mesa-libEGL-devel; Arch Linux: wayland" \
        "libxkbcommon libglvnd)"
done
command -v wayland-scanner > /dev/null 2>&1 || die "wayland-scanner not found (Debian and Ubuntu: libwayland-bin)"
for m in x11 xext xrender xcomposite xrandr xi xinerama xcursor xfixes xxf86vm gl vulkan; do
    pkg-config --exists "$m" || die "no development files of $m (see the X11, OpenGL and Vulkan packages at the top" \
        "of $0)"
done

if [ -n "${WORK:-}" ]; then
    mkdir -p "$WORK"
    w=$(cd "$WORK" && pwd)
else
    w=$(mktemp -d)
    trap 'rm -rf "$w"' EXIT
fi
case "$w" in *[[:space:]]*) die "$w: the build needs a folder without spaces in its path (WORK=DIR)" ;; esac
tarball="$w/wine-11.17.tar.xz"
if [ ! -f "$tarball" ] || [ "$(sha256sum "$tarball" | cut -c1-64)" != "$WINE_SRC_SHA" ]; then
    echo "downloading $WINE_SRC_URL"
    curl -fL --retry 3 --connect-timeout 20 -sS -o "$tarball.part" "$WINE_SRC_URL"
    mv -f "$tarball.part" "$tarball"
fi
[ "$(sha256sum "$tarball" | cut -c1-64)" = "$WINE_SRC_SHA" ] || die "SHA-256 mismatch for $tarball"

# a fresh tree, so that the patches meet the files they were made for; the build reaches it as ../src, the path that
# assert messages keep, so the files do not depend on where they were built
run="$w/run-$$"
src="$run/src"
bld="$run/build"
mkdir -p "$src" "$bld"
tar -xJf "$tarball" -C "$src" --strip-components=1
for p in "$HERE"/staging/*.patch "$HERE/gdiplus-fast.patch" "$HERE/gdiplus-text.patch" "$HERE/gdiplus-flush.patch" \
    "$HERE/gdiplus-draw.patch" "$HERE/gdiplus-labels.patch" "$HERE/gdiplus-timeline.patch" "$HERE/gdiplus-fonts.patch" \
    "$HERE/gdiplus-fontlist.patch" "$HERE/winmm-clock.patch" "$HERE/winepulse-clock.patch" "$HERE/winewayland-dnd.patch" \
    "$HERE/winewayland-frame.patch" "$HERE/comdlg32-state.patch" "$HERE/comdlg32-import.patch" \
    "$HERE/winex11-alpha.patch" "$HERE/winex11-splash.patch" "$HERE/winex11-focus.patch" \
    "$HERE/dxgi-composition.patch" "$HERE/mlang-font.patch" \
    "$HERE/ucrtbase-locale.patch" "$HERE/ucrtbase-strlen.patch"; do
    patch -d "$src" -p1 --quiet --forward < "$p" || die "$(basename "$p") does not apply"
done

cd "$bld"
# Builds alike give the same DLL: the linkers write the build time into it unless SOURCE_DATE_EPOCH gives one, and lld
# makes its build ID from the whole output, debug information with the build folder included (none is made here).
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1797379200}
echo "configuring Wine (64-bit Windows code only; log: $bld/configure.log)"
../src/configure CC="$CC" CROSSCFLAGS=-O2 --enable-archs=x86_64 --disable-tests --without-x --without-freetype \
    --with-wayland --without-vulkan --without-gstreamer --with-pulse --without-alsa --without-oss --without-cups \
    --without-dbus --without-fontconfig --without-gnutls --without-gphoto --without-gssapi --without-krb5 \
    --without-netapi --without-opencl --without-pcap --without-pcsclite --without-sane --without-sdl --without-udev \
    --without-usb --without-v4l2 --without-xcomposite --without-capi --without-inotify --without-ffmpeg \
    > configure.log 2>&1 || { tail -n 20 configure.log >&2; die "configure failed"; }
grep -q '^PULSE_LIBS = .*-lpulse' Makefile || die "configure did not find libpulse (see $bld/configure.log)"
# the Wayland driver as the runner has it: with OpenGL (EGL), which configure leaves out without its files
grep -q '^dlls/winewayland.drv/winewayland.so:' Makefile && grep -q '^#define HAVE_LIBWAYLAND_EGL 1' include/config.h &&
    grep -q '^#define SONAME_LIBEGL ' include/config.h ||
    die "configure left out the Wayland driver or its OpenGL (see the Wayland and EGL notes in $bld/configure.log)"
echo "building gdiplus.dll, winmm.dll, comdlg32.dll, dxgi.dll, dcomp.dll, mlang.dll, ucrtbase.dll and the Wine tools they need (log: $bld/make.log)"
make -j"${JOBS:-$(nproc)}" dlls/gdiplus/x86_64-windows/gdiplus.dll dlls/winmm/x86_64-windows/winmm.dll \
    dlls/comdlg32/x86_64-windows/comdlg32.dll dlls/dxgi/x86_64-windows/dxgi.dll dlls/dcomp/x86_64-windows/dcomp.dll \
    dlls/mlang/x86_64-windows/mlang.dll dlls/ucrtbase/x86_64-windows/ucrtbase.dll \
    dlls/ntdll/ntdll.so dlls/win32u/win32u.so > make.log 2>&1 ||
    { tail -n 30 make.log >&2; die "make failed"; }
# winepulse.so and winewayland.so alone with older glibc symbols (glibc-compat.h), without C23's redirections (C17),
# and with libpthread.so.0 among their libraries, as the runner's own have it: a glibc before 2.34 keeps these
# functions there. Without debug information (-g0 after Wine's -gdwarf-4), whose build folder would change the build ID.
echo "building winepulse.so and winewayland.so (log: $bld/make.log)"
make -j"${JOBS:-$(nproc)}" CFLAGS="-O2 -g0 -std=gnu17 -include $HERE/glibc-compat.h" \
    LDFLAGS="-Wl,--no-as-needed -l:libpthread.so.0" dlls/winepulse.drv/winepulse.so \
    dlls/winewayland.drv/winewayland.so >> make.log 2>&1 || { tail -n 30 make.log >&2; die "make failed"; }

# winex11.so in a build folder of its own, configured with X11, OpenGL and Vulkan as the runner's is (the other files
# keep the configuration above), and compiled as winepulse.so is; libdl.so.2 among its libraries too, as the runner's
# own winex11.so has it
bx="$run/build-x11"
mkdir -p "$bx"
cd "$bx"
echo "configuring Wine with X11 for winex11.so (log: $bx/configure.log)"
../src/configure CC="$CC" CROSSCFLAGS=-O2 --enable-archs=x86_64 --disable-tests --with-x --with-xcomposite \
    --with-opengl --with-vulkan --without-wayland --without-freetype --without-gstreamer --without-pulse --without-alsa \
    --without-oss --without-cups --without-dbus --without-fontconfig --without-gnutls --without-gphoto --without-gssapi \
    --without-krb5 --without-netapi --without-opencl --without-pcap --without-pcsclite --without-sane --without-sdl \
    --without-udev --without-usb --without-v4l2 --without-capi --without-inotify --without-ffmpeg \
    > configure.log 2>&1 || { tail -n 20 configure.log >&2; die "configure with X11 failed"; }
# the libraries that the runner's winex11.so loads
for l in LIBGL LIBEGL LIBVULKAN LIBXCOMPOSITE LIBXCURSOR LIBXFIXES LIBXI LIBXINERAMA LIBXRANDR LIBXRENDER LIBXXF86VM \
    LIBXKBREGISTRY; do
    grep -q "^#define SONAME_$l " include/config.h || die "configure left out $l for winex11.so (see $bx/configure.log)"
done
echo "building winex11.so (log: $bx/make.log)"
make -j"${JOBS:-$(nproc)}" CFLAGS="-O2 -g0 -std=gnu17 -include $HERE/glibc-compat.h" \
    LDFLAGS="-Wl,--no-as-needed -l:libpthread.so.0 -l:libdl.so.2" dlls/winex11.drv/winex11.so > make.log 2>&1 ||
    { tail -n 30 make.log >&2; die "make failed"; }
mkdir -p "$bld/dlls/winex11.drv"
cp -f dlls/winex11.drv/winex11.so "$bld/dlls/winex11.drv/winex11.so"
cd "$bld"

strip_pe() {
    if command -v x86_64-w64-mingw32-strip > /dev/null 2>&1; then
        x86_64-w64-mingw32-strip --strip-debug "$1"
    elif command -v llvm-strip > /dev/null 2>&1; then
        llvm-strip --strip-debug "$1"
    fi
}
strip_pe dlls/gdiplus/x86_64-windows/gdiplus.dll
strip_pe dlls/winmm/x86_64-windows/winmm.dll
strip_pe dlls/comdlg32/x86_64-windows/comdlg32.dll
strip_pe dlls/dxgi/x86_64-windows/dxgi.dll
strip_pe dlls/dcomp/x86_64-windows/dcomp.dll
strip_pe dlls/mlang/x86_64-windows/mlang.dll
strip_pe dlls/ucrtbase/x86_64-windows/ucrtbase.dll
for so in dlls/winepulse.drv/winepulse.so dlls/winewayland.drv/winewayland.so dlls/winex11.drv/winex11.so; do
    if command -v strip > /dev/null 2>&1; then strip --strip-debug "$so"
    elif command -v llvm-strip > /dev/null 2>&1; then llvm-strip --strip-debug "$so"; fi
    if command -v objdump > /dev/null 2>&1; then
        newest=$(objdump -T "$so" | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -n 1)
        case "$newest" in
            GLIBC_2.[0-9] | GLIBC_2.[0-9].* | GLIBC_2.1[0-9] | GLIBC_2.1[0-9].* | GLIBC_2.2[0-5] | GLIBC_2.2[0-5].*) ;;
            *) echo "warning: ${so##*/} needs $newest, the runner's own libraries 2.25 at most: see glibc-compat.h" >&2 ;;
        esac
    fi
done
for f in gdiplus/x86_64-windows/gdiplus.dll winmm/x86_64-windows/winmm.dll comdlg32/x86_64-windows/comdlg32.dll \
    winepulse.drv/winepulse.so winewayland.drv/winewayland.so winex11.drv/winex11.so dxgi/x86_64-windows/dxgi.dll \
    dcomp/x86_64-windows/dcomp.dll mlang/x86_64-windows/mlang.dll ucrtbase/x86_64-windows/ucrtbase.dll; do
    cp -f "dlls/$f" "$OUT/${f##*/}.new"
    mv -f "$OUT/${f##*/}.new" "$OUT/${f##*/}"
done

if [ -n "$CHECK_EXE$BENCH_EXE$AVCLOCK_EXE$FONTLIST_EXE$LOCALE_EXE" ]; then
    # with the compiler and the flags of Wine's own Windows code, linked against the import libraries of this build
    arch=x86_64-windows
    lib() { for l in "$@"; do printf 'dlls/%s/%s/lib%s.a ' "$l" "$arch" "$l"; done; }
    base="$(lib kernel32 ntdll ucrtbase) libs/winecrt0/$arch/libwinecrt0.a"
    if grep -q "^libs/compiler-rt/$arch/libcompiler-rt.a:" Makefile; then
        base="$base libs/compiler-rt/$arch/libcompiler-rt.a"
    fi
    cc=$(sed -n 's/^x86_64_CC = //p' Makefile)
    cflags="$(sed -n 's/^x86_64_EXTRACFLAGS = //p' Makefile) $(sed -n 's/^x86_64_CFLAGS = //p' Makefile)"
    for prog in gdipdiff:"$CHECK_EXE" gdipbench:"$BENCH_EXE" avclock:"$AVCLOCK_EXE" \
            fontlist:"$FONTLIST_EXE" locale:"$LOCALE_EXE"; do
        name=${prog%%:*} exe=${prog#*:}
        [ -n "$exe" ] || continue
        case $name in
            avclock) libs="$(lib winmm ole32) $base" ;;
            *) libs="$(lib gdiplus gdi32 user32) $base" ;;
        esac
        # shellcheck disable=SC2086
        make -j"${JOBS:-$(nproc)}" $libs >> make.log 2>&1 || { tail -n 30 make.log >&2; die "make failed"; }
        echo "building $name.exe (log: $bld/make.log)"
        # shellcheck disable=SC2086
        $cc -c -o $name.o "$HERE/check/$name.c" -Iinclude -I../src/include -I../src/include/msvcrt -D_UCRT $cflags -w \
            >> make.log 2>&1 || { tail -n 20 make.log >&2; die "$name.c did not compile"; }
        # shellcheck disable=SC2086
        tools/winegcc/winegcc -o $name.exe --wine-objdir . --cc-cmd="$cc" -b "$arch" -mconsole $name.o $libs \
            >> make.log 2>&1 || { tail -n 20 make.log >&2; die "$name.exe did not link"; }
        cp -f $name.exe "$exe.new"
        mv -f "$exe.new" "$exe"
        echo "built $exe"
    done
fi
cd "$w"
[ -z "${WORK:-}" ] || rm -rf "$run"
for f in gdiplus.dll winmm.dll comdlg32.dll winepulse.so winewayland.so winex11.so dxgi.dll dcomp.dll mlang.dll ucrtbase.dll; do
    echo "built $OUT/$f ($(stat -c %s "$OUT/$f") bytes, sha256 $(sha256sum "$OUT/$f" | cut -c1-64))"
done
