#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Add NuxLink to Blender 4.2 or newer, so it opens clips sent by the NuxLink panel of Premiere.

The add-on stays in this checkout and Blender gets a link to it, so updates arrive with `git pull`.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

ADDON = Path(__file__).resolve().parents[1] / "nuxlink/blender"
MODULE = "bl_ext.user_default.nuxlink"
FLATPAK = "org.blender.Blender"


def find(program):
    """The command that starts Blender."""
    if program:
        path = Path(program).expanduser()
        if path.is_dir():
            path /= "blender"
        if not (path.is_file() and os.access(path, os.X_OK)):
            raise ValueError(f"no Blender program at {path}")
        return [str(path)]
    if shutil.which("blender"):
        return ["blender"]
    if shutil.which("flatpak") and subprocess.run(["flatpak", "info", FLATPAK], stdout=subprocess.DEVNULL,
                                                  stderr=subprocess.DEVNULL).returncode == 0:
        return ["flatpak", "run", FLATPAK]
    steam = Path.home() / ".local/share/Steam/steamapps/common/Blender/blender"
    if os.access(steam, os.X_OK):
        return [str(steam)]
    raise ValueError("Blender was not found. Install it, or give its program with --blender.")


def is_open():
    """Another Blender with the same settings. On its way out it would save over the change."""
    key = b"BLENDER_USER_RESOURCES="
    ours = os.fsencode(os.environ.get("BLENDER_USER_RESOURCES", ""))
    for process in Path("/proc").glob("[0-9]*"):
        try:
            if (process / "comm").read_text().strip() != "blender":
                continue
            values = (process / "environ").read_bytes().split(b"\0")
        except OSError:
            continue  # It ended, or belongs to someone else.
        if next((v[len(key):] for v in values if v.startswith(key)), b"") == ours:
            return True
    return False


# The start picture would cover the clips. The setting itself stays as it was.
OPEN = """
import bpy
view = bpy.context.preferences.view
splash, view.show_splash = view.show_splash, False
def later():
    view.show_splash = splash
    bpy.ops.nuxlink.open(job={job!r})
bpy.app.timers.register(later, first_interval=0.5)
"""


def inside(action):
    """Runs in Blender, which knows the folder of its own version."""
    import addon_utils
    import bpy
    if bpy.app.version < (4, 2, 0):
        raise ValueError(f"NuxLink needs Blender 4.2 or newer, this is {bpy.app.version_string}")
    folder = Path(bpy.utils.user_resource("EXTENSIONS", path="user_default", create=True))
    link = folder / "nuxlink"
    if link.exists() and not link.is_symlink():
        raise ValueError(f"will not overwrite {link}")
    if action == "remove":
        addon_utils.disable(MODULE, default_set=True)
        link.unlink(missing_ok=True)
    else:
        if link.is_symlink():
            link.unlink()
        link.symlink_to(ADDON, target_is_directory=True)
        failed = []
        if addon_utils.enable(MODULE, default_set=True, handle_error=failed.append) is None:
            link.unlink()
            raise ValueError(f"Blender did not load the add-on: {failed[0] if failed else 'unknown reason'}")
    if "FINISHED" not in bpy.ops.wm.save_userpref():
        raise ValueError("Blender did not save its preferences")
    print(f"NUXLINK-OK {'Removed from' if action == 'remove' else 'Ready in'} Blender {bpy.app.version_string}")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--blender", help="the Blender program or its folder; found by itself when it is installed")
    action = cli.add_mutually_exclusive_group()
    action.add_argument("--remove", action="store_true", help="take the add-on out; jobs, renders and projects stay")
    action.add_argument("--open", metavar="JOB", help="start Blender with the clips of a job")
    args = cli.parse_args()
    command = find(args.blender)
    if args.open:
        if not args.open.replace("-", "").isalnum():
            raise ValueError("invalid job")
        os.execvp(command[0], [*command, "--python-expr", OPEN.format(job=args.open)])
    if is_open():
        raise ValueError("close Blender first")
    run = subprocess.run([*command, "-noaudio", "--background", "--python-exit-code", "3", "--python",
                          str(Path(__file__).resolve()), "--", "remove" if args.remove else "add"],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    done = [line for line in run.stdout.splitlines() if line.startswith("NUXLINK-OK ")]
    if run.returncode or not done:
        raise ValueError("Blender could not change its add-ons:\n" + "\n".join(run.stdout.splitlines()[-12:]))
    print(done[0].removeprefix("NUXLINK-OK "))
    if not args.remove:
        print("In Blender press N in the 3D view or the sequencer and open the NuxLink tab.")


if __name__ == "__main__":
    if "bpy" in sys.modules:
        inside(sys.argv[-1])
    else:
        try:
            main()
        except (OSError, ValueError) as error:
            sys.exit(f"NuxLink: {error}")
