#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Join Premiere effect preset files (.prfpset) into one.
Usage: join_presets.py OUTPUT FILE...
       join_presets.py --import JOB_DIR

Premiere's Import Presets takes one file. Wine's file dialog (wine-speed/comdlg32-import.patch) lets more than one
be chosen there, and runs this with a job folder: JOB_DIR/request holds the Linux paths of the chosen files, each
ended by a NUL byte, and the tool writes JOB_DIR/result: "same" (one file that Premiere can take as it is),
"copy<TAB>PATH" with the joined file, "none<TAB>MESSAGE" (Premiere has all of them) or "error<TAB>MESSAGE", and after
"copy" a line "note<TAB>MESSAGE" for the user when presets were left out. The joined files go to $PRNUX_JOIN_OUTPUT,
else to $PRNUX_HOME/joined-presets (a day later they are removed).

Presets that Premiere has already (the same MZ.EffectPresets.PresetUID in its "Effect Presets and Custom
Items.prfpset", see preset_store, or for a preset without one the same name, effects and settings, see Seen) are left
out, as are repeats among the chosen files: Premiere would add them again, as "name_1".

A preset file holds objects that refer to each other by number (ObjectID, ObjectRef): a tree, its root bin, the
Presets bin under it and the presets in that bin. The joined file is the first file with the presets of the others
added to its Presets bin, their objects numbered after the ones that are already there.
"""
import collections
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


def preset_uid(item):
    return item.findtext('TreeItemBase/Node/Properties/MZ.EffectPresets.PresetUID')


class Seen:
    """Presets that are there already. One with a PresetUID is known by it. One without is known by its name, the
    effects that it holds and its parameters' values and keyframes: Premiere keeps its own copy of a preset in a newer
    layout, its parameters in another order and with some added, so a preset counts as there when Premiere's copy has
    the same name and effects and every parameter of it."""

    def __init__(self):
        self.uids = set()
        self.others = {}

    @staticmethod
    def describe(objs, item):
        uid = preset_uid(item)
        if uid:
            return uid, None, None
        effects, params = [], collections.Counter()
        reached, todo = set(), [item]
        while todo:
            for sub in todo.pop(0).iter():
                r = sub.get('ObjectRef')
                if r is not None and r not in reached and r in objs:
                    reached.add(r)
                    o = objs[r]
                    todo.append(o)
                    if o.find('MatchName') is not None:
                        effects.append(o.findtext('MatchName') or '')
                    if o.find('ParameterID') is not None:
                        params[tuple((o.findtext(t) or '').strip() for t in
                                     ('ParameterID', 'CurrentValue', 'StartKeyframe', 'Keyframes'))] += 1
        return None, ((item.findtext('TreeItemBase/Name') or '').strip(), tuple(sorted(effects))), params

    def has(self, objs, item):
        uid, key, params = self.describe(objs, item)
        if uid:
            return uid in self.uids
        return any(all(there[p] >= n for p, n in params.items()) for there in self.others.get(key, ()))

    def add(self, objs, item):
        uid, key, params = self.describe(objs, item)
        if uid:
            self.uids.add(uid)
        else:
            self.others.setdefault(key, []).append(params)


def set_items(bin_object, refs):
    items = bin_object.find('Items')
    old = items.findall('Item')
    tail = old[0].tail if old else '\n'
    last_tail = old[-1].tail if old else items.text
    for item in old:
        items.remove(item)
    for i, r in enumerate(refs):
        item = ET.SubElement(items, 'Item', {'Index': str(i), 'ObjectRef': r})
        item.tail = tail if i < len(refs) - 1 else last_tail


def keep_items(objs, refs, known, skipped):
    """The items of a bin that stay: presets that are not in known (Premiere's and those of the files before), and the
    folders (bins) that keep any of theirs; the presets that stay are added to known. Returns the references and the
    number of presets."""
    kept, count = [], 0
    for r in refs:
        o = objs.get(r)
        if o is None:
            continue
        if o.tag == 'BinTreeItem':
            inner, n = keep_items(objs, item_refs(o), known, skipped)
            if inner:
                set_items(o, inner)
                kept.append(r)
                count += n
            continue
        if known.has(objs, o):
            skipped.append((o.findtext('TreeItemBase/Name') or '').strip() or '?')
            continue
        known.add(objs, o)
        kept.append(r)
        count += 1
    return kept, count


def prune(root):
    """Removes the objects that nothing refers to any more (those of the presets left out)."""
    objs = objects(root)
    todo = [e for e in root if e.get('ObjectID') is None]
    reached = set()
    while todo:
        for sub in todo.pop().iter():
            r = sub.get('ObjectRef')
            if r is not None and r not in reached and r in objs:
                reached.add(r)
                todo.append(objs[r])
    for oid, e in objs.items():
        if oid not in reached:
            root.remove(e)


class AllKnown(PresetError):
    pass


def join(paths, known=None):
    """One preset file of the given ones. Returns its bytes, the number of presets in it and the names of the presets
    left out because Premiere (known) or an earlier file has them."""
    known = known or Seen()
    skipped = []
    base, base_bin, _ = load(paths[0])
    base_objs = objects(base)
    kept, count = keep_items(base_objs, item_refs(base_bin), known, skipped)
    set_items(base_bin, kept)
    last = max(int(i) for i in base_objs)
    uids = {e.get('ObjectUID') for e in base if e.get('ObjectUID')}
    tail = base[-1].tail if len(base) else '\n'
    for path in paths[1:]:
        root, container, dropped = load(path)
        kept, n = keep_items(objects(root), item_refs(container), known, skipped)
        if not kept:
            continue
        numbers = {}
        for e in root:
            if e.get('ObjectID') is not None and e.get('ObjectID') not in dropped:
                numbers[e.get('ObjectID')] = str(last + len(numbers) + 1)
        for e in list(root):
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
        set_items(base_bin, item_refs(base_bin) + [numbers[r] for r in kept])
        count += n
        last += len(numbers)
    if not count:
        names = ', '.join(skipped[:10]) + (', ...' if len(skipped) > 10 else '')
        raise AllKnown('The chosen preset is in the Presets bin already: %s' % names if len(skipped) == 1 else
                       'All %d chosen presets are in the Presets bin already: %s' % (len(skipped), names))
    prune(base)
    return b'<?xml version="1.0" encoding="UTF-8"?>\n' + ET.tostring(base, encoding='utf-8') + b'\n', count, skipped


def preset_store():
    """Premiere's own preset file, where it keeps the presets of the Presets bin: PRNUX_PRESET_STORE ("none" for no
    check), else the newest one in the prefix's or the home folder's Documents."""
    if 'PRNUX_PRESET_STORE' in os.environ:
        store = os.environ['PRNUX_PRESET_STORE']
        return Path(store) if store and store != 'none' else None
    tail = 'Adobe/Premiere Pro/*/Profile-*/Effect Presets and Custom Items.prfpset'
    found = []
    prefix = os.environ.get('WINEPREFIX') or os.path.join(os.environ.get('PRNUX_HOME', ''), 'wineprefix')
    for documents in list(Path(prefix, 'drive_c', 'users').glob('*/Documents')) + [Path.home() / 'Documents']:
        found += documents.glob(tail)
    found = [f for f in found if f.is_file()]
    return max(found, key=lambda f: f.stat().st_mtime) if found else None


def known_presets():
    known = Seen()
    store = preset_store()
    if store is None:
        return known
    try:
        data = store.read_bytes()
        if b'<!DOCTYPE' in data or b'<!ENTITY' in data:
            return known
        root = ET.fromstring(data)
    except (OSError, ET.ParseError):
        return known
    objs = {e.get('ObjectID'): e for e in root.iter() if e.get('ObjectID') is not None}
    for item in root.iter('TreeItem'):
        if item.find('TreeItemBase/Node/Properties') is not None or item.find('TreeItemBase/Data') is not None:
            known.add(objs, item)
    return known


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
    lines = []
    try:
        write_atomic(job / 'status', ('0\t0\tJoining %d preset files' % len(paths)).encode())
        data, count, skipped = join(paths, known_presets())
        if len(paths) == 1 and not skipped:
            lines.append(b'same')
        else:
            out = output_folder() / ('%d presets %s.prfpset' % (count, hashlib.sha1(data).hexdigest()[:10]))
            write_atomic(out, data)
            lines.append(b'copy\t' + os.fsencode(out))
        if skipped:
            names = ', '.join(skipped[:10]) + (', ...' if len(skipped) > 10 else '')
            note = ('1 of the chosen presets is in the Presets bin already and was left out: %s' % names
                    if len(skipped) == 1 else
                    '%d of the chosen presets are in the Presets bin already and were left out: %s'
                    % (len(skipped), names))
            lines.append(b'note\t' + ' '.join(note.split()).encode('utf-8', 'replace'))
    except Exception as exc:  # the dialog waits for an answer
        message = ' '.join(str(exc).split())[:500] or type(exc).__name__
        if not isinstance(exc, AllKnown):
            print('join_presets: %s' % message, file=sys.stderr)
        lines = [(b'none\t' if isinstance(exc, AllKnown) else b'error\t') + message.encode('utf-8', 'replace')]
    try:
        write_atomic(job / 'result', b''.join(line + b'\n' for line in lines))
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
        data, count, skipped = join(args[1:], known_presets())
        write_atomic(Path(args[0]), data)
    except (OSError, PresetError) as exc:
        sys.exit('join_presets: %s' % exc)
    print('%s: %d presets' % (args[0], count) + ('; left out, as they are there already: %s' % ', '.join(skipped)
                                                  if skipped else ''))
