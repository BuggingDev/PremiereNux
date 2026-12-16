#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Raises the number of unused fonts that Wine keeps in a built win32u.so (UNUSED_CACHE_SIZE in dlls/win32u/font.c)
from 10 to SIZE (11 to 127, default 64).

    font_cache.py WIN32U_SO [SIZE]
    font_cache.py --show WIN32U_SO      prints the number of unused fonts that Wine keeps, changes nothing

Premiere Pro's interface uses more than ten fonts at a time (sizes of Tahoma, each also with a set width), so with ten
Wine freed fonts and loaded them again on every redraw: 2300 times a second during playback, FreeType opening the face
and running its hinting program each time. Wine compares the count of unused fonts with the constant wherever the
compiler put release_gdi_font: 'mov unused_font_count(%rip),%eax; cmp $10,%eax' (8b 05 rel32 83 f8 0a). The symbol
table tells where unused_font_count is, and each such compare gets the new constant. The file is written anew and
renamed over the old one, so a running Wine keeps the one it has. Exit status 1 when no compare is found.
"""
import os
import struct
import sys


def symbol(data, name):
    """the value of a symbol in the symbol table of a 64-bit ELF file (.symtab, else .dynsym), or None"""
    shoff, = struct.unpack_from('<Q', data, 0x28)
    shentsize, shnum = struct.unpack_from('<HH', data, 0x3a)
    sections = [struct.unpack_from('<IIQQQQIIQQ', data, shoff + i * shentsize) for i in range(shnum)]
    for kind in (2, 11):  # SHT_SYMTAB, SHT_DYNSYM
        for sh in sections:
            if sh[1] != kind:
                continue
            strings = sections[sh[6]][4]
            for off in range(sh[4], sh[4] + sh[5], 24):
                st_name, = struct.unpack_from('<I', data, off)
                st_value, = struct.unpack_from('<Q', data, off + 8)
                if data[strings + st_name:data.index(b'\0', strings + st_name)] == name:
                    return st_value
    return None


def loads(data):
    """(file offset, size, address) of each PT_LOAD segment"""
    phoff, = struct.unpack_from('<Q', data, 0x20)
    phentsize, phnum = struct.unpack_from('<HH', data, 0x36)
    out = []
    for i in range(phnum):
        p_type, _, p_offset, p_vaddr, _, p_filesz = struct.unpack_from('<IIQQQQ', data, phoff + i * phentsize)
        if p_type == 1:
            out.append((p_offset, p_filesz, p_vaddr))
    return out


def compares(data):
    """file offsets of the constants in 'mov unused_font_count(%rip),%eax; cmp $imm8,%eax'"""
    counter = symbol(data, b'unused_font_count')
    if counter is None:
        return []
    sites = []
    for off, size, vaddr in loads(data):
        i = data.find(b'\x8b\x05', off, off + size)
        while i != -1 and i + 9 <= off + size:
            rel, = struct.unpack_from('<i', data, i + 2)
            if vaddr + (i + 6 - off) + rel == counter and data[i + 6:i + 8] == b'\x83\xf8':
                sites.append(i + 8)
            i = data.find(b'\x8b\x05', i + 1, off + size)
    return sites


def main():
    args = sys.argv[1:]
    show = args[:1] == ['--show']
    if show:
        args = args[1:]
    if len(args) not in (1, 2) or (show and len(args) != 1):
        sys.exit(__doc__.split('\n\n')[1])
    path = args[0]
    size = int(args[1]) if len(args) == 2 else 64
    if not 10 < size < 128:
        sys.exit('SIZE must be from 11 to 127')
    with open(path, 'rb') as f:
        data = bytearray(f.read())
    if data[:6] != b'\x7fELF\x02\x01':
        sys.exit(f'{path}: not a 64-bit little-endian ELF file')
    sites = compares(data)
    if not sites:
        print(f'{path}: no compare with unused_font_count found; left alone', file=sys.stderr)
        sys.exit(1)
    if show:
        print(min(data[s] for s in sites))
        return
    if all(data[s] == size for s in sites):
        print(f'{path}: Wine keeps {size} unused fonts already')
        return
    old = sorted({data[s] for s in sites})
    for s in sites:
        data[s] = size
    tmp = f'{path}.font-cache-{os.getpid()}'
    with open(tmp, 'wb') as f:
        f.write(data)
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
    os.replace(tmp, path)
    print(f'{path}: Wine keeps {size} unused fonts (was {", ".join(map(str, old))}; {len(sites)} places)')


if __name__ == '__main__':
    main()
