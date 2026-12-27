#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the native launcher's comparison tables from the repair routines."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import dark_menu
import premiere_settings as settings
import prepare_media

def table(name, pairs):
    print("static const struct pair " + name + "[] = {")
    for key, value in pairs:
        print("    {%s, %s}," % (json.dumps(key), json.dumps(value)))
    print("};")

table("colors", dark_menu.COLORS.items())
table("database", ((key, value) for key, value, _ in settings.DEBUG))
mask = dark_menu.DEFAULT_MASK[:]
mask[dark_menu.FLAT_BYTE] |= dark_menu.FLAT_BIT
for key, value in {
    "flat_mask": "hex:" + ",".join("%02x" % byte for byte in mask),
    "button_light": dark_menu.BUTTON_TEXT[False],
    "button_dark": dark_menu.BUTTON_TEXT[True],
    "gpu_ui": settings.GPU_UI,
    "audio_tag": settings.AUDIO,
    "import_types": ";".join(sorted(prepare_media.DIALOG)),
}.items():
    print("static const char %s[] = %s;" % (key, json.dumps(value)))
