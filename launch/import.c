// SPDX-License-Identifier: GPL-3.0-or-later
// Answer a whole Wine Import request only when every file is ready.
// A miss leaves the job untouched for prepare_media.py.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glib.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>
#include "media.h"

static int contains(const char *const *set, const char *ext)
{
    for (; *set; set++) if (!g_ascii_strcasecmp(*set, ext)) return 1;
    return 0;
}

// Match Python's identity() and ASCII-only stem, including the order of
// trimming underscores and limiting the stem to 48 bytes.
static char *stem(const char *path, const char *base, const char *dot, const struct stat *st)
{
    g_autofree char *name = g_malloc(dot - base + 1);
    size_t used = 0;
    int invalid = 0;
    for (const char *p = base; p < dot; p++) {
        int plain = g_ascii_isalnum(*p) || *p == '_' || *p == '-';
        if (plain || !invalid) {
            char c = plain ? *p : '_';
            if (used || c != '_') name[used++] = c;
        }
        invalid = !plain;
    }
    while (used && name[used-1] == '_') used--;
    name[MIN(used, 48)] = 0;
    if (st->st_mtim.tv_sec < 0 || st->st_mtim.tv_sec > 9223372035LL) return NULL;
    gint64 ns = (gint64)st->st_mtim.tv_sec * 1000000000 + st->st_mtim.tv_nsec;
    g_autofree char *key = g_strdup_printf("%s/%" G_GINT64_FORMAT "/%" G_GINT64_FORMAT "/v1",
                                          path, (gint64)st->st_size, ns);
    g_autofree char *digest = g_compute_checksum_for_string(G_CHECKSUM_SHA256, key, -1);
    return g_strdup_printf("%s-%.24s", used ? name : "clip", digest);
}

static int lookup(GString *result, const char *out, const char *path)
{
    const char *slash = strrchr(path, '/'), *dot = strrchr(path, '.');
    struct stat st;
    if (*path != '/' || !slash || !dot || dot <= slash + 1 || !contains(kinds, dot + 1) ||
        strstr(path, "//") || strstr(path, "/./") || strpbrk(path, "\r\n") ||
        stat(path, &st) || !S_ISREG(st.st_mode)) return 0;
    if (contains(native, dot + 1) && strlen(path) < 248) {
        g_string_append(result, "same\n");
        return 1;
    }
    g_autofree char *name = stem(path, slash + 1, dot, &st);
    if (!name) return 0;
    const char *suffix[] = {"mp4", "mov", "png", "wav", "srt"};
    for (size_t i = 0; i < G_N_ELEMENTS(suffix); i++) {
        g_autofree char *file = g_strdup_printf("%s.%s", name, suffix[i]);
        g_autofree char *ready = g_build_filename(out, file, NULL);
        if (!lstat(ready, &st) && S_ISREG(st.st_mode) && st.st_size > 0) {
            g_string_append_printf(result, "copy\t%s\n", ready);
            return 1;
        }
    }
    return 0;
}

static int cancelled(int dir)
{
    struct stat st;
    return !fstatat(dir, "cancel", &st, AT_SYMLINK_NOFOLLOW) || errno != ENOENT;
}

static int serve(int dir, const char *out)
{
    int fd = openat(dir, "request", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return 0;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || !st.st_size || st.st_size > 4 * 1024 * 1024) {
        close(fd);
        return 0;
    }
    g_autofree char *request = g_malloc(st.st_size);
    ssize_t size = read(fd, request, st.st_size);
    close(fd);
    if (size != st.st_size || request[size-1]) return 0;
    g_autoptr(GString) lines = g_string_new(NULL);
    for (const char *p = request; p < request + size; p += strlen(p) + 1) {
        if (!*p) continue;
        if (cancelled(dir) || !lookup(lines, out, p) || lines->len > 4 * 1024 * 1024) return 0;
    }
    if (!lines->len || cancelled(dir)) return 0;
    fd = openat(dir, ".result", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return 0;
    int ok = write(fd, lines->str, lines->len) == (ssize_t)lines->len;
    if (close(fd)) ok = 0;
    if (ok && !cancelled(dir) && !renameat(dir, ".result", dir, "result")) return 1;
    unlinkat(dir, ".result", 0);
    return 0;
}

int main(int argc, char **argv)
{
    const char *out = getenv("PRNUX_MEDIA_OUTPUT"), *home = getenv("PRNUX_HOME");
    g_autofree char *fallback = NULL;
    if ((!out || !*out) && home && *home) out = fallback = g_build_filename(home, "editing-copies", NULL);
    if (argc != 2 || !out || *out != '/' || strpbrk(out, "\r\n")) return 1;
    int dir = open(argv[1], O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC);
    if (dir < 0) return 1;
    int ok = serve(dir, out);
    close(dir);
    return !ok;
}
