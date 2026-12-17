#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""What Premiere waits for while it plays. Start it while Premiere runs, do what freezes (J, L, scrubbing, an effect),
then stop it with Ctrl+C or close Premiere:

    playback_report.py [--seconds N] [--quiet] [PID]

A line a second, and a summary at the end: how long Premiere's window took to answer the window manager's ping (as long
as a click waits), Premiere's CPU use and its busiest threads, the threads that waited for a disk, what Premiere read and
how busy each disk was, how long the system stalled on I/O and on memory, swap, Premiere's memory, and the GPU's video
decoder (NVDEC) and shader use. PID is Premiere's process (by default the newest "Adobe Premiere" process). It reads
/proc, the X server and nvidia-smi, sends the ping, and changes nothing."""
import hashlib
import os
import re
import select
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

DISK = re.compile(r'(sd[a-z]+|nvme\d+n\d+|vd[a-z]+|mmcblk\d+)$')
FROZEN_MS = 250  # a window answer this late counts as a freeze
# wine-speed/'s files, by the SHA-256 that install.sh puts in (the first 12 digits), and the runner's own
SPEED = {'x86_64-windows/winmm.dll': ('winmm.dll', '254b04685cf1'),
         'x86_64-unix/winepulse.so': ('winepulse.so', 'd27baefb40e6'),
         'x86_64-windows/gdiplus.dll': ('gdiplus.dll', '24e93266ecd4')}


def premiere_pid():
    found = []
    for p in Path('/proc').iterdir():
        if p.name.isdigit():
            try:
                if (p / 'comm').read_text().startswith('Adobe Premiere'):
                    found.append((int((p / 'stat').read_text().rsplit(')', 1)[1].split()[19]), int(p.name)))
            except (OSError, ValueError, IndexError):
                pass
    return max(found)[1] if found else None


def read(path, default=''):
    try:
        return Path(path).read_text()
    except OSError:
        return default


class Threads:
    """Run time and run-queue wait of each thread (/proc/PID/task/TID/schedstat), and how often it waited for a disk."""

    def __init__(self, pid):
        self.task = Path('/proc/%d/task' % pid)
        self.pid = pid
        self.names, self.last, self.disk = {}, {}, {}
        self.named = 0.0

    def sample_states(self):
        try:
            tasks = list(self.task.iterdir())
        except OSError:
            return
        for t in tasks:
            stat = read(t / 'stat')
            if stat and stat.rsplit(')', 1)[1].split(None, 1)[0] == 'D':
                self.disk[int(t.name)] = self.disk.get(int(t.name), 0) + 1

    def second(self):
        """{name: [cores, cores waiting for a CPU, disk-wait samples]}, the interface thread's [run, wait] (s)."""
        now, out, ui = time.monotonic(), {}, None
        rename = now - self.named > 5
        if rename:
            self.named = now
        try:
            tasks = list(self.task.iterdir())
        except OSError:
            return out, ui
        current = {}
        for t in tasks:
            tid = int(t.name)
            try:
                run, wait = map(int, (t / 'schedstat').read_text().split()[:2])
                if rename or tid not in self.names:
                    self.names[tid] = (t / 'comm').read_text().strip()
            except (OSError, ValueError):
                continue
            current[tid] = (run, wait)
            old = self.last.get(tid)
            if old is None:
                continue
            row = out.setdefault(self.names[tid], [0.0, 0.0, 0])
            row[0] += (run - old[0]) / 1e9
            row[1] += (wait - old[1]) / 1e9
            row[2] += self.disk.get(tid, 0)
            if tid == self.pid:
                ui = ((run - old[0]) / 1e9, (wait - old[1]) / 1e9)
        self.last = current
        self.disk = {}
        return out, ui


class Ping(threading.Thread):
    """Sends _NET_WM_PING to Premiere's largest window four times a second, on a thread and an X connection of its own,
    and times each answer as it arrives. Wine's X11 driver answers on the thread that owns the window, when that thread
    next looks at its messages."""

    def __init__(self):
        super().__init__(daemon=True)
        from Xlib import X, display, error, protocol  # python-xlib
        self.X, self.error, self.protocol = X, error, protocol
        self.d = display.Display()
        self.root = self.d.screen().root
        self.root.change_attributes(event_mask=X.SubstructureNotifyMask)  # the answers go to the root window
        self.wm_protocols = self.d.intern_atom('WM_PROTOCOLS')
        self.ping = self.d.intern_atom('_NET_WM_PING')
        self.win, self.found, self.serial = None, 0.0, 1
        self.lock = threading.Lock()
        self.sent = {}  # serial: when it was sent
        self.answers = []  # ms, since the last second()
        self.start()

    def find(self):
        best = None
        for w in self.root.query_tree().children:
            try:
                cls = w.get_wm_class()
                if not cls or cls[0].lower() != 'adobe premiere pro.exe':
                    continue
                if w.get_attributes().map_state != self.X.IsViewable or self.ping not in (w.get_wm_protocols() or []):
                    continue
                g = w.get_geometry()
                if not best or g.width * g.height > best[0]:
                    best = (g.width * g.height, w)
            except self.error.XError:
                continue
        self.win = best[1] if best else None

    def run(self):
        next_ping = 0.0
        while True:
            try:
                now = time.monotonic()
                if now >= next_ping:
                    next_ping = now + .25
                    if self.win is None or now - self.found > 5:
                        self.found = now
                        self.find()
                    with self.lock:
                        room = len(self.sent) < 40
                    if self.win is not None and room:
                        self.serial = (self.serial + 1) & 0xffffffff or 1
                        ev = self.protocol.event.ClientMessage(window=self.win, client_type=self.wm_protocols,
                                                               data=(32, [self.ping, self.serial, self.win.id, 0, 0]))
                        with self.lock:
                            self.sent[self.serial] = time.monotonic()
                        self.win.send_event(ev, event_mask=0)
                        self.d.flush()
                select.select([self.d.fileno()], [], [], max(0.0, next_ping - time.monotonic()))
                while self.d.pending_events():
                    e = self.d.next_event()
                    arrived = time.monotonic()
                    if e.type == self.X.ClientMessage and e.client_type == self.wm_protocols:
                        data = e.data[1]
                        with self.lock:
                            if data[0] == self.ping and data[1] in self.sent:
                                self.answers.append((arrived - self.sent.pop(data[1])) * 1000)
            except self.error.XError:
                self.win = None
            except Exception:
                return

    def second(self):
        """The answers since the last call (ms), and how long the oldest unanswered ping has waited (ms)."""
        now = time.monotonic()
        with self.lock:
            answers, self.answers = self.answers, []
            for k in [k for k, v in self.sent.items() if now - v > 30]:
                del self.sent[k]
            waiting = (now - min(self.sent.values())) * 1000 if self.sent else 0
        return answers, waiting


class GPU:
    """nvidia-smi dmon: the GPU's shader (sm) and video decoder (dec) use, in %, once a second."""

    def __init__(self):
        self.now = {}
        self.p = subprocess.Popen(['nvidia-smi', 'dmon', '-s', 'u', '-d', '1'], stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True)
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        columns = []
        for line in self.p.stdout:
            words = line.split()
            if words[:2] == ['#', 'gpu']:
                columns = words[1:]
            elif columns and words and not words[0].startswith('#') and words[0] == '0':
                self.now = {c: w for c, w in zip(columns, words)}

    def stop(self):
        self.p.terminate()


def counters(pid):
    disks = {}
    for line in read('/proc/diskstats').splitlines():
        f = line.split()
        if len(f) > 12 and DISK.match(f[2]):
            disks[f[2]] = (int(f[5]) * 512, int(f[12]))  # bytes read, ms busy
    stall = {}
    for kind in ('io', 'memory', 'cpu'):
        m = re.search(r'some .*total=(\d+)', read('/proc/pressure/' + kind))
        stall[kind] = int(m.group(1)) if m else 0
    swapin = int((re.search(r'^pswpin (\d+)', read('/proc/vmstat'), re.M) or [0, 0])[1])
    status = read('/proc/%d/status' % pid)
    rss = int((re.search(r'VmRSS:\s+(\d+)', status) or [0, 0])[1]) * 1024
    swap = int((re.search(r'VmSwap:\s+(\d+)', status) or [0, 0])[1]) * 1024
    got = int((re.search(r'read_bytes: (\d+)', read('/proc/%d/io' % pid)) or [0, 0])[1])
    return dict(disks=disks, stall=stall, swapin=swapin, rss=rss, swap=swap, read=got)


def environment(pid):
    """Which of wine-speed/'s files the runner has, and whether the CUDA bridge (and so NVDEC) is visible."""
    lines = []
    env = dict(v.split('=', 1) for v in read('/proc/%d/environ' % pid).split('\0') if '=' in v)
    overrides = env.get('WINEDLLOVERRIDES', '')
    lines.append('CUDA bridge (nvcuda, nvcuvid for NVDEC): %s' % (
        'hidden (PRNUX_DISABLE_CUDA=1)' if re.search(r'nvcuvid[^;]*=d', overrides) else 'visible'))
    root = Path('/proc/%d/root' % pid)
    try:
        exe = os.readlink('/proc/%d/exe' % pid)
    except OSError:
        exe = ''
    runner = None
    for parent in Path(exe).parents:
        if (root / str(parent).lstrip('/') / 'lib/wine').is_dir():
            runner = root / str(parent).lstrip('/') / 'lib/wine'
            break
    if runner:
        state = []
        for rel, (name, stock) in SPEED.items():
            try:
                sha = hashlib.sha256((runner / rel).read_bytes()).hexdigest()[:12]
                state.append('%s %s' % (name, "Wine's own" if sha == stock else 'replaced'))
            except OSError:
                state.append('%s ?' % name)
        lines.append('runner: ' + ', '.join(state))
    lines.append('PremiereNux settings: ' + (' '.join('%s=%s' % (k, v) for k, v in sorted(env.items())
                                                       if k.startswith('PRNUX_') and len(v) < 40) or 'none'))
    return lines


def percentile(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * q))] if values else 0


def main():
    args = sys.argv[1:]
    seconds = quiet = None
    if '--seconds' in args:
        i = args.index('--seconds')
        seconds = float(args[i + 1])
        del args[i:i + 2]
    if '--quiet' in args:
        args.remove('--quiet')
        quiet = True
    pid = int(args[0]) if args else premiere_pid()
    while pid is None:
        print('waiting for Premiere...', file=sys.stderr)
        time.sleep(2)
        pid = premiere_pid()
    print('Premiere: process %d' % pid)
    for line in environment(pid):
        print(line)
    threads = Threads(pid)
    ping = gpu = None
    try:
        ping = Ping()
    except Exception as exc:  # no X server, no python-xlib, Wine's Wayland driver: no window answers
        print('window answers: not measured (%s)' % (str(exc).strip() or type(exc).__name__))
    try:
        gpu = GPU()
    except OSError:
        pass
    stop = []
    signal.signal(signal.SIGINT, lambda *_: stop.append(1))
    signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
    if not quiet:
        print('Stop with Ctrl+C. Each line: seconds; the window\'s answer (the longest in that second, or how long it has had none); '
              'Premiere\'s CPU use (cores) and its busiest threads; threads waiting for a disk (thread-seconds); '
              'Premiere\'s reads; busy disks; the system\'s I/O and memory stall; swap-ins; Premiere\'s memory; '
              'the GPU\'s decoder and shaders.')
    threads.second()
    last, start = counters(pid), time.monotonic()
    tick, next_second = start, start + 1
    rows, totals = [], {}
    while not stop and Path('/proc/%d' % pid).exists() and (seconds is None or time.monotonic() - start < seconds):
        threads.sample_states()
        now = time.monotonic()
        if now >= next_second:
            next_second += 1
            per, ui = threads.second()
            cur = counters(pid)
            span = max(now - tick, .2)
            tick = now
            answers, waiting = ping.second() if ping else ([], 0)
            cores = sum(v[0] for v in per.values()) / span
            disk_wait = sum(v[2] for v in per.values()) * .2 / span
            busy = {k: (v[1] - last['disks'][k][1]) / 10 / span for k, v in cur['disks'].items() if k in last['disks']}
            reads = {k: (v[0] - last['disks'][k][0]) / span for k, v in cur['disks'].items() if k in last['disks']}
            stall = {k: (v - last['stall'][k]) / 1e4 / span for k, v in cur['stall'].items()}
            row = dict(t=now - start, answer=max(answers) if answers else None, answers=answers, waiting=waiting,
                       cores=cores,
                       ui=ui, read=(cur['read'] - last['read']) / span, busy=busy, disk_reads=reads, stall=stall,
                       swapin=cur['swapin'] - last['swapin'], rss=cur['rss'], swap=cur['swap'],
                       dec=gpu.now.get('dec') if gpu else None, sm=gpu.now.get('sm') if gpu else None,
                       disk_wait=disk_wait)
            for name, v in per.items():
                t = totals.setdefault(name, [0.0, 0.0, 0.0])
                t[0] += v[0]
                t[1] += v[1]
                t[2] += v[2] * .2
            row['top'] = sorted(((v[0] / span, n) for n, v in per.items()), reverse=True)[:3]
            row['waiters'] = sorted(((v[2] * .2 / span, n) for n, v in per.items() if v[2]), reverse=True)[:2]
            rows.append(row)
            last = cur
            if not quiet:
                print(line_of(row), flush=True)
        time.sleep(.2)
    if gpu:
        gpu.stop()
    print()
    for line in summary(rows, totals):
        print(line)


def line_of(r):
    if r['waiting'] >= FROZEN_MS and (r['answer'] is None or r['waiting'] > r['answer']):
        answer = 'none for %.1f s' % (r['waiting'] / 1000)
    elif r['answer'] is not None:
        answer = '%4.0f ms' % r['answer']
    else:
        answer = '   - '
    top = ', '.join('%s %.2f' % (n, c) for c, n in r['top'] if c >= .05)
    waiters = ', '.join('%s %.1f' % (n, w) for w, n in r['waiters'])
    disks = ' '.join('%s %.0f%%' % (k, v) for k, v in sorted(r['busy'].items()) if v >= 2)
    gpu = ' | decoder %s%% shaders %s%%' % (r['dec'], r['sm']) if r['dec'] is not None else ''
    return ('%5.0fs | answer %s | cpu %.2f: %s | disk wait %.1f%s | read %.0f MB/s%s | stall io %.0f%% mem %.0f%% | '
            'swap-in %d | %.1f GB%s' % (r['t'], answer, r['cores'], top or '-', r['disk_wait'],
                                         ' (' + waiters + ')' if waiters else '', r['read'] / 1e6,
                                         ', ' + disks if disks else '', r['stall']['io'], r['stall']['memory'],
                                         r['swapin'], r['rss'] / 1e9, gpu))


def summary(rows, totals):
    out = ['Summary of %d s' % len(rows)]
    if not rows:
        return out
    answers = [a for r in rows for a in r['answers']]
    frozen = [r for r in rows if (r['answer'] or 0) >= FROZEN_MS or r['waiting'] >= FROZEN_MS]
    if answers or frozen:
        out.append('window answer: median %.0f ms, 95th percentile %.0f ms, longest %.0f ms; %d of %d s with an answer '
                   'of %d ms or more, or none that long' % (percentile(answers, .5), percentile(answers, .95),
                                                  max(answers + [r['waiting'] for r in rows]), len(frozen), len(rows),
                                                  FROZEN_MS))
    busiest = sorted(totals.items(), key=lambda kv: -kv[1][0])[:10]
    out.append('CPU time by thread (s): ' + (', '.join('%s %.1f' % (n, v[0]) for n, v in busiest if v[0] >= .1)
                                             or 'none'))
    queued = sorted(totals.items(), key=lambda kv: -kv[1][1])[:6]
    out.append('waited for a CPU (s): ' + (', '.join('%s %.1f' % (n, v[1]) for n, v in queued if v[1] >= .1) or 'none'))
    waited = sorted(totals.items(), key=lambda kv: -kv[1][2])[:6]
    out.append('waited for a disk (s, from samples): ' + (', '.join('%s %.1f' % (n, v[2]) for n, v in waited
                                                                    if v[2] >= .2) or 'none'))

    def mean(rs, f):
        return sum(f(r) for r in rs) / len(rs) if rs else 0
    for label, rs in (('frozen seconds', frozen), ('other seconds', [r for r in rows if r not in frozen])):
        if not rs:
            continue
        disks = sorted({k for r in rs for k in r['busy']})
        busy = ', '.join('%s busy %.0f%%' % (k, mean(rs, lambda r: r['busy'].get(k, 0))) for k in disks
                         if mean(rs, lambda r: r['busy'].get(k, 0)) >= 1)
        dec = [int(r['dec']) for r in rs if r['dec'] not in (None, '-')]
        out.append('%s (%d): cpu %.2f cores, interface thread %.2f, disk wait %.1f, read %.0f MB/s, %s, stall io %.0f%% '
                   'mem %.0f%%, swap-in %d pages%s' % (
                       label, len(rs), mean(rs, lambda r: r['cores']), mean(rs, lambda r: (r['ui'] or (0, 0))[0]),
                       mean(rs, lambda r: r['disk_wait']), mean(rs, lambda r: r['read']) / 1e6, busy or 'disks idle',
                       mean(rs, lambda r: r['stall']['io']), mean(rs, lambda r: r['stall']['memory']),
                       sum(r['swapin'] for r in rs), ', decoder %.0f%%' % (sum(dec) / len(dec)) if dec else ''))
    out.append('Premiere memory: up to %.1f GB, %.1f GB of it in swap' % (max(r['rss'] for r in rows) / 1e9,
                                                                         max(r['swap'] for r in rows) / 1e9))
    return out


if __name__ == '__main__':
    main()
