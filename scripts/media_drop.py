#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Local XDND media worker for a private Wine sandbox. No access outside the sandbox."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import queue
import select
import socket
import struct
import sys
import threading
import time
import traceback

from Xlib import X, Xatom, display, protocol

sys.path.insert(0, str(Path(__file__).resolve().parent))
from prepare_media import KINDS, NATIVE_PICTURE, identity, prepare

jobs = queue.Queue(maxsize=16)
replaying = set()
output = Path(os.environ['PRNUX_MEDIA_OUTPUT'])
index = Path(os.environ['PRNUX_HOME']) / 'native-media'
known = set(index.read_text().splitlines()) if index.is_file() else set()


def status(code):
    print(code, flush=True)
    fifo = os.environ.get('PRNUX_MEDIA_STATUS')
    if fifo:
        try:
            fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
            try:
                os.write(fd, (code + '\n').encode())
            finally:
                os.close(fd)
        except OSError:
            pass


def unix_path(name):
    if len(name) < 4 or name[1:3] != ':\\' or not name[0].isascii() or not name[0].isalpha():
        raise ValueError('Expected a drive letter')
    drive = Path(os.environ['WINEPREFIX']) / 'dosdevices' / name[:2].lower()
    relative = Path(name[3:].replace('\\', '/'))
    if '..' in relative.parts or relative.is_absolute():
        raise ValueError('Expected a drive-relative path')
    return drive.resolve(strict=True) / relative


def target_info(d, target):
    title = target.get_wm_name() or ''
    pid = target.get_full_property(d.intern_atom('_NET_WM_PID'), Xatom.CARDINAL)
    if (not title.startswith('Adobe Premiere - ') or '.prproj' not in title.lower()
            or not pid or pid.value[0] != int(sys.argv[1])
            or (target.get_wm_class() or [''])[0].lower() != 'adobe premiere pro.exe'):
        return None
    g = target.get_geometry()
    origin = d.screen().root.translate_coords(target, 0, 0)
    return title.rstrip(' *'), g.width, g.height, origin.x, origin.y


def deliver(d, target, point, files, project):
    """Offer the prepared URIs to the same window and panel, as a copy only."""
    a = d.intern_atom
    selection = a('XdndSelection')
    deadline = time.monotonic() + 1.5
    while time.monotonic() < deadline:
        if not d.get_selection_owner(selection):
            break
        time.sleep(.01)
    else:
        return False
    # A drag can outlive preparation. Recheck after the source releases its selection.
    if target_info(d, target) != project or d.get_input_focus().focus != target:
        return False
    w = d.screen().root.create_window(0, 0, 1, 1, 0, X.CopyFromParent, X.InputOutput, X.CopyFromParent)
    uri = a('text/uri-list')
    body = ''.join(f.as_uri() + '\r\n' for f in files).encode()
    x, y = point
    action = a('XdndActionCopy')

    def send(kind, *values):
        target.send_event(protocol.event.ClientMessage(
            window=target, client_type=a(kind), data=(32, [w.id, *values] + [0] * (4 - len(values)))))
        d.flush()

    replaying.add(w.id)
    try:
        w.change_property(a('XdndAware'), Xatom.ATOM, 32, [5])
        w.set_selection_owner(selection, X.CurrentTime)
        if d.get_selection_owner(selection) != w:
            return False
        send('XdndEnter', 5 << 24, uri)
        send('XdndPosition', 0, (x << 16) | y, 0, action)
        sent = False
        count = 0
        end = time.monotonic() + 5
        while time.monotonic() < end:
            if not d.pending_events() and not select.select([d], [], [], .2)[0]:
                continue
            e = d.next_event()
            if e.type == X.SelectionRequest and e.selection == selection:
                prop = e.property or e.target
                if e.target == uri:
                    e.requestor.change_property(prop, uri, 8, body)
                elif e.target == a('TARGETS'):
                    e.requestor.change_property(prop, Xatom.ATOM, 32, [uri])
                else:
                    prop = X.NONE
                e.requestor.send_event(protocol.event.SelectionNotify(time=e.time, requestor=e.requestor,
                    selection=e.selection, target=e.target, property=prop))
                d.flush()
            elif e.type == X.ClientMessage and e.data[1][0] == target.id:
                if e.client_type == a('XdndFinished'):
                    return bool(e.data[1][1] & 1)
                if e.client_type != a('XdndStatus') or sent:
                    continue
                # Wine can reject the first position while it fetches the URIs.
                # A retry nudges the pointer one pixel. Always return to the original
                # position before dropping so the timeline insertion point stays exact.
                accepted = e.data[1][1] & 1
                if d.get_selection_owner(selection) != w:
                    send('XdndLeave')
                    return False
                if accepted and count != 1:
                    send('XdndDrop', 0, X.CurrentTime)
                    sent = True
                elif count < 2:
                    count += 1
                    if not accepted:
                        time.sleep(.01 if count == 1 else .04)
                    send('XdndPosition', 0, ((x + count % 2) << 16) | y, 0, action)
                else:
                    send('XdndLeave')
                    return False
        return sent
    finally:
        replaying.discard(w.id)
        w.destroy()
        d.flush()


def prepare_one(path):
    try:
        key = identity(path)
        result = path if key in known else prepare(path, output)
        return key, result
    except Exception:
        traceback.print_exc()
        return None


def prepare_batch(paths, pool):
    ready = []
    # map preserves the drop order. Keep index writes and status messages on the worker.
    for path, item in zip(paths, pool.map(prepare_one, paths)):
        if item is None:
            status('failed')
            continue
        key, result = item
        if result == path and key not in known:
            try:
                with index.open('a') as f:
                    print(key, file=f)
                known.add(key)
            except OSError:
                traceback.print_exc()
        ready.append(result)
    return ready


def worker():
    d = display.Display()
    # Lower conversion priority without changing Premiere's scheduling.
    os.nice(8)
    pool = ThreadPoolExecutor(max_workers=3)
    while True:
        wid, project, point, paths = jobs.get()
        try:
            ready = prepare_batch(paths, pool)
            if not ready:
                continue
            target = d.create_resource_object('window', wid)
            if not deliver(d, target, point, ready, project):
                status('ready')
            else:
                status('delivered')
        except Exception:
            traceback.print_exc()
            status('ready')


def handle(conn, d):
    conn.settimeout(.25)
    packet = conn.recv(131084)
    wid, source, x, y = struct.unpack_from('<IIHH', packet)
    if source in replaying or jobs.full():
        return
    paths = [unix_path(n) for n in packet[12:].decode('utf-16le').rstrip('\0').split('\0')]
    extensions = [p.suffix[1:].lower() for p in paths]
    if not paths or any(e not in KINDS for e in extensions):
        return
    if len(paths) <= 256 and all(
            (e in NATIVE_PICTURE and len(os.fsencode(p)) < 248) or identity(p) in known
            for p, e in zip(paths, extensions)):
        return
    project = target_info(d, d.create_resource_object('window', wid))
    if not project:
        return
    conn.sendall(b'Q')
    if conn.recv(1) == b'Y':
        jobs.put_nowait((wid, project, (x, y), paths))
        status('preparing')


if __name__ == '__main__':
    dpy = display.Display()
    with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as server:
        server.bind(os.environ['PRNUX_MEDIA_SOCKET'])
        server.listen(8)
        threading.Thread(target=worker, daemon=True).start()
        while True:
            connection, _ = server.accept()
            with connection:
                try:
                    handle(connection, dpy)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                except Exception:
                    traceback.print_exc()
