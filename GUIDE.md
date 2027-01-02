# PremiereNux

**Run Adobe Premiere Pro 2024, 2026 or 2027 on Linux with Wine.**

[![tests](https://github.com/BuggingDev/PremiereNux/actions/workflows/tests.yml/badge.svg?branch=main&event=push)](https://github.com/BuggingDev/PremiereNux/actions/workflows/tests.yml?query=branch%3Amain)
[![wine-speed](https://github.com/BuggingDev/PremiereNux/actions/workflows/wine-speed.yml/badge.svg?branch=main&event=push)](https://github.com/BuggingDev/PremiereNux/actions/workflows/wine-speed.yml?query=branch%3Amain)
[![license](https://img.shields.io/github/license/BuggingDev/PremiereNux)](LICENSE)

[Quick start](#quick-start) · [Requirements](#requirements) · [Plug-ins](#install-a-plug-in-or-extension) · [NVIDIA playback](playback/README.md) · [Troubleshooting](#troubleshooting) · [Changelog](CHANGELOG.md)

PremiereNux sets up Wine, DXVK and vkd3d-proton, adds Premiere to your desktop and applications menu,
and installs a helper for plug-ins and extensions. Bring your own licensed copy of Premiere.
This independent project ships no Adobe software and has no affiliation with Adobe.

| I want to… | Start here |
| --- | --- |
| Install Premiere from a mounted Windows drive | [Preview the installation](#quick-start) |
| Enable local agents, panel CSS and memory profiles | [Nux Control](control/README.md) |
| Replace timeline clips with a live After Effects composition | [NuxLink live link](nuxlink/README.md#live-link) |
| Send timeline clips to After Effects and refresh rendered versions | [NuxLink with NuxFX](nuxlink/README.md) |
| Put 3D from Blender over timeline clips | [NuxLink with Blender](nuxlink/README.md#blender) |
| Update an existing installation | [Fast update](#fast-update) |
| Use Adobe’s installer instead | [Install from Set-up.exe](#from-adobes-set-upexe) |
| Import H.264 MP4 recordings with Opus audio | [Direct import](#media) comes with the standard installation |
| Use NVIDIA hardware | [Enable CUDA rendering](#gpu-rendering) or [add the optional NVDEC reader](playback/README.md) |
| Use an AMD GPU | [AMD GPUs](#amd-gpus) |
| Investigate stuttering or missing frames | [Measure playback](#measure-playback) |

**Tested on CachyOS with an Intel Core i5-12400F and RTX 4060 Ti.** Premiere 26.5.2 was tested
with CUDA playback, masks, Object Mask tracking and software and NVENC exports. Tests on 27.0.1
covered Sapphire and Continuum 2026.5 effects and most of their tools. AMD and Intel GPUs remain
untested. Review the [known limitations](#known-limitations) before installing.

<details>
<summary>Wine build and project origins</summary>

PremiereNux uses Wine TkG staging 11.17. It builds on the [MattKC forum guide](https://forum.mattkc.com/viewtopic.php?t=337)
and uses the GPU stack of [NuxFX](https://github.com/BuggingDev/NuxFX). The test desktop ran KDE Plasma 6.8.

</details>

<p>
<img src="docs/screenshots/08-object-mask-tracked.png" alt="Premiere Pro 2026 under PremiereNux: Object Mask tracked to the last frame of a test clip" width="50%">
<img src="docs/screenshots/09-object-mask-export.png" alt="A frame of the exported H.264 file: only the masked disc is left, in grey" width="47%">
</p>

*Object Mask tracked to the last frame of a test clip, and a frame of the H.264 export with that mask: Premiere Pro
2026 (26.0) with the first version of PremiereNux, in October 2026, on Arch Linux under WSL with software rendering.
The launcher now also makes the white menu bar dark.*

## Before you run it

- **Dry run first.** `./install.sh --dry-run` prints the plan for your machine and changes nothing. Every file the
  installer writes, every `sudo` command and every download: [docs/system-changes.md](docs/system-changes.md).
- **Runs as you.** The installer refuses to run as root. It uses `sudo` only for missing system packages and for three
  files in `/etc`, each only when needed: `vm.max_map_count` raised to 1048576 and the `ntsync` module loaded at boot
  (both also at once), and a nice limit of -11 for your user (from the next login). With `--no-packages`, nothing runs
  with `sudo`. No services, setuid programs or autostart entries
  ([details](docs/system-changes.md#what-runs-with-sudo)).
- **Pinned downloads.** The Wine runner (Kron4ek's TkG staging build), DXVK, vkd3d-proton and winetricks come from their
  projects on GitHub, at fixed versions checked by SHA-256; a mismatch stops the installer. winetricks checks its own
  downloads (the Visual C++ runtime, `d3dcompiler_47`, the core fonts) but goes on after a mismatch
  ([details](docs/system-changes.md#network-use)).
- **No telemetry.** PremiereNux's scripts send nothing and look for no updates. Premiere and Adobe's components connect
  to Adobe as they do on Windows ([details](docs/system-changes.md#network-use)).
- **Eleven compiled files**, ten patched Wine files in [wine-speed/](wine-speed/) and the JSON shim in
  [winrt-json/](winrt-json/), pinned by SHA-256. [tools/verify-binaries.sh](tools/verify-binaries.sh) builds them
  again from source to compare the bytes, which needs
  [the same compilers](docs/system-changes.md#compiled-files-in-the-repository).
  `./install.sh --stock-wine --build-shim` uses none of them.
- **CI** ([runs](https://github.com/BuggingDev/PremiereNux/actions)): shellcheck, a syntax check of the Python files,
  the pin check and [every test](docs/development.md#tests) on each push, and the patches of `wine-speed/` against
  Wine 11.17's source when they change. None of it runs Premiere, which is checked on the machine named above.
- **Uninstall.** [scripts/uninstall.sh](scripts/uninstall.sh) lists what it removes and asks first
  ([what it keeps](#uninstalling)).
- **Not a sandbox.** Premiere and its plug-ins run with your rights and reach your files through Wine's drive `Z:`.
  The threat model, and how to report a security problem: [SECURITY.md](SECURITY.md).

## Quick start

You need x86_64 Linux with a Vulkan 1.3 GPU driver and a sound server, and Premiere Pro from your own Windows
installation; a mounted Windows partition is found on its own. All of it: [Requirements](#requirements).

```sh
git clone https://github.com/BuggingDev/PremiereNux.git
cd PremiereNux
./install.sh --dry-run   # prints the plan for this machine and changes nothing
./install.sh
```

The installer finds the Windows files or asks where they are, shows its plan and asks before it starts; it asks again
before it installs missing system packages with `sudo` (`--yes` answers every question). When it is done, start
Premiere from its menu entry or its desktop icon.

- **Update** with [the fast updater](#fast-update). After updating Premiere on Windows, run
  `./install.sh --force`.
- **Remove:** `scripts/uninstall.sh` ([what it keeps](#uninstalling)).
- **Problems:** `~/.local/share/premierenux/scripts/doctor.sh` prints what a bug report needs and changes nothing.
  Then see [Troubleshooting](#troubleshooting), or
  [open an issue](https://github.com/BuggingDev/PremiereNux/issues/new/choose).

### Fast update

Close Premiere and run these commands in the PremiereNux checkout.

```sh
git pull --ff-only
./update.sh
```

The updater works offline once you have the checkout. It refreshes the scripts, native latency helper, X11 helpers,
Vulkan layer and the [optional NVIDIA decoder](playback/README.md) if already installed.
It also upgrades the previous PremiereNux build of GDI+ in the bundled Wine runner.
It leaves stock and custom GDI+ builds, stock plug-ins, preferences, CUDA selection, projects and media alone.

- Run `./update.sh --dry-run` to build and compare without installing.
- Install `pkg-config` and libxcb headers to build the native popup helper (Debian and Ubuntu use
  `libxcb1-dev`, Fedora uses `libxcb-devel`, Arch uses `libxcb`).
- Run `./update.sh --scripts-only` if you don't have the native build tools.
- Run `./install.sh` for the Wine runner or new desktop actions. Include `--cuda` to use CUDA.

## Contents

- [Before you run it](#before-you-run-it)
- [Quick start](#quick-start)
- [Features](#features)
- [Requirements](#requirements)
- [Installing](#installing)
- [Starting Premiere](#starting-premiere)
- [Settings](#settings)
- [Media](#media)
- [Speed and latency](#speed-and-latency)
- [Troubleshooting](#troubleshooting)
- [Known limitations](#known-limitations)
- [Uninstalling](#uninstalling)
- [More documentation](#more-documentation)
- [Credits and license](#credits-and-license)

## Features

- **One installer** for Wine, DXVK, vkd3d-proton, fonts, the WebView2 runtime and the Windows parts that Premiere
  needs. Run it again at any time: finished parts are skipped, and an older installation gets the new scripts and DLLs.
- **A launcher** that writes the settings Premiere needs under Wine, and works around what goes wrong without them:
  a blank Program monitor, popups left behind as black boxes, dialogs that freeze after a file drop, a sound server
  that does not answer (it picks one that does), a Turkish locale.
- **Playback while the CPU is busy.** Premiere runs in a systemd scope of its own, ahead of other applications. While a
  compiler kept about ten threads busy, Premiere 26.5.2 played 20 s of a 2880x1620, 60 fps H.264 clip from a hard disk
  at ½ resolution without dropping a frame; with the CPU weight that the desktop gives every application, it dropped
  798 of 1222 ([details](docs/performance.md#premiere-first-cpu-disk-and-memory)).
- **A faster interface.** With the patched `gdiplus` and a larger font cache, Premiere's interface thread works two
  thirds less during playback, and the window answers in 2 ms (95th percentile) in place of 12 to 85 ms (Premiere
  26.5.2, [details](docs/performance.md#the-interface)).
- **Frames and sound on time.** A frame that a display thread draws reaches the screen after about 1.5 ms, where plain
  Wine showed it 14 to 23 ms late or not at all (measured with a test program). With the even sound clock of
  `wine-speed/` the launcher sets Premiere's MME latency (Premiere 2026 and 2027) to 20 ms in place of 30, and the
  threads that a click or playback waits for get a shorter time slice and a lower nice value, so they run sooner.
- **GPU rendering with CUDA** on NVIDIA, if you want it (`--cuda`). AMD and Intel GPUs were not checked.
- **Plug-ins and extensions.** Extension panels (`.zxp`), UXP plug-ins (`.ccx`), VST3 plug-ins and single AEX or PRM
  files install in place, with a backup; EXE and MSI installers run offline in a Bubblewrap sandbox on a copy of the
  prefix; plug-ins on your Windows disk can be linked instead (Sapphire, Voukoder, ...). When an extension has no valid
  signature, the launcher turns on CEP's PlayerDebugMode, which also lets CEP open extensions changed after signing
  (`PRNUX_EXT_CHECK=0` leaves this out).
- **Drag and drop.** A dialog that Premiere opens for dropped files takes input (checked with 26.5.2 on Wine's X11
  driver, which runs on Xwayland under a Wayland desktop). With `PRNUX_DISPLAY=wayland`, the Wayland driver of
  `wine-speed/` takes drops and files on the clipboard, which Wine's own ignores (checked under KWin 6.8 with GTK 3,
  GTK 4 and Qt programs and a test window, not yet with Premiere).
- **More file types.** *Import* also lists 84 types that Premiere 2027 does not import, or does not open under Wine
  (WebM, FLAC, Opus, SVG, ASS subtitles and more), and hands Premiere editing copies made with FFmpeg
  ([Media](#media)).
- **Direct MP4/Opus support.** The installer adds [NukeAV 5.1.4](https://github.com/AnarchByte0/NukeAV), which reads H.264/Opus MP4 files from their original
  paths. It skips its audio conform cache to make timeline insertion quicker. The source file and Premiere preferences
  stay untouched.

<details>
<summary>More screenshots</summary>

All of them were taken in October 2026 with the first version of PremiereNux and Premiere Pro 2026 (26.0), on Arch
Linux under WSL with software rendering. Since then the launcher also writes the settings that keep the labels of
Effect Controls apart and makes the menu bar dark, and the installer has more steps. The Premiere screenshots show its
window only.

An Ellipse Mask drawn in the Program monitor, with its settings in Effect Controls:

![An Ellipse Mask in the Program monitor](docs/screenshots/04-mask-draw.png)

After *Change to Opacity Mask*: the clip shows only inside the ellipse.

![The mask as an Opacity Mask](docs/screenshots/05-mask-opacity.png)

A frame of the exported H.264 file (20 s, exported at 1920x1080 and shown here at 1280x720): the mask is in the output.

![Frame of the exported MP4](docs/screenshots/06-exported-frame.png)

Object Mask on a test clip, a red disc that crosses a gradient. One click on the disc makes the mask; after
*Track forward* it sits on the disc at the last frame (the first image of this page):

![Object Mask on the first frame](docs/screenshots/07-object-mask.png)

The installer's plan (`./install.sh --dry-run` shows it and changes nothing). That host reached the GPU through
Direct3D 12 (`/dev/dxg`), so the plan has Mesa's dzn driver; a host with its own GPU driver does without it:

![The installer's plan](docs/screenshots/01-installer-plan.png)

The end of a second run, with everything already installed (finished parts are skipped; the installer now has 18
steps):

![The end of an installer run](docs/screenshots/02-installer-done.png)

That system (`fastfetch`):

<img src="docs/screenshots/10-fastfetch.png" alt="fastfetch: Arch Linux x86_64, Intel Core i5-12400F, NVIDIA GeForce RTX 4060 Ti, Wine 11.17, Premiere Pro 2026" width="640">

</details>

## Requirements

- x86_64 Linux, with an X11 or a Wayland session (Wine draws through Xwayland there, or through its own Wayland driver
  with `PRNUX_DISPLAY=wayland`)
- a GPU driver with Vulkan 1.3. GPU rendering was checked only with CUDA on an NVIDIA GPU (`--cuda`); AMD and Intel
  GPUs were not checked
- a sound server: PipeWire with `pipewire-pulse`, or PulseAudio
- `sudo`, `curl` and `git`. The installer adds what else it needs (Wine's libraries, `python3`, a C compiler
  and a few development headers) with apt, dnf, pacman or zypper, and prints the list on other distributions
- about 15 GB of free disk space, and room for a second copy of Premiere with `--setup`
- Premiere Pro 2024 (24.4), 2026 or 2027, and your own Adobe licence: the folders of a Windows installation, or Adobe's
  `Set-up.exe` (not checked end to end, and Premiere may not start from it: [below](#from-adobes-set-upexe)). Premiere
  Pro 2025 (25) installs too; a contributor ran it ([#4](https://github.com/BuggingDev/PremiereNux/pull/4)). 2026 and
  2027 get all of the launcher's settings for Premiere, 2025 the interface and monitor ones, and 2024 only the one that
  turns off the start-up report ([details](docs/how-it-works.md#settings-the-launcher-writes-for-premiere)). Other
  versions get a warning that they may not start.

## Installing

### From a Windows installation

The easiest way is a mounted Windows partition (for example `/run/media/you/Windows`): the installer finds it.

Otherwise, install Premiere Pro with Creative Cloud on a Windows PC or in a VM, and copy these folders into one
directory, keeping their Windows names:

```
Program Files/Adobe/Adobe Premiere Pro 2027   (or 2026, 2024)
Program Files/Common Files/Adobe/Premiere Pro/27.0/<id>/ObjectMask   (25 and newer: Object Mask; 26.0 for 2026)
Program Files/Common Files/Adobe/Adobe Desktop Common
Program Files (x86)/Common Files/Adobe/Adobe Desktop Common
Program Files (x86)/Microsoft/EdgeWebView/Application/<version>
Windows/System32/msxml3.dll  msxml3r.dll          (and the same two in Windows/SysWOW64)
Windows/Fonts/                                    (the Adobe*, Minion*, Myriad*, SourceCodePro*, SourceSansPro* files)
```

Then run `./install.sh --windows /path/to/that/directory`. `--premiere-dir DIR` takes the Premiere folder alone, but the
other parts are then missing and Premiere may stay blank.

With several Premiere versions on the Windows side, the installer offers the newest one (`--yes` takes it). For another
one, name its folder: `./install.sh --premiere-dir "/run/media/you/Windows/Program Files/Adobe/Adobe Premiere Pro 2026"`.
The folder keeps its name in the prefix, because Premiere's own data holds that path.

### From Adobe's Set-up.exe

This route was not checked end to end, and Premiere may not start from it: Premiere's start needs Windows' own
`msxml3.dll` and `msxml3r.dll`, and Adobe's setup runs in a Wine prefix, which has neither (the installer's plan reports
them as not found). Install Wine with its matching `wineserver` first. Mount or extract your Adobe media, keep its
files together, and run one of these:

```sh
./install.sh --setup "/path/to/Adobe Media/Set-up.exe" --yes
./install.sh --setup "/path/to/Adobe Media" --yes --cuda
./install.sh --setup "/path/to/Premiere.zip" --yes
./install.sh --setup "/path/to/Adobe Media" --dry-run
```

- A ZIP is unpacked under `~/.local/share/premierenux-setup` and that copy is deleted at the end. It may hold Adobe's
  setup, the `Adobe Premiere Pro 2027` folder, or a copied Windows drive with `Program Files` and `Windows`. The last one
  also brings the components that the first two lack.
- When the same media is given again, as an update from NuxApps does, Adobe's setup does not run again (`--force` runs it).

- A folder is searched at its top level and one level below, ignoring case. If several installers match, give the exact
  file. The dry run checks the path without starting Wine.
- Each run makes a fresh setup prefix under `$XDG_DATA_HOME/premierenux-setup` (normally
  `~/.local/share/premierenux-setup`), so allow space for two copies. A Wine prefix does not keep a program away from
  your files.
- Complete Adobe's prompts with the default `C:` location and close the installer: PremiereNux then finds Premiere and
  imports it. `--yes` accepts PremiereNux's defaults only, so Adobe's sign-in and system password prompts may still
  appear.
- If only AdobeIPCBroker and Wine services remain after setup and the Premiere executable and metadata
  are present, import continues after ten seconds. Other child processes still get up to one hour.
- To resume after Adobe's setup, run `./install.sh --windows "/printed/prefix/drive_c" --yes`. Keep the setup prefix
  until the import works. Premiere files already in the runtime prefix are skipped unless you add `--force`.

### Installer options

| Option | What it does |
|---|---|
| `-y`, `--yes` | take every default (needs Windows files it can find, or `--windows` / `--premiere-dir`) |
| `--setup PATH` | run Adobe's `Set-up.exe` (a file, a ZIP, or an extracted media folder) with the system's Wine |
| `--windows DIR` | the root of a Windows installation: a mounted partition, or a folder with its layout |
| `--premiere-dir DIR` | the `Adobe Premiere Pro 2027` (or 2026, 2024) folder alone |
| `--home DIR` | the install folder (default `~/.local/share/premierenux`) |
| `--cuda` | install the CUDA bridge (nvidia-libs) and let Premiere render with CUDA |
| `--no-packages` | install no system packages |
| `--no-webview` | do not copy the WebView2 runtime (the Home screen panels need it) |
| `--no-desktop-icon` | no shortcut on the desktop (the menu entry is made anyway) |
| `--no-dzn` | no dzn and Mesa OpenGL (the default when `/dev/dxg` is missing) |
| `--build-shim` | build the JSON shim from `winrt-json/` (needs MinGW-w64) |
| `--build-wine-speed` | build the files of `wine-speed/` from Wine's source in place of the shipped ones |
| `--stock-wine` | keep, or put back, the runner's own `gdiplus.dll`, `winmm.dll`, `comdlg32.dll`, `winepulse.so`, `winewayland.so`, `winex11.so`, `dxgi.dll`, `dcomp.dll`, `mlang.dll`, `ucrtbase.dll`, font cache and `user32.dll` |
| `--force` | redo parts that look finished |
| `--dry-run` | show the plan and change nothing |

Every step of the installer, and why it is there: [docs/how-it-works.md](docs/how-it-works.md#what-the-installer-does).

## Starting Premiere

Start Premiere from its menu entry or its desktop icon, or from a terminal:

```sh
~/.local/share/premierenux/scripts/launch_premiere.sh                  # the Home screen, or your start project
~/.local/share/premierenux/scripts/launch_premiere.sh Film.prproj      # open a project
~/.local/share/premierenux/scripts/launch_premiere.sh --home           # the Home screen, even with a start project
```

A double-clicked `.prproj` file opens through the launcher too.

**The menu entry's right-click menu** has four more ways to start: *Try 10 ms*, *Try 20 ms* and *Try 40 ms audio
latency* (a buffer request to the sound server), and *Use software rendering*. Try 20 ms if the sound breaks up, and
40 ms if it still breaks up while the CPU is busy. A line `PRNUX_AUDIO_LATENCY=20` in the config file (see
[Settings](#settings)) makes it stay.

### GPU rendering

With `--cuda`, Premiere 2026 renders with *Mercury Playback Engine GPU Acceleration (CUDA)*.
Checked with 26.5.2 on an RTX 4060 Ti: the Program monitor plays, pen masks show their points and follow a dragged
point, Object Mask tracks, and the export holds the masks, with the software encoder and with NVENC. If the Program
monitor stays blank anyway, close Premiere and choose *Use software rendering*. Without `--cuda`, Premiere renders in
software.

### AMD GPUs

On an AMD GPU the installer uses the system's Vulkan driver (Mesa RADV) for DXVK and vkd3d-proton; no extra driver or
`--cuda` is needed. The CUDA bridge stays hidden because it needs an NVIDIA GPU. Premiere still has its OpenCL renderer
(*Mercury Playback Engine GPU Acceleration (OpenCL)*), and PremiereNux turns it on with Mesa's Rusticl OpenCL driver:

- the launcher loads `premierenux_opencl.so` (`opencl/`), which reports Rusticl's platform as AMD's OpenCL 2.0, so
  `GPUSniffer.exe` and Premiere accept the AMD GPU as a compute device;
- Premiere saves the renderer in each project, so the launcher sets the OpenCL renderer in the projects it opens
  (`launch/renderer.c`; the first change saves a copy in `~/.local/share/premierenux/backups/project-renderer/`);
  projects opened inside a running Premiere need *File > Project Settings > Renderer > Mercury Playback Engine GPU
  Acceleration (OpenCL)* once;
- the installer adds `clCreateCommandQueueWithProperties` to the runner's `opencl.dll` (`scripts/opencl_queue.py`).
  Premiere's renderer needs it, and with `--stock-wine` Premiere renders in software;
- *File > Project Settings > General* shows the renderer in use. The first start with it compiles Premiere's GPU
  programs and takes longer;
- `PRNUX_OPENCL=0` leaves the shim out and `PRNUX_OPENCL_RENDERER=0` leaves project files alone;
- checked on an AMD RX 6700 XT under Xvfb: playback renders the sequence through Rusticl with the OpenCL renderer. A
  speed or CPU-use measurement on a real display was not made here.

Other AMD support:

- the Vulkan present layer (`vk-present/`) and the GDI+ and sound changes (`wine-speed/`) work on every GPU;
- the optional [playback module](playback/README.md) decodes H.264 and HEVC frames on the GPU through VAAPI on AMD
  and Intel cards, in place of NVIDIA's NVDEC;
- the thread hints include Mesa RADV's queue thread (`radv_queue`), next to DXVK's and vkd3d-proton's;
- `scripts/prepare_media.py` encodes editing copies with VAAPI (`h264_vaapi`) on an AMD or Intel GPU, with a CPU
  fallback, in place of NVENC and CUDA on NVIDIA;
- `scripts/doctor.sh` lists the AMD GPU and whether VAAPI encoding is available, and
  `scripts/playback_report.py` reads the GPU's busy use and video memory from amdgpu's sysfs files;
- the install step adds Mesa's RADV Vulkan driver package (`vulkan-radeon` on Arch, `mesa-vulkan-drivers` on Debian,
  Ubuntu and Fedora) when it is missing.
- with the OpenCL renderer, Premiere's effects that support OpenCL run on the GPU through Rusticl; some effects and
the interface still use the CPU (the interface is drawn by the CPU on purpose, `premiere_settings.py`), while DXVK,
the playback module and editing copies also use the GPU.

### Open a project at launch

To skip the Home screen, add a line such as
`PRNUX_START_PROJECT=/home/alex/Videos/Editing.prproj` to the config file: the absolute path of an existing project,
without quotes. It opens the same project each time, so use *Save As* for a new edit. A project named on the command
line comes first, and a missing start project falls back to the Home screen.
Right-click the menu entry and choose *Start without opening a project* to bypass it once.

### Install a plug-in or extension

Close Premiere. Right-click one trusted file and choose *Install in Premiere*.
If you don't see that action, choose *Open With → Other Application* and search for *Install in Premiere*, or open
it from the applications menu. [File manager instructions](docs/how-it-works.md#right-click-install-in-file-managers)
cover the Scripts and Send To menus, terminal file managers and custom commands.

The installer accepts ZXP, CCX, VST3, AEX and PRM plug-ins, standalone EXE and MSI installers, and ZIP, RAR or 7z
archives. An archive can contain any of these or a CEP panel folder with `CSXS/manifest.xml`. Right-click Premiere's
launcher and choose *Premiere plug-ins and extensions* to check what is installed and whether Premiere loads it.
You can also use the command line.

```sh
plugins="$HOME/.local/share/premierenux/scripts/install_plugin.sh"
"$plugins" panel.zxp
"$plugins" tool.ccx
"$plugins" --list
"$plugins" --remove com.example.panel
"$plugins" --inspect effects.zip
"$plugins" effects.zip
"$plugins" --member "Panels/My Panel/CSXS/manifest.xml" panels.rar
"$plugins" --member "Adobe/Setup.exe" bundle.7z
"$plugins" --restore "/path/to/the/printed/backup"
```

Extensions, UXP plug-ins, VST3 plug-ins and single AEX or PRM files go in place: only what they replace moves to a
backup in `plugin-backups`. An extension goes where an older version of it is, else to
`Program Files (x86)\Common Files\Adobe\CEP\extensions` as with Adobe's installers; a UXP plug-in to the user's
`UXP\Plugins\External` folder, in place of its other versions, and into Adobe's list of UXP plug-ins when the prefix
has one (a plug-in that the list leaves out does not load); a VST3 plug-in, a file or a bundle folder, to
`Common Files\VST3`, where Premiere finds it after *Scan for Plug-Ins* in *Preferences > Audio > Audio Plug-in
Manager*. A package for another app, a later Premiere or a newer CEP is refused before anything changes. `--remove`
takes an extension or plug-in out by its id or folder name, and `--restore` with the printed backup undoes an install or
a removal.

CEP opens an extension that has no signature, or whose files differ from what its signature lists (a file changed,
missing or added), only with PlayerDebugMode, and its item in *Window > Extensions* does nothing otherwise. The
launcher checks the extensions before each start and turns PlayerDebugMode on when one needs it, or when CEP refused one
at the last start; it also enters a UXP plug-in that Adobe's list leaves out. `extensions.log` in the run's log folder
has a line for each one.

**Asteria 2.0.6 (experimental).** Close Premiere. Use the plug-in installer with the original
Windows installer or run these commands from the repository root. The second command prompts
privately for your key. Use it only for a new activation.

```sh
./scripts/install_plugin.sh "/path/to/Asteria.exe"
./scripts/install_plugin.sh --asteria-license
```

PremiereNux uses 7-Zip to extract a verified installer payload. One backup covers the CEP panel,
`Asteria.aex` and the vendor's license tools. The optional key prompt stores the key in the Wine
profile, separately from that backup. PremiereNux never checks the key itself. The effect contacts
Adobe Basics when Premiere loads it. Existing license data stays untouched.

Open *Window > Extensions > Asteria*. In Premiere 2027 the panel created an animated title and
the effect appeared in Effect Controls. **Known issue:** the rendered title still showed red
activation stripes on Wine 11.17 and 11.23 with an active license receipt. Verify a test title
before using Asteria in a project. The Windows license manager may also need WebView2.

**Spunkram Library.** Close Premiere and select `SpunkramInstaller.exe` (Motionflow 0.1.0) in the plug-in installer,
or run the following from the repository root.

```sh
./scripts/install_plugin.sh "/path/to/SpunkramInstaller.exe"
```

PremiereNux recognizes the installer by SHA-256 and downloads Spunkram Library 1.0.33 and the Windows
Motionflow components from the vendor. The EXE never runs. Open *Window > Extensions > Spunkram Library*
in Premiere 25 or newer with CEP 12 and sign in. The panel checks for updates and may download FFmpeg.
If preset imports need the bridge, choose *Edit > Preferences > Control Surface > Add*, select
*Motionflow Bridge* and restart Premiere. Use `--restore` with the printed backup to undo the panel
and all five companion files together. The panel's own downloads and account data stay in place.

**Motion Bro.** Install the archive containing the panel, then open it under *Window > Extensions*. Drag a
[compatible preset pack](https://motionbro.com/help/how-to-install-a-presets-pack/) (`.mbr`) from your file manager
onto the panel's package installer or use *Select a Package*. This works by default. If you use an older
[sandbox media view](media-view/README.md), rebuild its helper and restart Premiere.
Legacy packs marked `apps = AE` can show previews in Premiere but require After Effects to apply the transitions.

Archive selection prefers an extension or plug-in package, then the Adobe build of an installer. Only the selected file,
VST3 bundle or CEP panel is installed. Enter passwords at the prompt. Use 7-Zip for archives, Zenity for the menu,
and Bubblewrap and Xvfb for offline setup. Inno Setup and MSI run unattended. Use `--interactive` for custom settings.
Other installers open on your X11 display. Interactive installers can access that display. Install only packages you
trust, as their plug-ins will run inside Premiere. Apart from Spunkram, packages requiring downloads or multiple
installation files need a standalone build.

Other installers (EXE or MSI) work in a copy of the configured prefix, using copy-on-write when available. PremiereNux
switches prefixes after a successful setup that adds or updates plug-ins or extensions (MediaCore, CEP, UXP or VST3). The
previous prefix stays in `plugin-backups` next to the live prefix. Restoring it swaps **the entire prefix**, including
later changes. Check the Effects panel after restarting Premiere to verify compatibility.

**Mister Horse Animation Composer.** On Premiere 2027 the installer builds
[Animation Composer 2.2.3 support](composer/README.md) by default. This enables the Product Manager
installer, Wine directory notifications and the local UXP connection. Install Mister Horse Product Manager
from your own MSI, then start it from your menu and sign in.

```sh
"$plugins" MisterHorseProductManagerSetup_3.8.1.msi
~/.local/share/premierenux/scripts/run_app.sh misterhorse
```

*Log in with browser* opens your browser. Let it hand the `misterhorsepm://` link back to Product Manager.
Choose *Animation Composer* and *Starter Pack* for Premiere, close Product Manager and open
*Window > Extensions > Animation Composer* in Premiere. Product Manager needs internet access to download
the plug-in. The panel communicates with Premiere over a local connection.

**Plug-ins and extensions** can stay on the mounted Windows disk:

```sh
~/.local/share/premierenux/scripts/launch_premiere.sh --ext-location "/run/media/you/Windows"
```

`--ext-location DIR` (repeatable) links the plug-ins, the CEP extensions and their support folders into the prefix;
nothing is copied. DIR can also be a `MediaCore` folder, a CEP `extensions` folder, a single plug-in or extension, or a
folder of the Windows layout (`Program Files`, `ProgramData`, a user's `AppData`). The links stay in the prefix, so later
starts from the menu entry use them, and the source folders must stay available. More in
[docs/how-it-works.md](docs/how-it-works.md#plug-ins-and-extensions).

**Another installed version.** A later install of another version moves the menu entry to it. Start the other one with
`PP_DIR="<its folder in the prefix>" launch_premiere.sh`.

## Settings

Change the launcher's behaviour with a `KEY=value` line in `~/.config/premierenux/premierenux.conf`, or with an
environment variable for one start (`PRNUX_PANEL_FIX=0 launch_premiere.sh`). Settings marked *(env)* are read from the
environment only. The installer keeps its own lines in the same file; leave those as they are.

| Setting | Default | What it does |
|---|---|---|
| `PRNUX_PLAYBACK_BUFFER=1` | keep current | In Premiere 27.0, prefetch up to 300 frames while stopped with 16 requests outstanding. Playback can queue 600 frames with 96 requests pending. This can use more RAM, keep the CPU busy after a seek and delay the first frame. Set 0 and launch once to restore Premiere’s defaults. Removing the line alone keeps the last values. |
| `PRNUX_PREVIEW_DIVISOR=2` | keep current | set sequence playback and scrubbing previews at launch on Premiere 26+. Use 1 for full, 2 for half or 4 for quarter. Export resolution stays unchanged. |
| `PRNUX_AUDIO_LATENCY=MS` | the server's | ask the sound server for a buffer of MS milliseconds (10, 20, 40) |
| `PRNUX_NOTIFY=0` | on | silence launcher notifications, including audio and startup warnings |
| `PRNUX_START_PROJECT=PATH` | none | open this project in place of the Home screen |
| `PRNUX_DISABLE_CUDA=1` | 1 without `--cuda` | hide the CUDA bridge: Premiere renders in software (on AMD, the OpenCL renderer is used instead) |
| `PRNUX_OPENCL=0` | 1 on AMD | leave out `premierenux_opencl.so`: Premiere does not see Rusticl as an AMD OpenCL platform and renders in software |
| `PRNUX_HIP=0` | 1 on AMD | leave out the HIP DLLs of `hip/`: Boris FX Sapphire renders on the CPU |
| `PRNUX_OPENCL_RENDERER=0` | 1 on AMD | do not set the OpenCL renderer in the projects the launcher opens |
| `PRNUX_LOCALE_FIX=0` | 1 | keep a Turkish (`tr_TR`) locale for Premiere (see [Troubleshooting](#troubleshooting)) |
| `PRNUX_FAST_CUTS=0` | 1 | turn off [NVDEC session reuse](playback/README.md) across matching H.264 clips |
| `PRNUX_NVDEC=0` | 1 when installed | let NukeAV handle all frames without the [optional native reader](playback/README.md) |
| `PRNUX_VIDEO_TRACE=1` | 0 | log native cache hits, seeks, fallbacks and request times for `scripts/doctor.sh` |
| `PRNUX_NATIVE_LAUNCH=0` | 1 | use Python launch preparation, pactl audio discovery and pgrep to find a running Premiere |
| `PRNUX_NATIVE_MEDIA=0` | 1 | use Python for repeat imports and ffprobe for media scans. [Compare timings](docs/performance.md#native-helper-timings) |
| `PRNUX_THREAD_HINTS=0` | 1 | leave out the priority hints for the threads that playback and clicks wait for |
| `PRNUX_SURFACE_FLUSH_MS=N` | 1 | how often, in ms, `wine-speed/`'s gdiplus hands what was drawn to the screen; 0 turns it off |
| `PRNUX_PRESENT_FIX=0` | 1 | leave out the Vulkan present layer |
| `PRNUX_GL_UPLOAD=0` | 1 | upload 4K frames to OpenGL from plain memory ([details](docs/performance.md#large-frames-on-their-way-to-the-monitor)) |
| `PRNUX_IMAGE_CACHE=0` | 1 | read Premiere's programs into memory at each start, without the 1.6 GB of copies in `cache/images` ([details](docs/performance.md#memory-for-premieres-programs)) |
| `PRNUX_CUDA_CACHE=0` | 1 | do not keep CUDA's large pinned buffers (up to 512 MiB) between frames |
| `PRNUX_CPU_WAKE_US=...` | 0 | while Premiere runs, keep the CPUs in idle states that wake up within this many microseconds (0: polling, the most power; 2: also C1E; `off`: leave them); needs write access to `/dev/cpu_dma_latency` ([details](docs/performance.md#waking-up-on-time-timer-slack-and-idle-states)) |
| `PRNUX_TIMER_SLACK_NS=N` | 1 | timer slack of Premiere's processes in ns (the kernel's default is 50000); 0 leaves the kernel's |
| `PRNUX_EXT_CHECK=0` *(env)* | 1 | leave out the check of extensions and UXP plug-ins before a start (PlayerDebugMode for an extension without a signature, Adobe's list of UXP plug-ins) |
| `PRNUX_UI_TEXT=0` | 1 | Restore the previous text rendering on the next launch. By default, Wine’s Tahoma menu and panel labels use grayscale smoothing at 9–16 pixels. The bundled GDI+ uses ClearType for display DCs and increases edge coverage for light grey text in software. Font sizes, spacing and desktop DPI stay the same. |
| `PRNUX_CRASH_DIALOG=1` | 0 | show Wine's dialog when a program crashes. It keeps the crashed program, and the plug-in that waits for it, until you close it |
| `PRNUX_DARK_MENU=0` | 1 | leave Wine's colors as they are (the launcher gives the menu bar, drop-down menus and the window color Premiere's dark grey, and Windows' own dialogs, such as *Import*, a dark face) |
| `PRNUX_VULKAN=...` | `auto` | the Vulkan driver: `auto`, `dzn` (Vulkan on Direct3D 12) or `system` |
| `PRNUX_DISPLAY=...` | `auto` | Wine's display driver: `x11` (on Xwayland under a Wayland desktop), or `wayland`; `auto` takes X11 unless there is no X server ([details](docs/how-it-works.md#x11-or-wayland)) |
| `PRNUX_WINEDEBUG=...` | `-all` | Wine's debug channels, for example `+seh` |
| `PRNUX_EXTRA_OVERRIDES=...` | none | more Wine DLL overrides, as in `WINEDLLOVERRIDES` |
| `PP_DIR=DIR` | set by the installer | the Premiere folder in the prefix to start |
| `PRNUX_PRIORITY=0` *(env)* | 1 | do not run Premiere in its own systemd scope, ahead of other applications for CPU and disk |
| `PRNUX_PANEL_FIX=0` *(env)* | 1 | disable [black popup cleanup](docs/how-it-works.md#leftover-black-popups) on X11 and Xwayland |
| `PRNUX_FOCUS_GUARD=0` | 1 | allow Premiere to request focus again after switching to another app on X11 or Xwayland |
| `PRNUX_STRIP_FIX=0` | 1 | disable the Premiere 27 monitor seam correction in the X11 drop library (MIT-SHM) |
| `PRNUX_DROP_FIX=0` *(env)* | 1 | leave out the drop library (a dialog after a file drop may freeze, and the eyedroppers take black on Xwayland) |
| `PRNUX_MENU_FIX=0` | 1 | leave out the menu library (Wine can end Premiere when a menu changes while it is open, [details](docs/how-it-works.md#menus-that-change-while-they-are-open)) |
| `PRNUX_SCREEN_READ=0` *(env)* | 1 | leave Wine's reads of the screen as they are: on Xwayland every color that an eyedropper takes is then black |
| `PRNUX_AUDIO_CHECK=0` *(env)* | 1 | do not look for a sound server that answers |
| `PRNUX_PREMIERE_SETTINGS=0` *(env)* | 1 | leave Premiere's Debug Database and preferences alone |
| `PRNUX_SCR_DIALOG=1` *(env)* | 0 | keep the *System Compatibility Report* at start |
| `PRNUX_RESTART=1` *(env)* | 0 | stop a Premiere that runs in the prefix already, then start |
| `PRNUX_MASK_ROOT=DIR` *(env)* | none | keep copies of the Object Mask data of the projects in DIR ([details](docs/how-it-works.md#object-mask)) |
| `PRNUX_IMPORT_CONVERT=0` | 1 | *Import* lists only the files that Premiere imports itself, and makes no editing copies ([details](docs/media.md#files-that-premiere-does-not-import)) |
| `PRNUX_MEDIA_OUTPUT=DIR` | `~/.local/share/premierenux/editing-copies` | where *Import* puts its editing copies |
| `PRNUX_IMPORT_JOIN=0` | 1 | *Import Presets* takes one preset file at a time, as in Premiere ([details](docs/media.md#importing-many-presets-at-once)) |

What the launcher writes into Premiere's own settings, and why: [docs/how-it-works.md](docs/how-it-works.md#settings-the-launcher-writes-for-premiere).

## Media

The installer adds NukeAV 5.1.4 for direct H.264 and Opus MP4 import. Premiere reads these recordings
from their original paths. The optional [NVDEC reader](playback/README.md) accelerates compatible video
while NukeAV continues to handle the audio.

- Wine's drive `Z:` is the Linux root: Premiere's dialogs reach `/mnt/data/clips` as `Z:\mnt\data\clips`.
- A removable disk (a USB disk) also gets a drive letter of its own while it is mounted. The paths in a project stay
  valid as long as the disk is mounted at the same place.
- *File > Import* opens at 70% of the screen's width and 80% of its height, centered on Premiere, and keeps the size
  that you give it. A selection of many files (Ctrl+A, Shift+click, Ctrl+click, a frame drawn with the mouse) imports
  them together; Ctrl+A in a folder of 1000 files took 1.5 s, where it held Premiere for about 11 minutes.
- *Import* also lists 84 types that Premiere 2027 does not import, or does not open under Wine: WebM, FLV, OGV, AVI,
  WMV, FLAC, Opus, OGG, WMA, ASS, VTT, SVG, AVIF, JPEG XL, QOI and more. When you choose such files, a window with a
  progress bar shows while FFmpeg makes editing copies (H.264 MP4, WAV, PNG or SRT), and Premiere gets the copies.
  Copies are reused; a file that cannot be read is named in a message. This needs `ffmpeg`, `ffprobe` and `python3`.
- Some files do not import as they are: some AV1 MP4 files came in as sound only. `scripts/prepare_media.py` (needs
  FFmpeg) prints an importable path for each input, and makes a copy where one is needed (H.264 from AV1 or VP9, a WAV
  from FLAC or Opus, PNG from WebP or AVIF, SRT from ASS or VTT):

  ```bash
  python3 scripts/prepare_media.py "$HOME/Videos/Editing copies" /mnt/data/clip.mp4 /mnt/data/photo.webp
  ```

- A click on the timeline shows its frame sooner in a file with frequent key frames. The tool's H.264 copies have one
  every 15 frames, and `--seek` also makes such a copy of a recording whose key frames are far apart. In a test,
  decoding up to a clicked frame took 38 ms in place of 315 ms (median).

Sandboxes (Bubblewrap), automatic conversion on drop, and the details: [docs/media.md](docs/media.md).

## Speed and latency

On NVIDIA, the [optional NVDEC module](playback/README.md) reads compatible H.264 and HEVC MP4
clips at their original resolution, up to 4096 pixels wide for H.264 and 8192 for HEVC. It keeps recent frames for reverse playback
and scrubbing. Installing or rebuilding it leaves your footage and Premiere preferences untouched.

Under plain Wine, Premiere's interface thread was busy for nearly all of playback, a frame of a monitor could wait
50 ms or never show, and the sound clock moved in uneven steps. PremiereNux changes that:

| | Plain Wine 11.17 | PremiereNux |
|---|---|---|
| Interface thread, ms of work per second of playback (½ resolution) | 855 | 268 |
| The window's answer while scrubbing (95th percentile / longest) | 12 / 130 ms | 2 / 2 ms |
| A frame that a display thread draws by GDI reaches the screen (test program) | 15 of 30 frames, or 14–23 ms late | 30 of 30, after 1.3–1.5 ms |
| Frames that DXVK shows in a child window, of 30 (test program) | 20–25 | 30 |
| The sound clock that Premiere times its video by moves in steps of | 10 ms, 5 to 16 ms apart | about 1 ms |
| MME latency that Premiere's sound plays with (Premiere 2026 and 2027) | 30 ms | 20 ms |
| A thread that wakes up while every core is busy is late by (99th percentile, test program) | 1531 µs | 58 µs |

The parts that do it:

- `wine-speed/` replaces three files of the Wine runner for this: `gdiplus.dll` (faster drawing, and a thread that
  hands what was drawn to the screen every 1 ms with the launcher), and `winmm.dll` with `winepulse.so` (an even sound
  clock); the installer changes a fourth, `win32u.so`, to keep 64 fonts in place of 10 (`scripts/font_cache.py`). Five
  more files of `wine-speed/` do other work: `dxgi.dll` and `dcomp.dll` give Wine's own Direct3D what Mister Horse
  Product Manager draws through (DirectComposition), `winewayland.so` takes drops on Wine's Wayland driver and has the
  compositor draw the window frames, `winex11.so` gives Wine's X11 driver OpenGL window formats with alpha (BCC Title
  Studio's Composite view needs one), and `comdlg32.dll` opens *Import* large, takes a selection of many files at once,
  has buttons for your folders and a path box, opens where you chose a file the last time, makes editing copies of
  files that Premiere does not import, takes all your preset files at once in *Import Presets*, and shows the
  *Import Folder* button disabled when Premiere disables it ([wine-speed/README.md](wine-speed/README.md)).
- `vk-present/` is a Vulkan layer that has a present to a child window return once its frame is drawn.
- NTSync, a nice limit, thread hints and a systemd scope let the threads that a click or playback waits for run
  sooner.

How each part works, and how it was measured: [docs/performance.md](docs/performance.md).

### Measure playback

In Premiere, enable **Show Dropped Frame Indicator** in the Program Monitor. Play the same section
at **Full** resolution and hover over the indicator for the drop count. To record system activity
during the same test, run this from the repository root while Premiere is open.

```sh
python3 scripts/playback_report.py --seconds 30
```

The report goes to `~/premierenux-playback-report.txt`. Review it for personal paths before sharing.
If the problem persists, [file a playback report](https://github.com/BuggingDev/PremiereNux/issues/new?template=playback.yml).

## Troubleshooting

Start with `~/.local/share/premierenux/scripts/doctor.sh`. It prints what a bug report needs (installation, Wine, its
drives and locale, plug-ins and extensions, graphics, waiting and scheduling, sound server, fonts, the last run) and
changes nothing. Logs are in `~/.local/share/premierenux/logs/`. When the table below does not help,
[open an issue](https://github.com/BuggingDev/PremiereNux/issues/new/choose) with that output; for a security problem,
read [SECURITY.md](SECURITY.md) first.

| Problem | What to do |
|---|---|
| The Program monitor stays white or black | close Premiere and start it with *Use software rendering* (right-click the menu entry) |
| A box "No output device is available" at start | no sound server answered: start PipeWire with `pipewire-pulse`, or PulseAudio, and see `audio.log` |
| The sound breaks up | start with *Try 20 ms audio latency*, or 40 ms on a busy CPU |
| Premiere stops with `MissingFonts` on a Turkish desktop | install the `en_US.UTF-8` locale: the launcher then gives it to Premiere |
| A file with İ, ı, Ş, ş, Ğ or ğ in its path does not import or relink | rename the folder, or start with `PRNUX_LOCALE_FIX=0` (the `MissingFonts` stop may come back) |
| Premiere is gone a few seconds after the click, now and then, and the next start works | Wine's C library could use freed memory when two threads read a number and changed the locale at once; `./update.sh` puts the `ucrtbase.dll` of `wine-speed/` into the runner, unless you installed with `--stock-wine` ([details](docs/how-it-works.md#starts-that-end-after-a-few-seconds)) |
| Premiere is gone while a menu is open, and `err.log` ends with "user_check_not_lock: Assertion" | Wine ends a program that changes an open submenu; the menu library prevents it. `./update.sh` builds it with the system's C compiler, and `scripts/doctor.sh` tells whether it is there ([details](docs/how-it-works.md#menus-that-change-while-they-are-open)) |
| Premiere asks at start whether to disable an effect | that effect was at work when Premiere last stopped. *Keep enabled* leaves it on; closing the question disables it, and *Manage Video Effects...* in the *Effects* panel's menu enables it again |
| Premiere starts in the *Learning* workspace | *Window > Workspaces > Editing* gives the usual layout |
| Object Mask does nothing at first | the first hover loads its models, which takes up to a minute |
| "Premiere Pro already runs in this prefix" | close it, or start with `PRNUX_RESTART=1` |
| A plug-in is missing | link it with `--ext-location` (see [Starting Premiere](#starting-premiere)), or install it (*Install Premiere plug-in*) |
| An extension in *Window > Extensions* opens nothing | `extensions.log` in the run's log folder says why: one without a signature, or with changed files, opens after the next start, for which the launcher turns PlayerDebugMode on. `install_plugin.sh --list` shows each extension and plug-in and whether Premiere loads it |
| Sapphire's Preset Browser hands nothing back, and Premiere keeps waiting at "... is starting the Preset Browser..." | run `install.sh` again without `--stock-wine`: it changes `GetWindowTextA` in the runner's `user32.dll` (`scripts/window_text.py`), and `doctor.sh` says whether the runner has the change ([details](docs/how-it-works.md#sapphire-and-continuum)) |
| BCC Title Studio's Composite view stays white ("Unable to apply valid pixel format") | on Wine's X11 driver, the runner lacks the `winex11.so` of `wine-speed/`, which gives Wine's X11 driver OpenGL window formats with alpha: run `install.sh` without `--stock-wine` ([details](docs/how-it-works.md#sapphire-and-continuum)) |
| BCC Particle Illusion's window fills the memory | not solved yet ([details](docs/how-it-works.md#sapphire-and-continuum)). When memory runs out, the kernel ends `Particle Illusion.exe` and Premiere keeps running (`OOMPolicy=continue` on its scope); save the project before opening that window all the same |
| Parts of panels stay undrawn (Premiere 2024) | restore the window and maximize it again |
| A white menu bar (File, Edit, Clip, ...), or a white strip under the Program monitor | the launcher makes it dark at the next start (`menu.log` in the run's log folder); it is a Windows menu that Wine draws in the prefix's system colors |
| A blue or grey Windows title bar over Premiere | Wine's Wayland driver draws it (`display.log` says which driver ran): `install.sh` puts in the `winewayland.so` of `wine-speed/`, which has the compositor draw the frame, and `PRNUX_DISPLAY=x11` goes back to the X11 driver |
| Playback, J/L or scrubbing freezes | run `python3 scripts/playback_report.py` while it freezes, stop it with Ctrl+C, and add `~/premierenux-playback-report.txt` to the issue: it shows how long the window took to answer and how many frames the monitors showed, and what Premiere's threads, the disks, the RAM, the GPU's video decoder and its video memory were doing meanwhile |
| Dropped files do not arrive | `display.log` in the run's log folder names the display driver; Wine's Wayland driver takes drops only with the `winewayland.so` of `wine-speed/` (run `install.sh` without `--stock-wine`), and `PRNUX_DISPLAY=x11` goes back to the X11 one |
| Every color that an eyedropper takes is black (`#000000`) | the drop library reads the screen for it on Xwayland: `err.log` in the run's log folder says "a read of the screen got the X windows on it" after the first pick. Without that line, run `install.sh` again, which builds the library (it needs a C compiler), and check that `PRNUX_DROP_FIX` and `PRNUX_SCREEN_READ` are not 0. Windows of native Wayland programs stay black |
| Numbered images (`shot_0001.png`, `shot_0002.png`, ...) import as separate stills | in *File > Import*, select the first one and check *Image Sequence* under the file list: they come in as one clip |

Keep the `<project name> Masks` folder next to the `.prproj` file when you move a project that uses Object Mask.

## Known limitations

- **x86_64 only.** The installer stops on other processors.
- **One test machine.** The measurements in this guide and in `docs/` were made on one machine, an Intel Core
  i5-12400F with an NVIDIA GeForce RTX 4060 Ti: on CachyOS (based on Arch Linux) with KDE Plasma 6.8, and for the
  first version (October 2026) and the screenshots on Arch Linux under WSL, where the installer adds Mesa's dzn driver
  to reach the GPU through Direct3D 12. An early version of the installer also ran through on Ubuntu 24.04, Debian 13,
  Fedora 44 and openSUSE Tumbleweed, with an empty stand-in for the Premiere folder. A result from your machine,
  working or not, helps:
  [Result on my system](https://github.com/BuggingDev/PremiereNux/issues/new?template=system_report.yml).
- **GPU rendering checked only with CUDA on NVIDIA** (`--cuda`). On NVIDIA without `--cuda`, the launcher hides the
  CUDA bridge and Premiere renders in software. On AMD GPUs Premiere also renders in software; DXVK runs on Mesa's
  RADV driver and editing copies use VAAPI, but this path was not checked with Premiere yet. Premiere 2024 with the
  CUDA bridge was not checked again.
- **Premiere versions.** The installer and the launcher are made for Premiere Pro 2024 (24.4), 2026 and 2027. 2026
  and 2027 get all of the launcher's settings for Premiere, 2025 (25) the interface and monitor ones, and 2024 only the
  one that turns off the start-up report ([details](docs/how-it-works.md#settings-the-launcher-writes-for-premiere)).
  26.5.2 and 27.0.1 were checked as the top of this page says, and the first version was checked with 26.0, and with
  24.4.1 up to the Home screen and the New Project and Import workspace. With Premiere 2024, parts of the interface
  can stay undrawn after a resize or a selection change until the window is restored and maximized again, and some
  labels of Effect Controls overlap.
- **Adobe's Set-up.exe** (`--setup`) was not checked end to end, and Premiere may not start from it: the installer's
  plan reports Windows' `msxml3.dll` and `msxml3r.dll`, which Premiere's start needs, as not found
  ([details](#from-adobes-set-upexe)).
- **A plug-in not solved yet.** The program of BCC Particle Illusion grows by about 2 GB a second once its window is
  open ([details](docs/how-it-works.md#sapphire-and-continuum)).
- **No Creative Cloud app.** It is not installed, so Premiere is updated by installing it again: update it on Windows
  and run `./install.sh --force`. UXP's *Browse Plugins* and *Manage Plugins* need Creative Cloud, and the Learn panel
  needs the internet.
- **Wayland.** On a Wayland desktop Premiere runs through Xwayland; it has not been checked on Wine's own Wayland
  driver (`PRNUX_DISPLAY=wayland`). Its eyedroppers read the windows of native Wayland programs as black.
- **Media.** Some AV1 MP4 files import as sound only; `scripts/prepare_media.py` makes copies that import (see
  [Media](#media)).
- **Wine is not a sandbox.** Premiere, its plug-ins and its extensions run with your rights and reach all your files
  through drive `Z:` ([SECURITY.md](SECURITY.md)).

## Uninstalling

`scripts/uninstall.sh` (also in `~/.local/share/premierenux/scripts/`) shows what it will remove and asks once. It
removes the install folder `~/.local/share/premierenux`, the settings file `~/.config/premierenux/premierenux.conf`,
the menu entries, file manager actions, project and plug-in file types, desktop shortcut and the installer's
files in `/etc` (what they set lasts until the next boot or login). Files that you saved inside the prefix
(Documents, Desktop, ...) and the editing copies in the install folder are moved to `~/PremiereNux-user-files-<time>/`
first, with projects saved anywhere else on its drive C:; projects that use those copies then need them relinked. It
stops when After Effects lives in the same prefix: remove that first with NuxFX's `scripts/uninstall.sh`, or pass
`--with-after-effects`. The folders that Wine linked to your home folder stay
where they are, Premiere's preferences in your Documents folder (under `Adobe/Premiere Pro/`) among them. System
packages, your Windows files, winetricks' download cache (`~/.cache/winetricks`) and the prefixes of `--setup` are left
alone. File by file: [docs/system-changes.md](docs/system-changes.md#what-uninstallsh-removes-and-keeps).

## More documentation

- [docs/how-it-works.md](docs/how-it-works.md): every step of the installer, the settings the launcher writes for
  Premiere, the fixes it applies, X11 or Wayland, and drag and drop
- [docs/performance.md](docs/performance.md): the interface, frames on time, the sound clock and scheduling, with
  measurements
- [docs/media.md](docs/media.md): other disks, Bubblewrap sandboxes and editing copies
- [docs/development.md](docs/development.md): rebuilding the binary parts, the tests, the logs
- [docs/system-changes.md](docs/system-changes.md): what the installer and the launcher change, every download, and
  what `uninstall.sh` removes and keeps
- [wine-speed/README.md](wine-speed/README.md) and [winrt-json/README.md](winrt-json/README.md): the prebuilt files,
  their patches and source, and how to check them
- [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md), [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md),
  [CHANGELOG.md](CHANGELOG.md)
- [media-view/README.md](media-view/README.md): automatic conversion on drop for sandboxed launchers

## Credits and license

[MattKC](https://forum.mattkc.com/viewtopic.php?t=337) and the forum thread's authors found the base recipe.
[NuxFX](https://github.com/BuggingDev/NuxFX) provides the GPU stack and the pinned downloads; this installer is derived
from its `install.sh` and `common.sh`. Wine, Wine-TkG (Kron4ek's builds), Mesa, DXVK, vkd3d-proton, nvidia-libs and
winetricks are by their authors, see [NOTICE](NOTICE).

PremiereNux is free software under the GNU General Public License, version 3 or later ([LICENSE](LICENSE)). The JSON
shim in `winrt-json/` is under the LGPL 2.1 or later because it derives from Wine, and so are the drop library in
`x11-drop/` (which Wine loads, and which follows Wine's internal layout), the present layer in `vk-present/`, and the
Wine files and patches of `wine-speed/` ([LGPL text](winrt-json/LICENSE-LGPL-2.1.txt)). No software of Adobe or
Microsoft is part of this repository: the installer copies Premiere and the Windows parts that it needs from your own
installation, and winetricks downloads the Visual C++ runtime, `d3dcompiler_47` and the core fonts
([NOTICE](NOTICE)).

Adobe and Premiere Pro are trademarks of Adobe. PremiereNux is not affiliated with Adobe.
