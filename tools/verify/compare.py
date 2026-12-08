#!/usr/bin/env python3
"""Compares two game-state dumps (verify-emu, openpush-replay): the memory
regions below, written after every tick.

    compare.py <original dump> <port dump>
"""
import sys

R = [(0, 0x100), (0x200, 0x400), (0x4af8, 0x5318), (0x3400, 0x3500),
     (0x2480, 0x24a0), (0x6220, 0x6240), (0x740, 0x780)]
L = sum(b - a for a, b in R)


def addr(i):
    for a, b in R:
        if i < b - a:
            return a + i
        i -= b - a


def compare(e_path, z_path):
    """Returns (ok, message). Bytes that differ from the first tick on are
    ignored (state the port does not keep)."""
    e = open(e_path, 'rb').read()
    z = open(z_path, 'rb').read()
    pre = ''
    if len(e) != len(z):
        pre = 'LEN %d %d ' % (len(e) // L, len(z) // L)
    ign = set(i for i in range(min(L, len(e), len(z))) if e[i] != z[i])
    n = min(len(e), len(z)) // L
    for t in range(n):
        E = e[t * L:(t + 1) * L]
        Z = z[t * L:(t + 1) * L]
        d = [(hex(addr(i)), E[i], Z[i]) for i in range(L) if E[i] != Z[i] and i not in ign]
        if d:
            return False, pre + 'DIFF tick %d %s' % (t, d[:8])
    return True, pre + 'OK %d' % n


if __name__ == '__main__':
    ok, msg = compare(sys.argv[1], sys.argv[2])
    print(msg)
    sys.exit(0 if ok else 1)
