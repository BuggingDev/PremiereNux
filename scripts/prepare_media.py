#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Prepare local editing copies. Supported media keeps its original path.
Usage: prepare_media.py [--force | --seek] OUTPUT_DIR FILE...

The H.264 copies have a key frame every 15 frames: to show a frame that the timeline jumps to, a decoder starts at the
key frame before it, so a click shows its frame sooner (FFmpeg's default is a key frame every 250 frames). --seek also
makes such a copy of an H.264 video that Premiere could import as it is when its key frames are more than 30 frames
apart, as in most screen and game recordings; its audio is kept when it is AAC.
"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

VIDEO = set('mp4 m4v mov mkv webm avi mpg mpeg ts mts m2ts vob flv wmv 3gp ogv'.split())
PICTURE = set('webp avif heic heif jxl jfif ico gif'.split())
NATIVE_PICTURE = set('png jpg jpeg bmp tif tiff tga'.split())
KINDS = VIDEO | PICTURE | NATIVE_PICTURE
INPUT = ['-protocol_whitelist', 'file', '-format_whitelist',
         'mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,mpeg,mpegts,flv,asf,ogg,heif,'
         'image2,jpeg_pipe,png_pipe,webp_pipe,jpegxl_pipe,tiff_pipe,bmp_pipe,gif,ico,apng']
SEEK_GOP = 15  # frames from one key frame to the next in the H.264 copies
LONG_GOP = 30  # --seek: an H.264 video with key frames further apart gets a copy


def identity(path):
    st = path.stat()
    return hashlib.sha256(os.fsencode(path) + ('/%s/%s/v1' % (st.st_size, st.st_mtime_ns)).encode()).hexdigest()[:24]


def probe(path):
    command = ['ffprobe', '-v', 'error', *INPUT, '-show_entries',
               'stream=codec_type,codec_name,pix_fmt,width,height,nb_frames,duration:stream_disposition=attached_pic',
               '-of', 'json', str(path)]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, timeout=20, check=True)
    streams = json.loads(result.stdout)['streams']
    video = next((s for s in streams if s['codec_type'] == 'video' and not s.get('disposition', {}).get('attached_pic')), None)
    if not video or not video.get('width') or not video.get('height'):
        raise ValueError('No video or image stream')
    return video, [s['codec_name'] for s in streams if s['codec_type'] == 'audio']


def keyframe_gap(path, packets=600):
    """The most frames between two key frames among the first video packets (that many when there is only one)."""
    command = ['ffprobe', '-v', 'error', *INPUT, '-select_streams', 'V:0', '-read_intervals', '%%+#%d' % packets,
               '-show_entries', 'packet=flags', '-of', 'csv=p=0', str(path)]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, timeout=60, check=True)
    keys = [i for i, flags in enumerate(result.stdout.decode('ascii', 'replace').split()) if flags.startswith('K')]
    if len(keys) < 2:
        return packets
    return max(b - a for a, b in zip(keys, keys[1:]))


def is_h264(video):
    return video['codec_name'] == 'h264' and video.get('pix_fmt') in ('yuv420p', 'yuvj420p')


def native(ext, video, audio):
    return ((ext in ('mp4', 'm4v', 'mov') and is_h264(video) and all(a == 'aac' for a in audio))
            or (ext == 'mov' and video['codec_name'] == 'prores' and all(a.startswith('pcm_') for a in audio)))


def encode(src, tmp, video, audio, force, nvenc, seek=False):
    cuda = (nvenc and video.get('pix_fmt') == 'yuv420p' and video['codec_name'] in ('av1', 'vp9', 'hevc', 'h264')
            and video['width'] % 2 == 0 and video['height'] % 2 == 0)
    command = ['ffmpeg', '-nostdin', '-loglevel', 'error', '-xerror', '-y', '-threads', '4']
    if cuda:
        command += ['-hwaccel', 'cuda', '-hwaccel_output_format', 'cuda']
    command += [*INPUT, '-i', str(src), '-map', '0:V:0']
    if tmp.suffix == '.png':
        command += ['-frames:v', '1', '-update', '1', '-c:v', 'png', '-compression_level', '3']
    else:
        command += ['-map', '0:a?', '-map_chapters', '-1', '-movflags', '+faststart']
        if tmp.suffix == '.mov':
            alpha = video.get('pix_fmt', '').startswith(('rgba', 'bgra', 'yuva', 'gbrap', 'argb', 'pal8', 'ya'))
            command += ['-c:v', 'prores_ks', '-threads:v', '4', '-profile:v', '4' if alpha else '1',
                        '-pix_fmt', 'yuva444p10le' if alpha else 'yuv422p10le', '-c:a', 'pcm_s16le', '-ar', '48000']
        else:
            if is_h264(video) and not force and not seek:
                command += ['-c:v', 'copy']
            else:
                if not cuda:
                    command += ['-vf', 'pad=ceil(iw/2)*2:ceil(ih/2)*2,format=yuv420p']
                command += ['-fps_mode', 'vfr']
                if nvenc:
                    command += ['-c:v', 'h264_nvenc', '-preset', 'p4', '-rc', 'vbr', '-cq', '16', '-b:v', '0']
                else:
                    command += ['-c:v', 'libx264', '-preset', 'veryfast', '-threads:v', '5', '-crf', '16']
                command += ['-g', str(SEEK_GOP)]
            if all(a == 'aac' for a in audio) and not force:
                command += ['-c:a', 'copy']
            else:
                command += ['-c:a', 'aac', '-b:a', '256k', '-ar', '48000']
    # Keep room for the project and the desktop. FFmpeg may stop at -fs and still exit zero.
    budget = shutil.disk_usage(tmp.parent).free - 4 * 1024 ** 3
    if budget < 32 * 1024 ** 2:
        raise OSError('Low disk space')
    command += ['-fs', str(budget), str(tmp)]
    subprocess.run(command, stdin=subprocess.DEVNULL, check=True)
    if tmp.stat().st_size >= budget:
        raise OSError('Editing copy exceeded the available space')


def prepare(src, out, force=False, seek=False):
    src = Path(src).absolute()
    ext = src.suffix[1:].lower()
    if not src.is_file() or ext not in KINDS:
        raise ValueError('Expected a supported local media file')
    # A short copy also works around legacy Windows path limits in importers.
    long_path = len(os.fsencode(src)) >= 248
    if ext in NATIVE_PICTURE and not force and not long_path:
        return src
    key = identity(src)
    out = Path(out).absolute()
    out.mkdir(parents=True, exist_ok=True)
    name = re.sub('[^a-zA-Z0-9_-]+', '_', src.stem).strip('_')[:48] or 'clip'
    stem = name + '-' + key + ('-forced' if force else '')

    def cached():
        for suffix in ('.mp4', '.mov', '.png'):
            for ready in (out / (stem + '-seek' + suffix), out / (stem + suffix)) if seek else (out / (stem + suffix),):
                # a copy made before the copies had short key frame intervals is no copy for --seek
                if (ready.is_file() and not ready.is_symlink() and ready.stat().st_size
                        and not (seek and suffix == '.mp4' and keyframe_gap(ready) > LONG_GOP)):
                    return ready

    # Completed files appear by atomic rename. Native clips can be probed in parallel,
    # even if an unrelated encode holds the output lock. Only one writer may encode.
    ready = cached()
    if ready:
        return ready
    video, audio = probe(src)
    seek = seek and not force and is_h264(video) and keyframe_gap(src) > LONG_GOP
    if identity(src) != key:
        raise ValueError('Source changed during probe')
    if not force and not seek and not long_path and native(ext, video, audio):
        return src
    with (out / '.prepare.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        ready = cached()
        if ready:
            return ready
        if seek:
            stem += '-seek'
        fmt = video.get('pix_fmt', '')
        if ext in PICTURE | NATIVE_PICTURE and not (ext == 'gif' and int(video.get('nb_frames', 1)) > 1):
            suffix = '.png'
        elif '10' in fmt or '12' in fmt or fmt.startswith(('rgba', 'bgra', 'yuva', 'gbrap', 'argb', 'pal8', 'ya')):
            suffix = '.mov'
        else:
            suffix = '.mp4'
        target = out / (stem + suffix)
        fd, filename = tempfile.mkstemp(dir=out, prefix='.converting-', suffix=suffix)
        os.close(fd)
        tmp = Path(filename)
        try:
            gpu = (suffix == '.mp4' and (force or seek or not is_h264(video)) and Path('/dev/nvidia0').exists()
                   and min(video['width'], video['height']) >= 128)
            try:
                encode(src, tmp, video, audio, force, gpu, seek)
            except subprocess.CalledProcessError:
                if not gpu:
                    raise
                encode(src, tmp, video, audio, force, False, seek)
            new, tracks = probe(tmp)
            if len(tracks) != len(audio) or new['codec_name'] not in ('png', 'h264', 'prores'):
                raise ValueError('Output track check failed')
            if (video.get('duration') and new.get('duration') and suffix != '.png'
                    and float(new['duration']) + .25 < float(video['duration'])):
                raise ValueError('Incomplete video')
            if identity(src) != key:
                raise ValueError('Source changed during conversion')
            os.replace(tmp, target)
            return target
        finally:
            tmp.unlink(missing_ok=True)


if __name__ == '__main__':
    args = sys.argv[1:]
    force = args[:1] == ['--force']
    seek = args[:1] == ['--seek']
    if force or seek:
        args.pop(0)
    if len(args) < 2:
        sys.exit(__doc__)
    failed = False
    for filename in args[1:]:
        try:
            print(prepare(filename, args[0], force, seek), flush=True)
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
            print('%s: %s' % (filename, exc), file=sys.stderr)
            failed = True
    sys.exit(int(failed))
