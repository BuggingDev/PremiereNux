# Speed and latency

How PremiereNux makes Premiere answer sooner and play more evenly under Wine, and how each part was measured.
Back to the [README](../README.md).

- [Native helper timings](#native-helper-timings)
- [The interface](#the-interface)
- [Frames on time](#frames-on-time)
- [The sound clock](#the-sound-clock)
- [Waiting and scheduling](#waiting-and-scheduling)
- [Premiere first: CPU, disk and memory](#premiere-first-cpu-disk-and-memory)
- [Thread hints](#thread-hints)
- [Media analysis](#media-analysis)

## Native helper timings

Local measurements in **milliseconds**. Each row compares the fallback with
the C helper on the same input. The profile row also covers the earlier
native launch change. These are separate tasks, so the numbers do not add
up to a Premiere startup or playback time.

| Operation | Fallback median | C median | Fallback p95 | C p95 | Median reduction |
| --- | ---: | ---: | ---: | ---: | ---: |
| Check for a running editor, idle prefix | 10.93 | 5.35 | 11.58 | 5.65 | 51.0% |
| Check prepared 27.0 profile | 67.25 | 0.63 | 72.04 | 0.74 | 99.1% |
| Return a cached FLAC import | 36.35 | 1.71 | 38.85 | 1.99 | 95.3% |
| Scan streams and keyframes, 480 MiB local MP4 | 226.10 | 118.34 | 234.22 | 123.53 | 47.7% |
| Same scan, one generated MP4 | 110.48 | 57.69 | 113.88 | 60.80 | 47.8% |
| Same scan, eight generated MP4s | 635.64 | 61.85 | 686.36 | 64.59 | 90.3% |

The [benchmark](../tools/benchmark-native.py) alternates the order, discards
one warm-up per path and measures 20 runs per path including process startup.
The p95 column is the 19th fastest of 20. All compared outputs matched.
The synthetic batch uses eight files with the same one-second H.264/AAC
content. The local file was a screen recording on an external drive.
The test reads only stream metadata and up to 600 video packets per clip.
The FLAC row excludes initial conversion and the Wine dialog's polling time.

Run from the repository root with a C compiler, pkg-config, Python 3, FFmpeg
with libx264, and development headers for json-c, libavformat,
libavcodec and libavutil. The test builds into a temporary directory.
The optional
video is opened read-only. Neither command launches Premiere.

```sh
python3 -IB tools/benchmark-native.py
python3 -IB tools/benchmark-native.py --runs 20 --clip "/path/to/video.mp4"
```

The import helper checks a whole selection before returning cached paths.
On a miss, Python coordinates conversion. Each preparation thread can reuse
a separate libavformat process across files. With `--seek`, H.264 stream
discovery and keyframe scanning share the same open file. Failed probes
fall back to ffprobe. Set `PRNUX_NATIVE_MEDIA=0` to compare the original path.
Use `PRNUX_NATIVE_LAUNCH=0` for the original session and launch checks.

## The interface

Premiere draws its panels, the timeline and the time ruler through Windows' GDI+ (Wine's `gdiplus`), on the one thread
that also takes the mouse and the keyboard. Under Wine that thread was busy for nearly all of playback, and a click or a
scroll waited for it. For that, `wine-speed/` changes two things in the runner (and two more for the sound, see
[The sound clock](#the-sound-clock)):

- **gdiplus.dll** is Wine 11.17's, with wine-staging's `gdiplus-Performance-Improvements` as the TkG runner has it,
  plus `wine-speed/gdiplus-fast.patch`:
  - a fill or clip that is one rectangle becomes one rectangle at once, in place of an edge for each scanline, sorted;
  - other shapes sort their edges in about linear time in place of `qsort`;
  - equal scanlines join before they become a GDI region, which takes rectangles one at a time;
  - blending into 32-bit bitmaps works on the pixels directly, in place of two function calls for each pixel;
  - a solid fill uses one row of its colour, in place of a buffer the size of the area; into a 32-bit bitmap it fills
    each span in one pass, and blends a colour that is not opaque again only where the pixel under it changes;
  - whether a rectangle is visible, and the bounds of the visible clip, come from the clip's rectangles without a GDI
    region; the GDI regions of other shapes are kept for the next time (the last 8);
  - text is measured in one of 8 kept memory DCs that keep their font, and the average character width of the last
    64 fonts is kept, in place of a new DC and a new font for each string; a glyph's bitmap comes in one call, not two;
  - drawing that saves the DC itself does not save it a second time (each restore selects the font, brush and pen
    again), a container's clip moves back in place of a copy, and image attributes are used again.

  One fix: Wine's GDI text path (`GDI32_GdipDrawDriverString`) gave `ExtTextOutW` its glyph positions one short, and
  `ExtTextOutW` read past the end for the advance of the last glyph. An underline or a strikeout got its length from
  whatever was there, and a long one stalled the thread for seconds while it was filled. The patch gives that advance.
  Every other result stays the same. `tests/wine_speed.sh` runs the changed region and pixel functions next to the
  original ones on millions of random shapes, rectangles and pixels. `wine-speed/check/gdipdiff.sh` runs a test program
  under Wine, once with the runner's own `gdiplus.dll` and once with the patched one, without changing the runner: it
  calls the changed GDI+ functions with random input (fills, clips, regions, text, bitmaps, DCs, metafiles, four
  threads at once) and prints every result; both print the same. Screenshots of Premiere after the same steps are
  equal to the pixel. `wine-speed/build.sh` builds the DLL from Wine's source (and the test programs, with
  `CHECK_EXE=FILE` and `BENCH_EXE=FILE`); with the same compiler (here clang 23 with lld) every build gives the same
  bytes.

  `wine-speed/gdiplus-text.patch` goes on with text, which Premiere's panels, rulers and timecodes are full of:
  - text is measured and drawn in one of 16 kept memory DCs in place of 8, and the one used least recently goes first;
    a DC that has the font keeps it, where before every string made and deleted a font, and labels in two sizes in turn
    selected a font for each string;
  - with a font up to 32 pixels high, a kept DC keeps the bitmaps of its last 128 glyphs, so a label drawn again does
    not render its glyphs again;
  - a line that holds the whole rest of the string is measured once, not twice, and the last run of a line is drawn
    without being measured; font linking (the fonts for characters that the font lacks) is set up only for text that
    has such characters;
  - an opaque pixel is stored without blending, and a clip that is one rectangle is used without GDI's region data.

  `wine-speed/check/gdipbench.sh` times text as an interface draws it: 16 short labels (panel names, timecodes, clip
  names) in four sizes of Tahoma, measured and drawn on a 32-bit bitmap and on a memory DC, under Wine with each DLL in
  turn. On the Core i5-12400F, median of 5 runs of 12800 calls each, every DLL drawing the same pixels:

  | Microseconds per call | runner's own gdiplus | with gdiplus-fast.patch | and gdiplus-text.patch |
  |---|---|---|---|
  | `GdipMeasureString` | 12.2 | 2.8 | 1.27 |
  | `GdipDrawString` on a bitmap | 66.0 | 36.9 | 6.76 |
  | `GdipDrawString` on a DC (GDI draws the glyphs) | 66.3 | 39.6 | 14.7 |

  `wine-speed/check/gdipdiff.sh` checks the text patch too: its text part measures and draws labels of 31 to 129
  characters in two sizes in turn, then in 18 other sizes and in the first two again, and compares every result and
  pixel with the runner's own DLL; `tests/wine_speed.sh` runs the changed blend function next to the original one.

  `wine-speed/gdiplus-draw.patch` does the same for images, which Premiere draws its panels, buttons, tracks and the
  thumbnails of clips with:
  - an image that GDI draws on a DC (a window, or a memory DC as Premiere's panels have) is converted only where it is
    drawn, into one of four kept scratch surfaces, in place of a new DIB section the size of the whole image for each
    draw;
  - of a premultiplied image on a 32-bit display DC, only the rectangle of the pixels that are not transparent is
    converted and drawn, nothing when all are transparent, and that rectangle is copied when all its pixels are opaque
    (AlphaBlend gives the same pixels there);
  - an image that gdiplus draws itself (on a bitmap, or scaled) is read in place when its pixels are drawn as they are,
    and a scaled one converts only the part that it shows, where a thumbnail cut out of a 640x360 frame converted the
    whole frame;
  - transparent pixels at the ends of each row are skipped, and a clip that is one rectangle needs no GDI region.

  One fix: with a line alignment other than near, `GdipMeasureCharacterRanges` and `GdipDrawString` placed the lines
  by a height that came from the stack when the layout rectangle was too narrow for its margins; it is 0 now.

  `gdipbench.sh` times images too, with the sizes and the share of transparent pixels of Premiere's own: an opaque
  panel of 961x117, a mostly transparent strip of 902x58 and an empty one, and an icon of 42x24 on a memory DC with a
  bitmap of the screen's format, as on a window; a mostly transparent strip of 961x35 on a 32-bit bitmap; a 640x360
  thumbnail drawn smaller into a cell that shows a part of it. Median of 5 runs, every DLL drawing the same pixels:

  | Microseconds per draw | runner's own gdiplus | with gdiplus-fast and gdiplus-text | and gdiplus-draw.patch |
  |---|---|---|---|
  | Opaque panel, 961x117 | 404 | 423 | 41.5 |
  | Mostly transparent strip, 902x58 | 191 | 199 | 70.5 |
  | Transparent strip, 902x58 | 190 | 202 | 8.4 |
  | Icon, 42x24 | 13.3 | 13.5 | 5.8 |
  | Strip on a bitmap, 961x35 | 66.9 | 41.1 | 20.3 |
  | Thumbnail, 640x360 drawn smaller | 379 | 366 | 72.7 |

  `GdipDrawString` on a memory DC with a DIB section went from 17.7 to 11.2 µs too: its pixels reach the DC through a
  kept scratch surface. In Premiere Pro 2027, the same 20 s of playing with L and J, stepping with the arrow keys and
  jumping with Home and End drew about 20000 images; with gdiplus-fast and gdiplus-text they took 704 and 709 ms of the
  interface thread (two runs), with gdiplus-draw.patch 243 and 247 ms. The 961x117 panel on the window took 107 to
  112 µs in place of 293 to 311, the 902x58 strips 29 in place of 105, the 961x35 strip on a bitmap 23 in place of 46
  to 54, and the timeline's thumbnails 112 to 125 in place of 382 to 462. A screenshot of Premiere after the same
  steps is equal to the pixel; in some runs the frame in the program monitor and the thumbnail of a clip on the
  timeline were not, and those differ between two runs with the new DLL as well.
- **win32u.so** keeps 64 unused fonts in place of 10 (`scripts/font_cache.py`). Premiere's interface uses 16 sizes and
  widths of Tahoma at a time, so with 10 Wine freed fonts and loaded them again more than 2000 times a second during
  playback. Each load opened the font file in FreeType and ran its hinting program.

Measured with Premiere Pro 26.5.2 in a hidden X server, on a project with a sequence of 26 game recordings. The
same steps ran with each runner: half-resolution playback, scrubbing, zooming the timeline, selecting clips, opening
menus. The table gives the time the interface thread ran per second of each step, and how long the window took to
answer the window manager's ping (`_NET_WM_PING`, about four a second): the 95th percentile and the longest. That time
is how long a click would wait.

| Step | Interface thread, ms of work per s: stock → wine-speed | Window's answer, 95th percentile / longest: stock | with wine-speed |
|---|---|---|---|
| Playback at ½ resolution | 855 → 268 | 12 / 89 ms | 2 / 3 ms |
| Scrubbing | 372 → 91 | 12 / 130 ms | 2 / 2 ms |
| Zooming the timeline | 205 → 52 | 85 / 131 ms | 2 / 4 ms |
| Selecting clips | 110 → 65 | 25 / 31 ms | 2 / 29 ms |
| Opening menus | 14 → 14 | 2 / 2 ms | 2 / 2 ms |
| Playback again | 860 → 291 | 12 / 12 ms | 2 / 15 ms |

During playback the interface thread was busy 97–98% of the time with the stock runner, and 32–36% with
`wine-speed/` (the first version of the patch, with only the region and pixel changes, gave 492 and 511 ms per s, and
54%). The longest single answer changes from run to run (zooming took 23, 39 and 68 ms in three runs with that first
version); the 95th percentile changes little. The screenshots of both runs, at the start and after the last step, are
the same.

### Timeline thumbnails and controls in Premiere 2027

For an axis-aligned nearest-neighbour draw, GDI+ can read the selected pixels
directly from a 24-bit BGR or 32-bit premultiplied bitmap. It computes the source
columns once per thumbnail. The fast path uses the original sampling order and
rounding. Draws wider than 1,024 pixels, custom image attributes and rotated
images keep the general sampler. In premultiplied control strips, transparent groups of four
pixels between icons can be skipped and opaque groups copied. Rows with fewer than
128 pixels left after trimming and straight-alpha text use the scalar loop.

A Wine 11.17 comparison with commit `6b056ce` used five alternating runs of
`gdipbench.sh`, 450 rounds each. Medians in microseconds per draw on this machine
varied with system load.

| Draw | Previous | Updated |
| --- | ---: | ---: |
| Cropped thumbnail from a 640×360 frame | 195.40 | 14.35 |
| 961×35 bitmap strip | 46.23 | 34.11 |
| Text on a bitmap | 13.71 | 13.78 |
| Text on a memory DC | 22.88 | 21.24 |

All five pairs produced identical pixel hashes. The three seeds of
`gdipdiff.sh` also matched, including 128 thumbnail cases per seed. A separate
Premiere 27.0.1 build 7 run in Xvfb opened a ten-clip sequence and the NuxLink
panel with the new DLL. These timings cover individual drawing calls only.

The Linux X11 helper also skips impossible matches when checking the seven-row
monitor seam. In a 3840×2160 synthetic repaint with a black preview on a dark
background, the check took 35 µs of CPU time at the median, down from 391 µs
(five runs of 600 checks per version).

### Launch and extensions

For an unchanged Premiere 26 or 27 profile, a C helper checks the menu colours,
audio latency, report settings, preview preferences and extension folders.
It returns the Import filter without writing to the prefix. A changed setting
or an unknown profile sends preparation through the Python routines. These still
share one interpreter. A second C helper
queries the sound server and its outputs over one PulseAudio connection.

Third-party CEP and UXP panels, NuxLink among them, are read by Python once. When
that check has nothing to change, its log lines go to `cache/extensions.state` with
a number made from the names, sizes, times and inodes of the panels' files. The next
start repeats the lines without Python while the number, `PlayerDebugMode` and CEP's
log of refused panels stay as they were. A panel with a linked folder inside it, or a
UXP list that names a folder outside `UXP\Plugins`, is read by Python at each start.

The installer and `./update.sh` build the two helpers independently with
`pkg-config` and the development files for `json-c` and `libpulse`
(`libjson-c-dev` and `libpulse-dev` on Debian and Ubuntu). With either helper
missing, its original Python or pactl path remains available.
`PRNUX_NATIVE_LAUNCH=0` disables both helpers.

Local medians over 20 warm runs per version, alternating the order, with a
private copy of Premiere 27.0.1 settings and no third-party panels.

| Operation | `af09c70` | Native launch checks |
| --- | ---: | ---: |
| Prepare unchanged settings and Import filter | 112.2 ms | 2.9 ms |
| Launcher including audio discovery | 168.3 ms | 33.0 ms |

The first row times the preparation helper alone at a fixed MME latency.
The second includes that work, detection of the Wine audio patches and a
live PipeWire server with two outputs. Wine was a stand-in, with background
helpers disabled. These timings exclude Premiere startup and playback.

With the NuxLink panel installed, before and after the panels' check is kept (medians
of 20 warm runs, two series, a copy of a Premiere 27.0.1 profile, a stand-in for Wine):

| Operation | `5c5f0b3` | Kept check |
| --- | ---: | ---: |
| Prepare settings, panels and Import filter | 66.3 ms | 2.4 ms |
| Peak memory of that step | 31.5 MB | 4.8 MB |
| Launcher up to the end of the stand-in | 106 to 108 ms | 39 to 41 ms |

The launcher then stopped doing things one after the other. The systemd scope, the sound
server's answer and the settings check run side by side, a shell waits in the scope for the
command, and the launcher no longer starts itself again for the timer slack. Time from the
launcher's start until Wine starts, medians of 25 warm runs with the same setup:

| Desktop | `5c5f0b3` | Side by side |
| --- | ---: | ---: |
| Idle | 100.5 ms | 15.8 to 16.2 ms |
| Five busy programs on 12 threads | 163 to 167 ms | 23 to 26 ms |

The helpers that Python ran before are C programs now. The worker for
[conversion on drop](../media-view/README.md#automatic-conversion-on-drop) is the one that
stays in memory. Python runs only while a file is converted.

| Worker for dropped files (200 requests, a stand-in window) | Python | C |
| --- | ---: | ---: |
| Ready after | 83.9 ms | 1.8 ms |
| Memory (PSS) while it waits | 20.5 MB | 0.3 MB |
| Answer to a drop that needs a copy, median | 0.33 ms | 0.05 ms |

Setting the OpenCL renderer in a generated project of 31 MB (AMD GPUs, one run) took 200 ms
in place of 416, and 40 ms in place of 157 when the project has it already.

This shortens the time before Wine starts. It changes nothing in Premiere itself.

#### Previous Python optimizations

Local medians over 16 runs per version, alternating the order after warm-up,
compared the new launcher with `1b85620`.

| Operation | Before | After |
| --- | ---: | ---: |
| Launcher with a stand-in for Wine | 366 ms | 225 ms |
| Fingerprint a generated extension with 10,000 files | 74.8 ms | 38.3 ms |

The first test used a private copy of a Premiere 27.0.1 prefix. It excludes editor
startup, audio probing and background helpers. The second timed just the directory
walk and metadata digest.

### Sending clips from NuxLink

For sparse multi-clip selections, NuxLink searches long tracks by start time and
checks selection on the matching cuts. It keeps Premiere’s track order for layers.
Short tracks, dense selections and hosts without sequence selection use the
original scan.

In Premiere 27.0.1 build 7 under Wine on Xvfb, sending cuts 148 and 150 from a
150-cut track took **26.5 ms** at the median, down from **60 ms**. The test
alternated implementations for ten timed sends each after one warm-up each.
All 22 requests were byte-identical. The timing ends when the Premiere panel
publishes the request, before After Effects reads it.

### Popup checks on X11

The C helper batches X11 ownership checks and reads pixels only from matching
[Premiere popups](how-it-works.md#leftover-black-popups). It waits for window events
between checks and wakes every two seconds when idle. A lit centre pixel rules out
a blank popup before the full image read.

In five Xvfb trials with a 550×79 black popup, median time from mapping to lowering
fell from 1,757 ms with the Python helper to 398 ms with the C helper. Resident memory
before the first popup was 20.9 MiB and 2.4 MiB respectively. This measures how long
a leftover popup can intercept clicks.

With `xcb-damage` available at build time and DAMAGE enabled on the X server,
the C helper waits for a repaint before rereading a lit popup. The three-sample
check for black windows still runs. Without DAMAGE the helper keeps polling.

A three-second Xvfb test left a 640×400 black popup with one lit pixel away from
the centre on screen. Counting GetImage requests in the helper gave 4 reads
(2,048,008 bytes of pixel data), down from 34 (17,408,068 bytes). Both versions
kept the popup visible.

### Forward scrubbing with NVDEC

A local test on an RTX 4060 Ti used a 1920×1080 H.264 MP4 at 59.94 fps with a keyframe every 120 frames.
Each of four runs requested frame 0 followed by 88, 165, 237, 307, 409, 496, 572, 676,
755 and 850. Skipping intermediate BGRA conversions reduced the median number of buffer
writes per run from 852 to 22. Median read latency across the 40 jumps fell from 197 ms
to 97 ms. Sequential reads in separate uncapped runs took 2.36 ms before and 2.61 ms
after. These timings depend on system load.

In Premiere 27.0.1 on Xvfb, playback at **Full** served all 960 requests for that test
clip from the native cache. The longest read took 7.57 ms. The decoder measures delivery
to Premiere. Use the [Program Monitor](../playback/README.md) to check for dropped frames.

### Holding decoded frames

The reader used to convert every decoded frame to BGRA ahead of time and copy it for Premiere. It now holds the
decoded 4:2:0 frames, which take less than half the memory, and converts the requested one into Premiere's buffer.
The same 1080p H.264 screen recording (variable rate, about 57 fps, a keyframe every 120 frames), old and new reader in
the order old, new, new, old on an RTX 4060 Ti, medians of the two runs:

| Request | Before | After |
| --- | ---: | ---: |
| Stop playback, 62 frames back | 309 / 212 ms | 3.4 / 2.4 ms |
| Every 30th frame | 64 / 50 ms | 42 / 36 ms |
| Reverse playback, frames over 16 ms | 12 / 12 of 199 | 3 / 3 of 199 |
| Playback | 3.5 / 2.4 ms | 4.3 / 3.1 ms |

153 frames read in and out of order had the same pixels. Another program used the CPU and the GPU during these runs,
so compare the columns, not the values with other sections. A single frame takes slightly longer to deliver, because
its conversion moved from the prefetch thread to the request.

In Premiere 27.0.1, with Sapphire S_Glow and Continuum BCC+Blur on that clip at **Full**, the reader's threads used
about 41% less CPU time (2.7 in place of 4.5 seconds per run, average of three runs each, under outside load).

The first playback after opening a project can still stutter while the plug-ins start. Premiere then asks for frames
far ahead, sometimes 30 at a time, faster than NVDEC decodes them (about 800 fps here). The reader spends less time
on those requests, but does not prevent them: one of four first playbacks still ran ahead.

Three other ideas gave no gain in Premiere and are not included: copying BGRA frames with several threads, page-locked
buffers for Continuum's OpenCL transfers, and sleeping in place of spinning while OpenCL works.

### Starting playback after an idle pause

Replaying the 36 clips of the TiklamaSpami v5 sequence (2560×1440, 60 fps H.264, a keyframe every 15 frames) through
the importer ABI on an RTX 4060 Ti, 2,000 full-size requests per run. Between clips the test paused for 16 s, longer
than the 15 s after which the reader releases its frames and decoder:

| First frame of the next clip | Before | After |
| --- | ---: | ---: |
| Three restarts each | 207–248 ms | 44–50 ms |
| Pause under 15 s (reader still holds its frames) | 6–12 ms | 6–12 ms |

All 2,000 frames had the same pixels as before. Two things took the time: opening the file ran the stream probe
(`avformat_find_stream_info`, 10 to 41 ms on these clips) and the released decoder made a new CUDA context (about 100
to 210 ms). MP4 and MOV headers already hold the AVC configuration, so the native NVDEC path, which checks colors and
layout on every decoded frame, now skips the probe. The CUDA device stays after idle shutdown and is reused.
The remaining 40 ms is the first NVDEC decode when the GPU has been idle, and a start in the middle of a keyframe
group decodes the frames before it at about 3 to 4 ms each.

Across cuts with 370 ms between clips the change stays within the run-to-run noise: median first frame 8.4 ms before
and 7.1 ms after, 33 of 35 cuts within 16.67 ms in both runs (2,000 frames each, same pixels). The two slowest cuts
start at frames 18 and 24 of their files, after the keyframe at frame 15, and took 18 to 23 ms and 49 to 53 ms.

### 4K playback and the alpha channel

A 41.6-second 3840×2160 H.264 clip at 20 fps lost frames at **Full** in Premiere 27.0.1, though the reader had 599 of 600
frames ready. Premiere asked for the frames one after another, about 56 ms apart, and a 20 fps clip leaves 50 ms. Most of
that time went to one loop in Premiere that copies a frame pixel by pixel to fill its alpha channel. Premiere does this
when an importer declares footage without alpha (`alphaNone`). NukeAV declares that and also fills the channel itself.
The patched NukeAV of `playback/` now declares `alphaOpaque`, which the Premiere SDK has for this case. Premiere's own
files stay as they are.

The test read the Program Monitor on Xvfb, without effects, and compared each picture with the source frames. Of the 832
frames, 597 differ enough from the one before to be told apart.

| Playback | Frames not shown |
| --- | ---: |
| Before, three runs | 69, 78 and 104 of 597 |
| After, five full runs, three of them the first playback after opening the project | 0 of 597 in each |

Other programs used the CPU and the GPU during most of these runs. Single pictures still stayed up to 126 ms in place
of 50 ms now and then. The test's own screen reader also paused for up to 77 ms, so not each of them is Premiere's.

A step back used to destroy the NVDEC session and make a new one. With a full GPU memory the new one failed
(`CUDA_ERROR_OUT_OF_MEMORY`), and the next frame took 605 ms. Clips without reordered frames now keep the session. 649
random reads gave the same bytes as reading in order. Clips with B-frames still need the new session.

Effects are another matter: with Sapphire S_Glow and Continuum BCC+Blur on this 4K clip at **Full**, Premiere showed about
two frames a second. The time went to the plug-ins and to Premiere's own code, not to the reader, on a GPU whose 8 GB
were almost full.

### Large frames on their way to the monitor

A 3840×2160 clip at 30 fps still lost about one frame in six at **Full** on a display with NVIDIA's OpenGL (Xwayland
under Mutter, as on a GNOME desktop). `frame-buffers/premierenux_frames.so`, which the launcher loads when the CUDA bridge is
installed, takes two slow steps out of the way from the GPU to the monitor:

- Premiere uploads each frame to OpenGL from its own memory, and NVIDIA's driver reorders the pixels with the CPU before
  the call returns. For 4K frames the library puts a buffer object in between, so the GPU does it. In a test program
  that uploaded 7680×4320 frames, the CPU time fell from 28 to about 11 ms, with the same pixels in the texture.
- Premiere takes a pinned buffer from CUDA for each frame and frees it again. At 7680×4320 that took 41 and 20 ms per
  frame, 73% of the display thread's time. The library hands the last buffers out again, up to 512 MiB of them, once
  the GPU has finished with them.

The reader of `playback/` changed as well. Its frames now land in pinned memory, so the GPU writes them. The driver used
to copy them with the CPU, which kept the decoder's thread 98% busy at 7680×4320; now it is about 10%. The conversion
to BGRA is our own AVX2 code. With four threads a 7680×4320 frame takes 8.4 ms in place of 31.1 ms with libswscale. The
test compares both: all colors of the video range come out the same.

Frames of the 4K clip that did not show in the Program Monitor, Premiere 27.0.1 without effects, i5-12400F and RTX 4060 Ti.
Another program (Blender) used the CPU and the GPU during most runs, for the given share of the time:

| Version | Frames not shown | Other program active |
| --- | ---: | ---: |
| Before | 79 of 495 | 100% |
| Before | 92 of 590 | 86% |
| Before | 98 of 590 | 50% |
| After | 4 of 504 | 92% |
| After | 4 of 527 | 15% |
| After | 21 of 590 | 83% |
| After | 100 of 590 | 100% |

So a busy GPU can still cost frames. `PRNUX_GL_UPLOAD=0` and `PRNUX_CUDA_CACHE=0` turn the two steps off.

#### 8K

The reader now takes HEVC, and frames up to 8192×4320. A 7680×4320 HEVC clip at 30 fps, at **Full**, went from about one
picture a second to 7 to 9. **That is not smooth playback, and on this PC it cannot be.** With a test reader that
returned at once, Premiere still showed only 7 to 10 pictures a second. A BGRA frame of this size is 133 MB, and Premiere
copies it several times between its importer, its cache, the GPU and the monitor. We estimate about 1 GB of memory
traffic for each frame in Premiere's own steps, or 32 GB/s at 30 fps. This PC's memory moved 27 GB/s in a copy test.

A proxy alone does not avoid that. In a sequence of 7680×4320, Premiere scales the proxy up to that size again at
**Full**. It takes a lower playback resolution as well. The same clip with a 1920×1080 H.264 proxy (**Enable proxies** in
Preferences > Media), pictures a second in runs of 17 to 21 seconds, some of them with Blender active:

| Playback resolution | Without a proxy | With the proxy |
| --- | ---: | ---: |
| Full | 7.4 | 8.8, 10.3 and 11.6 |
| 1/2 | 12.5 and 15.8 | 24.9 and 26.0 |
| 1/4 | not measured | 20.6 and 22.5 |

At 1/2 with the proxy, 39 and 52 of 427 frames did not show. We do not know why 1/4 was slower than 1/2.

### Fonts for Premiere's text

During playback Premiere asks Wine's `mlang.dll` for a font about 500 times a second, each time with a new font handle,
and releases it at once. Wine's cache works by handle, so every call listed the system's fonts and opened them until
one matched. `wine-speed/mlang.dll` (`mlang-font.patch`) first tries the face that matched for the same attributes in
the last second, with the same check.

GDI+ listed the fonts too, whenever Premiere made a font family by name or asked for its styles. `wine-speed/gdiplus.dll`
(`gdiplus-fonts.patch`) keeps the answers for installed families for a second.

When one font could not be read while GDI+ made its list, Wine dropped the whole list but kept its length, and the next
search for a family read address 0. One of our starts of Premiere ended this way. `gdiplus-fontlist.patch` leaves only
that font out. `wine-speed/check/fontlist.sh` makes one of the first three fonts unreadable: the earlier build stops
or finds no list, the new one keeps all families. Why the font could not be read in that start is not known.

| | Runner's own | Patched |
| --- | ---: | ---: |
| `MapFont` and `ReleaseFont` | 127.7 µs | 1.5 µs |
| `GdipCreateFontFamilyFromName` | 66.6 µs | 0.04 µs |
| `GdipIsStyleAvailable` | 8.0 µs | 0.03 µs |
| Font listing on the interface thread during playback | about 12% | about 0.3% |

720 mappings (four fonts, sizes, weights and ten code page sets, three times) gave the same face and metrics.
Family and style answers for ten names, known, substituted and missing ones, were the same as well. With the `mlang.dll`
patch alone, font listing still took about 4%.

### The length of a text

`strlen` and `wcslen` of Wine's C library look at one character after the other. `wine-speed/ucrtbase.dll`
(`ucrtbase-strlen.patch`) looks at eight bytes at a time. For 255 characters, the fastest of 21 rounds in a test program:

| | Runner's own | Patched |
| --- | ---: | ---: |
| `strlen` | 50.9 ns | 11.6 ns |
| `wcslen` | 49.7 ns | 22.1 ns |

Of the other functions that we timed, copying, memory allocation and printing take the same time within 7%, and sorting
11% less. This build takes 5 to 8 ns longer for comparing 255 characters and for reading a number, and up to 2 ns longer
for `sin`, `exp` and `powf`. None of this was measured as a gain or a loss in Premiere: an
export of 654 frames took the same number of instructions with both libraries (111.6 and 113.0 billion against 111.8
and 112.8, in runs with little other load).

## Frames on time

A frame is on the screen only once Wine has handed it to the X server. Two places held frames back there, and
PremiereNux changes both. Both were measured with test programs on Xwayland under KWin (the time from the drawing to the
change of the pixel in the X server), not with Premiere.

### Small labels

The launcher enables `PRNUX_UI_TEXT=1` for the bundled GDI+. For unrotated Adobe Clean faces up to 20 pixels
tall, the display DC path requests ClearType. On the software path only opaque, light grey labels get a modest
increase in partial coverage (at most 8 of 64 levels). Empty and solid pixels stay unchanged. The filter matches
the font and brush, so it can also affect matching text drawn by a plug-in. Set `PRNUX_UI_TEXT=0` before launch
to restore the old rasterization while keeping the allocation changes.

`gdiplus-labels.patch` reuses the font already held by a cached DC, keeps short position lists and small masks
on the stack, and avoids clearing a solid brush buffer that will be overwritten in full. In a local Wine 11.17
null-driver run with Adobe Clean Regular, 11–15 px, median of three 500-round runs, drawing a label on a bitmap
took 5.76 µs versus 6.07 µs before the patch. On a memory DC it took 9.82 µs versus 10.12 µs. These timings
measure drawing calls, not playback or whole-window latency. To measure the two rendering modes separately,
set `GDIPBENCH_FONT` to the local path of `AdobeClean-Regular.ttf` and run `gdipbench.sh` with one DLL at a
time. The pixel hashes can differ between modes.

### Drawing by GDI: the flush thread

Wine keeps what GDI draws into a window in a *window surface*, and copies it to the X server only when a thread of the
program waits for messages, or once drawing has gone on for 50 ms. On Windows the compositor takes the window up at
each refresh of the screen, whichever thread drew. A thread that only draws, as a video player's display thread does
(Premiere has *Display Thread* and *AsyncDisplaySurface*), had its frame shown only when the interface thread next
waited for messages. When the interface thread was waiting already, nothing woke it, and a frame that the next one
replaced before then was never shown.

`wine-speed/gdiplus-flush.patch` gives `gdiplus.dll` a thread, `gdiplus_flush`, that has Wine flush the window surfaces
of the program every 2 ms. It starts with the first `GdiplusStartup`, which Premiere calls before it draws its
interface. A test program whose second thread fills a child window by GDI every 60 to 90 ms, 30 times:

| The interface thread | Without the flush thread | With it |
|---|---|---|
| waits for messages | 15 of 30 frames shown (each at once, by the 50 ms rule), 15 never | 30 of 30, after 1.3 ms (median; 3.2 ms at most) |
| is never idle (each message takes 30 ms and posts the next) | 30 of 30, after 14–23 ms (median of two runs; 33 ms at most) | 30 of 30, after 1.5 ms (2.3 ms at most) |

With a period of 8 ms the median was 3.9 ms. The thread used about 3 ms of CPU time per second.

The launcher sets a period of 1 ms (the DLL's own default is 2). The same test with an idle interface thread, in a
private KWin 6.8 session on Xwayland, four runs each:

| Period | Frames shown | Median | Longest | CPU time of the thread |
|---|---|---|---|---|
| 2 ms | 30 of 30 | 1.30 to 1.72 ms | 4.2 to 6.5 ms | 1.7 to 3.3 ms per second |
| 1 ms | 30 of 30 | 0.79 to 0.99 ms | 2.0 to 3.6 ms | 3.3 to 5.0 ms per second |

`PRNUX_SURFACE_FLUSH_MS=N` sets the period in milliseconds, and 0 leaves the thread out. The launcher's thread hints
include it.

### Vulkan in a child window: the present layer

A window that DXVK or vkd3d-proton shows inside another window (a child window, as Premiere's monitors are on the
DirectX display path) gets its images through an X window off the screen. Wine copies that window into the visible one
right after each present, and the X server sometimes draws the new image there only after Wine's copy. The frame then
shows with the next present, or not at all when no present follows (a click on the timeline of a paused player).
`VK_KHR_present_wait` does not help: on Xwayland its wait ends before that drawing.

`vk-present/premierenux_present.so` is a Vulkan layer that watches such a window with the X DAMAGE extension and
returns from the present once the X server has drawn the image, so Wine's copy takes the new frame. Presents to windows
on the screen pass through unchanged. All swap chains submitted in a single call share a 100 ms deadline.
While one queue waits, others can collect their own events. If another queue reads a waiting window's
DAMAGE event, it wakes the correct waiter through a private event descriptor.

In a test with four stalled windows, a 50 ms timeout and a simulated Vulkan queue on Xvfb, the total wait
fell from 200–201 ms to 50 ms. This measures the timeout path. When a wait runs out, the layer leaves that swap chain alone for a
second, then for twice as long each time, up to a minute. The installer builds it with the system's C compiler, and the
launcher turns it on. `PRNUX_PRESENT_FIX=0` leaves it out, and `present.log` in the run's log folder says which.

A test program drew 30 frames of a new colour every 60 to 90 ms into a child window, two runs each:

| Child window | Without the layer: shown at once / with the next present / never | With the layer |
|---|---|---|
| DXVK (Direct3D 11) | 20–25 / 0–2 / 5–8 | 30 / 0 / 0 |
| Vulkan | 23–25 / 1 / 4–6 | 30 / 0 / 0 |

A present waited 0.16 to 0.19 ms in the median, and 1.65 ms at most. Of 600 frames drawn as fast as possible, 194–274
reached the screen without the layer and 584–598 with it. With about 1 ms of GPU work per frame the program presented
837–922 frames a second without the layer, but only 128–132 of 200 reached the screen; with the layer 545–637 a second,
and all of them. With about 4 ms of GPU work: 240–247 a second (154–171 of 200 shown) against 176–189 (all shown).
Windows on the screen showed every frame with and without the layer.

With the launcher's settings Premiere's monitors do not use the DirectX display path, so the layer matters for other
windows that DXVK or vkd3d-proton show, and for the monitors when DirectX display is turned back on.

## The sound clock

Premiere plays its sound through MME (Windows' `waveOut`, with the latency that the launcher sets), and a player keeps
its video in step with the sound by the clock that the sound gives: how far it has played (`waveOutGetPosition`) or
which buffers came back done (`WOM_DONE`). Under Wine 11.17 that clock moved unevenly, and the sound needed more
latency than it should:

- Wine's PulseAudio driver moves a stream on by a period of 10 ms each time its timer thread wakes, and it timed that
  thread by the sound server's clock, which PipeWire moves in steps of its own period (512 frames at 48 kHz: 10.7 ms).
  The periods came 5 to 16 ms apart, and the position stood still in between.
- `waveOutGetPosition` gave what had been sent to the sound server, not what had played: 20 ms ahead with three
  buffers of 10 ms, in steps of a buffer.
- A buffer that a program wrote while the sound played waited for the next period before it went on to the sound
  server, and a buffer came back done only at a period too, up to 10 ms after it had played. A program that keeps
  little sound queued ran dry: Premiere needed 30 ms of MME latency (25 ms left a gap of 10 ms).
- Wine asks for *time critical* priority for its sound threads on the Linux side, but makes them as system threads,
  which have no Windows thread block: the wineserver never learns their Linux thread, and they kept the name and the
  nice value of the thread that opened the sound (0 or -1 in place of -11).

`wine-speed/` changes two more files of the runner for these (the patches say what each change does and why):

- `winepulse.so` (`winepulse-clock.patch`): the timer follows the system's steady clock, held to the sound server's
  by their average distance over 32 periods, so the periods come 10 ms apart while the server still sets the rate;
  between two periods the position moves on with the clock, as far as the next period takes it; the two threads set
  their own name (`audio_client_main`, `audio_client_timer`) and nice value; and the time stamps of the sound clock no
  longer overflow after 25.6 hours of uptime.
- `winmm.dll` (`winmm-clock.patch`): `waveOutGetPosition` gives what the audio clock has played, as Windows does; a
  buffer written while the sound plays goes on to the sound server at once, and the first one queued comes back done
  as soon as the audio clock has played it; and the thread that hands the buffers of `waveOut` on (`winmm_devices`)
  runs at *time critical* priority.

`wine-speed/check/avclock.sh` measures it on a test program that plays a tone through `waveOut` in three buffers of
10 ms, reads the position about every millisecond, and shows a 60 fps video by it (frame N once the clock passes
N/60 s, so the frames should come 16.7 ms apart), with the runner's own files and with these, into a null sink of its
own; with `LOAD=12`, 12 busy loops run meanwhile (the i5-12400F of the test has 12 threads; PipeWire 1.6 with a quantum
of 512 frames). Two runs each, the lower and the higher value where they differ:

| `waveOutGetPosition` | Runner's own files | `wine-speed/` |
|---|---|---|
| Moves on in steps of | 10 ms | as often as it is read (here every 1.05 ms) |
| Steps apart: 95th percentile / longest | 14.9–15.8 / 16.0 ms | 1.1 / 1.5–2.2 ms |
| Distance from an even clock: 95th percentile / most | 7.7 / 10.8 ms | 0.8–1.1 / 1.1–1.4 ms |
| 60 fps video by it, time between frames: median / 95th percentile / longest | 17.9 / 24.2–25.2 / 30.5–30.6 ms | 16.9 / 17.0 / 18.0 ms |
| The same with 12 busy loops | 17.6–18.2 / 25.0–25.3 / 30.6–31.1 ms | 16.6–16.7 / 18.0–18.1 / 19.8–20.3 ms |
| Ahead of the buffers done (`WOM_DONE`), on average | 20 ms (the two buffers queued) | 5 ms (the part of the next buffer that has played) |

The buffers come back done 10 ms apart as before, but more evenly: 95th percentile 10.6 ms in place of 14.9–15.8 ms
(11.4–11.6 in place of 15.7 ms with 12 busy loops). A program that plays through WASAPI gets the same clock from
`IAudioClock`: frames 17.0 in place of 24.3–24.4 ms apart at the 95th percentile, and 18.1–18.2 in place of 24.1–24.3 ms
with 12 busy loops, where the longest took 20.3–29.7 in place of 30.4–31.0 ms. The tone had no gap and no other break
in these runs (`avclock.sh` checks the recording to the sample). The test machine had been up for more than 28 hours,
past the 25.6 after which the time stamps of `IAudioClock_GetPosition` overflow: with the runner's own `winepulse.so`,
a position moved on by the time since its time stamp came out negative.

How little sound a program can keep queued and still play through: the same program with fewer or shorter buffers,
10 s a run, two or three runs (one for 10 ms with 12 busy loops), the gaps in the tone found to the sample:

| Queued in `waveOut` | Runner's own files | `wine-speed/` | Runner's own, 12 busy loops | `wine-speed/`, 12 busy loops |
|---|---|---|---|---|
| 30 ms: 3 buffers of 10 ms | no gap | no gap | no gap | no gap |
| 20 ms: 2 of 10 ms | no gap; once 2 gaps, 31 ms | no gap | 2 gaps, 21–31 ms | no gap |
| 20 ms: 4 of 5 ms | 2 gaps, 31–32 ms | no gap | 2 gaps, 31–32 ms | no gap |
| 15 ms: 3 of 5 ms | 185–188 gaps, 3.0 s | no gap | 188–192 gaps, 3.1 s | no gap; once 2 gaps, 26 ms |
| 10 ms: 2 of 5 ms | 296–300 gaps, 5.5 s | no gap | 304 gaps, 5.5 s | no gap |
| 9 ms: 3 of 3 ms | 330–331 gaps, 5.9–6.0 s | no gap | 331 gaps, 6.0 s | no gap; once 2 gaps, 31 ms |

Each time the sound server runs dry, it plays a period of silence (10.7 ms), and Wine's PulseAudio driver then puts
silence in front of what comes next, up to its buffer target: about 20 ms more, so one late buffer is a gap of about
30 ms. The runner's own files gave each buffer back up to 10 ms after it had played, so 15 ms queued ran dry about 9
times a second, and 20 ms once in most runs, often at the start of playback (0.08 to 0.1 s in). With `wine-speed/`,
10 ms played through, from the start. In 60 s with 12 busy loops, 30 ms played through with both, 20 ms in four buffers
too, and 20 ms in two buffers ran dry once with `wine-speed/` (35 s in, 22 ms of gap; the runner's own files at the
start). On a sink that reports latency (a USB headset here: 64 ms), libpulse holds a stream's clock at 0 for that long
after each start; with that put in front of libpulse (`LD_PRELOAD`, on the null sink) `wine-speed/` played 30, 20, 15
and 10 ms through, and the runner's own files broke up from 20 ms down as above. The new `winmm.dll` with the runner's
own `winepulse.so`, whose clock moves only at its periods, still broke up at 15 ms (2 gaps, 32 ms), so the launcher sets
20 ms only with both files of `wine-speed/`: twice the smallest queue that played through.

Wine's own tests of mmdevapi and dsound, and those of winmm (`waveOut` and MCI with the playback that
`WINETEST_INTERACTIVE` turns on, into the default output, and capture), give the same results with these files as with
the runner's own: no failures, but for the same ones in MCI, whose video part has no window here.
Measured with the test program, not with Premiere.

### Choosing a buffer

Right-click the application menu entry to try a 10, 20 or 40 ms PulseAudio buffer request. Try 20 ms if audio breaks
up, and 40 ms if it still breaks up while the CPU is busy (a build in the background, for example). Actual playback
latency depends on the audio server and hardware. The normal launch keeps the server's default; a line
`PRNUX_AUDIO_LATENCY=20` (or 10, 40) in `~/.config/premierenux/premierenux.conf` makes it ask for that. Checked on the
RTX 4060 Ti host by recording the output sink's monitor during 15 s of a test tone: with an idle CPU 20 and 40 ms
played without a gap; with Premiere held on four cores that also ran four busy loops, 20 ms left 10–36 ms of gaps per
run and 40 ms none (three runs each). On a busy desktop (a chat client starting, a screen recorder and other programs,
19 GB in swap) 20 ms left 13 gaps (252 ms) in 14 s, 40 ms none; a buffer does not cover the stalls of a host that
swaps (one of 1.5 s in a second 40 ms run).

## Waiting and scheduling

How soon a thread of Premiere runs once it has work depends on three more things, which the installer and the launcher
set up and `doctor.sh` reports:

- **NTSync.** Wine 11.17 waits on Windows events, mutexes and semaphores in the kernel when it can open `/dev/ntsync`
  (Linux 6.14 and newer, module `ntsync`); without it each wait and each wake-up is a round trip to the wineserver
  process (the runner has no esync or fsync). Many distributions build the module but do not load it: the installer
  loads it and lists it in `/etc/modules-load.d/premierenux-ntsync.conf` for the next boots. `sync.log` in the run's
  log folder says which way Wine waits.
- **Windows thread priorities.** Wine turns them into nice values only when it may lower nice values (`RLIMIT_NICE`
  above 20, or `CAP_SYS_NICE` for the wineserver); then it maps *idle* to *time critical* onto the range that the limit
  allows. Most distributions allow no value below 0, and then Premiere's playback and audio threads count no more than
  its background work. In that case the installer writes a limit of -11 for the user
  (`/etc/security/limits.d/99-premierenux.conf`, the limit of Arch Linux's `realtime` group; it takes effect at the
  next login). In a process of normal priority Wine then gives a *time critical* thread -11, a *highest* one -3 and an
  *above normal* one -1, a *below normal* one 2 and an *idle* one 11. Wine's own sound threads on the Linux side never
  got theirs; with `wine-speed/` they run at -11 too (see [The sound clock](#the-sound-clock)).
- **Thread hints.** The launcher's scheduling helper gives the interface, playback, display and audio threads, the
  threads that take a frame to the screen (DXVK's `dxvk-cs`, `dxvk-submit` and `dxvk-queue`, vkd3d-proton's
  `vkd3d_queue` and `vkd3d_fence`, Premiere's `AsyncDisplaySurface`, `wine-speed/`'s `gdiplus_flush`) and
  Wine's sound threads a short time slice, a
  lower nice value and a minimum utilization (see [Thread hints](#thread-hints)). Adobe's `DispatchQueue`
  workers do background work too (media cache, analysis) and get none. With 12 busy loops on the 12 threads of the test
  machine, a thread that sleeps 2 ms and then works 0.1 ms, 3000 times, woke up late by 55 µs in the median, 1531 µs at
  the 99th percentile and 2986 µs at most; with the hints (nice -7, a slice of 0.5 ms) by 53, 58 and 480 µs. KWin,
  Xwayland and PipeWire run at nice -12 on the test machine, above every thread of Premiere.

## Premiere first: CPU, disk and memory

Premiere runs in a systemd scope of its own (`premierenux-<pid>.scope`, started with `systemd-run --user --scope`) with
`CPUWeight=1000`, `IOWeight=1000`, `MemorySwapMax=2G`, `ManagedOOMPreference=avoid` and `OOMPolicy=continue`. KDE and GNOME start every
application in a scope of its own with the weight 100, and the kernel shares CPU time among the scopes by weight,
whatever the nice values inside them (disk time too, on a disk with the BFQ scheduler). Checked with 26.5.2 on a
12-thread CPU while a compiler in a terminal kept about ten threads busy, playing 20 s of a 2880×1620, 60 fps, 188
Mbit/s H.264 clip at 1/2 resolution from a 5400 rpm hard disk, with the clip out of the page cache: with the CPU weight
100 Premiere dropped 798 of 1222 frames, with 1000 none, and none in this scope. With the clip in the page cache it
dropped none either way, so what fell behind were the reads from the disk. `MemorySwapMax` keeps all but 2 GiB of
Premiere in RAM. In the test, 5.3 GB of an idle Premiere had gone to swap, more than any other application had. Bringing
it back costs time, and systemd-oomd stops the application with the most swap when RAM and swap are both over 90 % full.
When the kernel's OOM killer ends one process of a scope, systemd stops the whole scope unless it has
`OOMPolicy=continue`. Plug-ins start programs of their own in Premiere's scope: BCC Particle Illusion's window grew to
15 GB, the OOM killer ended it, and systemd then ended Premiere. With `OOMPolicy=continue` only that program ends: in a
test scope capped at 12 GB the OOM killer ended `Particle Illusion.exe` at 6 GB, and Premiere went on playing. A systemd
that does not take the property for a scope gets the scope without it.
`PRNUX_PRIORITY=0` leaves the scope out; where `systemd-run --user` does not work, Premiere starts as before.

## Memory for Premiere's programs

Windows maps a program from the disk and reads a page when it is needed. Linux maps only from file offsets that are a
multiple of 4096, and Adobe lays out most of its files in steps of 512. Wine then allocates memory for the section and
reads all of it. With Premiere 27.0.1 this was 1.4 GB at each start, 770 MB of it for `Adobe Premiere Pro.exe`.

`image-maps/premierenux_images.so` maps page-aligned copies from `cache/images` instead. The launcher makes them after
the first normal end of Premiere (168 sections, 1.6 GB on the disk), so the second start is the first that gains. The
name of a copy holds the size, times and inode of the program: after an update of Premiere the old one is not used, and
goes at the next end. The mapping is private, and Adobe's files are not changed.

Premiere 27.0.1 at its Home screen, 12 s after the start, on NVMe; "cold" is with the programs out of the page cache.
Two starts without and two or three with the copies:

| | Without | With the copies |
| --- | ---: | ---: |
| Memory of all processes (PSS) | 4591 to 4611 MB | 3387 to 3446 MB |
| Read from the disk, cold | 1487 MB | 487 to 566 MB |
| First window, cold | 2.9 s | 2.0 to 2.3 s |
| Main window, cold | 5.8 s | 4.7 to 5.1 s |

The cold values without the copies are from one start. Most of what is left is Premiere's own data, such as the
export presets and the CUDA programs. Limiting glibc to two arenas saved about 80 MB more in one start, but about 180
threads would share two locks, so the launcher does not set it. `PRNUX_IMAGE_CACHE=0` turns the copies off.

## Thread hints

The [C helper](../latency/latency.c) starts Wine with the timer slack.
For a normal launch, one process watches the editor’s threads and holds the CPU
wake-up request. It uses a Linux process descriptor when available to release
the request as soon as the editor exits. Without it Premiere starts with the
kernel's defaults.

A local test compared it with the Python script that did this before. It used a stand-in process with 200 sleeping threads, five named
workers and NVDEC discovery enabled. The table shows medians of three runs
per watcher. CPU time and resident memory were sampled 3.1 seconds after
starting each watcher, with CPU wake-up requests disabled.

| Watcher measurement | Python | C |
| --- | ---: | ---: |
| Time to first reported hint | 69.04 ms | 2.94 ms |
| CPU time | 133.81 ms | 20.10 ms |
| Resident memory | 17,352 KiB | 2,248 KiB |

A separate Wine run in Xvfb opened a generated clip in Premiere 27.0.1 build 7.
The native helper used 2,200 KiB and reported 500,000 ns slices for the interface,
playback and audio threads. These measurements cover the helper alone.

Inside the scope, `premierenux-latency` gives the interface thread, the playback module (shown as
`ML::PlayModuleT` in Linux), *Display Thread*, *AsyncDisplaySurface*, *AR::AudioPrefetch*, the threads of DXVK and vkd3d-proton that
take a frame to the screen, `gdiplus_flush` and Wine's sound threads (`audio_client_timer`,
`audio_client_main` and `winmm_devices`, by the names that `wine-speed/` gives them) a time slice of 0.5 ms in place of
the kernel's default (Linux 6.12 and newer), a lower nice value where the user may set
one, and a minimum utilization. The scheduler (EEVDF) gives a thread with a shorter slice an earlier
deadline, so it runs sooner after it wakes up while other threads keep the cores busy, and the frequency governor
`schedutil` keeps the core of a thread with a minimum utilization fast while it runs (`intel_pstate` in its active mode
does not look at it). It looks for these threads while Premiere runs (a project opened later starts its playback
threads then) and lowers a nice value again when Wine raises it. No realtime policy is used. `latency.log` in the run's
log folder lists what each thread got, `doctor.sh` says which hints the kernel has, and `PRNUX_THREAD_HINTS=0` leaves
them out. `tests/thread_hints.sh` checks it on a stand-in process whose threads have Premiere's names.

While effects are applied, Premiere starts groups of worker threads that carry the playback thread's Linux name. The
helper gives its hints to the first `ML::PlayModuleT` only, and looks for a replacement when that thread ends. A thread
that the playback thread starts inherits those hints from Linux.

Where libc exposes `sched_getattr` and `sched_setattr`, the helper applies the slice and
minimum utilization together. It keeps the scheduling policy and utilization ceiling.
If these calls are unavailable or fail, it tries `chrt` and `uclampset` separately.

## Waking up on time: timer slack and idle states

Two delays come before any scheduler decision when a thread that slept wakes up for a click, a frame or a sound
buffer:

- **Timer slack.** Linux lets the timer of an ordinary thread fire up to 50 us late, to group wake-ups. The launcher
  starts Wine with 1 ns (`prctl(PR_SET_TIMERSLACK)`), so the wineserver, Premiere and every process they
  start inherit it. `PRNUX_TIMER_SLACK_NS` sets another value, 0 leaves the kernel's.
- **Deep idle states.** A core that idles in C6 to C10 takes 220 to 680 us to wake up (Intel Core i5-12400F, as
  `intel_idle` reports it). While Premiere runs, the latency helper keeps a request on `/dev/cpu_dma_latency`
  (Linux PM QoS) that holds every core in the idle states that wake up within `PRNUX_CPU_WAKE_US` microseconds:
  0 (the default) leaves polling alone, which is the shortest wake-up and the highest power draw of an idle core; 2
  also allows C1E; `off` leaves the idle states. The request ends with the launcher. The device needs write access:
  CachyOS gives it to the group `audio`, Arch Linux's `realtime-privileges` to `realtime`; `cpu.log` in the run's log
  folder says what was done, or what to do.

A test program that sleeps 2 ms 1500 times, on an idle desktop, three runs each:

| | Late by, median | 99th percentile | Longest |
|---|---|---|---|
| Kernel defaults | 54 us | 99 to 649 us | 293 to 1310 us |
| 1 ns timer slack | 3.7 us | 46 to 50 us | 77 to 203 us |
| Idle states within 2 us | 53 us | 60 to 62 us | 139 to 261 us |
| 1 ns timer slack and polling idle (the launcher's default) | 2.7 to 2.9 us | 9.8 to 10.3 us | 26 to 130 us |

With all 12 threads of the CPU busy, the same program woke 1383 us late at the 99th percentile as an ordinary thread
and 7 us with the 0.5 ms time slice of the thread hints; a realtime policy (`SCHED_RR`) gave 6.9 us, no better, so the
thread hints keep using none.

## Media analysis

Premiere 2026 analyzes every imported clip for its media search (*Media analysis* in the Import view, with a visual and
a face analyzer), and it decodes the video to do so. Importing 8 clips (4.2 GB, 7.8 minutes of 1080p at 60 and 120 fps)
kept the video decoder busy for 3.6 minutes (in 70 of 107 samples taken every 2 s), and playback from the same hard disk
dropped 1110 of 1230 frames meanwhile, with the scope above. After an import of 6 such clips with the analysis off, the
decoder was busy in 1 of 46 samples. A new preferences file therefore gets the analysis off; turn it on in the Import
view to search your clips by what they show. `doctor.sh` says when it is on.
