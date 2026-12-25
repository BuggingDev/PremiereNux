// SPDX-License-Identifier: GPL-3.0-or-later
// PremiereNux full-size H.264 playback for the pinned NukeAV 5.1.4 ABI.
// The Winelib entry points receive borrowed pointers valid for this call.
// Only the native worker operates on the new, read-only FFmpeg context.
// A miss delegates the original request to NukeAV, including all audio.
#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/time.h>
#include <libswscale/swscale.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>

#define WIN __attribute__((ms_abi))
#define N 56
#define AHEAD 32
#define MISS (-100000)
typedef struct {
    AVFormatContext *fmt;
    AVCodecContext *codec;
    AVPacket *pkt;
    AVFrame *src;
    struct SwsContext *sws;
    AVStream *st;
    int width, height, idx, flush;
    enum AVPixelFormat layout;
    int pos[N];
    unsigned head;
    AVFrame *buffers[N];
    char url[PATH_MAX];
} Reader;
static Reader reader;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER, client = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t signal_frame = PTHREAD_COND_INITIALIZER;
// One bounded ring per process (at most 444 MiB of BGRA at 1080p).
// client serializes requests, lock protects the indices and frame handoff.
// Active() never waits on an in-flight decoder or a file operation.
static _Atomic(uintptr_t) active;
int WIN Active(void *key) { return key && atomic_load(&active) == (uintptr_t)key; }
static int eof;
static int request = MISS, online = 0, failed = 0, stop = 0;
static pthread_t worker;
int WIN DllMain(void *mod, unsigned why, void *res) {
    (void)mod;
    (void)why;
    (void)res;
    return 1;
}

static int open_video(Reader *r, const char *name, int idx, int w, int h) {
    char path[PATH_MAX];
    const char *prefix = getenv("WINEPREFIX");
    if (!prefix || *prefix != '/' || !name || strlen(name) >= PATH_MAX)
        return -1;
    strcpy(r->url, name);
    if (!strncmp(name, "\\\\?\\", 4))
        name += 4;
    if (!isalpha((unsigned char)name[0]) || name[1] != ':' || name[2] != '\\')
        return -1;
    if (snprintf(path, sizeof path, "%s/dosdevices/%c:%s", prefix, tolower(name[0]), name + 2) >=
        (int)sizeof path)
        return -1;
    for (char *p = path; *p; p++)
        if (*p == '\\')
            *p = '/';
    struct stat sb;
    if (stat(path, &sb) || !S_ISREG(sb.st_mode))
        return -1;
    const AVInputFormat *mov = av_find_input_format("mov");
    if (!mov || avformat_open_input(&r->fmt, path, mov, NULL) < 0 ||
        avformat_find_stream_info(r->fmt, NULL) < 0 || (unsigned)idx >= r->fmt->nb_streams)
        return -1;
    r->st = r->fmt->streams[idx];
    AVCodecParameters *cp = r->st->codecpar;
    if ((cp->field_order != AV_FIELD_PROGRESSIVE && cp->field_order != AV_FIELD_UNKNOWN) ||
        cp->width != w || cp->height != h || cp->codec_id != AV_CODEC_ID_H264 ||
        cp->format != AV_PIX_FMT_YUV420P || cp->color_space != AVCOL_SPC_BT709 ||
        cp->color_range != AVCOL_RANGE_MPEG || r->st->avg_frame_rate.num <= 0 ||
        r->st->avg_frame_rate.den <= 0)
        return -1;
    const AVCodec *codec = avcodec_find_decoder_by_name("h264_cuvid");
    if (!codec)
        return -1;
    r->codec = avcodec_alloc_context3(codec);
    if (!r->codec || avcodec_parameters_to_context(r->codec, cp) < 0)
        return -1;
    r->codec->pkt_timebase = r->st->time_base;
    r->codec->thread_count = 4;
    if (avcodec_open2(r->codec, codec, NULL) < 0)
        return -1;
    r->pkt = av_packet_alloc();
    r->src = av_frame_alloc();
    if (!r->pkt || !r->src)
        return -1;
    r->width = w;
    r->height = h;
    r->idx = idx;
    for (int j = 0; j < N; j++)
        r->pos[j] = MISS;
    fprintf(stderr, "PremiereNux: %s %dx%d BT.709 full-size playback\n", codec->name, w, h);
    return 0;
}
static void shut(Reader *r) {
    for (int j = 0; j < N; j++)
        av_frame_free(&r->buffers[j]);
    av_frame_free(&r->src);
    av_packet_free(&r->pkt);
    sws_freeContext(r->sws);
    avcodec_free_context(&r->codec);
    avformat_close_input(&r->fmt);
    memset(r, 0, sizeof *r);
}
static int next(Reader *r) {
    for (;;) {
        int err = avcodec_receive_frame(r->codec, r->src);
        if (!err)
            break;
        if (err != AVERROR(EAGAIN) || r->flush)
            return -1;
        for (;;) {
            err = av_read_frame(r->fmt, r->pkt);
            if (err == AVERROR_EOF) {
                r->flush = 1;
                err = avcodec_send_packet(r->codec, NULL);
                break;
            }
            if (err < 0)
                return -1;
            if (r->pkt->stream_index == r->idx) {
                err = avcodec_send_packet(r->codec, r->pkt);
                av_packet_unref(r->pkt);
                break;
            }
            av_packet_unref(r->pkt);
        }
        if (err < 0)
            return -1;
    }
    AVFrame *f = r->src;
    int64_t pts = f->best_effort_timestamp;
    if (pts == AV_NOPTS_VALUE)
        pts = f->pts;
    if (pts == AV_NOPTS_VALUE || f->width != r->width || f->height != r->height ||
        (f->format != AV_PIX_FMT_NV12 && f->format != AV_PIX_FMT_YUV420P))
        return -1;
    int64_t pos = av_rescale_q(pts - (r->st->start_time == AV_NOPTS_VALUE ? 0 : r->st->start_time),
                               r->st->time_base, av_inv_q(r->st->avg_frame_rate));
    if (pos < 0 || pos > INT_MAX - 1024)
        return -1;
    return (int)pos;
}
static int convert(Reader *r, int i) {
    const int w = r->width, h = r->height;
    // The frame API lets libswscale split the same BT.709 conversion across
    // three workers. Each slot owns its backing memory and uses a negative
    // stride so the output is already in the bottom-up order Premiere needs.
    AVFrame *dst = r->buffers[i];
    if (!dst) {
        dst = r->buffers[i] = av_frame_alloc();
        if (!dst)
            return -1;
        dst->width = w;
        dst->height = h;
        dst->format = AV_PIX_FMT_BGRA;
        dst->colorspace = AVCOL_SPC_RGB;
        dst->color_range = AVCOL_RANGE_JPEG;
        if (av_frame_get_buffer(dst, 64) < 0 || dst->linesize[0] != w * 4)
            return -1;
        dst->data[0] += (size_t)(h - 1) * dst->linesize[0];
        dst->linesize[0] *= -1;
    }
    if (r->sws && r->layout != r->src->format)
        return -1;
    if (!r->sws) {
        r->layout = r->src->format;
        struct SwsContext *c = r->sws = sws_alloc_context();
        if (!c)
            return -1;
        c->src_w = c->dst_w = w;
        c->src_h = c->dst_h = h;
        c->src_format = r->layout;
        c->dst_format = AV_PIX_FMT_BGRA;
        c->flags = SWS_BILINEAR | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT;
        c->threads = 3;
        const int *mat = sws_getCoefficients(SWS_CS_ITU709);
        if (sws_init_context(c, NULL, NULL) < 0 ||
            sws_setColorspaceDetails(c, mat, 0, mat, 1, 0, 65536, 65536) < 0)
            return -1;
    }
    return sws_scale_frame(r->sws, dst, r->src) < 0 ? -1 : 0;
}
// A VFR gap holds the previous image until the next timestamp. Never
// guess that the producer is done just because the next slot is still empty.
static int find(Reader *r, int pos, int end) {
    int best = MISS, index = -1, hi = 0;
    for (int i = 0; i < N; i++) {
        int p = r->pos[i];
        if (p == pos)
            return i;
        if (p > pos)
            hi = 1;
        if (p < pos && p > best) {
            best = p;
            index = i;
        }
    }
    return hi || (end && best >= pos - 1) ? index : -1;
}
static void *prefetch(void *arg) {
    Reader *r = arg;
    pthread_setname_np(pthread_self(), "prnux-video");
    const char *hints = getenv("PRNUX_THREAD_HINTS");
    if (!hints || strcmp(hints, "0"))
        setpriority(PRIO_PROCESS, 0, -10);
    int last = MISS, seeking = 0;
    AVFrame *before = av_frame_alloc();
    int before_pos = MISS;
    if (!before) {
        pthread_mutex_lock(&lock);
        goto done;
    }
    pthread_mutex_lock(&lock);
    while (!stop) {
        int pos = request;
        if (pos == MISS || (find(r, pos, eof) >= 0 && (eof || last >= pos + AHEAD))) {
            struct timespec until;
            clock_gettime(CLOCK_REALTIME, &until);
            until.tv_sec += 15;
            if (pthread_cond_timedwait(&signal_frame, &lock, &until) == ETIMEDOUT &&
                pthread_mutex_trylock(&client) == 0) {
                // Free GPU and host buffers while Premiere sits idle.
                atomic_store(&active, 0);
                pthread_mutex_unlock(&lock);
                av_frame_free(&before);
                shut(r);
                pthread_detach(pthread_self());
                online = 0;
                pthread_mutex_unlock(&client);
                return NULL;
            }
            continue;
        }
        if (!seeking && (pos > last + 120 || (pos < last && find(r, pos, eof) < 0))) {
            if (getenv("PRNUX_VIDEO_TRACE") && last != MISS)
                fprintf(stderr, "prdecode: seek from=%d to=%d head=%u\n", last, pos, r->head);
            av_frame_unref(before);
            before_pos = MISS;
            for (int i = 0; i < N; i++)
                r->pos[i] = MISS;
            pthread_mutex_unlock(&lock);
            int64_t pts = av_rescale_q(pos, av_inv_q(r->st->avg_frame_rate), r->st->time_base);
            if (r->st->start_time != AV_NOPTS_VALUE)
                pts += r->st->start_time;
            int err = av_seek_frame(r->fmt, r->idx, pts, AVSEEK_FLAG_BACKWARD);
            avcodec_flush_buffers(r->codec);
            r->flush = 0;
            pthread_mutex_lock(&lock);
            if (err < 0)
                break;
            last = MISS;
            eof = 0;
            seeking = 1;
        }
        pthread_mutex_unlock(&lock);
        int p = next(r);
        pthread_mutex_lock(&lock);
        if (p < 0) {
            if (r->flush && pos <= last + 1 && find(r, pos, 1) >= 0) {
                eof = 1;
                pthread_cond_broadcast(&signal_frame);
                continue;
            }
            break;
        }
        if (seeking && p < pos) {
            av_frame_unref(before);
            av_frame_move_ref(before, r->src);
            before_pos = p;
            continue;
        }
        if (seeking && p > pos) {
            if (before_pos == MISS)
                break;
            int j = r->head++ % N;
            r->pos[j] = MISS;
            pthread_mutex_unlock(&lock);
            AVFrame *next_frame = r->src;
            r->src = before;
            int err = convert(r, j);
            r->src = next_frame;
            pthread_mutex_lock(&lock);
            if (err < 0)
                break;
            r->pos[j] = before_pos;
        }
        if (seeking)
            av_frame_unref(before);
        seeking = 0;
        int prev = last;
        last = p;
        if (p == prev && find(r, p, 0) >= 0)
            continue;
        int i = r->head++ % N;
        r->pos[i] = MISS;
        pthread_mutex_unlock(&lock);
        int err = convert(r, i);
        pthread_mutex_lock(&lock);
        if (err < 0)
            break;
        r->pos[i] = p;
        pthread_cond_broadcast(&signal_frame);
    }
    av_frame_free(&before);
done:
    atomic_store(&active, 0);
    failed = 1;
    pthread_cond_broadcast(&signal_frame);
    pthread_mutex_unlock(&lock);
    return NULL;
}
#define GET(T, off) (*(T *)((uint8_t *)image + (off)))
int WIN Read(const char *url, void *image, int idx, void *key) {
    const char *off = getenv("PRNUX_NVDEC");
    if ((off && !strcmp(off, "0")) || !url || !key)
        return 1;
    const char *ext = strrchr(url, '.');
    if (!ext || strcasecmp(ext, ".mp4"))
        return 1;
    // A null image is a file-open hint. Prime a single reader before the
    // first playback deadline even when Premiere already has a poster frame.
    int pos = 0, w = 1920, h = 1080, stride = 0;
    uint8_t *dst = NULL;
    if (image) {
        pos = GET(int, 0x58);
        w = GET(int, 4);
        h = GET(int, 8);
        stride = GET(int, 0x2c);
        dst = GET(uint8_t *, 0x30);
        if (!dst || pos < 0 || pos > INT_MAX - 1024 || w != 1920 || h != 1080 ||
            stride < w * 4 || stride > 65536)
            return 1;
    }
    Reader *r = &reader;
    pthread_mutex_lock(&client);
    int ok = 0;
    static uintptr_t last_key;
    static char rejected[PATH_MAX];
    static int64_t last_use;
    int64_t now = av_gettime_relative();
    if (!image && online)
        goto out;
    if (!online || last_key != (uintptr_t)key || strcmp(url, r->url) || idx != r->idx) {
        // Let the stock path handle other tracks in a multicam edit. Do not
        // tear down a working decoder for each layer or each scaled thumbnail.
        if (!strcmp(url, rejected) || (online && now - last_use < 350000))
            goto out;
        atomic_store(&active, 0);
        if (online) {
            pthread_mutex_lock(&lock);
            stop = 1;
            pthread_cond_broadcast(&signal_frame);
            pthread_mutex_unlock(&lock);
            pthread_join(worker, NULL);
            shut(r);
            online = 0;
        }
        if (open_video(r, url, idx, w, h) < 0) {
            snprintf(rejected, sizeof rejected, "%s", url);
            shut(r);
            goto out;
        }
        stop = failed = eof = 0;
        request = MISS;
        last_key = (uintptr_t)key;
        if (pthread_create(&worker, NULL, prefetch, r)) {
            shut(r);
            goto out;
        }
        online = 1;
    }
    if (w != r->width || h != r->height)
        goto out;
    last_use = now;
    pthread_mutex_lock(&lock);
    if (failed) {
        pthread_mutex_unlock(&lock);
        pthread_join(worker, NULL);
        snprintf(rejected, sizeof rejected, "%s", url);
        shut(r);
        online = 0;
        goto out;
    }
    request = pos;
    pthread_cond_broadcast(&signal_frame);
    if (!image) {
        pthread_mutex_unlock(&lock);
        goto out;
    }
    int i;
    struct timespec limit;
    clock_gettime(CLOCK_REALTIME, &limit);
    limit.tv_sec += 2;
    while ((i = find(r, pos, eof)) < 0 && !failed)
        if (pthread_cond_timedwait(&signal_frame, &lock, &limit))
            break;
    if (i >= 0) {
        const AVFrame *out = r->buffers[i];
        const uint8_t *pixels = out->data[0] + (h - 1) * out->linesize[0];
        if (stride == 4 * w)
            memcpy(dst, pixels, (size_t)stride * h);
        else
            for (int j = 0; j < h; j++)
                memcpy(dst + stride * j, pixels + 4 * w * j, 4 * w);
        ok = 1;
    }
    atomic_store(&active, ok ? (uintptr_t)key : 0);
    if (getenv("PRNUX_VIDEO_TRACE") && (pos % 120 == 0 || !ok))
        fprintf(stderr, "prdecode: pos=%d head=%u ok=%d\n", pos, r->head, ok);
    pthread_mutex_unlock(&lock);
out:
    pthread_mutex_unlock(&client);
    return !ok;
}
