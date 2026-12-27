#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Wine's file dialog (wine-speed/comdlg32-import.patch) runs this with a job folder when Premiere's Import gets files
# that Premiere does not import itself; prepare_media.py makes their editing copies (docs/media.md).
here=${0%/*}
if [ "$here" = "$0" ]; then here=.; fi
helper="$here/../lib/premierenux-import"
if [ "${PRNUX_NATIVE_MEDIA:-1}" = 1 ] && [ -x "$helper" ] && [ ! "$here/prepare_media.py" -nt "$helper" ]; then
    "$helper" "$1" && exit 0
fi
exec python3 -I "$here/prepare_media.py" --import "$1"
