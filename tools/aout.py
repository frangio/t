#!/usr/bin/env python3
"""Read SunOS 4 SPARC dynamically linked a.out executables (ZMAGIC).

  aout.py info  XT               print the layout, imports and relocations
  aout.py image XT BIN LD        write the loadable bytes of XT to BIN, with
                                 the FSR encodings QEMU rejects fixed (see
                                 fsr_fixes), and a linker script fragment
                                 describing them to LD

The fragment defines the load address and size of the image and the addresses
of the symbols the runtime needs (_main, _environ, __DYNAMIC). Everything is
read from XT itself; the only fixed facts are those of the file format.
"""
import struct
import sys
from dataclasses import dataclass

# a.out header: a_dynamic:1 a_toolversion:7 a_machtype:8 a_magic:16, then
# a_text a_data a_bss a_syms a_entry a_trsize a_drsize.
HEADER = struct.Struct('>8I')
M_SPARC = 3
ZMAGIC = 0o413

# For SPARC ZMAGIC files the header is part of the text segment, the text
# segment is mapped at 0x2000 and data follows text at the next 0x2000
# boundary (text sizes are always a multiple of it).
TEXT_ADDR = 0x2000
SEGMENT_ALIGN = 0x2000

# struct link_dynamic { ld_version, ldd, ld_un.ld_2, ld_entry }
LINK_DYNAMIC = struct.Struct('>4I')
# struct link_dynamic_2: offsets marked (off) are relative to TEXT_ADDR.
LINK_DYNAMIC_2 = struct.Struct('>13I')
LINK_DYNAMIC_2_FIELDS = (
    'loaded', 'need', 'rules', 'got', 'plt', 'rel', 'hash', 'stab',
    'stab_hash', 'buckets', 'symbols', 'symb_size', 'text')
# struct link_object { lo_name (off), lo_library:1 lo_unused:31,
#                      lo_major, lo_minor, lo_next (off) }
LINK_OBJECT = struct.Struct('>IIhhI')
# struct nlist { n_strx, n_type, n_other, n_desc, n_value }
NLIST = struct.Struct('>iBbhI')
N_TYPE = 0x1e
# struct reloc_info_sparc { r_address, r_index:24 r_extern:1 :2 r_type:5,
#                           r_addend }
RELOC = struct.Struct('>IIi')
RELOC_NAMES = {2: 'RELOC_32', 8: 'RELOC_HI22', 11: 'RELOC_LO10',
               21: 'RELOC_GLOB_DAT', 22: 'RELOC_JMP_SLOT'}

# op3 of the format 3 (op = 3) instructions that load and store %fsr.
LDFSR_OP3 = 0x21
STFSR_OP3 = 0x25


@dataclass
class Symbol:
    name: str
    type: int
    value: int

    @property
    def defined(self):
        return self.type & N_TYPE != 0


@dataclass
class Reloc:
    address: int
    type: int
    symbol: Symbol
    addend: int


class Executable:
    def __init__(self, data):
        self.data = data
        (word, self.text, self.data_size, self.bss, _syms, self.entry,
         _trsize, _drsize) = HEADER.unpack_from(data)
        self.dynamic = word >> 31
        machtype = (word >> 16) & 0xff
        magic = word & 0xffff
        if machtype != M_SPARC or magic != ZMAGIC or not self.dynamic:
            raise ValueError('not a dynamically linked SPARC ZMAGIC a.out')
        if self.text % SEGMENT_ALIGN:
            raise ValueError(f'text size {self.text:#x} is not page aligned')
        self.data_addr = TEXT_ADDR + self.text
        self.image_size = self.text + self.data_size
        self._read_dynamic()

    def word(self, addr):
        return struct.unpack_from('>I', self.data, addr - TEXT_ADDR)[0]

    def cstring(self, addr):
        start = addr - TEXT_ADDR
        return self.data[start:self.data.index(b'\0', start)].decode()

    def _read_dynamic(self):
        # __DYNAMIC is the first thing in the data segment.
        version, _ldd, ld2, _entry = LINK_DYNAMIC.unpack_from(
            self.data, self.data_addr - TEXT_ADDR)
        if version != 3:
            raise ValueError(f'unsupported link_dynamic version {version}')
        ld = dict(zip(LINK_DYNAMIC_2_FIELDS,
                      LINK_DYNAMIC_2.unpack_from(self.data, ld2 - TEXT_ADDR)))
        self.ld = ld

        self.needed = []
        obj = ld['need']
        while obj:
            name, flags, major, minor, obj = LINK_OBJECT.unpack_from(
                self.data, obj)
            lib = self.cstring(TEXT_ADDR + name)
            if flags >> 31:
                lib = f'lib{lib}.so.{major}.{minor}'
            self.needed.append(lib)

        strings = TEXT_ADDR + ld['symbols']
        self.symbols = []
        for off in range(ld['stab'], ld['symbols'], NLIST.size):
            strx, type_, _other, _desc, value = NLIST.unpack_from(
                self.data, off)
            self.symbols.append(
                Symbol(self.cstring(strings + strx), type_, value))

        self.relocs = []
        for off in range(ld['rel'], ld['hash'], RELOC.size):
            address, info, addend = RELOC.unpack_from(self.data, off)
            if not (info >> 7) & 1:
                raise ValueError(f'non-external relocation at {address:#x}')
            self.relocs.append(Reloc(address, info & 0x1f,
                                     self.symbols[info >> 8], addend))

    def defined(self, name):
        for sym in self.symbols:
            if sym.name == name and sym.defined:
                return sym.value
        raise KeyError(f'symbol {name} is not defined')

    def imports(self):
        return sorted({s.name for s in self.symbols if not s.defined})


def info(exe):
    print(f'text  {TEXT_ADDR:#09x} size {exe.text:#x}')
    print(f'data  {exe.data_addr:#09x} size {exe.data_size:#x}')
    print(f'bss   size {exe.bss:#x}')
    print(f'entry {exe.entry:#09x}')
    print('needs', ' '.join(exe.needed))
    imports = exe.imports()
    print(f'imports ({len(imports)}):', ' '.join(imports))
    counts = {}
    for r in exe.relocs:
        name = RELOC_NAMES.get(r.type, f'type {r.type}')
        counts[name] = counts.get(name, 0) + 1
    print('relocations:', ', '.join(f'{n} {k}' for k, n in sorted(counts.items())))
    print(f'fsr fixes: {len(fsr_fixes(exe))} (see fsr_fixes)')


def fsr_fixes(exe):
    """Return (address, fixed word) for each FSR load or store in the text
    segment whose rd field is not zero.

    Sun's compilers encode `ld [addr], %fsr` and `st %fsr, [addr]` with
    rd = 4. SPARC v8 hardware ignores the field, but QEMU follows the v9
    decoding, where only rd = 0 means LDFSR/STFSR, and raises an illegal
    instruction trap for the rest. Clearing rd keeps the v8 meaning.
    """
    fixes = []
    for addr in range(TEXT_ADDR, TEXT_ADDR + exe.text, 4):
        word = exe.word(addr)
        op, rd, op3 = word >> 30, (word >> 25) & 0x1f, (word >> 19) & 0x3f
        if op == 3 and op3 in (LDFSR_OP3, STFSR_OP3) and rd:
            fixes.append((addr, word & ~(0x1f << 25)))
    return fixes


def image(exe, bin_path, ld_path):
    loaded = bytearray(exe.data[:exe.image_size])
    for addr, word in fsr_fixes(exe):
        struct.pack_into('>I', loaded, addr - TEXT_ADDR, word)
    with open(bin_path, 'wb') as f:
        f.write(loaded)
    with open(ld_path, 'w') as f:
        f.write('/* Generated by tools/aout.py from the T executable. */\n')
        for name, value in (
                ('XT_IMAGE_ADDR', TEXT_ADDR),
                ('XT_IMAGE_SIZE', exe.image_size),
                ('XT_BSS_SIZE', exe.bss),
                ('xt_dynamic', exe.defined('__DYNAMIC')),
                ('xt_main', exe.defined('_main')),
                ('xt_environ', exe.defined('_environ'))):
            f.write(f'{name} = {value:#x};\n')


def main(argv):
    if len(argv) == 3 and argv[1] == 'info':
        info(Executable(open(argv[2], 'rb').read()))
    elif len(argv) == 5 and argv[1] == 'image':
        image(Executable(open(argv[2], 'rb').read()), argv[3], argv[4])
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main(sys.argv)
