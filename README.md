# PremiereNux

Install Adobe Premiere Pro 2024, 2026 or 2027 on Linux with one command.

PremiereNux sets up Wine (TkG staging) with DXVK and vkd3d-proton, and copies **your own** Premiere Pro
and the few Adobe and Microsoft components it needs from a Windows installation. It follows the
[MattKC forum guide](https://forum.mattkc.com/viewtopic.php?t=337) and adds what Premiere Pro 24.4, 2026 and 2027 need
beyond it. With its patched gdiplus and a larger font cache, Premiere's interface thread does about half the work under
Wine, and the threads that a click or playback waits for run first (see [Speed](#speed)).
The GPU stack is the one of [NuxFX](https://github.com/BuggingDev/NuxFX).

PremiereNux contains no Adobe software.

## Screenshots

Premiere Pro 2026 after the install. Every image shows the Premiere window only.

![Home screen](docs/screenshots/03-home.png)

Edit workspace: an Ellipse Mask drawn in the Program monitor, its settings in Effect Controls.

![Edit workspace with an Ellipse Mask](docs/screenshots/04-mask-draw.png)

After *Change to Opacity Mask*: the clip shows only inside the ellipse.

![The mask as an Opacity Mask](docs/screenshots/05-mask-opacity.png)

A frame of the exported H.264 file (1920x1080, 20 s): the mask is in the output.

![Frame of the exported MP4](docs/screenshots/06-exported-frame.png)

Object Mask (the AI tool) on a test clip, a red disc that crosses a gradient. One click on the disc makes the mask:

![Object Mask on the first frame](docs/screenshots/07-object-mask.png)

After *Track forward* the mask sits on the disc at the last frame:

![Object Mask on the last frame](docs/screenshots/08-object-mask-tracked.png)

A frame of the exported H.264 file (2.4 s, 1280x720) with the mask changed to an Opacity Mask and Black & White applied:
only the disc is left, in grey, in the middle of the frame.

![Frame of the exported MP4 with the Object Mask](docs/screenshots/09-object-mask-export.png)

The installer (`./install.sh --dry-run` shows the plan and changes nothing):

![The installer's plan](docs/screenshots/01-installer-plan.png)

The end of a second run, with everything already installed (finished parts are skipped):

![The end of an installer run](docs/screenshots/02-installer-done.png)

The test machine (`fastfetch`):

<img src="docs/screenshots/10-fastfetch.png" alt="fastfetch: Arch Linux x86_64, Intel Core i5-12400F, NVIDIA GeForce RTX 4060 Ti, Wine 11.17, Premiere Pro 2026" width="640">

## Install

```sh
git clone https://github.com/BuggingDev/PremiereNux.git
cd PremiereNux
./install.sh
```

The installer asks where the Windows files are, shows the plan, asks once, then installs without further input
(about 15 minutes, most of it downloads and copying; about 15 GB of disk). `sudo` is used for packages,
`vm.max_map_count`, the `ntsync` module and the nice limit (see [Waiting and scheduling](#waiting-and-scheduling)).
Run it again at any time: finished parts are skipped; an installation of an older PremiereNux gets the new scripts and
DLLs this way.

### Install from Set-up.exe

Install Wine and its matching wineserver first. Mount or extract your trusted Adobe
media and keep the files together. Choose one command below.

```sh
./install.sh --setup "/path/to/Adobe Media/Set-up.exe" --yes
./install.sh --setup "/path/to/Adobe Media" --yes --cuda
./install.sh --setup "/path/to/Adobe Media" --dry-run
```

A directory search checks the top level and one level below it, ignoring case.
If several installers match, pass the exact file. The dry run checks the media path
without starting Wine. Each real setup run creates a fresh setup prefix under
`$XDG_DATA_HOME/premierenux-setup` (normally `~/.local/share/premierenux-setup`).
Allow space for both copies. A Wine prefix does not isolate executables from your files.

Complete Adobe's prompts using the default C: location and close the installer.
PremiereNux then finds Premiere and imports it automatically. `--yes` accepts
PremiereNux defaults only. Adobe sign-in and system password prompts may still appear.
To resume after Adobe setup, use `./install.sh --windows "/printed/prefix/drive_c" --yes`.
Keep the setup prefix until you have verified the import. Existing Premiere files in the runtime prefix are skipped unless you pass `--force`.

### Premiere Pro 2026 and 2027 launch options

On a Turkish desktop, Premiere 26.5.2 reached the welcome screen after a restart with `en_US.UTF-8` following a
`MissingFonts` startup failure. The launcher applies this workaround for `tr_TR` when the English locale is installed.
It affects only the Wine session. Wine takes the Windows locale and the ANSI code page from `LC_CTYPE`, so in that
session Windows programs have code page 1252, which has no İ, ı, Ş, ş, Ğ or ğ: a program that opens a file by its ANSI
name cannot reach a path with one of these letters, while Unicode names reach every path (checked with Wine 11.17 on a
folder named `!YENİ KLİPLER`; under `tr_TR` the ANSI names open as well). If Premiere fails to import or relink only
files whose path has such a letter, rename the folder, or start with `PRNUX_LOCALE_FIX=0` (also a line in
`~/.config/premierenux/premierenux.conf`): it keeps the desktop's locale, and may bring the `MissingFonts` stop back.
`doctor.sh` says which locale Premiere gets.

Before each start the launcher runs `scripts/premiere_settings.py`, which writes what Premiere Pro 2026 needs under
Wine (2027 gets the same, in its `27.0` folders). Each setting was checked with 26.5.2 on an RTX 4060 Ti, with the CUDA
renderer, on a new profile (before the first start) and on a used one:

| Setting | File | Without it |
|---|---|---|
| `DS.DisableDirectXDisplay true`, `Player.DirectXAcceleratedRenderer false`, `GF.DisableAcceleratedDisplay true` | `Debug Database.txt` | with the CUDA renderer the Program monitor stays white or black |
| `DS.ForceDrawingSessionSync true`, `Player.RedrawAfterResizeDelayMs 25` (Premiere's default 250) | `Debug Database.txt` | parts of panels stay undrawn after a change or a resize |
| `NewMasking.ForceSoftwareMode true` | `Debug Database.txt` | the points of pen, ellipse and rectangle masks are not drawn, so a mask cannot be edited in the Program monitor |
| `MZ.Prefs.UseGpuAcceleration false` (the interface is drawn by the CPU; video stays on the GPU) | `Adobe Premiere Pro Prefs` | panels stay black, and labels of Effect Controls overlap ("Unassigned Masks" over "Motion") |
| MME output latency (*Audio Hardware*) 20 ms with the `winmm.dll` and `winepulse.so` of `wine-speed/`, 30 ms with others, in place of Premiere's default of 200 ms and of the other one of these two | `Adobe Premiere Pro Prefs` | Premiere buffers 200 ms of sound on top of the sound server's buffer; with Wine's own `winmm.dll` 25 ms already left a gap of 10 ms (see *The sound clock*) |
| `show_issues_at_startup false` | `SCRPriorState.json` | the *System Compatibility Report* waits for a click at every start (Wine reports Windows 10, which Premiere 2026 no longer supports); the report stays behind the warning icon in the header |
| `BE.Prefs.MediaIntelligence.AnalyzeImportedMediaForMISO false`, only in a new preferences file (the first start) | `Adobe Premiere Pro Prefs` | after each import Premiere decodes every clip again for its media search, and playback from the same disk stutters meanwhile (see below) |

A setting is written only when it differs, and Premiere keeps the values when it saves these files. A latency chosen
in *Audio Hardware* stays unless it is 20 or 30 ms, the two that follow the runner's sound files (for more than 20 ms
with `wine-speed/`, choose another value, such as 40), and so does media analysis once Premiere has written its
preferences. `PRNUX_PREMIERE_SETTINGS=0` leaves the Debug Database and the preferences alone,
`PRNUX_SCR_DIALOG=1` keeps the report at start. Premiere Pro 25 draws its interface on the GPU too, and under Wine
that gives buttons and fields odd shapes: it gets `MZ.Prefs.UseGpuAcceleration false` once Premiere has written its
preferences, and `DS.DisableDirectXDisplay true` and `Player.DirectXAcceleratedRenderer false`. Older versions of
Premiere get only the report setting, and only once Premiere has written its own `SCRPriorState.json`. The launcher
also sets `DXVK_CONFIG` to one queued frame, no wait for the vertical blank and the NVIDIA GPU reported as itself; a
`DXVK_CONFIG` of your own replaces it.

Beside Premiere, `scripts/premiere_panels.py` watches for the popup windows that Wine leaves behind as black boxes
after a menu or a tool flyout closes (`OS_PopupWindow`, `Uploading File...`), and for the wide black strip that a closed
notification leaves (*Premiere quit unexpectedly...*, *Premiere recovered the latest version...*); they hide part of the
interface and take its clicks. One that stays black for more than a second while the main window has the focus is moved behind the main
window. `PRNUX_PANEL_FIX=0` turns this off. Both scripts need `python3`; the window helper also needs python-xlib (the
installer adds both).

Files dropped on Premiere from a file manager arrive through Wine's X11 driver, which calls Premiere's drop handler while
it is still handling the drop message; until the handler returns, that thread reads no X events. A dialog that Premiere
opens for the drop, such as *File Import Failure* for a format it cannot import (a WebM, for example) or *Import
Project* for a dropped project, then takes no clicks or keys and does not answer the window manager's ping: KDE marks it
"Not Responding" and offers to kill Premiere. The launcher loads `premierenux_drop.so` with `LD_PRELOAD` (the installer
builds it from `x11-drop/` with the system's C compiler); for the length of the drop it lets that thread read X events
again. Checked with 26.5.2 and drops on the Project panel sent the way a file manager sends them (XDND): the dialogs
answer the ping within 5 ms instead of not at all, *File Import Failure* closes with OK or Enter, the choices of *Import
Project* work, and dropped MP4 files import as before. `PRNUX_DROP_FIX=0` leaves the library out.

Premiere runs in a systemd scope of its own (`premierenux-<pid>.scope`, started with `systemd-run --user --scope`) with
`CPUWeight=1000`, `IOWeight=1000`, `MemorySwapMax=2G` and `ManagedOOMPreference=avoid`. KDE and GNOME start every
application in a scope of its own with the weight 100, and the kernel shares CPU time among the scopes by weight,
whatever the nice values inside them (disk time too, on a disk with the BFQ scheduler). Checked with 26.5.2 on a
12-thread CPU while a compiler in a terminal kept about ten threads busy, playing 20 s of a 2880×1620, 60 fps, 188
Mbit/s H.264 clip at 1/2 resolution from a 5400 rpm hard disk, with the clip out of the page cache: with the CPU weight
100 Premiere dropped 798 of 1222 frames, with 1000 none, and none in this scope. With the clip in the page cache it
dropped none either way, so what fell behind were the reads from the disk. `MemorySwapMax` keeps all but 2 GiB of
Premiere in RAM. In the test, 5.3 GB of an idle Premiere had gone to swap, more than any other application had. Bringing
it back costs time, and systemd-oomd stops the application with the most swap when RAM and swap are both over 90 % full.
`PRNUX_PRIORITY=0` leaves the scope out; where `systemd-run --user` does not work, Premiere starts as before.

Inside the scope, `scripts/premiere_latency.py` gives the interface thread, the playback module (shown as
`ML::PlayModuleT` in Linux), *Display Thread*, *AR::AudioPrefetch* and Wine's sound threads (`audio_client_timer`,
`audio_client_main` and `winmm_devices`, by the names that `wine-speed/` gives them) a time slice of 0.5 ms in place of
the kernel's default (`chrt --other --sched-runtime`, Linux 6.12 and newer), a lower nice value where the user may set
one, and a minimum utilization (`uclampset -m`). The scheduler (EEVDF) gives a thread with a shorter slice an earlier
deadline, so it runs sooner after it wakes up while other threads keep the cores busy, and the frequency governor
`schedutil` keeps the core of a thread with a minimum utilization fast while it runs (`intel_pstate` in its active mode
does not look at it). It looks for these threads while Premiere runs (a project opened later starts its playback
threads then) and lowers a nice value again when Wine raises it. No realtime policy is used. `latency.log` in the run's
log folder lists what each thread got, `doctor.sh` says which hints the kernel has, and `PRNUX_THREAD_HINTS=0` leaves
them out. `tests/thread_hints.sh` checks it on a stand-in process whose threads have Premiere's names.

While effects are applied, Premiere starts groups of worker threads that carry the playback thread's Linux name. The
helper gives its hints to the first `ML::PlayModuleT` only, and looks for a replacement when that thread ends. A thread
that the playback thread starts gets its nice value, time slice and minimum utilization from Linux anyway, so this only
saves starting `chrt` and `uclampset` for every worker.

Premiere 2026 analyzes every imported clip for its media search (*Media analysis* in the Import view, with a visual and
a face analyzer), and it decodes the video to do so. Importing 8 clips (4.2 GB, 7.8 minutes of 1080p at 60 and 120 fps)
kept the video decoder busy for 3.6 minutes (in 70 of 107 samples taken every 2 s), and playback from the same hard disk
dropped 1110 of 1230 frames meanwhile, with the scope above. After an import of 6 such clips with the analysis off, the
decoder was busy in 1 of 46 samples. A new preferences file therefore gets the analysis off; turn it on in the Import
view to search your clips by what they show. `doctor.sh` says when it is on.

Media on other disks: Wine's drive Z: is the Linux root, so Premiere's import dialog and Media Browser reach
`/mnt/data/clips` as `Z:\mnt\data\clips`. A disk that udisks2 calls removable (a USB disk) also gets a drive letter of
its own while it is mounted, and a file dropped from the file manager arrives with that letter. When such a disk comes
back under another device name, Wine adds a second letter and the first one keeps working, so the paths in a project
stay valid as long as the disk is mounted at the same place. Checked with Wine 11.17 on a USB hard disk with NTFS
(`ntfs3`), in a folder with 237 files: the listing, and reads of ten 1080p clips (the first and the last MiB with
unbuffered overlapped reads, and a mapped view), all through Unicode names such as `!maç.mp4`; two internal NTFS SSDs
were reached through Z:. `doctor.sh` lists the drive letters.

**Media in a Bubblewrap sandbox.** Wine only sees the folders available inside the sandbox. If a file manager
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

#### Preparing video and images for Premiere 2027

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

**A click on the timeline shows its frame sooner.** To show the frame a click jumps to, a decoder starts at the key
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

Custom Bubblewrap launchers can also enable [automatic conversion on drop and filtered access to mounted
disks](media-view/README.md). The regular installer leaves these features off.

The menu entry also opens `.prproj` files (MIME type `application/x-premiere-project`), and `launch_premiere.sh FILE...`
passes files to Premiere. Wine's `winemenubuilder` is off, in the prefix and in the setup prefix. In the setup prefix it
had added a second "Adobe Premiere Pro 2026" menu entry and a `.prproj` type. Both started Premiere in the setup prefix
with the system's Wine, without the launcher's settings, the drop library or the CUDA bridge. The installer removes such
entries, and `doctor.sh` counts them.

**Open directly in the editing workspace.** To skip the Home screen, add
`PRNUX_START_PROJECT=/home/alex/Videos/Editing.prproj` to `~/.config/premierenux/premierenux.conf`.
Use the absolute Linux path of an existing project, without quotes. A small project on a local SSD works well.
This opens the same editable project each time, so use *Save As* for a new edit. An explicit project takes priority.
Use `launch_premiere.sh --home` for the Home screen. A missing startup project also falls back to Home.

Right-click the application menu entry to try a 10, 20 or 40 ms PulseAudio buffer request. Try 20 ms if audio breaks
up, and 40 ms if it still breaks up while the CPU is busy (a build in the background, for example). Actual playback
latency depends on the audio server and hardware. The normal launch keeps the server's default; a line
`PRNUX_AUDIO_LATENCY=20` (or 10, 40) in `~/.config/premierenux/premierenux.conf` makes it ask for that. Checked on the
RTX 4060 Ti host by recording the output sink's monitor during 15 s of a test tone: with an idle CPU 20 and 40 ms
played without a gap; with Premiere held on four cores that also ran four busy loops, 20 ms left 10–36 ms of gaps per
run and 40 ms none (three runs each). On a busy desktop (a chat client starting, a screen recorder, a coding agent,
19 GB in swap) 20 ms left 13 gaps (252 ms) in 14 s, 40 ms none; a buffer does not cover the stalls of a host that
swaps (one of 1.5 s in a second 40 ms run).

With `--cuda`, Premiere 2026 uses *Mercury Playback Engine GPU Acceleration (CUDA)*. Checked with 26.5.2 on the
RTX 4060 Ti: the Program monitor plays, pen masks show their points and follow a dragged point, Object Mask tracks,
and the export holds the masks, with the software encoder and with NVENC. If the Program monitor is blank anyway,
close Premiere and choose **Use software rendering** from the same menu.

Start Premiere with its menu entry, its desktop shortcut or `~/.local/share/premierenux/scripts/launch_premiere.sh`.
With several Premiere versions on the Windows side the installer offers the newest one (with `--yes` it takes it); for
another one run `./install.sh --premiere-dir "/run/media/you/Windows/Program Files/Adobe/Adobe Premiere Pro 2026"` (the
folder keeps its name in the prefix, because Premiere's own data holds that path). A later install of another version
moves the menu entry and `launch_premiere.sh` to it; `PP_DIR=<folder in the prefix> launch_premiere.sh` starts the other
one.

Premiere plug-ins (Sapphire, Voukoder, ...) and CEP extensions (Motion Bro, ...) can stay on the mounted Windows disk.
`--ext-location DIR` (repeatable) links them and their support folders into the prefix; nothing is copied:

```sh
~/.local/share/premierenux/scripts/launch_premiere.sh --ext-location "/run/media/you/Windows"
```

DIR can also be the `MediaCore` folder, a CEP `extensions` folder, one plug-in or extension folder, or a folder from the
Windows layout (`Program Files`, `ProgramData`, a user's `AppData`), which is linked at the same path. A plug-in folder
under MediaCore becomes a real folder of links to its files (Premiere does not scan linked folders). Support folders
that match a plug-in (for example `Program Files/BorisFX`, `ProgramData/GenArts`, `Program Files/Voukoder`) are linked,
and `scripts/premiere_ext.py --register` sets Voukoder's COM registration and Sapphire's registry entries through Wine;
CEP extensions get `PlayerDebugMode=1`. The links stay in the prefix, so later starts from the menu entry use them. The
source folders must stay available; real files or folders of the same name in the prefix are not replaced (the launcher
says so in its output and `extensions.log`, and Premiere starts with the rest).

Requirements: x86_64 Linux with a Vulkan 1.3 capable GPU driver, an X11 or XWayland session, a sound server (PipeWire
with `pipewire-pulse`, or PulseAudio), `sudo`, `curl`, `git`. The installer adds `python3`, python-xlib and a C
compiler (`gcc`) for the launcher when they are missing.

If something goes wrong, `~/.local/share/premierenux/scripts/doctor.sh` prints what a bug report needs (installation,
Wine, its drives and locale, graphics route, waiting and scheduling, sound server, fonts, last run); it changes nothing.
`scripts/uninstall.sh` removes the install folder, the menu entry and the desktop shortcut, the settings and the
installer's files in `/etc`; files that Premiere's user saved inside the prefix (Documents, Desktop, ...) are moved to
`~/PremiereNux-user-files-<time>/` first. Windows files and system packages are never touched.

### The Windows files

If your Adobe installer cannot run under Wine, install Premiere Pro
2024, 2026 or 2027 with Creative Cloud on a Windows PC or in a VM, then make these folders available to Linux. Keep the
Windows folder names.

```
Program Files/Adobe/Adobe Premiere Pro 2027   (or 2026, 2024)
Program Files/Common Files/Adobe/Premiere Pro/27.0/<id>/ObjectMask   (25 and newer: Object Mask; 26.0 for 2026)
Program Files/Common Files/Adobe/Adobe Desktop Common
Program Files (x86)/Common Files/Adobe/Adobe Desktop Common
Program Files (x86)/Microsoft/EdgeWebView/Application/<version>
Windows/System32/msxml3.dll  msxml3r.dll          (and the same two in Windows/SysWOW64)
Windows/Fonts/                                    (the Adobe*, Minion*, Myriad*, SourceCodePro*, SourceSansPro* files)
```

The easiest way is a mounted Windows partition (`/run/media/you/Windows`): the installer finds it. Otherwise copy
the folders into one directory with this layout and run `./install.sh --windows /path/to/that/directory`
(`--premiere-dir DIR` takes the Premiere folder alone; the other components are then missing and Premiere
may stay blank).

Options: `--yes`, `--windows DIR`, `--premiere-dir DIR`, `--home DIR`, `--no-packages`, `--cuda`, `--no-webview`,
`--no-desktop-icon`, `--no-dzn`, `--build-shim`, `--build-wine-speed`, `--stock-wine`, `--force`, `--dry-run`;
`./install.sh --help`.

## What the installer does

| Step | Why |
|---|---|
| Wine TkG staging 11.17, DXVK 3.0.1, vkd3d-proton 3.0.1 (nvidia-libs 1.0.2 only with `--cuda`) | the NuxFX stack (it was tested with Wine 11.12; 11.17 is needed for Premiere Pro 2026: Wine 11.12's gdiplus replaces the family name of a private font by its full name, so 2026 stops with "FontFamilyNotFound Font: Adobe Clean"); every download is pinned by SHA-256 |
| `wine-speed/`: Wine's `gdiplus.dll` with two speed patches, Wine keeping 64 unused fonts in place of 10 (`win32u.so`), and Wine's `winmm.dll` and `winepulse.so` with an even sound clock | Premiere draws its interface through gdiplus on the thread that also takes the input: with these that thread works two thirds less during playback and three quarters less while scrubbing or zooming, the window answers sooner, and text is measured and drawn 4 to 10 times faster. The clock of the sound that Premiere plays (MME) moves on in steps of 1 ms in place of 10 ms steps that came 5 to 16 ms apart, its buffers go to the sound server at once and come back as soon as they have played, so Premiere's sound needs 20 ms of latency in place of 30, and Wine's sound threads get the priority they ask for (see *Speed*). Only files known by SHA-256 change, the runner's own stay in `backups/runner-stock`, and `--stock-wine` puts them back |
| The `ntsync` module, loaded now and at each boot (`/etc/modules-load.d/premierenux-ntsync.conf`), when the kernel has it and does not load it | Wine waits on events, mutexes and semaphores in the kernel through `/dev/ntsync`; without it each wait is a round trip to the wineserver (see *Speed*) |
| A nice limit of -11 for the user (`/etc/security/limits.d/99-premierenux.conf`, from the next login), when the user may set no nice value below 0 | Wine gives a thread the nice value of its Windows priority only when it may lower nice values: then Premiere's playback and audio threads come before its background work (see *Speed*) |
| On hosts that reach the GPU through Direct3D 12 (`/dev/dxg`): Mesa 25.2.8 dzn and OpenGL driver | prebuilt by NuxFX (Vulkan on Direct3D 12), with its patch 28 that Object Mask needs (the DirectML kernel of the tool crashed the Direct3D 12 driver of an NVIDIA GPU); a package of another build is replaced. Other hosts use their own Vulkan and OpenGL and skip this (`--no-dzn`) |
| Noto, DejaVu and Liberation fonts | Adobe's text engine throws `invalid map<K, T> key` and Premiere stops with "Initialization Failure" when Wine sees no system fonts |
| `libpulse`, `libasound`, `pactl` | Wine's sound drivers (PulseAudio protocol, ALSA) and the check of the sound server |
| Windows' `msxml3.dll` + `msxml3r.dll`, override `native,builtin` | the Win7 build that winetricks installs is unloaded again by Wine; Premiere then fails with "Error parsing properties list from memory" |
| `icuin71.dll`, `icuuc71.dll` also as `icuin.dll`, `icuuc.dll` | step 6 of the forum guide (the numbers differ per Premiere version) |
| Adobe's fonts (Myriad, Minion, ...) | Creative Cloud installs them system-wide on Windows |
| `winrt-json/premierenux_json.dll` | Wine's `Windows.Data.Json.JsonObject` has no `IMap<HSTRING, IJsonValue>`; Premiere asks for it at start, gets `E_NOINTERFACE` and ends with an access violation and empty windows. The shim adds the interface (LGPL, derived from Wine's `windows.web`) |
| `Adobe Desktop Common` (x64 and x86) | Adobe's NGL component needs its parts from this folder (else it falls back to Internet Explorer), and Adobe's inter-app messaging (Vulcan) needs `AdobeIPCBroker.exe`; without it the UXP panels, including the Home screen, never start |
| Microsoft Edge WebView2 runtime | the UXP panels run on it (placed where Adobe looks for it: `Program Files/Common Files/Adobe/Microsoft/EdgeWebView`) |
| `Common Files/Adobe/Premiere Pro/<version>/<id>/ObjectMask` (Premiere Pro 25 and newer) | the models of the Object Mask tool, 380 MB with 2026 and 870 MB with 2027, copied into the prefix; without them the tool does nothing |
| Premiere Pro 2024, 2026 or 2027 | copied into the prefix |
| Audio check | looks for a sound server that answers and tells you when there is none (see Notes) |
| `python3`, python-xlib | the launcher's settings for Premiere 2026 and 2027, its window helper and its thread hints (see *Premiere Pro 2026 and 2027 launch options*) |
| `x11-drop/premierenux_drop.so`, built with the system's C compiler (`gcc`) | without it a dialog that Premiere opens for dropped files takes no input, and Premiere stops responding (see *Premiere Pro 2026 and 2027 launch options*) |
| Menu entry with the `.prproj` type (`~/.local/share/mime/packages/premierenux.xml`), and a copy of it on the desktop (`--no-desktop-icon` leaves it out); Wine menu entries that name the setup prefix are removed | a double-clicked project opens through the launcher, not in the setup prefix. The desktop copy is executable, as KDE and most file managers want before they start a desktop file from there; for GNOME's desktop icons and Xfce it is also marked as trusted (with `gio`) |

## Speed

Premiere draws its panels, the timeline and the time ruler through Windows' GDI+ (Wine's `gdiplus`), on the one thread
that also takes the mouse and the keyboard. Under Wine that thread was busy for nearly all of playback, and a click or a
scroll waited for it. For that, `wine-speed/` changes two things in the runner (and two more for the sound, see
*The sound clock*):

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

### The sound clock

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

### Waiting and scheduling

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
  got theirs; with `wine-speed/` they run at -11 too (see *The sound clock*).
- **Thread hints.** The launcher's `premiere_latency.py` gives the interface, playback, display and audio threads, the
  threads that take a frame to the screen (DXVK's `dxvk-cs`, `dxvk-submit` and `dxvk-queue`, vkd3d-proton's
  `vkd3d_queue` and `vkd3d_fence`, Premiere's `AsyncDisplaySurface`) and Wine's sound threads a short time slice, a
  lower nice value and a minimum utilization (see *Premiere Pro 2026 and 2027 launch options*). Adobe's `DispatchQueue`
  workers do background work too (media cache, analysis) and get none. With 12 busy loops on the 12 threads of the test
  machine, a thread that sleeps 2 ms and then works 0.1 ms, 3000 times, woke up late by 55 µs in the median, 1531 µs at
  the 99th percentile and 2986 µs at most; with the hints (nice -7, a slice of 0.5 ms) by 53, 58 and 480 µs. KWin,
  Xwayland and PipeWire run at nice -12 on the test machine, above every thread of Premiere.

## Notes

- The forum reports that newer 24.x builds need a Wine with a working `Windows.Data.Json.JsonObject`; the shim provides
  the one call Premiere makes.
- **Object Mask** (Premiere Pro 25 and newer) needs the models folder of the Windows installation (the installer copies
  it) and, on hosts that reach the GPU through Direct3D 12, the dzn with patch 28. The first hover after the start takes
  up to a minute, while the models load; then a click on an object makes the mask, and an *Object Mask Data Storage*
  notice asks to be confirmed once. Keep the `<project name> Masks` folder alongside the `.prproj` when moving
  a project. Regenerating a missing track can change its edges.
- **Object Mask recovery (optional).** A launcher can set `PRNUX_MASK_ROOT` to a dedicated local project directory.
  After a clean exit, PremiereNux caches the original `.prmf` files for projects directly in that directory.
  Before launch it restores a missing Masks folder only when the saved project matches byte for byte (SHA-256).
  It leaves existing folders, including partial ones, alone. Subdirectories, symlinks and mixed folders are skipped.
  The cache under `$PRNUX_HOME/backups/object-masks` holds up to 512 MiB, dropping older entries first. Keep
  independent backups. Check `masks.log` in the launch log directory for recovery events.
- **Sound** goes through the PulseAudio protocol (PulseAudio, or PipeWire with `pipewire-pulse`). Without a sound output
  Wine reports no device and Premiere stops at a box "No output device is available" that blocks its main window.
  A server whose socket exists but never answers does the same, so `launch_premiere.sh` asks the candidates in turn
  (`PULSE_SERVER` as set, libpulse's own search, the usual sockets) with a 4 s limit each and uses the first one that
  answers and has an output. When none does, it says so (`audio.log` in the run's log folder, and a desktop
  notification when `notify-send` exists) and Premiere shows its box: answer *No*, or tick *Don't show again*.
  `PRNUX_AUDIO_CHECK=0` turns the look-up off. Checked by recording the monitor of the output sink while Premiere
  played a clip with a 440 Hz tone: 12.5 s of tone with no gap, and Premiere still gets its audio device when
  `PULSE_SERVER` names a socket that never answers.
- Without `--cuda` Premiere renders in software: the launcher hides the CUDA bridge (`PRNUX_DISABLE_CUDA=1` in
  `~/.config/premierenux/premierenux.conf`, written by the installer unless `--cuda` is given). With the bridge,
  Premiere 2026 runs its CUDA renderer (see *Premiere Pro 2026 and 2027 launch options*). Before the launcher wrote
  the display settings, its kernels ran (89 launches in a 5 s project, no CUDA error) but the Program monitor stayed
  white; Premiere 2024 with the bridge was not checked again.
- Premiere 2026 starts in its *Learning* workspace; its Learn panel needs the internet and shows "Connection Issues"
  offline. *Window > Workspaces > Editing* gives the usual layout.
- With Premiere 2024, or with `PRNUX_PREMIERE_SETTINGS=0`, parts of the interface can stay undrawn after a resize or a
  selection change until the window is restored and maximized again, and some labels of Effect Controls overlap (for
  example "Masks" over "Motion"). On 26.5.2 with the launcher's settings the preview of the Export workspace shows the
  frames, masks included.
- The shared plug-in folder `Program Files/Adobe/Common` (8 GB, shared with After Effects) is not copied; use
  `--ext-location` to link its `Plug-ins/7.0/MediaCore` folder into the prefix (see *Premiere Pro 2026 and 2027 launch
  options*).
- Logs: `~/.local/share/premierenux/logs/` (`install_*.log`, `premiere_*/err.log`). `PRNUX_WINEDEBUG=+seh` and
  other Wine debug channels work with `launch_premiere.sh`.
- `winrt-json/build.sh` rebuilds the shim (needs the MinGW-w64 cross compiler); `winrt-json/test_json.c` is its
  self-test (`wine test_json.exe`).
- `x11-drop/build.sh` rebuilds the drop library; `tests/x11_drop.sh` checks it without Wine, against stand-ins for
  Wine's `win32u.so` and `libX11.so.6`.
- `tests/premiere_settings.sh`, `tests/premiere_ext.sh`, `tests/setup_media.sh`, `tests/menu_entry.sh`,
  `tests/thread_hints.sh` and `tests/locale_fix.sh` check the launcher's settings and plug-in links for Premiere, the
  run of Adobe setup, the installer's menu step (with the desktop shortcut), the thread hints and the locale that
  Premiere gets, without Wine. `tests/prepare_media.sh` checks the editing copies and their key frames.
- `wine-speed/build.sh` rebuilds `gdiplus.dll`, `winmm.dll` and `winepulse.so` (downloads Wine's source; needs flex,
  bison, libpulse's development files and the MinGW-w64 cross compiler or clang with lld). `tests/wine_speed.sh
  wine-11.17.tar.xz` compares the patched functions of gdiplus with the original ones and checks that the sound clock
  patches apply, `wine-speed/check/avclock.sh` shows the sound clock with the runner's own files and with others (and
  where the tone broke up; `ARGS="mme 3 10 10; mme 2 5 10"` tries several queues), and `scripts/font_cache.py --show`
  tells how many unused fonts a `win32u.so` keeps.

## Credits and license

[MattKC](https://forum.mattkc.com/viewtopic.php?t=337) and the forum thread's authors found the base recipe.
[NuxFX](https://github.com/BuggingDev/NuxFX) provides the GPU stack and the pinned downloads; this installer is derived
from its `install.sh` and `common.sh`. Wine, Wine-TkG (Kron4ek's builds), Mesa, DXVK, vkd3d-proton, nvidia-libs and
winetricks are by their authors, see [NOTICE](NOTICE).

PremiereNux is free software under the GNU General Public License, version 3 or later ([LICENSE](LICENSE)); the
JSON shim in `winrt-json/` is under the LGPL 2.1 or later because it derives from Wine, and so are the drop library in
`x11-drop/`, which Wine loads and which follows Wine's internal layout, and the Wine files and patches of `wine-speed/`
([LGPL text](winrt-json/LICENSE-LGPL-2.1.txt)).
Adobe and Premiere Pro are trademarks of Adobe. PremiereNux is not affiliated with Adobe. Running Premiere Pro
requires your own licence from Adobe.
