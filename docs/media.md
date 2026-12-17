# Media

Other disks, sandboxes, and copies of video and images that Premiere can import. Back to the [README](../README.md).

- [Other disks](#other-disks)
- [Media in a Bubblewrap sandbox](#media-in-a-bubblewrap-sandbox)
- [Editing copies](#editing-copies)
- [Automatic conversion on drop](#automatic-conversion-on-drop)

## Other disks

Wine's drive Z: is the Linux root, so Premiere's import dialog and Media Browser reach
`/mnt/data/clips` as `Z:\mnt\data\clips`. A disk that udisks2 calls removable (a USB disk) also gets a drive letter of
its own while it is mounted, and a file dropped from the file manager arrives with that letter. When such a disk comes
back under another device name, Wine adds a second letter and the first one keeps working, so the paths in a project
stay valid as long as the disk is mounted at the same place. Checked with Wine 11.17 on a USB hard disk with NTFS
(`ntfs3`), in a folder with 237 files: the listing, and reads of ten 1080p clips (the first and the last MiB with
unbuffered overlapped reads, and a mapped view), all through Unicode names such as `!maç.mp4`; two internal NTFS SSDs
were reached through Z:. `doctor.sh` lists the drive letters.

## Media in a Bubblewrap sandbox

Wine only sees the folders available inside the sandbox. If a file manager
drop reports *File Import Failure*, check the source path inside the sandbox first. Map each media folder read-only
at its original Linux path. This keeps drag and drop, the Import dialog and saved project paths consistent. Leave
projects, exports and the media cache in a writable folder on a fast local disk.

For a custom Bash wrapper, create a host file with one absolute directory per line, for example
`/mnt/data/Clips` or `/run/media/alex/SSD/Video`. Use literal names without quotes or shell escapes.
Keep the script and list outside the sandbox's writable folders. Add the following before starting Bubblewrap.

```bash
source /path/to/PremiereNux/scripts/media_mounts.sh
media_args=()
prnux_media_mounts media_args "$HOME/.config/premierenux/media-dirs"
# Include "${media_args[@]}" after the base mounts and before the command in your bwrap invocation.
```

The helper accepts directories under `/mnt`, `/media` and `/run/media`. It skips missing or redirected paths.
Mount the disk before starting Premiere. Restart Premiere after adding a folder or reconnecting a disk.
The regular launcher runs without Bubblewrap and needs no list. With Premiere 2027 and Wine 11.17, a single
drop of 235 H.264 clips from a read-only NTFS folder with spaces and Turkish letters imported all 235.
The saved project reopened with the same 235 clips. An AV1 MP4 on a second disk imported as audio only on
the same machine. A ProRes copy of that file included video and audio.

In the X11 sandbox, the media worker checks up to three files at a time. It keeps the selection order
and runs only one conversion at a time per output folder. Native media can finish probing while another
process encodes a copy. When Wine accepts the original drop position, delivery proceeds immediately.

## Editing copies

An MP4 file can contain AV1, VP9 or H.264 video. Some AV1 files opened with audio alone on the test machine.
With FFmpeg and ffprobe installed, run the following to print an importable path for each input.

```bash
python3 scripts/prepare_media.py "$HOME/Videos/Editing copies" /mnt/data/clip.mp4 /mnt/data/photo.webp
```

The tool returns ordinary H.264/AAC MP4s and supported still images directly. It can copy H.264 streams while
converting Opus to AAC, convert 8-bit AV1 or VP9 to H.264, and prepare PNGs from WebP or AVIF. High bit depth
video gets a larger ProRes copy. For supported NVIDIA hardware it tries GPU decoding and encoding for compatible
8-bit input, with a CPU fallback. An editing copy can change compression, metadata, timing or color. Keep the
source. Copies stay in the output folder for reuse and projects link to them. Do not clear it while projects
use these files. The tool leaves 4 GiB free as a working margin. Use `--force` before the output directory for
an input that passes the initial checks yet fails to import.

### A click on the timeline shows its frame sooner

To show the frame a click jumps to, a decoder starts at the key
frame before it and decodes every frame up to it. FFmpeg puts a key frame every 250 frames by default, and screen and
game recorders often do the same, so a click could wait for hundreds of frames. The H.264 copies of `prepare_media.py`
have a key frame every 15 frames, and `--seek` (in place of `--force`) also makes such a copy of an H.264 video that
Premiere would import as it is when its key frames are more than 30 frames apart; its AAC audio is kept, and other files
are handled as without it:

```bash
python3 scripts/prepare_media.py --seek "$HOME/Videos/Editing copies" /mnt/data/recording.mp4
```

Measured with FFmpeg's H.264 decoder in place of Premiere's, on 12 s of 1080p60 video (a moving image with noise) with a
key frame every 250 frames and on its `--seek` copy (NVENC, 6% larger), 40 random frames: decoding up to a frame took
315 ms in the median and 588 ms at the 90th percentile with four threads, and 38 and 61 ms with the copy (with one
thread 1032 and 1791 ms, and 80 and 154 ms). With libx264 a key frame every 15 frames made the file 14% larger than one
every 250. Copies made before this change keep their key frames; `--seek` makes a new one.

## Automatic conversion on drop

Custom Bubblewrap launchers can also enable [automatic conversion on drop and filtered access to mounted
disks](../media-view/README.md). The regular installer leaves these features off. The conversion hands its files to
Premiere as an X11 drop, so it works with Wine's X11 driver (the default) alone, and stays off with
`PRNUX_DISPLAY=wayland`.
