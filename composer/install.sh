#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Animation Composer support for Premiere 2027. Build from source, leaving Wine and the vendor packages in place.
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/../scripts/common.sh"
die() { echo "composer: $*" >&2; exit 1; }
for tool in node npm bwrap python3 clang lld-link ld.lld llvm-dlltool llvm-strip make flex bison patch curl tar xz \
            sha256sum pkg-config flock; do
    command -v "$tool" >/dev/null || die "install $tool first"
done
[[ -f "$PRNUX_HOME/scripts/launch_premiere.sh" ]] || die "install PremiereNux first"
[[ $(uname -m) == x86_64 ]] || die "the Wine patch targets x86_64"
bwrap --dev-bind / / --tmpfs /tmp --ro-bind-data 0 /tmp/verify -- true </dev/null || die "Bubblewrap needs user namespaces"
stage=$(mktemp -d "$PRNUX_HOME/.composer.XXXXXXXX")
work=$(mktemp -d)
trap 'rm -rf -- "$work" "$stage"' EXIT
[[ $work != *[[:space:]]* ]] || die "set TMPDIR to a folder without spaces"
mkdir -p "$stage/agent" "$work/src" "$work/build" "$PRNUX_HOME/downloads"
cd "$work"
# Use the source pin of wine-speed, in a separate cache from the prebuilt runner.
url=$(sed -n 's/^WINE_SRC_URL=//p' "$HERE/../wine-speed/build.sh")
sha=$(sed -n 's/^WINE_SRC_SHA=//p' "$HERE/../wine-speed/build.sh")
[[ $url == */wine-11.17.tar.xz && ${#sha} == 64 ]] || die "expected the Wine 11.17 source pin"
archive="$PRNUX_HOME/downloads/composer-wine-11.17.tar.xz"
if [[ ! -f $archive ]] || [[ $(sha256sum "$archive" | cut -c1-64) != "$sha" ]]; then
    curl -fsSL --retry 3 --connect-timeout 20 "$url" -o source.tar.xz
    echo "$sha  source.tar.xz" | sha256sum -c -
    mv source.tar.xz "$archive"
fi
tar -xJf "$archive" --strip-components=1 -C src
patch --batch --fuzz=0 -d src -p1 < "$HERE/wine-11.17-composer.patch"
export SOURCE_DATE_EPOCH=1797379200
cd build
../src/configure CC="${CC:-clang}" CROSSCFLAGS=-O2 --enable-archs=x86_64 --disable-tests --without-x \
    --without-freetype --without-wayland --without-vulkan --without-gstreamer --without-pulse \
    > configure.log 2>&1 || { tail -30 configure.log >&2; die "Wine configure failed"; }
dll=dlls/kernel32/x86_64-windows/kernel32.dll
make -j"${JOBS:-4}" "$dll" > build.log 2>&1 || { tail -30 build.log >&2; die "Wine build failed"; }
llvm-strip --strip-debug -o "$stage/kernel32.dll" "$dll"
# The Windows client only needs these two import libraries.
printf '%s\n' 'LIBRARY kernel32.dll' EXPORTS ExitProcess Sleep GetCommandLineW CreateFileW ReadFile CloseHandle \
    GetStdHandle WriteFile GetCurrentProcessId MoveFileW DeleteFileW > kernel32.def
printf '%s\n' 'LIBRARY shell32.dll' EXPORTS CommandLineToArgvW > shell32.def
for dll in kernel32 shell32; do
    llvm-dlltool -m i386:x86-64 -d "$dll.def" -l "$dll.lib"
done
clang -O2 -Wall -ffreestanding -fno-stack-protector -fshort-wchar --target=x86_64-w64-mingw32 \
    -c "$HERE/ccx.c" -o ccx.obj
lld-link /entry:entry /subsystem:console /nodefaultlib ccx.obj kernel32.lib shell32.lib \
    "/out:$stage/agent/UnifiedPluginInstallerAgent.exe"
cd "$stage"
cp "$HERE"/{socket.js,socket.cjs,package.json,package-lock.json,composer.py} .
npm ci --ignore-scripts --no-fund --no-audit
node --check socket.js
node --check socket.cjs
exec 9>>"${PRNUX_PLUGIN_LOCK:-$WINEPREFIX.plugins.lock}"
flock -n 9 || die "close Premiere and Product Manager before updating"
target="$PRNUX_HOME/composer"
if [[ -e $target || -L $target ]]; then
    [[ ! -L $target && -f $target/composer.py ]] || die "$target is not a Composer support folder"
    mkdir -p "$PRNUX_HOME/backups"
    old=$(mktemp -d "$PRNUX_HOME/backups/composer.XXXXXXXX")
    mv -T "$target" "$old"
fi
mv -T "$stage" "$target" || { if [[ -n ${old:-} ]]; then mv -T "$old" "$target"; fi; exit 1; }
echo "Animation Composer support installed in $target"
