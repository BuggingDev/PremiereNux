#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Checks image-maps/ without Wine: a made-up program is read in the way Wine reads one, with and without copies. What
# is in memory must always be what the file holds, and a copy is mapped only when it belongs to the file as it is now.
set -euo pipefail
cd "$(dirname "$0")/.."
# not /tmp: it can be mounted noexec, and its files count as shared memory
dir=${IMAGE_TMP:-${TMPDIR:-/tmp}}
# premierenux-images makes no copies where less than 8 GB would stay free
[ "$(df -Pk "$dir" | awk 'NR == 2 { print int($4 / 1048576) }')" -gt 8 ] || dir=/var/tmp
t=$(mktemp -d "$dir/image-maps.XXXXXX")
trap 'rm -rf "$t"' EXIT
CC=${CC:-cc}
fail=0
check() { # TEXT EXPECTED GOT
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
CC=$CC bash image-maps/build.sh "$t/lib" > /dev/null

# FILE SEED: sections .text (offset 0x400, not a multiple of 4096), .data (aligned), .tail (ends behind the file's end)
cat > "$t/pe.py" << 'PY'
import random, struct, sys
path, seed = sys.argv[1], int(sys.argv[2])
r = random.Random(seed)
sections = [(b'.text', 300000, 0x1000, 300032, 0x400), (b'.data', 0x50000, 0x4b000, 0x50000, 0x4a000),
            (b'.tail', 0x50000, 0x9b000, 0x50000, 0x9a200)]
head = bytearray(0x400)
head[0:2] = b'MZ'
struct.pack_into('<I', head, 60, 0x80)
struct.pack_into('<4sHHIIIHH', head, 0x80, b'PE\0\0', 0x8664, len(sections), seed, 0, 0, 240, 0x22)
struct.pack_into('<H', head, 0x98, 0x20b)
struct.pack_into('<II', head, 0x98 + 32, 4096, 512)
for i, (name, vsize, address, raw, offset) in enumerate(sections):
    struct.pack_into('<8sIIII', head, 0x98 + 240 + 40 * i, name, vsize, address, raw, offset)
data = bytearray(r.randbytes(0x9a200 + 0x50000 - 512))   # the last 512 bytes are missing
data[:0x400] = head
open(path, 'wb').write(data)
PY
cat > "$t/load.c" << 'C'
/* load FILE [HOW]: prints for each section "map" or "read", and "bad" when memory differs from the file */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
static const struct { unsigned address, offset, size; } S[] = {
    {0x1000, 0x400, 300032}, {0x4b000, 0x4a000, 0x50000}, {0x9b000, 0x9a200, 0x50000}};
#define IMAGE 0xeb000
static const char *file, *how;

static int is_mapped(const char *at)
{
    char line[4400];
    int found = 0;
    FILE *f = fopen("/proc/self/maps", "r");
    while (fgets(line, sizeof(line), f)) {
        unsigned long a, b;
        if (sscanf(line, "%lx-%lx", &a, &b) == 2 && a <= (unsigned long)at && (unsigned long)at < b)
            found = strstr(line, "/images/") != NULL;
    }
    fclose(f);
    return found;
}

static void *load(void *out)
{
    int fd = open(file, O_RDONLY);
    struct stat st;
    fstat(fd, &st);
    char *want = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    char *base = mmap(NULL, IMAGE + 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    char *text = out;
    base[IMAGE] = 'x';
    if (strcmp(how, "noheader")) if (pread(fd, base, 0x400, 0) != 0x400) abort();
    for (int i = 0; i < 3; i++) {
        char *to = base + S[i].address;
        size_t in_file = S[i].offset + S[i].size > st.st_size ? st.st_size - S[i].offset : S[i].size;
        size_t pages = (S[i].size + 4095) / 4096 * 4096;
        errno = 77;
        ssize_t n = pread(fd, to, S[i].size, S[i].offset);
        int bad = n < (ssize_t)in_file || errno != 77 || memcmp(to, want + S[i].offset, in_file);
        for (size_t k = in_file; k < pages && !bad; k++) bad = to[k] != 0;
        int mapped = is_mapped(to);
        /* what the program writes must stay in the process, and code must be able to run */
        memset(to, 0x5a, 8192);
        if (mprotect(to, pages, PROT_READ | PROT_EXEC)) bad = 1;
        text += sprintf(text, "%s%s", i ? " " : "", bad ? "bad" : mapped ? "map" : "read");
    }
    if (base[IMAGE] != 'x') strcpy(text, " overrun");
    close(fd);
    return NULL;
}

int main(int argc, char **argv)
{
    char out[8][64];
    pthread_t t[8];
    file = argv[1];
    how = argc > 2 ? argv[2] : "";
    int threads = strcmp(how, "threads") ? 1 : 8;
    for (int i = 0; i < threads; i++) pthread_create(&t[i], NULL, load, out[i]);
    for (int i = 0; i < threads; i++) pthread_join(t[i], NULL);
    for (int i = 1; i < threads; i++) if (strcmp(out[i], out[0])) { puts("threads differ"); return 1; }
    puts(out[0]);
    return 0;
}
C
"$CC" -O1 -pthread -o "$t/load" "$t/load.c"
d="$t/images"
mkdir -m 700 "$d"
load() { PRNUX_IMAGE_DIR="$d" LD_PRELOAD="$t/lib/premierenux_images.so" "$t/load" "$@"; }
make_copies() { "$t/lib/premierenux-images" "$d"; }
copies() { find "$d" -type f -name '*-*' | wc -l; }
exe="$t/a program.exe"
python3 -I "$t/pe.py" "$exe" 1
sum=$(sha256sum "$exe")

if findmnt -no OPTIONS -T "$t" 2> /dev/null | grep -qw noexec; then
    echo "SKIP image_maps: $t is on a noexec file system; set IMAGE_TMP to another folder"
    exit 0
fi
check "without the setting nothing is mapped" "read read read" "$(LD_PRELOAD="$t/lib/premierenux_images.so" "$t/load" "$exe")"
check "without copies the program is read" "read read read" "$(load "$exe")"
check "the two sections are asked for" "400 49400 $exe|9a200 50000 $exe|" "$(tr '\n' '|' < "$d/wanted")"
check "both copies are made" "images: 2 sections, 0 MB, 2 new, 0 removed" "$(make_copies)"
check "the list is used up" no "$([ -e "$d/wanted" ] && echo yes || echo no)"
check "the copies are mapped, the aligned section is not" "map read map" "$(load "$exe")"
check "writes stayed in the process" "map read map" "$(load "$exe")"
check "eight threads at once" "map read map" "$(load "$exe" threads)"
check "nothing more is asked for" no "$([ -e "$d/wanted" ] && echo yes || echo no)"
check "a reader that is not Wine gets its own memory" "read read read" "$(load "$exe" noheader)"
check "copies stay when nothing is new" "images: 2 sections, 0 MB, 0 new, 0 removed" "$(make_copies)"

# a copy of the wrong size, a link, and a folder in place of a copy
one=$(find "$d" -name '*-400-49400')
mv "$one" "$t/kept"
head -c 8192 "$t/kept" > "$one"
check "a short copy is not mapped" "read read map" "$(load "$exe")"
rm "$one"; cp "$t/kept" "$d/target"; ln -s target "$one"
check "a link is not followed" "read read map" "$(load "$exe")"
rm "$d/target"
rm "$one"; mkdir "$one"
check "a folder is not mapped" "read read map" "$(load "$exe")"
rmdir "$one"
check "a lost copy is read again" "read read map" "$(load "$exe")"
check "and made again" "images: 2 sections, 0 MB, 0 new, 0 removed" "$(make_copies)"
check "with the same content" 0 "$(cmp -s "$one" "$t/kept"; echo $?)"
head -c 8192 "$t/kept" > "$t/short"; rm "$one"; mv "$t/short" "$one"
make_copies > /dev/null
check "a short copy is replaced" "map read map" "$(load "$exe")"

# the program changes: in place with its old time, and as a new file
touch -r "$exe" "$t/time"
python3 -I "$t/pe.py" "$exe" 2
touch -r "$t/time" "$exe"
check "a changed program is read, not taken from the old copy" "read read read" "$(load "$exe")"
check "its old copies go" "images: 2 sections, 0 MB, 0 new, 2 removed" "$(make_copies)"
check "two copies are left" 2 "$(copies)"
check "the new program is mapped" "map read map" "$(load "$exe")"
rm "$exe"
check "a deleted program takes its copies away" "images: 0 sections, 0 MB, 0 new, 2 removed" "$(make_copies)"

# lines that nobody of ours wrote
python3 -I "$t/pe.py" "$exe" 1
check "the program itself was never changed" "$sum" "$(sha256sum "$exe")"
echo keep > "$t/other"
printf '%s\n' "400 49400 $t/other" "1000 50000 $exe" "600 49400 $exe" "400 49400 relative" "x" "" "400" \
    "400 ffffffffffff $exe" > "$d/wanted"
check "senseless lines are left out" "images: 0 sections, 0 MB, 0 new, 0 removed" "$(make_copies)"
check "no copy was made" 0 "$(copies)"
load "$exe" > /dev/null
exec 9< "$d"; flock 9
check "a second run waits for nobody" "" "$(make_copies 9<&-)"
exec 9<&-
check "and leaves the list" 2 "$(wc -l < "$d/wanted")"
chmod 500 "$d"
if [ "$(id -u)" != 0 ]; then
    check "a folder without write access is no error for the program" "read read read" "$(load "$exe")"
fi
chmod 700 "$d"
[ "$fail" = 0 ] && echo "image maps: passed"
exit "$fail"
