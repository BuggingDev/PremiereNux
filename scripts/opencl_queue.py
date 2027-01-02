#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2027 PremiereNux contributors
"""Adds clCreateCommandQueueWithProperties to a built 64-bit opencl.dll of Wine.

    opencl_queue.py OPENCL_DLL
    opencl_queue.py --show OPENCL_DLL     prints "fixed" or "stock", changes nothing

Wine's opencl.dll has the functions of OpenCL 1.2. Premiere takes an OpenCL device from version 2.0 on and makes its
queue with clCreateCommandQueueWithProperties, the only function of its OpenCL imports that Wine lacks, and
GPUSniffer.exe and Premiere's OpenCL renderer end at that call.

The new name leads to the code of clCreateCommandQueue. Both functions take a context, a device, 64 bits and a pointer
for the error, and Wine hands these on unchanged. The 64 bits are flags in one and a pointer to a list in the other;
premierenux_opencl.so (opencl/), which Premiere runs with, tells them apart and calls the right Linux function. Without
it the driver refuses the pointer as unknown flags (CL_INVALID_VALUE).

Only the export table changes: the name lists, one entry longer, go into the unused end of its last page. The file is
written anew and renamed over the old one, so a running Wine keeps the one it has open. Exit status 1 when the DLL is
not one that this script knows.
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from window_text import Pe  # noqa: E402

OLD = b'clCreateCommandQueue'
NEW = b'clCreateCommandQueueWithProperties'


def add_export(data):
    """True when DATA (a bytearray) was changed, False when it has the function; raises ValueError"""
    pe = Pe(data)
    if pe.export(NEW) is not None:
        return False
    if pe.export(OLD) is None:
        raise ValueError('no clCreateCommandQueue')
    rva, size = pe.dirs[0]
    head = pe.offset(rva)
    nnames, _, names, ordinals = struct.unpack_from('<IIII', data, head + 24)
    name_list = list(struct.unpack_from(f'<{nnames}I', data, pe.offset(names)))
    ordinal_list = list(struct.unpack_from(f'<{nnames}H', data, pe.offset(ordinals)))
    texts = [pe.cstr(n) for n in name_list]
    if texts != sorted(texts):
        raise ValueError('the export names are not in order')
    # the section that holds the table, and the free bytes after it
    head_pe, = struct.unpack_from('<I', data, 0x3c)
    table = head_pe + 24 + struct.unpack_from('<H', data, head_pe + 20)[0]
    for i, (vsize, va, rawsize, raw) in enumerate(pe.sections):
        if va <= rva < va + vsize:
            break
    else:
        raise ValueError('no section holds the export table')
    start = (vsize + 3) & ~3
    at = texts.index(OLD)
    place = sum(t < NEW for t in texts)
    name_list.insert(place, va + start)
    ordinal_list.insert(place, ordinal_list[at])
    text = NEW + b'\0' * (4 - len(NEW) % 4)
    new_names = start + len(text)
    new_ordinals = new_names + 4 * len(name_list)
    block = text + struct.pack(f'<{nnames + 1}I', *name_list) + struct.pack(f'<{nnames + 1}H', *ordinal_list)
    end = start + len(block)
    if end > rawsize or any(data[raw + vsize:raw + end]):
        raise ValueError('no room after the export table')
    data[raw + start:raw + end] = block
    struct.pack_into('<I', data, head + 24, nnames + 1)
    struct.pack_into('<II', data, head + 32, va + new_names, va + new_ordinals)
    struct.pack_into('<I', data, table + 40 * i + 8, end)
    struct.pack_into('<I', data, head_pe + 24 + 112 + 4, va + end - rva)
    if Pe(data).export(NEW) != Pe(data).export(OLD):
        raise ValueError('the changed table does not lead to clCreateCommandQueue')
    return True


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
        changed = add_export(data)
    except (ValueError, IndexError, struct.error) as e:
        print(f'{path}: {e}; left alone', file=sys.stderr)
        sys.exit(1)
    if show:
        print('stock' if changed else 'fixed')
        return
    if not changed:
        print(f'{path}: has clCreateCommandQueueWithProperties already')
        return
    tmp = f'{path}.opencl-queue-{os.getpid()}'
    with open(tmp, 'wb') as f:
        f.write(data)
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
    os.replace(tmp, path)
    print(f'{path}: clCreateCommandQueueWithProperties added')


if __name__ == '__main__':
    main()
