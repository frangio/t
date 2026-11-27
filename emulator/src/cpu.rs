//! Processor state, and the register window handling that the Linux kernel
//! does in its window overflow, underflow and flush traps.

use std::fmt;

use crate::memory::{Fault, Memory};

const NWINDOWS: u32 = 8;
// WIM is a u8 so that rotate_left and rotate_right move it by one window,
// as the window underflow and overflow traps do.
const _: () = assert!(NWINDOWS == u8::BITS);

const FSR_FTT: u32 = 7 << 14;
const INVALID_FP_REGISTER: u32 = 6;

/// A trap that the emulated kernel does not handle by itself.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Trap {
    InstructionAccessException,
    DataAccessException,
    IllegalInstruction,
    PrivilegedInstruction,
    MemAddressNotAligned,
    FpException,
    TagOverflow,
    DivisionByZero,
    /// A Ticc instruction, with its trap number.
    Software(u32),
}

impl From<Fault> for Trap {
    fn from(_: Fault) -> Trap {
        Trap::DataAccessException
    }
}

pub(crate) struct Cpu {
    pub(crate) pc: u32,
    pub(crate) npc: u32,
    /// Set by an annulling branch to skip its delay slot instruction.
    pub(crate) annul: bool,
    /// The globals, then each window's outs and locals. A window's ins are
    /// the next window's outs.
    regs: [u32; 8 + 16 * NWINDOWS as usize],
    cwp: u32,
    wim: u8,
    // The integer condition codes, PSR.icc.
    pub(crate) n: bool,
    pub(crate) z: bool,
    pub(crate) v: bool,
    pub(crate) c: bool,
    pub(crate) y: u32,
    pub(crate) f: [u32; 32],
    pub(crate) fsr: u32,
}

impl Default for Cpu {
    /// The state in which qemu-sparc starts a process, but for WIM: as on
    /// Linux, the process starts in a valid window, and the one above it,
    /// where its caller's would be, is invalid. (qemu marks the starting
    /// window itself invalid, so that windows 1 to 7 look like callers.)
    fn default() -> Self {
        Cpu {
            pc: 0,
            npc: 4,
            annul: false,
            regs: [0; 8 + 16 * NWINDOWS as usize],
            cwp: 0,
            wim: 2,
            n: false,
            z: true,
            v: false,
            c: false,
            y: 0,
            f: [0; 32],
            fsr: 4 << 17, // FSR.ver
        }
    }
}

fn index(cwp: u32, r: u32) -> usize {
    if r < 8 {
        r as usize
    } else {
        8 + ((cwp * 16 + r - 8) % (16 * NWINDOWS)) as usize
    }
}

impl Cpu {
    pub(crate) fn get(&self, r: u32) -> u32 {
        self.regs[index(self.cwp, r)]
    }

    pub(crate) fn set(&mut self, r: u32, value: u32) {
        if r != 0 {
            self.regs[index(self.cwp, r)] = value;
        }
    }

    pub(crate) fn advance(&mut self) {
        self.pc = self.npc;
        self.npc = self.npc.wrapping_add(4);
    }

    pub(crate) fn psr(&self) -> u32 {
        let icc =
            (self.n as u32) << 3 | (self.z as u32) << 2 | (self.v as u32) << 1 | self.c as u32;
        0x0400_0000 | icc << 20 | self.cwp
    }

    pub(crate) fn set_icc_from_psr(&mut self, psr: u32) {
        (self.n, self.z, self.v, self.c) = (
            psr >> 23 & 1 != 0,
            psr >> 22 & 1 != 0,
            psr >> 21 & 1 != 0,
            psr >> 20 & 1 != 0,
        );
    }

    /// Sets icc as most instructions that end in cc do: N and Z from the
    /// result, and V and C as given.
    pub(crate) fn set_icc(&mut self, result: u32, v: bool, c: bool) {
        self.n = result >> 31 != 0;
        self.z = result == 0;
        self.v = v;
        self.c = c;
    }

    /// LDFSR: loads word into FSR, keeping ver, ftt and qne (always 0) and
    /// reading the reserved and unused bits as zero.
    pub(crate) fn set_fsr(&mut self, word: u32) {
        self.fsr = word & 0xcfc0_0fff | self.fsr & 0x000f_c000;
    }

    /// Sets FSR.ftt and returns the resulting floating-point trap.
    pub(crate) fn fp_exception(&mut self, ftt: u32) -> Trap {
        self.fsr = self.fsr & !FSR_FTT | ftt << 14;
        Trap::FpException
    }

    /// Reads the double-precision register pair starting at even register r,
    /// or traps with INVALID_FP_REGISTER if r is odd.
    pub(crate) fn f64_reg(&mut self, r: u32) -> Result<[u32; 2], Trap> {
        if r & 1 != 0 {
            return Err(self.fp_exception(INVALID_FP_REGISTER));
        }
        let r = r as usize;
        Ok([self.f[r], self.f[r + 1]])
    }

    /// Writes the double-precision register pair starting at even register r,
    /// or traps with INVALID_FP_REGISTER if r is odd.
    pub(crate) fn set_f64_reg(&mut self, r: u32, words: [u32; 2]) -> Result<(), Trap> {
        if r & 1 != 0 {
            return Err(self.fp_exception(INVALID_FP_REGISTER));
        }
        let r = r as usize;
        self.f[r] = words[0];
        self.f[r + 1] = words[1];
        Ok(())
    }

    /// C.9 Branch on Integer Condition Instructions: eval_icc.
    pub(crate) fn eval_icc(&self, cond: u32) -> bool {
        let (n, z, v, c) = (self.n, self.z, self.v, self.c);
        match cond {
            0 => false,            // BN
            1 => z,                // BE
            2 => z || (n ^ v),     // BLE
            3 => n ^ v,            // BL
            4 => c || z,           // BLEU
            5 => c,                // BCS
            6 => n,                // BNEG
            7 => v,                // BVS
            8 => true,             // BA
            9 => !z,               // BNE
            10 => !(z || (n ^ v)), // BG
            11 => !(n ^ v),        // BGE
            12 => !c && !z,        // BGU
            13 => !c,              // BCC
            14 => !n,              // BPOS
            _ => !v,               // BVC
        }
    }

    /// C.9 Floating-Point Branch on Condition Instructions: eval_fcc.
    pub(crate) fn eval_fcc(&self, cond: u32) -> bool {
        let fcc = self.fsr >> 10 & 3;
        let (e, l, g, u) = (fcc == 0, fcc == 1, fcc == 2, fcc == 3);
        match cond {
            0 => false,        // FBN
            1 => l || g || u,  // FBNE
            2 => l || g,       // FBLG
            3 => l || u,       // FBUL
            4 => l,            // FBL
            5 => g || u,       // FBUG
            6 => g,            // FBG
            7 => u,            // FBU
            8 => true,         // FBA
            9 => e,            // FBE
            10 => e || u,      // FBUE
            11 => e || g,      // FBGE
            12 => e || g || u, // FBUGE
            13 => e || l,      // FBLE
            14 => e || l || u, // FBULE
            _ => e || l || g,  // FBO
        }
    }

    /// Moves to the next window, as SAVE does, first spilling the oldest
    /// window to the stack if there is no free one.
    pub(crate) fn save(&mut self, mem: &mut Memory) -> Result<(), Trap> {
        let new = (self.cwp + NWINDOWS - 1) % NWINDOWS;
        if self.wim & 1 << new != 0 {
            self.spill(mem, (new + NWINDOWS - 1) % NWINDOWS)?;
            self.wim = self.wim.rotate_right(1);
        }
        self.cwp = new;
        Ok(())
    }

    /// Moves to the previous window, as RESTORE does, filling it from the
    /// stack if it was spilled.
    pub(crate) fn restore(&mut self, mem: &Memory) -> Result<(), Trap> {
        let new = (self.cwp + 1) % NWINDOWS;
        if self.wim & 1 << new != 0 {
            self.fill(mem, new)?;
            self.wim = self.wim.rotate_left(1);
        }
        self.cwp = new;
        Ok(())
    }

    /// Spills every window but the current one, so that the whole stack is in
    /// memory, as the flush windows trap does.
    pub(crate) fn flush_windows(&mut self, mem: &mut Memory) -> Result<(), Trap> {
        let mut w = (self.cwp + 1) % NWINDOWS;
        while self.wim & 1 << w == 0 {
            self.spill(mem, w)?;
            w = (w + 1) % NWINDOWS;
        }
        self.wim = 1 << ((self.cwp + 1) % NWINDOWS);
        Ok(())
    }

    /// The stack pointer of window w, where its locals and ins are saved.
    fn save_area(&self, w: u32) -> Result<u32, Trap> {
        let sp = self.regs[index(w, 14)];
        if sp & 7 != 0 {
            return Err(Trap::MemAddressNotAligned);
        }
        Ok(sp)
    }

    fn spill(&self, mem: &mut Memory, w: u32) -> Result<(), Trap> {
        let sp = self.save_area(w)?;
        for i in 0..16 {
            mem.write_u32(sp.wrapping_add(4 * i), self.regs[index(w, 16 + i)])?;
        }
        Ok(())
    }

    fn fill(&mut self, mem: &Memory, w: u32) -> Result<(), Trap> {
        let sp = self.save_area(w)?;
        for i in 0..16 {
            self.regs[index(w, 16 + i)] = mem.read_u32(sp.wrapping_add(4 * i))?;
        }
        Ok(())
    }
}

/// The format of qemu's `-d cpu` log, so that traces can be compared.
impl fmt::Display for Cpu {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        writeln!(f, "pc: {:08x}  npc: {:08x}", self.pc, self.npc)?;
        for (name, base) in [("g", 0), ("o", 8), ("l", 16), ("i", 24)] {
            write!(f, "%{name}0-7:")?;
            for r in base..base + 8 {
                write!(f, " {:08x}", self.get(r))?;
            }
            writeln!(f, "{}", if base == 0 { "" } else { " " })?;
        }
        let flag = |set, c| if set { c } else { '-' };
        writeln!(
            f,
            "psr: {:08x} (icc: {}{}{}{} SPE: ---) wim: {:08x}",
            self.psr(),
            flag(self.n, 'N'),
            flag(self.z, 'Z'),
            flag(self.v, 'V'),
            flag(self.c, 'C'),
            self.wim
        )?;
        writeln!(f, "fsr: {:08x} y: {:08x}\n", self.fsr, self.y)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stack() -> Memory {
        let mut mem = Memory::default();
        mem.set_stack(0xf_0000..0x11_0000);
        mem
    }

    /// The stack pointer of the frame at depth d.
    fn sp(d: u32) -> u32 {
        0x10_0000 - 0x100 * d
    }

    /// Calls 20 frames deep, each with its own %sp and %l0, so that windows
    /// are spilled, then checks the save areas and returns.
    #[test]
    fn windows_spill_and_fill() {
        let (mut cpu, mut mem) = (Cpu::default(), stack());
        for d in 0..20 {
            cpu.set(14, sp(d));
            cpu.set(16, d);
            cpu.save(&mut mem).unwrap();
        }
        cpu.set(14, sp(20));
        // The System V ABI save area: %l0 at %sp, %i6 (%fp) at %sp + 56.
        for d in 0..10 {
            assert_eq!(mem.read_u32(sp(d)), Ok(d));
            assert_eq!(
                mem.read_u32(sp(d) + 56),
                Ok(if d == 0 { 0 } else { sp(d - 1) })
            );
        }
        for d in (0..20).rev() {
            cpu.restore(&mem).unwrap();
            assert_eq!((cpu.get(16), cpu.get(14)), (d, sp(d)));
        }
    }

    #[test]
    fn flush_windows_writes_every_frame() {
        let (mut cpu, mut mem) = (Cpu::default(), stack());
        // From the starting window, whose registers are spilled too.
        for d in 0..3 {
            cpu.set(14, sp(d));
            cpu.set(16, 100 + d);
            cpu.save(&mut mem).unwrap();
        }
        cpu.flush_windows(&mut mem).unwrap();
        for d in 0..3 {
            assert_eq!(mem.read_u32(sp(d)), Ok(100 + d));
        }
        // Changes to the stack now reach the registers on return.
        mem.write_u32(sp(1), 7).unwrap();
        cpu.restore(&mem).unwrap();
        cpu.restore(&mem).unwrap();
        assert_eq!(cpu.get(16), 7);
    }
}
