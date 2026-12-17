#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Premiere's menu bar (File, Edit, Clip, ...) is a Windows menu that Wine draws with the system colors of the prefix:
a white or light grey band over Premiere's dark interface, and drop-down menus with white raised edges. This gives the
menus Premiere's dark grey (the colors Menu, MenuBar, MenuText and MenuHilight of HKCU\\Control Panel\\Colors) and
turns on flat menus (bit 0x02 of byte 2 of UserPreferencesMask, SPI_SETFLATMENU), which have a thin grey frame in
place of the raised edges. Window and WindowText follow: a window that Premiere leaves for Windows to fill takes the
window color, white by default, and showed as a white strip of 7 pixels under the Program monitor's frame; it gets the
grey of Premiere's panels (29 29 29), and the text of lists and text fields in Windows' own dialogs turns light. Buttons
and dialog backgrounds stay as they are.

    dark_menu.py USER_REG OUT_REG

Reads the prefix's user.reg and writes OUT_REG, a file for `wine regedit /s`, when something differs; exit status 0
when it wrote one, 1 when user.reg has the colors already, 2 on an error."""
import re
import sys

COLORS = {
    "Menu": "30 30 30",
    "MenuBar": "30 30 30",
    "MenuText": "220 220 220",
    "MenuHilight": "62 62 62",
    "Window": "29 29 29",
    "WindowText": "220 220 220",
}
# Wine's default UserPreferencesMask (dlls/win32u/sysparams.c)
DEFAULT_MASK = [0x10, 0x00, 0x00, 0x80, 0x12, 0x00, 0x00, 0x00]
FLAT_BYTE, FLAT_BIT = 2, 0x02


def section(text, name):
    """The value lines of a key of user.reg (its name as user.reg writes it, with doubled backslashes)."""
    m = re.search(r"^\[" + re.escape(name) + r"\][^\n]*\n(.*?)(?:\n\n|\Z)", text, re.M | re.S)
    return m.group(1) if m else ""


def value(lines, name):
    m = re.search(r'^"' + re.escape(name) + r'"=(.*)$', lines, re.M)
    return m.group(1) if m else None


def main():
    if len(sys.argv) != 3:
        print(__doc__.strip().split("\n\n")[1], file=sys.stderr)
        return 2
    try:
        with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        text = ""
    colors = section(text, "Control Panel\\\\Colors")
    desktop = section(text, "Control Panel\\\\Desktop")

    mask = DEFAULT_MASK[:]
    raw = value(desktop, "UserPreferencesMask")
    if raw and raw.startswith("hex:"):
        try:
            got = [int(b, 16) for b in raw[4:].replace("\\", "").split(",") if b.strip()]
            if len(got) >= FLAT_BYTE + 1:
                mask = got
        except ValueError:
            pass
    flat = bool(mask[FLAT_BYTE] & FLAT_BIT)
    same = flat and all(value(colors, k) == '"%s"' % v for k, v in COLORS.items())
    if same:
        return 1
    mask[FLAT_BYTE] |= FLAT_BIT
    out = ["Windows Registry Editor Version 5.00", "", "[HKEY_CURRENT_USER\\Control Panel\\Colors]"]
    out += ['"%s"="%s"' % kv for kv in COLORS.items()]
    out += ["", "[HKEY_CURRENT_USER\\Control Panel\\Desktop]",
            '"UserPreferencesMask"=hex:' + ",".join("%02x" % b for b in mask), ""]
    with open(sys.argv[2], "w", encoding="utf-8", newline="\r\n") as f:
        f.write("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
