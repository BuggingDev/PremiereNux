<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# Changelog

PremiereNux has no releases yet (the scripts call themselves 0.1.0); this list follows the history of the `main`
branch, newest first. The commit messages have the details and the measurements.

## Unreleased

- On Premiere 27.0, `PRNUX_PLAYBACK_BUFFER=1` prepares frames while the playhead is stopped and queues more during playback.
  It keeps the current playback resolution and requires no preview render. The larger queue can use more
  memory. Set the option to `0` to restore Premiere’s queue and prefetch defaults.

- Premiere's OpenCL renderer works on AMD GPUs. Project Settings showed *Software Only* before, although the launcher
  chose OpenCL. The shim now reports the card's graphics level and relaxes one compiler error, and the installer adds
  `clCreateCommandQueueWithProperties` to the runner's `opencl.dll` (docs/how-it-works.md, "OpenCL on AMD GPUs").

- Boris FX Sapphire renders on AMD GPUs: `hip/` hands its HIP and hipFFT calls to the Linux HIP runtime (Arch:
  `hip-runtime-amd` and `hipfft`). It rendered on the CPU before. The launcher also sets `host_gpu_integration` to 0 in
  Sapphire's `s_config.text`, and `PRNUX_HIP=0` turns the HIP DLLs off.

- `install.sh --setup` also takes a ZIP: of Adobe's setup, of the Premiere folder or of a copied Windows drive. The same
  media is not installed a second time by an update.

- `scripts/uninstall.sh` stops when After Effects lives in the same prefix, in place of removing it too, and while an
  editor runs. It works from NuxApps, where the desktop asks for the password, and moves projects saved anywhere on the
  prefix's drive C: to the home folder first.

- Fonts installed while Premiere is open reach its font menu without a restart. NuxApps brings the helper,
  `nux-fonts`; the launcher starts it when it is there and logs to `fonts.log`.

- Playback starts 4 times sooner after Premiere was idle: the native reader keeps its CUDA device when it
  releases frames and decoder after 15 idle seconds, about 100 ms less for the next start. It also skips the
  stream probe for MP4 and MOV clips on the native NVDEC path, where the header already holds the AVC
  configuration and each decoded frame is checked. See
  [the measurements](docs/performance.md#holding-decoded-frames).

- Premiere can reopen when Adobe’s relaunch helper stays behind in a shared Wine prefix.
  An open editor still blocks a second launch.

- Matching H.264 cuts up to 1440p60 can skip repeated stream probes and keep the NVDEC session.
  Set `PRNUX_FAST_CUTS=0` to disable this optimization.

- The native video reader reuses the CUDA device across cuts and keeps cached frames when another importer
  requests the same unchanged source. File-open hints no longer wait for a busy reader.
- On X11 and Xwayland, Premiere stops requesting activation while another app has focus after Alt+Tab.
  Set `PRNUX_FOCUS_GUARD=0` to restore Wine's usual behavior.

- Premiere takes about 1.2 GB less memory, and its window comes about 1 s sooner when the programs are not in the page
  cache. A new library, `image-maps/`, maps Adobe's programs where Wine copied them. It needs 1.6 GB on the disk and
  works from the second start on. See [the measurements](docs/performance.md#memory-for-premieres-programs).
- Premiere no longer disappears when it changes a menu that is open. Wine destroyed the submenu with a lock held and
  ended the program. A new library, `menu-fix/`, does it in the right order. `PRNUX_MENU_FIX=0` leaves it out.
- Some starts of Premiere ended after a few seconds without a message. Wine's C library could read a number with locale
  data that another thread had just freed. `wine-speed/ucrtbase.dll` fixes it, and finds the length of a text in less
  than half the time.
- A question that Premiere asks while it starts opens above its splash screen: after an effect had stopped Premiere,
  the next start asked whether to disable the effect, under the splash screen, and looked frozen
  (`wine-speed/winex11-splash.patch`).
- A helper program of a plug-in that crashes no longer holds Premiere until someone closes Wine's crash dialog. The
  first Continuum effect without a network card took 78 s, and 4 s now. `PRNUX_CRASH_DIALOG=1` brings the dialog back.
- A font that cannot be read no longer stops Premiere at its start (`wine-speed/gdiplus.dll`).
- The launcher no longer starts Python for CEP and UXP panels that did not change, NuxLink among them.
  See [launcher measurements](docs/performance.md#launch-and-extensions).
- Premiere starts about 85 ms sooner after a click: the launcher prepares the systemd scope, sound and settings side
  by side. See [launcher measurements](docs/performance.md#launch-and-extensions).
- The remaining Python helpers that ran beside Premiere are C programs: conversion of dropped files, the OpenCL
  renderer setting for AMD GPUs, and the fallbacks for popups, fonts, timer slack and thread hints. python-xlib is no
  longer needed, and `PRNUX_NATIVE_LATENCY` and `PRNUX_PANEL_FIX=python` are gone. `./update.sh` removes the old scripts.
- Animation Composer support starts only when the plug-in is installed, and leaves no Python process in
  memory while Premiere runs.
- NuxLink replaces timeline clips with a live After Effects composition. Changes show in Premiere without a render or
  a save. Motion, speed, blend modes, dissolves, nested sequences and the effects that After Effects has come along.
  Both editors need to share one Wine prefix. See [Live link](nuxlink/README.md#live-link).
- The timeline can follow a Blender scene: each change is rendered in the background and replaces the clip.
- NuxLink sends clips to Blender 4.2 or newer too. They open behind a 3D scene, and the render goes back to
  Premiere like one from After Effects. See [NuxLink with Blender](nuxlink/README.md#blender).
  The panel in Premiere can show the Blender camera live while you work.
- 4K footage at 30 fps loses far fewer frames at **Full** on NVIDIA. A new library, `frame-buffers/`, uploads
  frames to OpenGL through buffer objects and keeps CUDA's pinned buffers between frames.
  See the [frame counts](docs/performance.md#large-frames-on-their-way-to-the-monitor).
- The NVDEC reader takes HEVC and frames up to 8192×4320, converts frames about 3.7 times as fast at that
  size, and no longer copies decoded frames with the CPU. 8K at **Full** shows 7 to 9 pictures a second
  in place of one. It is [not smooth](docs/performance.md#8k): Premiere's own copies set that limit.

- 4K footage without effects plays at **Full** without lost frames in our test. The
  patched NukeAV tells Premiere that the alpha channel is already filled, which saves
  a slow copy of each frame. `./update.sh` moves an installed NVDEC module to it.
  See the [frame counts](docs/performance.md#4k-playback-and-the-alpha-channel).
- Rewinding a clip without B-frames keeps the NVDEC session, so it no longer fails
  when the GPU memory is full.

- The optional NVDEC reader holds decoded frames and converts the requested one into
  Premiere's buffer. Stopping playback no longer decodes again, and reverse playback
  and skipped frames wait less. See the [timings](docs/performance.md#holding-decoded-frames).
- Wine no longer lists the system's fonts for each text that Premiere draws during
  playback (`wine-speed/mlang.dll` and `gdiplus.dll`). `./update.sh` installs both.
  See the [font timings](docs/performance.md#fonts-for-premieres-text).

- C helpers handle session lookup, Tahoma smoothing, cached imports and
  media scans. [Compare median and p95 times](docs/performance.md#native-helper-timings)
  or run the benchmark against a local clip.

- Premiere 2026 and 2027 can skip starting Python for unchanged profiles.
  The native audio check queries the server and outputs in one connection.
  See [launcher measurements](docs/performance.md#launch-and-extensions).

- A native Linux helper sets timer slack and handles thread scheduling and CPU
  wake-up requests. The Python helpers remain available. See the
  [watcher measurements](docs/performance.md#thread-hints).

- Timeline thumbnails can read just the source pixels they display. The GDI+
  bitmap renderer skips transparent gaps between icons. The X11 monitor seam
  check skips rows that cannot match. See the [drawing measurements](docs/performance.md#timeline-thumbnails-and-controls-in-premiere-2027).

- The launcher shares one Wine registry read across menu and extension checks.
  Extension scans avoid rewriting an unchanged cache.
- On X11 and Xwayland, the native helper can wait for repaint events on visible
  popups. It falls back to polling when DAMAGE is unavailable.
- NuxLink finds sparse selections on long tracks by start time. See the
  [Premiere 27.0.1 measurements](docs/performance.md#sending-clips-from-nuxlink).

- Premiere 26.5.2 now gets its Wine display and audio defaults even when the AMT
  file omits the product version. Installation, diagnostics and extension checks
  share the same version detection.
- NuxLink keeps the separator in render names readable on Windows code pages.

- A native X11 helper clears black menu remnants sooner on X11 and Xwayland.
  The Python fallback remains available.
- The optional NVDEC reader skips unused colour conversions on forward jumps.
  Thread scheduling hints now use Linux directly when supported.

- NuxLink loads in Premiere 27.0.1 and verifies relinks against the actual media path.
  Sending a single clip skips timeline scans. Automatic sync checks a small notification
  file while visible and leaves Premiere idle between renders.

- [NuxLink](nuxlink/README.md) sends a timeline selection to NuxFX as editable layers.
  Finished renders land in a separate Premiere bin and can refresh in place.

- `./update.sh` updates scripts and playback helpers from the checkout. It checks builds
  before installation and rolls back file replacements on write errors.
- Starting Premiere twice no longer interrupts the first launch. A stalled systemd user manager
  gets one short timeout. Each launch has its own logs and reports Wine's exit code.
- Desktop actions support installation paths with spaces and special characters, Turkish labels
  and a shortcut to bypass the startup project. X11 helpers also work in paths with spaces or colons.

- On X11, Vulkan windows submitted together share a single timeout. A delayed drawing in one
  queue no longer locks out other queues while it waits. Popup checks batch X11 requests and
  skip unnecessary pixel scans.

- The optional NVIDIA H.264 reader supports full-resolution portrait and landscape footage through
  4K. It reuses earlier frames while scrubbing backwards and decodes during frame copies. The
  scheduling helper shares thread scans and excludes extra effect workers from playback boosts.
  Enable `PRNUX_VIDEO_TRACE=1` for decoder statistics in `scripts/doctor.sh`.

- Premiere 2027 builds Animation Composer support by default and checks for missing build tools.
  Use `--no-composer` to skip it. Mister Horse supplies the plug-in through Product Manager.

- The sandbox media view now includes Motion Bro `.mbr` packs by default. Drag them into the panel or
  use *Select a Package*.
- `./install.sh --composer` adds [Animation Composer support](composer/README.md) for Premiere 2027. It handles
  the UXP package from Mister Horse Product Manager, a missing directory notification function in Wine 11.17
  and the local WebSocket connection between the plug-in and Premiere.
- *Install in Premiere* recognizes CEP panel folders such as Motion Bro in ZIP, RAR and 7z archives. It checks
  Premiere compatibility, preserves the panel's files and reports After Effects-only Motion Bro preset packs.
- *Install in Premiere* is available from file managers through [right-click actions, Open With and custom
  commands](docs/how-it-works.md#right-click-install-in-file-managers). The installer also adds plug-ins for nnn,
  ranger and Yazi. AEX, PRM and VST3 files now have their own file types alongside ZXP and CCX. Archive and Windows
  installer associations stay unchanged.
- Mister Horse Product Manager (which installs Premiere Composer and the other Mister Horse products) installs and
  works: `install_plugin.sh` takes its setup as a companion app (`scripts/companion_apps.py`) and gives it a menu entry
  that also takes the `misterhorsepm://` link the browser hands back after sign-in (`scripts/run_app.sh`). Its window
  was white: `wine-speed/dxgi.dll` and `dcomp.dll` (`dxgi-composition.patch`) give Wine's own Direct3D composition
  swapchains and a DirectComposition device, a factory that stays current and a `WaitForVBlank` that waits, and the
  app alone runs on them in place of DXVK. The installer writes the registry values by which plug-in setups find
  Premiere and its common plug-in folder, and each plug-in setup gets them in its copy of the prefix.
- BCC Title Studio's Composite view draws: `wine-speed/winex11.so` (`winex11-alpha.patch`, with the runner's staging
  patches of Wine's X11 driver) gives the X11 driver OpenGL window formats with alpha, which it had none of with
  NVIDIA's EGL; programs that do not ask for alpha get the formats they got before (`docs/how-it-works.md`).
- *Import Presets* leaves out presets that the *Presets* bin has already (by PresetUID, or by name, effects and
  settings), with a message naming them, so a pack imported again no longer adds *name_1* copies; with nothing new it
  says so and stays open, for one file too. In the file dialog Ctrl+A selects the text of the path and *File name*
  boxes, the folder buttons' text is light under Premiere's dark colors, folder buttons and the path box use the Linux
  names and paths also for drives that lead to Linux folders, and after a join Premiere's *Import* opens where the
  presets came from.
- *Import Presets* takes many preset files at once: choose them all and press *Open*, and
  `scripts/join_presets.py` makes one file of them for Premiere (`PRNUX_IMPORT_JOIN`). A pack of 43 presets showed
  in the *Presets* bin after one *Open*, and each preset applied and rendered. The file dialog has buttons for your
  folders (home, the xdg-user-dirs folders under their own names, `/`), a path box that shows the folder by its Linux
  path and opens a folder or file typed or pasted there, takes Linux paths in *File name*, and opens again where you
  last chose a file in it (`wine-speed/comdlg32-import.patch`). Wine's tests of the file dialogs give the same results
  as before.
- The README starts with what was checked and on which machine, what to know before running the installer (each point
  with a link to the details) and the quick start; the screenshots say when and on which system they were taken. The
  README, `docs/system-changes.md`, `docs/media.md` and `NOTICE` now match the scripts where they had drifted:
  `uninstall.sh` moves the editing copies out of the install folder (projects that use them need relinking), winetricks
  goes on after a checksum mismatch in the unattended mode that the installer uses, `win32u.so` is changed by a script,
  not shipped in `wine-speed/`, and Premiere 2025 and 2024 get fewer of the launcher's settings than 2026 and 2027. The
  README no longer says how Premiere renders on AMD and Intel GPUs, which were not checked, and says that the
  `Set-up.exe` route was not checked end to end. `wine-speed/README.md` and `winrt-json/README.md` describe the
  prebuilt files and how to check them. New: a code of conduct, a pull request checklist and a *Result on my system*
  issue form. Nothing that the scripts do changed.
- Sapphire's Preset Browser no longer hangs Premiere: `scripts/window_text.py` makes the runner's `GetWindowTextA` give
  an empty text for a handle that is no window, as on Windows. Premiere's scope gets `OOMPolicy=continue`, so a plug-in
  tool that the kernel kills for its memory (Continuum's Particle Illusion) leaves Premiere running. Sapphire and
  Continuum 2026.5 tested effect by effect (`docs/how-it-works.md`); BCC Title Studio still finds no OpenGL format.
- The Import dialog opens at about 70% of the screen, centered on Premiere, and keeps the size it is given
  (`wine-speed/comdlg32-import.patch`); Ctrl+A in a folder of 1000 files takes 1.5 s in place of 11 minutes.
- Files that Premiere cannot import (WebM, FLAC, Opus, Ogg, AVIF, SVG, ASS and VTT subtitles, 84 types in all) show in
  the Import dialog and become editing copies when chosen (`scripts/import_media.sh`, `PRNUX_IMPORT_CONVERT`).
  `prepare_media.py` turns sound-only files into WAV, subtitles into SRT and more pictures into PNG, and the media
  view lists 205 types.
- `docs/system-changes.md`: everything that the installer and the launcher change on the system, every download and
  how it is checked, and what `uninstall.sh` removes and keeps. The README has a summary of it and a list of known
  limitations, and `NOTICE` names what winetricks downloads.
- `SECURITY.md` (reporting, supported versions, threat model), `CONTRIBUTING.md`, this changelog, a bug report form
  that asks for the output of `doctor.sh`, and GitHub workflows that run shellcheck, a Python syntax check, the tests
  and the patch checks against Wine's source.
- `tools/verify-binaries.sh`: checks the six prebuilt files against the pins of `install.sh`, makes sure that git
  holds no other binary file, and builds the files again from source to compare them byte for byte.
- `uninstall.sh` also removes the file types of `.prproj`, `.zxp` and `.ccx` files, and names what it leaves: the
  prefixes of `--setup` and winetricks' download cache. `tests/uninstall.sh` is new.
- The installer turns off winetricks' check for a newer version of itself.

## 2026-12-18

- Extension panels (`.zxp`), UXP plug-ins (`.ccx`) and VST3 plug-ins install in place in a fraction of a second, from
  a file, a bundle folder or a ZIP, RAR or 7z archive; only what they replace goes to `plugin-backups`. A package for
  another app, a later Premiere or a newer CEP is refused. `install_plugin.sh --list` and `--remove`. Before each
  start the launcher turns CEP's PlayerDebugMode on when an extension needs it, and enters UXP plug-ins that Adobe's
  list leaves out. `.zxp` and `.ccx` files open with the installer.
- Eyedroppers take the color on the screen on Xwayland, where Wine read it as black (the drop library,
  `PRNUX_SCREEN_READ`). Import's *Image Sequence* check box is visible, and `wine-speed/comdlg32.dll` shows the file
  dialog's own controls as enabled or disabled as Premiere makes them.

## 2026-12-17

- Images drawn 2 to 20 times faster (`gdiplus-draw.patch`).
- The seam of the monitors is corrected before X11 presentation. EXE and MSI plug-in installers run offline in a
  Bubblewrap sandbox on a copy of the prefix, which replaces the prefix only when the setup succeeded.
- Shorter latency of drops on X11, a setting for the preview resolution (`PRNUX_PREVIEW_DIVISOR`), and Sapphire's
  plug-in folders found without their BorisFX parent.
- `scripts/playback_report.py`: what Premiere waits for while playback freezes, the frames shown, RAM and video
  memory.
- GDI frames reach the screen every 1 ms (`PRNUX_SURFACE_FLUSH_MS`).
- 1 ns of timer slack and no deep idle states while Premiere runs (`PRNUX_TIMER_SLACK_NS`, `PRNUX_CPU_WAKE_US`).
- A dark menu bar and dark window colors in the prefix (`scripts/dark_menu.py`).
- Drag and drop and window frames from the compositor on Wine's Wayland driver (`wine-speed/winewayland.so`),
  `PRNUX_DISPLAY`, and file lists with LF line ends on X11.
- Frames on time: a flush thread in `gdiplus.dll` (`gdiplus-flush.patch`) and the Vulkan present layer
  (`vk-present/`).
- Thread hints also for the threads between Premiere's rendering and the screen (DXVK, vkd3d-proton,
  AsyncDisplaySurface).
- The README is shorter; the details moved to `docs/`.

## 2026-12-16

- Editing copies with a key frame every 15 frames, and `prepare_media.py --seek` for H.264 with long GOPs.
- Plug-ins and extensions load from another folder, such as a Windows disk (`--ext-location`; #5, by Noxy); Premiere
  starts even when one of them cannot be linked.
- An even sound clock: `wine-speed/winmm.dll` and `winepulse.so`, and Premiere's sound at 20 ms of MME latency with
  them (30 ms without).
- Playback priority, recovery of missing Object Mask data for an exact copy of a project (`PRNUX_MASK_ROOT`), media
  prepared on drop, read-only media folders in Bubblewrap, a start project (`PRNUX_START_PROJECT`).
- A desktop shortcut, media on other disks, and a switch for the tr_TR locale fix (`PRNUX_LOCALE_FIX`).
- Premiere Pro 2027; faster text in `gdiplus.dll` (`gdiplus-text.patch`); the `ntsync` module loaded at boot, a nice
  limit for the user, and thread hints for Premiere's interface, display and audio threads.
- Premiere 25 draws its interface on the CPU and keeps its monitors off the DirectX path (#4, by Noxy).
- Faster drawing: the patched `gdiplus.dll` of `wine-speed/` (now in git) and a font cache of 64 fonts in place of 10;
  `--stock-wine` keeps the runner's own files. A fix for underlines of any length in `GdipDrawDriverString`.
- Premiere runs in a systemd scope of its own with more CPU and I/O weight; `.prproj` files open through the launcher;
  media analysis is off in a new preferences file; Wine's menu builder is off.
- The window helper looks for black popups at least every 2 seconds.

## 2026-12-15

- A dialog that Premiere opens for dropped files takes input under Wine's X11 driver (the drop library, `x11-drop/`).
- The launcher writes Premiere 2026's settings for Wine before each start, and moves blank popups away.
- Premiere 2026's start-up compatibility report is off; a 40 ms audio action in the menu entry (#2).
- Premiere from Adobe's `Set-up.exe` (`--setup`), and launch options for Premiere 2026: locale handling, audio
  latency and software rendering (#1).

## 2026-10-29

- The first version: the installer, the launcher, `doctor.sh` and `uninstall.sh`, the JSON shim (`winrt-json/`) and
  pinned downloads, for Premiere Pro 2024 and 2026.
- Object Mask: its models are copied from the Windows installation (Premiere Pro 25 and newer), with the Mesa
  packages that have dzn's patch 28.
- Package names of Ubuntu 24.04 (the `t64` suffix), virtual packages, and `gzip` as a base package; the installer ran
  on Ubuntu 24.04, Debian 13, Fedora 44 and openSUSE Tumbleweed.
