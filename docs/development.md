# Development

Rebuilding the binary parts, running the tests, and finding the logs. Back to the [README](../README.md).

## Building the binary parts

The installer uses a shipped file when its SHA-256 is the one that `install.sh` pins, and builds the others.

| Part | Build it with | Needs |
|---|---|---|
| JSON shim, `winrt-json/premierenux_json.dll` | `winrt-json/build.sh`; `winrt-json/test_json.c` is its self-test (`wine test_json.exe`) | the MinGW-w64 cross compiler |
| Drop library, `x11-drop/premierenux_drop.so` | `x11-drop/build.sh` | a C compiler |
| Frame library, `frame-buffers/premierenux_frames.so` | `frame-buffers/build.sh` | a C compiler |
| Image library, `image-maps/premierenux_images.so`, and `premierenux-images`, which makes its copies | `image-maps/build.sh [FOLDER]` | a C compiler |
| Menu library, `menu-fix/premierenux_menus.so` | `menu-fix/build.sh` | a C compiler |
| OpenCL platform shim, `opencl/premierenux_opencl.so` | `opencl/build.sh` | a C compiler |
| HIP DLLs for Sapphire, `amdhip64_6.dll` and `hipfft.dll` | `hip/build.sh FOLDER WINEGCC` | the runner's `winegcc` and a C compiler |
| Present layer, `vk-present/premierenux_present.so` | `vk-present/build.sh [OUTPUT.so [MANIFEST_DIR]]`, which also writes the Vulkan loader's manifest | a C compiler |
| `wine-speed/`: `gdiplus.dll`, `winmm.dll`, `comdlg32.dll`, `winepulse.so`, `winewayland.so`, `winex11.so`, `dxgi.dll`, `dcomp.dll`, `mlang.dll`, `ucrtbase.dll` | `wine-speed/build.sh` (downloads Wine's source); the same compiler gives the same bytes, and the script prints the hashes for `install.sh` | flex, bison, the development files of libpulse, wayland (with `wayland-scanner`), libxkbcommon, EGL, X11 (libX11, libXext, libXrender, libXcomposite, libXrandr, libXi, libXinerama, libXcursor, libXfixes, libXxf86vm), OpenGL and Vulkan, and the MinGW-w64 cross compiler or clang with lld |

The present layer works only with `PREMIERENUX_PRESENT=1` in the environment (the launcher sets it).
`PREMIERENUX_PRESENT_DEBUG=1` prints each wait, and `PREMIERENUX_PRESENT_WAIT=all` or `off` makes it wait for every
present, or for none.

**Checking the shipped files.** `tools/verify-binaries.sh` compares the eleven shipped files with the pins of
`install.sh`, makes sure that git holds no other binary file than them and the screenshots, and builds the files again
to compare them byte for byte (`--no-build` leaves the build out; `WORK=DIR` keeps the Wine source for the next run).
The same bytes need the same compilers: the versions that gave the shipped `wine-speed/` files, and what the script
prints, are in [docs/system-changes.md](system-changes.md#compiled-files-in-the-repository). When a patch changes,
build the files with `wine-speed/build.sh`, put the hashes that it prints into `install.sh`, and run the script and
`tests/wine_speed.sh` again.

## Tests

Each script in `tests/` runs on its own (`bash tests/NAME.sh`) and says what it skipped. None of them needs Premiere,
and most need no Wine. All of them, as the GitHub workflow runs them:

```sh
for t in tests/*.sh; do bash "$t" || echo "FAILED: $t"; done
```

| Test | What it checks |
|---|---|
| `premiere_settings.sh` | the settings that the launcher writes for Premiere 2024 to 2027 |
| `premiere_ext.sh` | the links of plug-ins and extensions (`--ext-location`) |
| `install_plugin.sh` | a plug-in file installed and restored, the lock that the launcher holds, the refusals, and the choice of a file in an archive |
| `premiere_extensions.sh` | extension, UXP and VST3 packages installed in place, refused, listed, removed and restored; the check for PlayerDebugMode and Adobe's list of UXP plug-ins |
| `nuxlink.sh` | the Premiere and After Effects panels on stand-ins for Adobe's objects (needs Node.js) |
| `nuxlink_blender.sh` | the add-on in a real Blender: timing, order and colors of a rendered job, stopped renders, bad jobs, adding and removing it (needs Blender 4.2 or newer and FFmpeg; `BLENDER=` picks the program) |
| `setup_media.sh` | the run of Adobe's setup |
| `menu_entry.sh` | the installer's menu step, upgrade from the hidden plug-in entry, MIME types and desktop shortcut |
| `file_menus.sh` | action files, argument quoting, language changes, existing user actions and cleanup in temporary XDG directories. Uses GIO and GLib when available, stand-ins for file manager APIs and optionally Lua for the Yazi plug-in. |
| `uninstall.sh` | `scripts/uninstall.sh` on a made-up installation in a temporary home folder: what it removes, the files it moves out of the prefix first, that it leaves the targets of the prefix's links and other programs' entries alone, and its refusals (with a stand-in for `sudo`) |
| `start_project.sh` | the launcher up to the start of Wine, with a stand-in for Wine |
| `display_mode.sh` | the display driver that the launcher takes (`PRNUX_DISPLAY`), and the helpers it loads with each |
| `cpu_latency.sh` | the timer slack and the idle-state request that Premiere's processes get (`PRNUX_TIMER_SLACK_NS`, `PRNUX_CPU_WAKE_US`) |
| `oom_policy.sh` | Premiere's scope with `OOMPolicy=continue`, and without it where systemd does not take it, with stand-ins for Wine and `systemd-run` |
| `playback_video.sh` | H.264 and HEVC frame order, rapid cuts, reverse seeks, padded rows, the pixels of the conversion against libswscale, decoder fallback and the memory limit through 8K. CI runs with FFmpeg software decoding. Use `TEST_NVDEC=1 bash tests/playback_video.sh` for both NVIDIA decode paths and `TEST_VAAPI=1 bash tests/playback_video.sh` for the VAAPI path on AMD and Intel GPUs ([details](../playback/README.md#test-the-reader)). |
| `playback_report.sh` | `scripts/playback_report.py` on a stand-in process: it finds the process by name, puts a busy thread's CPU time on that thread, and writes the whole report to its file, also when what it prints into closes early |
| `thread_hints.sh` | the thread hints, on a stand-in process whose threads have Premiere's names |
| `locale_fix.sh` | the locale that Premiere gets |
| `dark_menu.sh` | the colors that the launcher gives the prefix (`scripts/dark_menu.py`), with a visual style and without one |
| `audio_setup.sh` | the look-up of a sound server that answers |
| `prepare_media.sh` | the editing copies and their key frames, sound alone, subtitles and pictures, and the job folder of *Import* (needs FFmpeg with libx264) |
| `media_mounts.sh`, `media_view.sh`, `media_drop.sh` | the media folders of a sandbox, the media view and that it lists every type that Premiere or `prepare_media.py` takes (needs FUSE 3), conversion on drop |
| `mask_cache.sh` | the Object Mask cache |
| `x11_drop.sh` | the drop library, against stand-ins for Wine's `win32u.so` and `libX11.so.6`, also the mending of file lists with LF line ends |
| `menu_fix.sh` | the menu library, against stand-ins for Wine's `win32u.so` and `ntdll.so`: which system call it replaces, that an open submenu is destroyed without the lock held, and tables it leaves alone |
| `screen_read.sh` | the drop library's reads of the screen, on a virtual X server (needs Xvfb and the headers of libX11): a copy of the root window gets the windows on it, the upper one where two overlap, and a window in a frame of 32 bits |
| `frame_buffers.sh` | the frame library, against stand-ins for `libcuda.so.1`, `nvcuda.dll`, `libEGL` and `win32u.so`: which buffers come back and when, and which uploads take a buffer object |
| `vk_present.sh` | Vulkan layer build and loading, shared deadlines, independent waits and recovery using real X DAMAGE notifications on Xvfb |
| `premiere_panels.sh` | popup pixel checks, window ownership and stacking on Xvfb |
| `opencl_renderer.sh` | the OpenCL shim's change to program sources, and `opencl_queue.py` on a copy of the runner's `opencl.dll` |
| `project_renderer.sh` | the OpenCL renderer in made-up projects: plain and gzip files, damaged ones, the backup |
| `wine_speed.sh [wine-11.17.tar.xz]` | `wine-speed/`: the pinned hashes, the installer's step, the patched gdiplus functions next to the original ones, that every patch applies (the two of the file dialog too), the file lists of the Wayland driver's drops (`check/uricheck.c`), and `scripts/window_text.py` on a copy of the runner's `user32.dll` |

`wine-speed/check/` has programs that run under Wine: `gdipdiff.sh` compares every result of the patched `gdiplus.dll`
with the runner's own, `gdipbench.sh` times text and images as an interface draws them, and `avclock.sh` shows the
sound clock and where a tone broke up (`ARGS="mme 3 10 10; mme 2 5 10"` tries several queues).
`scripts/font_cache.py --show` tells how many unused fonts a `win32u.so` keeps, and `scripts/window_text.py --show`
whether a `user32.dll` has the change to `GetWindowTextA` ("fixed" or "stock").

## Logs and debugging

- `~/.local/share/premierenux/scripts/doctor.sh` prints what a bug report needs, and changes nothing.
- Logs are in `~/.local/share/premierenux/logs/`: `install_*.log`, and a folder for each start of Premiere
  (`premiere_*/`) with Wine's output (`err.log`, `out.log`) and the launcher's own logs (`audio.log`, `latency.log`,
  `present.log`, `priority.log`, `sync.log`, `settings.log`, `extensions.log`, ...).
- `PRNUX_WINEDEBUG=+seh`, or other Wine debug channels, works with `launch_premiere.sh`.
