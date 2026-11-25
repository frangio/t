//! Loading a static ELF executable, with the initial stack that qemu-sparc
//! builds for it.

use crate::memory::{Memory, PAGE_SIZE};

/// The end of the stack, as in qemu-sparc.
pub const STACK_TOP: u32 = 0x7080_1000;
/// The stack's size, which brk(2) leaves room for.
pub const STACK_SIZE: u32 = 8 << 20;

pub struct Loaded {
    pub entry: u32,
    pub sp: u32,
    /// The end of the loaded segments, where the heap starts.
    pub brk: u32,
}

pub fn load(
    mem: &mut Memory,
    image: &[u8],
    argv: &[&[u8]],
    envp: &[&[u8]],
) -> Result<Loaded, String> {
    let u16_at = |o: u32| {
        image
            .get(o as usize..o as usize + 2)
            .map(|b| u16::from_be_bytes(b.try_into().unwrap()) as u32)
    };
    let u32_at = |o: u32| {
        image
            .get(o as usize..o as usize + 4)
            .map(|b| u32::from_be_bytes(b.try_into().unwrap()))
    };
    let truncated = || "truncated ELF file".to_string();

    if image.get(..6) != Some(b"\x7fELF\x01\x02") || u16_at(18) != Some(2) {
        return Err("not a 32-bit big-endian SPARC ELF file".into());
    }
    let entry = u32_at(24).ok_or_else(truncated)?;
    let phoff = u32_at(28).ok_or_else(truncated)?;
    let phentsize = u16_at(42).ok_or_else(truncated)?;
    let phnum = u16_at(44).ok_or_else(truncated)?;

    let (mut low, mut end) = (u32::MAX, 0);
    for i in 0..phnum {
        let ph = phoff + i * phentsize;
        let field = |n: u32| u32_at(ph + 4 * n).ok_or_else(truncated);
        if field(0)? != 1 {
            continue; // not PT_LOAD
        }
        let (offset, vaddr, filesz, memsz) = (field(1)?, field(2)?, field(4)?, field(5)?);
        mem.map(vaddr, vaddr + memsz);
        let data = image
            .get(offset as usize..(offset + filesz) as usize)
            .ok_or_else(truncated)?;
        mem.write_bytes(vaddr, data).unwrap();
        low = low.min(vaddr & !(PAGE_SIZE - 1));
        end = end.max(vaddr + memsz);
    }

    let too_big = |_| "the arguments and environment do not fit on the stack".to_string();
    mem.stack = STACK_TOP - STACK_SIZE..STACK_TOP;
    // The strings go at the top: the file name, which qemu takes from
    // argv[0], then the environment and the arguments.
    let mut p = STACK_TOP - 8;
    let mut push_strings = |strings: &[&[u8]]| -> Result<Vec<u32>, String> {
        let mut addrs = Vec::new();
        for s in strings.iter().rev() {
            p -= s.len() as u32 + 1;
            mem.write_bytes(p, s).map_err(too_big)?;
            addrs.push(p);
        }
        addrs.reverse();
        Ok(addrs)
    };
    let execfn = push_strings(&argv[..1])?[0];
    let envp = push_strings(envp)?;
    let argv = push_strings(argv)?;

    // AT_RANDOM's 16 bytes, left zero.
    let random = (p & !15) - 16;
    let uid = 1000;
    let auxv = [
        (3, low + phoff), // AT_PHDR
        (4, 32),          // AT_PHENT
        (5, phnum),       // AT_PHNUM
        (6, PAGE_SIZE),   // AT_PAGESZ
        (7, 0),           // AT_BASE
        (8, 0),           // AT_FLAGS
        (9, entry),       // AT_ENTRY
        (11, uid),        // AT_UID
        (12, uid),        // AT_EUID
        (13, uid),        // AT_GID
        (14, uid),        // AT_EGID
        (16, 0xf),        // AT_HWCAP: flush, stbar, swap, muldiv
        (17, 100),        // AT_CLKTCK
        (25, random),     // AT_RANDOM
        (23, 0),          // AT_SECURE
        (31, execfn),     // AT_EXECFN
        (0, 0),           // AT_NULL
    ];
    let words: Vec<u32> = [argv.len() as u32]
        .into_iter()
        .chain(argv.iter().copied())
        .chain([0])
        .chain(envp.iter().copied())
        .chain([0])
        .chain(auxv.iter().flat_map(|&(k, v)| [k, v]))
        .collect();
    let argc_addr = (random - 4 * words.len() as u32) & !15;
    for (i, &w) in words.iter().enumerate() {
        mem.write_u32(argc_addr + 4 * i as u32, w)
            .map_err(too_big)?;
    }
    let brk = end.next_multiple_of(PAGE_SIZE);
    mem.heap = brk..brk;

    Ok(Loaded {
        entry,
        sp: argc_addr - 64,
        brk,
    })
}
