# Full-size playback on NVIDIA

This optional PremiereNux module uses the Linux FFmpeg H.264 CUVID decoder.
It targets full-size 1920×1080 BGRA requests for progressive BT.709
limited-range 8-bit 4:2:0 MP4 footage on a Wine drive. The importer continues
to handle audio, thumbnails, other pixel formats and unsupported video.
The module opens the original media for reading. It creates no media files.

Use the PremiereNux runner with Winelib on x86-64, GNU binutils, Python 3,
an NVIDIA driver and FFmpeg development files with h264_cuvid enabled.
The tested build uses FFmpeg 9.1 and libswscale 10.5.100.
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
requests to NukeAV, or `PRNUX_VIDEO_TRACE=1` to log periodic frame numbers.
Use `PRNUX_THREAD_HINTS=0` to disable thread hints. With the module enabled,
the launcher increases the CPU and I/O weights of its own systemd scope.
On machines with at least 30 GiB of RAM it also requests 10 GiB of soft
memory protection for the scope. Set `PRNUX_PRIORITY=0` to skip the scope.

The bridge is tied to [NukeAV v5.1.4](https://github.com/AnarchByte0/NukeAV/tree/v5.1.4/src/plugin/importer).
The entry points correspond to opening a video in `file.rs`, fetching a
frame in `image.rs` and handling an async read hint in `async_importer.rs`.
Only the context that successfully returned native pixels skips redundant
speculative decoding. The native reader keeps up to 56 frames
in RAM and releases them after 15 idle seconds. It prepares 32 frames
ahead and keeps recent frames available for reads that arrive out of order.
Three libswscale workers share each full-resolution conversion, using the
same BT.709 matrix, interpolation and rounding as the single-thread path.
Timestamp gaps hold the preceding source image. Preview time follows the
source timestamps.

To measure playback in Premiere, set the Program Monitor to **Full** in
a test project. Enable **Show Dropped Frame Indicator**, play the sequence
from beginning to end, then hover over the indicator to read the drop count.
The decoder trace records frame delivery to Premiere. Only the Program
Monitor reports how many frames Premiere dropped during playback.
