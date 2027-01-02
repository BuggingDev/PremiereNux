# How PremiereNux works

What the installer puts in place, what the launcher does at each start of Premiere, and why. Back to the [README](../README.md).

- [What the installer does](#what-the-installer-does)
- [Settings the launcher writes for Premiere](#settings-the-launcher-writes-for-premiere)
- [The tr_TR locale](#the-tr_tr-locale)
- [Leftover black popups](#leftover-black-popups)
- [X11 or Wayland](#x11-or-wayland)
- [Drag and drop](#drag-and-drop)
- [Plug-ins and extensions](#plug-ins-and-extensions)
- [Menu entries and project files](#menu-entries-and-project-files)
- [The sound server](#the-sound-server)
- [CUDA](#cuda)
- [Object Mask](#object-mask)
- [Eyedroppers and Windows' dialogs](#eyedroppers-and-windows-dialogs)
- [More notes](#more-notes)

## What the installer does

| Step | Why |
|---|---|
| Wine TkG staging 11.17, DXVK 3.0.1, vkd3d-proton 3.0.1 (nvidia-libs 1.0.2 only with `--cuda`) | the NuxFX stack (it was tested with Wine 11.12; 11.17 is needed for Premiere Pro 2026: Wine 11.12's gdiplus replaces the family name of a private font by its full name, so 2026 stops with "FontFamilyNotFound Font: Adobe Clean"); every download is pinned by SHA-256 |
| `wine-speed/`: Wine's `gdiplus.dll` with three speed patches, Wine keeping 64 unused fonts in place of 10 (`win32u.so`), and Wine's `winmm.dll` and `winepulse.so` with an even sound clock; that `gdiplus.dll` also hands what was drawn to the screen every 2 ms; Wine's Wayland driver (`winewayland.so`) with drag and drop; Wine's X11 driver (`winex11.so`) with OpenGL window formats with alpha; Wine's `dxgi.dll` and `dcomp.dll` with composition swapchains and DirectComposition; Wine's `comdlg32.dll`, whose file dialog draws the controls that a program adds anew when the program enables or disables them; Wine's `user32.dll` with one instruction changed by `scripts/window_text.py` | Premiere draws its interface through gdiplus on the thread that also takes the input: with these that thread works two thirds less during playback and three quarters less while scrubbing or zooming, the window answers sooner, text is measured and drawn 4 to 10 times faster, and images 2 to 20 times. The clock of the sound that Premiere plays (MME) moves on in steps of 1 ms in place of 10 ms steps that came 5 to 16 ms apart, its buffers go to the sound server at once and come back as soon as they have played, so Premiere's sound needs 20 ms of latency in place of 30, and Wine's sound threads get the priority they ask for. A frame that a display thread draws reaches the screen about 1.5 ms later, where it could wait 50 ms or never show (see [Speed and latency](performance.md)). Wine 11.17's Wayland driver takes no drops; the one of `wine-speed/` does (see [Drag and drop](#drag-and-drop)). The *Import Folder* button of Premiere's *Import* dialog went on looking enabled while Premiere had disabled it (see [Eyedroppers and Windows' dialogs](#eyedroppers-and-windows-dialogs)). Sapphire's Preset Browser hands its choice back to Premiere (see [Sapphire and Continuum](#sapphire-and-continuum)). BCC Title Studio's Composite view finds the OpenGL format that it asks for (same section). Mister Horse Product Manager draws its window (see [Companion apps](#companion-apps)). Only files known by SHA-256 change, the runner's own stay in `backups/runner-stock`, and `--stock-wine` puts them back |
| The `ntsync` module, loaded now and at each boot (`/etc/modules-load.d/premierenux-ntsync.conf`), when the kernel has it and does not load it | Wine waits on events, mutexes and semaphores in the kernel through `/dev/ntsync`; without it each wait is a round trip to the wineserver (see [Waiting and scheduling](performance.md#waiting-and-scheduling)) |
| A nice limit of -11 for the user (`/etc/security/limits.d/99-premierenux.conf`, from the next login), when the user may set no nice value below 0 | Wine gives a thread the nice value of its Windows priority only when it may lower nice values: then Premiere's playback and audio threads come before its background work (see [Waiting and scheduling](performance.md#waiting-and-scheduling)) |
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
| `python3` | the launcher's settings for Premiere 2026 and 2027, when something changed since the last start (see [below](#settings-the-launcher-writes-for-premiere)) |
| `x11-drop/premierenux_drop.so`, built with the system's C compiler (`gcc`) | without it a dialog that Premiere opens for dropped files takes no input, and Premiere stops responding, and a file list with LF line ends arrives as one empty path (see [Drag and drop](#drag-and-drop)); on Xwayland every color that Premiere's eyedroppers take is black (see [Eyedroppers and Windows' dialogs](#eyedroppers-and-windows-dialogs)) |
| `frame-buffers/premierenux_frames.so`, built with the system's C compiler, loaded when the CUDA bridge is installed | 4K frames took too long from the GPU to the monitor (see [Large frames on their way to the monitor](performance.md#large-frames-on-their-way-to-the-monitor)) |
| `image-maps/premierenux_images.so` and `premierenux-images`, built with the system's C compiler | Wine copied most of Adobe's programs into memory at each start, because Linux cannot map their sections (see [Memory for Premiere's programs](performance.md#memory-for-premieres-programs)) |
| `menu-fix/premierenux_menus.so`, built with the system's C compiler | Wine ends a program that deletes a menu item whose submenu is open (see [Menus that change while they are open](#menus-that-change-while-they-are-open)) |
| `vk-present/premierenux_present.so`, built with the system's C compiler | a window that DXVK or vkd3d-proton shows inside another one (a child window, as Premiere's monitors are on the DirectX display path) showed some frames late or never; the layer has the present return once the frame is there (see [Frames on time](performance.md#frames-on-time)) |
| Menu entry with the `.prproj` type (`~/.local/share/mime/packages/premierenux.xml`), and a copy of it on the desktop (`--no-desktop-icon` leaves it out); Wine menu entries that name the setup prefix are removed | a double-clicked project opens through the launcher, not in the setup prefix. The desktop copy is executable, as KDE and most file managers want before they start a desktop file from there; for GNOME's desktop icons and Xfce it is also marked as trusted (with `gio`) |

## Settings the launcher writes for Premiere

PremiereNux reads `ProductVersion` from `AMT/application.xml`. Some Premiere 26.5.2
installations only provide the base specifier `premierepro-26.0` there. In that case
the installer, launcher and doctor read the product version from the executable's
Windows resources. The base specifier is the last fallback. This lets extension
checks use 26.5.2 while the launcher prepares the correct `26.0` profile. The launcher
reuses the extension check's result and reads only the resource section of `PlugPlug.dll`
to identify CEP.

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

## The tr_TR locale

On a Turkish desktop, Premiere 26.5.2 reached the welcome screen after a restart with `en_US.UTF-8` following a
`MissingFonts` startup failure. The launcher applies this workaround for `tr_TR` when the English locale is installed.
It affects only the Wine session. Wine takes the Windows locale and the ANSI code page from `LC_CTYPE`, so in that
session Windows programs have code page 1252, which has no İ, ı, Ş, ş, Ğ or ğ: a program that opens a file by its ANSI
name cannot reach a path with one of these letters, while Unicode names reach every path (checked with Wine 11.17 on a
folder named `!YENİ KLİPLER`; under `tr_TR` the ANSI names open as well). If Premiere fails to import or relink only
files whose path has such a letter, rename the folder, or start with `PRNUX_LOCALE_FIX=0` (also a line in
`~/.config/premierenux/premierenux.conf`): it keeps the desktop's locale, and may bring the `MissingFonts` stop back.
`doctor.sh` says which locale Premiere gets.

## Leftover black popups

Wine can leave an empty menu or notification on top of the editor, blocking clicks.
On X11 and Xwayland, `premierenux-panels` watches window events while Premiere runs.
It checks only `OS_PopupWindow` and `Uploading File...` windows belonging to the launched
Premiere process. After three black samples at least 180 ms apart, it moves the popup
behind the focused editor. A lit interior pixel or another window covering the popup
stops the move. It never closes a window.

The installer builds the helper from `x11-panels/` with libxcb. `PRNUX_PANEL_FIX=0`
leaves it out. Native Wine Wayland sessions do not run it.

## X11 or Wayland

Wine has two display drivers. The launcher uses the X11 one, which runs on Xwayland under a Wayland desktop (KDE
Plasma, GNOME, Sway, Hyprland, ...): it is the one that Premiere was checked with, and the drop library, the present
layer, the popup helper and the conversion on drop work with it alone. `PRNUX_DISPLAY=wayland` in the settings file
takes Wine's Wayland driver instead, with no Xwayland in between, and `auto` (the default) takes it when there is no X
server at all. The launcher writes the driver it took to `display.log` in the run's log folder, and `doctor.sh` shows it.

With the Wayland driver, Wine needs `libwayland-client.so.0`, `libwayland-egl.so.1`, `libxkbcommon.so.0` and
`libxkbregistry.so.0` (the installer adds the packages that are missing). Programs that Premiere starts still see
`DISPLAY`. Premiere itself has not been checked on the Wayland driver yet; its drag and drop has, with test programs (see
below). `PRNUX_DISPLAY=x11` goes back.

Wine 11.17's Wayland driver asks the compositor for no window frame and draws every title bar itself, in the classic
Windows look (a blue or grey bar with Wine's own buttons). The `winewayland.so` of `wine-speed/`
(`winewayland-frame.patch`) asks for the compositor's frame (`xdg-decoration`), as an X11 window manager gives it, and
leaves out Wine's caption and borders: KWin draws its own title bar, and Hyprland, Sway and other tiling compositors
draw what they draw for other windows. Tool windows and layered ones keep Wine's frame, as with the X11 driver, and so
does every window under a compositor without `xdg-decoration` (GNOME's Mutter). Checked with test windows in a KWin 6.8
session of its own: the window's surface holds its client area alone, KWin draws its title bar above it, and a
maximized window fills the screen below that bar.

## Drag and drop

Every desktop's file managers drop files as a list of `file://` addresses (`text/uri-list`): on X11 through XDND, which
Wine takes in its versions 3 to 5, and on Wayland through the compositor's data device. Under a Wayland desktop with
Wine's X11 driver, the compositor passes the drops of Wayland programs on to Xwayland as XDND (checked with KWin).

**On Wine's X11 driver** Wine calls Premiere's drop handler while it is still handling the drop message, and until the
handler returns, that thread reads no X events. A dialog that Premiere opens for the drop, such as *File Import
Failure* for a format it cannot import (a WebM, for example) or *Import Project* for a dropped project, then takes no
clicks or keys and does not answer the window manager's ping: KDE marks it "Not Responding" and offers to kill
Premiere. The launcher loads `premierenux_drop.so` with `LD_PRELOAD` (the installer builds it from `x11-drop/` with the
system's C compiler); for the length of the drop it lets that thread read X events again. Checked with 26.5.2 and drops
on the Project panel sent the way a file manager sends them (XDND): the dialogs answer the ping within 5 ms instead of
not at all, *File Import Failure* closes with OK or Enter, the choices of *Import Project* work, and dropped MP4 files
import as before. The library also mends file lists whose lines end in LF alone (the format asks for CR LF): Wine
splits the list only at CR LF, so the files of such a drop arrived as one empty path. `PRNUX_DROP_FIX=0` leaves the
library out.

**On Wine's Wayland driver** (`PRNUX_DISPLAY=wayland`) Wine 11.17 ignores drops: its handlers of the data device are
empty. The `winewayland.so` of `wine-speed/` (`winewayland-dnd.patch`) takes them and hands them on as the X11 driver
does, so Premiere gets the same OLE drag and drop (`DragEnter`, `DragOver`, `Drop`) or `WM_DROPFILES`. It reads
`text/uri-list`, KDE's `application/x-kde4-urilist` and plain text with `file://` lines; files on this machine
(`file:///`, `file://localhost/`, `file://` with the host name), with `%` escapes, Turkish letters and spaces in their
names; and it waits at most 3 s for the source, so a source that sends nothing does not hold up Premiere. A drop is a
copy, and a dialog that Premiere opens for it takes input, as the driver reads Wayland events on a thread of its own.
Files on the clipboard also pass both ways: files copied in a file manager paste in Premiere as files, and files that a
Windows program copies paste in a file manager. It works with the data device of every version (1 to 3), on
compositors with the wlr data-control protocol (Sway and other wlroots ones), where Wine's clipboard runs through that
protocol, and without it (KWin 6.8), and loads with libwayland 1.20 and newer (Wine's own driver needs 1.23) and glibc
2.17 and newer.

Checked in KWin 6.8 sessions of their own, with a Wine test window as the target and GTK 4, GTK 3 (also through
Xwayland) and Qt programs as the sources: three files with Turkish letters, spaces, `#`, `%` and `&` in their names
arrived on each drop, in fast drags and in ones held still for 4 s; a drag that left the window or was let go outside
it left nothing behind; a dialog opened for the drop closed with Enter; and files copied in either direction pasted.
The same drops on Wine's own driver delivered nothing. The data device of versions 1 and 2, and the wlr data-control
path, were checked with builds of the driver that bind them (KWin's `ext-data-control`, the same protocol, in place of
the wlr one), and the libwayland of older versions by the symbols the driver needs, not by running it.

## Plug-ins and extensions

Premiere plug-ins (Sapphire, Voukoder, ...) and CEP extensions can stay on the mounted Windows disk.
`--ext-location DIR` (repeatable) links them and their support folders into the prefix; nothing is copied:

```sh
~/.local/share/premierenux/scripts/launch_premiere.sh --ext-location "/run/media/you/Windows"
```

DIR can also be the `MediaCore` folder, a CEP `extensions` folder, one plug-in or extension folder, or a folder from the
Windows layout (`Program Files`, `ProgramData`, a user's `AppData`), which is linked at the same path. A plug-in folder
under MediaCore becomes a real folder of links to its files (Premiere does not scan linked folders). Support folders
that match a plug-in (for example `Program Files/BorisFX`, `ProgramData/GenArts`, `Program Files/Voukoder`) are linked,
and `scripts/premiere_ext.py --register` sets Voukoder's COM registration and Sapphire's registry entries through Wine.
The links stay in the prefix, so later starts from the menu entry use them. The source folders must stay available;
real files or folders of the same name in the prefix are not replaced (the launcher says so in its output and
`extensions.log`, and Premiere starts with the rest).

### Where Premiere looks, and the check before each start

`scripts/premiere_extensions.py` holds what Premiere Pro 27.0.1 (CEP 12.2, UXP plug-in client 2.6.0) does under Wine,
checked in `CEP12-PPRO.log` and `UXPLogs_*.log` with their logging turned up:

- **CEP extensions** come from Premiere's own `CEP\extensions`, `Program Files (x86)\Common Files\Adobe\CEP\extensions`,
  `Program Files\Common Files\Adobe\CEP\extensions` and the user's `AppData\Roaming\Adobe\CEP\extensions`. CEP opens
  an extension with a signature (`META-INF\signatures.xml`; a self-signed one counts) only when the extension has each
  file that the signature lists, unchanged, and no other file: one added file (a log, a setting) is enough to refuse
  it. An extension without a signature, or with such a difference, opens only with `PlayerDebugMode` "1" under
  `HKCU\Software\Adobe\CSXS.<major version of CEP>`; otherwise its item in *Window > Extensions* opens nothing, and the
  log says `Signature verification failed`. Signatures verify under Wine as under Windows, and an extension that CEP
  opens runs its HTML, Node.js and ExtendScript as on Windows.
- **UXP plug-ins**: each scope, all users (`Program Files\Common Files\Adobe\UXP`) and the user
  (`AppData\Roaming\Adobe\UXP`), loads the plug-ins that Adobe's list `PluginsInfo\v1\premierepro.json` of the scope
  names when the scope has that file, and else every plug-in folder in its `Plugins\External` folder. A plug-in that the
  list leaves out does not load, nor does any of the scope when UXP cannot read the list; an entry without
  `hostMinVersion` is passed over. A plug-in without a signature loads. *Browse Plugins* and *Manage Plugins* need
  Creative Cloud.
- **VST3 plug-ins** are in `Program Files\Common Files\VST3`; Premiere finds one added after its first start after
  *Scan for Plug-Ins* in *Preferences > Audio > Audio Plug-in Manager*.

Before each start the launcher runs `premiere_extensions.py check`: it reads the version of CEP from `PlugPlug.dll`,
compares each extension's files with its signature (SHA-256 digests of the files it lists, and the files it does not
list), and turns `PlayerDebugMode` on with `regedit` when an extension needs it, or when the last `CEP12-PPRO.log` names
an extension that CEP refused. A cache (`cache/extensions.json` in the install folder) keeps the result with the
sizes and times of each extension's files, so a signature is read again only after a file changed; the check takes
about 50 ms. It also enters in the user's list of UXP plug-ins a plug-in folder that the list leaves out, and moves a
list that UXP cannot read out of the way. `PRNUX_EXT_CHECK=0` leaves the check out.

`install_plugin.sh` installs a `.zxp`, `.ccx`, `.vst3`, `.prm` or `.aex` in place: the package is unpacked next to its
destination (no path outside it, no links), checked, and swapped in with one rename; what it replaces goes to a
backup folder with an `item.json` that `--restore` reads. A package whose manifest is for another app, whose host
range leaves this Premiere out, that needs a newer CEP or a later Premiere is refused before anything changes.

For a CEP panel distributed as a folder inside a ZIP, RAR or 7z archive, `--inspect` prints the path to
`CSXS/manifest.xml`. Pass that path to `--member` to choose among several panels. The installer packages the
files under the panel's folder into a temporary ZXP and runs the usual manifest, signature and backup checks.
Motion Bro preset packs stay separate. If the archive contains one unencrypted `.mbr` of up to 128 MiB, the
installer checks its `pack.info` for an After Effects restriction. The installer never runs a preset pack.

The shared plug-in folder `Program Files/Adobe/Common` (8 GB, shared with After Effects) is not copied; use
`--ext-location` to link its `Plug-ins/7.0/MediaCore` folder into the prefix (see above).

### Sapphire and Continuum

Checked with Sapphire 2026.5 and Continuum 2026.5 in Premiere 27.0.1 (X11 driver, CUDA bridge): their effects and
transitions are in the Effects panel, take their controls, and render in the Program monitor and in playback.
Sapphire's Preset Browser, Save Preset dialog, Effect Builder, Flare Designer and Mocha, and Continuum's FX Browser,
FX Editor and Mocha open, draw, and hand their result back to Premiere.

A script applied every effect and transition of both, one at a time, to a 1920x1080 clip and rendered frames from it
(Premiere 27.0.1 with the CUDA renderer, December 19, 2026): 496 effects (224 of Sapphire, 272 of Continuum, the
obsolete ones included) and 117 transitions (68 and 49). None crashed, hung or gave an empty frame. Where a frame shows
a message in place of a picture, the message comes from the plug-in, and it shows the same on Windows: Continuum's
Morph, Video Morph and Warp work only in After Effects, Extruded EPS asks for a file, Light Wrap and Reframer for a
layer, and Optical Stabilizer for its Analyze button. Sapphire's FlickerMatch effects stay black until their Match
layer is set. Sapphire computes on the GPU with CUDA, through the CUDA bridge, and Continuum with OpenCL. With
`host_gpu_integration: 1` in Sapphire's `s_config.text`, 45 Sapphire effects took 13.7 s together for one frame each,
against 8.7 s with the default 0, so leave it at 0.

On an AMD GPU Sapphire computes with HIP. AMD's Windows `amdhip64_6.dll` loads under Wine but reports
`hipErrorNoDevice`, and Sapphire then renders on the CPU without a message. `hip/` has an `amdhip64_6.dll` and a
`hipfft.dll` of its own, which hand the calls to the Linux libraries of ROCm (`libamdhip64.so`, `libhipfft.so`):

- `prnux_env` adds them with `WINEDLLPATH` and a DLL override for these two names. Sapphire's own DLLs stay unchanged;
- Sapphire asks for its HIP functions by name and gives up on the GPU when one is missing
  (`symbol hipDeviceGet was not found` in its `s_error_log.txt`), so the spec file names every one it imports or asks for;
- Sapphire makes and destroys an FFT plan for every transform, and one plan takes about 50 ms. `hipfft.dll` keeps up to
  32 idle plans for the next transform of the same size;
- the launcher sets `host_gpu_integration` to 0, since 2027.01 comes with 1. With 1, effects that use other frames of the
  clip are wrong: `S_FreezeFrame` and `S_Retime` come out black;
- without HIP or hipFFT on the system Sapphire renders on the CPU, and `PRNUX_HIP=0` gives the same.

Sapphire's tools are programs of their own. While one starts, the plug-in shows a box ("S_Glow is starting the Preset
Browser...") and finds it again in a `WH_CBT` hook: at `HCBT_ACTIVATE` it reads the title of the window with
`GetWindowTextA` and compares it with the box's. When the Preset Browser comes to the front, Wine calls the hook for
handle 0. For a handle that is no window, Wine's `GetWindowTextA` converts a heap buffer that nothing filled, so it
returned what an earlier call had left there: the box's own title. The plug-in took handle 0 for its box and never read
the Preset Browser's answer, and Premiere and the Preset Browser waited for each other. `scripts/window_text.py` makes
`GetWindowTextA` write an empty text into that buffer first, so it gives an empty text, as on Windows; `install.sh`
changes the runner's `user32.dll` so (pinned by SHA-256; `--stock-wine` puts the runner's own back), and `doctor.sh`
shows which one the runner has.

BCC Title Studio's Composite view is an OpenGL window. For it the plug-in asks `wglChoosePixelFormatARB` for a
double-buffered window format with 8 bits each of red, green, blue and alpha, a 24-bit depth buffer and 8 samples (read
from `Continuum_3DObjects_AE.dll`). Wine 11.17's X11 driver takes its OpenGL formats from EGL, and NVIDIA's EGL gives
alpha only to configs with a 32-bit X visual. The X11 driver let no format draw to a window when its visual's depth
differs from the screen's (24), so no window format had alpha (on an RTX 4060 Ti with driver 620.85.02: 69 configs, the
20 with alpha only for pbuffers and bitmaps). The plug-in got no format, called `SetPixelFormat` with format 0, said
"Unable to apply valid pixel format", and the view stayed white. NVIDIA's GLX has such a format, but with Wine's GLX path
(`UseEGL=N` in `HKCU\Software\Wine\X11 Driver`) Premiere 27.0.1 stops at "Initializing Application...". The
`winex11.so` of `wine-speed/` (`winex11-alpha.patch`) adds a double-buffered window format for each config with such a
visual, after the formats that were there; those keep their numbers, and only the formats that draw to pbuffers alone
move back. The new formats give their color bits without alpha (24), so a program that does not ask for alpha gets the
format it got before, also from `ChoosePixelFormat`. A window with one of them has an X window of that visual. When Wine
draws the window off screen (a child window, as this view is), it copies it into its top-level window through XRender,
which leaves the alpha out, since `XCopyArea` copies only between windows of the same depth. The Composite view draws,
and Premiere's own OpenGL windows keep their formats. `install.sh` puts the file into the runner as the other files of
`wine-speed/` (pinned by SHA-256; `--stock-wine` puts the runner's own back). It is built with the runner's two
wine-staging patch sets of the X11 driver (`winex11-Window_Style` and `wintab32-improvements`, in
`wine-speed/staging/`), so the rest of the driver is the runner's. Checked in Premiere 27.0.1 on the RTX 4060 Ti: the
Composite view showed the default title with its handles, *Apply* put the title into Premiere's Program monitor, and a
test program got the format of Title Studio's request (8 samples), drew into it, and read back alpha 127 of 128, in a
top-level window and in a child window.

Not solved:

- **BCC Particle Illusion**: its window opens and draws, then its program (`Particle Illusion.exe`) grows by about 2 GB
  a second. Started on its own, outside Premiere, it does the same. A `+relay` trace shows one thread looping: it
  allocates 260,506,504 bytes (`malloc` through `operator new`, never freed), then several 1,144-byte blocks, then 16
  random bytes from `CryptAcquireContextW`, `CryptGenRandom` and `CryptReleaseContext` (an ID), every 30 to 60 ms. What
  sets that size, and why the loop does not end, is not known yet. Earlier it reached 15 GB within a minute, until the
  kernel's OOM killer ended it, and systemd then ended the rest of Premiere's scope, Premiere with it. The launcher now
  starts that scope with `OOMPolicy=continue` ([performance](performance.md#premiere-first-cpu-disk-and-memory)): in a
  test scope capped at 12 GB the OOM killer ended `Particle Illusion.exe` at 6 GB, the plug-in reported "Particle
  Illusion exited unexpectedly", and Premiere went on playing. The window itself still does not work.

### Companion apps

Some plug-ins come with a Windows program that installs them: Mister Horse Product Manager downloads Premiere Composer
and the other Mister Horse products and copies them into the prefix (its CEP panel, its MediaCore importer). Its setup
adds no plug-in, so `install_plugin.sh` takes it as a companion app ([scripts/companion_apps.py](../scripts/companion_apps.py)):
it keeps the new prefix and writes a menu entry that starts the app with `scripts/run_app.sh`.

- **Its window.** The app is built with JUCE 8, which draws with Direct2D into a swapchain made by
  `CreateSwapChainForComposition` and shows it through a DirectComposition target for its window. DXVK has no
  composition swapchains, and Wine 11.17 neither them nor DirectComposition: the window stayed white. `dxgi.dll` and
  `dcomp.dll` of `wine-speed/` (`dxgi-composition.patch`) give Wine's own Direct3D both: the swapchain is made on a
  hidden window and presents into the target's window once the app commits its visual tree. The registry gives the
  app (and its issue reporter) Wine's `dxgi`, `d3d11` and `d3d10core` (`AppDefaults`); every other program keeps DXVK.
  Two more things kept JUCE from drawing on Wine's dxgi: `IDXGIFactory::IsCurrent` never returned TRUE, so it made a
  new factory before each window, and `WaitForVBlank` returned `E_NOTIMPL`, so the repaints it times by it never
  came.
- **Sign-in.** *Log in with browser* opens the browser at Mister Horse's sign-in page, which ends with a
  `misterhorsepm://oauth2redirect?code=...` link. The app registers that scheme in Wine's registry; the menu entry
  registers it for the desktop (`x-scheme-handler/misterhorsepm`), so the browser hands the link to `run_app.sh`, whose
  second start of the app passes it to the running one.
- **Where it installs.** It finds Premiere by `HKLM\SOFTWARE\Adobe\Premiere Pro\<version>` (`PluginInstallPath`)
  and puts its MediaCore plug-in in `Common\Plug-ins\7.0\MediaCore\MisterHorse`. Premiere's Windows setup leaves
  these values; a prefix made from copied files had none, so the installer writes them (`InstallPath`,
  `PluginInstallPath`, `CommonPluginInstallPath`, and `Plug-InsDir` under `CurrentVersion`), and each plug-in setup
  finds them in its copy of the prefix too.
- **Animation Composer.** When Adobe's Unified Plugin Installer Agent is absent, the built-in
  [Composer support](../composer/README.md) lets Product Manager install the Premiere UXP component with
  PremiereNux's CCX installer. The manager installs the CEP panel, MediaCore files and Starter Pack itself.
  Other products that need the Adobe agent still require a separate installer or their own `.ccx`.

## Menu entries and project files

The menu entry also opens `.prproj` files (MIME type `application/x-premiere-project`), and `launch_premiere.sh FILE...`
passes files to Premiere. `.zxp`, `.ccx`, `.aex`, `.prm` and `.vst3` files (`application/x-adobe-zxp`,
`application/x-adobe-ccx`, `application/x-adobe-aex`, `application/x-adobe-prm`, `application/x-vst3`) open with a
desktop entry, `premierenux-plugin.desktop`, that runs `install_plugin.sh --gui` with the selected file.
Opening *Install in Premiere* from the applications menu starts the same installer with a file picker.
Wine's `winemenubuilder` is off, in the prefix and in the setup
prefix. In the setup prefix it had added a second "Adobe Premiere Pro 2026" menu entry and a `.prproj` type. Both
started Premiere in the setup prefix with the system's Wine, without the launcher's settings, the drop library or the
CUDA bridge. The installer removes such entries, and `doctor.sh` counts them.

### Right-click install in file managers

Close Premiere and select one local file you trust. Choose *Install in Premiere* (*Premiere’e kur* in Turkish).
The installer takes `.zxp`, `.ccx`, `.aex`, `.prm`, `.vst3`, `.zip`, `.rar`, `.7z`, `.exe` and `.msi`. For a VST3 bundle,
choose the `.vst3` folder where the manager allows it, or the `.vst3` file in its `Contents/x86_64-win` folder.
Both install the whole bundle.

**Open With** works in file managers that list desktop applications, including
[Double Commander](https://doublecmd.github.io/doc/en/help.html). For an archive or Windows installer, use
*Other Application* or *Show All Applications* and search for *Install in Premiere*. PremiereNux advertises only the
five plug-in types in its desktop entry so that your usual archive and Windows file handlers stay in place.
The [desktop association rules](https://specifications.freedesktop.org/mime-apps/latest/default.html) let a desktop
choose a registered handler as the default when you have no preference.

| File manager | Where to look |
|---|---|
| Dolphin, Konqueror, Krusader | The right-click menu for a single local file. KDE filters by file type. The menu excludes ZIP-based documents such as DOCX and ODT. Windows DLLs can share the EXE type. |
| GNOME Files (Nautilus) | The right-click menu with `nautilus-python` or `python3-nautilus` installed. Restart Files with `nautilus -q`. Without that package, open *Scripts*. |
| [Nemo](https://github.com/linuxmint/nemo/wiki/Nemo-Actions) | The right-click menu for a matching filename. |
| [PCManFM and PCManFM-Qt](https://lubuntu.me/tip-actions/) | The right-click menu. Restart PCManFM-Qt to load new actions. |
| Caja | The Caja-Actions submenu with `caja-actions` installed, otherwise *Scripts*. |
| Thunar | A custom action. Quit with `thunar -q` and reopen Thunar to load it. |
| elementary Files | A Contractor action for matching file types. |
| Deepin File Manager | A context menu action for matching filenames on versions supporting custom menus. |
| COSMIC Files | The [context actions](https://github.com/pop-os/cosmic-files/issues/1703) menu on versions that support it. The entry can appear on unrelated files too. |
| [Xfe](https://github.com/roland65/xfe) | *Scripts → Install in Premiere*. |
| [ROX-Filer](https://rox.sourceforge.net/Manual/Manual/Manual.html) | *Send To → Install in Premiere*. Shift-right-click opens *Send To* directly. |

**Custom commands and terminal file managers.** If the file manager asks you to browse for an executable, choose
`~/.local/share/file-manager/scripts/premierenux-install`. Pass one local path or a `file://` URI as its argument.
The examples below assume the default data directory. The graphical installer
requires Zenity and a desktop session. PremiereNux leaves your key bindings alone.

| File manager | How to install the current file |
|---|---|
| [nnn](https://github.com/jarun/nnn/blob/master/plugins/README.md) | Press `;` then Enter and choose `premierenux-install` in the plug-in list. |
| [ranger](https://github.com/ranger/ranger/blob/master/doc/ranger.pod) | Restart ranger and run `:premierenux_install`. |
| [Yazi](https://yazi-rs.github.io/docs/plugins/overview/) | Bind `plugin premierenux-install` to a key of your choice in [keymap.toml](https://yazi-rs.github.io/docs/configuration/keymap/). |
| [lf](https://github.com/gokcehan/lf/blob/master/doc.md) | Add `cmd premiere &"$HOME/.local/share/file-manager/scripts/premierenux-install" "$f"` to `lfrc` and run `:premiere`. |
| [Vifm](https://vifm.info/docs/) | Run `:!~/.local/share/file-manager/scripts/premierenux-install %c`. |
| [Midnight Commander](https://source.midnight-commander.org/man/mc.html) | Use `~/.local/share/file-manager/scripts/premierenux-install %f` as the command for an F2 user menu item. |

**Refresh after adding a file manager.** The installer registers Open With and the custom command on every install.
It adds the manager-specific actions it detects on `PATH` and removes stale PremiereNux actions. You can repeat this
step without reinstalling Premiere. Adjust `scripts` if you used `--home`.

```sh
scripts="$HOME/.local/share/premierenux/scripts"
"$scripts/file_menus.py" install "$scripts/install_plugin.sh"
"$scripts/file_menus.py" status
```

Append `--all` to the install command to write all supported integrations in advance. Run
`"$scripts/file_menus.py" remove` to remove the file manager actions, Open With entry and plug-in file types.
The project launcher stays in place. The [list of files](system-changes.md#files-in-your-home-folder) uses the
defaults for `XDG_DATA_HOME` and `XDG_CONFIG_HOME`.

## The sound server

Sound goes through the PulseAudio protocol (PulseAudio, or PipeWire with `pipewire-pulse`). Without a sound output
Wine reports no device and Premiere stops at a box "No output device is available" that blocks its main window.
A server whose socket exists but never answers does the same, so `launch_premiere.sh` asks the candidates in turn
(`PULSE_SERVER` as set, libpulse's own search, the usual sockets) with a 4 s limit each and uses the first one that
answers and has an output. When none does, it says so (`audio.log` in the run's log folder, and a desktop
notification when `notify-send` exists) and Premiere shows its box: answer *No*, or tick *Don't show again*.
`PRNUX_AUDIO_CHECK=0` turns the look-up off. Checked by recording the monitor of the output sink while Premiere
played a clip with a 440 Hz tone: 12.5 s of tone with no gap, and Premiere still gets its audio device when
`PULSE_SERVER` names a socket that never answers.

## CUDA

With `--cuda`, Premiere 2026 uses *Mercury Playback Engine GPU Acceleration (CUDA)*. Checked with 26.5.2 on the
RTX 4060 Ti: the Program monitor plays, pen masks show their points and follow a dragged point, Object Mask tracks,
and the export holds the masks, with the software encoder and with NVENC. If the Program monitor is blank anyway,
close Premiere and choose **Use software rendering** from the right-click menu of the menu entry.

Without `--cuda` Premiere renders in software: the launcher hides the CUDA bridge (`PRNUX_DISABLE_CUDA=1` in
`~/.config/premierenux/premierenux.conf`, written by the installer unless `--cuda` is given). With the bridge,
Premiere 2026 runs its CUDA renderer (see [Settings the launcher writes for Premiere](#settings-the-launcher-writes-for-premiere)). Before the launcher wrote
the display settings, its kernels ran (89 launches in a 5 s project, no CUDA error) but the Program monitor stayed
white; Premiere 2024 with the bridge was not checked again.

## OpenCL on AMD GPUs

Premiere drops to *Mercury Playback Engine Software Only* without a message when something is missing for its OpenCL
renderer. With Mesa's Rusticl these four things were, and `opencl/premierenux_opencl.c` and `scripts/opencl_queue.py`
add them:

- the platform has to be from AMD, NVIDIA or Intel, so the shim reports Rusticl's as AMD's;
- Premiere reads the graphics level of an AMD card with `cl_amd_device_attribute_query`, which Rusticl lacks. The shim
  answers from the kernel's list of compute devices. Before, `GPUSniffer.exe` said "Not chosen because it isn't
  initialized";
- Premiere ends at `clCreateCommandQueueWithProperties`, which Wine's `opencl.dll` lacks. The script adds the name, and
  the launcher sets `PRNUX_OPENCL_QUEUE=1`, which turns the previous point on, only when it is there;
- the program with `CopyMemory2DKernel` passes an `int` pointer for a `float` pointer, an error for the clang that
  Rusticl builds with. Every frame then failed with "Unable to produce frame" (0xa00f0001) and the Program monitor stayed
  black, while exported frames were right. The shim puts a `#pragma clang diagnostic` line in front of the source.

## Object Mask

Object Mask (Premiere Pro 25 and newer) needs the models folder of the Windows installation (the installer copies
it) and, on hosts that reach the GPU through Direct3D 12, the dzn with patch 28. The first hover after the start takes
up to a minute, while the models load; then a click on an object makes the mask, and an *Object Mask Data Storage*
notice asks to be confirmed once. Keep the `<project name> Masks` folder alongside the `.prproj` when moving
a project. Regenerating a missing track can change its edges.

**Recovery (optional).** A launcher can set `PRNUX_MASK_ROOT` to a dedicated local project directory.
After a clean exit, PremiereNux caches the original `.prmf` files for projects directly in that directory.
Before launch it restores a missing Masks folder only when the saved project matches byte for byte (SHA-256).
It leaves existing folders, including partial ones, alone. Subdirectories, symlinks and mixed folders are skipped.
The cache under `$PRNUX_HOME/backups/object-masks` holds up to 512 MiB, dropping older entries first. Keep
independent backups. Check `masks.log` in the launch log directory for recovery events.

## Questions while Premiere starts, and helpers that crash

When Premiere stopped while an effect was at work, the next start asks whether to disable that effect. On Wine's X11
driver the question was hidden: the splash screen is a dialog without a frame, which Wine does not hand to the window
manager, and an X window of that kind stays above all others. The start looked frozen at "Finished Loading Plugins",
though the question had the focus and took Enter. With `winex11-splash.patch` in `wine-speed/`, a window with a caption
that opens hands such dialogs of its thread below it to the window manager first, and opens above them. Menus, tooltips
and Premiere's own overlay windows have other window classes and stay as they were.

Some plug-ins run a helper program and wait for its end. When a program crashes, Wine shows a dialog, and the program
does not end before someone closes it. Continuum's `bfx-license-tool.exe` crashes without a network card (`strcpy_s` of
"127.0.0.1" into 8 characters): the first Continuum effect took 78 s, until the plug-in gave up on its helper, and
Premiere did not answer meanwhile. The launcher turns that dialog off in the prefix (`ShowCrashDialog` in
`HKCU\Software\Wine\WineDbg`; `PRNUX_CRASH_DIALOG=1` turns it on again). The helper then ends in less than a second, its
crash is still in `err.log`, and the first Continuum effect takes 4 s (measured once each, Premiere 27.0.1, a
1920x1080 clip, in a network namespace with only `lo`).

## Menus that change while they are open

Premiere was gone in the middle of its work, without a question about unsaved changes, and `err.log` ended with
"user_check_not_lock: Assertion `0' failed". Premiere had deleted a menu item whose submenu had a window. Wine 11.17
destroys the submenu, and with it the window, while it holds its lock for user objects (`NtUserDeleteMenu` in
`dlls/win32u/menu.c`). That sends messages, and sending one with the lock held is an assertion that ends the program.
To see it, hold *Window > Timelines* open while a script makes a sequence: Premiere builds that submenu again for each
new one. Premiere 27.0.1 ended there without the library, and went on with it, also with eight other submenus held open.

`menu-fix/premierenux_menus.so` puts its own function into Wine's table of system calls. It looks up the submenu, removes
the item and then destroys the submenu, and holds no lock over these steps. `win32u.so` itself stays as it is.
`PRNUX_MENU_FIX=0` leaves the library out.

## Starts that end after a few seconds

Some starts of Premiere ended 6 to 13 seconds after the click, without a message; the launcher noted exit code 5, the
last digits of Windows' code for an access violation. In Wine 11.17's C library, `strtod()` took the thread's locale
data and then skipped the spaces in front of the number with a function that looks the locale up again. When another
thread had changed the locale in between, that second look freed the data that `strtod()` still held, and the next line
read it (`strtod_helper` in `dlls/msvcrt/string.c`; `wcstod`, `scanf` and `mbtowc` had the same order).
The older `msvcrt.dll` and the 32-bit libraries come from the same source and stay as the runner has them: Premiere
reads its numbers with the 64-bit `ucrtbase.dll`.

`wine-speed/ucrtbase.dll` (`ucrtbase-locale.patch`) takes the locale data after the last such call.
`wine-speed/check/locale.sh` reads numbers in four threads while a fifth changes the locale: the runner's own library
ends there within seconds, the patched one reads every number right. In a test that made
sequences and played them between the starts, two of 33 starts of Premiere 27.0.1 ended so with the runner's own
library, and none of 60 with the patched one.

## Eyedroppers and Windows' dialogs

Premiere's eyedroppers (in the *Color Picker*, and next to the colors of Effect Controls and the Properties panel) take
the color under the mouse from the screen, through GDI. Wine's X11 driver reads the screen from the X root window
(`XGetImage`). Under a Wayland desktop the X server is a rootless Xwayland, whose root window has no pixels: each X
window is a Wayland surface of its own. There the read fails, the driver copies the root window into a pixmap instead
and reads that, and gets black: every color that an eyedropper took was black (`#000000`), wherever it was clicked.
`premierenux_drop.so` (`x11-drop/screen_read.h`) copies the X windows on the screen over that copy, from the bottom one
to the top one, so the read gets what they show. Checked with Premiere 2027 under KWin: the eyedropper of the *Color
Picker*, the *Key Color* of *Ultra Key* and the *Fill* of a text layer in the Properties panel take the color of the
pixel under the mouse, to the last digit. Windows of native Wayland programs, which Xwayland does not see, still read
as black. `PRNUX_SCREEN_READ=0` leaves this out; `err.log` says "a read of the screen got the X windows on it" once it
works. The rest of the *Color Picker* (its field, its hue bar, the hex and RGB values) works without it.

Windows' own dialogs, such as *Import* and the message boxes, draw their labels, check boxes and messages in the
prefix's window text color on its button face color. The launcher gives the prefix a dark window color with light text
(`scripts/dark_menu.py`), and Wine's face color is light grey: that text was all but invisible, and the *Image
Sequence* check box of *Import* looked disabled. The face color becomes a dark grey (43 43 43), and the text of
disabled items a grey that shows on it (128 128 128). With a visual style (Wine's default *Light*, or another
`.msstyles` file), buttons and list headers keep their black text on the light faces of the style; in a prefix without
one, Windows draws them on the dark face, and their text turns light too. A program without a manifest for the common
controls 6 draws its buttons without the style even in a prefix with one: their black text shows little on the dark
face. `PRNUX_DARK_MENU=0` leaves the colors alone. With *Image Sequence* checked, *Import* takes numbered files as one
clip: 30 PNG files (`shot_0001.png` to `shot_0030.png`) came in as a clip of 30 frames, in their order.

Premiere disables the *Import Folder* button of *Import* while a file is selected. Wine's file dialog gave the button
its new state as a window style alone, which does not draw it again: it took no clicks but went on looking enabled.
The `comdlg32.dll` of `wine-speed/` (`comdlg32-state.patch`) enables and disables such controls with `EnableWindow`, and
shows and hides them with `ShowWindow`, which draw them anew; Wine's tests of the file dialogs give the same results
with it as with the runner's own.

Wine's dialog opened *Import* at the size of its template, 660 by 488 pixels, in the corner of Premiere's window, and
a selection of many files held Premiere: each of the 1000 changes of Ctrl+A in a folder of 1000 files went through the
whole selection, in the dialog and in Premiere, and Premiere's window did not answer for about 11 minutes.
`comdlg32-import.patch` opens the dialog at 70% of the work area's width and 80% of its height (1331 by 832 pixels on a
work area of 1920 by 1040), centered on Premiere, keeps a size that you give it in `HKCU\Software\Wine\FileDialog`,
and gives the *Name* column the width that the other columns leave. The view's changes of the selection are handled
once a burst is over: Ctrl+A on 1000 files took 1.5 s, with 4 selection events for Premiere. The same patch makes the
editing copies of the files that Premiere does not import, with the converter that the launcher names in
`PRNUX_IMPORT_CONVERT` ([docs/media.md](media.md#files-that-premiere-does-not-import)). Wine's tests of the file
dialogs (itemdlg: 1315, filedlg: 294) give the same results with it as before.

Premiere's *Import Presets* opens the dialog for one file, without filters, and imports one `.prfpset` file. With
`PRNUX_IMPORT_JOIN` and `PRNUX_JOIN_TYPES=prfpset` from the launcher, such a dialog takes more than one file; on
*Open* the dialog gives the chosen preset files to `scripts/join_presets.sh` (the job-folder protocol of the editing
copies) and returns the one file it makes. A preset file is an object graph numbered by `ObjectID` and `ObjectRef`: a
tree, a root bin, the *Presets* bin and the presets with their effects. `join_presets.py` keeps the first file, numbers
the objects of each other file after the ones already there, leaves out their tree and bins, and adds their presets to
the first file's *Presets* bin. Presets that Premiere has already are left out first, with the objects that only they
used: Premiere keeps the presets of its *Presets* bin in `Effect Presets and Custom Items.prfpset` and writes it when
a preset is imported, so the joiner compares each chosen preset with that file, by `MZ.EffectPresets.PresetUID` or,
for a preset without one, by its name, the `MatchName` of its effects and the ID, value, first key frame and key
frames of each parameter. Premiere's copy is in a newer layout (other object versions, parameters in another order,
some added), so a chosen preset counts as there when Premiere's copy has every parameter of it. The answer is "same"
for one file that keeps all its presets (Premiere gets it as it is), "copy" with a "note" line that the dialog shows,
or "none", which the dialog shows while it stays open. Premiere then opens its next *Import* in the folder of the
joined file, where its last file came from; the dialog passes over a folder in `PRNUX_JOIN_OUTPUT` and opens where the
joined files came from (kept with the folders of the dialogs, as `<program> *joined from*`). The toolbar's place
buttons come from `$HOME` (Wine hands it to programs as `WINE_HOST_HOME`) and `~/.config/user-dirs.dirs`; a launcher
that gives Premiere a home folder of its own needs that file there for the buttons to have the user's folder names.
Their text takes `WindowText` when `ButtonText` hardly shows on `ButtonFace`: with a visual style, Premiere's dark
colors have black `ButtonText` for the light faces of the style, and the toolbar draws on `ButtonFace`.

## More notes

- The forum reports that newer 24.x builds need a Wine with a working `Windows.Data.Json.JsonObject`; the shim provides
  the one call Premiere makes.
- Premiere 2026 starts in its *Learning* workspace; its Learn panel needs the internet and shows "Connection Issues"
  offline. *Window > Workspaces > Editing* gives the usual layout.
- With Premiere 2024, or with `PRNUX_PREMIERE_SETTINGS=0`, parts of the interface can stay undrawn after a resize or a
  selection change until the window is restored and maximized again, and some labels of Effect Controls overlap (for
  example "Masks" over "Motion"). On 26.5.2 with the launcher's settings the preview of the Export workspace shows the
  frames, masks included.
