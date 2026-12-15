#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Moves empty, abandoned tool windows of Premiere behind its main window. launch_premiere.sh runs it beside Premiere.

    premiere_panels.py PID

After a menu or flyout closes (the mask tools, for example), Wine can leave Premiere's popup window on screen as a
black box ("OS_PopupWindow", "Uploading File...") that hides part of the interface and takes the clicks meant for it.
A closed notification ("Premiere recovered the latest version of projects...") leaves a wide black strip the same way.
A window of that name that stays black for more than a second, while Premiere's main window has the focus, is put
right behind the main window. Needs python-xlib; ends when the process PID ends.
"""
import select
import sys
import time
from pathlib import Path

from Xlib import X, display, error

pid = int(sys.argv[1])
proc = Path('/proc') / str(pid)
d = display.Display()
root = d.screen().root
pid_atom = d.intern_atom('_NET_WM_PID')
titles = {'OS_PopupWindow', 'Uploading File...'}
pending = {}


def owned(w):
    prop = w.get_full_property(pid_atom, X.AnyPropertyType)
    return prop and prop.value[0] == pid and (w.get_wm_class() or [''])[0].lower() == 'adobe premiere pro.exe'


def blank(w):
    """True when no colour channel is above 32 and the inside (3 pixels in from the edge) is all black."""
    g = w.get_geometry()
    flyout = 30 < g.width <= 650 and 12 < g.height <= 420
    strip = 30 < g.width <= 2400 and 12 < g.height <= 200 and g.width >= 4 * g.height  # a notification: 824 x 98 at 100 %
    if not (flyout or strip):
        return False
    image = w.get_image(0, 0, g.width, g.height, X.ZPixmap, 0xffffffff)
    if image.depth not in (24, 32):
        return False
    data, stride = image.data, len(image.data) // g.height  # 4 bytes a pixel: blue, green, red, unused
    if any(max(data[c::4]) > 32 for c in range(3)):
        return False
    for y in range(3, g.height - 3):
        row = data[y * stride + 12:y * stride + (g.width - 3) * 4]
        if any(row[c::4].count(0) != len(row[c::4]) for c in range(3)):
            return False
    return True


def inspect():
    windows = root.query_tree().children
    focus = d.get_input_focus().focus
    if not hasattr(focus, 'id') or focus not in windows or not owned(focus):
        pending.clear()
        return
    if not (focus.get_wm_name() or '').startswith('Adobe Premiere - '):
        pending.clear()
        return
    visible = set()
    for w in windows[windows.index(focus) + 1:]:
        if w.get_attributes().map_state != X.IsViewable or not owned(w) or w.get_wm_name() not in titles:
            continue
        if not blank(w):
            continue
        visible.add(w.id)
        if time.monotonic() - pending.setdefault(w.id, time.monotonic()) >= 1.2:
            print('Lowering blank', w.get_wm_name(), hex(w.id), flush=True)
            w.configure(sibling=focus, stack_mode=X.Below)
            d.sync()
            pending.pop(w.id, None)
    for k in set(pending) - visible:
        del pending[k]


root.change_attributes(event_mask=X.SubstructureNotifyMask)
d.sync()
dirty = True
last = 0.0
while proc.exists():
    # Other events for the root window (the answers to _NET_WM_PING, for one) also wake the loop; a look at least
    # every 2 s keeps a steady stream of them from putting it off for good.
    if dirty or pending or time.monotonic() - last >= 2:
        last = time.monotonic()
        try:
            inspect()
        except (error.XError, AttributeError, ValueError):
            pass
    dirty = False
    select.select([d], [], [], .65 if pending else 2)
    while d.pending_events():
        if d.next_event().type in (X.MapNotify, X.UnmapNotify, X.ConfigureNotify):
            dirty = True
    if dirty:
        time.sleep(.35)
