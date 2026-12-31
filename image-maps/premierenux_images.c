/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * premierenux_images.so lets Wine map Adobe's programs in place of copying them into memory.
 *
 * Windows maps the sections of a program from the disk, and reads a page when it is needed. Linux can map only from an
 * offset that is a multiple of 4096, and most of Premiere's files are laid out in steps of 512. Wine then allocates
 * memory for the section and reads all of it: 1.4 GB for Premiere 27.0.1, 770 MB of them for the main program, at
 * each start, and no other process can share it.
 *
 * premierenux-images keeps page-aligned copies of such sections in the folder $PRNUX_IMAGE_DIR. The read that Wine
 * falls back to ends here, and the copy is mapped over the memory that Wine reads into: privately, so what Wine and
 * the program write stays in the process. The program's own files are not changed. A section without a copy is read as
 * before and its name goes to the file "wanted", from which premierenux-images makes the copy after Premiere's end.
 */
#include "sections.h"
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/statvfs.h>
#include <sys/uio.h>

typedef ssize_t (*reader)(int, void *, size_t, off_t);

static reader real(void)
{
    static reader found;
    reader f = __atomic_load_n(&found, __ATOMIC_RELAXED);
    if (!f) {
        f = (reader)dlsym(RTLD_NEXT, "pread");
        __atomic_store_n(&found, f, __ATOMIC_RELAXED);
    }
    return f;
}

static void want(const char *dir, int fd, uint64_t offset, uint64_t size)
{
    char link[32], path[PATH_MAX], line[PATH_MAX + 64];
    snprintf(link, sizeof(link), "/proc/self/fd/%d", fd);
    ssize_t n = readlink(link, path, sizeof(path) - 1);
    if (n <= 0 || path[0] != '/') return;
    path[n] = 0;
    if (strchr(path, '\n')) return;
    int length = snprintf(line, sizeof(line), "%llx %llx %s\n", (unsigned long long)offset, (unsigned long long)size,
                          path);
    char wanted[PATH_MAX];
    if (length >= (int)sizeof(line) ||
        snprintf(wanted, sizeof(wanted), "%s/wanted", dir) >= (int)sizeof(wanted)) return;
    int out = open(wanted, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (out < 0) return;
    if (write(out, line, length) < 0) { /* the next start asks again */ }
    close(out);
}

/* 1 when the section is there now, 0 when it must be read, -1 when its memory is gone too. */
static int map_section(int fd, void *to, uint64_t size, uint64_t offset)
{
    const char *dir = getenv("PRNUX_IMAGE_DIR");
    unsigned char header[HEADER], loaded[512];
    struct stat st, copy;
    struct statvfs fs;
    if (!dir || *dir != '/' || fstat(fd, &st) || !S_ISREG(st.st_mode)) return 0;
    if (real()(fd, header, sizeof(header), 0) != sizeof(header)) return 0;
    /* A program can read parts of a PE file into memory of its own. Wine has the header in front of the section. */
    uint32_t address = section_address(header, offset, size);
    if (!address || address >= (uintptr_t)to) return 0;
    struct iovec here = {loaded, sizeof(loaded)}, there = {(char *)to - address, sizeof(loaded)};
    if (process_vm_readv(getpid(), &here, 1, &there, 1, 0) != sizeof(loaded) || memcmp(header, loaded, sizeof(loaded)))
        return 0;

    char name[NAME], path[PATH_MAX];
    copy_name(name, &st, offset, size);
    if (snprintf(path, sizeof(path), "%s/%s", dir, name) >= (int)sizeof(path)) return 0;
    int in = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (in < 0) {
        if (errno == ENOENT) want(dir, fd, offset, size);
        return 0;
    }
    int done = 0;
    uint64_t length = round_up(size, PAGE);
    /* pages of a noexec file system cannot become code */
    if (!fstat(in, &copy) && S_ISREG(copy.st_mode) && copy.st_uid == geteuid() && (uint64_t)copy.st_size == length &&
        !fstatvfs(in, &fs) && !(fs.f_flag & ST_NOEXEC)) {
        done = 1;
        if (mmap(to, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, in, 0) == MAP_FAILED)
            /* a failed MAP_FIXED may have taken the old memory away */
            done = mmap(to, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED | MAP_ANONYMOUS, -1, 0)
                       == MAP_FAILED ? -1 : 0;
    }
    close(in);
    return done;
}

__attribute__((visibility("default"))) ssize_t pread(int fd, void *to, size_t size, off_t offset)
{
    if (is_copied(offset, size) && !((uintptr_t)to % PAGE)) {
        int before = errno, done = map_section(fd, to, size, offset);
        errno = done < 0 ? ENOMEM : before;
        if (done) return done < 0 ? -1 : (ssize_t)size;
    }
    return real()(fd, to, size, offset);
}
