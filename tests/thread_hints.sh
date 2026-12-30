#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# premiere_latency.py on a stand-in for Premiere: a process named "Adobe Premiere" whose threads take the names of
# Premiere's playback, display and audio threads, of DXVK's and vkd3d-proton's and of gdiplus_flush, after they start
# (as a Windows program names its threads), one of them only after 2 s. Each of them, and the main thread, must get the
# hints that this kernel and user allow, and no other thread. The display thread sets its nice value back after 2.5 s,
# as Wine does when a program sets a thread priority again: the helper must lower it again.
set -eu
cd "$(dirname "$0")/.."
command -v python3 > /dev/null 2>&1 || { echo "thread hints: skipped (no python3)"; exit 0; }
tmp=$(mktemp -d)
fake=
trap 'kill "$fake" 2> /dev/null || true; rm -rf -- "$tmp"' EXIT
for mode in python native; do
if [ "$mode" = native ]; then
    command -v cc >/dev/null || break
    bash latency/build.sh "$tmp/helper"
    cc -Wall -Wextra -std=c11 -O2 tests/native_latency.c -o "$tmp/native-check"
    "$tmp/native-check"
fi
python3 -I - > "$tmp/tids" <<'PY' &
import ctypes, os, sys, threading, time
libc = ctypes.CDLL(None, use_errno=True)
def name(n):
    libc.prctl(15, n.encode()[:15], 0, 0, 0)  # PR_SET_NAME, for the calling thread
def worker(n, delay):
    time.sleep(delay)
    name('ML::PlayModuleT' if n == 'EffectWorker' else n)
    first = os.getpriority(os.PRIO_PROCESS, 0)  # Linux: the calling thread's
    print(threading.get_native_id(), n, flush=True)
    if n == 'Display Thread':
        time.sleep(2.5)
        os.setpriority(os.PRIO_PROCESS, 0, max(first, os.getpriority(os.PRIO_PROCESS, 0)))
    time.sleep(60)
name('Adobe Premiere Pro.exe')
for n, delay in (('Display Thread', 0.2), ('AR::AudioPrefetch', 2.2), ('ML::PlayModuleT', 0.4),
                 ('EffectWorker', 1.6), ('ML::PlayWorker', 0.2), ('DispatchQueueWorker', 0.2),
                 ('audio_client_timer', 1.0), ('winmm_devices', 0.6), ('winmm_other', 0.2),
                 ('dxvk-cs', 0.2), ('dxvk-queue', 0.3), ('vkd3d_fence', 0.4), ('radv_queue', 0.4),
                 ('AsyncDisplaySurface', 0.5), ('dxvk-frame', 0.2), ('gdiplus_flush', 0.3)):
    threading.Thread(target=worker, args=(n, delay), daemon=True).start()
time.sleep(60)
PY
fake=$!
if [ "$mode" = native ]; then
    PRNUX_NVDEC=0 timeout 6 "$tmp/helper" watch "$fake" off > "$tmp/log" 2>&1 || true
else
    timeout 6 python3 -I scripts/premiere_latency.py "$fake" > "$tmp/log" 2>&1 || true
fi
nice_limit=$(( 20 - $(ulimit -H -e) ))  # the lowest nice value this user may set
# root (CAP_SYS_NICE) is not held to that limit: -20 is reached when this user may set any value
[ "$(nice -n -40 nice 2> /dev/null)" != -20 ] || nice_limit=-20
start=$(ps -o ni= -p "$fake" | tr -d ' ')  # the nice value the threads started with (the shell's)
fail=0
check() { # TID NAME NICE
    local line got
    line=$(grep "^$1 $2: " "$tmp/log" || true)
    if [ -z "$line" ]; then echo "thread hints: FAILED: $2 ($1) was not changed"; fail=1; return; fi
    got=$(ps -o ni= -L -p "$fake" | sed -n "$(ps -o tid= -L -p "$fake" | grep -n -w "$1" | cut -d: -f1)p" | tr -d ' ')
    want=$3; [ "$want" -lt "$nice_limit" ] && want=$nice_limit; [ "$want" -gt "$start" ] && want=$start
    [ "$got" = "$want" ] || { echo "thread hints: FAILED: $2 has nice $got, wanted $want"; fail=1; }
    case "$line" in *"slice 500000 ns"*)
        grep -q 'se.slice *: *500000$' "/proc/$fake/task/$1/sched" ||
            { echo "thread hints: FAILED: $2 reports a 0.5 ms slice, the kernel has another"; fail=1; } ;;
    esac
    echo "thread hints: $line"
}
check "$fake" 'Adobe Premiere' -5
while read -r tid n; do
    case "$n" in
        'ML::PlayModuleT') check "$tid" 'ML::PlayModuleT' -6 ;;
        'Display Thread') check "$tid" 'Display Thread' -7 ;;
        'AR::AudioPrefetch') check "$tid" 'AR::AudioPrefet' -6 ;;
        'audio_client_timer') check "$tid" 'audio_client_ti' -11 ;;
        'winmm_devices') check "$tid" 'winmm_devices' -11 ;;
        'dxvk-cs') check "$tid" 'dxvk-cs' -6 ;;
        'dxvk-queue') check "$tid" 'dxvk-queue' -7 ;;
        'vkd3d_fence') check "$tid" 'vkd3d_fence' -7 ;;
        'radv_queue') check "$tid" 'radv_queue' -7 ;;
        'AsyncDisplaySurface') check "$tid" 'AsyncDisplaySur' -7 ;;
        'gdiplus_flush') check "$tid" 'gdiplus_flush' -7 ;;
        *) if grep -q "^$tid " "$tmp/log"; then echo "thread hints: FAILED: $n was changed"; fail=1; fi ;;
    esac
done < "$tmp/tids"
[ "$(wc -l < "$tmp/log")" = 12 ] || { echo "thread hints: FAILED: wanted 12 lines:"; cat "$tmp/log"; fail=1; }
[ "$fail" = 0 ] && echo "thread hints: passed"
[ "$fail" = 0 ] || exit "$fail"
kill "$fake" 2>/dev/null || true
wait "$fake" 2>/dev/null || true
fake=
done
# Simulate a playback thread exiting after its workers have passed the
# name discovery window. No real process priorities are changed here.
python3 -IB - "$tmp" <<'PY'
import sys
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path("scripts").resolve()))
import premiere_latency as mod

root = Path(sys.argv[1]) / "proc"
proc = root / "1"
task = proc / "task"
task.mkdir(parents=True)
(proc / "comm").write_text("Adobe Premiere")
for tid in range(1, 15):
    entry = task / str(tid)
    entry.mkdir()
    (entry / "comm").write_text("Adobe Premiere" if tid == 1 else mod.PLAYBACK)
calls = []
def hint(tid, *args):
    calls.append(tid)
    return True
def tick(delay):
    assert len(calls) in (2, 3), calls
    if len(calls) == 2:
        old = task / str(next(t for t in calls if t != 1))
        (old / "comm").unlink()
        old.rmdir()
    else:
        (proc / "comm").unlink()
with patch.object(mod, "Path", return_value=root), patch.object(mod, "hint", hint), \
        patch.object(mod, "lower_nice", return_value=True), patch.object(mod.time, "sleep", tick), \
        patch.object(mod.time, "monotonic", side_effect=[0, 0, 12]):
    mod.watch(1)
assert len(set(calls)) == 3 and 1 in calls, calls
print("thread hints: playback thread replacement passed")
PY
# Native playback must use the same thread identity as normal playback.
# Count reads on a steady simulated task list and check priority restoration.
python3 -IB - "$tmp" <<'PY'
import os
import sys
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path("scripts").resolve()))
import premiere_latency as mod

# Exercise both libc versions independently of the build host.
class Scheduler:
    def sched_getattr(self, tid, ptr, size, flags):
        attr = ptr._obj
        assert tid == 123 and size == 56
        attr.size, attr.policy, attr.flags = size, os.SCHED_OTHER, 1
        attr.nice, attr.util_max = -8, 900
        return 0

    def sched_setattr(self, tid, ptr, flags):
        attr = ptr._obj
        assert tid == 123 and attr.flags == (1 | mod.KEEP_POLICY | mod.UTIL_CLAMP_MIN)
        assert attr.policy == os.SCHED_OTHER and attr.nice == -8
        assert (attr.runtime, attr.util_min, attr.util_max) == (500000, 640, 900)
        return 0

with patch.object(mod.os, "sched_getscheduler", return_value=os.SCHED_OTHER) as policy, \
        patch.object(mod.os, "getpriority", return_value=-8), patch.object(mod, "sched_field", return_value=None), \
        patch.object(mod, "lower_nice", return_value=True), patch.object(mod, "tool", return_value=True) as tool:
    with patch.object(mod, "libc", Scheduler()):
        assert mod.hint(123, 'test', -8, 640)
        tool.assert_not_called()
    with patch.object(mod, "libc", object()):
        assert mod.hint(123, 'test', -8, 640)
        assert [c.args[0] for c in tool.call_args_list] == ['chrt', 'uclampset']
        policy.return_value = os.SCHED_FIFO
        assert not mod.hint(123, 'test', -8, 640)
        assert tool.call_count == 2

root = Path(sys.argv[1]) / 'native'
proc = root / '1'
task = proc / 'task'
task.mkdir(parents=True)
(proc / 'comm').write_text('Adobe Premiere')
names = {1: 'Adobe Premiere', 2: mod.PLAYBACK, 3: mod.PLAYBACK, 4: 'DispatchQueueWi', 5: 'Other'}
for tid, name in names.items():
    (task / str(tid)).mkdir()
    (task / str(tid) / 'comm').write_text(name)
nice = {tid: 0 for tid in names}
ticks = []
reads = []
original = Path.read_text
def read(path, *args, **kwargs):
    if path.parent == task / '5':
        reads.append(path)
    return original(path, *args, **kwargs)
def tick(delay):
    assert delay == .2
    ticks.append(delay)
    if len(ticks) == 2:
        (task / '6').mkdir()
        (task / '6' / 'comm').write_text('prnux-video')
        nice[6] = 0
    elif len(ticks) == 3:
        assert nice[1] == nice[4] == -9 and nice[6] == -11
        assert sorted([nice[2], nice[3]]) == [-11, 0] and nice[5] == 0
        # Simulate an external priority change while the worker shuts down.
        nice[4] = -6
        (task / '6' / 'comm').unlink()
        (task / '6').rmdir()
    elif len(ticks) == 4:
        assert nice[1] == nice[2] == nice[3] == 0 and nice[4] == -6
        (proc / 'comm').unlink()
with patch.dict(os.environ, PRNUX_NVDEC='1'), patch.object(mod, "Path", return_value=root), \
        patch.object(mod, "video_server", return_value=None), patch.object(mod, "hint", return_value=True), \
        patch.object(mod, "lower_nice", return_value=True), patch.object(Path, "read_text", read), \
        patch.object(mod.os, "getpriority", lambda _, tid: nice[tid]), \
        patch.object(mod.os, "setpriority", lambda _, tid, val: nice.update({tid: val})), \
        patch.object(mod.time, "sleep", tick), patch.object(mod.time, "monotonic", side_effect=[0, 0, 12, 12.2, 12.4]):
    mod.watch(1)
assert len(ticks) == 4 and len(reads) == 2
print("thread hints: native discovery and priority restoration passed")
PY
