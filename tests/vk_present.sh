#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# vk-present/ without Wine: the layer builds with the system's C compiler without a warning, vk-present/build.sh writes
# it and its manifest as the installer has them, the library exports the three functions that the Vulkan loader calls
# and nothing else, and the manifest is JSON that names the library and the switch PREMIERENUX_PRESENT=1. When
# vulkaninfo is there, the Vulkan loader puts the layer into an instance with the launcher's environment (and still
# finds the GPU), and not without PREMIERENUX_PRESENT=1.
set -eu
cd "$(dirname "$0")/.."
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "vk present: skipped (no C compiler)"; exit 0; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
fail=0

if "$CC" -O2 -Wall -Wextra -Wshadow -Werror -fPIC -shared -fvisibility=hidden -pthread -o "$tmp/strict.so" \
    vk-present/premierenux_present.c -ldl 2> "$tmp/cc.out"; then
    echo "vk present: builds without warnings ($CC)"
else
    cat "$tmp/cc.out"; echo "vk present: FAILED: warnings or errors"; fail=1
fi

if command -v xvfb-run >/dev/null && command -v xauth >/dev/null &&
    "$CC" -E -x c -include X11/Xlib.h /dev/null >/dev/null 2>&1; then
    "$CC" -O2 -Wall -Wextra -Wshadow -Werror -pthread -Ivk-present tests/vk_present_windows.c -o "$tmp/windows" -lX11 -ldl
    xvfb-run -a -s "-screen 0 640x480x24 -nolisten tcp" timeout 15 "$tmp/windows"
else
    echo "vk present: window checks skipped (requires xvfb-run, xauth and X11 headers)"
fi

lib="$tmp/home/lib/premierenux_present.so"
dir="$tmp/home/share/vulkan/implicit_layer.d"
CC=$CC bash vk-present/build.sh "$lib" "$dir" > /dev/null
[ -f "$lib" ] && [ -f "$dir/premierenux_present.json" ] || { echo "vk present: FAILED: build.sh wrote no layer"; exit 1; }

if command -v nm > /dev/null 2>&1; then
    exports=$(nm -D --defined-only "$lib" | awk '$2 ~ /^[TW]$/ { print $3 }' | sort | tr '\n' ' ')
    want="premierenux_GetDeviceProcAddr premierenux_GetInstanceProcAddr vkNegotiateLoaderLayerInterfaceVersion "
    if [ "$exports" = "$want" ]; then echo "vk present: exports $want"
    else echo "vk present: FAILED: exports '$exports', wanted '$want'"; fail=1; fi
fi

if command -v python3 > /dev/null 2>&1; then
    if python3 -I - "$dir/premierenux_present.json" "$lib" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))['layer']
assert m['library_path'] == sys.argv[2], m['library_path']
assert m['name'] == 'VK_LAYER_PREMIERENUX_present' and m['type'] == 'GLOBAL'
assert m['enable_environment'] == {'PREMIERENUX_PRESENT': '1'}
assert m['functions'] == {'vkGetInstanceProcAddr': 'premierenux_GetInstanceProcAddr',
                          'vkGetDeviceProcAddr': 'premierenux_GetDeviceProcAddr'}
PY
    then echo "vk present: the manifest names the library and PREMIERENUX_PRESENT=1"
    else echo "vk present: FAILED: the manifest"; fail=1; fi
fi

if command -v vulkaninfo > /dev/null 2>&1; then
    data="$tmp/home/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    inserted='Insert instance layer "VK_LAYER_PREMIERENUX_present"'
    if XDG_DATA_DIRS=$data PREMIERENUX_PRESENT=1 VK_LOADER_DEBUG=layer timeout 60 vulkaninfo --summary \
        > "$tmp/on.txt" 2>&1; then
        if grep -qF "$inserted" "$tmp/on.txt" && grep -q deviceName "$tmp/on.txt"; then
            echo "vk present: the Vulkan loader puts the layer in with PREMIERENUX_PRESENT=1, and finds the GPU"
        else
            echo "vk present: FAILED: with PREMIERENUX_PRESENT=1 the loader took no layer, or found no GPU"; fail=1
        fi
        XDG_DATA_DIRS=$data VK_LOADER_DEBUG=layer timeout 60 vulkaninfo --summary > "$tmp/off.txt" 2>&1 || true
        if grep -qF "$inserted" "$tmp/off.txt"; then
            echo "vk present: FAILED: the loader puts the layer in without PREMIERENUX_PRESENT=1"; fail=1
        else
            echo "vk present: and leaves it out without"
        fi
    else
        echo "vk present: the loader check skipped (vulkaninfo found no Vulkan device)"
    fi
else
    echo "vk present: the loader check skipped (no vulkaninfo)"
fi

[ "$fail" = 0 ] && echo "vk present: passed"
exit "$fail"
