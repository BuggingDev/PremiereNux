# SPDX-License-Identifier: GPL-3.0-or-later
"""Enable grayscale smoothing in prefix-local copies of Wine 11.17's Tahoma faces."""
import hashlib
import os
from pathlib import Path
import struct
import sys
import tempfile

# Original runner font, then the same font with GASP_DOGRAY and updated checksums.
FONTS = {
    'tahoma.ttf': ('90f1abad4da0ce03da5d2277ee75a9600ce812d37c90eab76e0838ffa7937e55',
                   '5f495747fdf899dfcf7b34732a1685571b0be2ece3380cc135684ba8473c3843'),
    'tahomabd.ttf': ('508a2acc88cd6abdd399ae79c9965db43fba75a46bb115117b55d2be2272d889',
                     '6c71c63e8cd5ed1dc1510e66f24be881ed319c971d6ab296f39d364a1e234a93'),
}


def checksum(data):
    padded = data + bytes(-len(data) % 4)
    return sum(word for word, in struct.iter_unpack('>I', padded)) & 0xffffffff


def smooth(data):
    tables = {}
    for index in range(struct.unpack_from('>H', data, 4)[0]):
        pos = 12 + 16 * index
        tag, _, offset, length = struct.unpack_from('>4sIII', data, pos)
        tables[tag] = pos, offset, length
    pos, gasp, size = tables[b'gasp']
    head = tables[b'head'][1]
    # The second range (9 to 16 ppem) uses grid fitting alone. Keep the fitting.
    if data[gasp:gasp+size] != bytes.fromhex('0000 0003 0008 0000 0010 0001 ffff 0003'):
        raise ValueError('unexpected gasp ranges')
    data = bytearray(data)
    data[gasp + 11] |= 2
    struct.pack_into('>I', data, pos + 4, checksum(data[gasp:gasp+size]))
    struct.pack_into('>I', data, head + 8, 0)
    struct.pack_into('>I', data, head + 8, (0xb1b0afba - checksum(data)) & 0xffffffff)
    return data


def update(source, fonts, enabled):
    if not fonts.is_dir() or fonts.is_symlink():
        return
    existing = {p.name.lower() for p in fonts.iterdir()}
    for name, (original, result) in FONTS.items():
        dst = fonts / name
        if not enabled:
            if dst.is_file() and not dst.is_symlink() and hashlib.sha256(dst.read_bytes()).hexdigest() == result:
                dst.unlink()
            continue
        if name in existing or not (source / name).is_file():
            continue
        data = (source / name).read_bytes()
        if hashlib.sha256(data).hexdigest() != original:
            continue
        data = smooth(data)
        if hashlib.sha256(data).hexdigest() != result:
            raise ValueError('unexpected output for ' + name)
        # Publish only a complete font, without replacing a concurrent install.
        with tempfile.NamedTemporaryFile(dir=fonts) as temp:
            temp.write(data)
            temp.flush()
            try:
                os.link(temp.name, dst)
            except FileExistsError:
                pass


if __name__ == '__main__':
    update(Path(sys.argv[1]).parent / 'share/wine/fonts',
           Path(sys.argv[2]) / 'drive_c/windows/Fonts', sys.argv[3] == '1')
