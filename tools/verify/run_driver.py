#!/usr/bin/env python3
"""Differential test of the AdLib driver port: runs the original driver code
(verify-drvtest, in the 8086 interpreter) and the Zig port
(openpush-drvtest) for every song, with sound effects mixed in, and
compares every OPL register write.

    run_driver.py <unpacked driver file> [ticks]

Build first (from the repository root):
    zig build verify
    zig-out/bin/verify-rnc-unpack <game>/MUSIC/OVER_AD.BIN 0x1984 over_ad.bin
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, '..', '..', 'zig-out', 'bin')
EFFECTS = ['3@100', '7@500', '19@1500', '4@2000', '2@2001', '9@3000']


def exe(name):
    return os.path.join(BIN, name + ('.exe' if os.name == 'nt' else ''))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    drv = sys.argv[1]
    ticks = sys.argv[2] if len(sys.argv) > 2 else '6000'
    failed = 0
    for song in range(1, 13):
        args = [drv, str(song), ticks] + EFFECTS
        orig = subprocess.run([exe('verify-drvtest')] + args, capture_output=True).stdout
        port = subprocess.run([exe('openpush-drvtest')] + args, capture_output=True).stdout
        same = orig == port
        failed += not same
        print('song %d: %d writes %s' % (song, orig.count(b'\n'), 'SAME' if same else 'DIFFERENT'))
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
