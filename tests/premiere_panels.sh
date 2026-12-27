#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Only generated windows on an isolated X server.
set -eu
cd "$(dirname "$0")/.."
if ! command -v xvfb-run >/dev/null || ! command -v xauth >/dev/null || ! python3 -I -c 'import Xlib' 2>/dev/null; then
    echo "premiere panels: skipped (needs Xvfb, xauth and python-xlib)"
    exit 0
fi
xvfb-run -a -s '-screen 0 800x600x24 -nolisten tcp' python3 -IB - "$$" <<'PY'
from pathlib import Path
import sys
from Xlib import X, Xatom
sys.path.insert(0, str(Path('scripts').resolve()))
import premiere_panels as panel

# Ignore padding bytes. A single lit pixel inside, or a border brighter
# than 32, must keep a real popup in front of Premiere.
w, h = 151, 63
dark = bytearray(b'\0\0\0\xff' * (w*h))
assert panel.black_pixels(dark, w, h)
assert not panel.black_pixels(dark[:-4], w, h)
for c in range(3):
    for x, y in ((0, 0), (2, h-4), (w-3, 3), (w-1, h-1)):
        data = dark.copy()
        pos = (y*w+x)*4+c
        data[pos] = 32
        assert panel.black_pixels(data, w, h)
        data[pos] = 33
        assert not panel.black_pixels(data, w, h)
    for x, y in ((3, 3), (w-4, h-4), (w//2, h//2)):
        data = dark.copy()
        data[(y*w+x)*4+c] = 1
        assert not panel.black_pixels(data, w, h)

def window(x, title='OS_PopupWindow', owner=panel.pid, color=0):
    win = panel.root.create_window(x, 5, 100, 70, 0, X.CopyFromParent, X.InputOutput, X.CopyFromParent,
                                   background_pixel=color)
    win.set_wm_class('Adobe Premiere Pro.exe', 'Wine')
    win.set_wm_name(title)
    if owner:
        win.change_property(panel.pid_atom, Xatom.CARDINAL, 32, [owner])
    win.map()
    return win

main = window(0, 'Adobe Premiere - Demo.prproj')
blank = window(110)
visible = window(220, color=0x101010)
foreign = window(330, owner=panel.pid+1)
missing = window(440, owner=None)
hidden = window(550)
hidden.unmap()
closed = window(660)
closed.destroy()
main.set_input_focus(X.RevertToParent, X.CurrentTime)
panel.d.sync()
assert list(panel.candidates([closed, missing, foreign, blank])) == [blank]
panel.inspect()
assert set(panel.pending) == {blank.id}
panel.pending[blank.id] -= 2
panel.inspect()
stack = panel.root.query_tree().children
assert stack.index(blank) < stack.index(main)
assert all(stack.index(main) < stack.index(x) for x in [visible, foreign, missing])
assert not panel.pending
panel.d.close()
print('premiere panels: passed')
PY

if ! command -v cc >/dev/null || ! pkg-config --exists xcb 2>/dev/null; then
    echo "native panels: skipped (needs cc and libxcb headers)"
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
bash x11-panels/build.sh "$tmp/panels"
for options in '' '-extension DAMAGE'; do
xvfb-run -a -s "-screen 0 1200x900x24 -nolisten tcp $options" python3 -IB - "$tmp/panels" <<'PY'
import os
import subprocess
import sys
import time
from Xlib import X, Xatom, display

d = display.Display()
root = d.screen().root
atom = d.intern_atom('_NET_WM_PID')
def make(x, y, title='OS_PopupWindow', pid=os.getpid(), cls='Adobe Premiere Pro.exe',
         size=(100, 70), color=0, parent=root):
    w = parent.create_window(x, y, *size, 0, X.CopyFromParent, X.InputOutput, X.CopyFromParent,
                             background_pixel=color)
    w.set_wm_class(cls, 'Wine')
    w.set_wm_name(title)
    if pid:
        w.change_property(atom, Xatom.CARDINAL, 32, [pid])
    w.map()
    return w

def below(w, anchor):
    order = root.query_tree().children
    return order.index(w) < order.index(anchor)

def wait_below(w, anchor):
    limit = time.monotonic() + 4
    while not below(w, anchor):
        assert proc.poll() is None and time.monotonic() < limit, w.id
        time.sleep(.02)

frame = make(0, 0, 'window manager', pid=None)
main = make(0, 0, 'Adobe Premiere - Sample.prproj', parent=frame)
main.set_input_focus(X.RevertToParent, X.CurrentTime)
blank = make(110, 0)
strip = make(0, 500, 'Uploading File...', size=(824, 98))
visible = make(220, 0, color=0x222222)
pixel = make(330, 0)
pixel.fill_rectangle(pixel.create_gc(foreground=1), 4, 5, 1, 1)
border = make(440, 0)
border.fill_rectangle(border.create_gc(foreground=0x210000), 1, 2, 1, 1)
keep = [visible, pixel, border, make(550, 0, pid=None), make(660, 0, pid=os.getpid()+1),
        make(770, 0, cls='Other'), make(880, 0, 'Preferences'), make(0, 100, size=(700, 220))]
obscured = make(800, 230)
cover = make(810, 250, pid=None)
d.sync()
proc = subprocess.Popen([sys.argv[1], str(os.getpid())])
try:
    wait_below(blank, frame)
    wait_below(strip, frame)
    assert all(not below(w, frame) for w in keep)
    assert not below(obscured, frame)
    cover.destroy()
    d.sync()
    wait_below(obscured, frame)
    # A visible popup can lose its contents without an X11 geometry event.
    visible.fill_rectangle(visible.create_gc(foreground=0), 0, 0, 100, 70)
    wait_below(visible, frame)
    # A previously lit popup can come back black with the same window ID.
    pixel.unmap()
    pixel.map()
    pixel.clear_area()
    d.sync()
    wait_below(pixel, frame)
    # Repainting during the grace period cancels the move, even as other windows close.
    transient = make(990, 0)
    d.sync()
    time.sleep(.12)
    transient.fill_rectangle(transient.create_gc(foreground=0xff), 3, 3, 1, 1)
    again = make(100, 400)
    for _ in range(100):
        make(900, 300).destroy()
    wait_below(again, frame)
    assert not below(transient, frame)
    keep[-2].set_input_focus(X.RevertToParent, X.CurrentTime)
    other = make(450, 400)
    d.sync()
    time.sleep(.65)
    assert not below(other, frame)
finally:
    proc.terminate()
    proc.wait(timeout=3)
    d.close()
print('native panels: passed')
PY
done
