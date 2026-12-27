// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the actual importer ABI and worker on synthetic clips without Premiere.
// CI uses FFmpeg's H.264 CPU decoder. Local GPU runs use the production decoder.
#define _GNU_SOURCE
#include <assert.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/adler32.h>
#include <stdlib.h>
#include <string.h>

static const AVCodec *decoder(const char *name) {
    assert(!strcmp(name, "h264_cuvid"));
    const char *gpu = getenv("TEST_NVDEC");
    return avcodec_find_decoder_by_name(gpu && !strcmp(gpu, "1") ? name : "h264");
}
static int seeks;
static int count_seek(AVFormatContext *ctx, int stream, int64_t ts, int flags) {
    seeks++;
    return av_seek_frame(ctx, stream, ts, flags);
}
#define av_seek_frame count_seek
#define avcodec_find_decoder_by_name decoder
#include "../playback/prnux-video.c"
#undef avcodec_find_decoder_by_name
#undef av_seek_frame

static const char *url = "C:\\test.MP4";
static _Alignas(8) unsigned char image[128];
static int key;

static uint32_t frame(int pos, int pad) {
    int w = reader.width, h = reader.height, stride = w * 4 + pad;
    uint8_t *pixels = GET(uint8_t *, 0x30);
    GET(int, 0x2c) = stride;
    GET(int, 0x58) = pos;
    if (pad)
        memset(pixels, 0xa5, (size_t)stride * h);
    assert(Read(url, image, 0, &key) == 0);
    assert(Active(&key) && !Active(image));
    uint32_t sum = 1;
    for (int y = 0; y < h; y++) {
        sum = av_adler32_update(sum, pixels, w * 4);
        for (int j = 0; j < pad; j++)
            assert(pixels[4 * w + j] == 0xa5);
        pixels += stride;
    }
    return sum;
}

int main(int argc, char **argv) {
    assert(argc == 4);
    int w = atoi(argv[1]), h = atoi(argv[2]), frames = atoi(argv[3]);
    assert(frames >= 6 && frames <= 256);
    assert(!supported_size(4098, 2160) && !supported_size(2160, 4098));
    assert(!supported_size(1919, 1080) && !supported_size(3840, 3840));
    Reader ring = {0};
    plan_cache(&ring, 1920, 1080);
    assert(ring.slots == 56 && ring.ahead == 32);
    plan_cache(&ring, 2160, 3840);
    assert(ring.slots >= 12 && ring.slots <= 14 && ring.ahead < ring.slots);
    ring.pos[0] = 15;
    assert(find(&ring, 17, 0) == -1);
    ring.pos[1] = 19;
    assert(find(&ring, 17, 0) == 0 && find(&ring, 19, 0) == 1);
    assert(find(&ring, 20, 1) == 1 && find(&ring, 21, 1) == -1);

    setenv("PRNUX_NVDEC", "0", 1);
    assert(Read(url, NULL, 0, &key) && !online);
    setenv("PRNUX_NVDEC", "1", 1);
    assert(Read("C:\\test.mov", NULL, 0, &key) && !online);
    assert(Read(url, NULL, 0, &key) && online && !Active(&key));
    assert(reader.width == w && reader.height == h);
    GET(int, 4) = w / 2;
    GET(int, 8) = h / 2;
    GET(int, 0x2c) = w * 4;
    GET(uint8_t *, 0x30) = malloc((size_t)(w * 4 + 32) * h);
    assert(GET(uint8_t *, 0x30));
    assert(Read(url, image, 0, &key));
    GET(int, 4) = w;
    GET(int, 8) = h;
    GET(int, 0x2c) = w * 4 - 1;
    assert(Read(url, image, 0, &key));
    uint32_t sums[256];
    for (int i = 0; i < frames; i++)
        sums[i] = frame(i, 0);
    assert(sums[0] != sums[frames - 1]);
    if (getenv("TEST_GAP"))
        assert(sums[94] == sums[95] && sums[96] != sums[95]);
    assert(frame(frames, 0) == sums[frames - 1]);
    GET(int, 0x58) = frames + 2;
    assert(Read(url, image, 0, &key) && !Active(&key));
    int64_t start = av_gettime_relative();
    for (int i = frames - 1; i >= 0; i--)
        assert(frame(i, 0) == sums[i]);
    assert(seeks <= frames / 10 + 1);
    printf("Reverse playback: %d seeks for %d frames in %.1f ms including checksums\n",
           seeks, frames, (av_gettime_relative() - start) / 1000.);
    // Back across the ring boundary, forward jump, reverse, repeated frames.
    int order[] = {frames - 2, 0, frames - 1, 2, 1, 1, 0, 4, 3};
    for (unsigned i = 0; i < sizeof order / sizeof *order; i++)
        assert(frame(order[i], 32) == sums[order[i]]);
    if (frames >= 170) {
        // A fast forward jump cannot turn uncached intermediate frames into
        // a held image. Check the skipped range and the final one-frame hold.
        assert(frame(0, 0) == sums[0]);
        pthread_mutex_lock(&lock);
        unsigned start_head = reader.head;
        pthread_mutex_unlock(&lock);
        assert(frame(95, 0) == sums[95]);
        pthread_mutex_lock(&lock);
        assert(reader.head - start_head < 80);
        pthread_mutex_unlock(&lock);
        for (int i = 65; i <= 97; i++)
            assert(frame(i, 0) == sums[i]);
        assert(frame(frames, 0) == sums[frames - 1]);
        GET(int, 0x58) = frames + 1;
        assert(Read(url, image, 0, &key));
        assert(frame(71, 0) == sums[71]);
        assert(frame(132, 32) == sums[132]);
        assert(frame(131, 32) == sums[131]);
    }
    pthread_mutex_lock(&lock);
    stop = 1;
    pthread_cond_broadcast(&signal_frame);
    pthread_mutex_unlock(&lock);
    pthread_join(worker, NULL);
    size_t allocated = 0;
    for (int i = 0; i < N; i++)
        if (reader.buffers[i])
            allocated += reader.buffers[i]->buf[0]->size;
    assert(allocated && allocated <= CACHE_BYTES);
    printf("%dx%d: %d frames, %d slots, %.1f MiB allocated, seeks matched\n",
           w, h, frames, reader.slots, allocated / 1048576.);
    shut(&reader);
    free(GET(uint8_t *, 0x30));
}
