#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 PremiereNux contributors
# Test the patched runner with a synthetic Winelib application and a private X server.
# Usage: bash wine-speed/check/focus.sh /path/to/runner
set -eu
bin=$(realpath -e "${1:?expected a runner directory}/bin")
tmp=$(mktemp -d)
export WINEPREFIX="$tmp/prefix" WAYLAND_DISPLAY="$tmp/no-wayland" WINEDEBUG=-all
export WINEDLLOVERRIDES='winewayland.drv=;mscoree,mshtml='
cleanup() {
    if [ -d "$WINEPREFIX" ]; then "$bin/wineserver" -k 2>/dev/null || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
cd "$tmp"
cat > focus.c <<'C'
#include <windows.h>

static void pump(unsigned ms)
{
    MSG msg;
    DWORD start = GetTickCount();
    while (GetTickCount() - start < ms)
    {
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE))
        {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        Sleep(10);
    }
}

int main(void)
{
    DWORD style = WS_OVERLAPPEDWINDOW | WS_VISIBLE;
    HWND editor = CreateWindowW(L"STATIC", L"FocusMain", style, 10, 10, 400, 200, NULL, NULL, NULL, NULL);
    if (!editor) return 1;
    pump(2300);
    HWND dialog = CreateWindowW(L"STATIC", L"FocusDialog", style, 20, 20, 240, 160, editor, NULL, NULL, NULL);
    if (!dialog) return 1;
    SetForegroundWindow(dialog);
    pump(900);
    SetForegroundWindow(editor);
    pump(1400);
    SetForegroundWindow(dialog);
    pump(650);
    return 0;
}
C
"$bin/winegcc" -m64 -o probe.exe focus.c -luser32 -fuse-ld=bfd
mv probe.exe.so 'Adobe Premiere Pro.exe.so'
# The test window manager records activation messages without granting them.
# Run the same sequence with the guard disabled to verify the stimulus.
for guard in 0 1; do
    PRNUX_FOCUS_GUARD=$guard xvfb-run -a -s '-screen 0 1280x900x24 -nolisten tcp' \
        python3 -I - "$bin/wine" "$guard" <<'PY'
import os
import subprocess
import sys
import time
from Xlib import X, Xatom, display, error

d = display.Display()
root = d.screen().root
active = d.intern_atom('_NET_ACTIVE_WINDOW')
state = d.intern_atom('WM_STATE')
root.change_property(d.intern_atom('_NET_SUPPORTED'), Xatom.ATOM, 32, [active])
root.change_attributes(event_mask=X.SubstructureNotifyMask)
other = root.create_window(480, 0, 200, 200, 0, X.CopyFromParent, X.InputOutput, X.CopyFromParent)
other.map()

def select(window):
    window.set_input_focus(X.RevertToParent, X.CurrentTime)
    root.change_property(active, Xatom.WINDOW, 32, [window.id])
    d.sync()

select(other)
guard = int(sys.argv[2])
proc = subprocess.Popen([sys.argv[1], os.path.abspath('Adobe Premiere Pro.exe.so')])
deadline = time.monotonic() + 90
editor = None
phase = 0
requests = [0, 0, 0]
dialog_seen = False
while proc.poll() is None:
    assert time.monotonic() < deadline, 'Wine test timed out'
    while d.pending_events():
        event = d.next_event()
        if event.type == X.MapNotify:
            try:
                name = event.window.get_wm_name()
            except error.BadWindow:
                continue
            if name not in ('FocusMain', 'FocusDialog'):
                continue
            event.window.change_property(state, state, 32, [1, 0])
            if name == 'FocusMain':
                editor = event.window
                start = time.monotonic()
                select(editor)
            else:
                assert phase == 1
                dialog_seen = True
                prop = event.window.get_full_property(d.intern_atom('_NET_WM_USER_TIME'), X.AnyPropertyType)
                if guard:
                    assert prop and prop.value[0] == 0
        elif event.type == X.ClientMessage and event.client_type == active and event.window.id != root.id:
            requests[phase] += 1
    if editor and phase == 0 and time.monotonic() - start > 1:
        select(other)
        phase = 1
    if editor and phase == 1 and time.monotonic() - start > 3.8:
        assert d.get_input_focus().focus == other
        select(editor)
        phase = 2
    time.sleep(0.01)
print('guard', guard, 'activation requests before, during and after switching away', requests)
assert proc.returncode == 0 and dialog_seen and requests[0] and requests[2]
assert (requests[1] == 0) == bool(guard)
PY
    "$bin/wineserver" -w
done
