#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare native helpers against the fallback paths in a temporary installation."""
import argparse
import math
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import tempfile
from time import perf_counter_ns

ROOT = Path(__file__).resolve().parents[1]
PYTHON = [sys.executable, "-IB"]
# Run the real preparation entry points, including process startup and shutdown.
PROBE = """
import sys
from pathlib import Path
sys.path.insert(0, str(Path('scripts').resolve()))
import prepare_media as media
for path in map(Path, sys.argv[1:]):
    m = media.probe(path, seek=True)
    v = m.video
    print(v['codec_name'], v['pix_fmt'], v['width'], v['height'], round(m.duration, 4),
          m.codecs, m.gap or media.keyframe_gap(path))
"""


def compare(label, commands, envs, runs, before=None, read=None):
    samples = [[], []]
    for trial in range(runs + 1):
        results = []
        for side in (0, 1) if trial % 2 == 0 else (1, 0):
            if before:
                before()
            start = perf_counter_ns()
            proc = subprocess.run(commands[side], env=envs[side], check=True, stdout=subprocess.PIPE, timeout=90)
            elapsed = (perf_counter_ns() - start) / 1e6
            results.append((proc.stdout, read() if read else None))
            if trial:
                samples[side].append(elapsed)
        if results[0] != results[1]:
            raise RuntimeError(f"{label} produced different results")
    left, right = map(median, samples)
    p95 = [sorted(times)[math.ceil(runs * .95) - 1] for times in samples]
    print(f"| {label} | {left:.2f} | {right:.2f} | {p95[0]:.2f} | {p95[1]:.2f} | "
          f"{(1 - right / left) * 100:.1f}% | match |", flush=True)


def benchmark(home, args):
    os.chdir(home)
    scripts, lib = home / "scripts", home / "lib"
    shutil.copytree(ROOT / "scripts", scripts)
    subprocess.run(["bash", ROOT / "launch/build.sh", lib], check=True)
    latency = lib / "premierenux-latency"
    subprocess.run(["bash", ROOT / "latency/build.sh", latency], check=True)
    for name in ("fonts", "import", "prepare", "probe"):
        if not (lib / ("premierenux-" + name)).is_file():
            sys.exit("Need pkg-config and headers for glib-2.0, json-c, libavformat, libavcodec and libavutil")
    prefix, out, job = home / "prefix", home / "copies", home / "job"
    user, pp = prefix / "drive_c/users/tester", home / "editor"
    fonts = prefix / "drive_c/windows/Fonts"
    for folder in (out, job, user, fonts, pp / "AMT", home / "logs", home / "guards"):
        folder.mkdir(parents=True)
    base = {k: v for k, v in os.environ.items() if not k.startswith("PRNUX_")}
    base.update(PRNUX_CONFIG="/dev/null", PRNUX_HOME=str(home), WINEPREFIX=str(prefix), PP_DIR=str(pp),
                PRNUX_MEDIA_OUTPUT=str(out), USER="tester")
    old = dict(base, PRNUX_NATIVE_MEDIA="0", PRNUX_NATIVE_LAUNCH="0")
    new = dict(base, PRNUX_NATIVE_MEDIA="1", PRNUX_NATIVE_LAUNCH="1",
               PATH=str(home / "guards") + ":" + base["PATH"])
    # A silent fallback must not look like a successful native measurement.
    for command in ("ffprobe", "python3", "pgrep"):
        guard = home / "guards" / command
        guard.write_text("#!/bin/sh\ntouch unexpected-fallback\nexit 99\n")
        guard.chmod(0o755)

    (pp / "AMT/application.xml").write_text('<Data key="ProductVersion">27.0.1</Data>')
    sys.path.insert(0, str(scripts))
    import dark_menu
    reg = dark_menu.changes("").replace("[HKEY_CURRENT_USER\\", "[").replace("\\", "\\\\")
    reg += '\n' + r'[Software\\Microsoft\\Windows\\CurrentVersion\\ThemeManager]' + '\n"ThemeActive"="0"\n'
    (prefix / "user.reg").write_text(reg)
    prepare = PYTHON + [scripts / "launch_prepare.py", home / "logs", user, "20"]
    subprocess.run(prepare, env=old, check=True, stdout=subprocess.DEVNULL)
    clip = home / "örnek 0.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=128x96:rate=30",
                    "-f", "lavfi", "-i", "sine=sample_rate=48000", "-t", "1", "-c:v", "libx264",
                    "-g", "10", "-c:a", "aac", clip], check=True)
    clips = [clip]
    for i in range(1, 8):
        clips.append(home / f"örnek {i}.mp4")
        shutil.copyfile(clip, clips[-1])
    audio = home / "✳ YENİ ses.flac"
    subprocess.run(["ffmpeg", "-v", "error", "-i", clip, "-vn", "-c:a", "flac", audio], check=True)
    (job / "request").write_bytes(os.fsencode(audio) + b"\0")
    dialog = [scripts / "import_media.sh", job]
    subprocess.run(dialog, env=old, check=True)
    result = job / "result"
    if not result.read_bytes().startswith(b"copy\t"):
        raise RuntimeError("Could not prepare the cached import")

    print(f"{args.runs} measured runs per path, one warm-up each. Times in ms. Lower is faster.")
    print("| Operation | Old median | C median | Old p95 | C p95 | Median reduction | Output |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | --- |")
    def test(name, commands, **kwargs):
        compare(name, commands, [old, new], args.runs, **kwargs)
        if (home / "unexpected-fallback").exists():
            raise RuntimeError(f"{name} unexpectedly used a fallback")

    pids = ["bash", "-c", ". scripts/common.sh; prnux_prefix_pids 'Adobe Premiere Pro[.]exe'"]
    test("Idle session lookup", [pids, pids])
    test("Prepared 27.0 profile", [prepare, [lib / "premierenux-prepare", user, "20"]])
    if args.runner:
        fontargs = [args.runner / "bin", prefix, "1"]
        def font_data():
            files = {p.name: p.read_bytes() for p in fonts.iterdir()}
            if set(files) != {"tahoma.ttf", "tahomabd.ttf"}:
                raise RuntimeError("Expected the pinned Wine 11.17 Tahoma fonts")
            for path in fonts.iterdir():
                path.unlink()
            return files
        test("Prepare two font files", [PYTHON + [scripts / "ui_fonts.py", *fontargs],
                                        [lib / "premierenux-fonts", *fontargs]], read=font_data)
    test("Repeat FLAC import", [dialog, dialog], before=result.unlink, read=result.read_bytes)
    if args.clip:
        probe = PYTHON + ["-c", PROBE, args.clip]
        test("Streams and keyframes, local video", [probe, probe])
    for count in (1, 8):
        probe = PYTHON + ["-c", PROBE, *clips[:count]]
        test(f"Streams and keyframes, {count} MP4", [probe, probe])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--clip", type=Path, help="also read the streams and keyframes of a local video")
    parser.add_argument("--runner", type=Path, help="optional Wine runner with original Tahoma files")
    options = parser.parse_args()
    if options.runs <= 0:
        parser.error("--runs must be positive")
    if options.clip:
        options.clip = options.clip.resolve(strict=True)
        if not options.clip.is_file():
            parser.error("--clip must be a local video file")
    if options.runner:
        options.runner = options.runner.resolve()
    with tempfile.TemporaryDirectory() as directory:
        benchmark(Path(directory).resolve(), options)
