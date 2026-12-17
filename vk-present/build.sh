#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Builds premierenux_present.so with the system's C compiler (gcc or clang) and writes the Vulkan loader's manifest for
# it, premierenux_present.json. The loader takes the layer from a vulkan/implicit_layer.d folder of XDG_DATA_DIRS, and
# only with PREMIERENUX_PRESENT=1 in the environment.
#   build.sh [OUTPUT.so [MANIFEST_DIR]]     (default: ./premierenux_present.so, the manifest next to it)
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-$HERE/premierenux_present.so}
DIR=${2:-$(dirname "$OUT")}
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "error: no C compiler found (cc, gcc or clang)" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")" "$DIR"
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
# a new file under a new name: a running Premiere keeps the old one mapped
"$CC" -O2 -Wall -Wextra -fPIC -shared -fvisibility=hidden -pthread -o "$OUT.new" "$HERE/premierenux_present.c" -ldl
mv -f "$OUT.new" "$OUT"
# the path as a JSON string
LIB=$(printf '%s' "$OUT" | sed 's/\\/\\\\/g; s/"/\\"/g')
cat > "$DIR/premierenux_present.json.new" <<EOF
{
    "file_format_version": "1.1.2",
    "layer": {
        "name": "VK_LAYER_PREMIERENUX_present",
        "type": "GLOBAL",
        "library_path": "$LIB",
        "api_version": "1.4.335",
        "implementation_version": "1",
        "description": "PremiereNux: a present to a window that Wine copies returns once the frame is there",
        "functions": {
            "vkGetInstanceProcAddr": "premierenux_GetInstanceProcAddr",
            "vkGetDeviceProcAddr": "premierenux_GetDeviceProcAddr"
        },
        "enable_environment": { "PREMIERENUX_PRESENT": "1" },
        "disable_environment": { "PREMIERENUX_PRESENT_DISABLE": "1" }
    }
}
EOF
mv -f "$DIR/premierenux_present.json.new" "$DIR/premierenux_present.json"
echo "built $OUT and $DIR/premierenux_present.json"
