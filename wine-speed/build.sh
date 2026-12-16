#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Builds wine-speed/gdiplus.dll: the gdiplus of Wine 11.17 with wine-staging 11.17's gdiplus-Performance-Improvements
# (staging/, the two patches that the TkG staging runner has), gdiplus-fast.patch and gdiplus-text.patch. It downloads
# the Wine source (checked by SHA-256), and needs make, a C compiler, flex, bison and a compiler for Windows code: the
# MinGW-w64 cross compiler (Arch Linux: mingw-w64-gcc; Debian and Ubuntu: gcc-mingw-w64-x86-64) or clang with lld.
#   build.sh [OUTPUT.dll]     (default: ./gdiplus.dll)
# WORK=DIR keeps the download there for the next run (a path without spaces; the source and the build are made there
# too and removed at the end, unless they fail). Default: a temporary folder. JOBS=N sets the parallel jobs of make.
# CHECK_EXE=FILE also builds check/gdipdiff.c into FILE, a Windows program for check/gdipdiff.sh; BENCH_EXE=FILE builds
# check/gdipbench.c, for check/gdipbench.sh.
# The SHA-256 that it prints belongs into GDIPLUS_SHA of ../install.sh when the shipped DLL is replaced; it depends on
# the compiler.
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-$HERE/gdiplus.dll}
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
CHECK_EXE=${CHECK_EXE:-}
case "$CHECK_EXE" in /* | "") ;; *) CHECK_EXE="$PWD/$CHECK_EXE" ;; esac
BENCH_EXE=${BENCH_EXE:-}
case "$BENCH_EXE" in /* | "") ;; *) BENCH_EXE="$PWD/$BENCH_EXE" ;; esac
WINE_SRC_URL=https://dl.winehq.org/wine/source/11.x/wine-11.17.tar.xz
WINE_SRC_SHA=8e752e29bba2901ad9f915139345c6ee67184b099d425704d915971ca5c055fc
die() { echo "error: $*" >&2; exit 1; }

for t in make flex bison patch curl tar xz sha256sum; do
    command -v "$t" > /dev/null 2>&1 || die "$t not found"
done
command -v gcc > /dev/null 2>&1 || command -v clang > /dev/null 2>&1 || die "no C compiler (gcc or clang)"
if ! command -v x86_64-w64-mingw32-gcc > /dev/null 2>&1; then
    { command -v clang > /dev/null 2>&1 && command -v ld.lld > /dev/null 2>&1; } ||
        die "no compiler for Windows code: install the MinGW-w64 cross compiler, or clang with lld"
fi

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
# assert messages keep, so the DLL does not depend on where it was built
run="$w/run-$$"
src="$run/src"
bld="$run/build"
mkdir -p "$src" "$bld"
tar -xJf "$tarball" -C "$src" --strip-components=1
for p in "$HERE"/staging/*.patch "$HERE/gdiplus-fast.patch" "$HERE/gdiplus-text.patch"; do
    patch -d "$src" -p1 --quiet --forward < "$p" || die "$(basename "$p") does not apply"
done

cd "$bld"
# Builds alike give the same DLL: the linkers write the build time into it unless SOURCE_DATE_EPOCH gives one, and lld
# makes its build ID from the whole output, debug information with the build folder included (none is made here).
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1797379200}
echo "configuring Wine (64-bit Windows code only; log: $bld/configure.log)"
../src/configure CROSSCFLAGS=-O2 --enable-archs=x86_64 --disable-tests --without-x --without-freetype --without-wayland \
    --without-vulkan --without-gstreamer --without-pulse --without-alsa --without-oss --without-cups --without-dbus \
    --without-fontconfig --without-gnutls --without-gphoto --without-gssapi --without-krb5 --without-netapi \
    --without-opencl --without-pcap --without-pcsclite --without-sane --without-sdl --without-udev --without-usb \
    --without-v4l2 --without-xcomposite --without-capi --without-inotify --without-ffmpeg > configure.log 2>&1 ||
    { tail -n 20 configure.log >&2; die "configure failed"; }
echo "building gdiplus.dll and the Wine tools it needs (log: $bld/make.log)"
make -j"${JOBS:-$(nproc)}" dlls/gdiplus/x86_64-windows/gdiplus.dll > make.log 2>&1 ||
    { tail -n 30 make.log >&2; die "make failed"; }

dll="$bld/dlls/gdiplus/x86_64-windows/gdiplus.dll"
if command -v x86_64-w64-mingw32-strip > /dev/null 2>&1; then
    x86_64-w64-mingw32-strip --strip-debug "$dll"
elif command -v llvm-strip > /dev/null 2>&1; then
    llvm-strip --strip-debug "$dll"
fi
cp -f "$dll" "$OUT.new"
mv -f "$OUT.new" "$OUT"

if [ -n "$CHECK_EXE$BENCH_EXE" ]; then
    # with the compiler and the flags of Wine's own Windows code, linked against the import libraries of this build
    arch=x86_64-windows
    libs="dlls/gdiplus/$arch/libgdiplus.a dlls/gdi32/$arch/libgdi32.a dlls/user32/$arch/libuser32.a"
    libs="$libs dlls/kernel32/$arch/libkernel32.a dlls/ntdll/$arch/libntdll.a dlls/ucrtbase/$arch/libucrtbase.a"
    libs="$libs libs/winecrt0/$arch/libwinecrt0.a"
    if grep -q "^libs/compiler-rt/$arch/libcompiler-rt.a:" Makefile; then
        libs="$libs libs/compiler-rt/$arch/libcompiler-rt.a"
    fi
    # shellcheck disable=SC2086
    make -j"${JOBS:-$(nproc)}" $libs >> make.log 2>&1 || { tail -n 30 make.log >&2; die "make failed"; }
    cc=$(sed -n 's/^x86_64_CC = //p' Makefile)
    cflags="$(sed -n 's/^x86_64_EXTRACFLAGS = //p' Makefile) $(sed -n 's/^x86_64_CFLAGS = //p' Makefile)"
    for prog in gdipdiff:"$CHECK_EXE" gdipbench:"$BENCH_EXE"; do
        name=${prog%%:*} exe=${prog#*:}
        [ -n "$exe" ] || continue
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
echo "built $OUT ($(stat -c %s "$OUT") bytes, sha256 $(sha256sum "$OUT" | cut -c1-64))"
