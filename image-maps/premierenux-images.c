/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * Makes the page-aligned copies that premierenux_images.so maps, and removes those whose program changed or is gone.
 *
 *     premierenux-images DIR
 *
 * DIR/wanted has a line "OFFSET SIZE PATH" for each section that Wine had to read. DIR/index has the same line for each
 * copy. The launcher runs this after Premiere's end.
 */
#include "sections.h"
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/statvfs.h>

#define MOST (4ull << 30)       /* all copies together */
#define KEEP_FREE (8ull << 30)  /* on the disk */

struct section { char name[NAME]; char *line; };
static struct section *kept;
static size_t kept_count;
static uint64_t total;

/* Copies the section unless it is there. */
static int copy_section(int dir, int in, const char *name, uint64_t offset, uint64_t size)
{
    static char block[1 << 20];
    struct stat st;
    struct statvfs fs;
    uint64_t length = round_up(size, PAGE);
    if (!fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) && S_ISREG(st.st_mode) && (uint64_t)st.st_size == length)
        return 1;
    if (fstatvfs(dir, &fs) || (uint64_t)fs.f_bavail * fs.f_frsize < length + KEEP_FREE) return 0;
    unlinkat(dir, "new", 0);
    int out = openat(dir, "new", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (out < 0) return 0;
    uint64_t done = 0;
    while (done < size) {
        size_t want = size - done < sizeof(block) ? size - done : sizeof(block);
        ssize_t n = pread(in, block, want, offset + done);
        if (n <= 0 || write(out, block, n) != n) break;
        done += n;
    }
    /* A section can end a little behind the end of the file: Wine's memory stays zero there. */
    int ok = !fstat(in, &st) && (done == size || offset + done == (uint64_t)st.st_size) && !ftruncate(out, length) &&
             !fchmod(out, 0400) && !fsync(out);
    if (close(out)) ok = 0;
    if (ok && !renameat(dir, "new", dir, name)) return 1;
    unlinkat(dir, "new", 0);
    return 0;
}

static void take(int dir, const char *line)
{
    unsigned long long offset, size;
    int at = 0;
    unsigned char header[HEADER];
    struct stat st, after;
    struct section s;
    if (sscanf(line, "%llx %llx %n", &offset, &size, &at) != 2 || !at || line[at] != '/' ||
        !is_copied(offset, size)) return;
    int in = open(line + at, O_RDONLY | O_CLOEXEC);
    if (in < 0) return;
    if (!fstat(in, &st) && S_ISREG(st.st_mode) && pread(in, header, sizeof(header), 0) == sizeof(header) &&
        section_address(header, offset, size)) {
        copy_name(s.name, &st, offset, size);
        int there = 0;
        for (size_t i = 0; i < kept_count && !there; i++) there = !strcmp(kept[i].name, s.name);
        struct section *more = there || total + size > MOST ? NULL : realloc(kept, (kept_count + 1) * sizeof(*kept));
        if (more) {
            kept = more;
            if (copy_section(dir, in, s.name, offset, size)) {
                /* an update of the program during the copy */
                char name[NAME] = "";
                if (!fstat(in, &after)) copy_name(name, &after, offset, size);
                if (!strcmp(name, s.name) && (s.line = strdup(line))) {
                    kept[kept_count++] = s;
                    total += round_up(size, PAGE);
                } else unlinkat(dir, s.name, 0);
            }
        }
    }
    close(in);
}

static void read_list(int dir, const char *name)
{
    char *line = NULL;
    size_t room = 0;
    ssize_t n;
    int fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    FILE *f = fd < 0 ? NULL : fdopen(fd, "r");
    if (!f) return;
    while ((n = getline(&line, &room, f)) > 0) {
        if (line[n - 1] == '\n') line[n - 1] = 0;
        take(dir, line);
    }
    free(line);
    fclose(f);
}

int main(int argc, char **argv)
{
    int dir = argc == 2 ? open(argv[1], O_RDONLY | O_DIRECTORY | O_CLOEXEC) : -1;
    if (dir < 0 || flock(dir, LOCK_EX | LOCK_NB)) return argc == 2 && errno == EWOULDBLOCK ? 0 : 1;
    read_list(dir, "index");
    size_t old = kept_count;
    read_list(dir, "wanted");

    int fd = openat(dir, "index.new", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
    FILE *index = fd < 0 ? NULL : fdopen(fd, "w");
    if (!index) return 1;
    for (size_t i = 0; i < kept_count; i++) fprintf(index, "%s\n", kept[i].line);
    if (fclose(index) || renameat(dir, "index.new", dir, "index")) return 1;
    unlinkat(dir, "wanted", 0);

    /* Everything else with the name of a copy goes. A process that has it mapped keeps it. */
    int list = dup(dir), removed = 0;
    DIR *d = fdopendir(list);
    struct dirent *e;
    while (d && (e = readdir(d))) {
        int there = strspn(e->d_name, "0123456789abcdef.-") != strlen(e->d_name) || e->d_name[0] == '.';
        for (size_t i = 0; i < kept_count && !there; i++) there = !strcmp(kept[i].name, e->d_name);
        if (!there && !unlinkat(dir, e->d_name, 0)) removed++;
    }
    if (d) closedir(d);
    printf("images: %zu sections, %llu MB, %zu new, %d removed\n", kept_count, (unsigned long long)total >> 20,
           kept_count - old, removed);
    return 0;
}
