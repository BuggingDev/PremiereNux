// SPDX-License-Identifier: GPL-3.0-or-later
// Runs playback/route.s on real files: prints "adobe" where NukeAV refuses the file, "nukeav" where it goes on.
#define _GNU_SOURCE
#include <libavformat/avformat.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

// The layout of NukeAV's own FFmpeg 9.1, which route.s has built in
_Static_assert(offsetof(AVFormatContext, iformat) == 8 && offsetof(AVFormatContext, nb_streams) == 0x2c &&
               offsetof(AVFormatContext, streams) == 0x30 && offsetof(AVStream, codecpar) == 0x10 &&
               offsetof(AVStream, nb_frames) == 0x38 && offsetof(AVCodecParameters, codec_id) == 4 &&
               offsetof(AVCodecParameters, format) == 0x2c && offsetof(AVCodecParameters, profile) == 0x40, "layout");

int main(int argc, char **argv)
{
    unsigned char *base = mmap(NULL, 0x282a000, PROT_READ | PROT_WRITE | PROT_EXEC,
                               MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    FILE *f = fopen(argv[1], "rb");
    if (base == MAP_FAILED || !f || !fread(base + 0x2829000, 1, 0x1000, f))
        return 1;
    memcpy(base + 0x4c1ab, "\xb8\x01\x00\x00\x00\xc3", 6); // refuse: return 1
    memcpy(base + 0x4c1f1, "\x31\xc0\xc3", 3);             // keep: return 0
    av_log_set_level(AV_LOG_QUIET);
    for (int i = 2; i < argc; i++) {
        AVFormatContext *c = NULL;
        if (avformat_open_input(&c, argv[i], NULL, NULL) || avformat_find_stream_info(c, NULL) < 0)
            return 1;
        int video = av_find_best_stream(c, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
        int audio = av_find_best_stream(c, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
        long result = video < 0 ? -1 : video, sound = audio < 0 ? -1 : audio;
        char *frame = (char *)&c - 0x238;
        __asm__ volatile("push %%rbp\n mov %[frame],%%rbp\n call *%[code]\n pop %%rbp"
                         : "+a"(result), "+d"(sound) : [frame] "r"(frame), [code] "r"(base + 0x2829000)
                         : "rcx", "r8", "r9", "r10", "memory", "cc");
        printf("%s ", result ? "adobe" : "nukeav");
        avformat_close_input(&c);
    }
    puts("");
    return 0;
}
