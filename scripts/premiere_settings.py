#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Settings that Premiere Pro needs under Wine. launch_premiere.sh runs this before each start.

    premiere_settings.py USER_DIR VERSION [MME_MS]

USER_DIR is the Windows user folder in the prefix (drive_c/users/<name>), VERSION the name of Premiere's settings
folders (26.0 for Premiere Pro 2026, 27.0 for 2027; empty when unknown). MME_MS is the latency of Premiere's sound
output for the runner: 30 ms (the default) with Wine's own winmm.dll, 20 with the winmm.dll and winepulse.so of
wine-speed/, which launch_premiere.sh looks for. A setting is written only when it differs, so a second run changes nothing. A file that
does not exist yet is created with these settings alone; Premiere adds its own entries when it saves it. A new
preferences file also starts with media analysis off, which Premiere's Import view can turn back on. The settings were
checked with Premiere Pro 26.5.2; 27 and newer get them as 26 does. Version 25 gets the interface setting, in a
preferences file that Premiere has written, and two of the monitor display entries; older versions get only the
start-up report setting, in a file that Premiere has written. Prints one line per change.

    PRNUX_PREMIERE_SETTINGS=0   leaves the Debug Database and the preferences alone
    PRNUX_PLAYBACK_BUFFER=1    allows more frames ahead on 27.0 (0 restores the defaults)
    PRNUX_SCR_DIALOG=1          keeps the System Compatibility Report at start
"""
import glob
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

# Debug Database entries (checked with Premiere Pro 26.5.2): name, value, Premiere's own default
DEBUG = [
    # With the CUDA renderer the Program monitor stays white or black on the DirectX display path. These three draw
    # the monitors another way; the renderer stays "Mercury Playback Engine GPU Acceleration (CUDA)".
    ('DS.DisableDirectXDisplay', 'true', 'false'),
    ('Player.DirectXAcceleratedRenderer', 'false', 'true'),
    ('GF.DisableAcceleratedDisplay', 'true', 'false'),
    # Panels are drawn completely after a change, and soon after a resize (Premiere waits 250 ms).
    ('DS.ForceDrawingSessionSync', 'true', 'false'),
    ('Player.RedrawAfterResizeDelayMs', '25', '250'),
    # The points of pen, ellipse and rectangle masks are drawn in the Program monitor and can be dragged.
    ('NewMasking.ForceSoftwareMode', 'true', 'false'),
]

# A larger queue lets Premiere use spare time before a slow effect. It also holds
# more decoded frames, so change it only on request and only on the tested version.
PLAYBACK_BUFFER = [
    ('PlayerMain.MaxQueuedFrames', '600', '300'),
    ('PlayerMain.MaxOutstandingPendingAheadOfPlayback', '96', '16'),
    # Start preparing the next few seconds when the editor parks the playhead.
    # Both zeros let Premiere choose its own prefetch limits again.
    ('SpeculativePrefetcher.OverrideSpeculativePrefetchDistance', '300', '0'),
    ('SpeculativePrefetcher.OverrideOutstandingPrefetchesStopped', '16', '0'),
]

# The monitor display path of Premiere 25 (the same entries exist in its Debug Database): with the CUDA renderer the
# Program monitor stays white or black on the DirectX path, so it is drawn another way; the renderer stays
# "Mercury Playback Engine GPU Acceleration (CUDA)".
MONITOR = [
    ('DS.DisableDirectXDisplay', 'true', 'false'),
    ('Player.DirectXAcceleratedRenderer', 'false', 'true'),
]

# Preferences: the interface drawn by the GPU leaves panels black and puts labels of Effect Controls on top of each
# other ("Unassigned Masks" over "Motion"), so the interface is drawn by the CPU. Video stays on the GPU.
GPU_UI = 'MZ.Prefs.UseGpuAcceleration'
# Media analysis (search for visuals or audio, with a visual and a face analyzer) decodes every imported clip.
# Importing 8 clips kept the video decoder busy for 3.6 minutes; Premiere dropped 1110 of 1230 frames while it played
# a clip from the same hard disk meanwhile. Only a new preferences file gets it off; the
# setting is the user's afterwards ("Media analysis" in the Import view).
ANALYSIS = 'BE.Prefs.MediaIntelligence.AnalyzeImportedMediaForMISO'
# Premiere's audio class under Wine is MME, whose own latency default is 200 ms. With Wine's own winmm.dll 30 ms played
# without a gap (25 left one of 10 ms). wine-speed/'s winmm.dll hands each buffer on at once and gives it back as soon
# as its winepulse.so has played it, and a test program had no gap with 10 ms queued (docs/performance.md, sound): 20 ms
# with them. Both are PremiereNux's own values and follow the runner's files (Premiere's 200 too); another latency
# chosen in Premiere stays.
AUDIO = 'App.Prefs.AudioHardwareSetup'
MME_DEFAULT, MME_STOCK, MME_FAST = 200, 30, 20
AUDIO_SETUP = {
    'abe.io.audio.classes': [
        {'abe.io.audio.asio.inputdevicename': '', 'abe.io.audio.asio.inputdeviceuid': '',
         'abe.io.audio.asio.ioblocksize': 512, 'abe.io.audio.asio.masterdevice': False,
         'abe.io.audio.asio.max.ioblocksize': 0, 'abe.io.audio.asio.min.ioblocksize': 0,
         'abe.io.audio.asio.outputdevicename': '', 'abe.io.audio.asio.outputdeviceuid': '',
         'abe.io.audio.asio.samplerate': 44100, 'abe.io.audio.asio.srvalue': [],
         'abe.io.audio.class.default': False, 'abe.io.audio.class.id': 1634953583},
        {'abe.io.audio.class.default': True, 'abe.io.audio.class.id': 1835885856,
         'abe.io.audio.mme.inputdevicename': '', 'abe.io.audio.mme.inputdeviceuid': '22222222-2222-2222-2222-22222222',
         'abe.io.audio.mme.latency': MME_STOCK, 'abe.io.audio.mme.masterdevice': False,
         'abe.io.audio.mme.outputdevicename': 'System Default - Speakers (PulseAudio Output)',
         'abe.io.audio.mme.outputdeviceuid': '11111111-1111-1111-1111-11111111', 'abe.io.audio.mme.samplerate': 48000},
    ],
    'abe.io.audio.outputonly': False,
    'abe.io.audio.userdata': {
        'abe.io.audio.DefaultDeviceClassID': {'type': 'std::uint32_t', 'value': 1835885856},
        'abe.io.audio.UseDocumentSamplerate': {'type': 'bool', 'value': False},
    },
}
# The frame of a preferences file as Premiere Pro 26 writes it
NEW_PREFS = ('<?xml version="1.0" encoding="UTF-8"?>\n<PremiereData Version="3">\n\t<Preferences ObjectRef="1"/>\n'
             '\t<Preferences ObjectID="1" ClassID="f06902ec-e637-4744-a586-c26202143e36" Version="30">\n'
             '\t\t<Properties Version="1">\n\t\t</Properties>\n\t</Preferences>\n</PremiereData>\n').encode()
PROPERTIES = b'<Properties Version="1">'


def guarded(step, path):
    """Runs step(path); a file that cannot be read or written is left as it is."""
    try:
        step(path)
    except (OSError, ValueError, SyntaxError) as e:  # JSON errors are ValueErrors, XML ones SyntaxErrors
        print('left as is: %s (%s)' % (path, e))


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + '.tmp', 'wb') as f:
        f.write(data)
    os.replace(path + '.tmp', path)


def debug_database(path, rows=DEBUG):
    want = {name: value for name, value, _ in rows}
    try:
        with open(path, 'rb') as f:
            text = f.read().decode('utf-8', 'surrogateescape')
    except FileNotFoundError:
        text = None
    if text is None:
        write(path, ''.join('%s\t%s\t%s\r\n' % row for row in rows).encode())
        print('created %s: %s' % (path, ', '.join('%s=%s' % (n, v) for n, v, _ in rows)))
        return
    nl = '\r\r\n' if '\r\r\n' in text else '\r\n' if '\r\n' in text else '\n'
    lines, seen, changed = text.split('\n'), set(), []
    for i, line in enumerate(lines):
        body = line.rstrip('\r')
        cols = body.split('\t')
        if cols[0] in want and len(cols) >= 2:
            seen.add(cols[0])
            if cols[1] != want[cols[0]]:
                cols[1] = want[cols[0]]
                lines[i] = '\t'.join(cols) + line[len(body):]
                changed.append(cols[0])
    text = '\n'.join(lines)
    missing = [row for row in rows if row[0] not in seen]
    if missing:
        if text and not text.endswith('\n'):
            text += nl
        text += ''.join('%s\t%s\t%s%s' % (row + (nl,)) for row in missing)
    if changed or missing:
        write(path, text.encode('utf-8', 'surrogateescape'))
        print('%s: %s' % (path, ', '.join('%s=%s' % (n, want[n]) for n in changed + [row[0] for row in missing])))


def xml_text(value):
    return value.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')


def set_property(data, name, value):
    """Returns data with <name>value</name> in the preferences' property list (added when it is missing)."""
    tag = re.escape(name.encode())
    element = b'<%s>%s</%s>' % (name.encode(), value, name.encode())
    m = re.search(rb'<' + tag + rb'>([^<]*)</' + tag + rb'>', data)
    if m:
        return data if m.group(1) == value else data[:m.start()] + element + data[m.end():]
    at = data.find(PROPERTIES)
    if at < 0:
        raise ValueError('no <Properties Version="1"> in the preferences')
    at += len(PROPERTIES)
    return data[:at] + b'\n\t\t\t' + element + data[at:]


def preferences_file(path, full=True, mme=MME_STOCK):
    # full: every setting; else only the interface setting, and only in a file that Premiere has written (the frame of a
    # new file is the one of Premiere 26). mme: the MME latency for the runner, in place of Premiere's default and of
    # PremiereNux's other value
    try:
        with open(path, 'rb') as f:
            data = f.read()
    except FileNotFoundError:
        if not full:
            return
        data = None
    new = NEW_PREFS if data is None else data
    done = []
    old, new = new, set_property(new, GPU_UI, b'false')
    if new != old:
        done.append(GPU_UI + '=false')
    if data is None:
        new = set_property(new, ANALYSIS, b'false')
        done.append(ANALYSIS + '=false')
    if full:
        divisor = os.environ.get('PRNUX_PREVIEW_DIVISOR')
        if divisor in ('1', '2', '4'):
            for mode in ('Playback', 'Scrubbing'):
                name = 'MZ.Sequence.' + mode + 'FractionalResolution'
                old, new = new, set_property(new, name, divisor.encode())
                if new != old:
                    done.append(name + '=' + divisor)
        m = re.search(rb'<App\.Prefs\.AudioHardwareSetup>([^<]*)</App\.Prefs\.AudioHardwareSetup>', new)
        if m:
            raw = m.group(1).decode('utf-8').replace('&lt;', '<').replace('&gt;', '>').replace('&quot;', '"')
            setup = json.loads(raw.replace('&apos;', "'").replace('&amp;', '&'))
            ours = {MME_DEFAULT, MME_STOCK, MME_FAST} - {mme}
            classes = [c for c in setup.get('abe.io.audio.classes', []) if c.get('abe.io.audio.mme.latency') in ours]
            for c in classes:
                c['abe.io.audio.mme.latency'] = mme
            if classes:
                new = set_property(new, AUDIO, xml_text(json.dumps(setup, separators=(',', ':'), ensure_ascii=False)).encode())
                done.append('MME latency %d ms' % mme)
        else:
            setup = json.loads(json.dumps(AUDIO_SETUP))
            for c in setup['abe.io.audio.classes']:
                if 'abe.io.audio.mme.latency' in c:
                    c['abe.io.audio.mme.latency'] = mme
            new = set_property(new, AUDIO, xml_text(json.dumps(setup, separators=(',', ':'))).encode())
            done.append('MME output at %d ms' % mme)
    if new == data:
        return
    ET.fromstring(new)  # still well-formed, or nothing is written
    write(path, new)
    print('%s %s: %s' % ('created' if data is None else 'updated', path, ', '.join(done)))


def preferences(folder, user, full=True, mme=MME_STOCK):
    # Premiere keeps its preferences in Profile-<Windows user>; other profiles (a Creative Cloud one) only when it has them
    name = 'Adobe Premiere Pro Prefs'
    own = os.path.join(folder, 'Profile-' + user, name)
    for path in [own] + sorted(set(glob.glob(os.path.join(folder, 'Profile-*', name))) - {own}):
        guarded(lambda path: preferences_file(path, full, mme), path)


def no_startup_report(path, create):
    # Premiere ignores (and replaces) a state without the two entries of its own, so a new file gets them empty
    try:
        with open(path, encoding='utf-8') as f:
            state = json.load(f)
    except FileNotFoundError:
        if not create:
            return
        state = {}
    if not isinstance(state, dict):
        return
    new = dict(state)
    new.setdefault('last_match_job', '')
    new.setdefault('warn_matches', [])
    new['show_issues_at_startup'] = False
    if new == state:
        return
    state = new
    write(path, json.dumps(state, separators=(',', ':')).encode())
    print('%s: show_issues_at_startup=false' % path)


def main():
    user_dir, version = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else ''
    mme = int(sys.argv[3]) if len(sys.argv) > 3 and sys.argv[3].isdigit() and int(sys.argv[3]) > 0 else MME_STOCK
    apply(user_dir, version, mme)


def apply(user_dir, version, mme):
    roaming = os.path.join(user_dir, 'AppData', 'Roaming', 'Adobe', 'Premiere Pro')
    major = version.split('.')[0]
    checked = major.isdigit() and int(major) >= 26  # the versions these settings were checked with
    ui_checked = major.isdigit() and int(major) >= 25  # 25: the interface and monitor settings, checked with 25
    if os.environ.get('PRNUX_SCR_DIALOG', '0') != '1':
        # before the first start of a checked version the file is created, so that the report does not show even once
        for folder in [os.path.join(roaming, version)] if version else glob.glob(os.path.join(roaming, '*', '')):
            guarded(lambda path: no_startup_report(path, checked), os.path.join(folder, 'SCRPriorState.json'))
    if os.environ.get('PRNUX_PREMIERE_SETTINGS', '1') != '0' and checked:
        rows = DEBUG
        buffer = os.environ.get('PRNUX_PLAYBACK_BUFFER')
        if version == '27.0' and buffer in ('0', '1'):
            rows = DEBUG + [(key, value if buffer == '1' else default, default)
                            for key, value, default in PLAYBACK_BUFFER]
        guarded(lambda path: debug_database(path, rows), os.path.join(roaming, version, 'Debug Database.txt'))
        preferences(os.path.join(user_dir, 'Documents', 'Adobe', 'Premiere Pro', version),
                    os.path.basename(os.path.normpath(user_dir)), full=True, mme=mme)
    elif os.environ.get('PRNUX_PREMIERE_SETTINGS', '1') != '0' and ui_checked:
        # 25.x: the interface drawn by the GPU gives buttons and fields odd shapes, so the CPU draws it, and the monitors
        # avoid the DirectX display path (needed with the CUDA renderer); the other settings were checked with 26 only
        guarded(lambda path: debug_database(path, MONITOR), os.path.join(roaming, version, 'Debug Database.txt'))
        preferences(os.path.join(user_dir, 'Documents', 'Adobe', 'Premiere Pro', version),
                    os.path.basename(os.path.normpath(user_dir)), full=False)


if __name__ == '__main__':
    main()
