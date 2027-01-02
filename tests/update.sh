#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise the updater on a disposable installation, including failed builds and writes.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PRNUX_CONFIG="$tmp/config" PRNUX_HOME="$tmp/Özel kurulum" WINEPREFIX="$tmp/prefix"
export WINE_BIN_DIR="$tmp/runner/bin"
printf 'PRNUX_DISABLE_CUDA=0\n' > "$PRNUX_CONFIG"
mkdir -p "$WINEPREFIX" "$PRNUX_HOME/scripts"
echo registry > "$WINEPREFIX/system.reg"
launcher="$PRNUX_HOME/scripts/launch_premiere.sh"
echo original > "$launcher"
echo personal > "$PRNUX_HOME/scripts/extra.py"
echo old > "$PRNUX_HOME/scripts/media_drop.py"
./update.sh --dry-run --scripts-only | grep -q 'Would update'
[ ! -e "$WINEPREFIX.plugins.lock" ]
grep -qx original "$launcher"
if [ "$EUID" = 0 ]; then
    echo "update: dry run passed, installation requires an ordinary user"
    exit 0
fi
expect_failure() {
    if ./update.sh "$@" >"$tmp/output" 2>&1; then echo "unexpected update success"; exit 1; fi
    grep -qx original "$launcher"
}
exec {lock}>>"$WINEPREFIX.plugins.lock"
flock -s "$lock"
expect_failure --scripts-only
grep -q 'close Premiere' "$tmp/output"
flock -u "$lock"
ln -s "$tmp/config" "$PRNUX_HOME/scripts/uninstall.sh"
expect_failure --scripts-only
grep -q 'regular file' "$tmp/output"
unlink "$PRNUX_HOME/scripts/uninstall.sh"
CC=/bin/false expect_failure
[ -e "$PRNUX_HOME/scripts/media_drop.py" ]
[ ! -e "$PRNUX_HOME/scripts/common.sh" ]
./update.sh --scripts-only >/dev/null
cmp scripts/launch_premiere.sh "$launcher"
[ -x "$launcher" ] && [ ! -e "$PRNUX_HOME/lib" ] && [ ! -e "$PRNUX_HOME/scripts/media_drop.py" ]
./update.sh --scripts-only | grep -q 'Already up to date'
if command -v cc >/dev/null; then
    ./update.sh >/dev/null
    [ -x "$PRNUX_HOME/lib/premierenux-latency" ]
    [ -s "$PRNUX_HOME/lib/premierenux_drop.so" ]
    [ -s "$PRNUX_HOME/lib/premierenux_frames.so" ]
    [ -s "$PRNUX_HOME/lib/premierenux_present.so" ]
    [ -s "$PRNUX_HOME/lib/premierenux_images.so" ]
    [ -s "$PRNUX_HOME/lib/premierenux_menus.so" ]
    [ -x "$PRNUX_HOME/lib/premierenux-images" ]
    if pkg-config --exists json-c 2>/dev/null; then
        [ -x "$PRNUX_HOME/lib/premierenux-prepare" ]
    fi
    if pkg-config --exists libpulse 2>/dev/null; then
        [ -x "$PRNUX_HOME/lib/premierenux-audio" ]
    fi
    [ -x "$PRNUX_HOME/lib/premierenux-fonts" ]
    [ -x "$PRNUX_HOME/lib/premierenux-import" ]
    if pkg-config --exists zlib 2>/dev/null; then
        [ -x "$PRNUX_HOME/lib/premierenux-renderer" ]
    fi
    if pkg-config --exists libavformat libavcodec libavutil json-c 2>/dev/null; then
        [ -x "$PRNUX_HOME/lib/premierenux-probe" ]
    fi
    if pkg-config --exists xcb 2>/dev/null; then
        [ -x "$PRNUX_HOME/lib/premierenux-panels" ]
        [ -x "$PRNUX_HOME/lib/premierenux-media" ]
    fi
    python3 -I - "$PRNUX_HOME" <<'PY'
import json, sys
from pathlib import Path
home = Path(sys.argv[1])
layer = json.loads((home / "share/vulkan/implicit_layer.d/premierenux_present.json").read_text())
assert Path(layer["layer"]["library_path"]) == home / "lib/premierenux_present.so"
PY
fi
grep -qx personal "$PRNUX_HOME/scripts/extra.py"
grep -qx 'PRNUX_DISABLE_CUDA=0' "$PRNUX_CONFIG"
grep -qx registry "$WINEPREFIX/system.reg"
[ ! -e "$WINEPREFIX/drive_c" ]
python3 -IB - "$tmp" <<'PY'
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path.cwd()))
from tools import update

home = Path(sys.argv[1]) / "drawing"
dll = home / "runner/lib/wine/x86_64-windows/gdiplus.dll"
dll.parent.mkdir(parents=True)
dll.write_bytes(b"custom")
dll.chmod(0o644)
with patch.dict(update.os.environ, WINE_BIN_DIR=str(home / "runner/bin")):
    assert not list(update.drawing_library(home))
    with patch.object(update, "PREVIOUS_GDIPLUS", {update.sha256(b"custom").hexdigest()}):
        changes = list(update.drawing_library(home))
        assert changes == [(dll, Path("wine-speed/gdiplus.dll").read_bytes(), 0o644)]
        with patch.object(update, "ROOT", home):
            (home / "wine-speed").mkdir()
            (home / "wine-speed/gdiplus.dll").write_bytes(b"wrong")
            (home / "install.sh").write_text("GDIPLUS_SHA=bad")
            try:
                list(update.drawing_library(home))
            except ValueError:
                pass
            else:
                raise AssertionError("accepted a modified build")
    # A runner with our GDI+ build takes the font mapping build and keeps its own.
    dll.write_bytes(Path("wine-speed/gdiplus.dll").read_bytes())
    font = dll.with_name("mlang.dll")
    font.write_bytes(b"stock")
    font.chmod(0o644)
    assert not list(update.drawing_library(home))
    with patch.object(update, "STOCK_MLANG", update.sha256(b"stock").hexdigest()):
        assert list(update.drawing_library(home)) == [
            (home / "backups/runner-stock/mlang.dll", b"stock", 0o644),
            (font, Path("wine-speed/mlang.dll").read_bytes(), 0o644)]
    # The same for the C library.
    library = dll.with_name("ucrtbase.dll")
    library.write_bytes(b"stock")
    library.chmod(0o644)
    assert not list(update.drawing_library(home))
    with patch.object(update, "STOCK_UCRTBASE", update.sha256(b"stock").hexdigest()):
        assert list(update.drawing_library(home)) == [
            (home / "backups/runner-stock/ucrtbase.dll", b"stock", 0o644),
            (library, Path("wine-speed/ucrtbase.dll").read_bytes(), 0o644)]
    # So does our earlier build of the X11 driver, and no other one.
    driver = home / "runner/lib/wine/x86_64-unix/winex11.so"
    driver.parent.mkdir()
    driver.write_bytes(b"earlier")
    driver.chmod(0o755)
    assert not list(update.drawing_library(home))
    with patch.object(update, "PREVIOUS_WINEX11", {update.sha256(b"earlier").hexdigest()}):
        assert list(update.drawing_library(home)) == [(driver, Path("wine-speed/winex11.so").read_bytes(), 0o755)]
    dll.write_bytes(b"custom")
    with patch.object(update, "PREVIOUS_GDIPLUS", {update.sha256(b"custom").hexdigest()}):
        dll.rename(dll.with_suffix(".original"))
        dll.symlink_to(dll.with_suffix(".original"))
        assert not list(update.drawing_library(home))

# Our earlier NukeAV build moves to the current one, from the saved original.
prefix = Path(sys.argv[1]) / "native"
plugin = prefix / update.playback.PLUGIN
state = prefix / "premierenux-playback"
module = prefix / "drive_c/windows/system32/prnux-video.dll"
for path, data in ((plugin, b"earlier"), (state / "NukeAV-5.1.4.original", b"stock"), (module, b"decoder"),
                   (state / "NukeAV-5.1.4.sha256", update.sha256(b"decoder").hexdigest().encode())):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
with patch.dict(update.os.environ, WINE_BIN_DIR="/nonexistent/bin"), \
        patch.object(update.playback, "PREVIOUS", {update.sha256(b"earlier").hexdigest()}), \
        patch.object(update.playback, "build_image", lambda data, temp: bytearray(data + b" with opaque alpha")), \
        patch.object(update.nukeav_setup, "route", lambda image: image + b", routed"), \
        patch.object(update.playback, "build_module", lambda gcc, temp: b"new decoder"):
    found = {path: data for path, data, _ in update.playback_files(prefix, Path(sys.argv[1]))}
    assert found[plugin] == b"stock with opaque alpha, routed" and found[module] == b"new decoder"
    plugin.write_bytes(b"unknown")
    try:
        list(update.playback_files(prefix, Path(sys.argv[1])))
    except ValueError:
        pass
    else:
        raise AssertionError("accepted an unknown plug-in")

directory = Path(sys.argv[1]) / "rollback"
directory.mkdir()
first, second, third = (directory / name for name in ["first", "second", "third"])
first.write_bytes(b"old")
third.write_bytes(b"untouched")
replace = update.playback.replace

def fail(path, data, mode):
    if path == third:
        raise OSError("simulated write failure")
    replace(path, data, mode)

with patch.object(update.playback, "replace", fail):
    try:
        update.apply([(p, b"new", 0o755) for p in (first, second, third)])
    except OSError as error:
        assert str(error) == "simulated write failure"
    else:
        raise AssertionError("expected a write error")
assert first.read_bytes() == b"old" and third.read_bytes() == b"untouched"
assert set(directory.iterdir()) == {first, third}
PY
echo "update: passed"
