#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Keeps the CPUs out of their deep idle states while Premiere runs.

A core that idles in C6 to C10 takes 220 to 680 us (Intel Core i5-12400F) to wake up for the thread that a click, a
frame or a sound buffer waits for. A request to /dev/cpu_dma_latency (Linux PM QoS) holds every core in the idle states
that wake up within US microseconds, for as long as the file stays open: 0 leaves only polling, the shortest wake-up
and the highest power draw of an idle core. The request ends when this process does; it stops by itself when the
process WATCH_PID (the launcher) is gone.

    cpu_latency.py US WATCH_PID

The device needs write access: some distributions give it to a group (audio on CachyOS, realtime with Arch Linux's
realtime-privileges); without it this prints what to do and exits."""
import grp
import os
import signal
import stat
import struct
import sys
import time

DEV = "/dev/cpu_dma_latency"


def main():
    us, watch = int(sys.argv[1]), int(sys.argv[2])
    try:
        fd = os.open(DEV, os.O_WRONLY)
    except FileNotFoundError:
        print(f"cpu: no {DEV} in this kernel: the CPUs keep their deep idle states")
        return 0
    except PermissionError:
        st = os.stat(DEV)
        try:
            group = grp.getgrgid(st.st_gid).gr_name
        except KeyError:
            group = str(st.st_gid)
        if st.st_gid != 0 and st.st_mode & stat.S_IWGRP:
            how = f"the group {group} may write it: sudo usermod -aG {group} $USER, then log in again"
        else:
            how = ("only root may write it: a udev rule gives it to a group, e.g. "
                   "KERNEL==\"cpu_dma_latency\", GROUP=\"audio\", MODE=\"0660\" in /etc/udev/rules.d/")
        print(f"cpu: {DEV} is not writable for this user, so the CPUs keep their deep idle states ({how})")
        return 0
    os.write(fd, struct.pack("i", us))
    print(f"cpu: idle states that wake up in more than {us} us are off while Premiere runs ({DEV})", flush=True)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    while True:
        try:
            os.kill(watch, 0)
        except ProcessLookupError:
            return 0
        except PermissionError:
            pass
        time.sleep(2)


if __name__ == "__main__":
    sys.exit(main())
