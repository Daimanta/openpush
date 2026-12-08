#!/usr/bin/env python3
"""Prints the DLLs a Windows executable imports; with --forbid NAME fails if
NAME is one of them (used to make sure SDL2 is linked into openpush.exe).

    pe_imports.py <file.exe> [--forbid SDL2.dll]
"""
import struct
import sys


def imports(path):
    d = open(path, 'rb').read()
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    if d[pe:pe + 4] != b'PE\0\0':
        raise SystemExit('%s: not a PE file' % path)
    nsec, opt_size = struct.unpack_from('<H', d, pe + 6)[0], struct.unpack_from('<H', d, pe + 20)[0]
    opt = pe + 24
    magic = struct.unpack_from('<H', d, opt)[0]
    dirs = opt + (112 if magic == 0x20b else 96)
    imp_rva = struct.unpack_from('<I', d, dirs + 8)[0]
    secs = []
    for i in range(nsec):
        s = opt + opt_size + 40 * i
        vsize, va, rsize, raw = struct.unpack_from('<IIII', d, s + 8)
        secs.append((va, max(vsize, rsize), raw))

    def off(rva):
        for va, size, raw in secs:
            if va <= rva < va + size:
                return rva - va + raw
        raise SystemExit('rva %x outside the sections' % rva)

    names = []
    if imp_rva == 0:
        return names
    p = off(imp_rva)
    while True:
        name_rva = struct.unpack_from('<I', d, p + 12)[0]
        if name_rva == 0:
            break
        q = off(name_rva)
        names.append(d[q:d.index(b'\0', q)].decode())
        p += 20
    return names


if __name__ == '__main__':
    names = imports(sys.argv[1])
    print(sys.argv[1] + ':', ', '.join(names))
    if '--forbid' in sys.argv:
        bad = sys.argv[sys.argv.index('--forbid') + 1].lower()
        if any(n.lower() == bad for n in names):
            raise SystemExit('%s imports %s' % (sys.argv[1], bad))
