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

if sys.argv[1:] == ["formats"]:
    assert prepare_media.INPUT[:3] == ["-protocol_whitelist", "file", "-format_whitelist"]
    print("static const char formats[] = %s;" % json.dumps(prepare_media.INPUT[3]))
    sys.exit(0)

if sys.argv[1:] == ["media"]:
    for name, types in (("kinds", prepare_media.KINDS), ("native", prepare_media.NATIVE),
                        ("pictures", prepare_media.NATIVE_PICTURE)):
        print("static __attribute__((unused)) const char *const %s[] = {%s, NULL};" %
              (name, ", ".join(map(json.dumps, sorted(types)))))
    sys.exit(0)


def table(name, pairs):
    print("static const struct pair " + name + "[] = {")
    for key, value in pairs:
        print("    {%s, %s}," % (json.dumps(key), json.dumps(value)))
    print("};")

table("colors", dark_menu.COLORS.items())
table("database", ((key, value) for key, value, _ in settings.DEBUG))
table("buffer_on", ((key, value) for key, value, _ in settings.PLAYBACK_BUFFER))
table("buffer_off", ((key, default) for key, _, default in settings.PLAYBACK_BUFFER))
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
