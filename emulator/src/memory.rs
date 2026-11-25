//! The 32-bit address space: big-endian, in pages that are created, zeroed,
//! on first write. Nothing is ever unmapped except the top of the heap.

const PAGE_BITS: u32 = 12;
pub const PAGE_SIZE: u32 = 1 << PAGE_BITS;

type Page = [u8; PAGE_SIZE as usize];

pub struct Memory {
    pages: Vec<Option<Box<Page>>>,
}

impl Default for Memory {
    fn default() -> Self {
        Memory {
            pages: vec![None; 1 << (32 - PAGE_BITS)],
        }
    }
}

fn offset(addr: u32) -> usize {
    (addr & (PAGE_SIZE - 1)) as usize
}

impl Memory {
    fn page_mut(&mut self, addr: u32) -> &mut Page {
        self.pages[(addr >> PAGE_BITS) as usize]
            .get_or_insert_with(|| Box::new([0; PAGE_SIZE as usize]))
    }

    /// Reads N bytes at addr, which must not cross a page: the CPU only
    /// makes aligned accesses.
    fn read<const N: usize>(&self, addr: u32) -> [u8; N] {
        match &self.pages[(addr >> PAGE_BITS) as usize] {
            Some(page) => page[offset(addr)..][..N].try_into().unwrap(),
            None => [0; N],
        }
    }

    fn write<const N: usize>(&mut self, addr: u32, bytes: [u8; N]) {
        self.page_mut(addr)[offset(addr)..][..N].copy_from_slice(&bytes);
    }

    pub fn read_u8(&self, addr: u32) -> u8 {
        self.read::<1>(addr)[0]
    }

    pub fn read_u16(&self, addr: u32) -> u16 {
        u16::from_be_bytes(self.read(addr))
    }

    pub fn read_u32(&self, addr: u32) -> u32 {
        u32::from_be_bytes(self.read(addr))
    }

    pub fn write_u8(&mut self, addr: u32, value: u8) {
        self.write(addr, [value]);
    }

    pub fn write_u16(&mut self, addr: u32, value: u16) {
        self.write(addr, value.to_be_bytes());
    }

    pub fn write_u32(&mut self, addr: u32, value: u32) {
        self.write(addr, value.to_be_bytes());
    }

    pub fn read_bytes(&self, addr: u32, buf: &mut [u8]) {
        for (i, b) in buf.iter_mut().enumerate() {
            *b = self.read_u8(addr.wrapping_add(i as u32));
        }
    }

    pub fn write_bytes(&mut self, addr: u32, data: &[u8]) {
        for (i, &b) in data.iter().enumerate() {
            self.write_u8(addr.wrapping_add(i as u32), b);
        }
    }

    /// The NUL-terminated string at addr, without the NUL.
    pub fn read_cstr(&self, addr: u32) -> Vec<u8> {
        (0..)
            .map(|i| self.read_u8(addr.wrapping_add(i)))
            .take_while(|&b| b != 0)
            .collect()
    }

    /// Discards the pages that lie entirely within [start, end), so that
    /// they read as zeros again.
    pub fn unmap(&mut self, start: u32, end: u32) {
        let first = start.div_ceil(PAGE_SIZE) as usize;
        let last = (end / PAGE_SIZE) as usize;
        for page in self.pages.get_mut(first..last).unwrap_or_default() {
            *page = None;
        }
    }
}
