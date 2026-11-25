//! Loading a static ELF executable, with the initial stack that qemu-sparc
//! builds for it.

use crate::memory::{Memory, PAGE_SIZE};

/// The end of the stack, as in qemu-sparc.
const STACK_TOP: u32 = 0x7080_1000;
/// The stack's size, which brk(2) leaves room for.
const STACK_SIZE: u32 = 8 << 20;

pub(crate) struct Loaded {
    pub(crate) entry: u32,
    pub(crate) sp: u32,
}

pub(crate) fn load(
    mem: &mut Memory,
    image: &[u8],
    argv: &[&[u8]],
    envp: &[&[u8]],
) -> Result<Loaded, String> {
    let u16_at = |o: u32| {
        let end = o.checked_add(2)?;
        image
            .get(o as usize..end as usize)
            .map(|b| u16::from_be_bytes(b.try_into().unwrap()) as u32)
    };
    let u32_at = |o: u32| {
        let end = o.checked_add(4)?;
        image
            .get(o as usize..end as usize)
            .map(|b| u32::from_be_bytes(b.try_into().unwrap()))
    };
    let truncated = || "truncated ELF file".to_string();
    let overflow = || "ELF segment overflows 32-bit address space".to_string();

    if image.get(..6) != Some(b"\x7fELF\x01\x02") || u16_at(18) != Some(2) {
        return Err("not a 32-bit big-endian SPARC ELF file".into());
    }
    let entry = u32_at(24).ok_or_else(truncated)?;
    let phoff = u32_at(28).ok_or_else(truncated)?;
    let phentsize = u16_at(42).ok_or_else(truncated)?;
    let phnum = u16_at(44).ok_or_else(truncated)?;

    let (mut low, mut end) = (u32::MAX, 0);
    for i in 0..phnum {
        let ph = i
            .checked_mul(phentsize)
            .and_then(|o| phoff.checked_add(o))
            .ok_or_else(truncated)?;
        let field = |n: u32| ph.checked_add(4 * n).and_then(u32_at).ok_or_else(truncated);
        if field(0)? != 1 {
            continue; // not PT_LOAD
        }
        let (offset, vaddr, filesz, memsz) = (field(1)?, field(2)?, field(4)?, field(5)?);
        if filesz > memsz {
            return Err("ELF segment file size exceeds memory size".into());
        }
        let vaddr_end = vaddr.checked_add(memsz).ok_or_else(overflow)?;
        let file_end = offset.checked_add(filesz).ok_or_else(truncated)?;
        let data = image
            .get(offset as usize..file_end as usize)
            .ok_or_else(truncated)?;
        mem.map(vaddr, vaddr_end);
        mem.write_bytes(vaddr, data).map_err(|_| overflow())?;
        low = low.min(vaddr & !(PAGE_SIZE - 1));
        end = end.max(vaddr_end);
    }

    let too_big = || "the arguments and environment do not fit on the stack".to_string();
    mem.set_stack(STACK_TOP - STACK_SIZE..STACK_TOP);
    // The strings go at the top: the file name, which qemu takes from
    // argv[0], then the environment and the arguments.
    let mut p = STACK_TOP - 8;
    let mut push_strings = |strings: &[&[u8]]| -> Result<Vec<u32>, String> {
        let mut addrs = Vec::new();
        for s in strings.iter().rev() {
            let len = u32::try_from(s.len())
                .ok()
                .and_then(|n| n.checked_add(1))
                .ok_or_else(too_big)?;
            p = p.checked_sub(len).ok_or_else(too_big)?;
            mem.write_bytes(p, s).map_err(|_| too_big())?;
            addrs.push(p);
        }
        addrs.reverse();
        Ok(addrs)
    };
    let execfn = push_strings(&[argv.first().copied().unwrap_or(b"")])?[0];
    let envp = push_strings(envp)?;
    let argv = push_strings(argv)?;

    // AT_RANDOM's 16 bytes, left zero.
    let random = (p & !15) - 16;
    let uid = 1000;
    let phdr = if low <= end {
        low.wrapping_add(phoff)
    } else {
        0
    };
    let auxv = [
        (3, phdr),      // AT_PHDR
        (4, 32),        // AT_PHENT
        (5, phnum),     // AT_PHNUM
        (6, PAGE_SIZE), // AT_PAGESZ
        (7, 0),         // AT_BASE
        (8, 0),         // AT_FLAGS
        (9, entry),     // AT_ENTRY
        (11, uid),      // AT_UID
        (12, uid),      // AT_EUID
        (13, uid),      // AT_GID
        (14, uid),      // AT_EGID
        (16, 0xf),      // AT_HWCAP: flush, stbar, swap, muldiv
        (17, 100),      // AT_CLKTCK
        (25, random),   // AT_RANDOM
        (23, 0),        // AT_SECURE
        (31, execfn),   // AT_EXECFN
        (0, 0),         // AT_NULL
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
    mem.write_words(argc_addr, &words).map_err(|_| too_big())?;
    // The heap starts at the page after the loaded segments.
    let brk = end.checked_next_multiple_of(PAGE_SIZE).ok_or_else(overflow)?;
    mem.set_heap(brk);

    Ok(Loaded {
        entry,
        sp: argc_addr - 64,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Builds a minimal 32-bit big-endian SPARC ELF with one PT_LOAD header.
    fn make_elf(offset: u32, vaddr: u32, filesz: u32, memsz: u32, payload: &[u8]) -> Vec<u8> {
        let mut image = vec![0u8; 52 + 32];
        image[..6].copy_from_slice(b"\x7fELF\x01\x02");
        image[18..20].copy_from_slice(&2u16.to_be_bytes()); // EM_SPARC
        image[24..28].copy_from_slice(&0x1_0000u32.to_be_bytes()); // e_entry
        image[28..32].copy_from_slice(&52u32.to_be_bytes()); // e_phoff
        image[42..44].copy_from_slice(&32u16.to_be_bytes()); // e_phentsize
        image[44..46].copy_from_slice(&1u16.to_be_bytes()); // e_phnum

        let ph = 52;
        image[ph..ph + 4].copy_from_slice(&1u32.to_be_bytes()); // PT_LOAD
        image[ph + 4..ph + 8].copy_from_slice(&offset.to_be_bytes());
        image[ph + 8..ph + 12].copy_from_slice(&vaddr.to_be_bytes());
        image[ph + 16..ph + 20].copy_from_slice(&filesz.to_be_bytes());
        image[ph + 20..ph + 24].copy_from_slice(&memsz.to_be_bytes());
        image.extend_from_slice(payload);
        image
    }

    #[test]
    fn empty_argv_loads_without_panicking() {
        let image = make_elf(84, 0x1_0000, 4, 4, &[0x01, 0x00, 0x00, 0x00]);
        let mut mem = Memory::default();
        let loaded = load(&mut mem, &image, &[], &[]).unwrap();
        assert_eq!(loaded.entry, 0x1_0000);
        // argc is stored at sp + 64, followed by argv's terminating NULL.
        assert_eq!(mem.read_u32(loaded.sp + 64), Ok(0));
        assert_eq!(mem.read_u32(loaded.sp + 68), Ok(0));
    }

    #[test]
    fn overflowing_pt_load_is_rejected() {
        let vaddr_overflow = make_elf(84, 0xffff_f000, 0, 0x2000, &[]);
        assert!(load(&mut Memory::default(), &vaddr_overflow, &[b"t"], &[]).is_err());

        let file_overflow = make_elf(0xffff_fff0, 0x1_0000, 0x20, 0x20, &[]);
        assert!(load(&mut Memory::default(), &file_overflow, &[b"t"], &[]).is_err());

        let filesz_gt_memsz = make_elf(84, 0x1_0000, 8, 4, &[0; 8]);
        assert!(load(&mut Memory::default(), &filesz_gt_memsz, &[b"t"], &[]).is_err());
    }
}
