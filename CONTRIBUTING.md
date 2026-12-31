<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# Contributing

Bug reports, results from other hardware and distributions, and fixes are welcome. Issues and pull requests follow
the [code of conduct](CODE_OF_CONDUCT.md).

## Reporting a problem

Open an issue with the bug report form. It asks for the output of `doctor.sh`, which says most of what is needed:
`~/.local/share/premierenux/scripts/doctor.sh` changes nothing and prints the installation, Wine, the graphics stack,
the sound server and the last run. Logs are in `~/.local/share/premierenux/logs/`. Report security problems privately,
as [SECURITY.md](SECURITY.md) describes.

PremiereNux was measured on one machine. A result from yours, working or not, goes into the *Result on my system* form,
which asks for the same output.

## Running the tests

The tests need neither Premiere nor a Wine prefix. Run all of them from the repository:

```sh
for t in tests/*.sh; do bash "$t" || echo "FAILED: $t"; done
```

(`bash tests/*.sh` would run only the first one.) Each test says what it skipped for lack of a tool. Most need
`python3`; the others need, for their full run:

| Tool | Tests |
|---|---|
| a C compiler | `x11_drop.sh`, `monitor_strip.sh`, `media_drop.sh`, `vk_present.sh`, `screen_read.sh`, parts of `wine_speed.sh` |
| python-xlib, Xvfb and the headers of libxcb | `premiere_panels.sh`, the worker of `media_drop.sh` |
| Xvfb and the headers of libX11 | `screen_read.sh` |
| the headers of zlib | `project_renderer.sh` |
| FFmpeg with libx264 | `prepare_media.sh` |
| 7-Zip (`7zz` or `7z`) | the archive parts of `install_plugin.sh` and `premiere_extensions.sh` |
| a working `bwrap` | `media_mounts.sh` |
| FUSE 3 (`fusermount3`, its development files, `/dev/fuse`) | `media_view.sh` |
| the Wine 11.17 source tarball | the patch checks of `wine_speed.sh`: `bash tests/wine_speed.sh wine-11.17.tar.xz` |

[docs/development.md](docs/development.md#tests) says what each test checks. Two GitHub workflows run on pushes and
pull requests: `.github/workflows/tests.yml` runs shellcheck (errors fail the run, warnings are listed), a syntax check
of every Python file, `tools/verify-binaries.sh --no-build` and every test on Ubuntu, and
`.github/workflows/wine-speed.yml` runs `tests/wine_speed.sh` with Wine's source when `wine-speed/`, its test or
`install.sh` changed.

Run Python with `-B` (or `-I`, as the launcher does) when you try a script by hand, so that no `__pycache__` folder
ends up in the repository.

## Style

- Shell scripts are Bash (`#!/bin/bash`, `set -u` or `set -eu`), Python scripts need only Python 3's standard library
  (python-xlib only for tests and `playback_report.py`). C code builds without warnings with `-Wall -Wextra` (`vk_present.sh`
  and `monitor_strip.sh` build with `-Werror`).
- Four spaces to indent, no tabs, and lines of up to 120 columns where it can be done (tables and long commands are
  the exception).
- A new file starts with its SPDX line and `Copyright (C) 2026 PremiereNux contributors`: `GPL-3.0-or-later` for the
  installer, the scripts and the tests; `LGPL-2.1-or-later` in `winrt-json/`, `x11-drop/`, `frame-buffers/`, `image-maps/`,
  `menu-fix/`, `vk-present/` and `wine-speed/`, whose code derives from Wine or is loaded into it.
- Comments say why something is done, and what goes wrong without it.
- A setting gets a switch (`PRNUX_...=0` and the like) when it changes how Premiere runs, and a line in the README's
  settings table.
- The documentation gives numbers only with how they were measured (the hardware, the program, the runs), and says
  so when something was not checked.
- No Adobe or Microsoft files in the repository: the installer copies them from the user's own installation.

A pull request opens with a checklist of these points (`.github/pull_request_template.md`).

## Changing a prebuilt file

The repository holds eleven compiled files (`wine-speed/*.dll`, `wine-speed/*.so`, `winrt-json/premierenux_json.dll`);
nothing else in it may be binary except the screenshots, and `tools/verify-binaries.sh` fails on any other.

1. Change the patch or the source, and build: `wine-speed/build.sh` (with `WORK=DIR` to keep Wine's source) or
   `winrt-json/build.sh`. Both print the SHA-256 of what they built.
2. Put the new hashes into `install.sh` (`GDIPLUS_SHA`, `WINMM_SHA`, `COMDLG32_SHA`, `WINEPULSE_SHA`,
   `WINEWAYLAND_SHA`, `WINEX11_SHA`, `SHIM_SHA`).
3. Run `tools/verify-binaries.sh` and `bash tests/wine_speed.sh <wine-11.17.tar.xz>`.
4. Name the compiler versions in the commit message (the script prints them), so that others can build the same bytes.

## Licence of contributions

A contribution is under the licence of the files that it changes: the GNU GPL, version 3 or later, for most of the
repository, and the GNU LGPL, version 2.1 or later, for `winrt-json/`, `x11-drop/`, `frame-buffers/`,
`image-maps/`, `menu-fix/`, `vk-present/` and `wine-speed/`
([LICENSE](LICENSE), [wine-speed/LICENSE-LGPL-2.1.txt](wine-speed/LICENSE-LGPL-2.1.txt), [NOTICE](NOTICE)).
