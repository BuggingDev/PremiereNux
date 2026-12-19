#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise the Wine format parser and the worker handshake with no live X server.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cat > "$tmp/test.c" <<'C'
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/wait.h>
struct client_message { unsigned long window; };
#include "media_drop.h"
int main(int argc, char **argv)
{
    const uint32_t item[] = { 15, 32, 20, 0, 0, 0, 1, 0x003a005a, 0x0041005c, 0 };
    struct full { struct client_message head; long data[5]; } event = { {77}, {99} };
    assert(argc == 2);
    setenv("PRNUX_MEDIA_SOCKET", argv[1], 1);
    remember_media(0, sizeof(item)-1, (intptr_t)item);
    assert(!media_names);
    remember_media(0, sizeof(item), (intptr_t)item);
    assert(media_length == 12 && !queue_media(&event.head));
    remember_media(1, 0, 0);
    assert(!media_names && !have_point);
    remember_media(0, sizeof(item), (intptr_t)item);
    remember_media(2, 42, 0);
    assert(!queue_media(&event.head)); /* no worker */
    int fd = socket(AF_UNIX, SOCK_SEQPACKET, 0);
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    strcpy(address.sun_path, argv[1]);
    assert(!bind(fd, (void *)&address, sizeof(address)) && !listen(fd, 2));
    pid_t child = fork();
    assert(child >= 0);
    if (!child)
    {
        for (int ready=0; ready<=1; ++ready)
        {
            int peer = accept(fd, NULL, NULL);
            uint32_t packet[6];
            assert(recv(peer, packet, sizeof(packet), 0) == sizeof(packet));
            assert(packet[0] == 77 && packet[1] == 99 && packet[2] == 42);
            assert(!memcmp(packet+3, item+7, 12));
            if (ready)
            {
                char ack;
                assert(send(peer, "Q", 1, 0) == 1);
                assert(recv(peer, &ack, 1, 0) == 1 && ack == 'Y');
            }
            close(peer);
        }
        return 0;
    }
    assert(!queue_media(&event.head));
    assert(queue_media(&event.head));
    int status;
    assert(waitpid(child,&status,0) == child && status == 0);
    clear_media();
    return 0;
}
C
"${CC:-cc}" -Wall -Wextra -O2 -I x11-drop "$tmp/test.c" -o "$tmp/test"
timeout 5 "$tmp/test" "$tmp/socket"

# The Python worker uses Xlib, but a batch needs no live display.
if python3 -I -c 'import Xlib' 2>/dev/null; then
    PRNUX_HOME="$tmp" PRNUX_MEDIA_OUTPUT="$tmp" python3 -IB - <<'PY'
import contextlib
import io
import sys
import threading
from pathlib import Path
sys.path.insert(0, str(Path('scripts').absolute()))
import media_drop as drop

gate = threading.Barrier(2, timeout=3)
events = []
drop.status = events.append
drop.identity = lambda path: path.name
def prepare(path, out):
    if path.name == 'bad':
        raise ValueError('bad file')
    if path.name == 'cached':
        raise AssertionError('cache miss')
    gate.wait()
    return path if path.name == 'native' else out / 'converted.mov'

drop.prepare = prepare
drop.known.add('cached')
paths = [drop.output / name for name in ('native', 'bad', 'converted', 'cached')]
with drop.ThreadPoolExecutor(max_workers=3) as pool, contextlib.redirect_stderr(io.StringIO()):
    assert drop.prepare_batch(paths, pool) == [paths[0], drop.output / 'converted.mov', paths[3]]
assert events == ['failed']
assert drop.index.read_text().splitlines() == ['native']
assert drop.known == {'cached', 'native'}

# A target that accepts immediately needs one position message. A target that
# initially refuses gets the original coordinate again before the drop.
from types import SimpleNamespace
from unittest.mock import Mock, patch

# Motion Bro needs the original package even when conversion on drop is enabled.
conn = Mock()
conn.recv.return_value = drop.struct.pack('<IIHH', 42, 17, 70, 20) + 'P:\\Geçiş Paketi.MBR\0\0'.encode('utf-16le')
with patch.object(drop, 'unix_path', return_value=drop.output / 'Geçiş Paketi.MBR'), \
        patch.object(drop, 'target_info', return_value='test'):
    drop.handle(conn, Mock())
conn.sendall.assert_not_called()
assert drop.jobs.empty()

for replies, expected in [([1], [70]), ([0, 1, 1], [70, 71, 70]), ([0, 0, 0], [70, 71, 70])]:
    d, target, source = Mock(), Mock(id=42), Mock(id=17)
    target.__window__ = lambda: 42
    atoms = {}
    d.intern_atom.side_effect = lambda name: atoms.setdefault(name, len(atoms) + 1)
    d.screen.return_value.root.create_window.return_value = source
    d.get_selection_owner.side_effect = [None, source] + [source] * len(replies)
    d.get_input_focus.return_value.focus = target
    def event(name, flag):
        return SimpleNamespace(type=drop.X.ClientMessage, client_type=d.intern_atom(name), data=(32, [42, flag]))
    d.next_event.side_effect = [event('XdndStatus', r) for r in replies] + [event('XdndFinished', 1)]
    with patch.object(drop, 'target_info', return_value='test'), patch.object(drop.time, 'sleep') as sleep:
        assert drop.deliver(d, target, (70, 20), paths, 'test') == bool(replies[-1])
        if replies == [1]:
            sleep.assert_not_called()
    messages = [c.args[0] for c in target.send_event.call_args_list]
    assert [m.data[1][2] >> 16 for m in messages if m.client_type == atoms['XdndPosition']] == expected
    assert messages[-1].client_type == atoms['XdndDrop' if replies[-1] else 'XdndLeave']
    assert not drop.replaying
    source.destroy.assert_called_once()
PY
fi
echo 'media_drop: passed'
