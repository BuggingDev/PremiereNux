# Full-size playback on NVIDIA and AMD

This optional PremiereNux module uses the Linux FFmpeg H.264 and HEVC hardware decoders.
On NVIDIA it uses NVDEC through FFmpeg’s H.264 decoder or CUVID. On AMD and Intel GPUs it uses VAAPI (FFmpeg's
`vaapi` hardware device through a DRM render node, for example
`/dev/dri/renderD128`), when the CUVID decoder is not available or cannot open.
`PRNUX_VAAPI_DEVICE` names another render node.
It handles full-size BGRA requests for progressive BT.709 limited-range
8-bit 4:2:0 MP4 footage on a Wine drive. Both dimensions must be even and
at least 128 pixels. The long edge can reach 8192 pixels and the short edge
4320 pixels, as far as the GPU decodes them: NVDEC stops at 4096 pixels for
H.264. This includes portrait footage and 720p through 8K. Playback of 8K at
Full is [not smooth](../docs/performance.md#8k). The CPU needs AVX2.
The requested dimensions must match the source. The importer continues
to handle audio, thumbnails, other pixel formats and unsupported video.
The module opens the original media for reading. It creates no media files.

Use the PremiereNux runner with Winelib on x86-64, GNU binutils, Python 3,
an NVIDIA driver (for NVDEC) or a working VAAPI render node (for AMD and
Intel GPUs), and FFmpeg development files with h264_cuvid/hevc_cuvid built
in and libva available for VAAPI. The tested NVIDIA build uses FFmpeg 9.1.
Close Premiere before installing or restoring. From the repository root run

```sh
prefix="$HOME/.local/share/premierenux/wineprefix"
python3 playback/install.py --prefix "$prefix"
```

The installer checks the upstream Windows NukeAV 5.1.4 SHA-256 and the
resulting plugin SHA-256. It saves the original outside MediaCore. To remove
the module and restore the upstream plugin run

```sh
python3 playback/install.py --prefix "$prefix" --restore
```

Rebuild after a Linux FFmpeg ABI change. Set `PRNUX_NVDEC=0` to leave frame
requests to NukeAV. Set `PRNUX_VIDEO_TRACE=1` to record decoder statistics
in the launcher's `err.log`. Both options work in `premierenux.conf`.
Run `scripts/doctor.sh` to see the latest sample. It counts requests to
the native reader, frames ready on arrival, fallbacks to the importer,
seeks and the longest time in microseconds spent serving a request after
acquiring the reader. Each newly opened reader starts its own counters.
Use `PRNUX_THREAD_HINTS=0` to disable thread hints. With the module enabled,
the launcher increases the CPU and I/O weights of its own systemd scope.
On machines with at least 30 GiB of RAM it also requests 10 GiB of soft
memory protection for the scope. Set `PRNUX_PRIORITY=0` to skip the scope.

The bridge is tied to [NukeAV v5.1.4](https://github.com/AnarchByte0/NukeAV/tree/v5.1.4/src/plugin/importer).
The entry points correspond to opening a video in `file.rs`, fetching a
frame in `image.rs` and handling an async read hint in `async_importer.rs`.
The patched plug-in also declares footage without alpha as `alphaOpaque`,
since NukeAV and the reader both fill that channel. Premiere then skips its
own [copy of each frame](../docs/performance.md#4k-playback-and-the-alpha-channel).
At a cut the reader discards the old frames and keeps a working CUDA device.
The device also stays when the reader releases its frames and decoder after 15
idle seconds, so playback starts again without a new CUDA context (about 100
ms). For progressive H.264 `avc1` clips without reordered frames, up to 60 fps
and 2560×1440 pixels by area, it can reuse the NVDEC session. For the native
NVDEC path the MP4 and MOV headers already hold the AVC configuration, so the
reader skips the stream probe (10 to 60 ms per file); it checks the decoded
format, color and layout of every frame before use. Other files keep the probe.
Subsequent clips need identical AVC configuration bytes, dimensions, time base
and frame rate, with timestamps starting at zero. After four forward steps, a
matching full-size request for frames 0–30 can switch files within the usual
350 ms multicam holdoff. Set `PRNUX_FAST_CUTS=0` to use CUVID with a fresh
decoder for each file.

When multiple importer contexts request the same file and stream, the
reader checks file identity and timestamps before sharing cached frames.
Only the context that successfully returned native pixels skips redundant
speculative decoding. The reader keeps decoded frames as 4:2:0, at most
352 MiB of them (704 MiB beyond 4K), and converts a frame to BGRA when Premiere asks for it,
straight into Premiere's buffer. It releases the frames and the decoder after
15 idle seconds; the CUDA device stays.
FFmpeg and the driver also use memory for decoding. Forward playback keeps up
to 112 frames with 48 ahead at 1080p, about 29 with 12 ahead at 3840×2160, or
14 with 6 ahead at 7680×4320.
The frames behind the playhead cover the step back that Premiere makes when
playback stops. During reverse playback, the decoder retains up to 48 earlier
frames on a seek and prepares just two ahead.
Without reordered frames, a step back or a forward jump past a keyframe
continues at the keyframe without a decoder flush, which would destroy a
CUVID session. Other forward jumps decode the frames between, without
converting them. Streams with reordered frames flush on a step back and on
jumps of more than 120 frames.
CUVID writes into pinned memory where CUDA allows it. Four threads share
the conversion of frames wider than 1920 pixels. It gives the pixels of
libswscale with accurate rounding and full chroma interpolation.
Preview time follows the source timestamps.

## Premiere playback results

Both versions played the same 84.17-second, variable-frame-rate 1920×1080 H.264 MP4
at **Full** under Wine 11.17 on Xvfb. The test used an RTX 4060 Ti, CUDA rendering,
NukeAV 5.1.4 and the optional NVDEC reader. Premiere read the original file from
a read-only mount.

| Premiere Pro | Cache hits / requests | Importer fallbacks | Longest reader call |
| --- | ---: | ---: | ---: |
| 2027 · 27.0.1 build 7 | 4,800 / 4,800 | 0 | 10.38 ms |
| 2026 · 26.5.2 build 5 | 4,800 / 4,800 | 0 | 12.83 ms |

These are the last logged counters from one run per version. The reader logs the first
request, every 120th request and each fallback. A cache hit means the frame was ready when Premiere
asked for it. Displayed frame drops were not measured in these runs.

Both versions produced sound through **PipeWire**. The source had two Opus
streams. Premiere exposed one stereo clip on A1 in both versions. The test did
not establish whether both streams were audible.

## Check for dropped frames

To measure playback in Premiere, set the Program Monitor to **Full** in
a test project. Enable **Show Dropped Frame Indicator**, play the sequence
from beginning to end, then hover over the indicator to read the drop count.
The decoder trace records frame delivery to Premiere. Only the Program
Monitor reports how many frames Premiere dropped during playback.

## Time the reader

`tools/benchmark-playback.sh` times playback, skipped frames, the step back after
a stop and reverse playback without Premiere. It needs NVDEC and FFmpeg development
files. With a second reader source it also compares the pixels of both.
[Results](../docs/performance.md#holding-decoded-frames).

```sh
tools/benchmark-playback.sh
git show ad0542b:playback/prnux-video.c > /tmp/before.c
tools/benchmark-playback.sh /path/to/1080p.mp4 /tmp/before.c
```

## Test the reader

Run these from the repository root with FFmpeg development headers and
libx264. The first run uses software decoding for machines without an NVIDIA
GPU. The second exercises both NVDEC paths. Each run generates
temporary clips up to 3840×2160 (7680×4320 with libx265), checks frame order, rapid cuts between different pictures, reverse reads, forward jumps,
timestamp gaps, buffer sizes, row padding and pixels, then removes the clips.

```sh
bash tests/playback_video.sh
TEST_NVDEC=1 bash tests/playback_video.sh
TEST_VAAPI=1 bash tests/playback_video.sh
```
