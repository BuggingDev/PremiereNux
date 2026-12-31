#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build a forwarding DLL for the Wine GDI+ shipped with PremiereNux.
set -euo pipefail
cd "$(dirname "$0")"
out=${1:?expected an absolute output directory}
src=../wine-speed/gdiplus.dll
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
printf 'LIBRARY kernel32.dll\nEXPORTS\nGetModuleFileNameW\nGetEnvironmentVariableA\n' > "$tmp/kernel32.def"
printf 'LIBRARY nux_gdip.dll\nEXPORTS\n' > "$tmp/base.def"
llvm-readobj --coff-exports "$src" | awk -v base="$tmp/base.def" '
BEGIN {
    print "LIBRARY gdiplus.dll\nEXPORTS"
    localfn["GdipCreateSolidFill"]="paintSolid"
    localfn["GdipSetSolidFillColor"]="paintBrush"
    localfn["GdipGraphicsClear"]="paintClear"
    localfn["GdipCreatePen1"]="paintPen"
    localfn["GdipSetPenColor"]="paintStroke"
}
/Ordinal:/ { ord=$2 }
/Name:/ {
    name=$2
    if(name !~ /^[a-zA-Z0-9_]+$/ || !ord) exit 1
    if(name in localfn) {
        print name >> base
        target=localfn[name]
        total++
    } else target="nux_gdip." name
    print name "=" target " @" ord
}
END { if(total!=5) exit 1 }
' > "$tmp/exports.def"
for name in kernel32 base; do
    llvm-dlltool -m i386:x86-64 -d "$tmp/$name.def" -l "$tmp/$name.lib"
done
clang --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -Wall -Wextra -O2 -c gdip.c -o "$tmp/gdip.obj"
lld-link /dll /entry:DllMain /nodefaultlib /timestamp:0 "/def:$tmp/exports.def" "$tmp/gdip.obj" "$tmp"/*.lib "/out:$tmp/gdiplus.dll"
# Wine substitutes its built-in gdiplus for files carrying its marker. Keep the original intact.
test "$(dd if="$src" bs=1 skip=64 count=16 status=none)" = "Wine builtin DLL"
cp "$src" "$tmp/nux_gdip.dll"
dd if=/dev/zero of="$tmp/nux_gdip.dll" bs=1 seek=64 count=16 conv=notrunc status=none
mv -f "$tmp/gdiplus.dll" "$tmp/nux_gdip.dll" "$out/"
