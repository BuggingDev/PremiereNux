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

# The worker against a stand-in for Premiere's window on an isolated X server.
if ! command -v xvfb-run >/dev/null || ! command -v xauth >/dev/null || ! command -v ffmpeg >/dev/null ||
        ! python3 -I -c 'import Xlib' 2>/dev/null || ! pkg-config --exists xcb 2>/dev/null; then
    echo 'media_drop: passed, without the worker (needs Xvfb, xauth, FFmpeg, python-xlib and the headers of libxcb)'
    exit 0
fi
python3 -IB launch/defaults.py media > "$tmp/media.h"
read -r -a flags <<< "$(pkg-config --cflags --libs xcb)"
"${CC:-cc}" -std=c11 -g -Wall -Wextra -fsanitize=address,undefined -Ilaunch -I"$tmp" launch/media.c \
    "${flags[@]}" -pthread -o "$tmp/worker" 2>/dev/null ||
    "${CC:-cc}" -std=c11 -Wall -Wextra -Ilaunch -I"$tmp" launch/media.c "${flags[@]}" -pthread -o "$tmp/worker"
xvfb-run -a -s '-screen 0 800x600x24 -nolisten tcp' python3 -IB - "$tmp" <<'PY'
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import time
from urllib.parse import unquote
from Xlib import X, Xatom, display, protocol

tmp = Path(sys.argv[1])
drive, out = tmp / "prefix/dosdevices", tmp / "copies"
clips = tmp / "KLİPLER 🎬"
for folder in (drive, out, clips):
    folder.mkdir(parents=True)
(drive / "p:").symlink_to(clips)


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=128x96:rate=10", "-t", "0.3", *args],
                   check=True)


ffmpeg("-c:v", "libx264", "-pix_fmt", "yuv420p", clips / "düz.mp4")
ffmpeg("-c:v", "ffv1", "-pix_fmt", "yuv420p", clips / "50% (a+b).mkv")
ffmpeg("-frames:v", "1", clips / "resim.png")
(clips / "bozuk.webm").write_bytes(b"no video")
(clips / "Geçiş Paketi.MBR").write_bytes(b"x")
(tmp / "x.mkv").write_bytes(b"outside the drive")

d = display.Display()
a = d.intern_atom
main = d.screen().root.create_window(10, 20, 300, 200, 0, X.CopyFromParent, X.InputOutput, X.CopyFromParent)
main.set_wm_class("Adobe Premiere Pro.exe", "Wine")
main.set_wm_name("Adobe Premiere - Z:\\film.prproj *")
main.change_property(a("_NET_WM_PID"), Xatom.CARDINAL, 32, [4242])
main.map()
d.sync()
time.sleep(.2)
main.set_input_focus(X.RevertToParent, X.CurrentTime)
d.sync()
log = (tmp / "worker.log").open("w+")
env = dict(os.environ, PRNUX_HOME=str(tmp), WINEPREFIX=str(tmp / "prefix"), PRNUX_MEDIA_OUTPUT=str(out),
           PRNUX_MEDIA_SOCKET=str(tmp / "drop.sock"))
command = [tmp / "worker", "4242", "scripts/prepare_media.py"]
proc = subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT)


def offer(names, window=None, source=17, point=(70, 20)):
    """What premierenux_drop.so sends. True when the worker takes the drop."""
    raw = b"".join(n.encode("utf-16le") + b"\0\0" for n in names) + b"\0\0"
    limit = time.monotonic() + 5
    while True:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            s.connect(str(tmp / "drop.sock"))
            break
        except OSError:
            assert proc.poll() is None and time.monotonic() < limit, log_text()
            time.sleep(.02)
    with s:
        s.settimeout(3)
        s.sendall(struct.pack("<IIHH", (window or main).id, source, *point) + raw)
        try:
            taken = s.recv(1) == b"Q"
        except ConnectionResetError:
            taken = False
        if taken:
            s.sendall(b"Y")
        return taken


def log_text():
    log.seek(0)
    return log.read()


def receive(replies):
    """Plays Premiere: answers each position from replies; returns the positions, the files and how it ended."""
    positions, files, replies = [], None, list(replies)
    limit = time.monotonic() + 30
    while time.monotonic() < limit:
        if not d.pending_events() and not select.select([d], [], [], .2)[0]:
            continue
        e = d.next_event()
        if e.type == X.SelectionNotify:
            prop = main.get_full_property(e.property, X.AnyPropertyType)
            assert prop.property_type == a("text/uri-list")
            files = [Path(unquote(u.removeprefix("file://"))) for u in bytes(prop.value).decode("ascii").split()]
            tell(source, "XdndFinished", 1, a("XdndActionCopy"))
            return positions, files, "drop"
        if e.type != X.ClientMessage:
            continue
        source = e.data[1][0]
        if e.client_type == a("XdndEnter"):
            assert e.data[1][1] >> 24 == 5 and e.data[1][2] == a("text/uri-list")
        elif e.client_type == a("XdndPosition"):
            positions.append((e.data[1][2] >> 16, e.data[1][2] & 0xffff))
            tell(source, "XdndStatus", replies.pop(0), 0)
        elif e.client_type == a("XdndDrop"):
            main.convert_selection(a("XdndSelection"), a("text/uri-list"), a("DATA"), X.CurrentTime)
        elif e.client_type == a("XdndLeave"):
            return positions, files, "leave"
    raise AssertionError("no drop: " + log_text())


def tell(source, kind, flag, action):
    d.create_resource_object("window", source).send_event(protocol.event.ClientMessage(
        window=source, client_type=a(kind), data=(32, [main.id, flag, 0, 0, action])))
    d.flush()


def wait_log(line, count):
    limit = time.monotonic() + 5
    while log_text().splitlines().count(line) < count:
        assert time.monotonic() < limit, log_text()
        time.sleep(.02)


# Motion Bro needs the original package even when conversion on drop is enabled.
assert not offer(["P:\\Geçiş Paketi.MBR"])
for names in (["P:\\resim.png"], ["P:\\yok.mkv"], ["P:\\..\\x.mkv"], ["Q:\\x.mkv"], ["P:x.mkv"], ["P:\\\\x.mkv"],
              [], [""], ["P:\\düz.mp4", "P:\\Geçiş Paketi.MBR"]):
    assert not offer(names), names
assert not offer(["P:\\düz.mp4"], window=d.screen().root)

# A target that accepts immediately needs one position message. The order stays, a broken file is left out.
everything = ["P:\\resim.png", "p:\\50% (a+b).mkv", "P:\\bozuk.webm", "P:\\düz.mp4"]
assert offer(everything)
positions, files, end = receive([1])
copy = files[1]
assert positions == [(70, 20)] and end == "drop"
assert files == [clips / "resim.png", copy, clips / "düz.mp4"] and copy.parent == out and copy.suffix == ".mp4"
wait_log("delivered", 1)
assert log_text().splitlines().count("failed") == 1
# Now known: passes through as it is, also after a restart.
assert not offer(["P:\\düz.mp4", "P:\\resim.png"])
assert len((tmp / "native-media").read_text().splitlines()) == 2

# One that refuses at first gets the original coordinate again before the drop.
assert offer(["P:\\50% (a+b).mkv"])
assert receive([0, 1, 1]) == ([(70, 20), (71, 20), (70, 20)], [copy], "drop")
assert offer(["P:\\50% (a+b).mkv"])
assert receive([0, 0, 0]) == ([(70, 20), (71, 20), (70, 20)], None, "leave")
wait_log("ready", 1)
# Another project in the meantime: nothing is dropped.
main.set_wm_name("Adobe Premiere - Z:\\other.prproj")
d.sync()
holder = d.screen().root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
holder.set_selection_owner(a("XdndSelection"), X.CurrentTime)
d.sync()
assert offer(["P:\\50% (a+b).mkv"])
time.sleep(.1)
main.set_wm_name("Adobe Premiere - Z:\\film.prproj")
holder.destroy()
d.sync()
wait_log("ready", 2)
proc.terminate()
proc.wait(timeout=5)
assert "Sanitizer" not in log_text() and "runtime error" not in log_text(), log_text()
(tmp / "drop.sock").unlink()
proc = subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT)
assert not offer(["P:\\düz.mp4"])
proc.terminate()
proc.wait(timeout=5)
PY
echo 'media_drop: passed'
