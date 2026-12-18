#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Wine's file dialog (wine-speed/comdlg32-import.patch) runs this with a job folder when Premiere's Import gets files
# that Premiere does not import itself; prepare_media.py makes their editing copies (docs/media.md).
exec python3 -I "$(dirname -- "$0")/prepare_media.py" --import "$1"
