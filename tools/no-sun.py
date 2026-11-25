#!/usr/bin/env python3
"""Check that an executable contains none of the Sun code in xt.

  no-sun.py XT ELF LIBM

Fails if ELF contains a run of 32 bytes from the Sun code and data that
aout.py removes from XT, unless newlib's LIBM contains the run too: both
libms have the same tables of mathematical constants. Runs with a zero
word, such as padding, are not compared.
"""
import sys

from aout import TEXT_ADDR, sun_code

RUN = 32


def main(xt_path, elf_path, libm_path):
    xt, elf, libm = (open(path, 'rb').read() for path in (xt_path, elf_path, libm_path))
    ranges, _symbols = sun_code(xt)
    runs = {}
    for start, end in ranges:
        for a in range(start, end - RUN + 1, 4):
            run = xt[a - TEXT_ADDR:a - TEXT_ADDR + RUN]
            if all(run[i:i + 4] != bytes(4) for i in range(0, RUN, 4)):
                runs.setdefault(run, a)
    # Code and data are word aligned in ELF as in XT.
    elf_runs = {elf[o:o + RUN] for o in range(0, len(elf) - RUN + 1, 4)}
    found = sorted(runs[run] for run in elf_runs & runs.keys() if run not in libm)
    if found:
        sys.exit(f'{elf_path} contains Sun code from {xt_path} at '
                 + ', '.join(f'{a:#x}' for a in found[:10]))

if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
