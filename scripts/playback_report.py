#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""What Premiere waits for while it plays. Start it while Premiere runs, do what freezes (J, L, scrubbing, an effect),
then stop it with Ctrl+C or close Premiere:

    playback_report.py [--seconds N] [--quiet] [--out FILE] [PID]

A line a second, and a summary at the end, on the terminal and in FILE (~/premierenux-playback-report.txt by default;
the whole report reaches the file even when Ctrl+C also stops a `tee` it is piped into):
- how long Premiere's window took to answer the window manager's ping (as long as a click waits), and how often a large
  part of its windows changed (the video in a monitor, during playback);
- Premiere's CPU use and its busiest threads (its first thread, which runs the interface, as "interface"), the threads
  that waited for a disk, what Premiere read and how busy each disk was;
- the RAM still available, what zram takes of it, how long the system stalled on I/O and on memory, swap-ins, and
  Premiere's memory;
- the GPU's video decoder (NVDEC) and shader use, and its video memory in use, all of it and Premiere's part. On an
  AMD GPU it reads amdgpu's sysfs files instead: the GPU's busy use and its video memory in use.
PID is Premiere's process (by default the newest "Adobe Premiere" process). It reads /proc, /sys, the X server and
nvidia-smi, sends the ping, and changes nothing."""
import hashlib
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

DISK = re.compile(r'(sd[a-z]+|nvme\d+n\d+|vd[a-z]+|mmcblk\d+)$')
FROZEN_MS = 250  # a window answer this late counts as a freeze
BIG = 100000  # pixels: a change this large (400 x 250) counts as a frame of video
# wine-speed/'s files, and the first 12 digits of the SHA-256 of the runner's own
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


def number(text, pattern, scale=1):
    m = re.search(pattern, text, re.M)
    return int(m.group(1)) * scale if m else 0


class Report:
    """Prints a line and writes it to the report file; a terminal or pipe that goes away only ends the printing."""

    def __init__(self, path, quiet):
        self.file = open(path, 'w', buffering=1)
        self.quiet = quiet
        self.printing = True

    def __call__(self, line='', always=True):
        self.file.write(line + '\n')
        if self.printing and (always or not self.quiet):
            try:
                print(line, flush=True)
            except OSError:  # the tee that it was piped into ended with Ctrl+C
                self.printing = False
                sys.stdout = open(os.devnull, 'w')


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
                    self.names[tid] = 'interface' if tid == self.pid else (t / 'comm').read_text().strip()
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


class Window(threading.Thread):
    """On an X connection and a thread of its own: sends _NET_WM_PING to Premiere's largest window, one at a time and at
    most four a second, and times the answer (Wine's X11 driver answers on the thread that owns the window, when that
    thread next looks at its messages); and counts the changes to Premiere's windows (X DAMAGE), so that a monitor that
    stops showing new frames shows here."""

    def __init__(self):
        super().__init__(daemon=True)
        from Xlib import X, display, error, protocol  # python-xlib
        from Xlib.ext import damage
        self.X, self.error, self.protocol, self.damage = X, error, protocol, damage
        self.d = display.Display()
        self.d.set_error_handler(lambda *_: None)  # a window that closes meanwhile
        self.root = self.d.screen().root
        self.root.change_attributes(event_mask=X.SubstructureNotifyMask)  # the answers go to the root window
        self.wm_protocols = self.d.intern_atom('WM_PROTOCOLS')
        self.ping = self.d.intern_atom('_NET_WM_PING')
        self.damaging = self.d.has_extension('DAMAGE')
        if self.damaging:
            self.d.damage_query_version()
            self.damage_notify = self.d.extension_event.DamageNotify  # python-xlib gives the event a class of its own
        self.watched = set()
        self.win, self.found, self.serial = None, 0.0, 1
        self.lock = threading.Lock()
        self.inflight = None  # serial, when it was sent, window
        self.answers = []  # ms, since the last second()
        self.changes = [0, 0]  # changes of BIG pixels or more, and pixels changed, since the last second()
        self.start()

    def find(self):
        windows, best = [], None
        for w in self.root.query_tree().children:
            try:
                cls = w.get_wm_class()
                if not cls or cls[0].lower() != 'adobe premiere pro.exe':
                    continue
                if w.get_attributes().map_state != self.X.IsViewable:
                    continue
                windows.append(w)
                if self.ping in (w.get_wm_protocols() or []):
                    g = w.get_geometry()
                    if not best or g.width * g.height > best[0]:
                        best = (g.width * g.height, w)
            except self.error.XError:
                continue
        self.win = best[1] if best else None
        while self.damaging and windows:  # Premiere's windows and the ones inside them (Wine's, for GPU drawing)
            w = windows.pop()
            if w.id not in self.watched:
                self.watched.add(w.id)
                w.damage_create(self.damage.DamageReportRawRectangles)
            try:
                windows.extend(w.query_tree().children)
            except self.error.XError:
                pass

    def run(self):
        last_send = 0.0
        while True:
            try:
                now = time.monotonic()
                if self.win is None or now - self.found > 5:
                    self.found = now
                    self.find()
                    with self.lock:
                        if self.inflight and (self.win is None or self.win.id != self.inflight[2]):
                            self.inflight = None  # that window closed, or a larger one took its place
                with self.lock:
                    free = self.inflight is None
                if self.win is not None and free and now - last_send >= .25:
                    last_send = now
                    self.serial = (self.serial + 1) & 0xffffffff or 1
                    ev = self.protocol.event.ClientMessage(window=self.win, client_type=self.wm_protocols,
                                                           data=(32, [self.ping, self.serial, self.win.id, 0, 0]))
                    with self.lock:
                        self.inflight = (self.serial, time.monotonic(), self.win.id)
                    self.win.send_event(ev, event_mask=0)
                    self.d.flush()
                select.select([self.d.fileno()], [], [], .05)
                while self.d.pending_events():
                    e = self.d.next_event()
                    arrived = time.monotonic()
                    if self.damaging and e.type & 0x7f == self.damage_notify:
                        area = e.area.width * e.area.height
                        with self.lock:
                            self.changes[1] += area
                            self.changes[0] += area >= BIG
                    elif e.type == self.X.ClientMessage and e.client_type == self.wm_protocols:
                        data = e.data[1]
                        with self.lock:
                            if data[0] == self.ping and self.inflight and data[1] == self.inflight[0]:
                                self.answers.append((arrived - self.inflight[1]) * 1000)
                                self.inflight = None
            except self.error.XError:
                self.win = None
            except Exception:
                return

    def second(self):
        """The answers since the last call (ms), how long the ping in flight has waited (ms), the changes of BIG pixels or
        more, and the megapixels changed."""
        now = time.monotonic()
        with self.lock:
            answers, self.answers = self.answers, []
            changes, self.changes = self.changes, [0, 0]
            waiting = (now - self.inflight[1]) * 1000 if self.inflight else 0
        return answers, waiting, changes[0] if self.damaging else None, changes[1] / 1e6


class GPU:
    """nvidia-smi, once a second: the GPU's shader (sm) and video decoder (dec) use in %, and its video memory in use (fb,
    MB), for the whole GPU (dmon) and for Premiere's process (pmon). On an AMD GPU with amdgpu's sysfs files: the GPU's
    busy use in % (sm) and its video memory in use (fb, MB)."""

    def __init__(self, pid):
        self.pid = str(pid)
        self.now, self.mine, self.procs, self.stopped = {}, {}, [], False
        self.total = 0
        if not shutil.which('nvidia-smi'):
            self.amd = amd_gpu()
            if not self.amd:
                raise OSError('no GPU counters')
            threading.Thread(target=self.read_amd, daemon=True).start()
            return
        self.amd = None
        try:
            self.total = int(subprocess.run(['nvidia-smi', '--query-gpu=memory.total', '--format=csv,noheader,nounits'],
                                            capture_output=True, text=True, timeout=10).stdout.split()[0])
        except (OSError, ValueError, IndexError, subprocess.SubprocessError):
            self.total = 0
        for kind in ('dmon', 'pmon'):
            p = subprocess.Popen(['nvidia-smi', kind, '-s', 'um', '-d', '1'], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, text=True)
            self.procs.append(p)
            threading.Thread(target=self.read, args=(p, kind == 'pmon'), daemon=True).start()

    def read_amd(self):
        dev = self.amd
        while not self.stopped:
            try:
                busy = int((dev / 'gpu_busy_percent').read_text().strip())
                used = int((dev / 'mem_info_vram_used').read_text().strip()) // 1024 ** 2
                self.total = int((dev / 'mem_info_vram_total').read_text().strip()) // 1024 ** 2
            except (OSError, ValueError):
                time.sleep(1)
                continue
            self.now = dict(dec=None, sm=busy, fb=used, mine=None, total=self.total)
            time.sleep(1)

    def read(self, p, per_process):
        columns = []
        for line in p.stdout:
            words = line.split()
            if words[:2] == ['#', 'gpu']:
                columns = words[1:]
            elif columns and words and words[0] == '0':
                row = dict(zip(columns, words))
                if not per_process:
                    self.now = row
                elif row.get('pid') == self.pid:
                    self.mine = row

    def second(self):
        def mb(row):
            v = row.get('fb', '-')
            return int(v) if v.isdigit() else None
        if not self.now:
            return None
        if self.amd:
            return self.now
        return dict(dec=self.now.get('dec'), sm=self.now.get('sm'), fb=mb(self.now), mine=mb(self.mine),
                    total=self.total)

    def stop(self):
        self.stopped = True
        for p in self.procs:
            p.terminate()


def amd_gpu():
    """The sysfs device folder of an AMD GPU with amdgpu's counters, else None."""
    for card in sorted(Path('/sys/class/drm').glob('card[0-9]*')):
        dev = card / 'device'
        try:
            vendor = int((dev / 'vendor').read_text().strip(), 16)
        except (OSError, ValueError):
            continue
        if vendor == 0x1002 and (dev / 'gpu_busy_percent').exists():
            return dev
    return None


def counters(pid):
    disks = {}
    for line in read('/proc/diskstats').splitlines():
        f = line.split()
        if len(f) > 12 and DISK.match(f[2]):
            disks[f[2]] = (int(f[5]) * 512, int(f[12]))  # bytes read, ms busy
    stall = {kind: number(read('/proc/pressure/' + kind), r'some .*total=(\d+)') for kind in ('io', 'memory', 'cpu')}
    zram = 0
    for mm in Path('/sys/block').glob('zram*/mm_stat'):
        try:
            zram += int(read(mm).split()[2])  # the RAM it takes
        except (ValueError, IndexError):
            pass
    status = read('/proc/%d/status' % pid)
    return dict(disks=disks, stall=stall, swapin=number(read('/proc/vmstat'), r'^pswpin (\d+)'),
                available=number(read('/proc/meminfo'), r'^MemAvailable:\s+(\d+)', 1024), zram=zram,
                rss=number(status, r'^VmRSS:\s+(\d+)', 1024), swap=number(status, r'^VmSwap:\s+(\d+)', 1024),
                read=number(read('/proc/%d/io' % pid), r'^read_bytes: (\d+)'))


def environment(pid):
    """Which of wine-speed/'s files the runner has, whether the CUDA bridge (and so NVDEC) is visible, the memory limits
    of Premiere's cgroup, and the PremiereNux settings."""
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
    group = re.search(r'^0::(.*)$', read('/proc/%d/cgroup' % pid), re.M)
    if group:
        base = Path('/sys/fs/cgroup' + group.group(1))
        limits = ['%s %s' % (k, read(base / ('memory.' + k)).strip() or '?') for k in ('high', 'max', 'swap.max', 'low')]
        lines.append('cgroup %s: memory %s' % (base.name, ', '.join(limits)))
    lines.append('PremiereNux settings: ' + (' '.join('%s=%s' % (k, v) for k, v in sorted(env.items())
                                                       if k.startswith('PRNUX_') and len(v) < 40) or 'none'))
    return lines


def percentile(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * q))] if values else 0


def main():
    args = sys.argv[1:]
    seconds, quiet, out = None, False, Path.home() / 'premierenux-playback-report.txt'
    for flag in ('--seconds', '--out'):
        if flag in args:
            i = args.index(flag)
            if flag == '--seconds':
                seconds = float(args[i + 1])
            else:
                out = Path(args[i + 1])
            del args[i:i + 2]
    if '--quiet' in args:
        args.remove('--quiet')
        quiet = True
    pid = int(args[0]) if args else premiere_pid()
    while pid is None:
        print('waiting for Premiere...', file=sys.stderr)
        time.sleep(2)
        pid = premiere_pid()
    stop = []
    signal.signal(signal.SIGINT, lambda *_: stop.append(1))
    signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
    say = Report(out, quiet)
    say('Premiere: process %d' % pid)
    for line in environment(pid):
        say(line)
    window = gpu = None
    try:
        window = Window()
    except Exception as exc:  # no X server, no python-xlib, Wine's Wayland driver: no window answers
        say('window answers and changes: not measured (%s)' % (str(exc).strip() or type(exc).__name__))
    try:
        gpu = GPU(pid)
    except OSError:
        pass
    say('Stop with Ctrl+C. Each line: seconds; the window\'s answer (the longest in that second, or how long it has had '
        'none); changes of 400 x 250 pixels or more to Premiere\'s windows (frames of video, during playback); '
        'Premiere\'s CPU use (cores) and its busiest threads; threads waiting for a disk (thread-seconds); Premiere\'s '
        'reads; busy disks; RAM available and the part zram takes; the system\'s I/O and memory stall; swap-ins; '
        'Premiere\'s memory; the GPU\'s decoder and shaders (on an AMD GPU: busy use), and video memory in use '
        '(Premiere\'s part).', False)
    threads = Threads(pid)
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
            answers, waiting, big, mpx = window.second() if window else ([], 0, None, 0)
            row = dict(t=now - start, answer=max(answers) if answers else None, answers=answers, waiting=waiting,
                       big=big, mpx=mpx, cores=sum(v[0] for v in per.values()) / span, ui=ui,
                       disk_wait=sum(v[2] for v in per.values()) * .2 / span, read=(cur['read'] - last['read']) / span,
                       busy={k: (v[1] - last['disks'][k][1]) / 10 / span for k, v in cur['disks'].items()
                             if k in last['disks']},
                       stall={k: (v - last['stall'][k]) / 1e4 / span for k, v in cur['stall'].items()},
                       swapin=cur['swapin'] - last['swapin'], available=cur['available'], zram=cur['zram'],
                       rss=cur['rss'], swap=cur['swap'], gpu=gpu.second() if gpu else None)
            for name, v in per.items():
                t = totals.setdefault(name, [0.0, 0.0, 0.0])
                t[0] += v[0]
                t[1] += v[1]
                t[2] += v[2] * .2
            row['top'] = sorted(((v[0] / span, n) for n, v in per.items()), reverse=True)[:3]
            row['waiters'] = sorted(((v[2] * .2 / span, n) for n, v in per.items() if v[2]), reverse=True)[:2]
            rows.append(row)
            last = cur
            say(line_of(row), False)
        time.sleep(.2)
    if gpu:
        gpu.stop()
    say()
    for line in summary(rows, totals):
        say(line)
    say('This report: %s' % out)


def line_of(r):
    if r['waiting'] >= FROZEN_MS and (r['answer'] is None or r['waiting'] > r['answer']):
        answer = 'none for %.1f s' % (r['waiting'] / 1000)
    elif r['answer'] is not None:
        answer = '%4.0f ms' % r['answer']
    else:
        answer = '   - '
    changes = ' | changes %d (%.0f MPx)' % (r['big'], r['mpx']) if r['big'] is not None else ''
    top = ', '.join('%s %.2f' % (n, c) for c, n in r['top'] if c >= .05)
    waiters = ', '.join('%s %.1f' % (n, w) for w, n in r['waiters'])
    disks = ' '.join('%s %.0f%%' % (k, v) for k, v in sorted(r['busy'].items()) if v >= 2)
    g, gpu = r['gpu'], ''
    if g:
        gpu = ' | ' + ('decoder %s%% ' % g['dec'] if g.get('dec') is not None else '') + 'shaders %s%%' % g['sm']
        if g['fb'] is not None:
            gpu += ', video memory %.1f%s GB' % (g['fb'] / 1024, ' of %.1f' % (g['total'] / 1024) if g['total'] else '')
            if g['mine'] is not None:
                gpu += ' (Premiere %.1f)' % (g['mine'] / 1024)
    return ('%5.0fs | answer %s%s | cpu %.2f: %s | disk wait %.1f%s | read %.0f MB/s%s | RAM available %.1f GB, zram '
            '%.1f | stall io %.0f%% mem %.0f%% | swap-in %d | Premiere %.1f GB%s' % (
                r['t'], answer, changes, r['cores'], top or '-', r['disk_wait'], ' (' + waiters + ')' if waiters else '',
                r['read'] / 1e6, ', ' + disks if disks else '', r['available'] / 2 ** 30, r['zram'] / 2 ** 30,
                r['stall']['io'], r['stall']['memory'], r['swapin'], r['rss'] / 2 ** 30, gpu))


def summary(rows, totals):
    out = ['Summary of %d s' % len(rows)]
    if not rows:
        return out
    answers = [a for r in rows for a in r['answers']]
    frozen = [r for r in rows if (r['answer'] or 0) >= FROZEN_MS or r['waiting'] >= FROZEN_MS]
    if answers or frozen:
        out.append('window answer: median %.0f ms, 95th percentile %.0f ms, longest %.0f ms; %d of %d s with an answer '
                   'of %d ms or more, or none that long' % (percentile(answers, .5), percentile(answers, .95),
                                                            max(answers + [r['waiting'] for r in rows]), len(frozen),
                                                            len(rows), FROZEN_MS))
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
        dec = [int(r['gpu']['dec']) for r in rs if r['gpu'] and str(r['gpu']['dec']).isdigit()]
        big = [r['big'] for r in rs if r['big'] is not None]
        out.append('%s (%d): %scpu %.2f cores, interface thread %.2f, disk wait %.1f, read %.0f MB/s, %s, RAM available '
                   '%.1f GB at the least, stall io %.0f%% mem %.0f%%, swap-in %d pages%s' % (
                       label, len(rs), '%.0f large changes a second, ' % (sum(big) / len(big)) if big else '',
                       mean(rs, lambda r: r['cores']), mean(rs, lambda r: (r['ui'] or (0, 0))[0]),
                       mean(rs, lambda r: r['disk_wait']), mean(rs, lambda r: r['read']) / 1e6, busy or 'disks idle',
                       min(r['available'] for r in rs) / 2 ** 30, mean(rs, lambda r: r['stall']['io']),
                       mean(rs, lambda r: r['stall']['memory']), sum(r['swapin'] for r in rs),
                       ', decoder %.0f%%' % (sum(dec) / len(dec)) if dec else ''))
    out.append('Premiere memory: up to %.1f GB, %.1f GB of it in swap; RAM available: %.1f GB at the least; zram: up '
               'to %.1f GB of RAM' % (max(r['rss'] for r in rows) / 2 ** 30, max(r['swap'] for r in rows) / 2 ** 30,
                                      min(r['available'] for r in rows) / 2 ** 30, max(r['zram'] for r in rows) / 2 ** 30))
    fb = [r['gpu'] for r in rows if r['gpu'] and r['gpu']['fb'] is not None]
    if fb:
        total = fb[0]['total']
        tight = sum(1 for g in fb if total and total - g['fb'] < 300)
        mine = [g['mine'] for g in fb if g['mine'] is not None]
        out.append('video memory: up to %.1f%s GB in use%s%s' % (
            max(g['fb'] for g in fb) / 1024, ' of %.1f' % (total / 1024) if total else '',
            ', Premiere up to %.1f GB' % (max(mine) / 1024) if mine else '',
            '; %d s with less than 300 MB free' % tight if total else ''))
    return out


if __name__ == '__main__':
    main()
