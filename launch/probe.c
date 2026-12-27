// SPDX-License-Identifier: GPL-3.0-or-later
// Keep FFmpeg in a separate process. Reuse loaded libraries, never an open
// file or a stream description. stdin/out are a private socket to the parent.
#define _GNU_SOURCE
#include <json-c/json.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/pixdesc.h>
#include <libavutil/samplefmt.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include "formats.h"

static void string_field(struct json_object *obj, const char *key, const char *value)
{
    if (value) json_object_object_add(obj, key, json_object_new_string(value));
}

static struct json_object *describe(const AVFormatContext *ctx)
{
    struct json_object *info = json_object_new_object(), *streams = json_object_new_array();
    json_object_object_add(info, "streams", streams);
    if (ctx->duration != AV_NOPTS_VALUE)
        json_object_object_add(info, "duration", json_object_new_double((double)ctx->duration / AV_TIME_BASE));
    for (unsigned i = 0; i < ctx->nb_streams; i++) {
        const AVStream *s = ctx->streams[i];
        const AVCodecParameters *p = s->codecpar;
        if (p->codec_type != AVMEDIA_TYPE_AUDIO && p->codec_type != AVMEDIA_TYPE_VIDEO &&
            p->codec_type != AVMEDIA_TYPE_SUBTITLE) continue;
        struct json_object *item = json_object_new_object();
        json_object_array_add(streams, item);
        string_field(item, "codec_type", av_get_media_type_string(p->codec_type));
        string_field(item, "codec_name", avcodec_get_name(p->codec_id));
        if (p->codec_type == AVMEDIA_TYPE_VIDEO) {
            json_object_object_add(item, "width", json_object_new_int(p->width));
            json_object_object_add(item, "height", json_object_new_int(p->height));
            string_field(item, "pix_fmt", av_get_pix_fmt_name(p->format));
            if (s->nb_frames) json_object_object_add(item, "nb_frames", json_object_new_int64(s->nb_frames));
            if (s->duration != AV_NOPTS_VALUE)
                json_object_object_add(item, "duration", json_object_new_double(s->duration * av_q2d(s->time_base)));
            if (s->disposition & AV_DISPOSITION_ATTACHED_PIC) {
                struct json_object *disp = json_object_new_object();
                json_object_object_add(disp, "attached_pic", json_object_new_int(1));
                json_object_object_add(item, "disposition", disp);
            }
        } else if (p->codec_type == AVMEDIA_TYPE_AUDIO) {
            string_field(item, "sample_fmt", av_get_sample_fmt_name(p->format));
            json_object_object_add(item, "sample_rate", json_object_new_int(p->sample_rate));
            json_object_object_add(item, "bits_per_raw_sample", json_object_new_int(p->bits_per_raw_sample));
        }
    }
    return info;
}

// Same first non-cover video stream and packet limit as keyframe_gap().
static struct json_object *gap(AVFormatContext *ctx)
{
    int index = -1;
    for (unsigned i = 0; i < ctx->nb_streams; i++) {
        int match = avformat_match_stream_specifier(ctx, ctx->streams[i], "V:0");
        if (match < 0) return NULL;
        if (match) { index = i; break; }
    }
    if (index < 0) return NULL;
    AVPacket *packet = av_packet_alloc();
    if (!packet) return NULL;
    int count = 0, last = -1, largest = 0, rc = 0;
    while (count < 600 && (rc = av_read_frame(ctx, packet)) >= 0) {
        if (packet->stream_index == index) {
            if (packet->flags & AV_PKT_FLAG_KEY) {
                if (last >= 0 && count - last > largest) largest = count - last;
                last = count;
            }
            count++;
        }
        av_packet_unref(packet);
    }
    av_packet_free(&packet);
    if (rc < 0 && rc != AVERROR_EOF) return NULL;
    return json_object_new_int(largest ? largest : 600);
}

static struct json_object *probe(const char *path, char mode)
{
    struct stat st;
    if (*path != '/' || stat(path, &st) || !S_ISREG(st.st_mode)) return NULL;
    AVFormatContext *ctx = NULL;
    AVDictionary *options = NULL;
    struct json_object *result = NULL;
    if (av_dict_set(&options, "protocol_whitelist", "file", 0) >= 0 &&
        av_dict_set(&options, "format_whitelist", formats, 0) >= 0 &&
        avformat_open_input(&ctx, path, NULL, &options) >= 0 &&
        !av_dict_count(options) && avformat_find_stream_info(ctx, NULL) >= 0) {
        result = mode == 'K' ? gap(ctx) : describe(ctx);
        // --seek needs both pieces of information. Scan buffered packets
        // from stream discovery before closing the file, only for H.264.
        if (mode == 'S' && result) {
            for (unsigned i = 0; i < ctx->nb_streams; i++) {
                const AVStream *s = ctx->streams[i];
                if (s->codecpar->codec_type != AVMEDIA_TYPE_VIDEO ||
                    (s->disposition & AV_DISPOSITION_ATTACHED_PIC)) continue;
                if (s->codecpar->codec_id == AV_CODEC_ID_H264)
                    json_object_object_add(result, "gap", gap(ctx));
                break;
            }
        }
    }
    av_dict_free(&options);
    avformat_close_input(&ctx);
    return result;
}

int main(void)
{
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    av_log_set_level(AV_LOG_QUIET);
    char request[4098];
    for (;;) {
        size_t n = 0;
        int c;
        while ((c = getchar()) != EOF && c) {
            if (n == sizeof(request) - 1) return 1;
            request[n++] = c;
        }
        if (c == EOF) return 0;
        request[n] = 0;
        if (n < 2 || !strchr("PKS", request[0])) return 1;
        struct json_object *info = probe(request + 1, request[0]);
        puts(info ? json_object_to_json_string_ext(info, JSON_C_TO_STRING_PLAIN) : "null");
        json_object_put(info);
        if (fflush(stdout)) return 1;
    }
}
