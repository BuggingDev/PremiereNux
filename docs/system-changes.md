<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# What PremiereNux does to your system

Everything on this page was checked against `install.sh`, `scripts/uninstall.sh` and the launcher of this repository.
`./install.sh --dry-run` prints the plan for your machine and changes nothing, and each run of the installer keeps a
full log in `~/.local/share/premierenux/logs/install_<time>.log`.

- [In short](#in-short)
- [What runs with sudo](#what-runs-with-sudo)
- [Files in your home folder](#files-in-your-home-folder)
- [What a start of Premiere changes](#what-a-start-of-premiere-changes)
- [Network use](#network-use)
- [Compiled files in the repository](#compiled-files-in-the-repository)
- [What uninstall.sh removes and keeps](#what-uninstallsh-removes-and-keeps)

## In short

- The installer runs as your user and refuses to run as root. It uses `sudo` for system packages and for three small
  files in `/etc`, each only when it is needed. `--no-packages` leaves all of them out: then nothing runs with `sudo`.
- Everything else goes into your home folder: the install folder `~/.local/share/premierenux` (about 15 GB with
  Premiere), a settings file, menu entries, six file types, file manager actions and a desktop shortcut.
- It downloads pinned releases, each checked by SHA-256 before it is used, and winetricks downloads the Visual C++
  runtime, `d3dcompiler_47` and the core fonts. The installer only reads your Windows files.
- The launcher and the helper scripts open no network connections, send nothing anywhere and look for no updates.
  Premiere and Adobe's own components connect to Adobe as they do on Windows; PremiereNux neither adds nor blocks that.
- The only compiled files in the repository are ten patched Wine files and the JSON shim. `install.sh` pins their
  SHA-256, and `tools/verify-binaries.sh` builds them again from source and compares the bytes.
- `scripts/uninstall.sh` removes all of it except system packages, your Windows files, winetricks' download cache and
  the prefixes of `--setup`, and moves the files that you saved inside the prefix, and the editing copies in the
  install folder, out first. Premiere's preferences, which Wine keeps in your own Documents folder, stay.

## Fast updates

`./update.sh` takes the plug-in installation lock, checks the scripts and builds the native helpers
in a temporary directory. It replaces changed files under `scripts/`, the native helpers under `lib/`
and the Vulkan manifest under `share/vulkan/implicit_layer.d/`. For an existing managed NVIDIA
decoder, it also replaces `prnux-video.dll` in the prefix and its checksum in `premierenux-playback/`.
The updater replaces the bundled runner’s GDI+ library only when it matches the previous
PremiereNux build and the replacement matches the installer checksum. It skips external runners,
symbolic links, stock Wine and custom builds. The scripts-only option skips all binaries.
It keeps temporary hard links to the previous files during replacement. Build failures leave the
installation intact. On a write error it restores previous files and removes newly installed files.

The launcher uses a private link under `/tmp/premierenux-loader.*` when X11 helper paths contain
spaces or colons. It removes the link and its directory on exit.

## What runs with sudo

| What | When | After `uninstall.sh` |
|---|---|---|
| System packages: the libraries Wine needs, the Vulkan loader, `python3`, `gcc`, the development headers of libxcb, json-c, libpulse and zlib, `git`, `curl`, `tar`, `gzip`, `xz`, `zstd`, `cabextract`, `rsync`, `fontconfig`, `pactl` and a few base tools; on hosts with `/dev/dxg`, the libraries that the Mesa packages need | when one of them is missing. The installer shows the command and asks "Run this with sudo?" | stay installed |
| Font packages of your distribution | when `fc-list` lists 100 fonts or fewer (Premiere stops without fonts). Asked the same way | stay installed |
| `/etc/sysctl.d/99-premierenux.conf` with `vm.max_map_count=1048576`, also set at once (`sysctl -w`) | when the current value is lower | the file goes; the value stays until the next boot |
| `/etc/modules-load.d/premierenux-ntsync.conf` with `ntsync`, also loaded at once (`modprobe ntsync`) | when the kernel has the `ntsync` module and it is not loaded, or not set to load at boot | the file goes; the module stays loaded until the next boot |
| `/etc/security/limits.d/99-premierenux.conf` with `<your user> - nice -11` | when your user may not lower nice values (hard `RLIMIT_NICE` of 20 or less), `/etc/security/limits.d` exists and the file is not there | the file goes; the limit stays until the next login |

The package managers run without questions of their own: `apt-get install -y` (after `apt-get update`),
`dnf install -y`, `pacman -S --needed --noconfirm` or `zypper --non-interactive install`. On a distribution that the
installer does not know, it prints what to install and installs nothing. The three files in `/etc` are listed in the
plan that the installer shows before it asks "Start the installation?", and get no question of their own; `sudo` asks
for your password as usual. `--yes` answers every question with its default, which is yes.

Why each one is needed: [docs/how-it-works.md](how-it-works.md) and [docs/performance.md](performance.md).

## Files in your home folder

| Path | What |
|---|---|
| `~/.local/share/premierenux/` | the install folder (`--home DIR` puts it elsewhere), below |
| `~/.config/premierenux/premierenux.conf` | the settings file: where the parts are (`PRNUX_HOME`, `WINE_BIN_DIR`, `WINEPREFIX`, `PP_DIR`, `DZN_PREFIX`, `PRNUX_GL_PREFIX`), `PRNUX_DISABLE_CUDA=1` without `--cuda`, and the settings that you add |
| `wineprefix/drive_c/windows/Fonts/tahoma.ttf` and `tahomabd.ttf` | At launch, add copies of the pinned Wine fonts with smoothing enabled at 9–16 ppem. Existing fonts are kept. `PRNUX_UI_TEXT=0` removes only copies matching the generated hashes. |
| `~/.local/share/applications/premierenux.desktop` | the menu entry, with its right-click actions; it opens `.prproj` files |
| `~/.local/share/applications/premierenux-plugin.desktop` | *Install in Premiere* in Open With and the applications menu |
| `~/.local/share/mime/packages/premierenux.xml` and `premierenux-plugins.xml` | The first registers `.prproj`. The second registers `.zxp`, `.ccx`, `.aex`, `.prm` and `.vst3`. The installer refreshes the MIME and desktop databases when the update tools are installed. |
| `~/.local/share/file-manager/scripts/premierenux-install` | A command that takes the selected file as a single argument |
| `<desktop folder>/premierenux.desktop` | a copy of the menu entry (creates the desktop directory under your home if missing), executable, and marked as trusted with `gio` (`metadata::trusted`, `metadata::xfce-exe-checksum`) for GNOME's desktop icons and Xfce. `--no-desktop-icon` leaves it out |
| `~/.local/share/premierenux-setup/pfx.*` | only with `--setup`: the Wine prefixes in which Adobe's `Set-up.exe` ran. `media.*` beside them is an unpacked ZIP, deleted at the end |
| `~/.local/share/premierenux/.setup-media` | only with `--setup`: path, size and time of the media that was installed |
| `~/.cache/winetricks/` | winetricks' download cache |

The [file manager actions](how-it-works.md#right-click-install-in-file-managers) depend on which programs the
installer finds. A conflicting file or symbolic link at the target path is left alone. Files in the Scripts and
Send To menus use the translated action name.

| File manager | Files under the default data or configuration directory |
|---|---|
| Dolphin, Konqueror, Krusader | `~/.local/share/kio/servicemenus/premierenux-install.desktop` and a copy in `~/.local/share/kservices5/ServiceMenus/` for older KDE releases |
| GNOME Files | `~/.local/share/nautilus-python/extensions/premierenux_install.py` and, without nautilus-python, a script in `~/.local/share/nautilus/scripts/` |
| Nemo | `~/.local/share/nemo/actions/premierenux-install.nemo_action` |
| PCManFM, PCManFM-Qt, Caja with caja-actions | `~/.local/share/file-manager/actions/premierenux-install.desktop` |
| Caja without caja-actions, Xfe, ROX-Filer | A script in `~/.config/caja/scripts/`, `~/.config/xfe/scripts/` or `~/.config/rox.sourceforge.net/SendTo/`, respectively |
| Thunar | A single action in `~/.config/Thunar/uca.xml`. If this file is missing, the installer starts from the system actions when available. |
| elementary Files | `~/.local/share/contractor/premierenux-install.contract` |
| Deepin File Manager | `~/.local/share/deepin/dde-file-manager/context-menus/premierenux-install.conf` |
| COSMIC Files | One action between comment lines in `~/.config/cosmic/com.system76.CosmicFiles/v1/context_actions` |
| nnn | `~/.config/nnn/plugins/premierenux-install` |
| ranger | `~/.config/ranger/plugins/premierenux_install.py` |
| Yazi | `~/.config/yazi/plugins/premierenux-install.yazi/main.lua` |

The install folder contains the following files.

| Folder | What |
|---|---|
| `runner/` | the Wine runner, with the files of `wine-speed/` in place of ten of its own, a larger font cache in `win32u.so` and 8 bytes of `user32.dll` changed by `scripts/window_text.py` (not with `--stock-wine`) |
| `backups/runner-stock/` | the runner's own files that `wine-speed/` replaced; `--stock-wine` puts them back |
| `wineprefix/` | the Wine prefix: Premiere, Adobe Desktop Common, the WebView2 runtime, Adobe's fonts, the Object Mask models and `msxml3`, copied from your Windows files; DXVK, vkd3d-proton, the JSON shim, what winetricks installed, and nvidia-libs with `--cuda` |
| `downloads/` | the downloaded archives; a second run uses them again when their SHA-256 is still right |
| `logs/` | the installer's logs, and a folder for each start of Premiere |
| `scripts/` | copies of `scripts/` of the repository: the launcher, `doctor.sh`, `uninstall.sh`, the plug-in installer |
| `bin/winetricks` | the pinned winetricks script |
| `lib/`, `share/vulkan/` | locally built X11 drop library, popup helper and Vulkan present layer |
| `dzn/`, `mesa-gl/` | only on hosts with `/dev/dxg` (WSL): Mesa's Vulkan driver on Direct3D 12 and its OpenGL driver |
| `plugin-backups/` | what the plug-in installer replaced or removed, and the previous prefix after an EXE or MSI installer |
| `cache/` | the launcher's record of the extensions' signature checks, so that a start reads a signed extension again only after it changed; `cache/images/`: page-aligned copies of parts of Adobe's programs, about 1.6 GB with Premiere 27.0.1 (at most 4 GB, and never less than 8 GB left free on the disk), which the launcher makes after Premiere's end and removes when the program changed (`PRNUX_IMAGE_CACHE=0` leaves them out; the folder can be deleted at any time) |
| `joined-presets/` | the preset files that *Import Presets* makes of several chosen ones, for Premiere to import (`scripts/join_presets.py`); each is removed a day later |
| `editing-copies/` | the copies that the Import dialog makes of files Premiere cannot import (when `PRNUX_MEDIA_OUTPUT` names no other folder); as projects link to these files, `uninstall.sh` moves them to `~/PremiereNux-user-files-<time>/` before it removes the install folder, and projects that use them then need them relinked |

The installer also deletes menu entries that Wine's menu builder once made for a `--setup` prefix
(`~/.local/share/applications/wine-*.desktop` and `wine/**/*.desktop` that name `~/.local/share/premierenux-setup/`);
the entries of other Wine programs stay. `--setup` runs Adobe's `Set-up.exe` with your system's Wine, in a new prefix,
with Wine's menu builder turned off.

Your Windows installation is only read: `rsync` and `cp` copy from it. `--ext-location` links folders of a Windows
disk into the prefix in place of copying them, so Premiere and those plug-ins can write into them.

**Wine's links to your home folder.** When Wine creates a prefix, it makes the Windows user's Documents, Desktop,
Downloads, Music, Pictures, Videos and Templates folders links to the matching folders of your home folder, where
these exist (Wine's own behaviour, `dlls/shell32/shellpath.c`). Premiere keeps its preferences in
`Documents\Adobe\Premiere Pro\<version>`, so they end up in your own Documents folder, under `Adobe/Premiere Pro/`, and
the launcher writes its settings for Premiere there. Projects that you save to these folders are in your home folder
too.

## What a start of Premiere changes

The launcher writes into the install folder and the prefix only, and into Premiere's preference files, which the
prefix's link puts in your Documents folder (above): Premiere's settings for Wine (in the prefix's registry and those
preference files), the dark menu colors, `PlayerDebugMode` when an extension needs it, an entry in Adobe's list of UXP
plug-ins for a plug-in that it leaves out, and the logs of the run in `logs/premiere_<time>/`. While Premiere runs it
also:

- starts Premiere in a systemd scope of its own (`systemd-run --user --scope` with `CPUWeight=1000`,
  `IOWeight=1000`, `MemorySwapMax=2G`, `ManagedOOMPreference=avoid`, `OOMPolicy=continue`), which ends with Premiere. `PRNUX_PRIORITY=0`
  leaves it out;
- gives Premiere's interface, playback, display and audio threads a shorter time slice, a lower nice value as far as
  your limit allows and a minimum utilization (`PRNUX_THREAD_HINTS=0` leaves it out);
- sets a timer slack of 1 ns for itself and what it starts, and holds a request on `/dev/cpu_dma_latency` that keeps
  the CPU out of deep idle states, when your user may write that file (by default only root may; `cpu.log` says
  which);
- loads the drop library into Wine with `LD_PRELOAD` and turns the present layer on for Premiere's processes only
  (`XDG_DATA_DIRS` and `PREMIERENUX_PRESENT=1` in their environment; nothing is registered system-wide);
- moves popups that Wine leaves behind as black boxes behind Premiere's main window.

Nothing of it outlasts Premiere except the files above. The settings that turn each part off are in the README's
[Settings](../GUIDE.md#settings) table.

## Network use

PremiereNux has no telemetry: no script sends anything anywhere, collects usage data or checks for updates. The
launcher, `doctor.sh`, the plug-in installer and the other helpers open no network connections of their own; they talk
to local services only: your X display, the sound server (through `pactl`), systemd, and Unix sockets between
themselves. `doctor.sh` and `playback_report.py` print or write a report on your machine, and sharing it is up to you.
EXE and MSI plug-in installers run in a Bubblewrap sandbox without network access.

What the installer downloads:

| When | From | What | Checked by |
|---|---|---|---|
| each new install | `github.com/Kron4ek/Wine-Builds/releases/download/11.17/wine-11.17-staging-tkg-amd64-wow64.tar.xz` | the Wine runner | SHA-256 in `install.sh` |
| each new install | `github.com/doitsujin/dxvk/releases/download/v3.0.1/dxvk-3.0.1.tar.gz` | DXVK | SHA-256 in `install.sh` |
| each new install | `github.com/HansKristian-Work/vkd3d-proton/releases/download/v3.0.1/vkd3d-proton-3.0.1.tar.zst` | vkd3d-proton | SHA-256 in `install.sh` |
| each new install | `raw.githubusercontent.com/Winetricks/winetricks/20250102/src/winetricks` | winetricks | SHA-256 in `install.sh` |
| winetricks `vcrun2022` | `aka.ms/vs/17/release/vc_redist.x86.exe` and `vc_redist.x64.exe` (Microsoft) | the Visual C++ runtime | winetricks' SHA-256, see below |
| winetricks `d3dcompiler_47` | `raw.githubusercontent.com/mozilla/fxc2/master/dll/d3dcompiler_47.dll` and `d3dcompiler_47_32.dll` | Microsoft's shader compiler | winetricks' SHA-256 |
| winetricks `corefonts` | `github.com/pushcx/corefonts/raw/master/`: `andale32.exe`, `arial32.exe`, `arialb32.exe`, `comic32.exe`, `courie32.exe`, `georgi32.exe`, `impact32.exe`, `times32.exe`, `trebuc32.exe`, `verdan32.exe`, `webdin32.exe` | Microsoft's core fonts | winetricks' SHA-256 |
| `--cuda`, when `libcuda` is there | `github.com/SveSop/nvidia-libs/releases/download/v1.0.2/nvidia-libs-v1.0.2.tar.xz` | the CUDA bridge | SHA-256 in `install.sh` |
| hosts with `/dev/dxg`, unless `--no-dzn` | `github.com/BuggingDev/NuxFX/releases/download/mesa-25.2.8-sc92933ff/`: `nuxfx-mesa-dzn-25.2.8-sc92933ff732a-x86_64.tar.zst` and `nuxfx-mesa-gl-25.2.8-sc92933ff732a-x86_64.tar.zst` | Mesa's dzn and OpenGL drivers | SHA-256 in `install.sh`; the archive may hold no absolute paths, no `..` and no special files |
| `--build-wine-speed`, `tools/verify-binaries.sh` | `dl.winehq.org/wine/source/11.x/wine-11.17.tar.xz` | Wine's source | SHA-256 in `wine-speed/build.sh` |
| missing packages | your distribution's mirrors | system packages | your package manager |

All of them go over HTTPS. A file with another SHA-256 is deleted and the installer stops; nothing from it is used.
A second run skips the parts that are installed and uses the archives in `downloads/` again.

**winetricks.** It checks each file against the SHA-256 in its own script, keeps the downloads in
`~/.cache/winetricks/`, and when a download fails, tries the same file once more from the Internet Archive
(`web.archive.org`). The installer turns off winetricks' check for a newer version of itself
(`WINETRICKS_LATEST_VERSION_CHECK=disabled`). The Visual C++ runtime is a moving target: Microsoft replaces the files
behind these `aka.ms` addresses with each update, and the SHA-256 values in winetricks 20250102 are those of the
version of its release (winetricks 20260125 has other values for the same addresses). On a mismatch, in the
unattended mode that the installer uses (`-q`), winetricks prints `SHA256 mismatch!` into the install log and goes on
with the file that Microsoft served.

**Wine.** The installer and the launcher start the runner with `mscoree` and `mshtml` turned off, so it never offers
to download Wine Mono or Wine Gecko.

**`--setup`.** Your system's Wine makes the setup prefix and may offer Wine Mono and Wine Gecko there, as for any new
prefix, and Adobe's `Set-up.exe` does its own network traffic, as it does on Windows.

## Compiled files in the repository

| File | Built by | From | Pinned as |
|---|---|---|---|
| `wine-speed/gdiplus.dll` | `wine-speed/build.sh` | Wine 11.17 with `staging/` and the `gdiplus-*.patch` files | `GDIPLUS_SHA` |
| `wine-speed/winmm.dll` | `wine-speed/build.sh` | Wine 11.17 with `staging/` and `winmm-clock.patch` | `WINMM_SHA` |
| `wine-speed/comdlg32.dll` | `wine-speed/build.sh` | Wine 11.17 with `staging/`, `comdlg32-state.patch` and `comdlg32-import.patch` | `COMDLG32_SHA` |
| `wine-speed/winepulse.so` | `wine-speed/build.sh` | Wine 11.17 with `staging/` and `winepulse-clock.patch` | `WINEPULSE_SHA` |
| `wine-speed/winewayland.so` | `wine-speed/build.sh` | Wine 11.17 with `winewayland-dnd.patch` and `winewayland-frame.patch` | `WINEWAYLAND_SHA` |
| `wine-speed/winex11.so` | `wine-speed/build.sh` | Wine 11.17 with `staging/`, `winex11-alpha.patch`, `winex11-splash.patch` and `winex11-focus.patch` | `WINEX11_SHA` |
| `wine-speed/dxgi.dll` | `wine-speed/build.sh` | Wine 11.17 with `dxgi-composition.patch` | `DXGI_SHA` |
| `wine-speed/dcomp.dll` | `wine-speed/build.sh` | Wine 11.17 with `dxgi-composition.patch` | `DCOMP_SHA` |
| `wine-speed/mlang.dll` | `wine-speed/build.sh` | Wine 11.17 with `mlang-font.patch` | `MLANG_SHA` |
| `wine-speed/ucrtbase.dll` | `wine-speed/build.sh` | Wine 11.17 with `ucrtbase-locale.patch` and `ucrtbase-strlen.patch` | `UCRTBASE_SHA` |
| `winrt-json/premierenux_json.dll` | `winrt-json/build.sh` | `winrt-json/premierenux_json.c` | `SHIM_SHA` |

`install.sh` uses a shipped file only when its SHA-256 is the pinned one; otherwise the runner keeps its own file, or
the shim is built from source with MinGW-w64. `--build-wine-speed` and `--build-shim` build them on your machine in
any case, and `--stock-wine` leaves the runner as it came. The installer builds the drop library (`x11-drop/`), popup helper
(`x11-panels/`), frame library (`frame-buffers/`), image library (`image-maps/`), menu library (`menu-fix/`),
OpenCL platform shim (`opencl/`) and present layer (`vk-present/`) with your C compiler.

`tools/verify-binaries.sh` checks the shipped files:

```sh
tools/verify-binaries.sh --no-build   # the pins of install.sh, and no other binary file in git (no compiler needed)
tools/verify-binaries.sh              # also builds the files again from source and compares them byte for byte
```

A rebuild gives the same bytes only with the same compilers. The shipped `wine-speed/` files came out byte for byte
the same from a rebuild with GCC 16.2.1, clang and LLD 23.1.7, binutils 2.47, glibc 2.44 and wayland-scanner 1.26.0
(the `.comment` section of the two `.so` files names the GCC). The shim's strings name GCC 16.2.0 and 15.2.0, and its
header the linker version 2.47 (GNU ld); the script builds it again with the shim's own time stamp when the MinGW-w64
cross compiler is installed. The script prints the versions that it finds, and what to make of a difference. How to
build the files and change the pins: [docs/development.md](development.md#building-the-binary-parts).

## What uninstall.sh removes and keeps

`~/.local/share/premierenux/scripts/uninstall.sh` (or `scripts/uninstall.sh` in the repository) lists what it will
remove and asks once (`--yes` skips the question).

It removes:

- the install folder. It refuses an empty path, `/` and your home folder, and a folder that has none of `runner/`,
  `wineprefix/` and `scripts/launch_premiere.sh`;
- the settings file, and its folder when nothing else is in it;
- the menu entries, file manager actions and desktop shortcut for this installation
- the file types of `.prproj`, `.zxp`, `.ccx`, `.aex`, `.prm` and `.vst3` files
- the three files in `/etc`, with `sudo` (or the desktop's password window without a terminal); the limit for memory
  mappings stays while NuxFX is installed, which needs it too. What they set stays until the next boot or login.

It stops before removing anything while an editor runs, or when After Effects is installed in the same prefix
(`--with-after-effects` removes that too).

First it stops the runner's wineserver, and moves what the Windows users of the prefix (not `Public`) saved in their
own Documents, Desktop, Videos, Music, Pictures and Downloads folders, and the editing copies in `editing-copies/` of
the install folder, and `.prproj`, `.aep` and `.aepx` files elsewhere on its drive C:, to `~/PremiereNux-user-files-<time>/`.

It keeps:

- system packages, and your Windows files;
- what Wine's links pointed to: the folders of your home folder that Documents, Desktop and the others of the prefix
  were links to (with Premiere's preferences under `Documents/Adobe/Premiere Pro/`), and the disks of the drive letters.
  Deleting the prefix removes the links, never their targets (`tests/uninstall.sh` checks it);
- `~/.cache/winetricks/` and `~/.local/share/premierenux-setup/` (it names the latter with its size);
- editing copies made with `prepare_media.py`, `~/premierenux-playback-report.txt`, and your clone of the repository.
