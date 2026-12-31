/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The editing copies of prepare_media.py: their names, and which files need none. */
#include <limits.h>
#include <stdlib.h>
#include <strings.h>
#include <sys/stat.h>
#include "sha256.h"
#include "media.h"

enum copy_state { COPY_UNKNOWN, COPY_SAME, COPY_READY };

static int contains(const char *const *set, const char *ext)
{
    for (; *set; set++) if (!strcasecmp(*set, ext)) return 1;
    return 0;
}

static const char *extension(const char *path)
{
    const char *slash = strrchr(path, '/'), *dot = strrchr(path, '.');
    return slash && dot && dot > slash + 1 ? dot + 1 : NULL;
}

/* identity() of prepare_media.py: 24 digits for a path, its size and its time. */
static int identity(const char *path, char id[25])
{
    struct stat st;
    char key[PATH_MAX + 64], digest[65];
    if (stat(path, &st) || !S_ISREG(st.st_mode) || st.st_mtim.tv_sec < 0 || st.st_mtim.tv_sec > 9223372035LL)
        return 0;
    int n = snprintf(key, sizeof(key), "%s/%lld/%lld/v1", path, (long long)st.st_size,
                     st.st_mtim.tv_sec * 1000000000LL + st.st_mtim.tv_nsec);
    if (n >= (int)sizeof(key)) return 0;
    sha256_hex(key, n, digest);
    memcpy(id, digest, 24);
    id[24] = 0;
    return 1;
}

/* What prepare() answers without a look into the file. */
static enum copy_state find_copy(const char *out, const char *path, char ready[PATH_MAX])
{
    const char *ext = extension(path), *base = strrchr(path, '/');
    struct stat st;
    char id[25], name[NAME_MAX + 1];
    if (*path != '/' || !ext || !contains(kinds, ext) || strlen(base + 1) > NAME_MAX || strstr(path, "//") ||
        strstr(path, "/./") || strpbrk(path, "\r\n") || stat(path, &st) || !S_ISREG(st.st_mode)) return COPY_UNKNOWN;
    if (contains(native, ext) && strlen(path) < 248) return COPY_SAME;
    if (!identity(path, id)) return COPY_UNKNOWN;
    /* The ASCII-only stem of Python, including the order of trimming
     * underscores and limiting it to 48 bytes. */
    size_t used = 0;
    int invalid = 0;
    for (const char *p = base + 1; p < ext - 1; p++) {
        int plain = (*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') || (*p >= '0' && *p <= '9') ||
                    *p == '_' || *p == '-';
        if (plain || !invalid) {
            char c = plain ? *p : '_';
            if (used || c != '_') name[used++] = c;
        }
        invalid = !plain;
    }
    while (used && name[used - 1] == '_') used--;
    name[used < 48 ? used : 48] = 0;
    const char *suffix[] = {"mp4", "mov", "png", "wav", "srt"};
    for (size_t i = 0; i < sizeof(suffix) / sizeof(*suffix); i++) {
        if (snprintf(ready, PATH_MAX, "%s/%s-%s.%s", out, used ? name : "clip", id, suffix[i]) >= PATH_MAX) continue;
        if (!lstat(ready, &st) && S_ISREG(st.st_mode) && st.st_size > 0) return COPY_READY;
    }
    return COPY_UNKNOWN;
}
