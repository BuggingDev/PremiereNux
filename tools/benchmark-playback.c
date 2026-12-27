// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PremiereNux contributors
// Times the reader's Read entry point the way Premiere calls it: playback, frames
// skipped to catch up, the step back after a stop, and reverse playback.
// Build with -DREADER='"/path/prnux-video.c"' to time another version. With an
// argument it prints a checksum per frame instead, to compare two versions.
#ifndef READER
#define READER "../playback/prnux-video.c"
#endif
#include READER
#include <assert.h>
#include <libavutil/adler32.h>
#include <unistd.h>

enum { W = 1920, H = 1080, BYTES = W * H * 4 };
static _Alignas(16) uint8_t image[128];
static uint8_t *pixels;
static int key;

static int64_t get(int pos) {
    GET(int, 0x58) = pos;
    GET(uint8_t *, 0x30) = pixels + (size_t)(pos % 5) * BYTES;
    int64_t start = av_gettime_relative();
    if (Read("C:\\clip.mp4", image, 0, &key)) {
        fprintf(stderr, "The reader could not deliver frame %d\n", pos);
        _exit(1);
    }
    return av_gettime_relative() - start;
}

static int order(const void *a, const void *b) {
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return (x > y) - (x < y);
}

static void report(const char *name, int64_t *us, int n) {
    int late = 0;
    for (int i = 0; i < n; i++) late += us[i] > 16000;
    qsort(us, n, sizeof *us, order);
    printf("  %-26s median %7.2f  p95 %7.2f  max %7.2f ms, %d of %d over 16 ms\n", name,
           us[n / 2] / 1000., us[n * 95 / 100] / 1000., us[n - 1] / 1000., late, n);
}

int main(int argc, char **argv) {
    (void)argv;
    int64_t us[300];
    int n = 0;
    GET(int, 4) = W;
    GET(int, 8) = H;
    GET(int, 0x2c) = W * 4;
    pixels = aligned_alloc(4096, 5 * (size_t)BYTES);
    assert(pixels);
    memset(pixels, 0xff, 5 * (size_t)BYTES);
    if (argc > 1) {
        const int jumps[] = {30, 60, 59, 200, 205, 240, 239, 400, 90, 1000, 1010, 1100, 1130};
        for (int i = 0; i < 140 + (int)(sizeof jumps / sizeof *jumps); i++) {
            int pos = i < 140 ? i : jumps[i - 140];
            get(pos);
            printf("%d %08x\n", pos, (unsigned)av_adler32_update(1, GET(uint8_t *, 0x30), BYTES));
        }
        fflush(stdout);
        _exit(0);
    }
    for (int i = 0; i < 320; i++) {
        int64_t t = get(i);
        if (i >= 20) us[n++] = t;
        av_usleep(8000);
    }
    report("playback", us, n);
    av_usleep(150000);
    n = 0;
    for (int i = 350; i < 1100; i += 30) {
        us[n++] = get(i);
        av_usleep(10000);
    }
    report("every 30th frame", us, n);
    n = 0;
    for (int round = 0; round < 5; round++) {
        for (int i = 1100; i < 1200; i++) get(i);
        av_usleep(60000);
        us[n++] = get(1137);
    }
    report("stop, 62 frames back", us, n);
    for (int i = 1138; i < 1200; i++) get(i);
    n = 0;
    for (int i = 1199; i > 1000; i--) {
        us[n++] = get(i);
        av_usleep(8000);
    }
    report("reverse", us, n);
    fflush(stdout);
    _exit(0);  // the decoder's threads still run
}
