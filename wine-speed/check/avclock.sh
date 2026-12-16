#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Shows the sound clock that a video player sees under Wine: runs avclock.exe (avclock.c, built by ../build.sh with
# AVCLOCK_EXE=...) with the runner as it is, then, when files are given (winepulse.so, winmm.dll), with those in their
# place. The runner does not change: the second run uses a folder of links to the runner's files, with copies of the
# files by whose place Wine finds the others, and of the given ones. The sound goes to a null sink of its own (pactl),
# never to a speaker; with parec the script records it and finds each gap and break in the tone, to the sample. A new
# Wine prefix in TMPDIR.
#   avclock.sh AVCLOCK_EXE RUNNER_DIR [FILE...]
# ARGS gives avclock's arguments (default "mme 3 10 10": MME, 3 buffers of 10 ms, 10 s; "wasapi 10" for an
# IAudioClient); several, separated by ";", run one after the other in the same prefix ("mme 3 10 10; mme 2 5 10").
# LOAD=N keeps N busy loops running beside it, as a busy machine. Exit status 0 when every run played.
set -eu
if [ $# -lt 2 ]; then
    sed -n '3,12s/^# \{0,1\}//p' "$0"
    exit 2
fi
EXE=$1 RUNNER=${2%/}
shift 2
ARGS=${ARGS:-mme 3 10 10} LOAD=${LOAD:-0}
for f in "$EXE" "$@" "$RUNNER/bin/wine" "$RUNNER/bin/wineserver" "$RUNNER/lib/wine/x86_64-unix/ntdll.so"; do
    [ -f "$f" ] || { echo "avclock: $f not found" >&2; exit 2; }
done
for f in "$@"; do
    case "$f" in *.so | *.dll) ;; *) echo "avclock: $f: give .so and .dll files of the runner" >&2; exit 2 ;; esac
done
command -v pactl > /dev/null 2>&1 || { echo "avclock: needs pactl and a PulseAudio or PipeWire sound server" >&2; exit 2; }

t=$(mktemp -d)
sink=avclock_$$
module=
pids=()
stop_all() {
    [ ${#pids[@]} = 0 ] || kill "${pids[@]}" 2> /dev/null || true
    pids=()
}
cleanup() {
    stop_all
    for r in "$RUNNER" "$t/runner"; do
        [ ! -x "$r/bin/wineserver" ] || [ ! -d "$t/pfx" ] || WINEPREFIX="$t/pfx" "$r/bin/wineserver" -k 2> /dev/null || true
    done
    [ -z "$module" ] || pactl unload-module "$module" 2> /dev/null || true
    rm -rf "$t"
}
trap cleanup EXIT
module=$(pactl load-module module-null-sink sink_name="$sink" sink_properties=device.description=avclock rate=48000 \
    channels=2) || { echo "avclock: FAILED: no null sink for the sound" >&2; exit 1; }
export WINEPREFIX="$t/pfx" WINEDEBUG=-all DISPLAY= WAYLAND_DISPLAY= PULSE_SINK=$sink WINEDLLOVERRIDES="mscoree,mshtml="
# the whole prefix before the first run (a run would otherwise wait for its update)
"$RUNNER/bin/wine" wineboot -i > /dev/null 2>&1 || true
"$RUNNER/bin/wineserver" -w
"$RUNNER/bin/wine" reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d null /f > /dev/null 2>&1 || true
"$RUNNER/bin/wineserver" -w
[ -s "$t/pfx/.update-timestamp" ] && [ -d "$t/pfx/drive_c" ] || { echo "avclock: FAILED: no Wine prefix was made" >&2; exit 1; }
cp "$EXE" "$t/pfx/drive_c/avclock.exe"

# Wine finds its folders from the real paths of the program that runs (bin/wine, then lib/wine/x86_64-unix/wine64 and
# wine64-preloader) and of ntdll.so: these are copies, every other file a link
if [ $# -gt 0 ]; then
    mkdir -p "$t/runner/bin" "$t/runner/lib/wine"
    for f in "$RUNNER"/*; do case "${f##*/}" in bin | lib) ;; *) ln -s "$f" "$t/runner/" ;; esac; done
    for f in "$RUNNER"/bin/*; do ln -s "$f" "$t/runner/bin/"; done
    for f in "$RUNNER"/lib/*; do [ "${f##*/}" = wine ] || ln -s "$f" "$t/runner/lib/"; done
    for d in "$RUNNER"/lib/wine/*; do
        case "${d##*/}" in
            x86_64-unix | x86_64-windows)
                mkdir "$t/runner/lib/wine/${d##*/}"
                for f in "$d"/*; do ln -s "$f" "$t/runner/lib/wine/${d##*/}/"; done ;;
            *) ln -s "$d" "$t/runner/lib/wine/" ;;
        esac
    done
    real() { rm -f "$t/runner/$1"; cp -pL "$RUNNER/$1" "$t/runner/$1"; }
    real bin/wine
    real bin/wineserver
    for f in "$RUNNER"/lib/wine/x86_64-unix/*; do
        case "${f##*/}" in ntdll.so) real "lib/wine/x86_64-unix/ntdll.so" ;; *.so | *.a) ;; *) real "lib/wine/x86_64-unix/${f##*/}" ;; esac
    done
    for f in "$@"; do
        case "$f" in *.so) d=x86_64-unix ;; *) d=x86_64-windows ;; esac
        [ -e "$t/runner/lib/wine/$d/${f##*/}" ] || { echo "avclock: the runner has no lib/wine/$d/${f##*/}" >&2; exit 2; }
        rm -f "$t/runner/lib/wine/$d/${f##*/}"
        cp "$f" "$t/runner/lib/wine/$d/${f##*/}"
    done
fi

play() { # RUNNER_DIR TITLE [FILE...]: runs avclock.exe and prints what it saw
    local r=$1 i m
    shift
    echo "== $1"
    shift
    : > "$t/rec.raw"
    if command -v parec > /dev/null 2>&1; then
        parec -d "$sink.monitor" --format=s16le --rate=48000 --channels=1 --latency-msec=20 > "$t/rec.raw" &
        pids+=($!)
    fi
    for i in $(seq "$LOAD"); do sh -c 'while :; do :; done' & pids+=($!); done
    # shellcheck disable=SC2086
    (cd "$t/pfx/drive_c" && exec "$r/bin/wine" 'C:\avclock.exe' $ARGS) > "$t/out" 2> "$t/err" &
    local wine_pid=$!
    # which files the process has mapped once it plays (Wine loads winmm.dll and winepulse.so for the first sound)
    : > "$t/maps"
    while [ $# -gt 0 ] && kill -0 "$wine_pid" 2> /dev/null; do
        m=$(cat "/proc/$wine_pid/maps" 2> /dev/null) || break
        if printf '%s\n' "$m" | grep -q '/winepulse\.so$' && printf '%s\n' "$m" | grep -q '/winmm\.dll$'; then
            printf '%s\n' "$m" > "$t/maps"
            break
        fi
        sleep 0.1
    done
    wait "$wine_pid" || true
    "$r/bin/wineserver" -w
    sleep 0.3
    stop_all
    tr -d '\r' < "$t/out"
    for f in "$@"; do
        case "$f" in *.so) d=x86_64-unix ;; *) d=x86_64-windows ;; esac
        grep -qF "$r/lib/wine/$d/${f##*/}" "$t/maps" || { echo "avclock: FAILED: Wine did not load $f"; return 1; }
    done
    grep -q '^  60 fps video' "$t/out" || { tail -n 5 "$t/err"; echo "avclock: FAILED: avclock.exe did not play"; return 1; }
    [ -s "$t/rec.raw" ] && command -v python3 > /dev/null 2>&1 || return 0
    python3 -I - "$t/rec.raw" << 'PY'
import array, math, sys
# The recorded 440 Hz tone, to the sample (48 kHz, mono, s16). A gap is a run of 2 samples or more that stay near 0:
# the tone passes 0 within one sample. A break is any other place where x[n-1] + x[n+1] is not 2 cos(w) x[n], which a
# clean sine keeps within a few units: sound that was lost, repeated or moved. A drop of under 5 ms is heard as a click.
s = array.array('h', open(sys.argv[1], 'rb').read())
rate, loud, quiet, jump = 48000, 200, 40, 60
first = next((i for i, v in enumerate(s) if abs(v) > loud), None)
if first is None:
    print('sound: no tone was recorded')
    sys.exit()
last = len(s) - 1 - next(i for i, v in enumerate(reversed(s)) if abs(v) > loud)
c = 2 * math.cos(2 * math.pi * 440 / rate)
gaps, run, marks = [], 0, []
for n in range(first + 3, last - rate // 100):  # the tone starts at 0; not its last 10 ms, where it stops
    if abs(s[n]) <= quiet:
        run += 1
    else:
        if run >= 2:
            gaps.append((n - run, n))
        run = 0
    if abs(s[n - 1] + s[n + 1] - c * s[n]) > jump:
        marks.append(n)
breaks = []  # marks less than 2 ms apart are one break; one next to a gap belongs to the gap
for n in marks:
    if breaks and n - breaks[-1][1] <= rate // 500:
        breaks[-1][1] = n
    else:
        breaks.append([n, n])
other = [b for b in breaks if not any(g0 - 4 <= b[1] and b[0] <= g1 + 4 for g0, g1 in gaps)]
ms = [(g1 - g0) * 1000 / rate for g0, g1 in gaps]
print('sound: %.2f s of tone, %d gaps (%.1f ms), the longest %.1f ms, %d other breaks' %
      ((last - first + 1) / rate, len(gaps), sum(ms), max(ms, default=0), len(other)))
where = sorted([(g0, '%.1f ms gap' % m) for (g0, g1), m in zip(gaps, ms)] + [(b[0], 'break') for b in other])
if where:  # the first ones, in seconds from the start of the tone
    print('  at ' + ', '.join('%.3f s (%s)' % ((n - first) / rate, what) for n, what in where[:8]) +
          (', ...' if len(where) > 8 else ''))
PY
}

status=0
IFS=';' read -r -a configs <<< "$ARGS"
for ARGS in "${configs[@]}"; do
    # shellcheck disable=SC2086
    ARGS=$(echo $ARGS)  # without the spaces around it
    [ -n "$ARGS" ] || continue
    play "$RUNNER" "the runner's own files, LOAD=$LOAD, avclock $ARGS" || status=1
    [ $# = 0 ] || play "$t/runner" "with $*, LOAD=$LOAD, avclock $ARGS" "$@" || status=1
done
exit "$status"
