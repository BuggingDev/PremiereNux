# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Runs inside Blender (see nuxlink_blender.sh): opens a job, renders it and checks what Premiere gets."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import time
from urllib.parse import quote

import bpy

REPO = Path(__file__).resolve().parents[1]
WORK = Path(sys.argv[-1])
JOBS = WORK / "home/jobs"
os.environ["NUXLINK_HOME"] = str(WORK / "home")

spec = importlib.util.spec_from_file_location("nuxlink", REPO / "nuxlink/blender/__init__.py")
nux = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nux)
nux.register()


def request(job, clips, fps=24, start=10, end=12, size=(320, 180)):
    (JOBS / job).mkdir(parents=True, exist_ok=True)
    rows = ["\t".join(map(str, ["NUX1", "owner", quote("Kısa film %20", safe=""), *size, fps, start, end]))]
    rows += ["\t".join([quote("Z:" + str(WORK / name), safe=""), str(a), str(b), str(trim), quote(name, safe="")])
             for name, a, b, trim in clips]
    (JOBS / job / "request.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")


def pixel(film, seconds, x=20, y=20):
    out = subprocess.run(["ffmpeg", "-v", "error", "-ss", str(seconds), "-i", str(film), "-frames:v", "1", "-vf",
                          f"format=rgb24,crop=1:1:{x}:{y}", "-f", "rawvideo", "-"], stdout=subprocess.PIPE, check=True)
    return tuple(out.stdout)


def near(got, want, slack=6):
    assert all(abs(g - w) <= slack for g, w in zip(got, want)), (got, want)


def fails(call, text):
    try:
        call()
    except ValueError as error:
        assert text in str(error), error
    else:
        raise AssertionError(f"no error: {text}")


# 60 fps in a 24 fps sequence, trimmed by one second, then a gap, then a clip of the same rate above it.
request("NL1700000000001-1", [("ramp ş%20.mp4", 10, 11, 1), ("blue.mp4", 10.75, 11.5, 0.5)])
edit, stage = nux.open_job("NL1700000000001-1")
assert nux.open_job("NL1700000000001-1") == (edit, stage), "opened twice"
for scene in (edit, stage):
    assert (scene.frame_start, scene.frame_end, scene.render.fps) == (1, 48, 24)
channels = sorted((s.channel, s.type) for s in nux.strips(edit.sequence_editor))
assert channels == [(1, "META"), (2, "MOVIE"), (3, "SCENE")], channels
assert len(stage.camera.data.background_images) == 2

# An object in the 3D scene has to appear over the clips.
mesh = bpy.data.meshes.new("card")
mesh.from_pydata([(-.5, 0, -.5), (.5, 0, -.5), (.5, 0, .5), (-.5, 0, .5)], [], [(0, 1, 2, 3)])
paint = bpy.data.materials.new("red")
paint.use_nodes = True
glow = paint.node_tree.nodes.new("ShaderNodeEmission")
glow.inputs[0].default_value = (1, 0, 0, 1)
paint.node_tree.links.new(glow.outputs[0], paint.node_tree.nodes["Material Output"].inputs[0])
mesh.materials.append(paint)
stage.collection.objects.link(bpy.data.objects.new("card", mesh))
stage.render.engine = "CYCLES"
stage.cycles.samples, stage.cycles.device, stage.cycles.use_denoising = 1, "CPU", False
stage.render.use_persistent_data = True

calls = []
bpy.app.handlers.render_complete.insert(0, lambda scene, *_: calls.append(scene.name))
bpy.context.window.scene = stage
assert bpy.ops.nuxlink.render() == {"FINISHED"}, nux._pending
print("render_complete for", {n: calls.count(n) for n in calls})
films = list((JOBS / "NL1700000000001-1").glob("v*.mp4"))
assert len(films) == 1, films
film = films[0]
assert Path(f"{film}.done").read_text() == str(film.stat().st_size)
assert (JOBS / "latest.txt").read_text() == f"NL1700000000001-1/{film.name}"
assert not list(film.parent.glob("*.tmp"))
info = subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-show_entries",
                       "stream=codec_type,width,height,r_frame_rate,nb_read_frames", "-of", "csv=p=0", str(film)],
                      stdout=subprocess.PIPE, text=True, check=True).stdout.split()
assert info == ["video,320,180,24/1,48"], info
source = WORK / "ramp ş%20.mp4"
near(pixel(film, 0.01), pixel(source, 1.0))
near(pixel(film, 0.51), pixel(source, 1.5))
near(pixel(film, 1.2), (0, 0, 255), 12)
near(pixel(film, 1.75), (0, 0, 0))
red = pixel(film, 0.5, 160, 90)
assert red[0] > 200 and red[1] < 60, red

# The clip behind the camera view shows the same source pictures.
data = stage.camera.data
for frame, offset in ((1, 60), (13, 60 + 18)):
    stage.frame_set(frame)
    assert abs(data.background_images[0].image_user.frame_offset - offset) <= 1, frame
    assert data.background_images[0].alpha == 1 and data.background_images[1].alpha == 0
stage.frame_set(32)
assert data.background_images[0].alpha == 0 and data.background_images[1].alpha == 1

# A stopped render leaves nothing that Premiere could import.
part = nux.start(edit)
part.write_bytes(b"half")
nux.render_stopped()
assert not part.exists() and not Path(f"{part}.done").exists() and film.exists()

request("NL1700000000002-2", [("still.png", 10, 12, 0)], fps=30000 / 1001)
edit, _ = nux.open_job("NL1700000000002-2")
assert abs(edit.render.fps / edit.render.fps_base - 30000 / 1001) < 0.001 and edit.frame_end == 60
request("NL1700000000003-3", [("missing.mp4", 10, 12, 0)])
before = len(bpy.data.scenes)
fails(lambda: nux.open_job("NL1700000000003-3"), "Offline")
request("NL1700000000004-4", [("broken.mp4", 10, 12, 0)])
fails(lambda: nux.open_job("NL1700000000004-4"), "cannot read broken.mp4")
request("NL1700000000005-5", [("blue.mp4", 10, 15, 0)])
fails(lambda: nux.read_job("NL1700000000005-5"), "timing at clip 1")
fails(lambda: nux.read_job("../NL1700000000001-1"), "Invalid job ID")
assert len(bpy.data.scenes) == before, "a failed job left scenes behind"
assert [j for j, _ in nux.recent_jobs()][:2] == ["NL1700000000005-5", "NL1700000000004-4"]
assert nux.recent_jobs()[0][1] == "Kısa film %20"

# The picture of the live camera, whose first row from the graphics card is the bottom one.
(WORK / "live.png").write_bytes(nux.png(2, 2, bytes([255, 0, 0, 255] * 2 + [0, 0, 255, 255] * 2)))
image = bpy.data.images.load(str(WORK / "live.png"))
assert tuple(image.size) == (2, 2) and image.pixels[:4] == (1, 0, 0, 1) and image.pixels[8:12] == (0, 0, 1, 1)
bpy.ops.nuxlink.live()
assert nux.live_step() == 1.0 and nux._live["error"], "nothing can draw in the background, which has to be said"
assert nux._live["on"] and nux._live["changed"] and not (JOBS / "live.png").exists()
bpy.ops.nuxlink.live()
assert not nux._live["on"]

# The timeline follows the scene: a second Blender renders each change, and only changes of the picture count.
edit, stage = nux.linked("NL1700000000001-1")
bpy.context.window.scene = stage
stage.frame_set(1)
assert bpy.ops.nuxlink.follow() == {"FINISHED"}


def follow(condition):
    end = time.monotonic() + 40
    while not condition():
        assert time.monotonic() < end, nux._follow
        nux.follow_step()
        time.sleep(0.05)


follow(lambda: len(nux._follow["films"]) == 1)
first = nux._follow["films"][0]
assert (JOBS / "timeline.txt").read_text() == f"NL1700000000001-1/{first.name}"
assert Path(f"{first}.done").read_text() == str(first.stat().st_size)
red = pixel(first, 0.5, 160, 90)
assert red[0] > 200 and red[1] < 60, red
stage.frame_set(5)
bpy.context.view_layer.update()
assert not nux._follow["changed"], "another frame is not a change"
bpy.data.objects["card"].location.x = 50
bpy.context.view_layer.update()
assert nux._follow["changed"], "a moved object is a change"
follow(lambda: nux._follow["process"])
late = nux._follow["path"]
bpy.data.objects["card"].location.x = 60
bpy.context.view_layer.update()
nux.follow_step()
assert not nux._follow["process"] and not late.exists(), "an outdated film goes on"
follow(lambda: len(nux._follow["films"]) == 2)
second = nux._follow["films"][1]
assert pixel(second, 0.5, 160, 90)[0] < 150, "the moved card is still there"
assert first.exists() and film.exists() and stage.cycles.samples == 1
assert bpy.ops.nuxlink.follow() == {"FINISHED"} and not nux._follow["job"]
(JOBS / "NL1700000000002-2/live.tsv").touch()
nux._seen["stamp"] = None
assert "NL1700000000002-2" not in [j for j, _ in nux.recent_jobs()]
nux.unregister()
print("NUXLINK-TEST-OK", bpy.app.version_string)
