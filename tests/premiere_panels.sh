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
