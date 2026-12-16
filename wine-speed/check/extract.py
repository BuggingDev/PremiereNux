#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-2.1-or-later
"""extract.py OUT.h  FILE:NAME[:NEWNAME] ...  copies top-level C functions (or inline helpers) out of source files."""
import re
import sys

out = open(sys.argv[1], 'w')
for spec in sys.argv[2:]:
    path, name, *new = spec.split(':')
    lines = open(path).read().split('\n')
    start = None
    for i, l in enumerate(lines):
        if re.match(r'^(static |GpStatus |ARGB |BOOL |int |INT |void )', l) and re.search(r'\b' + re.escape(name) + r'\(', l) \
                and not l.rstrip().endswith(';'):
            start = i
            break
    assert start is not None, spec
    end = start
    while lines[end] != '}':
        end += 1
    text = '\n'.join(lines[start:end + 1])
    if new:
        text = re.sub(r'\b' + re.escape(name) + r'\(', new[0] + '(', text, count=1)
    out.write(f'/* {path.split("/")[-3]}/{path.split("/")[-1]}: {name} */\n{text}\n\n')
out.close()
