#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 noxygalaxy (i worked a lot on this thing)
# Links Premiere plug-ins and CEP extensions into the Wine prefix. A location can be a Windows root, a MediaCore or CEP
# extensions folder, a single plug-in or extension folder, or a folder from the Windows layout (Program Files,
# ProgramData, users' AppData), which is linked at the same path in the prefix. With --register the plug-ins' registry
# entries are set through wine. Prints one line per change; returns 1 on error.
#
#   premiere_ext.py [--register] USER_DIR LOCATION...

import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile

MEDIA_CORE = ('Program Files', 'Adobe', 'Common', 'Plug-ins', '7.0', 'MediaCore')
CEP_EXTENSIONS = ('AppData', 'Roaming', 'Adobe', 'CEP', 'extensions')
PLUGIN_FILES = ('.prm', '.aex')
MARKER = '.premierenux-source'
VOUKODER_CLSID = '{E9661BFA-4B8E-4217-BCD8-24074D75000B}'


def child_ci(parent, name):
    try:
        entries = os.listdir(parent)
    except OSError:
        return None
    if name in entries:
        return name
    low = name.lower()
    for entry in entries:
        if entry.lower() == low:
            return entry
    return None


def parts_ci(base, parts):
    path = base
    for part in parts:
        name = child_ci(path, part)
        if name is None:
            return None
        path = os.path.join(path, name)
    return path


def is_extension(path):
    manifest = parts_ci(path, ('CSXS', 'manifest.xml'))
    return manifest is not None and os.path.isfile(manifest)


def link(src, target_dir, kind):
    src = os.path.realpath(src)
    dst = os.path.join(target_dir, os.path.basename(src))
    if os.path.islink(dst):
        if os.readlink(dst) == src:
            print('%s already linked: %s -> %s' % (kind, dst, src))
            return True
        os.unlink(dst)
    elif os.path.lexists(dst):
        print('%s not linked, there is a file or folder of that name: %s' % (kind, dst), file=sys.stderr)
        return False
    try:
        os.makedirs(target_dir, exist_ok=True)
        os.symlink(src, dst)
    except OSError as exc:
        print('%s not linked: %s (%s)' % (kind, dst, exc), file=sys.stderr)
        return False
    print('%s linked: %s -> %s' % (kind, dst, src))
    return True


def mirror_plugin(src, target_dir):
    # Premiere does not walk into linked folders when it scans MediaCore, so the folders are real and the files linked.
    src = os.path.realpath(src)
    dst = os.path.join(target_dir, os.path.basename(src))
    marker = os.path.join(dst, MARKER)
    owned = False
    if os.path.islink(dst):
        os.unlink(dst)
    elif os.path.isdir(dst) and os.path.isfile(marker):
        owned = True
        try:
            with open(marker) as f:
                old = f.read().strip()
        except OSError:
            old = src
        shutil.rmtree(dst)
        owned = old == src
    elif os.path.lexists(dst):
        print('plugin not linked, there is a file or folder of that name: %s' % dst, file=sys.stderr)
        return False
    try:
        os.makedirs(dst, exist_ok=True)
        with open(marker, 'w') as f:
            f.write(src + '\n')
        for root, dirs, files in os.walk(src):
            dirs[:] = sorted(d for d in dirs if not d.startswith('.'))
            rel = os.path.relpath(root, src)
            target_root = dst if rel == '.' else os.path.join(dst, rel)
            os.makedirs(target_root, exist_ok=True)
            for d in dirs:
                os.makedirs(os.path.join(target_root, d), exist_ok=True)
            for f in sorted(files):
                if f.startswith('.'):
                    continue
                target = os.path.join(target_root, f)
                if os.path.lexists(target):
                    os.unlink(target)
                os.symlink(os.path.realpath(os.path.join(root, f)), target)
    except OSError as exc:
        print('plugin not linked: %s (%s)' % (dst, exc), file=sys.stderr)
        return False
    print('plugin %s: %s -> %s' % ('already linked' if owned else 'linked', dst, src))
    return True


def add_extension_root(root, cep_dir):
    try:
        entries = sorted(e for e in os.listdir(root) if not e.startswith('.'))
    except OSError as exc:
        print('cannot read %s: %s' % (root, exc), file=sys.stderr)
        return False
    exts = [e for e in entries if os.path.isdir(os.path.join(root, e)) and is_extension(os.path.join(root, e))]
    if not exts:
        print('no extensions in: %s' % root, file=sys.stderr)
        return False
    ok = True
    for e in exts:
        ok = link(os.path.join(root, e), cep_dir, 'extension') and ok
    return ok


def is_windows_root(path):
    return os.path.isdir(os.path.join(path, 'Program Files')) and any(
        os.path.isdir(os.path.join(path, x)) for x in ('Windows', 'ProgramData', 'Users'))


def windows_root_of(path):
    cur = path
    while True:
        parent = os.path.dirname(cur)
        if parent == cur:
            return None
        if is_windows_root(parent):
            return parent
        cur = parent


def under_mediacore(path):
    parts = [p.lower() for p in path.split(os.sep)]
    return any(parts[i] == 'mediacore' and i >= 3 and parts[i - 1] in ('7.0',) and
               parts[i - 2] in ('plug-ins', 'plugins') for i in range(len(parts)))


def map_windows_data(src, winroot, drive_c, user_dir):
    rel = os.path.relpath(src, winroot).split(os.sep)
    base = rel[0].lower()
    if base in ('program files', 'program files (x86)', 'programdata'):
        target = os.path.join(drive_c, *rel)
    elif base == 'users' and len(rel) >= 5 and rel[2].lower() == 'appdata':
        target = os.path.join(user_dir, 'AppData', *rel[3:])
    else:
        return None
    parent = os.path.dirname(target)
    try:
        os.makedirs(parent, exist_ok=True)
    except OSError as exc:
        print('data not linked: %s (%s)' % (target, exc), file=sys.stderr)
        return False
    src = os.path.realpath(src)
    if os.path.islink(target):
        if os.readlink(target) == src:
            print('data already linked: %s -> %s' % (target, src))
            return True
        os.unlink(target)
    elif os.path.lexists(target):
        print('data not linked, there is a file or folder of that name: %s' % target, file=sys.stderr)
        return False
    try:
        os.symlink(src, target)
    except OSError as exc:
        print('data not linked: %s (%s)' % (target, exc), file=sys.stderr)
        return False
    print('data linked: %s -> %s' % (target, src))
    return True


def link_windows_data(winroot, drive_c, media_core, user_dir):
    # Plug-ins keep support files and settings under vendor folders next to MediaCore; link those that match a plug-in.
    names = []
    try:
        for e in os.listdir(media_core):
            p = os.path.join(media_core, e)
            if e.startswith('.'):
                continue
            if os.path.isdir(p) or e.lower().endswith(PLUGIN_FILES):
                names.append(e.lower())
                if e.lower().endswith(PLUGIN_FILES):
                    names.append(os.path.splitext(e)[0].lower())
    except OSError:
        return True
    # Sapphire can install directly under MediaCore without a BorisFX parent.
    if 'sapphire plug-ins' in names:
        names.append('borisfx')
    if any(n.startswith('borisfx') for n in names):
        names.append('genarts')  # Sapphire licenses

    def wanted(name):
        n = name.lower()
        return any(n == x or (len(n) >= 4 and x.startswith(n)) for x in names)

    ok = True
    for base in ('Program Files', 'Program Files (x86)', 'ProgramData'):
        src_base = parts_ci(winroot, (base,))
        if not src_base or not os.path.isdir(src_base):
            continue
        try:
            entries = sorted(e for e in os.listdir(src_base) if not e.startswith('.'))
        except OSError:
            continue
        for e in entries:
            if not wanted(e):
                continue
            src = os.path.join(src_base, e)
            dst = os.path.join(drive_c, base, e)
            if os.path.lexists(dst):
                continue
            try:
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                os.symlink(os.path.realpath(src), dst)
                print('data linked: %s -> %s' % (dst, os.path.realpath(src)))
            except OSError as exc:
                print('data not linked: %s (%s)' % (dst, exc), file=sys.stderr)
                ok = False
    users = parts_ci(winroot, ('Users',))
    if users and os.path.isdir(users):
        for uname in sorted(os.listdir(users)):
            if uname.startswith('.') or uname in ('Public', 'Default', 'Default User', 'All Users'):
                continue
            for sub in ('Roaming', 'Local'):
                src_base = os.path.join(users, uname, 'AppData', sub)
                if not os.path.isdir(src_base):
                    continue
                try:
                    entries = sorted(e for e in os.listdir(src_base) if not e.startswith('.'))
                except OSError:
                    continue
                for e in entries:
                    if not wanted(e):
                        continue
                    src = os.path.join(src_base, e)
                    dst = os.path.join(user_dir, 'AppData', sub, e)
                    if os.path.lexists(dst):
                        continue
                    try:
                        os.makedirs(os.path.dirname(dst), exist_ok=True)
                        os.symlink(os.path.realpath(src), dst)
                        print('data linked: %s -> %s' % (dst, os.path.realpath(src)))
                    except OSError as exc:
                        print('data not linked: %s (%s)' % (dst, exc), file=sys.stderr)
                        ok = False
    return ok


def add_path(src, drive_c, media_core, cep_dir, user_dir, winroot):
    if not os.path.exists(src):
        print('not found: %s' % src, file=sys.stderr)
        return False
    if os.path.isfile(src):
        if os.path.splitext(src)[1].lower() in PLUGIN_FILES:
            return link(src, media_core, 'plugin')
        print('not a plug-in file or folder: %s' % src, file=sys.stderr)
        return False
    if not os.path.isdir(src):
        print('not a folder: %s' % src, file=sys.stderr)
        return False
    if is_extension(src):
        return link(src, cep_dir, 'extension')
    inner = parts_ci(src, ('Plug-ins', '7.0', 'MediaCore'))
    if inner and os.path.isdir(inner) and not under_mediacore(src):
        return add_path(inner, drive_c, media_core, cep_dir, user_dir, winroot)
    cep_root = parts_ci(src, ('CEP', 'extensions'))
    if cep_root and os.path.isdir(cep_root) and not under_mediacore(src):
        return add_extension_root(cep_root, cep_dir)
    try:
        entries = sorted(e for e in os.listdir(src) if not e.startswith('.'))
    except OSError as exc:
        print('cannot read %s: %s' % (src, exc), file=sys.stderr)
        return False
    if any(os.path.isdir(os.path.join(src, e)) and is_extension(os.path.join(src, e)) for e in entries):
        return add_extension_root(src, cep_dir)
    if os.path.basename(src).lower() == 'extensions':
        print('no extensions in: %s' % src, file=sys.stderr)
        return False
    if os.path.basename(src).lower() == 'mediacore':
        if not entries:
            print('no plug-ins in: %s' % src, file=sys.stderr)
            return False
        ok = True
        for e in entries:
            path = os.path.join(src, e)
            if os.path.isdir(path) and not os.path.islink(path):
                ok = mirror_plugin(path, media_core) and ok
            else:
                ok = link(path, media_core, 'plugin') and ok
        return ok
    if winroot and not under_mediacore(src):
        mapped = map_windows_data(src, winroot, drive_c, user_dir)
        if mapped is not None:
            return mapped
    if not entries:
        print('no plug-ins or extensions in: %s' % src, file=sys.stderr)
        return False
    return mirror_plugin(src, media_core)


def process_windows_root(root, drive_c, media_core, cep_dir, user_dir):
    ok = True
    found = False
    mc = parts_ci(root, MEDIA_CORE)
    if mc and os.path.isdir(mc):
        ok = add_path(mc, drive_c, media_core, cep_dir, user_dir, root) and ok
        found = True
    for rel in (('Program Files', 'Common Files', 'Adobe', 'CEP', 'extensions'),
                ('Program Files (x86)', 'Common Files', 'Adobe', 'CEP', 'extensions')):
        p = parts_ci(root, rel)
        if p and os.path.isdir(p) and any(is_extension(os.path.join(p, e)) for e in os.listdir(p)):
            ok = add_extension_root(p, cep_dir) and ok
            found = True
    users = parts_ci(root, ('Users',))
    if users and os.path.isdir(users):
        for uname in sorted(os.listdir(users)):
            if uname.startswith('.') or uname in ('Public', 'Default', 'Default User', 'All Users'):
                continue
            p = parts_ci(os.path.join(users, uname), ('AppData', 'Roaming', 'Adobe', 'CEP', 'extensions'))
            if p and os.path.isdir(p) and any(is_extension(os.path.join(p, e)) for e in os.listdir(p)):
                ok = add_extension_root(p, cep_dir) and ok
                found = True
    ok = link_windows_data(root, drive_c, media_core, user_dir) and ok
    if not found:
        print('no plug-ins or extensions in: %s' % root, file=sys.stderr)
        return False
    return ok


def add_location(drive_c, media_core, cep_dir, user_dir, location):
    src = os.path.realpath(location)
    if not os.path.exists(src):
        print('not found: %s' % location, file=sys.stderr)
        return False
    if os.path.isdir(src) and is_windows_root(src):
        return process_windows_root(src, drive_c, media_core, cep_dir, user_dir)
    winroot = windows_root_of(src)
    ok = add_path(src, drive_c, media_core, cep_dir, user_dir, winroot)
    if ok and winroot:
        ok = link_windows_data(winroot, drive_c, media_core, user_dir) and ok
    return ok


def wine(args):
    return subprocess.run(['wine'] + args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=90, errors='replace')


def register_plugins(drive_c, media_core):
    if not shutil.which('wine'):
        print('wine not found: plug-in registry entries not set', file=sys.stderr)
        return False
    system_reg = os.path.join(os.path.dirname(drive_c), 'system.reg')
    try:
        with open(system_reg, encoding='utf-8', errors='replace') as f:
            reg = f.read()
    except OSError:
        reg = ''
    ok = True
    try:
        entries = os.listdir(media_core)
    except OSError:
        entries = []
    if any(e.lower().startswith('voukoder') and e.lower().endswith('.prm') for e in entries):
        dll = os.path.join(drive_c, 'Program Files', 'Voukoder', 'voukoder.dll')
        if os.path.isfile(dll) and VOUKODER_CLSID.lower() not in reg.lower():
            r = wine(['regsvr32', '/s', r'C:\Program Files\Voukoder\voukoder.dll'])
            if r.returncode == 0:
                print('registered: Voukoder COM server')
            else:
                print('Voukoder COM server not registered: %s' % r.stdout.strip(), file=sys.stderr)
                ok = False
    if any(e.lower().startswith('borisfx') or e.lower() == 'sapphire plug-ins' for e in entries):
        bf = os.path.join(drive_c, 'Program Files', 'BorisFX')
        if os.path.isdir(bf):
            for folder in sorted(os.listdir(bf)):
                dll = os.path.join(bf, folder, 'lib64', 'sapphire_ae.dll')
                if not os.path.isfile(dll):
                    continue
                try:
                    with open(dll, 'rb') as f:
                        data = f.read(32 * 1024 * 1024)
                except OSError:
                    continue
                m = re.search(rb'Version\s+(\d{4}\.\d+)', data)
                if not m:
                    continue
                version = m.group(1).decode('ascii', 'replace')
                if (r'[Software\\BorisFX\\Sapphire AE\\' + version + ']') in reg:
                    continue
                config = r'C:\Program Files\BorisFX' + '\\' + folder
                lines = ['Windows Registry Editor Version 5.00', '',
                         r'[HKEY_LOCAL_MACHINE\Software\BorisFX\Sapphire AE]',
                         '"MachineName"="%s"' % socket.gethostname(), '',
                         r'[HKEY_LOCAL_MACHINE\Software\BorisFX\Sapphire AE\%s]' % version,
                         '"ConfigDir"="%s"' % config.replace('\\', '\\\\')]
                if os.path.isdir(os.path.join(drive_c, 'ProgramData', 'GenArts', 'rlm')):
                    lines.append(r'"RlmLicensePath"="C:\\ProgramData\\GenArts\\rlm"')
                lines.append('')
                fd, path = tempfile.mkstemp(suffix='.reg')
                os.close(fd)
                try:
                    with open(path, 'w', newline='\r\n') as f:
                        f.write('\n'.join(lines))
                    r = wine(['regedit', '/s', path])
                finally:
                    os.unlink(path)
                if r.returncode == 0:
                    print('registered: Sapphire %s (%s)' % (version, config))
                else:
                    print('Sapphire registry entries not set: %s' % r.stdout.strip(), file=sys.stderr)
                    ok = False
    return ok


def main(argv):
    args = list(argv[1:])
    register = False
    if args and args[0] == '--register':
        register = True
        args.pop(0)
    if len(args) < 2:
        print('usage: premiere_ext.py [--register] USER_DIR LOCATION...', file=sys.stderr)
        return 2
    user_dir = os.path.abspath(args[0])
    drive_c = os.path.dirname(os.path.dirname(user_dir))
    if not os.path.isdir(user_dir):
        print('not found: %s' % user_dir, file=sys.stderr)
        return 1
    media_core = os.path.join(drive_c, *MEDIA_CORE)
    cep_dir = os.path.join(user_dir, *CEP_EXTENSIONS)
    ok = True
    for location in args[1:]:
        ok = add_location(drive_c, media_core, cep_dir, user_dir, location) and ok
    if register:
        ok = register_plugins(drive_c, media_core) and ok
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
