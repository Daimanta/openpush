#!/usr/bin/env python3
"""Differential test: plays every level's recorded demo in the original game
code (run in the 8086 interpreter, verify-emu) and in the Zig port
(openpush-replay), and compares the game state after every tick.

    run_all.py <game dir> <unpacked ANT image> [ticks]

Build first (from the repository root):
    zig build verify
    zig-out/bin/verify-rnc-unpack <game>/ANT.EXE 0 ant.bin
"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, '..', '..', 'zig-out', 'bin')
sys.path.insert(0, HERE)
import compare  # noqa: E402


def exe(name):
    return os.path.join(BIN, name + ('.exe' if os.name == 'nt' else ''))


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(2)
    game, img = sys.argv[1], sys.argv[2]
    ticks = sys.argv[3] if len(sys.argv) > 3 else '4000'
    screens = os.path.join(game, 'SCREENS')
    levels = sorted(f[:-4] for f in os.listdir(screens)
                    if f.upper().startswith('P') and f.upper().endswith('.SCR'))
    failed = 0
    with tempfile.TemporaryDirectory() as tmp:
        e_bin, z_bin = os.path.join(tmp, 'e.bin'), os.path.join(tmp, 'z.bin')
        for lv in levels:
            e = subprocess.run([exe('verify-emu'), game, lv, ticks, e_bin, img,
                                os.path.join(HERE, 'relocs.txt')],
                               capture_output=True, text=True)
            subprocess.run([exe('openpush-replay'), game, lv, ticks, z_bin],
                           capture_output=True, text=True)
            ok, msg = compare.compare(e_bin, z_bin)
            end = next((l for l in e.stderr.splitlines() if l.startswith('end')), '')
            print(lv, msg, end)
            failed += not ok
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
