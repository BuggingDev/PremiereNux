#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Prepare local editing copies. Supported media keeps its original path.
Usage: prepare_media.py [--force | --seek] OUTPUT_DIR FILE...
       prepare_media.py --import JOB_DIR
       prepare_media.py --serve OUTPUT_DIR
       prepare_media.py --types

A video gets an H.264/AAC MP4 copy (ProRes in a MOV with more than 8 bits or alpha), a file with sound alone a WAV, a
picture a PNG and subtitles an SRT file. The H.264 copies have a key frame every 15 frames: to show a frame that the
timeline jumps to, a decoder starts at the key frame before it, so a click shows its frame sooner (FFmpeg's default is a
key frame every 250 frames). --seek also makes such a copy of an H.264 video that Premiere could import as it is when
its key frames are more than 30 frames apart, as in most screen and game recordings; its audio is kept when it is AAC.

--import serves Wine's file dialog (wine-speed/comdlg32-import.patch): JOB_DIR/request holds the Linux paths of the
chosen files, each ended by a NUL byte. The tool keeps JOB_DIR/status up to date while it works, and writes a line for
each file to JOB_DIR/result at the end: "same" for a file that Premiere imports as it is, "copy<TAB>PATH" or
"error<TAB>MESSAGE". A file named cancel in JOB_DIR, or the removal of the folder, stops it. The copies go to
$PRNUX_MEDIA_OUTPUT, else to $PRNUX_HOME/editing-copies. --serve answers launch/media.c: it reads paths from its input
and writes the file to use for each one, or nothing for a failure, all ended by a NUL byte. --types prints the file types that the dialog sends.
"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import subprocess
import sys
import tempfile
import threading
import time

# The types that Premiere Pro 2027 lists in "All Supported Media" of its Import.
PREMIERE = set('''264 3g2 3gp 3gpp aac aaf ac3 aecap aegraphic aep aepx ai aif aifc aiff ale amb ari arx asf asx avc
    avi bmp braw bvh bwf chproj cin cine crm csv dfxp dib dng dpx edl eps exr f4v gif heic heif icb ico jfif jpe jpeg jpg
    json m1a m1v m2a m2p m2t m2ts m2v m4a m4v mcc mgjson mkv mod mov mp2 mp3 mp4 mpa mpe mpeg mpg mpv mts mxf mxr nev
    otio png prproj prtextstyle psd qt r3d rf64 rle rmf scc srt stl sxr tga tif tiff ts tsv vda vob vst wav webp wma wmv
    xml'''.split())
# Listed, but under Wine 11.17 an MPEG-4 AVI did not open, and a WMV or a WMA held the import at 95% (Windows Media goes
# through Wine's GStreamer decoders).
BROKEN = set('asf avi wma wmv'.split())

# A container gets a video copy when it has video, and a WAV when it has sound alone.
VIDEO = set('''3g2 3gp 3gpp asf avi dif divx dv dvr-ms f4v flv h264 h265 hevc ivf m1v m2p m2t m2ts m2v m4v mk3d mkv
    mod mov mp4 mpeg mpg mpv mts nut obu ogm ogv rm rmvb tod trp ts vob vro webm wmv wtv xvid y4m'''.split())
AUDIO = set('''amr ape au awb caf dff dsf dts eac3 ec3 flac m4b mka mlp mpc oga ogg opus ra shn snd spx tak thd tta voc
    w64 weba wma wv'''.split())
PICTURE = set('''avif dds gif heic heif hdr ico j2k jfif jp2 jxl pam pbm pcx pgm pnm ppm qoi ras sgi sun svg webp xbm xpm
    xwd'''.split())
CAPTION = set('ass lrc sami sbv smi ssa sub vtt'.split())
# Imported as they are; a path of 248 bytes or more gets a copy.
NATIVE_PICTURE = set('png jpg jpeg jpe bmp dib tif tiff tga'.split())
NATIVE_AUDIO = set('aac ac3 aif aifc aiff amb bwf m1a m2a m4a mp2 mp3 mpa rf64 wav'.split())
NATIVE = NATIVE_PICTURE | NATIVE_AUDIO | {'srt'}
KINDS = VIDEO | AUDIO | PICTURE | CAPTION | NATIVE
# The types that Wine's file dialog lists in Premiere's Import and sends here.
DIALOG = (VIDEO | AUDIO | PICTURE | CAPTION) - (PREMIERE - BROKEN)

INPUT = ['-protocol_whitelist', 'file', '-format_whitelist',
         'mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,mpeg,mpegts,mpegvideo,flv,asf,ogg,heif,nut,rm,dv,wtv,ivf,obu,'
         'h264,hevc,m4v,yuv4mpegpipe,wav,w64,flac,mp3,aac,ac3,eac3,dts,truehd,mlp,aiff,caf,au,ape,wv,tta,tak,mpc,mpc8,'
         'amr,amrnb,amrwb,dsf,iff,shn,voc,loas,'
         'image2,jpeg_pipe,png_pipe,webp_pipe,jpegxl_pipe,tiff_pipe,bmp_pipe,gif,ico,apng,svg_pipe,qoi_pipe,j2k_pipe,'
         'pam_pipe,pbm_pipe,pgm_pipe,ppm_pipe,pcx_pipe,sgi_pipe,sunrast_pipe,xbm_pipe,xpm_pipe,xwd_pipe,dds_pipe,'
         'hdr_pipe,webp_anim,jpegxl_anim,'
         'ass,webvtt,subviewer,subviewer1,sami,lrc,microdvd,srt']
SEEK_GOP = 15  # frames from one key frame to the next in the H.264 copies
LONG_GOP = 30  # --seek: an H.264 video with key frames further apart gets a copy


class Cancelled(Exception):
    pass


class Media:
    def __init__(self, streams, duration, gap=None):
        self.video = next((s for s in streams if s['codec_type'] == 'video' and s.get('width') and s.get('height')
                           and not s.get('disposition', {}).get('attached_pic')), None)
        self.audio = [s for s in streams if s['codec_type'] == 'audio']
        self.codecs = [s['codec_name'] for s in self.audio]
        self.subtitles = [s for s in streams if s['codec_type'] == 'subtitle']
        self.duration = duration
        self.gap = gap


def last_line(data):
    lines = data.decode('utf-8', 'replace').strip().splitlines()
    return lines[-1] if lines else ''


def identity(path):
    st = path.stat()
    return hashlib.sha256(os.fsencode(path) + ('/%s/%s/v1' % (st.st_size, st.st_mtime_ns)).encode()).hexdigest()[:24]


# One isolated libavformat process per active preparation thread. Each
# request opens its own input, so replacements cannot return stale metadata.
_probe_worker = threading.local()


def _native_probe(path, mode=b'P'):
    if os.environ.get('PRNUX_NATIVE_MEDIA', '1') != '1':
        return None
    raw = os.fsencode(path)
    if not raw.startswith(b'/') or len(raw) >= 4096 or b'\0' in raw:
        return None
    if not hasattr(_probe_worker, 'channel'):
        import atexit
        import socket
        script = Path(__file__).resolve()
        helper = script.parent.parent / 'lib/premierenux-probe'
        _probe_worker.channel = None
        try:
            if not os.access(helper, os.X_OK) or helper.stat().st_mtime_ns < script.stat().st_mtime_ns:
                return None
            client, child = socket.socketpair()
            with child:
                try:
                    proc = subprocess.Popen([helper], stdin=child, stdout=child, stderr=subprocess.DEVNULL)
                except OSError:
                    client.close()
                    return None
        except OSError:
            return None

        def stop():
            client.close()
            if proc.poll() is None:
                proc.kill()
            proc.wait()

        atexit.register(stop)
        _probe_worker.channel = (client, stop)
    if not _probe_worker.channel:
        return None
    client, stop = _probe_worker.channel
    try:
        client.settimeout(60 if mode != b'P' else 20)
        client.sendall(mode + raw + b'\0')
        response = bytearray()
        while len(response) < 1024 * 1024:
            chunk = client.recv(65536)
            if not chunk:
                break
            response.extend(chunk)
            if response.endswith(b'\n'):
                return json.loads(response)
    except TimeoutError as exc:
        stop()
        _probe_worker.channel = None
        raise subprocess.TimeoutExpired(['ffprobe', str(path)], 60 if mode != b'P' else 20) from exc
    except (OSError, ValueError):
        pass
    stop()
    _probe_worker.channel = None
    return None


def probe(path, seek=False):
    native_info = _native_probe(path, b'S' if seek else b'P')
    if isinstance(native_info, dict) and 'streams' in native_info:
        return Media(native_info['streams'], native_info.get('duration'), native_info.get('gap'))
    command = ['ffprobe', '-v', 'error', *INPUT, '-show_entries',
               'format=duration:stream=codec_type,codec_name,pix_fmt,width,height,nb_frames,duration,sample_fmt,'
               'bits_per_raw_sample,sample_rate:stream_disposition=attached_pic', '-of', 'json', str(path)]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
    if result.returncode:
        reason = last_line(result.stderr)
        raise subprocess.CalledProcessError(result.returncode, command, stderr=reason.replace(str(path) + ': ', '', 1))
    info = json.loads(result.stdout)
    try:
        duration = float(info.get('format', {}).get('duration'))
    except (TypeError, ValueError):
        duration = None
    return Media(info.get('streams', []), duration)


def keyframe_gap(path, packets=600):
    """The most frames between two key frames among the first video packets (that many when there is only one)."""
    if packets == 600:
        gap = _native_probe(path, b'K')
        if isinstance(gap, int) and gap > 0:
            return gap
    command = ['ffprobe', '-v', 'error', *INPUT, '-select_streams', 'V:0', '-read_intervals', '%%+#%d' % packets,
               '-show_entries', 'packet=flags', '-of', 'csv=p=0', str(path)]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, timeout=60, check=True)
    keys = [i for i, flags in enumerate(result.stdout.decode('ascii', 'replace').split()) if flags.startswith('K')]
    if len(keys) < 2:
        return packets
    return max(b - a for a, b in zip(keys, keys[1:]))


def is_h264(video):
    return video['codec_name'] == 'h264' and video.get('pix_fmt') in ('yuv420p', 'yuvj420p')


def native(ext, media):
    video, audio = media.video, media.codecs
    if not video:
        return ext in ('mp4', 'm4v', 'mov') and bool(audio) and all(a == 'aac' for a in audio)
    return ((ext in ('mp4', 'm4v', 'mov') and is_h264(video) and all(a == 'aac' for a in audio))
            or (ext == 'mov' and video['codec_name'] == 'prores' and all(a.startswith('pcm_') for a in audio)))


def wav_codec(stream):
    """PCM as wide as the decoded samples: 16 or 24 bits, or 32-bit float for float samples (lossy codecs)."""
    fmt = stream.get('sample_fmt', '')
    bits = int(stream.get('bits_per_raw_sample') or 0)
    if fmt.startswith(('u8', 's16')):
        return 'pcm_s16le'
    if fmt.startswith('s32') and bits <= 24:
        return 'pcm_s24le'
    return 'pcm_f32le'


def run_ffmpeg(command, duration=None, progress=None, cancel=None):
    """Runs FFmpeg, reports the share of the duration done to progress() and stops it when cancel() is true."""
    if not progress and not cancel:
        subprocess.run(command, stdin=subprocess.DEVNULL, check=True)
        return
    command = command[:1] + ['-progress', 'pipe:1', '-nostats', '-stats_period', '0.25'] + command[1:]
    with tempfile.TemporaryFile() as errors, subprocess.Popen(command, stdin=subprocess.DEVNULL,
                                                               stdout=subprocess.PIPE, stderr=errors) as proc:
        pending = b''
        while True:
            if cancel and cancel():
                proc.kill()
                raise Cancelled()
            if not select.select([proc.stdout], [], [], .2)[0]:
                continue
            chunk = os.read(proc.stdout.fileno(), 65536)
            if not chunk:
                break
            *lines, pending = (pending + chunk).split(b'\n')
            for line in lines:
                if line.startswith(b'out_time_us=') and duration and progress:
                    try:
                        progress(min(max(int(line[12:]) / 1e6 / duration, 0), 1))
                    except ValueError:
                        pass
        if proc.wait():
            errors.seek(0)
            raise subprocess.CalledProcessError(proc.returncode, command, stderr=last_line(errors.read()))


def vaapi_device():
    """The render node of an AMD or Intel GPU, else None."""
    for dev in sorted(Path('/dev/dri').glob('renderD*')):
        try:
            vendor = int((Path('/sys/class/drm') / dev.name / 'device/vendor').read_text().strip(), 16)
        except (OSError, ValueError):
            continue
        if vendor in (0x1002, 0x8086):  # AMD or Intel: VAAPI
            return str(dev)
    return None


def gpu_encoder():
    """The GPU encoder for editing copies: 'cuda' (NVIDIA), 'vaapi' (AMD or Intel), or None."""
    if Path('/dev/nvidia0').exists():
        return 'cuda'
    return 'vaapi' if vaapi_device() else None


def encode(src, tmp, media, force, gpu, seek=False, progress=None, cancel=None):
    video, audio = media.video, media.codecs
    vaapi = (gpu == 'vaapi' and video.get('pix_fmt') == 'yuv420p' and video['codec_name'] in ('av1', 'vp9', 'hevc', 'h264')
             and video['width'] % 2 == 0 and video['height'] % 2 == 0)
    device = vaapi_device() if vaapi else None
    vaapi = bool(device)
    cuda = (gpu == 'cuda' and video.get('pix_fmt') == 'yuv420p' and video['codec_name'] in ('av1', 'vp9', 'hevc', 'h264')
            and video['width'] % 2 == 0 and video['height'] % 2 == 0)
    command = ['ffmpeg', '-nostdin', '-loglevel', 'error', '-xerror', '-y', '-threads', '4']
    if cuda:
        command += ['-hwaccel', 'cuda', '-hwaccel_output_format', 'cuda']
    elif vaapi:
        command += ['-vaapi_device', device, '-hwaccel', 'vaapi', '-hwaccel_output_format', 'vaapi']
    command += [*INPUT, '-i', str(src)]
    if tmp.suffix == '.srt':
        command += ['-map', '0:s:0', '-c:s', 'srt']
    elif tmp.suffix == '.wav':
        stream = media.audio[0]
        command += ['-map', '0:a:0', '-map_chapters', '-1', '-c:a', wav_codec(stream), '-rf64', 'auto']
        if int(stream.get('sample_rate') or 0) > 192000:  # DSD
            command += ['-ar', '96000']
    elif tmp.suffix == '.png':
        command += ['-map', '0:V:0', '-frames:v', '1', '-update', '1', '-c:v', 'png', '-compression_level', '3']
    else:
        command += ['-map', '0:V:0', '-map', '0:a?', '-map_chapters', '-1', '-movflags', '+faststart']
        if tmp.suffix == '.mov':
            alpha = video.get('pix_fmt', '').startswith(('rgba', 'bgra', 'yuva', 'gbrap', 'argb', 'pal8', 'ya'))
            command += ['-c:v', 'prores_ks', '-threads:v', '4', '-profile:v', '4' if alpha else '1',
                        '-pix_fmt', 'yuva444p10le' if alpha else 'yuv422p10le', '-c:a', 'pcm_s16le', '-ar', '48000']
        else:
            if is_h264(video) and not force and not seek:
                command += ['-c:v', 'copy']
            else:
                if vaapi:
                    command += ['-vf', 'format=nv12|vaapi,hwupload']
                elif not cuda:
                    command += ['-vf', 'pad=ceil(iw/2)*2:ceil(ih/2)*2,format=yuv420p']
                command += ['-fps_mode', 'vfr']
                if cuda:
                    command += ['-c:v', 'h264_nvenc', '-preset', 'p4', '-rc', 'vbr', '-cq', '16', '-b:v', '0']
                elif vaapi:
                    command += ['-c:v', 'h264_vaapi', '-rc_mode', 'CQP', '-qp', '16']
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
    run_ffmpeg(command, media.duration, progress, cancel)
    if tmp.stat().st_size >= budget:
        raise OSError('Editing copy exceeded the available space')


def tidy_srt(path):
    """A cue without an end (the last line of LRC or SAMI) shows for 3 seconds."""
    stamp = r'(\d+):(\d\d):(\d\d),(\d\d\d)'

    def ms(h, m, s, f):
        return ((int(h) * 60 + int(m)) * 60 + int(s)) * 1000 + int(f)

    def fix(match):
        start, end = ms(*match.group(1, 2, 3, 4)), ms(*match.group(5, 6, 7, 8))
        if start < end <= start + 3600000:
            return match.group(0)
        end = start + 3000
        return '%s --> %02d:%02d:%02d,%03d' % (match.group(0).split(' --> ')[0], end // 3600000, end // 60000 % 60,
                                                end // 1000 % 60, end % 1000)
    text = path.read_text(encoding='utf-8', errors='surrogateescape')
    path.write_text(re.sub(stamp + ' --> ' + stamp, fix, text), encoding='utf-8', errors='surrogateescape')


def prepare(src, out, force=False, seek=False, progress=None, cancel=None):
    src = Path(src).absolute()
    ext = src.suffix[1:].lower()
    if not src.is_file() or ext not in KINDS:
        raise ValueError('Expected a supported local media file')
    # A short copy also works around legacy Windows path limits in importers.
    long_path = len(os.fsencode(src)) >= 248
    if ext in NATIVE and not force and not long_path:
        return src
    key = identity(src)
    out = Path(out).absolute()
    out.mkdir(parents=True, exist_ok=True)
    name = re.sub('[^a-zA-Z0-9_-]+', '_', src.stem).strip('_')[:48] or 'clip'
    stem = name + '-' + key + ('-forced' if force else '')

    def cached():
        for suffix in ('.mp4', '.mov', '.png', '.wav', '.srt'):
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
    media = probe(src, seek=seek and not force)
    video = media.video
    if ext in CAPTION or ext == 'srt':
        if not media.subtitles:
            raise ValueError('No text subtitles')
        suffix = '.srt'
    elif video:
        fmt = video.get('pix_fmt', '')
        if ext in PICTURE | NATIVE_PICTURE and not (ext == 'gif' and int(video.get('nb_frames', 1)) > 1):
            suffix = '.png'
        elif '10' in fmt or '12' in fmt or fmt.startswith(('rgba', 'bgra', 'yuva', 'gbrap', 'argb', 'pal8', 'ya')):
            suffix = '.mov'
        else:
            suffix = '.mp4'
    elif media.audio and ext not in PICTURE | NATIVE_PICTURE:
        suffix = '.wav'
    else:
        raise ValueError('No video or image stream' if ext in PICTURE | NATIVE_PICTURE else 'No video or sound')
    seek = (seek and not force and suffix == '.mp4' and is_h264(video)
            and (media.gap or keyframe_gap(src)) > LONG_GOP)
    if identity(src) != key:
        raise ValueError('Source changed during probe')
    if not force and not seek and not long_path and native(ext, media):
        return src
    with (out / '.prepare.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        ready = cached()
        if ready:
            return ready
        if seek:
            stem += '-seek'
        target = out / (stem + suffix)
        fd, filename = tempfile.mkstemp(dir=out, prefix='.converting-', suffix=suffix)
        os.close(fd)
        tmp = Path(filename)
        try:
            gpu = (gpu_encoder() if (suffix == '.mp4' and (force or seek or not is_h264(video))
                                     and min(video['width'], video['height']) >= 128) else None)
            try:
                encode(src, tmp, media, force, gpu, seek, progress, cancel)
            except subprocess.CalledProcessError:
                if not gpu:
                    raise
                encode(src, tmp, media, force, None, seek, progress, cancel)
            new = probe(tmp)
            if suffix == '.srt':
                if [s['codec_name'] for s in new.subtitles] != ['subrip']:
                    raise ValueError('Output track check failed')
                tidy_srt(tmp)
            elif suffix == '.wav':
                if new.video or len(new.audio) != 1 or not new.codecs[0].startswith('pcm_'):
                    raise ValueError('Output track check failed')
            elif len(new.audio) != len(media.audio) or not new.video or new.video['codec_name'] not in ('png', 'h264', 'prores'):
                raise ValueError('Output track check failed')
            if (video and video.get('duration') and new.video and new.video.get('duration') and suffix != '.png'
                    and float(new.video['duration']) + .25 < float(video['duration'])):
                raise ValueError('Incomplete video')
            if identity(src) != key:
                raise ValueError('Source changed during conversion')
            os.replace(tmp, target)
            return target
        finally:
            tmp.unlink(missing_ok=True)


def describe(exc):
    if isinstance(exc, subprocess.CalledProcessError):
        detail = exc.stderr if isinstance(exc.stderr, str) else ''
        return ('FFmpeg could not read it' if exc.cmd[0] == 'ffprobe' else 'FFmpeg could not convert it') + (
            ': ' + detail if detail else '')
    if isinstance(exc, subprocess.TimeoutExpired):
        return 'FFmpeg took too long to read it'
    if isinstance(exc, OSError):
        return exc.strerror or str(exc)
    if isinstance(exc, KeyError):
        return 'Unexpected FFmpeg output (%s)' % exc
    return str(exc)


def write_atomic(folder, name, data):
    tmp = folder / ('.' + name)
    tmp.write_bytes(data)
    os.replace(tmp, folder / name)


def serve_paths(output):
    """Answers one path after the other until the input ends (see --serve)."""
    pending = b''
    while True:
        chunk = os.read(0, 65536)
        if not chunk:
            return
        *paths, pending = (pending + chunk).split(b'\0')
        for name in paths:
            try:
                ready = os.fsencode(prepare(os.fsdecode(name), output))
            except Exception as exc:  # each file gets its answer
                print('prepare_media: %s: %s' % (os.fsdecode(name), describe(exc)), file=sys.stderr, flush=True)
                ready = b''
            os.write(1, ready + b'\0')


def serve_import(job):
    """Makes the copies for one choice in Wine's file dialog (see --import)."""
    job = Path(job)
    files = [Path(os.fsdecode(n)) for n in (job / 'request').read_bytes().split(b'\0') if n]
    output = os.environ.get('PRNUX_MEDIA_OUTPUT') or (os.environ.get('PRNUX_HOME', '') and
                                                     os.path.join(os.environ['PRNUX_HOME'], 'editing-copies'))
    state = {'done': 0.0, 'text': 'Starting'}
    stop = threading.Event()

    def cancelled():
        return (job / 'cancel').exists() or not job.is_dir()

    def heartbeat():  # the dialog takes the tool to be gone when the count stays for 30 seconds
        count = 0
        while not stop.is_set():
            line = '%d\t%d\t%s' % (count, round(state['done'] * 1000 / max(len(files), 1)), state['text'])
            try:
                write_atomic(job, 'status', line.encode('utf-8', 'replace'))
            except OSError:
                return
            count += 1
            stop.wait(.25)

    beat = threading.Thread(target=heartbeat, daemon=True)
    beat.start()
    lines = []
    try:
        for i, path in enumerate(files):
            if cancelled():
                raise Cancelled()
            state.update(done=i, text='%d of %d: %s' % (i + 1, len(files), path.name[:80]))

            def progress(share, i=i):
                state['done'] = i + share
            try:
                if not output:
                    raise ValueError('No folder for editing copies (PRNUX_MEDIA_OUTPUT)')
                ready = prepare(path, output, progress=progress, cancel=cancelled)
                lines.append(b'same' if ready == path.absolute() else b'copy\t' + os.fsencode(ready))
            except Cancelled:
                raise
            except Exception as exc:  # each file gets its line
                message = re.sub(r'\s+', ' ', describe(exc)).strip()[:300]
                print('prepare_media: %s: %s' % (path, message), file=sys.stderr)
                lines.append(b'error\t' + message.encode('utf-8', 'replace'))
    except Cancelled:
        lines += [b'error\tStopped'] * (len(files) - len(lines))
    finally:
        stop.set()
        beat.join()
    try:
        write_atomic(job, 'result', b''.join(line + b'\n' for line in lines))
    except OSError:
        pass  # the dialog went away


if __name__ == '__main__':
    args = sys.argv[1:]
    if args == ['--types']:
        print(';'.join(sorted(DIALOG)))
        sys.exit(0)
    if args[:1] == ['--import'] and len(args) == 2:
        serve_import(args[1])
        sys.exit(0)
    if args[:1] == ['--serve'] and len(args) == 2:
        serve_paths(args[1])
        sys.exit(0)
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
            print('%s: %s' % (filename, describe(exc)), file=sys.stderr)
            failed = True
    sys.exit(int(failed))
