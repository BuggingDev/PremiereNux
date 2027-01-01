// SPDX-License-Identifier: GPL-3.0-or-later
// PremiereNux full-size H.264 and HEVC playback for the pinned NukeAV 5.1.4 ABI.
// The Winelib entry points receive borrowed pointers valid for this call.
// Only the native worker operates on the new, read-only FFmpeg context.
// A miss delegates the original request to NukeAV, including all audio.
#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
#include <errno.h>
#include <immintrin.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/buffer.h>
#include <libavutil/hwcontext.h>
#include <libavutil/mem.h>
#include <libavutil/time.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#define WIN __attribute__((ms_abi))
#define N 112
#define CACHE_BYTES (352U * 1024 * 1024)
#define MISS (-100000)
#define CONVERT_THREADS 4
typedef struct {
    AVFormatContext *fmt;
    AVCodecContext *codec;
    AVPacket *pkt;
    AVFrame *src, *view, *sw;
    AVStream *st;
    int width, height, idx, flush;
    int slots, ahead, reverse, trace;
    int pos[N];
    unsigned head, requests, hits, misses, seeks;
    int64_t slowest_us;
    AVFrame *buffers[N];
    char url[PATH_MAX];
    struct stat source;
    AVBufferPool *pool;
    size_t pool_size;
    AVBufferRef *hw_device;
    int vaapi, nvdec, forward;
    // Immutable while the worker owns the demuxer. Do not inspect a live
    // AVStream from the thread deciding whether a cut is compatible.
    uint8_t *avcc;
    int avcc_size;
    AVRational time_base, rate;
} Reader;
static Reader reader;
// Reopening the CUDA device creates a new CUDA context (90 to 210 ms). Keep it
// for the life of the process; idle shutdown releases only frames and codec.
static AVBufferRef *cuda_device;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER, client = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t signal_frame = PTHREAD_COND_INITIALIZER;
// One bounded ring per process (at most 352 MiB of decoded 4:2:0 frames, or
// 704 MiB beyond 4K, held by reference). A frame becomes BGRA when Premiere asks for it, straight into the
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
    return w >= 128 && h >= 128 && w <= 8192 && h <= 8192 &&
           (w <= 4320 || h <= 4320) && !(w & 1) && !(h & 1);
}
static void plan_cache(Reader *r, int w, int h) {
    // The decoder's buffers align rows and pad the bottom of both planes.
    unsigned bytes = FFALIGN(w, 64) * (FFALIGN(h, 32) + 32) * 3 / 2 + 4096;
    // Larger frames than 4K get twice the memory, or too few would fit.
    r->slots = FFMIN(N, CACHE_BYTES * (FFMAX(w, h) > 4096 ? 2 : 1) / bytes);
    // Stopping playback steps back over the frames that Premiere had
    // rendered ahead, about 60 at 1080p60. Keep more behind than ahead.
    r->ahead = r->slots * 3 / 7;
    r->width = w;
    r->height = h;
    for (int j = 0; j < r->slots; j++)
        r->pos[j] = MISS;
}
// NVDEC frames land in pinned host memory, so the GPU writes them itself.
// Into plain memory the driver copies each frame with the CPU. Memory that
// cannot be pinned still works, only slower.
static struct {
    int (*current)(void **), (*push)(void *), (*pop)(void **), (*pin)(void *, size_t, unsigned), (*unpin)(void *);
    int state;
} cuda;
static void pin_free(void *opaque, uint8_t *data) {
    void *was;
    if (opaque && !cuda.push(opaque)) {
        cuda.unpin(data);
        cuda.pop(&was);
    }
    free(data);
}
static AVBufferRef *pin_alloc(void *opaque, size_t size) {
    (void)opaque;
    size = FFALIGN(size, 4096);
    uint8_t *data = aligned_alloc(4096, size);
    void *ctx = NULL;
    if (!data)
        return NULL;
    if (cuda.state < 0 || cuda.current(&ctx) || !ctx || cuda.pin(data, size, 0))
        ctx = NULL;
    AVBufferRef *buf = av_buffer_create(data, size, pin_free, ctx, 0);
    if (!buf)
        pin_free(ctx, data);
    return buf;
}
static int pinned_buffer(AVCodecContext *c, AVFrame *f, int flags) {
    Reader *r = c->opaque;
    if (f->format != AV_PIX_FMT_NV12)
        return avcodec_default_get_buffer2(c, f, flags);
    int pitch = FFALIGN(f->width, 64), rows = FFALIGN(f->height, 32);
    size_t size = (size_t)pitch * rows * 3 / 2 + 64;
    if (!cuda.state) {
        void *lib = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
        cuda.state = -1;
        if (lib && (*(void **)&cuda.current = dlsym(lib, "cuCtxGetCurrent")) &&
            (*(void **)&cuda.push = dlsym(lib, "cuCtxPushCurrent_v2")) &&
            (*(void **)&cuda.pop = dlsym(lib, "cuCtxPopCurrent_v2")) &&
            (*(void **)&cuda.pin = dlsym(lib, "cuMemHostRegister_v2")) &&
            (*(void **)&cuda.unpin = dlsym(lib, "cuMemHostUnregister")))
            cuda.state = 1;
    }
    if (r->pool_size != size) {
        av_buffer_pool_uninit(&r->pool);
        r->pool = av_buffer_pool_init2(size, NULL, pin_alloc, NULL);
        r->pool_size = size;
    }
    if (!r->pool || !(f->buf[0] = av_buffer_pool_get(r->pool)))
        return AVERROR(ENOMEM);
    f->data[0] = f->buf[0]->data;
    f->data[1] = f->data[0] + (size_t)pitch * rows;
    f->linesize[0] = f->linesize[1] = pitch;
    f->extended_data = f->data;
    return 0;
}
// VAAPI (AMD and Intel GPUs): FFmpeg transfers each decoded surface to an
// NV12 frame in host memory, then the same cached 4:2:0 path converts it.
static enum AVPixelFormat vaapi_format(AVCodecContext *c, const enum AVPixelFormat *fmts) {
    (void)c;
    for (const enum AVPixelFormat *p = fmts; *p != AV_PIX_FMT_NONE; p++)
        if (*p == AV_PIX_FMT_VAAPI)
            return AV_PIX_FMT_VAAPI;
    return fmts[0];
}
static int open_vaapi(Reader *r, AVCodecParameters *cp) {
    const AVCodec *codec = avcodec_find_decoder(cp->codec_id);
    if (!codec)
        return -1;
    AVBufferRef *device = NULL;
    const char *name = getenv("PRNUX_VAAPI_DEVICE");
    if (name && !*name)
        name = NULL;
    if (av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VAAPI, name, NULL, 0) < 0) {
        if (name)
            return -1;
        char node[32];
        for (int i = 128; i < 140 && !device; i++) {
            snprintf(node, sizeof node, "/dev/dri/renderD%d", i);
            if (access(node, R_OK | W_OK))
                continue;
            av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VAAPI, node, NULL, 0);
        }
        if (!device)
            return -1;
    }
    AVCodecContext *c = avcodec_alloc_context3(codec);
    if (!c || avcodec_parameters_to_context(c, cp) < 0) {
        avcodec_free_context(&c);
        av_buffer_unref(&device);
        return -1;
    }
    c->pkt_timebase = r->st->time_base;
    c->thread_count = 1;
    c->opaque = r;
    c->get_format = vaapi_format;
    c->hw_device_ctx = av_buffer_ref(device);
    if (!c->hw_device_ctx || avcodec_open2(c, codec, NULL) < 0) {
        avcodec_free_context(&c);
        av_buffer_unref(&device);
        return -1;
    }
    r->codec = c;
    r->hw_device = device;
    r->vaapi = 1;
    return 0;
}
// With an explicit CUDA device FFmpeg can select GPU-only output. Keep
// decoded pixels in the host buffers used by the BGRA converter.
static enum AVPixelFormat cuvid_format(AVCodecContext *c, const enum AVPixelFormat *fmts) {
    (void)c;
    for (; *fmts != AV_PIX_FMT_NONE; fmts++)
        if (*fmts == AV_PIX_FMT_NV12)
            return *fmts;
    return AV_PIX_FMT_NONE;
}
// A cut or a duplicate clip can bring another importer context for the same
// stream. Recheck the file on a context change so a relink or replacement
// cannot inherit the old frames. Normal sequential reads need no stat.
static int unchanged(const Reader *r) {
    const struct stat *a = &r->source;
    struct stat b;
    return !stat(r->fmt->url, &b) && a->st_dev == b.st_dev && a->st_ino == b.st_ino &&
           a->st_size == b.st_size && a->st_mtim.tv_sec == b.st_mtim.tv_sec &&
           a->st_mtim.tv_nsec == b.st_mtim.tv_nsec && a->st_ctim.tv_sec == b.st_ctim.tv_sec &&
           a->st_ctim.tv_nsec == b.st_ctim.tv_nsec;
}
static int open_input(const char *name, int idx, AVFormatContext **fmt, struct stat *source) {
    char path[PATH_MAX];
    const char *prefix = getenv("WINEPREFIX");
    if (!prefix || *prefix != '/' || !name || strlen(name) >= PATH_MAX)
        return -1;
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
    if (stat(path, source) || !S_ISREG(source->st_mode))
        return -1;
    if (!__builtin_cpu_supports("avx2"))
        return -1;
    const AVInputFormat *mov = av_find_input_format("mov");
    if (!mov || avformat_open_input(fmt, path, mov, NULL) < 0)
        return -1;
    if ((unsigned)idx >= (*fmt)->nb_streams) {
        avformat_close_input(fmt);
        return -1;
    }
    return 0;
}
// FFmpeg's H.264 decoder can flush its references without destroying the
// NVDEC session. Limit reuse to progressive AVC with no reordered pictures.
static int simple_avc(const AVStream *st) {
    const AVCodecParameters *cp = st->codecpar;
    return cp->codec_type == AVMEDIA_TYPE_VIDEO && cp->codec_id == AV_CODEC_ID_H264 &&
           cp->codec_tag == MKTAG('a', 'v', 'c', '1') &&
           cp->extradata && cp->extradata_size >= 7 && cp->extradata_size <= 65536 &&
           cp->extradata[0] == 1 && !cp->video_delay &&
           (cp->format == AV_PIX_FMT_NONE || cp->format == AV_PIX_FMT_YUV420P) &&
           (cp->field_order == AV_FIELD_PROGRESSIVE || cp->field_order == AV_FIELD_UNKNOWN) &&
           (cp->color_range == AVCOL_RANGE_UNSPECIFIED || cp->color_range == AVCOL_RANGE_MPEG) &&
           (cp->color_space == AVCOL_SPC_UNSPECIFIED || cp->color_space == AVCOL_SPC_BT709) &&
           st->start_time == 0 && st->nb_frames > 0 && st->avg_frame_rate.num > 0 && st->avg_frame_rate.den > 0;
}
static enum AVPixelFormat cuda_format(AVCodecContext *c, const enum AVPixelFormat *fmts) {
    (void)c;
    for (; *fmts != AV_PIX_FMT_NONE; fmts++)
        if (*fmts == AV_PIX_FMT_CUDA)
            return *fmts;
    return AV_PIX_FMT_NONE;
}
static int cuda_decoder(const AVCodec *c) {
    if (!c)
        return 0;
    for (int i = 0; ; i++) {
        const AVCodecHWConfig *config = avcodec_get_hw_config(c, i);
        if (!config)
            break;
        if (config->pix_fmt == AV_PIX_FMT_CUDA && (config->methods & AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX))
            return 1;
    }
    return 0;
}
// MOV and MP4 carry the AVC configuration in the file header. For the native
// NVDEC path, which checks colors and layout on every decoded frame, a stream
// probe reads the bitstream for 10 to 60 ms and adds nothing. Other files keep it.
static int header_avc(const AVFormatContext *fmt, int idx) {
    const AVStream *st = fmt->streams[idx];
    const AVCodecParameters *cp = st->codecpar;
    return cp->codec_type == AVMEDIA_TYPE_VIDEO && simple_avc(st) &&
           cp->width * cp->height <= 2560 * 1440 &&
           av_cmp_q(st->avg_frame_rate, (AVRational){60, 1}) <= 0;
}
static int open_video(Reader *r) {
    int idx = r->idx;
    if ((unsigned)idx >= r->fmt->nb_streams)
        return -1;
    const char *opt = getenv("PRNUX_FAST_CUTS");
    int fast = (!opt || strcmp(opt, "0")) && header_avc(r->fmt, idx) &&
               cuda_decoder(avcodec_find_decoder(AV_CODEC_ID_H264));
    int unprobed = fast;
    if (!fast && avformat_find_stream_info(r->fmt, NULL) < 0)
        return -1;
    r->st = r->fmt->streams[idx];
    AVCodecParameters *cp = r->st->codecpar;
    if ((cp->field_order != AV_FIELD_PROGRESSIVE && cp->field_order != AV_FIELD_UNKNOWN) ||
        !supported_size(cp->width, cp->height) || (cp->codec_id != AV_CODEC_ID_H264 && cp->codec_id != AV_CODEC_ID_HEVC) ||
        (fast ? !simple_avc(r->st) : (cp->format != AV_PIX_FMT_YUV420P ||
         cp->color_space != AVCOL_SPC_BT709 || cp->color_range != AVCOL_RANGE_MPEG)) ||
        r->st->avg_frame_rate.num <= 0 || r->st->avg_frame_rate.den <= 0)
        return -1;
    const AVCodec *codec = avcodec_find_decoder_by_name(cp->codec_id == AV_CODEC_ID_HEVC ? "hevc_cuvid" : "h264_cuvid");
    // Keep pipelined CUVID for high frame rates and large pictures.
    if (!fast)
        fast = simple_avc(r->st) && cp->width * cp->height <= 2560 * 1440 &&
               av_cmp_q(r->st->avg_frame_rate, (AVRational){60, 1}) <= 0;
    if (opt && !strcmp(opt, "0"))
        fast = 0;
    if (fast && codec && !strcmp(codec->name, "h264_cuvid")) {
        const AVCodec *h264 = avcodec_find_decoder(AV_CODEC_ID_H264);
        if (cuda_decoder(h264)) {
            codec = h264;
            r->nvdec = 1;
        }
    }
    if (codec) {
        r->codec = avcodec_alloc_context3(codec);
        if (!r->codec || avcodec_parameters_to_context(r->codec, cp) < 0)
            return -1;
        r->codec->pkt_timebase = r->st->time_base;
        r->codec->thread_count = r->nvdec ? 1 : 4;
        r->codec->opaque = r;
        if (!r->nvdec)
            r->codec->get_buffer2 = pinned_buffer;
        // CUVID otherwise creates and destroys a CUDA context at every cut.
        // Keep only the device across clips, never the codec or its frames.
        // The native H.264 NVDEC path can also retain the flushed decoder.
        int cuvid = !strcmp(codec->name, "h264_cuvid") || !strcmp(codec->name, "hevc_cuvid");
        if (cuvid || r->nvdec) {
            r->codec->get_format = r->nvdec ? cuda_format : cuvid_format;
            if (!r->hw_device) {
                if (cuda_device)
                    r->hw_device = av_buffer_ref(cuda_device);
                else if (!av_hwdevice_ctx_create(&r->hw_device, AV_HWDEVICE_TYPE_CUDA, NULL, NULL, 0))
                    cuda_device = av_buffer_ref(r->hw_device);
            }
            if (r->hw_device)
                r->codec->hw_device_ctx = av_buffer_ref(r->hw_device);
        }
        if (((cuvid || r->nvdec) && !r->codec->hw_device_ctx) || avcodec_open2(r->codec, codec, NULL) < 0) {
            r->nvdec = 0;
            avcodec_free_context(&r->codec);
            av_buffer_unref(&r->hw_device);
        }
    }
    // Without NVIDIA's decoder (another GPU, or no CUDA library) decode on the
    // GPU through FFmpeg's VAAPI hardware path (AMD and Intel GPUs).
    if (!r->codec && unprobed) {
        // The NVDEC path did not open after all. VAAPI has no frame check of
        // its own, so probe the stream and enforce its colors before use.
        if (avformat_find_stream_info(r->fmt, NULL) < 0 || (unsigned)idx >= r->fmt->nb_streams)
            return -1;
        r->st = r->fmt->streams[idx];
        cp = r->st->codecpar;
        if (cp->format != AV_PIX_FMT_YUV420P || cp->color_space != AVCOL_SPC_BT709 ||
            cp->color_range != AVCOL_RANGE_MPEG || cp->field_order != AV_FIELD_PROGRESSIVE)
            return -1;
        fast = simple_avc(r->st) && cp->width * cp->height <= 2560 * 1440 &&
               av_cmp_q(r->st->avg_frame_rate, (AVRational){60, 1}) <= 0;
        if (opt && !strcmp(opt, "0"))
            fast = 0;
    }
    if (!r->codec && open_vaapi(r, cp) < 0)
        return -1;
    r->pkt = av_packet_alloc();
    r->src = av_frame_alloc();
    r->view = av_frame_alloc();
    r->sw = av_frame_alloc();
    if (!r->pkt || !r->src || !r->view || !r->sw)
        return -1;
    plan_cache(r, cp->width, cp->height);
    for (int j = 0; j < r->slots; j++)
        if (!(r->buffers[j] = av_frame_alloc()))
            return -1;
    const char *trace = getenv("PRNUX_VIDEO_TRACE");
    r->trace = trace && !strcmp(trace, "1");
    if (fast && !r->vaapi && !strcmp(codec->name, "h264")) {
        r->avcc = av_memdup(cp->extradata, cp->extradata_size);
        r->avcc_size = cp->extradata_size;
        r->time_base = r->st->time_base;
        r->rate = r->st->avg_frame_rate;
    }
    const char *label = r->vaapi ? (cp->codec_id == AV_CODEC_ID_HEVC ? "hevc_vaapi" : "h264_vaapi") :
                        r->nvdec ? "h264_nvdec" : codec->name;
    fprintf(stderr, "PremiereNux: %s %dx%d BT.709 full-size playback (%d slots, %d ahead)\n",
            label, r->width, r->height, r->slots, r->ahead);
    return 0;
}
static void shut(Reader *r) {
    for (int j = 0; j < N; j++)
        av_frame_free(&r->buffers[j]);
    av_frame_free(&r->src);
    av_frame_free(&r->view);
    av_frame_free(&r->sw);
    av_packet_free(&r->pkt);
    av_buffer_pool_uninit(&r->pool);
    av_free(r->avcc);
    avcodec_free_context(&r->codec);
    av_buffer_unref(&r->hw_device);
    avformat_close_input(&r->fmt);
    memset(r, 0, sizeof *r);
}
// A matching AVC configuration record includes the sequence and picture
// parameter sets. Check the decoded frame too before trusting color or layout.
static int compatible(const Reader *r, const AVStream *st) {
    const AVCodecParameters *cp = st->codecpar;
    return r->avcc && simple_avc(st) && cp->width == r->width && cp->height == r->height &&
           !av_cmp_q(st->time_base, r->time_base) && !av_cmp_q(st->avg_frame_rate, r->rate) &&
           cp->extradata_size == r->avcc_size && !memcmp(cp->extradata, r->avcc, r->avcc_size);
}
// The worker has stopped. Flush reference pictures and invalidate the
// entire old ring, including timestamps, even when both clips start at zero.
static void reset_stream(Reader *r) {
    avcodec_flush_buffers(r->codec);
    av_packet_unref(r->pkt);
    av_frame_unref(r->src);
    av_frame_unref(r->sw);
    for (int i = 0; i < r->slots; i++) {
        r->pos[i] = MISS;
        av_frame_unref(r->buffers[i]);
    }
    avformat_close_input(&r->fmt);
    r->flush = r->reverse = r->forward = 0;
    r->head = r->requests = r->hits = r->misses = r->seeks = 0;
    r->slowest_us = 0;
}
static int download(Reader *r, AVFrame *f) {
    AVFrame *sw = r->sw;
    av_frame_unref(sw);
    if (av_hwframe_transfer_data(sw, f, 0) < 0)
        return -1;
    sw->pts = f->pts;
    sw->best_effort_timestamp = f->best_effort_timestamp;
    av_frame_unref(f);
    av_frame_move_ref(f, sw);
    return 0;
}
static int next(Reader *r, int first) {
    for (;;) {
        int err = avcodec_receive_frame(r->codec, r->src);
        if (!err) {
            if (r->nvdec) {
                AVFrame *f = r->src;
                if (f->format != AV_PIX_FMT_CUDA || !f->hw_frames_ctx ||
                    ((AVHWFramesContext *)f->hw_frames_ctx->data)->sw_format != AV_PIX_FMT_NV12 ||
                    f->colorspace != AVCOL_SPC_BT709 || f->color_range != AVCOL_RANGE_MPEG ||
#ifdef AV_FRAME_FLAG_INTERLACED
                    (f->flags & AV_FRAME_FLAG_INTERLACED) ||
#else
                    f->interlaced_frame ||
#endif
                    r->codec->has_b_frames)
                    return -1;
            }
            break;
        }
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
    if (pts == AV_NOPTS_VALUE || f->width != r->width || f->height != r->height)
        return -1;
    int64_t pos = av_rescale_q(pts - (r->st->start_time == AV_NOPTS_VALUE ? 0 : r->st->start_time),
                               r->st->time_base, av_inv_q(r->st->avg_frame_rate));
    if (pos < 0 || pos > INT_MAX - 1024)
        return -1;
    // Leave seek preroll on the GPU. Only the last skipped frame can be
    // needed later, to fill a timestamp gap or the final one-frame hold.
    if (r->nvdec && pos < first)
        return (int)pos;
    if ((r->nvdec || r->vaapi) && download(r, f) < 0)
        return -1;
    if (f->format != AV_PIX_FMT_NV12 && f->format != AV_PIX_FMT_YUV420P)
        return -1;
    return (int)pos;
}
// 4:2:0 BT.709 limited range to BGRA, the pixels of libswscale's
// SWS_BILINEAR | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT. Its chroma weights are
// 3/4 and 1/4 both ways, so all of its intermediate values are multiples of 32
// and the sums below lose nothing. Only colors far outside the video range
// differ: they overflow libswscale's sums, which turns a full channel black.
// near and far are the chroma rows of weight 3 and 1; t gets U and V in turn.
__attribute__((target("avx2"))) static void chroma_row(int16_t *t, const AVFrame *f,
                                                       int near, int far, int n) {
    const __m256i three = _mm256_set1_epi16(3);
    int k = 0;
    if (f->format == AV_PIX_FMT_NV12) {
        const uint8_t *a = f->data[1] + (ptrdiff_t)near * f->linesize[1];
        const uint8_t *b = f->data[1] + (ptrdiff_t)far * f->linesize[1];
        for (; k + 8 <= n; k += 8)
            _mm256_storeu_si256((__m256i *)(t + 2 * k), _mm256_add_epi16(
                _mm256_mullo_epi16(_mm256_cvtepu8_epi16(_mm_loadu_si128((const __m128i *)(a + 2 * k))), three),
                _mm256_cvtepu8_epi16(_mm_loadu_si128((const __m128i *)(b + 2 * k)))));
        for (k *= 2; k < 2 * n; k++)
            t[k] = 3 * a[k] + b[k];
    } else {
        for (int p = 0; p < 2; p++) {
            const uint8_t *a = f->data[1 + p] + (ptrdiff_t)near * f->linesize[1 + p];
            const uint8_t *b = f->data[1 + p] + (ptrdiff_t)far * f->linesize[1 + p];
            for (k = 0; k < n; k++)
                t[2 * k + p] = 3 * a[k] + b[k];
        }
    }
    // The edges repeat the outermost sample.
    t[-2] = t[0];
    t[-1] = t[1];
    t[2 * n] = t[2 * n - 2];
    t[2 * n + 1] = t[2 * n - 1];
}
#define MAC(u, v) _mm256_set1_epi32((int)((uint32_t)(uint16_t)(v) << 16 | (uint16_t)(u)))
__attribute__((target("avx2"))) static void pixel_row(uint8_t *d, const uint8_t *y,
                                                      const int16_t *t, int w, int stream) {
    const __m256i three = _mm256_set1_epi16(3), mid = _mm256_set1_epi16(2048), low = _mm256_set1_epi32(0xffff);
    const __m256i cy = _mm256_set1_epi32(9539), base = _mm256_set1_epi32((1 << 16) - 256 * 9539);
    const __m256i cb = MAC(17305, 0), cg = MAC(-1747, -4366), cr = MAC(0, 14686);
    const __m256i zero = _mm256_setzero_si256(), top = _mm256_set1_epi16(255), alpha = _mm256_set1_epi16((short)0xff00);
    for (int x = 0; x < w; x += 16, y += 16, t += 16, d += 64) {
        __m256i yy = _mm256_slli_epi16(_mm256_cvtepu8_epi16(_mm_loadu_si128((const __m128i *)y)), 4);
        __m256i c = _mm256_sub_epi16(_mm256_mullo_epi16(_mm256_loadu_si256((const __m256i *)t), three), mid);
        __m256i ce = _mm256_add_epi16(c, _mm256_loadu_si256((const __m256i *)(t - 2)));
        __m256i co = _mm256_add_epi16(c, _mm256_loadu_si256((const __m256i *)(t + 2)));
        __m256i ye = _mm256_add_epi32(_mm256_madd_epi16(_mm256_and_si256(yy, low), cy), base);
        __m256i yo = _mm256_add_epi32(_mm256_madd_epi16(_mm256_srli_epi32(yy, 16), cy), base);
#define CHANNEL(m) _mm256_min_epi16(top, _mm256_max_epi16(zero, _mm256_blend_epi16( \
        _mm256_srai_epi32(_mm256_add_epi32(ye, _mm256_madd_epi16(ce, m)), 17), \
        _mm256_slli_epi32(_mm256_srai_epi32(_mm256_add_epi32(yo, _mm256_madd_epi16(co, m)), 17), 16), 0xaa)))
        __m256i bg = _mm256_or_si256(CHANNEL(cb), _mm256_slli_epi16(CHANNEL(cg), 8)), ra = _mm256_or_si256(CHANNEL(cr), alpha);
#undef CHANNEL
        __m256i lo = _mm256_unpacklo_epi16(bg, ra), hi = _mm256_unpackhi_epi16(bg, ra);
        __m256i p = _mm256_permute2x128_si256(lo, hi, 0x20), q = _mm256_permute2x128_si256(lo, hi, 0x31);
        if (stream) {
            _mm256_stream_si256((__m256i *)d, p);
            _mm256_stream_si256((__m256i *)(d + 32), q);
        } else {
            _mm256_storeu_si256((__m256i *)d, p);
            _mm256_storeu_si256((__m256i *)(d + 32), q);
        }
    }
}
// Rows from..to of a picture whose rows run bottom-up in pixels.
static int convert_rows(const AVFrame *f, uint8_t *pixels, int stride, int from, int to) {
    const int w = f->width, h = f->height, n = w / 2;
    // Whole vectors run past a row that does not end on one. Such rows and
    // unaligned buffers go through a padded row of our own.
    int direct = !(w & 15) && !(stride & 31) && !((uintptr_t)pixels & 31);
    size_t row = 4 * (size_t)w + 256;
    uint8_t *mem = av_mallocz(3 * row);
    if (!mem)
        return -1;
    int16_t *t = (int16_t *)mem + 32;
    uint8_t *spare = mem + row, *luma = spare + row;
    for (int j = from; j < to; j++) {
        int near = j / 2, far = j & 1 ? FFMIN(near + 1, h / 2 - 1) : FFMAX(near - 1, 0);
        const uint8_t *y = f->data[0] + (ptrdiff_t)j * f->linesize[0];
        uint8_t *d = pixels + (ptrdiff_t)(h - 1 - j) * stride;
        chroma_row(t, f, near, far, n);
        if (direct) {
            pixel_row(d, y, t, w, 1);
        } else {
            memcpy(luma, y, w);
            pixel_row(spare, luma, t, w, 0);
            memcpy(d, spare, 4 * (size_t)w);
        }
    }
    _mm_sfence();
    av_free(mem);
    return 0;
}
typedef struct { const AVFrame *f; uint8_t *pixels; int stride, from, to, err; } Part;
static void *convert_part(void *arg) {
    Part *p = arg;
    p->err = convert_rows(p->f, p->pixels, p->stride, p->from, p->to);
    return NULL;
}
// Wide frames are shared between threads.
static int render(Reader *r, uint8_t *pixels, int stride) {
    Part part[CONVERT_THREADS];
    pthread_t id[CONVERT_THREADS];
    int n = r->width > 1920 ? CONVERT_THREADS : 1, made[CONVERT_THREADS] = {0}, err = 0;
    for (int i = 0; i < n; i++)
        part[i] = (Part){r->view, pixels, stride, r->height * i / n, r->height * (i + 1) / n, 0};
    for (int i = 1; i < n; i++)
        made[i] = !pthread_create(&id[i], NULL, convert_part, &part[i]);
    for (int i = 0; i < n; i++)
        if (!made[i])
            convert_part(&part[i]);
    for (int i = 0; i < n; i++) {
        if (made[i])
            pthread_join(id[i], NULL);
        err |= part[i].err;
    }
    return err;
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
    if (frame->format == AV_PIX_FMT_CUDA && download(r, frame) < 0)
        return -1;
    int i = r->head % r->slots;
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
                // Free host buffers and the decoder while Premiere sits idle.
                // The CUDA device stays, so the next start needs no new context.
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
        int p = next(r, seeking ? first : 0);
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
    failed = !stop;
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
    // Speculative open hints must not queue behind a seek or a device open.
    if (image)
        pthread_mutex_lock(&client);
    else if (pthread_mutex_trylock(&client))
        return 1;
    int ok = 0;
    static uintptr_t last_key;
    static char rejected[PATH_MAX];
    static int rejected_idx;
    static int64_t last_use, retry_at;
    int64_t now = av_gettime_relative();
    if (!image && online)
        goto out;
    if (!online || idx != r->idx || strcmp(url, r->url) ||
        (last_key != (uintptr_t)key && !unchanged(r))) {
        // Let the stock path handle other tracks in a multicam edit. Do not
        // tear down a working decoder for each layer or each scaled thumbnail.
        if (now < retry_at && idx == rejected_idx && !strcmp(url, rejected))
            goto out;
        // Consecutive forward frames followed by the beginning of another
        // matching stream can cross a cut inside the usual 350 ms holdoff.
        int busy = online && now - last_use < 350000;
        if (busy && (!r->avcc || r->forward < 4 || pos > 30 || w != r->width || h != r->height))
            goto out;
        AVFormatContext *fmt = NULL;
        struct stat source;
        if (open_input(url, idx, &fmt, &source) < 0)
            goto reject;
        int reused = online && compatible(r, fmt->streams[idx]);
        if (busy && !reused) {
            avformat_close_input(&fmt);
            r->forward = 0;
            goto out;
        }
        atomic_store(&active, 0);
        if (online) {
            pthread_mutex_lock(&lock);
            stop = 1;
            pthread_cond_broadcast(&signal_frame);
            pthread_mutex_unlock(&lock);
            pthread_join(worker, NULL);
            if (failed)
                reused = 0;
            if (reused) {
                reset_stream(r);
            } else {
                AVBufferRef *device = NULL;
                if (!failed && !r->vaapi) {
                    device = r->hw_device;
                    r->hw_device = NULL;
                }
                shut(r);
                r->hw_device = device;
            }
            online = 0;
        }
        r->fmt = fmt;
        r->source = source;
        r->idx = idx;
        strcpy(r->url, url);
        if (reused) {
            r->st = fmt->streams[idx];
        } else if (open_video(r) < 0) {
            shut(r);
            goto reject;
        }
        stop = failed = eof = 0;
        request = MISS;
        if (pthread_create(&worker, NULL, prefetch, r)) {
            shut(r);
            goto out;
        }
        online = 1;
    }
    if (image && (w != r->width || h != r->height))
        goto out;
    last_key = (uintptr_t)key;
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
    if (pos != request) {
        r->reverse = pos < request && request - pos <= 4;
        r->forward = pos > request && pos <= request + 4 ? FFMIN(4, r->forward + 1) : 0;
    }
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
    goto out;
reject:
    rejected_idx = idx;
    retry_at = now + 30000000;
    snprintf(rejected, sizeof rejected, "%s", url);
out:
    pthread_mutex_unlock(&client);
    return !ok;
}
