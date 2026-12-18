#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Join Premiere effect preset files (.prfpset) into one.
Usage: join_presets.py OUTPUT FILE...
       join_presets.py --import JOB_DIR

Premiere's Import Presets takes one file. Wine's file dialog (wine-speed/comdlg32-import.patch) lets more than one
be chosen there, and runs this with a job folder: JOB_DIR/request holds the Linux paths of the chosen files, each
ended by a NUL byte, and the tool writes JOB_DIR/result, "copy<TAB>PATH" with the joined file or "error<TAB>MESSAGE".
The joined files go to $PRNUX_JOIN_OUTPUT, else to $PRNUX_HOME/joined-presets (a day later they are removed).

A preset file holds objects that refer to each other by number (ObjectID, ObjectRef): a tree, its root bin, the
Presets bin under it and the presets in that bin. The joined file is the first file with the presets of the others
added to its Presets bin, their objects numbered after the ones that are already there.
"""
import hashlib
import os
from pathlib import Path
import sys
import time
import xml.etree.ElementTree as ET


class PresetError(Exception):
    pass


def objects(root):
    return {e.get('ObjectID'): e for e in root if e.get('ObjectID') is not None}


def ref(element, tag):
    child = element.find(tag)
    return child.get('ObjectRef') if child is not None else None


def item_refs(bin_object):
    return [i.get('ObjectRef') for i in bin_object.findall('Items/Item')]


def load(path):
    data = Path(path).read_bytes()
    if b'<!DOCTYPE' in data or b'<!ENTITY' in data:
        raise PresetError('%s: not a preset file (it has a DOCTYPE)' % Path(path).name)
    try:
        root = ET.fromstring(data)
    except ET.ParseError as exc:
        raise PresetError('%s: not a preset file (%s)' % (Path(path).name, exc)) from None
    if root.tag != 'PremiereData':
        raise PresetError('%s: not a Premiere preset file' % Path(path).name)
    objs = objects(root)
    tree = objs.get(ref(root, 'Tree'))
    top = objs.get(ref(tree, 'RootBin')) if tree is not None else None
    if top is None:
        raise PresetError('%s: has no bin of presets' % Path(path).name)
    # the presets are in the Presets bin under the root bin, or in the root bin itself
    container, dropped = top, {tree.get('ObjectID'), top.get('ObjectID')}
    children = item_refs(top)
    if len(children) == 1 and objs.get(children[0]) is not None:
        only = objs[children[0]]
        if only.tag == 'BinTreeItem' and only.find('TreeItemBase/Node/Properties/'
                                                   'HandlerEffects.EffectItemTree.PresetsBin') is not None:
            container = only
            dropped.add(only.get('ObjectID'))
            data_ref = ref(only, 'TreeItemBase/Data')
            if data_ref:
                dropped.add(data_ref)
    if container.find('Items') is None:
        raise PresetError('%s: has no bin of presets' % Path(path).name)
    for e in root.iter():
        for key in ('ObjectID', 'ObjectRef'):
            if e.get(key) is not None and not e.get(key).isdigit():
                raise PresetError('%s: has an object number that is not a number' % Path(path).name)
    return root, container, dropped


def join(paths):
    base, base_bin, _ = load(paths[0])
    items = base_bin.find('Items')
    count = len(items.findall('Item'))
    last = max(int(i) for i in objects(base))
    uids = {e.get('ObjectUID') for e in base if e.get('ObjectUID')}
    tail = base[-1].tail if len(base) else '\n'
    for path in paths[1:]:
        root, container, dropped = load(path)
        numbers = {}
        for e in root:
            if e.get('ObjectID') is not None and e.get('ObjectID') not in dropped:
                numbers[e.get('ObjectID')] = str(last + len(numbers) + 1)
        for e in root:
            if e.get('ObjectID') in dropped:
                continue
            if e.get('ObjectUID'):
                if e.get('ObjectUID') in uids:
                    continue
                uids.add(e.get('ObjectUID'))
            elif e.get('ObjectID') is None:
                continue
            for sub in e.iter():
                for key in ('ObjectID', 'ObjectRef'):
                    if sub.get(key) is not None and sub.get(key) in numbers:
                        sub.set(key, numbers[sub.get(key)])
            e.tail = tail
            base.append(e)
        for old in item_refs(container):
            if old in numbers:
                item = ET.SubElement(items, 'Item', {'Index': str(count), 'ObjectRef': numbers[old]})
                item.tail = items[0].tail if len(items) else '\n'
                count += 1
        last += len(numbers)
    return b'<?xml version="1.0" encoding="UTF-8"?>\n' + ET.tostring(base, encoding='utf-8') + b'\n', count


def output_folder():
    home = os.environ.get('PRNUX_HOME') or os.path.join(os.path.expanduser('~'), '.local/share/premierenux')
    folder = Path(os.environ.get('PRNUX_JOIN_OUTPUT') or os.path.join(home, 'joined-presets'))
    folder.mkdir(parents=True, exist_ok=True)
    now = time.time()
    for old in folder.glob('*.prfpset'):
        try:
            if now - old.stat().st_mtime > 86400:
                old.unlink()
        except OSError:
            pass
    return folder


def write_atomic(path, data):
    tmp = path.with_name('.' + path.name)
    tmp.write_bytes(data)
    os.replace(tmp, path)


def serve_import(job):
    job = Path(job)
    paths = [os.fsdecode(n) for n in (job / 'request').read_bytes().split(b'\0') if n]
    try:
        write_atomic(job / 'status', ('0\t0\tJoining %d preset files' % len(paths)).encode())
        data, count = join(paths)
        out = output_folder() / ('%d presets %s.prfpset' % (count, hashlib.sha1(data).hexdigest()[:10]))
        write_atomic(out, data)
        line = b'copy\t' + os.fsencode(out)
    except Exception as exc:  # the dialog waits for an answer
        message = ' '.join(str(exc).split())[:300] or type(exc).__name__
        print('join_presets: %s' % message, file=sys.stderr)
        line = b'error\t' + message.encode('utf-8', 'replace')
    try:
        write_atomic(job / 'result', line + b'\n')
    except OSError:
        pass  # the dialog went away


if __name__ == '__main__':
    args = sys.argv[1:]
    if args[:1] == ['--import'] and len(args) == 2:
        serve_import(args[1])
        sys.exit(0)
    if len(args) < 2:
        sys.exit(__doc__)
    try:
        data, count = join(args[1:])
        write_atomic(Path(args[0]), data)
    except (OSError, PresetError) as exc:
        sys.exit('join_presets: %s' % exc)
    print('%s: %d presets' % (args[0], count))
