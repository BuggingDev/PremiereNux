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

PremiereNux installs [NukeAV](https://github.com/AnarchByte0/NukeAV) for direct import of H.264/Opus MP4 files. NukeAV reads the original video and its audio
streams without making a converted or lower-resolution copy. Its audio conform cache is disabled so adding these clips
to a timeline does not wait for `.cfa` and `.pek` files. These options live in NukeAV's own config file; Premiere's
preferences and the source media are left unchanged.

The optional NVDEC bridge requires NukeAV 5.1.4. If you use it, keep the pinned version or [restore stock NukeAV](../playback/README.md) before upgrading.

The default installer pins a known NukeAV release and checks its SHA-256 hash. To install or update to the newest
[NukeAV release](https://github.com/AnarchByte0/NukeAV/releases/latest) (verified against the SHA-256 digest reported
by GitHub Releases), run:

```bash
python3 -I scripts/nukeav_setup.py --prefix "$WINEPREFIX" --latest
```

An MP4 file can contain AV1, VP9 or H.264 video. Some AV1 files opened with audio alone on the test machine.
With FFmpeg and ffprobe installed, run the following to print an importable path for each input.

```bash
python3 scripts/prepare_media.py "$HOME/Videos/Editing copies" /mnt/data/clip.mp4 /mnt/data/photo.webp
```

The tool returns ordinary H.264/AAC MP4s and supported still images directly. It can copy H.264 streams while
converting Opus to AAC, convert 8-bit AV1 or VP9 to H.264, and prepare PNGs from WebP, AVIF, SVG, JPEG XL, QOI, HEIC
and other pictures that FFmpeg reads. A file with sound alone (FLAC, Opus, OGG, WMA, APE, WavPack, ...) gets a WAV
with the samples' format (16 or 24-bit PCM, else 32-bit float), and subtitles (ASS, SSA, VTT, SAMI, LRC, ...) an SRT
file. High bit depth video gets a larger ProRes copy. For NVIDIA hardware it tries CUDA decoding and NVENC encoding,
and for AMD and Intel hardware VAAPI decoding and encoding, for compatible 8-bit input, with a CPU fallback. An editing copy can change compression, metadata, timing
or color. Keep the source. Copies stay in the output folder for reuse and projects link to them. Do not clear it
while projects use these files. The tool leaves 4 GiB free as a working margin. Use `--force` before the output
directory for an input that passes the initial checks yet fails to import.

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

## Files that Premiere does not import

*File > Import* uses Wine's file dialog, with `comdlg32.dll` of `wine-speed/` (`comdlg32-import.patch`). Premiere 2027
lists 103 types in its *All Supported Media* filter; the launcher adds 84 that `prepare_media.py` converts (`python3
scripts/prepare_media.py --types` prints them):

- types that Premiere does not list: WebM, FLV, OGV, MKA, FLAC, Opus, OGG, APE, WavPack, ASS, VTT, SVG, AVIF, JPEG XL,
  QOI, ...;
- types that it lists but that did not import under Wine 11.17 on the test machine: an AVI with MPEG-4 Part 2 video
  ("We were unable to open the file on disk"), and WMV and WMA, which held the import at 95% for more than 1.5 minutes
  (Wine's GStreamer lacked a plug-in, and Cancel stopped the whole import).

When you choose files of these types, the dialog runs `scripts/import_media.sh` with a job folder in Windows' `%TEMP%`
and waits. After 0.4 s a window shows the file being converted, a progress bar and *Cancel*. Premiere then gets the
editing copies in place of these files, and the other files as they are, in the order chosen. A file without a copy is
named in a message with FFmpeg's reason; *Yes* imports the others, *No* goes back to the dialog. *Cancel* stops FFmpeg
and leaves no partial copy. The copies go to `PRNUX_MEDIA_OUTPUT`, else to `~/.local/share/premierenux/editing-copies`
(`uninstall.sh` moves that folder to `~/PremiereNux-user-files-<time>/`; projects that use the copies then need them
relinked), and are reused while the source file is unchanged.

On an Intel Core i5-12400F, with Premiere 2027: a 90 s WebM in 1920x1080 (VP9 and Opus) became an H.264 copy in
6.5 s, from the click on *Open* to the end of the wait. Outside Premiere, 11 short test files (WebM, FLV, AVIF, QOI,
SVG, ASS, VTT, FLAC, Opus, OGG, a broken file) took 1.4 s.

- `PRNUX_IMPORT_CONVERT=0` turns it off: *Import* then lists what Premiere lists. Without `ffmpeg`, `ffprobe` or
  `python3` it is off, and `import.log` in the run's log folder says why.
- The *Import* page at the top left and the *Media Browser* panel are Premiere's own and still hide these types; drop
  such files on Premiere, or use *File > Import*.
- *Image Sequence* takes no converted types, and a folder chosen together with files is left out, as on Windows. The
  *Import Folder* button imports the folder's files that Premiere imports itself.

The dialog also opens larger, keeps the size that you give it (`HKCU\Software\Wine\FileDialog` in the prefix), widens
the *Name* column, and takes a selection of many files at once: Ctrl+A in a folder of 1000 files took 1.5 s with 4
selection events for Premiere, where Wine's dialog sent more than 1000 and Premiere's window did not answer for about
11 minutes.

Above the list, a button for each of your folders leads there in one click: your home folder, Desktop, Documents,
Downloads, Videos, Pictures and Music under the names that `~/.config/user-dirs.dirs` gives them (*İndirilenler*,
*Videolar*, ... on a Turkish system), and `/`. Next to them, the path box shows the folder that is open, a folder of
the Linux side by its Linux path (`/home/you/Videos` rather than `Z:\home\you\Videos`, also for a drive letter that
leads to a Linux folder); type or paste a folder there, a Linux path, `~/...` or a Windows path, and press Enter. A
path to a file opens its folder with the file chosen. The *File name* box takes Linux paths too, and Ctrl+A selects
the text of both boxes. Each dialog opens again in the folder where you last chose a file in it (by program and title,
kept in `HKCU\Software\Wine\FileDialog\Folders`) when Premiere asks for no folder of its own. Under Premiere's dark
colors the buttons' text is light (Wine drew it black on dark grey).

## Importing many presets at once

Premiere's *Import Presets* (the menu of the *Presets* bin in *Effects*) takes one `.prfpset` file, so a pack of 43
presets took 43 trips through the dialog. There you can now choose as many preset files as you like, with Ctrl+A,
Shift or Ctrl, and press *Open*: `scripts/join_presets.py` makes one preset file of them in
`~/.local/share/premierenux/joined-presets/` (removed a day later), and Premiere imports that file, so every preset
appears in the *Presets* bin at once, with the folders that a file had. Files of other types chosen together get a
message, and the dialog stays open.

Presets that are in the *Presets* bin already are left out, so importing a pack again does not add each preset a
second time as *name_1*. The joiner reads Premiere's own preset file (`Effect Presets and Custom Items.prfpset` in
`Documents/Adobe/Premiere Pro/<version>/Profile-<user>/`): a preset counts as there when it has the same PresetUID, or,
without one, the same name and effects and every setting and keyframe of it (Premiere keeps presets in a newer layout
of its own, with settings in another order and some added). A message names what was left out; when every chosen
preset is there, the dialog says so and stays open. This works for one file too: a file with nothing new to import
gets that message, and a file with nothing in the bin yet goes to Premiere as it is. Repeats among the chosen files
are left out as well. After a join, Premiere's *Import* opens in the folder the presets came from, not in the folder
of the joined file.

On the test machine, a pack of 43 presets with Cyrillic names (Sapphire, Continuum and Premiere video effects and
Premiere's audio effects) became one file of 1893 objects in about 0.1 s, all 43 showed in the *Presets* bin after one
*Open*, and each of them, dragged onto a clip, added its effects and rendered. Choosing the same 43 again with one new
preset imported only the new one, with a message naming the 43 that were there.

- `PRNUX_IMPORT_JOIN=0` turns it off: the dialog then takes one file, as in Premiere. Without `python3` it is off.
- The joined file holds the presets in the order chosen; presets with the same name but other effects or settings
  stay apart, as when the files are imported one by one.
- `PRNUX_PRESET_STORE=FILE` names Premiere's preset file when it is somewhere else, `PRNUX_PRESET_STORE=none` leaves
  the check out.

## Automatic conversion on drop

Custom Bubblewrap launchers can also enable [automatic conversion on drop and filtered access to mounted
disks](../media-view/README.md). The regular installer leaves these features off. The conversion hands its files to
Premiere as an X11 drop, so it works with Wine's X11 driver (the default) alone, and stays off with
`PRNUX_DISPLAY=wayland`.
