#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Wine's file dialog (wine-speed/comdlg32-import.patch) runs this with a job folder when more than one preset file is
# chosen in Premiere's Import Presets; join_presets.py makes one file of them (docs/media.md).
exec python3 -I "$(dirname -- "$0")/join_presets.py" --import "$1"
