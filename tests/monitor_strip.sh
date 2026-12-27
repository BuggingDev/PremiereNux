#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
cat > "$t/check.c" <<'C'
#include "premierenux_drop.c"
#include <assert.h>

static uint32_t pixels[720][1200];
static struct monitor_image image = {
    1152, 720, 0, 2, (char *)pixels, 0, 0, 0, 0, 24, 4800, 32, 0xff0000, 0xff00, 0xff
};

static void draw(int x, int y, int w, unsigned color, unsigned ink)
{
    for (int row = 0; row < 720; ++row)
        for (int col = 0; col < 1200; ++col)
            pixels[row][col] = 0xff1d1d1d;
    for (int row = y - 100; row < y + 7; ++row)
        for (int col = x; col < x + w; ++col)
            pixels[row][col] = color;
    for (int col = x; col < x + 60; ++col) pixels[y + 21][col] = ink;
}

int main(void)
{
    struct monitor_rect band;
    for (int w = 808; w <= 961; w += 153) {
        int y = w / 2;
        unsigned color = w == 808 ? 0xffffffff : 0xff000000;
        draw(165, y, w, color, w == 808 ? 0x616161 : 0x4096f3);
        assert(match_monitor(&image, 0, 0, 1152, 720, &band));
        assert(band.x == 165 && band.y == y && band.width == w);
        assert(pixels[y-1][165] == color);
        for (int i = 0; i < 7; ++i)
            for (int j = 165; j < 165+w; ++j) assert(pixels[y+i][j] == 0xff1d1d1d);
        assert(!match_monitor(&image, 0, 0, 1152, 720, &band));
    }
    /* A seven-row seam at every phase of both skip distances, with no
     * matching pixels above it and a dirty region only one pixel high. */
    for (int y = 78; y < 120; ++y) {
        draw(90, 180, 500, 0, 0x202020);
        for (int row = 70; row < 210; ++row)
            for (int x = 90; x < 590; ++x)
                pixels[row][x] = row >= y && row < y+7 ? 0xff000000 : 0xff1d1d1d;
        for (int x = 90; x < 150; ++x) pixels[y+21][x] = 0x4096f3;
        assert(match_monitor(&image, 114, y, 1, 1, &band));
        assert(band.y == y && band.x == 90 && band.width == 500);
    }
    draw(90, 320, 500, 0xffffff, 0x4096f3);
    assert(match_monitor(&image, 104, 340, 10, 2, &band));
    assert(pixels[320][91] == 0x1d1d1d);
    draw(90, 320, 500, 0, 0x202020);
    assert(!match_monitor(&image, 0, 0, 1152, 720, &band));
    draw(90, 320, 500, 0, 0x4096f3);
    pixels[321][480] = 1;
    assert(!match_monitor(&image, 0, 0, 1152, 720, &band));
    assert(!match_monitor(&image, -1, 0, 1, 1, &band));
    assert(!match_monitor(&image, 0, 0, ~0u, 1, &band));
    image.bytes_per_line = 20;
    assert(!match_monitor(&image, 0, 0, 1152, 720, &band));
    return 0;
}
C
"${CC:-cc}" -Wall -Wextra -Werror -O2 -Ix11-drop "$t/check.c" -o "$t/check" -pthread -ldl
"$t/check"
echo "Monitor strip tests passed"
