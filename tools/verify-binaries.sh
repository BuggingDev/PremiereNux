#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
#
# Checks the prebuilt files of this repository, the only compiled code in it:
#   wine-speed/gdiplus.dll winmm.dll comdlg32.dll winepulse.so winewayland.so winex11.so dxgi.dll dcomp.dll mlang.dll
#               ucrtbase.dll
#                                                                                built by wine-speed/build.sh
#   winrt-json/premierenux_json.dll                                              built by winrt-json/build.sh
# 1. Each file must have the SHA-256 that install.sh pins for it. install.sh uses a shipped file only when it has that
#    hash; otherwise the runner keeps its own file, or the shim is built from source.
# 2. git must hold no other binary file than these eleven and the PNG screenshots in docs/.
# 3. Unless --no-build: wine-speed/build.sh builds the ten Wine files again from the Wine 11.17 source (downloaded
#    from dl.winehq.org, checked by SHA-256) and the patches in wine-speed/, and each one is compared byte for byte
#    with the shipped file. The shim is built again too when the MinGW-w64 cross compiler is installed.
#
#   tools/verify-binaries.sh [--no-build] [--keep DIR]
#     --no-build  steps 1 and 2 only (no compiler, no download)
#     --keep DIR  leave the rebuilt files in DIR (default: a temporary folder that is removed)
# WORK=DIR keeps the download of the Wine source for the next run, as in wine-speed/build.sh: with
# DIR/wine-11.17.tar.xz in place nothing is downloaded. JOBS=N sets the parallel jobs of make.
# The rebuild needs what wine-speed/build.sh lists, with clang and lld for the Windows DLLs, as the shipped ones were
# built with them.
#
# The bytes depend on the compiler versions. The shipped wine-speed/ files came out the same, byte for byte, from a
# rebuild with GCC 16.2.1, clang and LLD 23.1.7, binutils 2.47, glibc 2.44 and wayland-scanner 1.26.0. Other versions
# give other bytes; the script prints the versions found in the files and on this machine, so a difference can be
# told apart from a changed file. To run your own build in place of the shipped files: ./install.sh
# --build-wine-speed --build-shim (docs/development.md).
#
# Exit status: 0 everything matched; 1 a file differs from its pin, or git holds another binary file; 2 a rebuilt file
# has other bytes; 3 a build failed.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BUILD=1 KEEP=""
while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) BUILD=0 ;;
        --keep) KEEP=${2:?--keep needs a folder}; shift ;;
        -h | --help) sed -n '/^# Checks/,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1 (see --help)" >&2; exit 3 ;;
    esac
    shift
done

# name in the repository, variable of install.sh that pins it
FILES="wine-speed/gdiplus.dll:GDIPLUS_SHA wine-speed/winmm.dll:WINMM_SHA wine-speed/comdlg32.dll:COMDLG32_SHA
wine-speed/winepulse.so:WINEPULSE_SHA wine-speed/winewayland.so:WINEWAYLAND_SHA wine-speed/winex11.so:WINEX11_SHA
wine-speed/dxgi.dll:DXGI_SHA wine-speed/dcomp.dll:DCOMP_SHA wine-speed/mlang.dll:MLANG_SHA
wine-speed/ucrtbase.dll:UCRTBASE_SHA winrt-json/premierenux_json.dll:SHIM_SHA"
KNOWN=""
for e in $FILES; do KNOWN="$KNOWN ${e%%:*}"; done
STATUS=0
# a file against its pin (1) counts before a failed build (3), and that before a rebuilt file with other bytes (2)
fail() {
    case "$STATUS:$1" in
        1:*) ;;
        *:1) STATUS=1 ;;
        3:*) ;;
        *) STATUS=$1 ;;
    esac
}
sha() { sha256sum "$1" | cut -c1-64; }

# Python: what the files tell about their toolchain, the time stamp of a PE file, and a comparison of two PE files
# without their time stamp and checksum
pe() {
    python3 -I - "$@" << 'PY'
import datetime, re, struct, sys

def pe_header(d):
    if d[:2] != b'MZ' or len(d) < 0x40:
        return None
    o = struct.unpack_from('<I', d, 0x3c)[0]
    if d[o:o + 4] != b'PE\0\0':
        return None
    return o + 4, o + 24                      # COFF header, optional header

def elf_comment(d):
    if d[:5] != b'\x7fELF\x02':
        return None
    shoff, = struct.unpack_from('<Q', d, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from('<HHH', d, 0x3a)
    secs = [struct.unpack_from('<IIQQQQ', d, shoff + i * shentsize) for i in range(shnum)]
    names = secs[shstrndx][4]
    for name, _type, _flags, _addr, off, size in secs:
        if d[names + name:d.index(b'\0', names + name)] == b'.comment':
            return [s.decode(errors='replace') for s in d[off:off + size].split(b'\0') if s]
    return []

cmd, files = sys.argv[1], sys.argv[2:]
if cmd == 'info':
    for path in files:
        d = open(path, 'rb').read()
        h = pe_header(d)
        if h:
            coff, opt = h
            stamp, = struct.unpack_from('<I', d, coff + 4)
            when = datetime.datetime.fromtimestamp(stamp, datetime.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
            gcc = sorted({m.decode(errors='replace') for m in re.findall(rb'GCC: \([^\0]*', d)})
            print(f'{path}: PE, linker version {d[opt + 2]}.{d[opt + 3]}, time stamp {when}'
                  + (', strings ' + '; '.join(gcc) if gcc else ''))
        elif elf_comment(d) is not None:
            print(f'{path}: ELF, .comment ' + ('; '.join(elf_comment(d)) or 'empty'))
        else:
            print(f'{path}: neither PE nor 64-bit ELF')
elif cmd == 'stamp':
    d = open(files[0], 'rb').read()
    print(struct.unpack_from('<I', d, pe_header(d)[0] + 4)[0])
elif cmd == 'same-but-stamp':
    data = []
    for path in files:
        d = bytearray(open(path, 'rb').read())
        coff, opt = pe_header(d)
        d[coff + 4:coff + 8] = bytes(4)       # TimeDateStamp
        d[opt + 64:opt + 68] = bytes(4)       # CheckSum
        data.append(d)
    sys.exit(0 if data[0] == data[1] else 1)
PY
}

echo "== SHA-256 of the shipped files and the pins in install.sh"
for e in $FILES; do
    f=${e%%:*} var=${e#*:}
    pin=$(sed -n "s/^$var=//p" "$ROOT/install.sh")
    if [ ! -f "$ROOT/$f" ]; then
        printf 'MISSING   %s\n' "$f"; fail 1
    elif [ -z "$pin" ]; then
        printf 'NO PIN    %s (install.sh has no %s)\n' "$f" "$var"; fail 1
    elif [ "$(sha "$ROOT/$f")" = "$pin" ]; then
        printf 'ok        %-32s %s (%s)\n' "$f" "$pin" "$var"
    else
        printf 'MISMATCH  %-32s %s, install.sh %s=%s\n' "$f" "$(sha "$ROOT/$f")" "$var" "$pin"; fail 1
    fi
done

echo "== binary files in git"
if git -C "$ROOT" rev-parse --is-inside-work-tree > /dev/null 2>&1; then
    pngs=0 other=""
    while IFS= read -r -d '' f; do
        [ -f "$ROOT/$f" ] || continue
        # binary: a NUL byte anywhere
        tr -d '\000' < "$ROOT/$f" | cmp -s - "$ROOT/$f" && continue
        case "$KNOWN " in *" $f "*) continue ;; esac
        case "$f" in docs/*.png) pngs=$((pngs + 1)); continue ;; esac
        other="$other $f"
    done < <(git -C "$ROOT" ls-files -z)
    if [ -z "$other" ]; then
        echo "ok        the eleven files above and $pngs PNG images in docs/; nothing else"
    else
        for f in $other; do printf 'UNKNOWN   %s (binary, not checked by this script)\n' "$f"; done
        fail 1
    fi
else
    echo "skipped   not a git checkout"
fi

echo "== toolchain traces in the shipped files"
# shellcheck disable=SC2086
(cd "$ROOT" && pe info $KNOWN)

if [ "$BUILD" = 0 ]; then
    if [ "$STATUS" = 0 ]; then echo "result: all files match their pins"; else echo "result: FAILED (see above)"; fi
    exit "$STATUS"
fi

echo "== tools on this machine"
first() { "$@" 2>&1 | sed -n '/[0-9]/{s/^ *//p;q}'; }
for t in gcc clang ld.lld ld llvm-strip x86_64-w64-mingw32-gcc x86_64-w64-mingw32-strip wayland-scanner flex bison \
    make; do
    if command -v "$t" > /dev/null 2>&1; then printf '%-26s %s\n' "$t" "$(first "$t" --version)"
    else printf '%-26s %s\n' "$t" "not installed"; fi
done
printf '%-26s %s\n' glibc "$(getconf GNU_LIBC_VERSION 2> /dev/null || echo unknown)"
for m in libpulse wayland-client xkbcommon egl; do
    printf '%-26s %s\n' "$m" "$(pkg-config --modversion "$m" 2> /dev/null || echo "no development files")"
done

if [ -n "$KEEP" ]; then
    mkdir -p "$KEEP" && OUT=$(cd "$KEEP" && pwd) || exit 3
else
    OUT=$(mktemp -d) || exit 3
    trap 'rm -rf "$OUT"' EXIT
fi
# the shipped files' settings, not the caller's: no compiler or flags from the environment, the build's own time stamp
CLEAN=(env -u CC -u CFLAGS -u CPPFLAGS -u CXXFLAGS -u LDFLAGS -u SOURCE_DATE_EPOCH -u x86_64_CFLAGS -u x86_64_LDFLAGS)
if command -v clang > /dev/null 2>&1 && command -v ld.lld > /dev/null 2>&1; then
    CLEAN+=(x86_64_CC=clang)
else
    echo "note: no clang with lld; Wine's configure takes the MinGW-w64 compiler, and the three DLLs will differ"
fi
command -v x86_64-w64-mingw32-strip > /dev/null 2>&1 &&
    echo "note: build.sh strips the DLLs with x86_64-w64-mingw32-strip here; the shipped ones are what a build with" \
        "llvm-strip gives, which leaves them unchanged"

compare() { # SHIPPED REBUILT
    if cmp -s "$1" "$2"; then
        printf 'same      %-32s %s\n' "${1#"$ROOT"/}" "$(sha "$2")"
        return 0
    fi
    printf 'DIFFERS   %-32s rebuilt: %s\n' "${1#"$ROOT"/}" "$(sha "$2")"
    fail 2
    return 1
}

echo "== building wine-speed/ again"
if "${CLEAN[@]}" bash "$ROOT/wine-speed/build.sh" "$OUT/wine-speed"; then
    echo "== rebuilt wine-speed/ files against the shipped ones"
    for f in gdiplus.dll winmm.dll comdlg32.dll winepulse.so winewayland.so winex11.so dxgi.dll dcomp.dll mlang.dll \
        ucrtbase.dll; do
        compare "$ROOT/wine-speed/$f" "$OUT/wine-speed/$f"
    done
else
    echo "FAILED    wine-speed/build.sh (see above)"
    fail 3
fi

echo "== building the JSON shim again"
if command -v x86_64-w64-mingw32-gcc > /dev/null 2>&1; then
    shim="$ROOT/winrt-json/premierenux_json.dll"
    # GNU ld writes SOURCE_DATE_EPOCH as the time stamp of a PE file; the shipped one has its build time
    if stamp=$(pe stamp "$shim") &&
        "${CLEAN[@]}" SOURCE_DATE_EPOCH="$stamp" bash "$ROOT/winrt-json/build.sh" "$OUT/premierenux_json.dll"; then
        if ! compare "$shim" "$OUT/premierenux_json.dll"; then
            if pe same-but-stamp "$shim" "$OUT/premierenux_json.dll"; then
                echo "          (the same except for the time stamp and the checksum of the PE header)"
            fi
        fi
    else
        echo "FAILED    winrt-json/build.sh (see above)"
        fail 3
    fi
else
    echo "skipped   no MinGW-w64 cross compiler (x86_64-w64-mingw32-gcc)"
fi
[ -z "$KEEP" ] || echo "rebuilt files: $OUT"

case "$STATUS" in
    0) echo "result: all files match their pins and the rebuilt files have the same bytes" ;;
    1) echo "result: FAILED: a shipped file does not match install.sh, or git holds an unknown binary (see above)" ;;
    2) echo "result: the rebuilt files have other bytes; with other compiler versions than the ones above this is" \
        "expected and says nothing about the shipped files" ;;
    *) echo "result: a build failed (see above)" ;;
esac
exit "$STATUS"
