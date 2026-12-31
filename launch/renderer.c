// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PremiereNux contributors
// Sets Premiere's OpenCL renderer in project files, so that it runs on the
// AMD GPU.
//
//     premierenux-renderer PROJECT...
//
// Premiere saves the renderer in the project, not in its preferences. A
// project that was saved with the software renderer (or with the CUDA
// renderer, which is hidden on AMD) stays in software until the renderer
// changes in File > Project Settings. launch_premiere.sh runs this on each
// project it opens on an AMD GPU with premierenux_opencl.so
// (PRNUX_OPENCL_RENDERER=0 leaves projects alone).
//
// The original file is kept in $PRNUX_HOME/backups/project-renderer/ before
// the first change. A project without the three renderer entries is left as
// it is.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#define GUID "BE93941A-7488-4117-8A46-7E3596950307"
static const struct { const char *tag, *value; } entries[] = {
    {"BE.Prefs.AcceleratedRenderer.LastUsedIdentifier", GUID},
    {"BE.Prefs.AcceleratedRenderer.LastUsedDisplayName", "Mercury Playback Engine GPU Acceleration (OpenCL)"},
    {"BE.Prefs.kPrefsAcceleratedRenderer.OverridenIdentifier", GUID},
};

struct data { char *at; size_t size; };

static void left(const char *path, const char *why)
{
    printf("left as is: %s (%s)\n", path, why);
}

static int read_file(const char *path, struct data *d, struct stat *st)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    errno = 0;
    int ok = !fstat(fd, st) && S_ISREG(st->st_mode) && (d->at = malloc(st->st_size + 1));
    while (ok && d->size < (size_t)st->st_size) {
        ssize_t n = read(fd, d->at + d->size, st->st_size - d->size);
        if (n <= 0) ok = 0;
        else d->size += n;
    }
    close(fd);
    return ok;
}

static int write_file(const char *path, const struct data *d, const struct stat *like, int times)
{
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return 0;
    size_t done = 0;
    while (done < d->size) {
        ssize_t n = write(fd, d->at + done, d->size - done);
        if (n <= 0) break;
        done += n;
    }
    const struct timespec stamps[] = {like->st_atim, like->st_mtim};
    int ok = done == d->size && !fchmod(fd, like->st_mode & 07777) && (!times || !futimens(fd, stamps));
    int error = errno;
    if (close(fd) && ok) {
        ok = 0;
        error = errno;
    }
    if (!ok) unlink(path);
    errno = error;
    return ok;
}

// Several gzip members can follow each other. A damaged or cut file fails.
static int unpack(const struct data *in, struct data *out)
{
    const size_t most = 1u << 30;
    z_stream z = {.next_in = (Bytef *)in->at};
    size_t room = 0, rest = in->size;
    if (inflateInit2(&z, 31) != Z_OK) return 0;
    int rc = Z_OK;
    while (rc == Z_OK) {
        if (out->size == room) {
            room = room ? 2 * room : 8 * in->size + 65536;
            char *more = realloc(out->at, room);
            if (!more) break;
            out->at = more;
        }
        uInt give = rest < most ? rest : most, space = room - out->size < most ? room - out->size : most;
        z.avail_in = give;
        z.next_out = (Bytef *)out->at + out->size;
        z.avail_out = space;
        rc = inflate(&z, Z_NO_FLUSH);
        rest -= give - z.avail_in;
        out->size += space - z.avail_out;
        if (rc == Z_STREAM_END) {
            for (; rest && !*z.next_in; rest--) z.next_in++; // gzip allows zeros at the end
            if (rest) rc = inflateReset(&z);
        }
    }
    inflateEnd(&z);
    return rc == Z_STREAM_END;
}

static int pack(const struct data *in, struct data *out)
{
    z_stream z = {0};
    if (in->size > INT_MAX || deflateInit2(&z, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY) != Z_OK) return 0;
    size_t room = deflateBound(&z, in->size);
    int ok = (out->at = malloc(room)) != NULL;
    if (ok) {
        z.next_in = (Bytef *)in->at;
        z.avail_in = in->size;
        z.next_out = (Bytef *)out->at;
        z.avail_out = room;
        ok = deflate(&z, Z_FINISH) == Z_STREAM_END;
        out->size = z.total_out;
    }
    deflateEnd(&z);
    return ok;
}

// Finds <tag>value</tag>.
static char *find_value(const struct data *d, const char *name, size_t *length)
{
    char first[96], last[96];
    size_t n = sprintf(first, "<%s>", name), m = sprintf(last, "</%s>", name);
    char *end = d->at + d->size, *from = d->at;
    while ((from = memmem(from, end - from, first, n))) {
        from += n;
        char *stop = memchr(from, '<', end - from);
        if (stop && (size_t)(end - stop) >= m && !memcmp(stop, last, m)) {
            *length = stop - from;
            return from;
        }
    }
    return NULL;
}

// Returns 1 for a change, 0 for none, -1 when the project is left alone.
static int set_entries(const char *path, struct data *d)
{
    int changed = 0;
    for (size_t i = 0; i < sizeof(entries) / sizeof(*entries); i++) {
        size_t was, now = strlen(entries[i].value);
        char *value = find_value(d, entries[i].tag, &was);
        if (!value) {
            printf("left as is: %s (no %s entry)\n", path, entries[i].tag);
            return -1;
        }
        if (was == now && !memcmp(value, entries[i].value, now)) continue;
        size_t before = value - d->at, after = d->size - before - was;
        struct data next = {malloc(before + now + after), before + now + after};
        if (!next.at) {
            left(path, "out of memory");
            return -1;
        }
        memcpy(next.at, d->at, before);
        memcpy(next.at + before, entries[i].value, now);
        memcpy(next.at + before + now, value + was, after);
        free(d->at);
        *d = next;
        changed = 1;
    }
    return changed;
}

static int make_folder(char *path)
{
    for (char *p = path + 1; (p = strchr(p, '/')); p++) {
        *p = 0;
        int bad = mkdir(path, 0777) && errno != EEXIST;
        *p = '/';
        if (bad) return 0;
    }
    return !mkdir(path, 0777) || errno == EEXIST;
}

static void replace(const char *path, const struct data *raw, const struct data *data, const struct stat *st)
{
    char folder[PATH_MAX], backup[PATH_MAX], tmp[PATH_MAX], stamp[32];
    const char *home = getenv("PRNUX_HOME"), *user = getenv("HOME"), *slash = strrchr(path, '/');
    time_t now = time(NULL);
    strftime(stamp, sizeof(stamp), "%Y%m%d_%H%M%S", localtime(&now));
    int n = home && *home ? snprintf(folder, sizeof(folder), "%s/backups/project-renderer", home)
                          : snprintf(folder, sizeof(folder), "%s/.local/share/premierenux/backups/project-renderer",
                                     user ? user : "");
    if (n >= (int)sizeof(folder) ||
        snprintf(backup, sizeof(backup), "%s/%s_%s", folder, stamp, slash ? slash + 1 : path) >= (int)sizeof(backup) ||
        snprintf(tmp, sizeof(tmp), "%s.premierenux.tmp", path) >= (int)sizeof(tmp)) {
        left(path, "the path is too long");
        return;
    }
    if (!make_folder(folder) || !write_file(backup, raw, st, 1) || !write_file(tmp, data, st, 0)) {
        left(path, strerror(errno));
        return;
    }
    if (rename(tmp, path)) {
        left(path, strerror(errno));
        unlink(tmp);
        return;
    }
    printf("%s: renderer set to OpenCL (backup: %s)\n", path, backup);
}

static void set_opencl(const char *path)
{
    struct data raw = {0}, text = {0}, packed = {0};
    struct stat st;
    if (!read_file(path, &raw, &st)) left(path, errno ? strerror(errno) : "it cannot be read");
    else {
        int gz = raw.size > 2 && !memcmp(raw.at, "\x1f\x8b", 2), ok = 1;
        if (gz) ok = unpack(&raw, &text);
        else if ((text.at = malloc(raw.size + 1))) memcpy(text.at, raw.at, text.size = raw.size);
        else ok = 0;
        int changed = ok ? set_entries(path, &text) : -1;
        if (!ok) left(path, "it is damaged");
        else if (!changed) printf("%s: already uses the OpenCL renderer\n", path);
        else if (changed > 0 && gz && !pack(&text, &packed)) left(path, "it cannot be compressed");
        else if (changed > 0) replace(path, &raw, gz ? &packed : &text, &st);
    }
    free(raw.at);
    free(text.at);
    free(packed.at);
}

int main(int argc, char **argv)
{
    for (int i = 1; i < argc; i++) set_opencl(argv[i]);
    return 0;
}
