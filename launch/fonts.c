// SPDX-License-Identifier: GPL-3.0-or-later
// Use only the two pinned Tahoma files. Never overwrite a user's font.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glib.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

struct face { const char *name, *original, *smooth; };
#include "faces.h"

static uint32_t get32(const unsigned char *p)
{
    uint32_t n;
    memcpy(&n, p, 4);
    return GUINT32_FROM_BE(n);
}

static void put32(unsigned char *p, uint32_t n)
{
    n = GUINT32_TO_BE(n);
    memcpy(p, &n, 4);
}

static uint32_t checksum(const unsigned char *p, size_t size)
{
    uint32_t sum = 0;
    for (size_t i = 0; i < size; i++)
        sum += (uint32_t)p[i] << (24 - (i % 4) * 8);
    return sum;
}

static int smooth(unsigned char *data, size_t size)
{
    if (size < 12) return 0;
    unsigned count = data[4] * 256 + data[5];
    if (count > (size - 12) / 16) return 0;
    unsigned char *gasp = NULL, *entry = NULL, *head = NULL;
    for (unsigned i = 0; i < count; i++) {
        unsigned char *t = data + 12 + i * 16;
        uint32_t offset = get32(t + 8), length = get32(t + 12);
        if (offset > size || length > size - offset) return 0;
        if (!memcmp(t, "head", 4) && length >= 12) head = data + offset;
        if (!memcmp(t, "gasp", 4) && length == 16) {
            entry = t;
            gasp = data + offset;
        }
    }
    if (!head || !gasp || gasp[11] != 1) return 0;
    gasp[11] |= 2;
    put32(entry + 4, checksum(gasp, 16));
    put32(head + 8, 0);
    put32(head + 8, 0xb1b0afbaU - checksum(data, size));
    return 1;
}

static int matches(const unsigned char *data, size_t size, const char *expected)
{
    g_autofree char *digest = g_compute_checksum_for_data(G_CHECKSUM_SHA256, data, size);
    return digest && !strcmp(digest, expected);
}

static int update(const struct face *font, const char *bin, const char *dir, int enabled)
{
    g_autofree char *dst = g_build_filename(dir, font->name, NULL);
    g_autofree char *src = g_build_filename(bin, "..", "share", "wine", "fonts", font->name, NULL);
    const char *path = enabled ? src : dst;
    struct stat st;
    if (lstat(path, &st)) return errno == ENOENT;
    if (!S_ISREG(st.st_mode) || st.st_size > 1024 * 1024) return 1;
    g_autofree char *buf = NULL;
    gsize size;
    if (!g_file_get_contents(path, &buf, &size, NULL)) return 0;
    unsigned char *data = (unsigned char *)buf;
    if (!enabled) {
        struct stat current;
        if (!matches(data, size, font->smooth)) return 1;
        if (lstat(dst, &current) || current.st_ino != st.st_ino || current.st_dev != st.st_dev) return 1;
        return unlink(dst) == 0;
    }
    if (!matches(data, size, font->original)) return 1;
    if (!smooth(data, size) || !matches(data, size, font->smooth)) return 0;
    g_autofree char *tmp = g_build_filename(dir, ".font-XXXXXX", NULL);
    int fd = g_mkstemp(tmp);
    if (fd < 0) return 0;
    int ok = write(fd, data, size) == (ssize_t)size;
    if (close(fd)) ok = 0;
    if (ok) ok = !link(tmp, dst) || errno == EEXIST;
    unlink(tmp);
    return ok;
}

int main(int argc, char **argv)
{
    if (argc != 4) return 2;
    g_autofree char *dir = g_build_filename(argv[2], "drive_c/windows/Fonts", NULL);
    struct stat st;
    if (lstat(dir, &st) || !S_ISDIR(st.st_mode)) return 0;
    int enabled = !strcmp(argv[3], "1");
    int present[G_N_ELEMENTS(faces)] = {0};
    if (enabled) {
        GDir *fonts = g_dir_open(dir, 0, NULL);
        if (!fonts) return 1;
        const char *name;
        while ((name = g_dir_read_name(fonts)))
            for (size_t i = 0; i < G_N_ELEMENTS(faces); i++)
                if (!g_ascii_strcasecmp(name, faces[i].name)) present[i] = 1;
        g_dir_close(fonts);
    }
    for (size_t i = 0; i < G_N_ELEMENTS(faces); i++)
        if (!present[i] && !update(&faces[i], argv[1], dir, enabled)) return 1;
    return 0;
}
