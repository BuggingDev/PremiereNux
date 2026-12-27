#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Prepare a launch in one interpreter. Only the Import filter goes to stdout."""
from contextlib import contextmanager, redirect_stdout, redirect_stderr
import os
from pathlib import Path
import sys
import traceback

sys.path.insert(0, str(Path(__file__).resolve().parent))


@contextmanager
def step(log):
    # A broken third-party extension must not disable the other launch steps.
    with log.open("a", encoding="utf-8") as stream, redirect_stdout(stream), redirect_stderr(stream):
        try:
            yield
        except Exception:
            traceback.print_exc()


def prepare(logs, user, latency):
    env = os.environ
    prefix = Path(env["WINEPREFIX"])
    extensions = (env.get("PRNUX_EXT_CHECK") or "1") == "1"
    menus = (env.get("PRNUX_DARK_MENU") or "1") == "1"
    registry = ""
    if extensions or menus:
        try:
            registry = (prefix / "user.reg").read_text(encoding="utf-8", errors="replace")
        except OSError:
            pass

    version = None
    if extensions:
        with step(logs / "extensions.log"):
            import premiere_extensions as ext
            px = ext.Prefix(prefix, env["PP_DIR"])
            version = px.version
            cache = Path(env["PRNUX_HOME"]) / "cache"
            try:
                cache.mkdir(exist_ok=True, parents=True)
            except OSError as exc:
                # The cache is optional even on a read-only installation.
                print(exc)
            lines, wrote = ext.check_cached(px, logs / "cep.tmp", cache / "extensions.json", registry)
            if wrote:
                (logs / "cep.tmp").replace(logs / "cep.reg")
            print("\n".join(lines) if lines else "extensions: none apart from Premiere's own")

    if menus:
        with step(logs / "menu.log"):
            import dark_menu
            changes = dark_menu.changes(registry)
            if changes:
                (logs / "menu.tmp").write_bytes(changes.replace("\n", "\r\n").encode("utf-8"))
                (logs / "menu.tmp").replace(logs / "menu.reg")

    with step(logs / "settings.log"):
        import premiere_settings
        if version is None:
            import premiere_extensions as ext
            version = ext.premiere_version(env["PP_DIR"])
        premiere_settings.apply(user, "%d.0" % version[0] if version else "", latency)

    if env.get("PRNUX_IMPORT_CONVERT") != "0":
        import prepare_media
        print(";".join(sorted(prepare_media.DIALOG)))


if __name__ == "__main__":
    prepare(Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]))
