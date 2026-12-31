// SPDX-License-Identifier: GPL-3.0-or-later
// Answer a whole Wine Import request only when every file is ready.
// A miss leaves the job untouched for prepare_media.py.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include "copies.h"

static int cancelled(int dir)
{
    struct stat st;
    return !fstatat(dir, "cancel", &st, AT_SYMLINK_NOFOLLOW) || errno != ENOENT;
}

static char *read_request(int dir, size_t *size)
{
    struct stat st;
    char *data = NULL;
    int fd = openat(dir, "request", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return NULL;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size && st.st_size <= 4 * 1024 * 1024 &&
        (data = malloc(st.st_size)) && (read(fd, data, st.st_size) != st.st_size || data[st.st_size - 1])) {
        free(data);
        data = NULL;
    }
    close(fd);
    *size = st.st_size;
    return data;
}

static int serve(int dir, const char *out)
{
    size_t size, length = 0;
    char *lines = NULL, *request = read_request(dir, &size);
    if (!request) return 0;
    FILE *result = open_memstream(&lines, &length);
    int ok = result != NULL;
    for (const char *p = request; ok && p < request + size; p += strlen(p) + 1) {
        char ready[PATH_MAX];
        if (!*p) continue;
        enum copy_state state = cancelled(dir) ? COPY_UNKNOWN : find_copy(out, p, ready);
        if (state == COPY_SAME) fputs("same\n", result);
        else if (state == COPY_READY) fprintf(result, "copy\t%s\n", ready);
        else ok = 0;
    }
    if (result && fclose(result)) ok = 0;
    free(request);
    const int mode = O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC;
    int fd = ok && length && !cancelled(dir) ? openat(dir, ".result", mode, 0600) : -1;
    ok = fd >= 0;
    if (ok) {
        ok = write(fd, lines, length) == (ssize_t)length;
        if (close(fd)) ok = 0;
        ok = ok && !cancelled(dir) && !renameat(dir, ".result", dir, "result");
        if (!ok) unlinkat(dir, ".result", 0);
    }
    free(lines);
    return ok;
}

int main(int argc, char **argv)
{
    const char *out = getenv("PRNUX_MEDIA_OUTPUT"), *home = getenv("PRNUX_HOME");
    char fallback[PATH_MAX];
    if ((!out || !*out) && home && *home &&
        snprintf(fallback, sizeof(fallback), "%s/editing-copies", home) < (int)sizeof(fallback)) out = fallback;
    if (argc != 2 || !out || *out != '/' || strpbrk(out, "\r\n")) return 1;
    int dir = open(argv[1], O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC);
    if (dir < 0) return 1;
    int ok = serve(dir, out);
    close(dir);
    return !ok;
}
