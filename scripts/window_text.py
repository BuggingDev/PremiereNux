#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Makes GetWindowTextA of a built 64-bit user32.dll of Wine give an empty text for a handle that is no window, as
Windows does, in place of the text that an earlier call left in the heap.

    window_text.py USER32_DLL
    window_text.py --show USER32_DLL     prints "fixed" or "stock", changes nothing

For a window of another process, and for a handle that is no window (0 among them), Wine's GetWindowTextA takes a
buffer from the heap, lets NtUserInternalGetWindowText fill it and converts it. For a handle that is no window that
function returns 0 and leaves the buffer as it was, so GetWindowTextA returns what the last heap block of that size
held: often the text of the window that the same thread read last. Sapphire's plug-ins show a box while a tool of
theirs (the Preset Browser) is open and find it again by its title in a WH_CBT hook. When the tool comes to the front,
Wine calls that hook with HCBT_ACTIVATE for no window (handle 0); the stale text matches the box's title, the plug-in
takes 0 for its box and stops looking for the tool's answer, and Premiere and the tool wait for each other.

The change writes an empty text into the buffer before the call. The code that gcc made of dlls/user32/win.c loads
the count for the call once more from the stack ('mov N(%rsp),%r8d', 44 8b 84 24 N), where the function keeps it in
%edi as well ('movslq N(%rsp),%rdi'); 'mov %edi,%r8d; movw $0,(%rax)' (41 89 f8 66 c7 00 00 00), %rax being the
buffer that HeapAlloc returned, takes the same 8 bytes. Nothing else changes (the loader does not check the PE
checksum, which in Wine's own DLLs does not match their content anyway). The file is written anew and renamed over
the old one, so a running Wine keeps the one it has open. Exit status 1 when the code is not found.
"""
import os
import struct
import sys

OLD_LOAD = b'\x44\x8b\x84\x24'          # mov disp32(%rsp),%r8d
NEW_CODE = b'\x41\x89\xf8\x66\xc7\x00\x00\x00'  # mov %edi,%r8d; movw $0,(%rax)


class Pe:
    """the parts of a PE32+ file that the change needs"""

    def __init__(self, data):
        if data[:2] != b'MZ':
            raise ValueError('not a PE file')
        pe, = struct.unpack_from('<I', data, 0x3c)
        if data[pe:pe + 4] != b'PE\0\0':
            raise ValueError('not a PE file')
        machine, nsec = struct.unpack_from('<HH', data, pe + 4)
        optsz, = struct.unpack_from('<H', data, pe + 20)
        opt = pe + 24
        if machine != 0x8664 or struct.unpack_from('<H', data, opt)[0] != 0x20b:
            raise ValueError('not a 64-bit PE file')
        self.data = data
        ndirs, = struct.unpack_from('<I', data, opt + 108)
        self.dirs = [struct.unpack_from('<II', data, opt + 112 + 8 * i) for i in range(min(ndirs, 16))]
        self.sections = [struct.unpack_from('<8sIIII', data, opt + optsz + 40 * i)[1:] for i in range(nsec)]

    def offset(self, rva):
        for vsize, va, rawsize, raw in self.sections:
            if va <= rva < va + max(vsize, rawsize) and rva - va < rawsize:
                return raw + rva - va
        raise ValueError(f'address {rva:#x} is not in the file')

    def cstr(self, rva):
        at = self.offset(rva)
        return bytes(self.data[at:self.data.index(b'\0', at)])

    def export(self, name):
        """the address (RVA) of an exported function"""
        rva, size = self.dirs[0]
        if not size:
            return None
        nfuncs, nnames, funcs, names, ordinals = struct.unpack_from('<IIIII', self.data, self.offset(rva) + 20)
        for i in range(nnames):
            if self.cstr(struct.unpack_from('<I', self.data, self.offset(names) + 4 * i)[0]) == name:
                index, = struct.unpack_from('<H', self.data, self.offset(ordinals) + 2 * i)
                return struct.unpack_from('<I', self.data, self.offset(funcs) + 4 * index)[0] if index < nfuncs else None
        return None

    def import_slot(self, dll, name):
        """the address (RVA) of the import address table entry of DLL!NAME"""
        rva, size = self.dirs[1]
        if not size:
            return None
        at = self.offset(rva)
        while True:
            lookup, _, _, dll_name, slots = struct.unpack_from('<IIIII', self.data, at)
            if not dll_name:
                return None
            if self.cstr(dll_name).lower() == dll.lower():
                table = self.offset(lookup or slots)
                for i in range(1 << 16):
                    entry, = struct.unpack_from('<Q', self.data, table + 8 * i)
                    if not entry:
                        break
                    if not entry >> 63 and self.cstr((entry & 0x7fffffff) + 2) == name:
                        return slots + 8 * i
            at += 20

    def function_end(self, rva):
        """the end of the function that starts at RVA, from the exception table (.pdata)"""
        table, size = self.dirs[3]
        at = self.offset(table)
        for i in range(size // 12):
            begin, end, _ = struct.unpack_from('<III', self.data, at + 12 * i)
            if begin == rva:
                return end
        return None


def find_site(pe):
    """(file offset of the 8 bytes, True when they are changed already); raises ValueError when not found"""
    start = pe.export(b'GetWindowTextA')
    call = pe.import_slot(b'win32u.dll', b'NtUserInternalGetWindowText')
    if start is None or call is None:
        raise ValueError('no GetWindowTextA, or it does not call NtUserInternalGetWindowText')
    end = pe.function_end(start) or start + 0x400
    code = bytes(pe.data[pe.offset(start):pe.offset(start) + end - start])
    sites = []
    # 'mov %rax,%rbx; test %rax,%rax; je ...' after HeapAlloc, the count into %r8d (8 bytes), the window into %rcx
    # ('mov N(%rsp),%rcx'), the buffer into %rdx ('mov %rax,%rdx'), and the call of NtUserInternalGetWindowText
    i = code.find(b'\x48\x89\xc3\x48\x85\xc0\x74')
    while i != -1 and i + 33 <= len(code):
        load = code[i + 8:i + 16]
        tail = code[i + 16:i + 33]
        if tail[:4] == b'\x48\x8b\x8c\x24' and tail[8:13] == b'\x48\x89\xc2\xff\x15':
            rel, = struct.unpack_from('<i', tail, 13)
            if start + i + 33 + rel == call:
                if load == NEW_CODE:
                    sites.append((i + 8, True))
                elif load[:4] == OLD_LOAD:
                    # the count was kept at that place on the stack, and %rdi got it from there
                    spill = b'\x44\x89\x84\x24' + load[4:]
                    keep = b'\x48\x63\xbc\x24' + load[4:]
                    if spill in code[:i] and keep in code[:i]:
                        sites.append((i + 8, False))
        i = code.find(b'\x48\x89\xc3\x48\x85\xc0\x74', i + 1)
    if len(sites) != 1:
        raise ValueError('the code of GetWindowTextA is not the one this script knows')
    at, done = sites[0]
    return pe.offset(start) + at, done


def main():
    args = sys.argv[1:]
    show = args[:1] == ['--show']
    if show:
        args = args[1:]
    if len(args) != 1:
        sys.exit(__doc__.split('\n\n')[1])
    path = args[0]
    with open(path, 'rb') as f:
        data = bytearray(f.read())
    try:
        pe = Pe(data)
        at, done = find_site(pe)
    except (ValueError, struct.error) as e:
        print(f'{path}: {e}; left alone', file=sys.stderr)
        sys.exit(1)
    if show:
        print('fixed' if done else 'stock')
        return
    if done:
        print(f'{path}: GetWindowTextA gives an empty text for a handle that is no window already')
        return
    data[at:at + 8] = NEW_CODE
    tmp = f'{path}.window-text-{os.getpid()}'
    with open(tmp, 'wb') as f:
        f.write(data)
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
    os.replace(tmp, path)
    print(f'{path}: GetWindowTextA gives an empty text for a handle that is no window')


if __name__ == '__main__':
    main()
