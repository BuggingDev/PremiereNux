# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""NuxLink for Blender: open clips sent by Premiere Pro, return the render.

Job files contain data, never code. The files are those of the After Effects panel (NuxFX, nuxlink/NuxLink.jsx).
"""
import math
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import time
from urllib.parse import unquote
import zlib

import bpy
from bpy.app.handlers import persistent

JOB = re.compile(r"NL\d{13}-\d+")
MOVIES = {".mp4", ".m4v", ".mov", ".avi", ".mxf", ".mts", ".m2ts", ".webm", ".mkv", ".mpg", ".mpeg", ".m2v"}
STILLS = {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".exr", ".psd"}
# No clip ends up here: a strip gets its place only once its length is right, so none pushes another away.
BENCH = 100


def root():
    return Path(os.environ.get("NUXLINK_HOME") or Path.home() / ".local/share/nuxlink") / "jobs"


# ---- jobs ----

def read_job(job_id, header_only=False):
    """The request that Premiere wrote. Raises ValueError for anything else."""
    if not JOB.fullmatch(job_id):
        raise ValueError("Invalid job ID.")
    path = root() / job_id / "request.tsv"
    try:
        if path.stat().st_size > 4194304:
            raise ValueError(f"Cannot read {job_id}")
        with path.open(encoding="utf-8-sig") as file:
            lines = [file.readline()] if header_only else file.read().split("\n")
    except (OSError, UnicodeError) as error:
        raise ValueError(f"Cannot read {job_id}") from error
    head = lines[0].rstrip("\r\n").split("\t")
    try:
        if head[0] != "NUX1" or len(head) != 8:
            raise ValueError
        job = {"id": job_id, "name": unquote(head[2]), "width": int(float(head[3])), "height": int(float(head[4])),
               "fps": float(head[5]), "start": float(head[6]), "end": float(head[7]), "clips": []}
        if not (0 <= job["start"] < job["end"] and job["end"] - job["start"] <= 10800 and 1 <= job["fps"] <= 99
                and 4 <= job["width"] <= 30000 and 4 <= job["height"] <= 30000):
            raise ValueError
    except ValueError:
        raise ValueError("Unsupported sequence settings.") from None
    for number, line in enumerate(lines[1:], 1):
        if not line.strip():
            continue
        parts = line.rstrip("\r").split("\t")
        try:
            source, start, end, trim = unquote(parts[0]), *map(float, parts[1:4])
            name = unquote(parts[4])
            # Drive Z: is the root of Linux in both Wine prefixes.
            if len(parts) != 5 or not source.startswith("Z:/") or any(ord(c) < 32 for c in source) or not (
                    job["start"] <= start < end <= job["end"] and 0 <= trim < math.inf):
                raise ValueError
        except (ValueError, IndexError):
            raise ValueError(f"Unsupported source or timing at clip {number}") from None
        job["clips"].append({"path": source[2:], "start": start - job["start"], "end": end - job["start"],
                             "trim": trim, "name": name})
    if not header_only and not job["clips"]:
        raise ValueError("The job has no clips.")
    return job


def rendered(job_id):
    return any((root() / job_id).glob("v*.done"))


_seen = {"stamp": None, "jobs": []}


def recent_jobs():
    """The newest jobs. The folder is read again only when it changed."""
    try:
        stamp = root().stat().st_mtime_ns
    except OSError:
        return []
    if stamp != _seen["stamp"]:
        jobs, whole = [], True
        for name in sorted((n for n in os.listdir(root()) if JOB.fullmatch(n)), reverse=True)[:12]:
            if (root() / name / "live.tsv").exists():
                continue  # already a composition in After Effects
            try:
                jobs.append((name, read_job(name, True)["name"]))
            except ValueError:
                whole = False  # Premiere may still be writing it.
        _seen.update(stamp=stamp if whole else None, jobs=jobs)
    return _seen["jobs"]


# ---- strips ----

def get(strip, *names):
    """Blender 5.1 renamed the time properties of strips."""
    return getattr(strip, next(n for n in names if hasattr(strip, n)))


def put(strip, value, *names):
    setattr(strip, next(n for n in names if hasattr(strip, n)), value)


def strips(owner):
    return owner.strips if hasattr(owner, "strips") else owner.sequences


def put_times(strip, left, right, content=None):
    if content is not None:
        put(strip, content, "content_start", "frame_start")
    put(strip, left, "left_handle", "frame_final_start")
    put(strip, right, "right_handle", "frame_final_end")


def speed_effect(owner, source, left, right, factor):
    try:
        effect = strips(owner).new_effect(name="Speed", type="SPEED", channel=2, frame_start=left,
                                          length=right - left, input1=source)
    except TypeError:  # before 5.0
        effect = strips(owner).new_effect(name="Speed", type="SPEED", channel=2, frame_start=left,
                                          frame_end=right, seq1=source)
    effect.speed_control = "MULTIPLY"
    effect.speed_factor = factor


def add_clip(editor, clip, fps, left, right):
    """One strip per clip, on the bench. Returns it with the size and rate of the source."""
    path, kind = clip["path"], Path(clip["path"]).suffix.lower()
    if kind not in MOVIES | STILLS:
        raise ValueError(f"Blender cannot read {Path(path).name}. Convert it first.")
    if kind in STILLS:
        strip = strips(editor).new_image(name=clip["name"], filepath=path, channel=BENCH, frame_start=left,
                                         fit_method="ORIGINAL")
        put_times(strip, left, right)
        return strip, strip.elements[0], 0
    strip = strips(editor).new_movie(name=clip["name"], filepath=path, channel=BENCH, frame_start=left,
                                     fit_method="ORIGINAL")
    rate = strip.fps
    if not rate or get(strip, "content_duration", "frame_duration") < 1:
        strips(editor).remove(strip)
        raise ValueError(f"Blender cannot read {Path(path).name}. Convert it first.")
    skip = round(clip["trim"] * rate)
    if abs(rate - fps) < 0.01:
        put_times(strip, left, right, left - skip)
        return strip, strip.elements[0], rate
    # Blender plays a source picture for picture. Another frame rate needs a speed effect, and a meta strip
    # keeps the pair together as the one clip it was in Premiere.
    strips(editor).remove(strip)
    meta = strips(editor).new_meta(name=clip["name"], channel=BENCH, frame_start=left)
    strip = strips(meta).new_movie(name=clip["name"], filepath=path, channel=1, frame_start=left,
                                   fit_method="ORIGINAL")
    needed = left + math.ceil((right - left) * rate / fps) + 1
    put_times(strip, left, min(needed, left - skip + get(strip, "content_duration", "frame_duration")), left - skip)
    speed_effect(meta, strip, left, right, rate / fps)
    put_times(meta, left, right)
    return meta, strip.elements[0], rate


# ---- scenes ----

def frame_rate(scene, fps):
    whole = round(fps)
    scene.render.fps = whole
    scene.render.fps_base = 1.0 if abs(whole - fps) < 0.001 else whole / fps


def prepare(scene, job):
    """The size, rate and length that Premiere expects back."""
    render = scene.render
    render.resolution_x, render.resolution_y = job["width"], job["height"]
    render.resolution_percentage = 100
    render.pixel_aspect_x = render.pixel_aspect_y = 1
    render.use_border = False
    frame_rate(scene, job["fps"])
    scene.frame_start, scene.frame_step = 1, 1
    scene.frame_end = max(1, round((job["end"] - job["start"]) * job["fps"]))


def output(scene, path):
    settings, movie = scene.render.image_settings, scene.render.ffmpeg
    if hasattr(settings, "media_type"):  # 5.0
        settings.media_type = "VIDEO"
    settings.file_format = "FFMPEG"
    settings.color_mode = "RGB"
    movie.format, movie.codec, movie.constant_rate_factor = "MPEG4", "H264", "HIGH"
    movie.gopsize, movie.audio_codec = 12, "NONE"
    scene.render.use_sequencer = True
    scene.render.use_file_extension = scene.render.use_overwrite = True
    scene.render.filepath = str(path)


def background(camera, clip, size, rate, job, left, right, alone):
    """The clip behind the objects while working through the camera. Renders do not use it."""
    picture = camera.background_images.new()
    picture.image = bpy.data.images.load(clip["path"], check_existing=True)
    picture.alpha, picture.frame_method = 1.0, "FIT"
    fitted = min(job["width"], job["height"] * size[0] / size[1])
    picture.scale = size[0] / fitted
    where = f"background_images[{len(camera.background_images) - 1}]"
    user = picture.image_user
    if rate:
        skip = round(clip["trim"] * rate)
        user.frame_start, user.frame_duration, user.frame_offset = left, 500000, skip
        user.use_auto_refresh = True
        if abs(rate - job["fps"]) >= 0.01:
            # An image shows one picture per frame, so its offset runs along with the difference.
            length = right - left
            for frame, offset in ((left, skip), (right, skip + round(length * (rate / job["fps"] - 1)))):
                user.frame_offset = offset
                camera.keyframe_insert(f"{where}.image_user.frame_offset", frame=frame)
            linear(camera)
    if not alone:
        for frame, alpha in ((0, 0.0), (left, 1.0), (right, 0.0)):
            picture.alpha = alpha
            camera.keyframe_insert(f"{where}.alpha", frame=frame)
        linear(camera)


def curves(owner):
    action = owner.animation_data.action
    if hasattr(action, "fcurves"):  # until 4.5
        return list(action.fcurves)
    return [c for layer in action.layers for part in layer.strips for bag in part.channelbags for c in bag.fcurves]


def linear(camera):
    for curve in curves(camera):
        for key in curve.keyframe_points:
            key.interpolation = "CONSTANT" if curve.data_path.endswith(".alpha") else "LINEAR"


def linked(job_id):
    """The scenes of a job: the edit and the 3D scene over it."""
    found = {s.get("nuxlink_role"): s for s in bpy.data.scenes if s.get("nuxlink_job") == job_id}
    return found.get("edit"), found.get("3d")


def open_job(job_id):
    """Builds the scenes of a job, or finds them again."""
    edit, stage = linked(job_id)
    if edit:
        return edit, stage
    job = read_job(job_id)
    for clip in job["clips"]:
        if not os.path.isfile(clip["path"]):
            raise ValueError(f"Offline: {clip['path']}")
    edit = bpy.data.scenes.new(f"{job['name'][:40]} edit")
    stage = bpy.data.scenes.new(f"{job['name'][:40]} 3D")
    camera = bpy.data.cameras.new("NuxLink camera")
    try:
        for scene in (edit, stage):
            prepare(scene, job)
            # The clips have their look already: any other view would change their colors.
            scene.view_settings.view_transform = "Standard"
            scene.view_settings.look = "None"
        holder = bpy.data.objects.new("NuxLink camera", camera)
        holder.location, holder.rotation_euler = (0, -8, 0), (math.pi / 2, 0, 0)
        stage.collection.objects.link(holder)
        stage.camera = holder
        lamp = bpy.data.objects.new("NuxLink light", bpy.data.lights.new("NuxLink light", "SUN"))
        lamp.data.energy, lamp.rotation_euler = 3, (0.7, 0.2, 0.5)
        stage.collection.objects.link(lamp)
        stage.render.film_transparent = True
        camera.show_background_images = True

        editor, placed = edit.sequence_editor_create(), []
        for clip in job["clips"]:
            left = 1 + round(clip["start"] * job["fps"])
            right = max(left + 1, 1 + round(clip["end"] * job["fps"]))
            strip, source, rate = add_clip(editor, clip, job["fps"], left, right)
            # Clips come from the lowest track up. A clip goes above those it covers.
            channel = 1 + max((c for a, b, c in placed if a < right and left < b), default=0)
            if channel >= BENCH - 1:
                raise ValueError("Too many clips on top of each other.")
            strip.channel = channel
            placed.append((left, right, channel))
            size = (source.orig_width or job["width"], source.orig_height or job["height"])
            background(camera, clip, size, rate, job, left, right, len(job["clips"]) == 1)
        top = strips(editor).new_scene(name="3D scene", scene=stage, channel=1 + max(c for _, _, c in placed),
                                       frame_start=1)
        top.blend_type = "ALPHA_OVER"
        for scene, role in ((edit, "edit"), (stage, "3d")):
            scene["nuxlink_job"], scene["nuxlink_role"] = job_id, role
            scene.frame_set(1)
    except BaseException:
        for scene in (edit, stage):
            bpy.data.scenes.remove(scene)
        raise
    return edit, stage


# ---- the way back ----

_pending = {}


def check_size(job):
    if job["width"] % 2 or job["height"] % 2:
        raise ValueError("H.264 needs an even width and height. Change the sequence size in Premiere.")


def start(edit, path=None):
    """Prepares the render of a linked scene and remembers where it goes."""
    job = read_job(edit["nuxlink_job"], True)
    check_size(job)
    prepare(edit, job)
    path = path or root() / job["id"] / f"v{int(time.time() * 1000)}.mp4"
    if path.exists():
        raise ValueError("Try again.")
    output(edit, path)
    _pending.clear()
    _pending.update(path=path, job=job["id"], text="")
    return path


def publish():
    """Tells Premiere that a whole film is there. The marker comes last, so half a film is never imported."""
    path = _pending["path"]
    size = path.stat().st_size if path.is_file() else 0
    if not size:
        raise ValueError("Render incomplete. Premiere keeps the previous version.")
    marker = path.with_name(path.name + ".tmp")
    marker.write_text(str(size), encoding="utf-8")
    marker.rename(path.with_name(path.name + ".done"))
    try:
        # Only a hint for the panel in Premiere, which reads the marker itself.
        (root() / "latest.txt").write_text(f"{_pending['job']}/{path.name}", encoding="utf-8")
    except OSError:
        pass


def redraw():
    """For a timer: renders run beside the interface."""
    for window in bpy.context.window_manager.windows:
        for area in window.screen.areas:
            area.tag_redraw()


def ours(scene):
    """Blender also reports each frame of the 3D scene, long before the film is whole."""
    return _pending.get("path") and (scene is None or scene.get("nuxlink_role") == "edit"
                                     and scene.get("nuxlink_job") == _pending["job"])


@persistent
def render_done(scene=None, *_):
    if not ours(scene):
        return
    try:
        publish()
        _pending["text"] = "Ready in Premiere. Press Import finished renders."
    except (OSError, ValueError) as error:
        _pending["text"] = str(error)
    _pending["path"] = None
    bpy.app.timers.register(redraw)


@persistent
def render_stopped(scene=None, *_):
    if not ours(scene):
        return
    path = _pending["path"]
    # Ours and unfinished.
    path.unlink(missing_ok=True)
    _pending.update(path=None, text="Render stopped. Premiere keeps the previous version.")
    bpy.app.timers.register(redraw)


# ---- a timeline that follows the scene ----

SETTLE = 1.0  # seconds without a change before a new film
KEEP = 3      # films of this session. Premiere may still be playing the one before the last.
_follow = {"job": None, "changed": 0.0, "process": None, "path": None, "films": [], "text": ""}


@persistent
def follow_changed(_scene=None, graph=None, *_):
    """Selecting an object or another frame changes no picture."""
    if _follow["job"] and graph and any(
            u.is_updated_transform or u.is_updated_geometry or u.is_updated_shading
            or isinstance(u.id, (bpy.types.Action, bpy.types.NodeTree)) for u in graph.updates):
        _follow["changed"] = time.monotonic()


def follow_drop():
    """Ends a film that is out of date before it is whole."""
    process, path = _follow["process"], _follow["path"]
    _follow.update(process=None, path=None)
    if process and process.poll() is None:
        process.kill()
        process.wait()
    if path and not path.with_name(path.name + ".done").exists():
        path.unlink(missing_ok=True)


def follow_film():
    """A second Blender renders a copy of the file, so work here goes on."""
    job = _follow["job"]
    copy = Path(bpy.app.tempdir) / "nuxlink-live.blend"
    bpy.ops.wm.save_as_mainfile(filepath=str(copy), copy=True, check_existing=False)
    path = root() / job / f"v{int(time.time() * 1000)}.mp4"
    nice = [shutil.which("nice"), "-n", "10"] if shutil.which("nice") else []
    _follow["process"] = subprocess.Popen(
        [*nice, bpy.app.binary_path, "-noaudio", "--background", str(copy), "--python-exit-code", "3",
         "--python", __file__, "--", job, str(path)],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    _follow.update(path=path, changed=0.0, text="Updating Premiere")


def follow_step():
    """Runs a few times a second while Premiere follows this file."""
    if not _follow["job"]:
        return None
    process = _follow["process"]
    if process and process.poll() is not None:
        path = _follow["path"]
        if process.returncode == 0:
            _follow["films"].append(path)
            _follow["text"] = "Premiere is up to date"
            for old in _follow["films"][:-KEEP]:
                old.unlink(missing_ok=True)
                old.with_name(old.name + ".done").unlink(missing_ok=True)
            del _follow["films"][:-KEEP]
        else:
            _follow["text"] = "The render failed. Try Render back to Premiere."
        follow_drop()
        redraw()
    if _follow["changed"]:
        if _follow["process"]:
            follow_drop()
        if time.monotonic() - _follow["changed"] >= SETTLE and not bpy.app.is_job_running("RENDER"):
            try:
                follow_film()
            except (OSError, RuntimeError) as error:
                _follow.update(changed=0.0, text=str(error))
            redraw()
    return 0.3


def follow_stop():
    follow_drop()
    _follow.update(job=None, changed=0.0, text="")


def follow_start(job_id):
    follow_stop()
    _follow.update(job=job_id, changed=time.monotonic() - SETTLE)
    if not bpy.app.timers.is_registered(follow_step):
        bpy.app.timers.register(follow_step, persistent=True)


def follow_render(job_id, path):
    """In the second Blender: fewer samples than the final render, everything else the same."""
    edit, stage = linked(job_id)
    if not edit:
        raise ValueError("The edit was deleted. Open the clips again.")
    if stage:
        if hasattr(stage, "eevee") and hasattr(stage.eevee, "taa_render_samples"):
            stage.eevee.taa_render_samples = min(stage.eevee.taa_render_samples, 8)
        if hasattr(stage, "cycles"):
            stage.cycles.samples = min(stage.cycles.samples, 16)
    start(edit, path)
    bpy.ops.render.render(animation=True, scene=edit.name)
    publish()
    # The panel in Premiere puts this film into the timeline by itself.
    part = root() / "timeline.txt.tmp"
    part.write_text(f"{job_id}/{path.name}", encoding="utf-8")
    part.replace(root() / "timeline.txt")


# ---- live camera ----

LIVE_WIDTH = 640
_live = {"on": False, "changed": True, "count": 0, "error": "", "canvas": None}
# Helpers of the editor that would cover the picture. The clips behind the camera are an overlay too, so these
# go one by one.
HELPERS = ("show_floor", "show_ortho_grid", "show_axis_x", "show_axis_y", "show_axis_z", "show_cursor", "show_text",
           "show_stats", "show_extras", "show_bones", "show_relationship_lines", "show_motion_paths",
           "show_object_origins", "show_outline_selected")


def png(width, height, rgba):
    """Rows come bottom up, as the graphics card has them."""
    row = width * 4
    raw = b"".join(b"\0" + rgba[y * row:(y + 1) * row] for y in range(height - 1, -1, -1))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 1)) + chunk(b"IEND", b""))


def live_view():
    """A 3D view that shows a linked scene."""
    for window in bpy.context.window_manager.windows:
        if window.scene.get("nuxlink_role") != "3d" or not window.scene.camera:
            continue
        for area in window.screen.areas:
            if area.type == "VIEW_3D":
                return window, area, next(r for r in area.regions if r.type == "WINDOW")
    return None


def live_picture(window, area, region):
    """What the camera sees, drawn as the 3D view is shaded, with the clips behind it."""
    import gpu
    scene, space = window.scene, area.spaces.active
    width = min(LIVE_WIDTH, scene.render.resolution_x)
    height = max(1, round(width * scene.render.resolution_y / scene.render.resolution_x))
    canvas = _live["canvas"]
    if not canvas or (canvas.width, canvas.height) != (width, height):
        if canvas:
            canvas.free()
        canvas = _live["canvas"] = gpu.types.GPUOffScreen(width, height)
    view, overlay = space.region_3d, space.overlay
    kept = {name: getattr(overlay, name) for name in HELPERS if hasattr(overlay, name)}
    shown, perspective = overlay.show_overlays, view.view_perspective
    with bpy.context.temp_override(window=window, area=area, region=region):
        camera = scene.camera.evaluated_get(bpy.context.evaluated_depsgraph_get())
        try:
            for name in kept:
                setattr(overlay, name, False)
            overlay.show_overlays = True
            # Only a view through the camera shows the clips.
            if perspective != "CAMERA":
                view.view_perspective = "CAMERA"
            canvas.draw_view3d(scene, window.view_layer, space, region, camera.matrix_world.inverted(),
                               camera.calc_matrix_camera(bpy.context.evaluated_depsgraph_get(), x=width, y=height),
                               do_color_management=True)
            pixels = canvas.texture_color.read()
        finally:
            for name, value in kept.items():
                setattr(overlay, name, value)
            overlay.show_overlays = shown
            if perspective != "CAMERA":
                view.view_perspective = perspective
    pixels.dimensions = width * height * 4
    return png(width, height, bytes(pixels))


def live_step():
    """Runs a few times a second while the live camera is on, and draws only after a change."""
    if not _live["on"]:
        return None
    if not _live["changed"] or bpy.app.is_job_running("RENDER"):
        return 0.05
    place = live_view()
    if not place:
        return 0.5
    _live["changed"] = False
    try:
        data = live_picture(*place)
        _live["count"] += 1
        # The panel in Premiere asks for the number and then loads the picture.
        for name, content in (("live.png", data), ("live.txt", f"{int(time.time())}-{_live['count']}".encode())):
            part = root() / f"{name}.tmp"
            part.write_bytes(content)
            part.replace(root() / name)
        _live["error"] = ""
    except (OSError, RuntimeError, SystemError, ValueError) as error:  # SystemError: no graphics card to draw with
        _live.update(changed=True)
        _live["error"] = str(error)
        return 1.0
    return 0.05


@persistent
def live_changed(*_):
    _live["changed"] = True


def live_stop():
    _live["on"] = False
    if _live["canvas"]:
        _live["canvas"].free()
        _live["canvas"] = None
    for name in ("live.txt", "live.png"):
        try:
            (root() / name).unlink(missing_ok=True)
        except OSError:
            pass


def live_start():
    _live.update(on=True, changed=True, error="")
    if not bpy.app.timers.is_registered(live_step):
        bpy.app.timers.register(live_step, persistent=True)


# ---- interface ----

def show(context, scene):
    if context.window:
        context.window.scene = scene
    if hasattr(context, "workspace") and hasattr(context.workspace, "sequencer_scene"):  # 5.0
        edit, _ = linked(scene["nuxlink_job"])
        context.workspace.sequencer_scene = edit
    if scene.get("nuxlink_role") == "3d" and context.screen:
        for area in context.screen.areas:
            if area.type == "VIEW_3D":
                area.spaces.active.region_3d.view_perspective = "CAMERA"


class NUXLINK_OT_open(bpy.types.Operator):
    bl_idname = "nuxlink.open"
    bl_label = "Open clips"
    bl_description = "Open the clips from Premiere behind a 3D scene of the same size, rate and length"
    bl_options = {"REGISTER", "UNDO"}
    job: bpy.props.StringProperty(options={"SKIP_SAVE"})

    def execute(self, context):
        try:
            _, stage = open_job(self.job)
        except (ValueError, OSError, RuntimeError) as error:
            self.report({"ERROR"}, str(error))
            return {"CANCELLED"}
        show(context, stage)
        return {"FINISHED"}


class NUXLINK_OT_show(bpy.types.Operator):
    bl_idname = "nuxlink.show"
    bl_label = "Switch scene"
    bl_description = "Go between the 3D scene and the edit with the clips"
    role: bpy.props.StringProperty(options={"SKIP_SAVE"})

    def execute(self, context):
        edit, stage = linked(context.scene.get("nuxlink_job", ""))
        scene = edit if self.role == "edit" else stage
        if not scene:
            self.report({"ERROR"}, "The scene was deleted. Open the clips again.")
            return {"CANCELLED"}
        show(context, scene)
        return {"FINISHED"}


class NUXLINK_OT_live(bpy.types.Operator):
    bl_idname = "nuxlink.live"
    bl_label = "Live camera in Premiere"
    bl_description = "Show what the camera sees in the NuxLink panel of Premiere while you work"

    def execute(self, context):
        if _live["on"]:
            live_stop()
        else:
            live_start()
        return {"FINISHED"}


class NUXLINK_OT_follow(bpy.types.Operator):
    bl_idname = "nuxlink.follow"
    bl_label = "Keep Premiere up to date"
    bl_description = "After each change, render in the background with few samples and update the timeline in Premiere"

    @classmethod
    def poll(cls, context):
        return bool(_follow["job"] or context.scene.get("nuxlink_job"))

    def execute(self, context):
        if _follow["job"]:
            follow_stop()
            return {"FINISHED"}
        try:
            job = read_job(context.scene["nuxlink_job"], True)
            check_size(job)
        except ValueError as error:
            self.report({"ERROR"}, str(error))
            return {"CANCELLED"}
        follow_start(job["id"])
        return {"FINISHED"}


class NUXLINK_OT_render(bpy.types.Operator):
    bl_idname = "nuxlink.render"
    bl_label = "Render back to Premiere"
    bl_description = "Render the clips with the 3D scene over them, for the NuxLink panel in Premiere"

    @classmethod
    def poll(cls, context):
        return bool(context.scene.get("nuxlink_job")) and not bpy.app.is_job_running("RENDER")

    def execute(self, context):
        edit, _ = linked(context.scene["nuxlink_job"])
        if not edit:
            self.report({"ERROR"}, "The edit was deleted. Open the clips again.")
            return {"CANCELLED"}
        try:
            start(edit)
        except (ValueError, OSError) as error:
            self.report({"ERROR"}, str(error))
            return {"CANCELLED"}
        call = "EXEC_DEFAULT" if bpy.app.background else "INVOKE_DEFAULT"
        try:
            bpy.ops.render.render(call, animation=True, scene=edit.name)
        except RuntimeError as error:
            render_stopped()
            self.report({"ERROR"}, str(error))
            return {"CANCELLED"}
        return {"FINISHED"}


class Panel:
    bl_label = "NuxLink"
    bl_category = "NuxLink"
    bl_region_type = "UI"

    def draw(self, context):
        layout, scene = self.layout, context.scene
        job = scene.get("nuxlink_job")
        if job:
            layout.label(text=scene.name, icon="LINKED")
            row = layout.row(align=True)
            for role, text, icon in (("3d", "3D scene", "VIEW3D"), ("edit", "Clips", "SEQUENCE")):
                shown = scene.get("nuxlink_role") == role
                row.operator("nuxlink.show", text=text, icon=icon, depress=shown).role = role
            line = layout.row()
            line.scale_y = 1.4
            line.operator("nuxlink.render", icon="RENDER_ANIMATION")
            layout.operator("nuxlink.follow", icon="FILE_REFRESH", depress=bool(_follow["job"]))
            if _follow["text"]:
                layout.label(text=_follow["text"])
            layout.operator("nuxlink.live", icon="VIEW_CAMERA", depress=_live["on"])
            if _live["on"] and _live["error"]:
                layout.label(text=_live["error"], icon="ERROR")
            if _pending.get("job") == job and _pending.get("text"):
                layout.label(text=_pending["text"])
            layout.separator()
        jobs = recent_jobs()
        layout.label(text="From Premiere" if jobs else "Send clips from the panel in Premiere.")
        column = layout.column(align=True)
        for job_id, name in jobs:
            icon = "CHECKMARK" if rendered(job_id) else "FILE_MOVIE"
            column.operator("nuxlink.open", text=name, icon=icon).job = job_id


class NUXLINK_PT_view(Panel, bpy.types.Panel):
    bl_idname = "NUXLINK_PT_view"
    bl_space_type = "VIEW_3D"


class NUXLINK_PT_sequencer(Panel, bpy.types.Panel):
    bl_idname = "NUXLINK_PT_sequencer"
    bl_space_type = "SEQUENCE_EDITOR"


CLASSES = (NUXLINK_OT_open, NUXLINK_OT_show, NUXLINK_OT_live, NUXLINK_OT_follow, NUXLINK_OT_render, NUXLINK_PT_view,
           NUXLINK_PT_sequencer)


def register():
    for cls in CLASSES:
        bpy.utils.register_class(cls)
    bpy.app.handlers.render_complete.append(render_done)
    bpy.app.handlers.render_cancel.append(render_stopped)
    bpy.app.handlers.depsgraph_update_post.append(live_changed)
    bpy.app.handlers.depsgraph_update_post.append(follow_changed)
    bpy.app.handlers.frame_change_post.append(live_changed)


def unregister():
    live_stop()
    follow_stop()
    if bpy.app.timers.is_registered(follow_step):
        bpy.app.timers.unregister(follow_step)
    bpy.app.handlers.depsgraph_update_post.remove(follow_changed)
    if bpy.app.timers.is_registered(live_step):
        bpy.app.timers.unregister(live_step)
    bpy.app.handlers.frame_change_post.remove(live_changed)
    bpy.app.handlers.depsgraph_update_post.remove(live_changed)
    bpy.app.handlers.render_cancel.remove(render_stopped)
    bpy.app.handlers.render_complete.remove(render_done)
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)


if __name__ == "__main__":  # started by follow_film()
    follow_render(sys.argv[-2], Path(sys.argv[-1]))
