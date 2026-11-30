"""Find where the emulator and qemu-sparc first disagree.

    sparc-emulator --trace e.log t.elf < input
    qemu-sparc -one-insn-per-tb -d cpu,nochain t.elf < input 2> q.log
    python3 trace-diff.py e.log q.log

(qemu's -D would take a file descriptor and shift the program's.) Prints
the last matching state and the first two that differ.

WIM is not compared: qemu starts a process with its own window marked
invalid, and Linux, like the emulator, with the one above it, so the two
spill and fill registers at different calls without changing their values.
"""
import re
import sys


def states(path):
    """The processor states in a `-d cpu` log, one per instruction. qemu
    logs an instruction again when a window trap restarts it; skip the
    repeat."""
    state, last_pc = [], None
    with open(path) as f:
        for line in f:
            if line != "\n":
                state.append(re.sub(r"wim: [0-9a-f]+", "wim: -", line))
            elif state:
                if state[0] != last_pc:
                    yield "".join(state)
                last_pc, state = state[0], []


previous = None
for i, (a, b) in enumerate(zip(states(sys.argv[1]), states(sys.argv[2]))):
    if a != b:
        print(f"state {i} differs, after:\n{previous}")
        print(f"{sys.argv[1]}:\n{a}\n{sys.argv[2]}:\n{b}")
        sys.exit(1)
    previous = a
print("no difference up to the end of the shorter trace")
