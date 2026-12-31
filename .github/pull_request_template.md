<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
## What it changes, and why

## How it was checked

<!-- With Premiere: its version, the distribution and desktop, the GPU and its driver. Say what was not checked. -->

- [ ] `for t in tests/*.sh; do bash "$t" || echo "FAILED: $t"; done` passes (say what the tests skipped)
- [ ] New files start with their SPDX line (`LGPL-2.1-or-later` in `winrt-json/`, `x11-drop/`, `frame-buffers/`, `image-maps/`, `menu-fix/`, `vk-present/` and
      `wine-speed/`, `GPL-3.0-or-later` elsewhere)
- [ ] A new setting has a switch and a line in the README's settings table
- [ ] Numbers in the documentation say how they were measured
- [ ] A changed prebuilt file: its new SHA-256 in `install.sh`, `tools/verify-binaries.sh` passes, and the commit
      message names the compiler versions
- [ ] No Adobe or Microsoft files

The rules behind these points: [CONTRIBUTING.md](https://github.com/BuggingDev/PremiereNux/blob/main/CONTRIBUTING.md).
