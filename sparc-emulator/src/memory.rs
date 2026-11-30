//! The 32-bit address space: big-endian, in pages. The loaded segments are
//! mapped when loaded; the heap and the stack are mapped page by page, as
//! zeros, when first touched. Any other access is a fault.

use std::ops::Range;

const PAGE_BITS: u32 = 12;
pub(crate) const PAGE_SIZE: u32 = 1 << PAGE_BITS;

type Page = [u8; PAGE_SIZE as usize];

/// An access to an address that is not mapped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Fault;

pub(crate) struct Memory {
    pages: Vec<Option<Box<Page>>>,
    /// From the end of the loaded segments to the end that brk(2) set,
    /// which may be within a page.
    heap: Range<u32>,
    stack: Range<u32>,
}

impl Default for Memory {
    fn default() -> Self {
        Memory {
            pages: vec![None; 1 << (32 - PAGE_BITS)],
            heap: 0..0,
            stack: 0..0,
        }
    }
}

fn offset(addr: u32) -> usize {
    (addr & (PAGE_SIZE - 1)) as usize
}

fn check_range(addr: u32, len: usize) -> Result<(), Fault> {
    if len == 0 {
        return Ok(());
    }
    u32::try_from(len - 1)
        .ok()
        .and_then(|n| addr.checked_add(n))
        .map(|_| ())
        .ok_or(Fault)
}

impl Memory {
    pub(crate) fn set_stack(&mut self, stack: Range<u32>) {
        self.stack = stack;
    }

    pub(crate) fn set_heap(&mut self, start: u32) {
        self.heap = start..start;
    }

    /// brk(2): moves the end of the heap to end, unless that is below its
    /// start or reaches the stack, and returns the end.
    pub(crate) fn set_brk(&mut self, end: u32) -> u32 {
        if end >= self.heap.start && end <= self.stack.start {
            let old_end = std::mem::replace(&mut self.heap.end, end);
            if end < old_end {
                // Freed pages, and the freed tail of a retained page, read as
                // zeros when the heap grows again.
                self.unmap_pages(end.div_ceil(PAGE_SIZE), old_end.div_ceil(PAGE_SIZE));
                if offset(end) != 0
                    && let Some(page) = &mut self.pages[(end >> PAGE_BITS) as usize]
                {
                    page[offset(end)..].fill(0);
                }
            }
        }
        self.heap.end
    }

    fn zero_filled(&self, addr: u32) -> bool {
        let in_heap =
            addr >= self.heap.start && (addr >> PAGE_BITS) < self.heap.end.div_ceil(PAGE_SIZE);
        in_heap || self.stack.contains(&addr)
    }

    fn page_mut(&mut self, addr: u32) -> Result<&mut Page, Fault> {
        let zero_filled = self.zero_filled(addr);
        match &mut self.pages[(addr >> PAGE_BITS) as usize] {
            Some(page) => Ok(&mut **page),
            page if zero_filled => Ok(page.insert(Box::new([0; PAGE_SIZE as usize]))),
            None => Err(Fault),
        }
    }

    /// Reads N bytes at addr, which may cross a page boundary.
    fn read<const N: usize>(&self, addr: u32) -> Result<[u8; N], Fault> {
        let off = offset(addr);
        if off + N <= PAGE_SIZE as usize {
            match &self.pages[(addr >> PAGE_BITS) as usize] {
                Some(page) => Ok(page[off..off + N].try_into().unwrap()),
                None if self.zero_filled(addr) => Ok([0; N]),
                None => Err(Fault),
            }
        } else {
            let mut buf = [0; N];
            self.read_bytes(addr, &mut buf)?;
            Ok(buf)
        }
    }

    fn write<const N: usize>(&mut self, addr: u32, bytes: [u8; N]) -> Result<(), Fault> {
        let off = offset(addr);
        if off + N <= PAGE_SIZE as usize {
            self.page_mut(addr)?[off..off + N].copy_from_slice(&bytes);
            Ok(())
        } else {
            self.write_bytes(addr, &bytes)
        }
    }

    pub(crate) fn read_u8(&self, addr: u32) -> Result<u8, Fault> {
        Ok(self.read::<1>(addr)?[0])
    }

    pub(crate) fn read_u16(&self, addr: u32) -> Result<u16, Fault> {
        self.read(addr).map(u16::from_be_bytes)
    }

    pub(crate) fn read_u32(&self, addr: u32) -> Result<u32, Fault> {
        self.read(addr).map(u32::from_be_bytes)
    }

    pub(crate) fn write_u8(&mut self, addr: u32, value: u8) -> Result<(), Fault> {
        self.write(addr, [value])
    }

    pub(crate) fn write_u16(&mut self, addr: u32, value: u16) -> Result<(), Fault> {
        self.write(addr, value.to_be_bytes())
    }

    pub(crate) fn write_u32(&mut self, addr: u32, value: u32) -> Result<(), Fault> {
        self.write(addr, value.to_be_bytes())
    }

    /// Reads N words at addr, which need not be aligned, as a program's
    /// pointers to system calls need not be.
    pub(crate) fn read_words<const N: usize>(&self, addr: u32) -> Result<[u32; N], Fault> {
        let mut words = [0; N];
        for (i, word) in words.iter_mut().enumerate() {
            let off = u32::try_from(i)
                .ok()
                .and_then(|i| i.checked_mul(4))
                .ok_or(Fault)?;
            *word = self.read_u32(addr.checked_add(off).ok_or(Fault)?)?;
        }
        Ok(words)
    }

    /// Writes words at addr, which need not be aligned.
    pub(crate) fn write_words(&mut self, addr: u32, words: &[u32]) -> Result<(), Fault> {
        for (i, &word) in words.iter().enumerate() {
            let off = u32::try_from(i)
                .ok()
                .and_then(|i| i.checked_mul(4))
                .ok_or(Fault)?;
            self.write_u32(addr.checked_add(off).ok_or(Fault)?, word)?;
        }
        Ok(())
    }

    pub(crate) fn read_bytes(&self, mut addr: u32, mut buf: &mut [u8]) -> Result<(), Fault> {
        check_range(addr, buf.len())?;
        while !buf.is_empty() {
            let off = offset(addr);
            let n = buf.len().min(PAGE_SIZE as usize - off);
            let (chunk, rest) = buf.split_at_mut(n);
            match &self.pages[(addr >> PAGE_BITS) as usize] {
                Some(page) => chunk.copy_from_slice(&page[off..off + n]),
                None if self.zero_filled(addr) => chunk.fill(0),
                None => return Err(Fault),
            }
            addr = addr.wrapping_add(n as u32);
            buf = rest;
        }
        Ok(())
    }

    pub(crate) fn write_bytes(&mut self, mut addr: u32, mut data: &[u8]) -> Result<(), Fault> {
        check_range(addr, data.len())?;
        while !data.is_empty() {
            let off = offset(addr);
            let n = data.len().min(PAGE_SIZE as usize - off);
            let (chunk, rest) = data.split_at(n);
            self.page_mut(addr)?[off..off + n].copy_from_slice(chunk);
            addr = addr.wrapping_add(n as u32);
            data = rest;
        }
        Ok(())
    }

    /// The NUL-terminated string at addr, without the NUL.
    pub(crate) fn read_cstr(&self, addr: u32) -> Result<Vec<u8>, Fault> {
        let mut s = Vec::new();
        for i in 0u32.. {
            match self.read_u8(addr.checked_add(i).ok_or(Fault)?)? {
                0 => break,
                b => s.push(b),
            }
        }
        Ok(s)
    }

    /// Maps the pages that cover [start, end), as zeros.
    pub(crate) fn map(&mut self, start: u32, end: u32) {
        if start >= end {
            return;
        }
        for page in &mut self.pages[(start >> PAGE_BITS) as usize..end.div_ceil(PAGE_SIZE) as usize]
        {
            page.get_or_insert_with(|| Box::new([0; PAGE_SIZE as usize]));
        }
    }

    /// Discards pages with indices in [first, last).
    fn unmap_pages(&mut self, first: u32, last: u32) {
        for page in self
            .pages
            .get_mut(first as usize..last as usize)
            .unwrap_or_default()
        {
            *page = None;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn brk_shrink_mid_page_zeroes_tail() {
        let mut mem = Memory::default();
        mem.set_stack(0x10_0000..0x11_0000);
        mem.set_heap(0x1_0000);

        // Grow across multiple pages and fill with non-zero bytes.
        assert_eq!(mem.set_brk(0x1_2800), 0x1_2800);
        mem.write_bytes(0x1_0000, &vec![0xaa; 0x2800]).unwrap();

        // Shrink mid-page into the first heap page.
        assert_eq!(mem.set_brk(0x1_0500), 0x1_0500);
        assert_eq!(mem.read_u8(0x1_04ff), Ok(0xaa));
        assert_eq!(mem.read_u8(0x1_1000), Err(Fault));

        // Growing again must read zeros in both the retained page's tail and
        // newly grown pages, while keeping bytes below the shrunk break.
        assert_eq!(mem.set_brk(0x1_2800), 0x1_2800);
        let mut buf = vec![0xff; 0x2800];
        mem.read_bytes(0x1_0000, &mut buf).unwrap();
        assert!(buf[..0x500].iter().all(|&b| b == 0xaa));
        assert!(buf[0x500..].iter().all(|&b| b == 0));

        // Shrinking within the same page also zeroes the freed tail.
        assert_eq!(mem.set_brk(0x1_0200), 0x1_0200);
        assert_eq!(mem.set_brk(0x1_0500), 0x1_0500);
        let mut head = [0xff; 0x500];
        mem.read_bytes(0x1_0000, &mut head).unwrap();
        assert!(head[..0x200].iter().all(|&b| b == 0xaa));
        assert!(head[0x200..].iter().all(|&b| b == 0));

        // Out-of-bounds brk requests leave the break unchanged.
        assert_eq!(mem.set_brk(0x0_f000), 0x1_0500);
        assert_eq!(mem.set_brk(0x10_0001), 0x1_0500);
    }

    #[test]
    fn cross_page_and_wraparound() {
        let mut mem = Memory::default();
        mem.map(0x1_0000, 0x1_2000);
        mem.write_u32(0x1_0ffe, 0x1234_5678).unwrap();
        assert_eq!(mem.read_u32(0x1_0ffe), Ok(0x1234_5678));
        assert_eq!(mem.read_u16(0x1_0fff), Ok(0x3456));
        assert_eq!(mem.read_u32(0x1_1ffe), Err(Fault));

        // Reading unallocated zero-filled pages returns zeros without allocating.
        mem.set_stack(0x2_0000..0x2_2000);
        let mut buf = [0x55; 6000];
        mem.read_bytes(0x2_0100, &mut buf).unwrap();
        assert!(buf.iter().all(|&b| b == 0));
        assert!(mem.pages[(0x2_0000 >> PAGE_BITS) as usize].is_none());
        assert!(mem.pages[(0x2_1000 >> PAGE_BITS) as usize].is_none());

        // Top of the 32-bit address space: [0xffff_fffc, 2^32) is valid,
        // crossing past u32::MAX faults even if page 0 is mapped.
        mem.map(0, PAGE_SIZE);
        mem.map(0xffff_f000, u32::MAX);
        mem.write_u32(0xffff_fffc, 0xdead_beef).unwrap();
        assert_eq!(mem.read_u32(0xffff_fffc), Ok(0xdead_beef));
        assert_eq!(mem.read_u32(0xffff_fffe), Err(Fault));
        assert_eq!(mem.write_u32(0xffff_fffe, 0x1122_3344), Err(Fault));
        assert_eq!(mem.read_u8(0), Ok(0));
        assert_eq!(mem.read_bytes(0xffff_fffe, &mut [0; 4]), Err(Fault));
        assert_eq!(mem.write_bytes(0xffff_fffe, &[1, 2, 3, 4]), Err(Fault));
        assert_eq!(mem.read_words::<2>(0xffff_fffc), Err(Fault));
    }
}
