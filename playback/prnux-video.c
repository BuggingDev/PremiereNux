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
#include <libavutil/buffer.h>
#include <libavutil/opt.h>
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
#define N 112
#define CACHE_BYTES (352U * 1024 * 1024)
#define MISS (-100000)
#define CONVERT_THREADS 4
typedef struct {
    AVFormatContext *fmt;
    AVCodecContext *codec;
    AVPacket *pkt;
    AVFrame *src, *view;
    struct SwsContext *sws;
    AVFrame *spare;
    AVStream *st;
    int width, height, idx, flush;
    enum AVPixelFormat layout;
    int slots, ahead, reverse, trace;
    int pos[N];
    unsigned head, requests, hits, misses, seeks;
    int64_t slowest_us;
    AVFrame *buffers[N];
    char url[PATH_MAX];
} Reader;
static Reader reader;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER, client = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t signal_frame = PTHREAD_COND_INITIALIZER;
// One bounded ring per process (at most 352 MiB of decoded 4:2:0 frames, held by
// reference). A frame becomes BGRA when Premiere asks for it, straight into the
// importer's buffer, so skipped frames cost no conversion and no frame is copied.
// client serializes requests, lock protects the indices and frame handoff.
// Active() never waits on an in-flight decoder or a file operation.
static _Atomic(uintptr_t) active;
int WIN Active(void *key) { return key && atomic_load(&active) == (uintptr_t)key; }
static int eof; // zero while decoding, otherwise the final held position
static int request = MISS, online = 0, failed = 0, stop = 0;
static pthread_t worker;
int WIN DllMain(void *mod, unsigned why, void *res) {
    (void)mod;
    (void)why;
    (void)res;
    return 1;
}

// Bound both axes before doing any stride or frame-size arithmetic.
static int supported_size(int w, int h) {
    return w >= 128 && h >= 128 && w <= 4096 && h <= 4096 &&
           (w <= 2160 || h <= 2160) && !(w & 1) && !(h & 1);
}
static void plan_cache(Reader *r, int w, int h) {
    // The decoder's buffers align rows and pad the bottom of both planes.
    unsigned bytes = FFALIGN(w, 64) * (FFALIGN(h, 32) + 32) * 3 / 2 + 4096;
    r->slots = FFMIN(N, CACHE_BYTES / bytes);
    // Stopping playback steps back over the frames that Premiere had
    // rendered ahead, about 60 at 1080p60. Keep more behind than ahead.
    r->ahead = r->slots * 3 / 7;
    r->width = w;
    r->height = h;
    for (int j = 0; j < r->slots; j++)
        r->pos[j] = MISS;
}
static int open_video(Reader *r, const char *name, int idx) {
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
        !supported_size(cp->width, cp->height) || cp->codec_id != AV_CODEC_ID_H264 ||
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
    r->view = av_frame_alloc();
    if (!r->pkt || !r->src || !r->view)
        return -1;
    plan_cache(r, cp->width, cp->height);
    for (int j = 0; j < r->slots; j++)
        if (!(r->buffers[j] = av_frame_alloc()))
            return -1;
    const char *trace = getenv("PRNUX_VIDEO_TRACE");
    r->trace = trace && !strcmp(trace, "1");
    r->idx = idx;
    fprintf(stderr, "PremiereNux: %s %dx%d BT.709 full-size playback (%d slots, %d ahead)\n",
            codec->name, r->width, r->height, r->slots, r->ahead);
    return 0;
}
static void shut(Reader *r) {
    for (int j = 0; j < N; j++)
        av_frame_free(&r->buffers[j]);
    av_frame_free(&r->src);
    av_frame_free(&r->view);
    av_frame_free(&r->spare);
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
        if (err == AVERROR_EOF)
            return AVERROR_EOF;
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
// The frame API lets libswscale split one BT.709 conversion across threads.
// The worker makes the context, so that its threads carry the worker's name
// and priority. Only the client that holds the reader converts with it.
static int prepare(Reader *r) {
    const int w = r->width, h = r->height;
    if (r->sws)
        return r->layout == r->src->format ? 0 : -1;
    r->layout = r->src->format;
    struct SwsContext *c = r->sws = sws_alloc_context();
    if (!c)
        return -1;
#if LIBSWSCALE_VERSION_MAJOR >= 9
    c->src_w = c->dst_w = w;
    c->src_h = c->dst_h = h;
    c->src_format = r->layout;
    c->dst_format = AV_PIX_FMT_BGRA;
    c->flags = SWS_BILINEAR | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT;
    c->threads = CONVERT_THREADS;
#else
    // FFmpeg 5 through 7 keep SwsContext opaque.
    if (av_opt_set_int(c, "srcw", w, 0) < 0 || av_opt_set_int(c, "dstw", w, 0) < 0 ||
        av_opt_set_int(c, "srch", h, 0) < 0 || av_opt_set_int(c, "dsth", h, 0) < 0 ||
        av_opt_set_int(c, "src_format", r->layout, 0) < 0 ||
        av_opt_set_int(c, "dst_format", AV_PIX_FMT_BGRA, 0) < 0 ||
        av_opt_set_int(c, "sws_flags", SWS_BILINEAR | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT, 0) < 0 ||
        av_opt_set_int(c, "threads", CONVERT_THREADS, 0) < 0)
        return -1;
#endif
    const int *mat = sws_getCoefficients(SWS_CS_ITU709);
    if (sws_init_context(c, NULL, NULL) < 0 ||
        sws_setColorspaceDetails(c, mat, 0, mat, 1, 0, 65536, 65536) < 0)
        return -1;
    return 0;
}
static void borrowed(void *opaque, uint8_t *data) {
    (void)opaque;
    (void)data;
}
// Premiere's rows run bottom-up, hence the negative stride. libswscale may
// write whole vectors past a row that does not end on one, so such widths
// and unaligned buffers go through a padded frame of the reader's own.
static int render(Reader *r, uint8_t *pixels, int stride) {
    const int w = r->width, h = r->height;
    int direct = !(w & 15) && !(stride & 63) && !((uintptr_t)pixels & 63);
    AVFrame *dst = direct ? av_frame_alloc() : r->spare;
    if (!dst && !(dst = r->spare = av_frame_alloc()))
        return -1;
    if (!dst->data[0]) {
        dst->width = w;
        dst->height = h;
        dst->format = AV_PIX_FMT_BGRA;
        dst->colorspace = AVCOL_SPC_RGB;
        dst->color_range = AVCOL_RANGE_JPEG;
        if (direct) {
            dst->data[0] = pixels;
            dst->linesize[0] = stride;
            dst->buf[0] = av_buffer_create(pixels, (size_t)stride * h, borrowed, NULL, 0);
        } else if (av_frame_get_buffer(dst, 64) < 0) {
            av_frame_free(&r->spare);
            return -1;
        }
        dst->data[0] += (size_t)(h - 1) * dst->linesize[0];
        dst->linesize[0] *= -1;
    }
    int err = dst->buf[0] ? sws_scale_frame(r->sws, dst, r->view) : -1;
    if (direct)
        av_frame_free(&dst);
    else if (err >= 0)
        for (int j = 0; j < h; j++)
            memcpy(pixels + (size_t)stride * j, dst->data[0] + (ptrdiff_t)(h - 1 - j) * dst->linesize[0], 4 * w);
    return err < 0 ? -1 : 0;
}
// A VFR gap holds the previous image until the next timestamp. Never
// guess that the producer is done just because the next slot is still empty.
static int find(Reader *r, int pos, int end) {
    int best = MISS, index = -1, hi = 0;
    for (int i = 0; i < r->slots; i++) {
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
// Move a decoded frame into the oldest slot. A client that still converts
// the previous one holds its own reference.
static int keep(Reader *r, AVFrame *frame, int pos) {
    int i = r->head % r->slots;
    if (prepare(r) < 0)
        return -1;
    r->head++;
    av_frame_unref(r->buffers[i]);
    av_frame_move_ref(r->buffers[i], frame);
    r->pos[i] = pos;
    return 0;
}
// A keyframe between the decoder and a request ahead of it saves decoding the
// frames before it, and without reordered frames it needs no decoder flush.
// The margin covers the frames that the decoder already has.
static int keyframe_ahead(Reader *r, int last, int pos) {
    if (last == MISS || pos <= last + 16 || r->reverse || r->flush || r->st->codecpar->video_delay)
        return 0;
    int64_t start = r->st->start_time == AV_NOPTS_VALUE ? 0 : r->st->start_time;
    AVRational frame = av_inv_q(r->st->avg_frame_rate);
    const AVIndexEntry *entry = avformat_index_get_entry_from_timestamp(
        r->st, av_rescale_q(pos, frame, r->st->time_base) + start, AVSEEK_FLAG_BACKWARD);
    return entry && av_rescale_q(entry->timestamp - start, r->st->time_base, frame) > last + 16;
}
static void *prefetch(void *arg) {
    Reader *r = arg;
    pthread_setname_np(pthread_self(), "prnux-video");
    const char *hints = getenv("PRNUX_THREAD_HINTS");
    if (!hints || strcmp(hints, "0"))
        setpriority(PRIO_PROCESS, 0, -10);
    int last = MISS, seeking = 0, first = 0, stale = MISS;
    AVFrame *before = av_frame_alloc();
    int before_pos = MISS;
    if (!before) {
        pthread_mutex_lock(&lock);
        goto done;
    }
    pthread_mutex_lock(&lock);
    while (!stop) {
        int pos = request;
        int ahead = r->reverse ? 2 : r->ahead;
        if (pos == MISS || (eof && pos > eof) ||
            (find(r, pos, eof) >= 0 && (eof || last >= pos + ahead))) {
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
        // Without reordered frames, a seek needs no decoder flush. A flush
        // makes FFmpeg destroy the NVDEC session, and a GPU without free
        // memory may refuse the next one.
        int smooth = last != MISS && !r->flush && !r->st->codecpar->video_delay;
        int skip = !seeking && keyframe_ahead(r, last, pos);
        if (!seeking && !(last == MISS && pos == 0) &&
            (skip || (pos > last + 120 && !smooth) || (pos < last && find(r, pos, eof) < 0))) {
            // Consecutive backwards reads would otherwise seek and flush
            // for every single frame once they pass the oldest cached slot.
            first = r->reverse ? FFMAX(0, pos - FFMIN(48, r->slots / 2)) : pos;
            r->seeks++;
            if (r->trace && last != MISS)
                fprintf(stderr, "prdecode: seek from=%d to=%d head=%u\n", last, pos, r->head);
            av_frame_unref(before);
            before_pos = MISS;
            for (int i = 0; i < r->slots; i++)
                r->pos[i] = MISS;
            pthread_mutex_unlock(&lock);
            int64_t pts = av_rescale_q(first, av_inv_q(r->st->avg_frame_rate), r->st->time_base);
            if (r->st->start_time != AV_NOPTS_VALUE)
                pts += r->st->start_time;
            int err = av_seek_frame(r->fmt, r->idx, pts, AVSEEK_FLAG_BACKWARD);
            // The decoder still hands out frames from before a step back.
            stale = smooth && pos < last ? last : MISS;
            if (!smooth)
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
        // A jump can end just beyond the final frame. Publish the actual
        // last image for the one-frame hold and allow a later seek back.
        if (p == AVERROR_EOF && r->flush && seeking && before_pos != MISS) {
            av_frame_unref(r->src);
            av_frame_move_ref(r->src, before);
            p = before_pos;
            eof = p + 1;
            seeking = 0;
        }
        if (p < 0) {
            if (p == AVERROR_EOF && r->flush && last >= 0) {
                // One final held frame is valid. A request beyond it must
                // fall back without invalidating the decoder for later seeks.
                eof = last + 1;
                pthread_cond_broadcast(&signal_frame);
                continue;
            }
            break;
        }
        if (stale != MISS && p > stale) {
            av_frame_unref(r->src);
            continue;
        }
        stale = MISS;
        if (seeking && p < first) {
            av_frame_unref(before);
            av_frame_move_ref(before, r->src);
            before_pos = p;
            continue;
        }
        if (seeking && p > pos) {
            if (before_pos == MISS)
                break;
            if (keep(r, before, before_pos) < 0)
                break;
        }
        if (seeking)
            av_frame_unref(before);
        seeking = 0;
        int prev = last;
        last = p;
        if (p == prev && find(r, p, 0) >= 0)
            continue;
        if (keep(r, r->src, p) < 0)
            break;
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
    int pos = 0, w = 0, h = 0, stride = 0;
    uint8_t *dst = NULL;
    if (image) {
        pos = GET(int, 0x58);
        w = GET(int, 4);
        h = GET(int, 8);
        stride = GET(int, 0x2c);
        dst = GET(uint8_t *, 0x30);
        if (!dst || pos < 0 || pos > INT_MAX - 1024 || !supported_size(w, h) ||
            stride < w * 4 || stride > 65536)
            return 1;
    }
    Reader *r = &reader;
    pthread_mutex_lock(&client);
    int ok = 0;
    static uintptr_t last_key;
    static char rejected[PATH_MAX];
    static int rejected_idx;
    static int64_t last_use, retry_at;
    int64_t now = av_gettime_relative();
    if (!image && online)
        goto out;
    if (!online || last_key != (uintptr_t)key || strcmp(url, r->url) || idx != r->idx) {
        // Let the stock path handle other tracks in a multicam edit. Do not
        // tear down a working decoder for each layer or each scaled thumbnail.
        if ((now < retry_at && idx == rejected_idx && !strcmp(url, rejected)) ||
            (online && now - last_use < 350000))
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
        if (open_video(r, url, idx) < 0) {
            rejected_idx = idx;
            retry_at = now + 30000000;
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
    if (image && (w != r->width || h != r->height))
        goto out;
    last_use = now;
    pthread_mutex_lock(&lock);
    if (failed) {
        pthread_mutex_unlock(&lock);
        pthread_join(worker, NULL);
        rejected_idx = idx;
        retry_at = now + 1000000;
        snprintf(rejected, sizeof rejected, "%s", url);
        shut(r);
        online = 0;
        goto out;
    }
    if (pos != request)
        r->reverse = pos < request && request - pos <= 4;
    request = pos;
    pthread_cond_broadcast(&signal_frame);
    if (!image) {
        pthread_mutex_unlock(&lock);
        goto out;
    }
    int i;
    if (r->trace && find(r, pos, eof) >= 0)
        r->hits++;
    struct timespec limit;
    clock_gettime(CLOCK_REALTIME, &limit);
    limit.tv_sec += 2;
    while ((i = find(r, pos, eof)) < 0 && !failed && !(eof && pos > eof))
        if (pthread_cond_timedwait(&signal_frame, &lock, &limit))
            break;
    if (i >= 0 && av_frame_ref(r->view, r->buffers[i]) >= 0) {
        pthread_mutex_unlock(&lock);
        ok = render(r, dst, stride) >= 0;
        av_frame_unref(r->view);
        pthread_mutex_lock(&lock);
    }
    atomic_store(&active, ok && !failed ? (uintptr_t)key : 0);
    if (r->trace) {
        int64_t elapsed = av_gettime_relative() - now;
        r->slowest_us = FFMAX(elapsed, r->slowest_us);
        r->requests++;
        r->misses += !ok;
        if (r->requests == 1 || r->requests % 120 == 0 || !ok)
            fprintf(stderr, "prdecode: pos=%d head=%u ok=%d requests=%u hits=%u fallbacks=%u "
                    "seeks=%u max_us=%lld\n", pos, r->head, ok, r->requests, r->hits, r->misses,
                    r->seeks, (long long)r->slowest_us);
    }
    pthread_mutex_unlock(&lock);
out:
    pthread_mutex_unlock(&client);
    return !ok;
}
