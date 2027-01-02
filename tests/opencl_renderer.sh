#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2027 PremiereNux contributors
#
# What Premiere's OpenCL renderer needs on AMD GPUs, without a GPU:
#  - premierenux_opencl.so puts its #pragma line in front of a program's source and hands the source on unchanged, with
#    and without lengths, and passes a call without source through;
#  - opencl_queue.py leaves a DLL without clCreateCommandQueue, and a file that is no DLL, as they are; on a copy of the
#    installed runner's opencl.dll it gives the one that install.sh pins.
cd "$(dirname "$0")/.." || exit 1
CC=${CC:-cc}
command -v "$CC" > /dev/null 2>&1 || { echo "opencl_renderer: skipped (no C compiler)"; exit 0; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
bash opencl/build.sh "$t/shim.so" > /dev/null || { echo "opencl_renderer: FAILED: the shim does not build"; exit 1; }
# a stand-in for the system's OpenCL loader that prints the source it gets
cat > "$t/cl.c" <<'C'
#include <stdio.h>
#include <string.h>
void *clCreateProgramWithSource(void *c, unsigned n, const char **s, const size_t *l, int *e) {
    printf("%u<", n);
    for (unsigned i = 0; s && i < n; i++) fwrite(s[i], 1, l && l[i] ? l[i] : strlen(s[i]), stdout);
    printf(">\n");
    *e = s ? 0 : -30;
    return s ? c : NULL;
}
C
cat > "$t/main.c" <<'C'
#include <stddef.h>
#include <stdio.h>
void *clCreateProgramWithSource(void *, unsigned, const char **, const size_t *, int *);
int main(void) {
    const char *s[2] = {"first\nXX", "second"};
    size_t l[2] = {6, 0};
    int e = 9, c;
    void *p;
    p = clCreateProgramWithSource(&c, 2, s, l, &e);
    printf("%d %d\n", p == &c, e);
    p = clCreateProgramWithSource(&c, 2, s, NULL, &e);
    printf("%d %d\n", p == &c, e);
    p = clCreateProgramWithSource(&c, 0, NULL, NULL, &e);
    printf("%d %d\n", p == NULL, e);
}
C
"$CC" -shared -fPIC -Wl,-soname,libOpenCL.so.1 -o "$t/libOpenCL.so.1" "$t/cl.c" &&
    "$CC" -o "$t/main" "$t/main.c" "$t/shim.so" || exit 1
line='#pragma clang diagnostic ignored "-Wincompatible-pointer-types"'
want="3<$line
#line 1
first
second>
1 0
3<$line
#line 1
first
XXsecond>
1 0
0<>
1 -30"
if [ "$(LD_LIBRARY_PATH="$t" "$t/main")" = "$want" ]; then
    echo "opencl_renderer: the shim relaxes a program's source and keeps its text"
else
    echo "opencl_renderer: FAILED: a program's source did not arrive as expected"; LD_LIBRARY_PATH="$t" "$t/main"; fail=1
fi
if command -v python3 > /dev/null 2>&1; then
    pin() { sed -n "s/^$1=//p" install.sh; }
    cp wine-speed/gdiplus.dll "$t/other.dll"
    printf 'no DLL' > "$t/text.dll"
    before=$(cat "$t/other.dll" "$t/text.dll" | sha256sum)
    if python3 -I scripts/opencl_queue.py "$t/other.dll" 2> /dev/null ||
       python3 -I scripts/opencl_queue.py "$t/text.dll" 2> /dev/null ||
       [ "$(cat "$t/other.dll" "$t/text.dll" | sha256sum)" != "$before" ]; then
        echo "opencl_renderer: FAILED: opencl_queue.py took a file without clCreateCommandQueue"; fail=1
    else
        echo "opencl_renderer: opencl_queue.py leaves other files alone"
    fi
    home="${PRNUX_HOME:-$HOME/.local/share/premierenux}"
    for dll in "$home/runner/lib/wine/x86_64-windows/opencl.dll" "$home/backups/runner-stock/opencl.dll"; do
        [ "$(sha256sum "$dll" 2> /dev/null | cut -c1-64)" = "$(pin OPENCL_STOCK_SHA)" ] || continue
        cp "$dll" "$t/opencl.dll"
        python3 -I scripts/opencl_queue.py "$t/opencl.dll" > /dev/null
        if [ "$(sha256sum "$t/opencl.dll" | cut -c1-64)" = "$(pin OPENCL_FIX_SHA)" ] &&
           python3 -I scripts/opencl_queue.py "$t/opencl.dll" | grep -q already &&
           [ "$(python3 -I scripts/opencl_queue.py --show "$t/opencl.dll")" = fixed ]; then
            echo "opencl_renderer: opencl_queue.py gives the opencl.dll that install.sh pins, and leaves it so"
        else
            echo "opencl_renderer: FAILED: opencl_queue.py did not give OPENCL_FIX_SHA"; fail=1
        fi
        break
    done
fi
exit "$fail"
