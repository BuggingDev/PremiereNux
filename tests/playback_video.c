// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the actual importer ABI and worker on synthetic clips without Premiere.
// CI uses FFmpeg's H.264 CPU decoder. Local GPU runs use the production decoder.
#define _GNU_SOURCE
#include <assert.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/adler32.h>
#include <libswscale/swscale.h>
#include <stdlib.h>
#include <string.h>

static const AVCodec *decoder(const char *name) {
    int hevc = !strcmp(name, "hevc_cuvid");
    assert(hevc || !strcmp(name, "h264_cuvid"));
    if (getenv("TEST_VAAPI"))
        return NULL;  // nod to the VAAPI hardware decoder path
    const char *gpu = getenv("TEST_NVDEC");
    return avcodec_find_decoder_by_name(gpu && !strcmp(gpu, "1") ? name : hevc ? "hevc" : "h264");
}
static int seeks;
static int count_seek(AVFormatContext *ctx, int stream, int64_t ts, int flags) {
    seeks++;
    return av_seek_frame(ctx, stream, ts, flags);
}
static int flushes;
static void count_flush(AVCodecContext *c) {
    flushes++;
    avcodec_flush_buffers(c);
}
#define av_seek_frame count_seek
#define avcodec_flush_buffers count_flush
#define avcodec_find_decoder_by_name decoder
#include "../playback/prnux-video.c"
#undef avcodec_find_decoder_by_name
#undef av_seek_frame
#undef avcodec_flush_buffers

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
        // Premiere is told that this channel is opaque.
        for (int x = 0; x < w; x++)
            assert(pixels[4 * x + 3] == 0xff);
        for (int j = 0; j < pad; j++)
            assert(pixels[4 * w + j] == 0xa5);
        pixels += stride;
    }
    return sum;
}

// The conversion must give libswscale's pixels for any frame size, layout and
// alignment. Beyond the video range libswscale's sums overflow: a full channel
// turns black there, and only there may the two differ.
static void compare(int w, int h, enum AVPixelFormat format, int misalign, int full) {
    AVFrame *src = av_frame_alloc(), *want = av_frame_alloc();
    assert(src && want);
    src->width = want->width = w;
    src->height = want->height = h;
    src->format = format;
    want->format = AV_PIX_FMT_BGRA;
    assert(av_frame_get_buffer(src, 64) >= 0 && av_frame_get_buffer(want, 64) >= 0);
    uint64_t seed = 88172645463325252;
    for (int p = 0; p < 3 && src->data[p]; p++)
        for (int i = 0; i < src->linesize[p] * (p ? h / 2 : h); i++) {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            src->data[p][i] = (seed >> 20) % (full ? 256 : p ? 241 : 236);
        }
    struct SwsContext *c = sws_getContext(w, h, format, w, h, AV_PIX_FMT_BGRA,
        SWS_BILINEAR | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT, NULL, NULL, NULL);
    const int *mat = sws_getCoefficients(SWS_CS_ITU709);
    assert(c && sws_setColorspaceDetails(c, mat, 0, mat, 1, 0, 65536, 65536) >= 0);
    assert(sws_scale(c, (const uint8_t *const *)src->data, src->linesize, 0, h, want->data, want->linesize) == h);
    int stride = 4 * w + 4 * misalign;
    uint8_t *got = aligned_alloc(64, FFALIGN((size_t)stride * h + 64, 64));
    assert(got && convert_rows(src, got + misalign, stride, 0, h / 3) == 0);
    assert(convert_rows(src, got + misalign, stride, h / 3, h) == 0);
    for (int y = 0; y < h; y++) {
        const uint8_t *a = want->data[0] + (ptrdiff_t)y * want->linesize[0];
        const uint8_t *b = got + misalign + (ptrdiff_t)(h - 1 - y) * stride;
        for (int x = 0; x < 4 * w; x++)
            assert(a[x] == b[x] || (full && a[x] == 0 && b[x] == 255));
    }
    free(got);
    sws_freeContext(c);
    av_frame_free(&src);
    av_frame_free(&want);
}

int main(int argc, char **argv) {
    compare(1920, 1080, AV_PIX_FMT_NV12, 0, 0);
    compare(1920, 1080, AV_PIX_FMT_YUV420P, 0, 1);
    compare(1366, 768, AV_PIX_FMT_NV12, 0, 1);
    compare(1278, 718, AV_PIX_FMT_YUV420P, 1, 0);
    compare(130, 128, AV_PIX_FMT_NV12, 4, 0);
    assert(argc == 4);
    int w = atoi(argv[1]), h = atoi(argv[2]), frames = atoi(argv[3]);
    assert(frames >= 6 && frames <= 256);
    assert(!supported_size(8194, 4320) && !supported_size(4320, 8194));
    assert(!supported_size(1919, 1080) && !supported_size(7680, 7680));
    Reader ring = {0};
    plan_cache(&ring, 1920, 1080);
    assert(ring.slots >= 100 && ring.slots <= N && ring.ahead >= 40 && ring.slots - ring.ahead > 60);
    plan_cache(&ring, 2160, 3840);
    assert(ring.slots >= 26 && ring.slots <= 30 && ring.ahead < ring.slots / 2);
    plan_cache(&ring, 7680, 4320);
    assert(ring.slots >= 12 && ring.slots <= 16 && ring.ahead >= 5);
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
    // A hint can arrive while the current caller waits on a seek.
    pthread_mutex_lock(&client);
    assert(Read(url, NULL, 0, image));
    pthread_mutex_unlock(&client);
    GET(int, 4) = w / 2;
    GET(int, 8) = h / 2;
    GET(int, 0x2c) = w * 4;
    // Aligned like Premiere's buffers: rows without padding are written in
    // place, whole vectors at a time, and so are rows with 32 bytes more.
    GET(uint8_t *, 0x30) = aligned_alloc(64, FFALIGN((size_t)(w * 4 + 32) * h, 64));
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
    // A new importer for the same stream can use the same reader, but it
    // only takes over async hints once a full-size request succeeds.
    AVCodecContext *original = reader.codec;
    assert(unchanged(&reader));
    GET(int, 4) = w / 2;
    assert(Read(url, image, 0, image) && Active(&key) && !Active(image));
    GET(int, 4) = w;
    assert(!Read(url, image, 0, image) && Active(image) && !Active(&key));
    assert(reader.codec == original && frame(frames - 1, 0) == sums[frames - 1]);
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
        // A forward jump can start again at a keyframe. The frames it left
        // out cannot turn into a held image. Check that range and the final
        // one-frame hold, then the frames behind a stop of playback.
        assert(frame(0, 0) == sums[0]);
        assert(frame(95, 0) == sums[95]);
        for (int i = 65; i <= 97; i++)
            assert(frame(i, 0) == sums[i]);
        assert(frame(frames, 0) == sums[frames - 1]);
        GET(int, 0x58) = frames + 1;
        assert(Read(url, image, 0, &key));
        assert(frame(71, 0) == sums[71]);
        assert(frame(132, 32) == sums[132]);
        assert(frame(131, 32) == sums[131]);
        if (reader.slots - reader.ahead > 60) {
            for (int i = 90; i <= 165; i++)
                assert(frame(i, 0) == sums[i]);
            int before = seeks;
            assert(frame(105, 0) == sums[105] && seeks == before);
        }
    }
    if (frames >= 170 && !reader.st->codecpar->video_delay) {
        // Steps back keep the decoder, and its older frames never show up.
        assert(frame(0, 0) == sums[0]);
        int before = flushes;
        const int back[] = {60, 0, 140, 25, 24, 130, 0, 1, 100, 3};
        for (unsigned i = 0; i < sizeof back / sizeof *back; i++)
            assert(frame(back[i], 0) == sums[back[i]]);
        assert(flushes == before);
    }
    if (getenv("TEST_OPT_OUT") || reader.vaapi || reader.st->codecpar->video_delay)
        assert(!reader.avcc && !reader.nvdec);
    if (getenv("TEST_CUT") && !reader.vaapi) {
        assert(reader.avcc);
        if (getenv("TEST_NVDEC") && !strcmp(getenv("TEST_NVDEC"), "1"))
            assert(reader.nvdec);
        AVFormatContext *candidate = NULL;
        struct stat source;
        const char *cut = "C:\\cut.MP4";
        assert(!open_input(cut, 0, &candidate, &source));
        AVStream *st = candidate->streams[0];
        assert(compatible(&reader, st));
        st->codecpar->extradata[reader.avcc_size - 1] ^= 1;
        assert(!compatible(&reader, st));
        st->codecpar->extradata[reader.avcc_size - 1] ^= 1;
        st->codecpar->color_range = AVCOL_RANGE_JPEG;
        assert(!compatible(&reader, st));
        avformat_close_input(&candidate);
        // An isolated request from another track cannot steal this reader.
        assert(frame(0, 0) == sums[0]);
        assert(Read(cut, image, 0, image) && Active(&key));
        for (int i = 1; i <= 6; i++)
            assert(frame(i, 0) == sums[i]);
        int before = flushes;
        url = cut;
        for (int i = 0; i <= 6; i++)
            assert(frame(i, 0) != sums[i]);
        assert(reader.codec == original && flushes == before + 1);
        url = "C:\\test.MP4";
        for (int i = 0; i <= 6; i++)
            assert(frame(i, 0) == sums[i]);
        assert(reader.codec == original && flushes == before + 2);
    }
    if (w == 642 && !getenv("TEST_GAP")) {
        // Change files after the multicam holdoff. Retain a reference so
        // allocator address reuse cannot masquerade as the same device.
        AVBufferRef *device = NULL;
        if (reader.hw_device && !reader.vaapi)
            device = av_buffer_ref(reader.hw_device);
        if (getenv("TEST_NVDEC") && !strcmp(getenv("TEST_NVDEC"), "1"))
            assert(device);
        assert(frame(0, 0) == sums[0]);
        av_usleep(360000);
        url = "C:\\other.MP4";
        assert(frame(0, 0) == sums[0]);
        if (device) {
            assert(reader.hw_device && reader.hw_device->data == device->data);
            av_buffer_unref(&device);
        }
        // A replacement at the same path must not keep the cached frames.
        assert(unchanged(&reader));
        assert(unlink(reader.fmt->url) == 0);
        assert(!unchanged(&reader));
    }
    pthread_mutex_lock(&lock);
    stop = 1;
    pthread_cond_broadcast(&signal_frame);
    pthread_mutex_unlock(&lock);
    pthread_join(worker, NULL);
    size_t allocated = 0;
    for (int i = 0; i < N; i++)
        for (int j = 0; reader.buffers[i] && j < 3; j++)
            if (reader.buffers[i]->buf[j])
                allocated += reader.buffers[i]->buf[j]->size;
    assert(allocated && allocated <= CACHE_BYTES * (FFMAX(w, h) > 4096 ? 2 : 1));
    printf("%dx%d: %d frames, %d slots, %.1f MiB allocated, seeks matched\n",
           w, h, frames, reader.slots, allocated / 1048576.);
    AVBufferRef *kept = NULL;
    if (reader.hw_device && !reader.vaapi)
        kept = av_buffer_ref(reader.hw_device);
    shut(&reader);
    if (kept) {
        // Idle shutdown releases the decoder and frames, but keeps the CUDA device.
        assert(cuda_device && cuda_device->data == kept->data);
        av_buffer_unref(&kept);
    }
    free(GET(uint8_t *, 0x30));
}
