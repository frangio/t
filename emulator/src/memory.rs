//! The 32-bit address space: big-endian, in pages. The loaded segments are
//! mapped when loaded; the heap and the stack are mapped page by page, as
//! zeros, when first touched. Any other access is a fault.

use std::ops::Range;

const PAGE_BITS: u32 = 12;
pub const PAGE_SIZE: u32 = 1 << PAGE_BITS;

type Page = [u8; PAGE_SIZE as usize];

/// An access to an address that is not mapped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fault;

pub struct Memory {
    pages: Vec<Option<Box<Page>>>,
    /// From the end of the loaded segments to the end that brk(2) set,
    /// which may be within a page.
    pub heap: Range<u32>,
    pub stack: Range<u32>,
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

impl Memory {
    fn zero_filled(&self, addr: u32) -> bool {
        (self.heap.start..self.heap.end.next_multiple_of(PAGE_SIZE)).contains(&addr)
            || self.stack.contains(&addr)
    }

    fn page_mut(&mut self, addr: u32) -> Result<&mut Page, Fault> {
        let zero_filled = self.zero_filled(addr);
        match &mut self.pages[(addr >> PAGE_BITS) as usize] {
            Some(page) => Ok(&mut **page),
            page if zero_filled => Ok(page.insert(Box::new([0; PAGE_SIZE as usize]))),
            None => Err(Fault),
        }
    }

    /// Reads N bytes at addr, which must not cross a page: the CPU only
    /// makes aligned accesses.
    fn read<const N: usize>(&self, addr: u32) -> Result<[u8; N], Fault> {
        match &self.pages[(addr >> PAGE_BITS) as usize] {
            Some(page) => Ok(page[offset(addr)..][..N].try_into().unwrap()),
            None if self.zero_filled(addr) => Ok([0; N]),
            None => Err(Fault),
        }
    }

    fn write<const N: usize>(&mut self, addr: u32, bytes: [u8; N]) -> Result<(), Fault> {
        self.page_mut(addr)?[offset(addr)..][..N].copy_from_slice(&bytes);
        Ok(())
    }

    pub fn read_u8(&self, addr: u32) -> Result<u8, Fault> {
        Ok(self.read::<1>(addr)?[0])
    }

    pub fn read_u16(&self, addr: u32) -> Result<u16, Fault> {
        self.read(addr).map(u16::from_be_bytes)
    }

    pub fn read_u32(&self, addr: u32) -> Result<u32, Fault> {
        self.read(addr).map(u32::from_be_bytes)
    }

    pub fn write_u8(&mut self, addr: u32, value: u8) -> Result<(), Fault> {
        self.write(addr, [value])
    }

    pub fn write_u16(&mut self, addr: u32, value: u16) -> Result<(), Fault> {
        self.write(addr, value.to_be_bytes())
    }

    pub fn write_u32(&mut self, addr: u32, value: u32) -> Result<(), Fault> {
        self.write(addr, value.to_be_bytes())
    }

    /// Reads N words at addr, which need not be aligned, as a program's
    /// pointers to system calls need not be.
    pub fn read_words<const N: usize>(&self, addr: u32) -> Result<[u32; N], Fault> {
        let mut words = [0; N];
        for (i, word) in words.iter_mut().enumerate() {
            let mut bytes = [0; 4];
            self.read_bytes(addr.wrapping_add(4 * i as u32), &mut bytes)?;
            *word = u32::from_be_bytes(bytes);
        }
        Ok(words)
    }

    /// Writes words at addr, which need not be aligned.
    pub fn write_words(&mut self, addr: u32, words: &[u32]) -> Result<(), Fault> {
        for (i, word) in words.iter().enumerate() {
            self.write_bytes(addr.wrapping_add(4 * i as u32), &word.to_be_bytes())?;
        }
        Ok(())
    }

    pub fn read_bytes(&self, addr: u32, buf: &mut [u8]) -> Result<(), Fault> {
        for (i, b) in buf.iter_mut().enumerate() {
            *b = self.read_u8(addr.wrapping_add(i as u32))?;
        }
        Ok(())
    }

    pub fn write_bytes(&mut self, addr: u32, data: &[u8]) -> Result<(), Fault> {
        for (i, &b) in data.iter().enumerate() {
            self.write_u8(addr.wrapping_add(i as u32), b)?;
        }
        Ok(())
    }

    /// The NUL-terminated string at addr, without the NUL.
    pub fn read_cstr(&self, addr: u32) -> Result<Vec<u8>, Fault> {
        let mut s = Vec::new();
        for i in 0.. {
            match self.read_u8(addr.wrapping_add(i))? {
                0 => break,
                b => s.push(b),
            }
        }
        Ok(s)
    }

    /// Maps the pages that cover [start, end), as zeros.
    pub fn map(&mut self, start: u32, end: u32) {
        for page in &mut self.pages[(start >> PAGE_BITS) as usize..end.div_ceil(PAGE_SIZE) as usize]
        {
            page.get_or_insert_with(|| Box::new([0; PAGE_SIZE as usize]));
        }
    }

    /// Discards the pages that lie entirely within [start, end).
    pub fn unmap(&mut self, start: u32, end: u32) {
        let first = start.div_ceil(PAGE_SIZE) as usize;
        let last = (end / PAGE_SIZE) as usize;
        for page in self.pages.get_mut(first..last).unwrap_or_default() {
            *page = None;
        }
    }
}
