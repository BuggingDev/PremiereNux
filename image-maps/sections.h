/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * What premierenux_images.so and premierenux-images agree on: which reads are sections of a PE file, and the name of
 * the copy of one. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define PAGE 4096u
#define SMALLEST (256u << 10) /* a smaller section is not worth a file */
#define HEADER 4096
#define NAME 160

static uint32_t get32(const unsigned char *p)
{
    uint32_t n;
    memcpy(&n, p, 4);
    return n;
}

static uint64_t round_up(uint64_t n, uint64_t to)
{
    return (n + to - 1) / to * to;
}

/* Wine maps a section whose place in the file is a multiple of the page size, and copies any other one. */
static int is_copied(uint64_t offset, uint64_t size)
{
    return size >= SMALLEST && size < 1ull << 32 && !(offset % 512) && offset % PAGE;
}

/* The address, within the image, of the section that Wine reads with this offset and size (map_image_into_view in
 * dlls/ntdll/unix/virtual.c); 0 when the file has none. */
static uint32_t section_address(const unsigned char header[HEADER], uint64_t offset, uint64_t size)
{
    uint32_t nt = get32(header + 60);
    if (memcmp(header, "MZ", 2) || nt > HEADER - 264 || memcmp(header + nt, "PE\0", 4)) return 0;
    unsigned count = header[nt + 6] | header[nt + 7] << 8, optional = header[nt + 20] | header[nt + 21] << 8;
    uint32_t align = get32(header + nt + 56);
    if (align < PAGE || align & (align - 1)) return 0;
    for (unsigned i = 0; i < count; i++) {
        uint64_t at = nt + 24 + optional + 40ull * i;
        if (at + 40 > HEADER) return 0;
        const unsigned char *s = header + at;
        uint64_t virtual_size = get32(s + 8), raw_size = get32(s + 16), raw = get32(s + 20);
        uint64_t start = raw & ~511ull, length = round_up((raw & 511) + raw_size, 512);
        uint64_t most = round_up(virtual_size ? virtual_size : raw_size, align);
        if (length > most) length = most;
        if (start == offset && length == size) return get32(s + 12);
    }
    return 0;
}

/* The name changes with the file, so an old copy is never taken for a new version. */
static void copy_name(char name[NAME], const struct stat *st, uint64_t offset, uint64_t size)
{
    snprintf(name, NAME, "%llx-%llx-%llx-%llx.%lx-%llx.%lx-%llx-%llx", (unsigned long long)st->st_dev,
             (unsigned long long)st->st_ino, (unsigned long long)st->st_size, (unsigned long long)st->st_mtim.tv_sec,
             st->st_mtim.tv_nsec, (unsigned long long)st->st_ctim.tv_sec, st->st_ctim.tv_nsec,
             (unsigned long long)offset, (unsigned long long)size);
}
