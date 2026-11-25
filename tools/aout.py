#!/usr/bin/env python3
"""Prepare a SunOS 4 SPARC executable for linking into t.elf.

  aout.py XT BIN ASM

XT is a dynamically linked ZMAGIC a.out. BIN gets the memory image SunOS
loaded from it, without the Sun code that was linked into it, and ASM an
assembly file that includes BIN in section .xt, reserves its bss in
.xt.bss, sends calls to Sun's libm to newlib's, links xt's references to
SunOS's shared C library to the runtime, as the run-time linker did, and
defines the addresses of _main and _environ. Everything but the names of
the runtime's definitions is read from XT itself.
"""
import struct
import sys

M_SPARC = 3
ZMAGIC = 0o413
# SunOS maps a SPARC ZMAGIC file, header included, at 0x2000, with data
# following text in memory as in the file.
TEXT_ADDR = 0x2000
PAGE_SIZE = 0x2000
N_TEXT = 0x04
# Offsets in link_dynamic_2 of ld_rel (the first relocation, followed by
# ld_hash, their end, and ld_stab, the symbol table) and ld_symbols (the
# symbol names).
LD_REL = 20
LD_SYMBOLS = 40
RELOC_JMP_SLOT = 22
# ba,a with no displacement: a branch that annuls its delay slot.
BA_A = 0x30800000
# The relocations of single instructions, with their ELF equivalents and
# the field they fill in.
ELF_RELOCS = {8: ('R_SPARC_HI22', 0x3fffff), 11: ('R_SPARC_LO10', 0x3ff)}

# Yale's objects: T's image and the files the distribution's sparc/linkt
# links it with. The rest of xt is SunOS crt0.o and members of /lib/libm.a.
YALE_OBJECTS = {'xt.o', 'sparc_start_t.o', 'sparcassist.o', 'expand.o', 'float.o'}

# The Sun libm functions T calls, through addresses in its heap. newlib's
# libm provides them under the same names and calling convention.
LIBM_CALLS = ['acos', 'asin', 'atan', 'cos', 'exp', 'isinf', 'isnan', 'log',
              'sin', 'sqrt', 'tan']

# The runtime's definition of each symbol xt imports from SunOS's shared C
# library, by its SunOS name, with the C compiler's leading _.
IMPORTS = {
    # Integer arithmetic
    '.div': '.div',
    '.mul': '.mul',
    '.rem': '.rem',

    # Data
    '__ctype_': 'sunos_ctype',
    '__iob': 'sunos_iob',
    '_errno': 'sunos_errno',
    '_sys_errlist': 'sunos_sys_errlist',

    # Processes
    '__exit': '_exit',
    '_exit': 'exit',
    '_getenv': 'getenv',
    '_sbrk': 'sbrk',
    '_system': 'sunos_system',

    # Files
    '_chdir': 'chdir',
    '_close': 'close',
    '_fsync': 'fsync',
    '_getwd': 'sunos_getwd',
    '_ioctl': 'sunos_ioctl',
    '_link': 'link',
    '_open': 'open',
    '_read': 'read',
    '_stat': 'sunos_stat',
    '_unlink': 'unlink',
    '_write': 'write',

    # Standard I/O and strings
    '__filbuf': 'sunos_filbuf',
    '_atoi': 'atoi',
    '_printf': 'printf',
    '_sprintf': 'sprintf',
    '_sscanf': 'sunos_sscanf',
    '_strcmp': 'strcmp',

    # Signals and timers
    '_getitimer': 'sunos_getitimer',
    '_setitimer': 'sunos_setitimer',
    '_sigblock': 'sunos_sigblock',
    '_sigsetmask': 'sunos_sigsetmask',
    '_sigvec': 'sunos_sigvec',

    # Users
    '_getlogin': 'sunos_getlogin',
    '_getpwnam': 'sunos_getpwnam',

    # Symbol tables
    '_nlist': 'sunos_nlist',
}


def read_header(xt):
    """Return the text, data and symbol table sizes from the a.out header."""
    # a_dynamic:1 a_toolversion:7 a_machtype:8 a_magic:16, a_text, a_data,
    # a_bss, a_syms, a_entry, a_trsize, a_drsize
    word, text, data, bss, syms, _entry, trsize, drsize = struct.unpack_from('>8I', xt)
    if (word >> 31, (word >> 16) & 0xff, word & 0xffff) != (1, M_SPARC, ZMAGIC):
        sys.exit('not a dynamically linked SPARC ZMAGIC a.out')
    if text % PAGE_SIZE:
        sys.exit(f'text size {text:#x} is not page aligned')
    if trsize or drsize:
        sys.exit('unexpected link editor relocations')
    return text, data, bss, syms


def read_symbols(xt, offset, size):
    """Return the symbol table as (name, n_type, n_value) triples."""
    strings = offset + size
    symbols = []
    for o in range(offset, strings, 12):
        # struct nlist: n_strx, n_type, n_other, n_desc, n_value
        strx, n_type, _other, _desc, value = struct.unpack_from('>iBbhI', xt, o)
        name = xt[strings + strx:xt.index(b'\0', strings + strx)].decode()
        symbols.append((name, n_type, value))
    return symbols


def data_references(image, start, end):
    """Return the addresses formed by sethi/%lo pairs in text [start, end)."""
    refs = set()
    for a in range(start, end, 4):
        (insn,) = struct.unpack_from('>I', image, a - TEXT_ADDR)
        if insn >> 30 != 0 or (insn >> 22) & 7 != 4:  # sethi %hi(x), rd
            continue
        rd = (insn >> 25) & 0x1f
        for b in range(a + 4, min(a + 32, end), 4):
            (use,) = struct.unpack_from('>I', image, b - TEXT_ADDR)
            # An arithmetic, load or store instruction with rs1 = rd and an
            # immediate operand adds %lo(x).
            if use >> 30 >= 2 and (use >> 13) & 1 and (use >> 14) & 0x1f == rd:
                lo = (use & 0x1fff) - ((use & 0x1000) << 1)
                refs.add(((insn & 0x3fffff) << 10) + lo)
                break
    return refs


def sun_code(xt):
    """Return the address ranges of Sun's code and data in xt.

    The symbol table names each object file at the start of its text, in
    link order, and the run-time linker's relocations follow the last one.
    Data is in the same order, so Sun's libm data follows Yale's, which
    ends with the last string that Yale's C code refers to. crt0.o's data
    is _environ, a zero word that start.c sets.
    """
    text, data, _bss, syms = read_header(xt)
    table = read_symbols(xt, text + data, syms)
    symbols = {name: value for name, _type, value in table}
    (rel,) = struct.unpack_from('>I', xt, link_dynamic_2(xt, symbols) + LD_REL)
    objects = sorted((value, name) for name, n_type, value in table
                     if n_type == N_TEXT and name.endswith('.o'))

    ranges = []
    yale_c = []
    for (start, name), end in zip(objects, [v for v, _ in objects[1:]] + [TEXT_ADDR + rel]):
        if name not in YALE_OBJECTS:
            ranges.append((start, end))
        elif name != 'xt.o':
            yale_c.append((start, end))

    data_start, edata = TEXT_ADDR + text, symbols['_edata']
    last = max(a for r in yale_c for a in data_references(xt, *r) if data_start <= a < edata)
    ranges.append((xt.index(b'\0', last - TEXT_ADDR) + 1 + TEXT_ADDR, edata))
    return ranges, symbols


def link_dynamic_2(xt, symbols):
    """Return the file offset of __DYNAMIC's struct link_dynamic_2."""
    version, _ldd, ld_2, _entry = struct.unpack_from('>4I', xt, symbols['__DYNAMIC'] - TEXT_ADDR)
    if version != 3:
        sys.exit(f'unsupported __DYNAMIC version {version}')
    return ld_2 - TEXT_ADDR


def relocations(xt, ld_2):
    """Return the run-time linker's relocations as (address, type, symbol,
    addend) tuples."""
    rel, end, stab = struct.unpack_from('>3I', xt, ld_2 + LD_REL)
    (names,) = struct.unpack_from('>I', xt, ld_2 + LD_SYMBOLS)
    result = []
    for o in range(rel, end, 12):
        # struct reloc_info_sparc: r_address, r_info (r_index:24 r_extern:1
        # unused:2 r_type:5), r_addend
        address, info, addend = struct.unpack_from('>IIi', xt, o)
        if not (info >> 7) & 1:
            sys.exit(f'relocation at {address:#x} is not against a symbol')
        (strx,) = struct.unpack_from('>i', xt, stab + (info >> 8) * 12)
        name = xt[names + strx:xt.index(b'\0', names + strx)].decode()
        result.append((address, info & 0x1f, name, addend))
    return result


def resolve(image, address, r_type, name, addend):
    """Point the code a relocation patches at the runtime's definition of its
    symbol. Clear the field in image that ld fills in, and return the
    address, the ELF relocation and its target."""
    if name not in IMPORTS:
        sys.exit(f'xt imports {name}, which the runtime does not provide')
    target = IMPORTS[name]
    o = address - TEXT_ADDR
    if r_type == RELOC_JMP_SLOT:
        # A procedure linkage table entry becomes a branch to target. Its
        # r_addend holds residue from Sun's link editor, not an offset.
        image[o:o + 12] = struct.pack('>I', BA_A) + bytes(8)
        return address, 'R_SPARC_WDISP22', target
    if r_type not in ELF_RELOCS:
        sys.exit(f'unsupported relocation type {r_type} for {name}')
    # Here r_addend is an offset from the symbol, such as a field of __iob.
    if addend:
        target += f'{addend:+d}'
    elf_type, field = ELF_RELOCS[r_type]
    (insn,) = struct.unpack_from('>I', image, o)
    struct.pack_into('>I', image, o, insn & ~field)
    return address, elf_type, target


def main(xt_path, bin_path, asm_path):
    with open(xt_path, 'rb') as f:
        xt = f.read()
    text, data, bss, _syms = read_header(xt)
    ranges, symbols = sun_code(xt)

    image = bytearray(xt[:text + data])
    for start, end in ranges:
        image[start - TEXT_ADDR:end - TEXT_ADDR] = bytes(end - start)
    # What ld fills in: a branch to newlib's function at the entry of each
    # Sun libm function that T calls, and what the run-time linker patched
    # outside Sun's code, referring to the runtime instead.
    relocs = []
    for name in LIBM_CALLS:
        address = symbols['_' + name]
        struct.pack_into('>I', image, address - TEXT_ADDR, BA_A)
        relocs.append((address, 'R_SPARC_WDISP22', name))
    relocs += [resolve(image, *r) for r in relocations(xt, link_dynamic_2(xt, symbols))
               if not any(s <= r[0] < e for s, e in ranges)]
    with open(bin_path, 'wb') as f:
        f.write(image)

    with open(asm_path, 'w') as f:
        f.write(f"""/* Generated by tools/aout.py from the T executable. */
\t.section .xt, "awx", @progbits
.Lxt:
\t.incbin "{bin_path}"
""")
        for address, elf_type, target in sorted(relocs):
            f.write(f'\t.reloc .Lxt + {address - TEXT_ADDR:#x}, {elf_type}, {target}\n')
        f.write(f"""
\t.section .xt.bss, "aw", @nobits
\t.space {bss:#x}

\t.global xt_main, xt_environ
\t.set xt_main, {symbols['_main']:#x}
\t.set xt_environ, {symbols['_environ']:#x}
""")

if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
