#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Install into one or more existing Wine prefixes. No registry edits.
set -eu
cd "$(dirname "$0")"
if [ "$#" -eq 0 ]; then
    . ../scripts/common.sh
    set -- "$WINEPREFIX"
fi
umask 077
lib="$HOME/.local/lib/nuxcontrol"
config="${XDG_CONFIG_HOME:-$HOME/.config}/nuxcontrol"
mkdir -p "$HOME/.local/bin" "$lib" "$config"
[ "$(stat -c %a "$config")" = 700 ] || { echo "Expected private directory $config (0700)" >&2; exit 1; }
tmp=$(mktemp -d "$lib/build.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
"${CC:-cc}" -Wall -Wextra -O2 agent.c -o "$tmp/agent" $(pkg-config --libs --cflags jansson)
"${CC:-cc}" -Wall -Wextra -O2 profile.c -o "$tmp/profile" $(pkg-config --libs --cflags glib-2.0)
if command -v clang >/dev/null && command -v llvm-dlltool >/dev/null && command -v lld-link >/dev/null; then
    printf 'LIBRARY user32.dll\nEXPORTS\nSetSysColors\n' > "$tmp/user32.def"
    printf 'LIBRARY kernel32.dll\nEXPORTS\nExitProcess\nGetEnvironmentVariableA\n' > "$tmp/kernel32.def"
    for dll in user32 kernel32; do
        llvm-dlltool -m i386:x86-64 -d "$tmp/$dll.def" -l "$tmp/$dll.lib"
    done
    clang --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -Wall -Wextra -c -O2 palette.c -o "$tmp/palette.obj"
    lld-link /entry:mainCRTStartup /subsystem:windows /nodefaultlib "$tmp"/*.lib "$tmp/palette.obj" "/out:$tmp/palette.exe"
    mv -f "$tmp/palette.exe" "$lib/"
    if command -v llvm-readobj >/dev/null; then
        ./build-paint.sh "$lib/paint"
    fi
    fx="${NUXFX_REPO:-$PWD/../../NuxFX}"
    if [ -f "$fx/scripts/tools/paint.h" ] && command -v ld.lld >/dev/null; then
        "$fx/scripts/build_d2d1.sh" --output "$lib/ae-paint.dll" ||
            echo "NuxFX solid paints unavailable. Check the NuxFX runner." >&2
    fi
else
    echo "Wine colors need clang, llvm-dlltool and lld-link" >&2
fi
link() {
    if [ -L "$2" ] && [ "$(readlink "$2")" = "$1" ]; then return; fi
    ln -sT -- "$1" "$2"
}
for prefix in "$@"; do
    drive="$(realpath -e "$prefix/drive_c")"
    exec 9>>"$(dirname "$drive").plugins.lock"
    flock -n 9 || { echo "Close the editors before installing" >&2; exit 1; }
    cep="$drive/Program Files (x86)/Common Files/Adobe/CEP/extensions"
    mkdir -p "$cep"
    link "$config" "$drive/NuxControl"
    link "$PWD/panel" "$cep/org.buggingdev.nuxcontrol"
    echo "Nux Control in $drive"
done
mv -f "$tmp/agent" "$tmp/profile" "$lib/"
install -m 755 nux "$HOME/.local/bin/nux"
for file in pp.css ae.css panel.css; do
    if [ ! -e "$config/$file" ]; then touch "$config/$file"; fi
done
echo "CSS: $config"
