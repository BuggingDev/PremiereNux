#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Lets the threads of Premiere that a click or playback waits for run sooner. launch_premiere.sh runs it beside
Premiere (PRNUX_THREAD_HINTS=0 leaves it out).

    premiere_latency.py PID

Premiere's main thread, the playback module (ML::PlayModuleT in /proc), Display Thread, AsyncDisplaySurface and
AR::AudioPrefetch each get these hints, and so do the threads that take a frame to the screen: DXVK's (dxvk-cs runs the
Direct3D 11 commands, dxvk-submit hands them to the GPU, dxvk-queue presents), vkd3d-proton's (vkd3d_queue submits
Direct3D 12 work, vkd3d_fence tells the program when the GPU is done) and Mesa RADV's queue thread (radv_queue, on AMD
and Intel GPUs), and gdiplus_flush of wine-speed/'s gdiplus.dll
(it hands what the monitors drew by GDI to the X server). So do Wine's sound threads, by the names that wine-speed/'s
winepulse.so and winmm.dll give them: audio_client_timer (one per stream: it moves the sound on by a period and wakes
the program), audio_client_main (it talks to the sound server, and the timer waits for its answer) and winmm_devices
(it hands the buffers of waveOut, which Premiere plays through, to the stream).
  - a time slice of 0.5 ms in place of the kernel's default (1.6 ms on the test machine,
    Linux 6.12 and newer): the scheduler (EEVDF) gives a thread with a shorter slice an earlier deadline, so it runs
    sooner after it wakes up, also when other threads keep the cores busy;
  - a lower nice value, as far as RLIMIT_NICE allows (most systems allow none; Wine sets nice values from the Windows
    thread priorities in that same range, and when it raises one again, it is lowered again);
  - a minimum utilization to keep the core fast when the schedutil governor is active.
The helper uses sched_setattr where supported and falls back to chrt and uclampset.
A hint that the kernel or the tools do not have is skipped; realtime policies are never used. Threads are looked for
every 200 ms at startup, then every second for half a minute and every 3 s afterwards (a project opened later starts its
playback threads then); a thread's name is read during its first 10 s only, as Windows programs name a thread when it
starts. With NVDEC, new threads are checked every 200 ms and older names are refreshed every 3 s.
Ends when Premiere ends. Prints one line per thread it changed, with what the kernel reports then.
"""
import ctypes
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

# Linux keeps the first 15 bytes of a thread's name. Name: (nice, minimum utilization of 1024)
PLAYBACK = 'ML::PlayModuleT'
THREADS = {'Display Thread': (-7, 768), PLAYBACK: (-6, 768), 'AR::AudioPrefet': (-6, 512),
           # the way of a frame to the screen
           'AsyncDisplaySur': (-7, 512), 'dxvk-cs': (-6, 768), 'dxvk-submit': (-7, 512), 'dxvk-queue': (-7, 512),
           'vkd3d_queue': (-7, 512), 'vkd3d_fence': (-7, 512), 'radv_queue': (-7, 512), 'gdiplus_flush': (-7, 512),
           # Wine's sound threads have the nice value of a time critical thread (-11 with the installer's limit) already
           'audio_client_ti': (-11, 512), 'audio_client_ma': (-11, 512), 'winmm_devices': (-11, 512)}
MAIN = (-5, 640)
SLICE_NS = 500000


def video_server(proc):
    """Only consider the server started inside this launcher's own systemd scope."""
    prefix = os.environ.get('WINEPREFIX')
    if not prefix:
        return None
    try:
        group = (proc / 'cgroup').read_text().strip().removeprefix('0::')
        if not group.startswith('/') or not Path(group).name.startswith('premierenux-'):
            return None
        members = Path('/sys/fs/cgroup') / group.lstrip('/') / 'cgroup.procs'
        for pid in members.read_text().split():
            candidate = proc.parent / pid
            if (candidate / 'comm').read_text().strip() != 'wineserver':
                continue
            environ = (candidate / 'environ').read_bytes().split(b'\0')
            if os.fsencode('WINEPREFIX=' + prefix) in environ:
                return int(pid)
    except (OSError, ValueError):
        pass
    return None


def video_hints(proc, names, saved, server, playback_tid):
    """Keep the short frame delivery jobs ahead of background builds.

    DispatchQueue also does background work. Restore its previous priority
    once the optional NVDEC worker has drained its cache and gone idle.
    """
    active = 'prnux-video' in names.values()
    if server is not None and (active or server in saved):
        try:
            if (proc.parent / str(server) / 'comm').read_text().strip() == 'wineserver':
                names[server] = 'wineserver'
        except OSError:
            pass
    for tid, (name, previous, target) in list(saved.items()):
        if names.get(tid) != name:
            del saved[tid]
        elif not active:
            try:
                if os.getpriority(os.PRIO_PROCESS, tid) == target:
                    os.setpriority(os.PRIO_PROCESS, tid, previous)
            except OSError:
                pass
            del saved[tid]
    if active:
        for tid, name in names.items():
            # Effect workers can inherit the same name as the playback thread.
            if name == PLAYBACK and tid != playback_tid:
                continue
            if name in ('DispatchQueueWi', 'wine_threadpool', 'Adobe Premiere'):
                target = -9
            elif name == 'wineserver':
                target = -10
            elif name in THREADS or name == 'prnux-video':
                target = -11
            else:
                continue
            try:
                current = os.getpriority(os.PRIO_PROCESS, tid)
                if current > target:
                    os.setpriority(os.PRIO_PROCESS, tid, target)
                    saved.setdefault(tid, (name, current, target))
            except OSError:
                pass


def tool(name, *args):
    """Runs a util-linux tool; True when it worked."""
    path = shutil.which(name)
    if not path:
        return False
    try:
        return subprocess.run([path, *map(str, args)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=2).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def lower_nice(tid, nice):
    """False when the thread is gone."""
    try:
        if os.getpriority(os.PRIO_PROCESS, tid) > nice:
            os.setpriority(os.PRIO_PROCESS, tid, nice)
    except PermissionError:
        pass  # RLIMIT_NICE allows no lower value: the other hints do not need one
    except OSError:
        return False
    return True


def sched_field(tid, field):
    """A number of /proc/TID/sched, or None."""
    try:
        with open('/proc/%d/sched' % tid, encoding='ascii', errors='replace') as f:
            for line in f:
                if line.split(':')[0].strip() == field:
                    return int(line.split(':')[1])
    except (OSError, ValueError, IndexError):
        pass
    return None


class SchedAttr(ctypes.Structure):
    # Linux sched_attr v1. Use libc's wrappers when available (glibc 2.41+).
    _fields_ = [('size', ctypes.c_uint32), ('policy', ctypes.c_uint32),
                ('flags', ctypes.c_uint64), ('nice', ctypes.c_int32),
                ('priority', ctypes.c_uint32), ('runtime', ctypes.c_uint64),
                ('deadline', ctypes.c_uint64), ('period', ctypes.c_uint64),
                ('util_min', ctypes.c_uint32), ('util_max', ctypes.c_uint32)]


libc = ctypes.CDLL(None)
KEEP_POLICY = 0x08
UTIL_CLAMP_MIN = 0x20


def set_hints(tid, util_min):
    """Apply both hints together, preserving the thread's policy, nice and utilization ceiling."""
    if not (hasattr(libc, 'sched_getattr') and hasattr(libc, 'sched_setattr')):
        return False
    attr = SchedAttr()
    if libc.sched_getattr(tid, ctypes.byref(attr), ctypes.sizeof(attr), 0):
        return False
    if attr.policy != os.SCHED_OTHER or attr.size != ctypes.sizeof(attr):
        return False
    attr.flags |= KEEP_POLICY | UTIL_CLAMP_MIN
    attr.runtime = SLICE_NS
    attr.util_min = util_min
    return libc.sched_setattr(tid, ctypes.byref(attr), 0) == 0


def hint(tid, name, nice, util_min):
    """True when the thread got its hints."""
    try:
        if os.sched_getscheduler(tid) != os.SCHED_OTHER:
            return False
    except OSError:
        return False
    # Avoid starting two processes per thread during startup and project loads.
    # On older systems the tools can still apply each supported hint separately.
    applied = set_hints(tid, util_min)
    short = applied or tool('chrt', '--other', '--sched-runtime', SLICE_NS, '--pid', 0, tid)
    if not lower_nice(tid, nice):
        return False
    boost = applied or tool('uclampset', '-m', util_min, '-p', tid)
    try:
        now = os.getpriority(os.PRIO_PROCESS, tid)
    except OSError:
        return False
    got = sched_field(tid, 'se.slice')
    got_min = sched_field(tid, 'uclamp.min')
    print('%d %s: nice %d, slice %s, util_min %s' % (
        tid, name, now, '%d ns' % got if got is not None else ('%d ns' % SLICE_NS if short else 'default'),
        got_min if got_min is not None else (util_min if boost else 'default')), flush=True)
    return True


def watch(pid):
    proc = Path('/proc') / str(pid)
    native = os.environ.get("PRNUX_NVDEC") == "1"
    saved = {}
    server = None
    checked_server = False
    seen = {}  # tid: (its name when last read, when it was first seen)
    hinted = {}  # tid: its nice value
    playback_tid = None
    start = time.monotonic()
    refresh = start
    while True:
        try:
            # until Wine has loaded Premiere the process is still Wine's loader
            ready = (proc / 'comm').read_text().startswith('Adobe Premiere')
            tids = [int(t.name) for t in (proc / 'task').iterdir()] if ready else []
        except (OSError, ValueError):
            return
        now = time.monotonic()
        alive = set(tids)
        hinted = {tid: nice for tid, nice in hinted.items() if tid in alive}  # only Premiere's own threads are touched
        # Effect workers inherit the playback thread's Linux name. In Premiere 27,
        # opening different effects repeatedly creates sets of 12 of these. Keep
        # only the first playback thread boosted. Recheck surviving candidates
        # when it exits, even if they are past the usual name discovery window.
        if playback_tid is not None and playback_tid not in hinted:
            playback_tid = None
            seen = {tid: v for tid, v in seen.items() if tid in alive and v[0] != PLAYBACK}
        # Share thread discovery with the decoder hints. Recheck mature
        # threads periodically instead of opening every comm five times/s.
        rescan = native and now >= refresh
        if rescan:
            refresh = now + 3
        for tid in tids:
            if tid in hinted:
                if not lower_nice(tid, hinted[tid]):
                    del hinted[tid]
                if not native:
                    continue
            old = seen.get(tid)
            if old and now - old[1] > 10 and not rescan and tid not in saved:
                continue
            try:
                name = (proc / 'task' / str(tid) / 'comm').read_text(errors='replace').strip()
            except OSError:
                continue
            if old and old[0] == name:
                continue
            seen[tid] = (name, old[1] if old else now)
            if tid in hinted:
                continue
            if name == PLAYBACK and playback_tid is not None and tid != pid:
                continue
            wanted = MAIN if tid == pid else THREADS.get(name)
            if wanted and hint(tid, name, *wanted):
                hinted[tid] = wanted[0]
                if name == PLAYBACK and tid != pid:
                    playback_tid = tid
        if native or len(seen) > len(tids) + 64:  # forget the threads that ended
            seen = {tid: v for tid, v in seen.items() if tid in alive}
        # Give the UI thread its first hint while Wine is loading the workspace.
        elapsed = now - start
        if native:
            if ready and not checked_server and elapsed >= 5:
                server = video_server(proc)
                checked_server = True
            video_hints(proc, {tid: entry[0] for tid, entry in seen.items()}, saved, server, playback_tid)
        time.sleep(.2 if elapsed < 6 or native else 1 if elapsed < 30 else 3)


if __name__ == '__main__':
    watch(int(sys.argv[1]))
