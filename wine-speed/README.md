<!-- SPDX-License-Identifier: LGPL-2.1-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# wine-speed

Ten files of Wine 11.17, built from Wine's source with the patches in this folder. `install.sh` puts each one into
the installer's own Wine runner in place of the runner's file, only when both have the SHA-256 that `install.sh` knows,
and keeps the runner's own files in `backups/runner-stock/` of the install folder. `./install.sh --stock-wine` keeps,
or puts back, the runner's own files. What the files change and how it was measured:
[docs/performance.md](../docs/performance.md) and [docs/how-it-works.md](../docs/how-it-works.md).

| File | Wine source | Patches of this folder | What they change | Pin in `install.sh` |
|---|---|---|---|---|
| `gdiplus.dll` | `dlls/gdiplus` | `gdiplus-fast`, `gdiplus-text`, `gdiplus-flush`, `gdiplus-draw`, `gdiplus-labels`, `gdiplus-timeline`, `gdiplus-fonts`, `gdiplus-fontlist` | faster regions, fills, text, images and font lookups, with the same results; a thread that hands what GDI drew to the screen every 2 ms (the launcher sets 1 ms) | `GDIPLUS_SHA` |
| `winmm.dll` | `dlls/winmm` | `winmm-clock` | the playing position by the audio clock, and buffers handed on and given back as the sound plays | `WINMM_SHA` |
| `winepulse.so` | `dlls/winepulse.drv` | `winepulse-clock` | an even clock for sound that plays through PulseAudio or PipeWire | `WINEPULSE_SHA` |
| `comdlg32.dll` | `dlls/comdlg32` | `comdlg32-state`, `comdlg32-import` | controls that a program adds to the file dialog look enabled or disabled as they are; the dialog opens large, answers at once to a selection of many files, has buttons for your folders and a path box, opens where a file was chosen the last time, can hand Premiere editing copies of files that it does not import, and joins the preset files chosen in *Import Presets* into one | `COMDLG32_SHA` |
| `winewayland.so` | `dlls/winewayland.drv` | `winewayland-dnd`, `winewayland-frame` | drops and files on the clipboard on Wine's Wayland driver, and window frames drawn by the compositor | `WINEWAYLAND_SHA` |
| `dxgi.dll`, `dcomp.dll` | `dlls/dxgi`, `dlls/dcomp` | `dxgi-composition` | composition swapchains and a DirectComposition device for Wine's own Direct3D, for a program that draws with Direct2D through them (Mister Horse Product Manager, which takes them in place of DXVK's alone); DXVK programs, Premiere among them, do not load them | `DXGI_SHA`, `DCOMP_SHA` |
| `mlang.dll` | `dlls/mlang` | `mlang-font` | a font for each text that Premiere draws, without opening the system's fonts one by one | `MLANG_SHA` |
| `ucrtbase.dll` | `dlls/ucrtbase` (from `dlls/msvcrt`) | `ucrtbase-locale`, `ucrtbase-strlen` | the C library: a thread can read a number while another one changes the locale, which ended some starts of Premiere; `strlen` and `wcslen` read eight bytes at a time | `UCRTBASE_SHA` |
| `winex11.so` | `dlls/winex11.drv` | `winex11-alpha`, `winex11-splash`, `winex11-focus` | keeps Premiere from requesting activation in the background. OpenGL window formats with alpha on Wine's X11 driver with EGL, which NVIDIA's EGL gives only with a 32-bit X visual (BCC Title Studio's Composite view needs one); a question that a program asks while it starts opens above its splash screen, not hidden under it | `WINEX11_SHA` |

- `staging/` holds the patches of wine-staging 11.17 that the TkG staging runner has for gdiplus, winmm, comdlg32,
  winepulse and Wine's X11 driver (`winex11-Window_Style`, `wintab32-improvements`), so that the files of this folder
  keep what the runner's own have; `build.sh` applies them before the patches of this folder.
- `build.sh` builds the ten files from the source of Wine 11.17, downloaded from dl.winehq.org and checked by
  SHA-256, and prints their SHA-256. `./install.sh --build-wine-speed` builds them on your machine in place of the
  shipped ones.
- `glibc-compat.h` keeps the three Linux files, `winepulse.so`, `winewayland.so` and `winex11.so`, loadable where the runner's own
  libraries load, also with an older glibc than the one they were built with.
- `check/` holds the checks. Under Wine, `gdipdiff.sh` runs the changed GDI+ functions with the original and the
  patched `gdiplus.dll` and compares every result, `gdipbench.sh` times text and images with each,
  `fontlist.sh` checks that one unreadable font does not take the font list away, `locale.sh` reads numbers while
  another thread changes the locale, and `avclock.sh` shows the sound clock
  that a video player sees. Run `bash wine-speed/check/focus.sh /path/to/runner` with the patched runner,
  Xvfb, xauth and python-xlib to check background activation and switching back in an isolated Wine prefix.
  Without Wine, `tests/wine_speed.sh` runs the changed region and pixel
  functions next to the original ones (`gdipcheck.c`) and checks the file lists of the Wayland driver's drops
  (`uricheck.c`) ([docs/development.md](../docs/development.md#tests)).

## Checking them

```sh
tools/verify-binaries.sh --no-build   # the pins of install.sh, and no other binary file in git
tools/verify-binaries.sh              # also builds the files again from source and compares them byte for byte
```

A rebuild gives the same bytes only with the same compilers. The shipped files came out byte for byte the same from a
rebuild with GCC 16.2.1, clang and LLD 23.1.7, binutils 2.47, glibc 2.44 and wayland-scanner 1.26.0
([docs/system-changes.md](../docs/system-changes.md#compiled-files-in-the-repository)). The GitHub workflow
`wine-speed.yml` runs `tests/wine_speed.sh` with Wine's source when this folder, that test or `install.sh` changes:
every patch applies, the patched gdiplus functions give the same results as the original ones, and the file lists of
the drops are right.

The installer changes two more files of the runner, with scripts and only when each has the SHA-256 that `install.sh`
expects: `win32u.so` keeps 64 unused fonts in place of 10 (`scripts/font_cache.py`), and `user32.dll` gets the change
to `GetWindowTextA` that Sapphire's Preset Browser needs (`scripts/window_text.py`). `--stock-wine` puts those back
too.

These files and patches are under the GNU LGPL, version 2.1 or later, as Wine is
([LICENSE-LGPL-2.1.txt](LICENSE-LGPL-2.1.txt)).
