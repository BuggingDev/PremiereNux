// SPDX-License-Identifier: GPL-3.0-or-later
// Enable grayscale smoothing in prefix-local copies of Wine 11.17's Tahoma faces.
// Use only the two pinned files. Never overwrite a user's font.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>
#include "sha256.h"

// The runner's font, then the same font with GASP_DOGRAY and updated checksums.
enum { FACES = 2 };
static const struct face { const char *name, *original, *smooth; } faces[FACES] = {
    {"tahoma.ttf", "90f1abad4da0ce03da5d2277ee75a9600ce812d37c90eab76e0838ffa7937e55",
     "5f495747fdf899dfcf7b34732a1685571b0be2ece3380cc135684ba8473c3843"},
    {"tahomabd.ttf", "508a2acc88cd6abdd399ae79c9965db43fba75a46bb115117b55d2be2272d889",
     "6c71c63e8cd5ed1dc1510e66f24be881ed319c971d6ab296f39d364a1e234a93"},
};

static uint32_t get32(const unsigned char *p)
{
    return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3];
}

static void put32(unsigned char *p, uint32_t n)
{
    for (int i = 0; i < 4; i++) p[i] = n >> (24 - 8 * i);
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
    // The second range (9 to 16 ppem) uses grid fitting alone. Keep the fitting.
    if (!head || !gasp || gasp[11] != 1) return 0;
    gasp[11] |= 2;
    put32(entry + 4, checksum(gasp, 16));
    put32(head + 8, 0);
    put32(head + 8, 0xb1b0afbaU - checksum(data, size));
    return 1;
}

static int matches(const unsigned char *data, size_t size, const char *expected)
{
    char digest[65];
    sha256_hex(data, size, digest);
    return !strcmp(digest, expected);
}

static int update(const struct face *font, const char *bin, const char *dir, int enabled)
{
    static unsigned char data[1024 * 1024];
    char src[PATH_MAX], dst[PATH_MAX], tmp[PATH_MAX];
    if (snprintf(src, sizeof(src), "%s/../share/wine/fonts/%s", bin, font->name) >= (int)sizeof(src) ||
        snprintf(dst, sizeof(dst), "%s/%s", dir, font->name) >= (int)sizeof(dst) ||
        snprintf(tmp, sizeof(tmp), "%s/.font-XXXXXX", dir) >= (int)sizeof(tmp)) return 0;
    const char *path = enabled ? src : dst;
    struct stat st, current;
    if (lstat(path, &st)) return errno == ENOENT;
    if (!S_ISREG(st.st_mode) || st.st_size > (off_t)sizeof(data)) return 1;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return 0;
    size_t size = st.st_size;
    int ok = read(fd, data, size) == (ssize_t)size;
    close(fd);
    if (!ok) return 0;
    if (!enabled) {
        if (!matches(data, size, font->smooth)) return 1;
        if (lstat(dst, &current) || current.st_ino != st.st_ino || current.st_dev != st.st_dev) return 1;
        return unlink(dst) == 0;
    }
    if (!matches(data, size, font->original)) return 1;
    if (!smooth(data, size) || !matches(data, size, font->smooth)) return 0;
    // Publish only a complete font, without replacing a concurrent install.
    fd = mkstemp(tmp);
    if (fd < 0) return 0;
    ok = write(fd, data, size) == (ssize_t)size;
    if (close(fd)) ok = 0;
    if (ok) ok = !link(tmp, dst) || errno == EEXIST;
    unlink(tmp);
    return ok;
}

int main(int argc, char **argv)
{
    char dir[PATH_MAX];
    struct stat st;
    if (argc != 4 || snprintf(dir, sizeof(dir), "%s/drive_c/windows/Fonts", argv[2]) >= (int)sizeof(dir)) return 2;
    if (lstat(dir, &st) || !S_ISDIR(st.st_mode)) return 0;
    int enabled = !strcmp(argv[3], "1"), present[FACES] = {0};
    if (enabled) {
        DIR *fonts = opendir(dir);
        if (!fonts) return 1;
        struct dirent *e;
        while ((e = readdir(fonts)))
            for (int i = 0; i < FACES; i++) if (!strcasecmp(e->d_name, faces[i].name)) present[i] = 1;
        closedir(fonts);
    }
    for (int i = 0; i < FACES; i++)
        if (!present[i] && !update(&faces[i], argv[1], dir, enabled)) return 1;
    return 0;
}
