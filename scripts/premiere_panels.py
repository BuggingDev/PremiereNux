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
from Xlib.protocol import request

pid = int(sys.argv[1])
proc = Path('/proc') / str(pid)
d = display.Display()
root = d.screen().root
pid_atom = d.intern_atom('_NET_WM_PID')
titles = {'OS_PopupWindow', 'Uploading File...'}
pending = {}


def owned(w):
    prop = w.get_full_property(pid_atom, X.AnyPropertyType)
    return prop and len(prop.value) and prop.value[0] == pid and premiere_class(w)


def premiere_class(w):
    return (w.get_wm_class() or [''])[0].lower() == 'adobe premiere pro.exe'


def candidates(windows):
    # Ask the server for the owners in one batch. Keep titles and pixel
    # reads restricted to Premiere, even on a desktop with many windows.
    owners = [(w, request.GetProperty(display=w.display, window=w.id, delete=False,
                                      property=pid_atom, type=X.AnyPropertyType,
                                      long_offset=0, long_length=1, defer=True)) for w in windows]
    for w, owner in owners:
        try:
            owner.reply()
            if not owner.value:
                continue
            fmt, values = owner.value
            if fmt == 32 and len(values) and values[0] == pid:
                yield w
        except error.XError:
            continue  # a popup may close while the replies are on their way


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
    return black_pixels(image.data, g.width, g.height)


def black_pixels(data, width, height):
    # A lit centre pixel rules out a blank popup before scanning every row.
    # Ignore the unused byte of each BGRX pixel, even if it varies.
    size = width * height
    if len(data) != 4 * size:
        return False
    centre = 4 * ((height // 2) * width + width // 2)
    if any(data[centre:centre + 3]):
        return False
    inside = (width - 6) * (height - 6)
    for c in range(3):
        channel = data[c::4]
        zeros = channel.count(0)
        if zeros == size:
            continue
        if zeros < inside or max(channel) > 32:
            return False
        for start in range(3 * width + 3, (height - 3) * width, width):
            if channel.count(0, start, start + width - 6) != width - 6:
                return False
    return True


def inspect():
    focus = d.get_input_focus().focus
    if not hasattr(focus, 'id') or not owned(focus) or not (focus.get_wm_name() or '').startswith('Adobe Premiere - '):
        pending.clear()
        return
    windows = root.query_tree().children
    if focus not in windows:
        pending.clear()
        return
    visible = set()
    for w in candidates(windows[windows.index(focus) + 1:]):
        try:
            if w.get_attributes().map_state != X.IsViewable or not premiere_class(w):
                continue
            title = w.get_wm_name()
            if title not in titles or not blank(w):
                continue
            visible.add(w.id)
            now = time.monotonic()
            if now - pending.setdefault(w.id, now) >= 1.2:
                print('Lowering blank', title, hex(w.id), flush=True)
                w.configure(sibling=focus, stack_mode=X.Below)
                d.sync()
                pending.pop(w.id, None)
        except (error.XError, AttributeError, ValueError):
            continue
    for k in set(pending) - visible:
        del pending[k]


if __name__ == "__main__":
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
