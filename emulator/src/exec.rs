//! The integer unit's instructions, transcribed from the ISP descriptions in
//! Appendix C of The SPARC Architecture Manual, Version 8. Names follow the
//! manual: r_rs1 is r[rs1], and <31> is b31.

use crate::cpu::{Cpu, Trap};
use crate::fpu;
use crate::memory::Memory;

fn b31(x: u32) -> bool {
    x >> 31 != 0
}

fn sign_extend(x: u32, bits: u32) -> u32 {
    ((x << (32 - bits)) as i32 >> (32 - bits)) as u32
}

fn check_alignment(address: u32, size: u32) -> Result<(), Trap> {
    if address & (size - 1) != 0 {
        Err(Trap::MemAddressNotAligned)
    } else {
        Ok(())
    }
}

impl Cpu {
    /// C.5: executes the instruction at PC, or annuls it. A trap leaves PC
    /// and nPC at the trapping instruction.
    pub(crate) fn step(&mut self, mem: &mut Memory) -> Result<(), Trap> {
        let (pc, npc) = (self.pc, self.npc);
        self.advance();
        if self.annul {
            self.annul = false;
            return Ok(());
        }
        mem.read_u32(pc)
            .map_err(|_| Trap::InstructionAccessException)
            .and_then(|instruction| self.execute(mem, instruction, pc))
            .inspect_err(|_| {
                self.pc = pc;
                self.npc = npc;
            })
    }

    /// C.6: executes one instruction, fetched from pc. PC and nPC have
    /// already advanced as in C.5, so control transfers only set nPC.
    fn execute(&mut self, mem: &mut Memory, insn: u32, pc: u32) -> Result<(), Trap> {
        let rd = insn >> 25 & 31;
        match insn >> 30 {
            0 => self.format2(insn, pc, rd),
            1 => {
                // C.9 CALL Instruction
                self.set(15, pc);
                self.npc = pc.wrapping_add(insn << 2);
                Ok(())
            }
            op => {
                let op3 = insn >> 19 & 63;
                let r_rs1 = self.get(insn >> 14 & 31);
                let operand2 = if insn & 1 << 13 == 0 {
                    self.get(insn & 31)
                } else {
                    sign_extend(insn & 0x1fff, 13)
                };
                if op == 2 {
                    self.arithmetic(mem, insn, op3, rd, r_rs1, operand2, pc)
                } else {
                    self.load_store(mem, op3, rd, r_rs1.wrapping_add(operand2))
                }
            }
        }
    }

    fn format2(&mut self, insn: u32, pc: u32, rd: u32) -> Result<(), Trap> {
        let cond = insn >> 25 & 15;
        let a = insn & 1 << 29 != 0;
        let target = pc.wrapping_add(sign_extend(insn & 0x3f_ffff, 22) << 2);
        match insn >> 22 & 7 {
            // C.9 SETHI Instruction, and NOP, which is sethi 0, %g0
            4 => self.set(rd, insn << 10),
            // C.9 Branch on Integer Condition Instructions
            2 => self.branch(cond == 8, self.eval_icc(cond), a, target),
            // C.9 Floating-Point Branch on Condition Instructions
            6 => self.branch(cond == 8, self.eval_fcc(cond), a, target),
            // C.6: UNIMP, unassigned op2, and coprocessor branches with no
            // coprocessor (cp_disabled)
            _ => return Err(Trap::IllegalInstruction),
        }
        Ok(())
    }

    fn branch(&mut self, always: bool, taken: bool, a: bool, target: u32) {
        if taken {
            self.npc = target;
            if always && a {
                self.annul = true;
            }
        } else if a {
            self.annul = true;
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn arithmetic(
        &mut self,
        mem: &mut Memory,
        insn: u32,
        op3: u32,
        rd: u32,
        r_rs1: u32,
        operand2: u32,
        pc: u32,
    ) -> Result<(), Trap> {
        let cc = op3 & 0x10 != 0;
        match op3 {
            // C.9 Logical Instructions
            0x01 | 0x11 | 0x05 | 0x15 | 0x02 | 0x12 | 0x06 | 0x16 | 0x03 | 0x13 | 0x07 | 0x17 => {
                let result = match op3 & 0xf {
                    0x1 => r_rs1 & operand2,  // AND
                    0x5 => r_rs1 & !operand2, // ANDN
                    0x2 => r_rs1 | operand2,  // OR
                    0x6 => r_rs1 | !operand2, // ORN
                    0x3 => r_rs1 ^ operand2,  // XOR
                    _ => r_rs1 ^ !operand2,   // XNOR
                };
                self.set(rd, result);
                if cc {
                    self.set_icc(result, false, false);
                }
            }

            // C.9 Shift Instructions
            0x25..=0x27 => {
                let shift_count = operand2 & 31;
                self.set(
                    rd,
                    match op3 {
                        0x25 => r_rs1 << shift_count,                // SLL
                        0x26 => r_rs1 >> shift_count,                // SRL
                        _ => ((r_rs1 as i32) >> shift_count) as u32, // SRA
                    },
                );
            }

            // C.9 Add Instructions
            0x00 | 0x10 | 0x08 | 0x18 => {
                let carry = if op3 & 0x08 != 0 { self.c as u32 } else { 0 }; // ADDX
                let result = r_rs1.wrapping_add(operand2).wrapping_add(carry);
                self.set(rd, result);
                if cc {
                    let (s1, o2, r) = (b31(r_rs1), b31(operand2), b31(result));
                    self.set_icc(
                        result,
                        (s1 && o2 && !r) || (!s1 && !o2 && r),
                        (s1 && o2) || (!r && (s1 || o2)),
                    );
                }
            }

            // C.9 Tagged Add Instructions
            0x20 | 0x22 => {
                let result = r_rs1.wrapping_add(operand2);
                let (s1, o2, r) = (b31(r_rs1), b31(operand2), b31(result));
                let temp_v =
                    (s1 && o2 && !r) || (!s1 && !o2 && r) || (r_rs1 & 3 != 0 || operand2 & 3 != 0);
                if op3 == 0x22 && temp_v {
                    return Err(Trap::TagOverflow);
                }
                self.set_icc(result, temp_v, (s1 && o2) || (!r && (s1 || o2)));
                self.set(rd, result);
            }

            // C.9 Subtract Instructions
            0x04 | 0x14 | 0x0c | 0x1c => {
                let carry = if op3 & 0x08 != 0 { self.c as u32 } else { 0 }; // SUBX
                let result = r_rs1.wrapping_sub(operand2).wrapping_sub(carry);
                self.set(rd, result);
                if cc {
                    let (s1, o2, r) = (b31(r_rs1), b31(operand2), b31(result));
                    self.set_icc(
                        result,
                        (s1 && !o2 && !r) || (!s1 && o2 && r),
                        (!s1 && o2) || (r && (!s1 || o2)),
                    );
                }
            }

            // C.9 Tagged Subtract Instructions
            0x21 | 0x23 => {
                let result = r_rs1.wrapping_sub(operand2);
                let (s1, o2, r) = (b31(r_rs1), b31(operand2), b31(result));
                let temp_v =
                    (s1 && !o2 && !r) || (!s1 && o2 && r) || (r_rs1 & 3 != 0 || operand2 & 3 != 0);
                if op3 == 0x23 && temp_v {
                    return Err(Trap::TagOverflow);
                }
                self.set_icc(result, temp_v, (!s1 && o2) || (r && (!s1 || o2)));
                self.set(rd, result);
            }

            // C.9 Multiply Step Instruction
            0x24 => {
                let operand1 = ((self.n ^ self.v) as u32) << 31 | r_rs1 >> 1;
                let operand2 = if self.y & 1 == 0 { 0 } else { operand2 };
                let result = operand1.wrapping_add(operand2);
                self.y = (r_rs1 & 1) << 31 | self.y >> 1;
                self.set(rd, result);
                let (o1, o2, r) = (b31(operand1), b31(operand2), b31(result));
                self.set_icc(
                    result,
                    (o1 && o2 && !r) || (!o1 && !o2 && r),
                    (o1 && o2) || (!r && (o1 || o2)),
                );
            }

            // C.9 Multiply Instructions
            0x0a | 0x1a | 0x0b | 0x1b => {
                let product = if op3 & 1 == 0 {
                    r_rs1 as u64 * operand2 as u64 // UMUL
                } else {
                    (r_rs1 as i32 as i64 * operand2 as i32 as i64) as u64 // SMUL
                };
                let result = product as u32;
                self.y = (product >> 32) as u32;
                self.set(rd, result);
                if cc {
                    self.set_icc(result, false, false);
                }
            }

            // C.9 Divide Instructions
            0x0e | 0x1e | 0x0f | 0x1f => {
                if operand2 == 0 {
                    return Err(Trap::DivisionByZero);
                }
                let dividend = (self.y as u64) << 32 | r_rs1 as u64;
                let (result, temp_v) = if op3 & 1 == 0 {
                    // UDIV
                    let temp_64bit = dividend / operand2 as u64;
                    let temp_v = temp_64bit >> 32 != 0;
                    (if temp_v { u32::MAX } else { temp_64bit as u32 }, temp_v)
                } else {
                    // SDIV. Only -2^63 / -1 overflows 64 bits, and saturating
                    // keeps it positive, which overflows to 2^31 - 1 as it should.
                    let temp_64bit = (dividend as i64).saturating_div(operand2 as i32 as i64);
                    let temp_v = i32::try_from(temp_64bit).is_err();
                    let result = temp_64bit.clamp(i32::MIN as i64, i32::MAX as i64);
                    (result as u32, temp_v)
                };
                self.set(rd, result);
                if cc {
                    self.set_icc(result, temp_v, false);
                }
            }

            // C.9 SAVE and RESTORE Instructions; the window overflow and
            // underflow traps are handled within Cpu::save and Cpu::restore.
            0x3c | 0x3d => {
                let result = r_rs1.wrapping_add(operand2);
                if op3 == 0x3c {
                    self.save(mem)?;
                } else {
                    self.restore(mem)?;
                }
                self.set(rd, result);
            }

            // C.9 Jump and Link Instruction
            0x38 => {
                let jump_address = r_rs1.wrapping_add(operand2);
                check_alignment(jump_address, 4)?;
                self.set(rd, pc);
                self.npc = jump_address;
            }

            // C.9 Trap on Integer Condition Instructions. Linux's traps that
            // only touch registers are handled here, as SAVE and RESTORE are:
            // flush windows (ta 3), get and set icc in %g1 (ta 0x20, 0x21) and
            // get PSR in %o0 (ta 0x22).
            0x3a => {
                if self.eval_icc(rd & 15) {
                    // operand2<6:0> is software_trap# when i = 1.
                    match r_rs1.wrapping_add(operand2) & 0x7f {
                        3 => self.flush_windows(mem)?,
                        0x20 => self.set(1, self.psr() >> 20 & 15),
                        0x21 => self.set_icc_from_psr(self.get(1) << 20),
                        0x22 => self.set(8, self.psr()),
                        trap_number => return Err(Trap::Software(trap_number)),
                    }
                }
            }

            // C.9 Read State Register Instructions: RDY, and STBAR, which is
            // RDASR 15 with rd = 0
            0x28 => match insn >> 14 & 31 {
                0 => self.set(rd, self.y),
                15 if rd == 0 => {}
                _ => return Err(Trap::IllegalInstruction),
            },

            // C.9 Write State Register Instructions: WRY
            0x30 if rd == 0 => self.y = r_rs1 ^ operand2,

            // RDPSR, RDWIM, RDTBR, WRPSR, WRWIM, WRTBR, RETT
            0x29..=0x2b | 0x31..=0x33 | 0x39 => return Err(Trap::PrivilegedInstruction),

            // C.9 Flush Instruction Memory: no instructions are cached.
            0x3b => {}

            // C.10 Floating-Point Operate Instructions
            0x34 | 0x35 => fpu::fpop(self, insn)?,

            _ => return Err(Trap::IllegalInstruction),
        }
        Ok(())
    }

    /// LDDF and STDF need only word alignment here, as in qemu-sparc, since
    /// T passes newlib's sscanf word-aligned pointers to doubles.
    fn load_store(
        &mut self,
        mem: &mut Memory,
        op3: u32,
        rd: u32,
        address: u32,
    ) -> Result<(), Trap> {
        match op3 {
            // C.9 Load Instructions
            0x09 | 0x01 => {
                let byte = mem.read_u8(address)?;
                self.set(
                    rd,
                    if op3 == 0x09 {
                        byte as i8 as u32
                    } else {
                        byte as u32
                    },
                );
            }
            0x0a | 0x02 => {
                check_alignment(address, 2)?;
                let halfword = mem.read_u16(address)?;
                self.set(
                    rd,
                    if op3 == 0x0a {
                        halfword as i16 as u32
                    } else {
                        halfword as u32
                    },
                );
            }
            0x00 => {
                check_alignment(address, 4)?;
                self.set(rd, mem.read_u32(address)?);
            }
            0x03 => {
                check_alignment(address, 8)?;
                self.set(rd & !1, mem.read_u32(address)?);
                self.set(rd | 1, mem.read_u32(address.wrapping_add(4))?);
            }
            0x20 => {
                check_alignment(address, 4)?;
                self.f[rd as usize] = mem.read_u32(address)?;
            }
            0x23 => {
                check_alignment(address, 4)?;
                // Check rd parity before reading memory so an odd destination
                // register traps with FpException even on an unmapped address.
                self.f64_reg(rd)?;
                let words = [mem.read_u32(address)?, mem.read_u32(address.wrapping_add(4))?];
                self.set_f64_reg(rd, words)?;
            }
            0x21 => {
                check_alignment(address, 4)?;
                self.set_fsr(mem.read_u32(address)?);
            }

            // C.9 Store Instructions
            0x05 => mem.write_u8(address, self.get(rd) as u8)?,
            0x06 => {
                check_alignment(address, 2)?;
                mem.write_u16(address, self.get(rd) as u16)?;
            }
            0x04 => {
                check_alignment(address, 4)?;
                mem.write_u32(address, self.get(rd))?;
            }
            0x07 => {
                check_alignment(address, 8)?;
                mem.write_u32(address, self.get(rd & !1))?;
                mem.write_u32(address.wrapping_add(4), self.get(rd | 1))?;
            }
            0x24 => {
                check_alignment(address, 4)?;
                mem.write_u32(address, self.f[rd as usize])?;
            }
            0x27 => {
                check_alignment(address, 4)?;
                let [hi, lo] = self.f64_reg(rd)?;
                mem.write_u32(address, hi)?;
                mem.write_u32(address.wrapping_add(4), lo)?;
            }
            0x25 => {
                check_alignment(address, 4)?;
                mem.write_u32(address, self.fsr)?;
            }

            // C.9 Atomic Load-Store Unsigned Byte Instructions
            0x0d => {
                let byte = mem.read_u8(address)?;
                mem.write_u8(address, 0xff)?;
                self.set(rd, byte as u32);
            }

            // C.9 Swap Register with Memory Instructions
            0x0f => {
                check_alignment(address, 4)?;
                let temp = self.get(rd);
                let word = mem.read_u32(address)?;
                mem.write_u32(address, temp)?;
                self.set(rd, word);
            }

            // Alternate space loads and stores, and STDFQ
            0x10..=0x1f | 0x26 => return Err(Trap::PrivilegedInstruction),

            // C.6: unassigned op3, and coprocessor loads and stores with no
            // coprocessor (cp_disabled)
            _ => return Err(Trap::IllegalInstruction),
        }
        Ok(())
    }
}

/// Expectations worked out by hand from the C.9 formulas.
#[cfg(test)]
mod tests {
    use crate::cpu::{Cpu, Trap};
    use crate::memory::Memory;

    /// op3 %g1, %g2, %g3
    fn arith(op3: u32) -> u32 {
        2 << 30 | 3 << 25 | op3 << 19 | 1 << 14 | 2
    }

    /// Runs op3 on a and b with every icc flag set to icc, giving the result
    /// and N, Z, V and C.
    fn run(
        cpu: &mut Cpu,
        mem: &mut Memory,
        op3: u32,
        a: u32,
        b: u32,
        icc: bool,
    ) -> Result<(u32, [bool; 4]), Trap> {
        cpu.set(1, a);
        cpu.set(2, b);
        (cpu.n, cpu.z, cpu.v, cpu.c) = (icc, icc, icc, icc);
        cpu.execute(mem, arith(op3), 0x1000)?;
        Ok((cpu.get(3), [cpu.n, cpu.z, cpu.v, cpu.c]))
    }

    const ADDCC: u32 = 0x10;
    const ADDXCC: u32 = 0x18;
    const SUBCC: u32 = 0x14;
    const SUBXCC: u32 = 0x1c;
    const TADDCC: u32 = 0x20;
    const TSUBCC: u32 = 0x21;
    const TADDCCTV: u32 = 0x22;
    const ANDCC: u32 = 0x11;
    const MULSCC: u32 = 0x24;
    const UMULCC: u32 = 0x1a;
    const SMUL: u32 = 0x0b;
    const UDIV: u32 = 0x0e;
    const UDIVCC: u32 = 0x1e;
    const SDIVCC: u32 = 0x1f;

    #[test]
    fn condition_codes() {
        const T: bool = true;
        const F: bool = false;
        #[rustfmt::skip]
        let cases = [
            // op3, rs1, operand2, carry in, result, [N, Z, V, C]
            (ADDCC, 0x7fff_ffff, 1, F, 0x8000_0000, [T, F, T, F]),
            (ADDCC, 0xffff_ffff, 1, F, 0, [F, T, F, T]),
            (ADDCC, 0x8000_0000, 0x8000_0000, F, 0, [F, T, T, T]),
            (ADDXCC, 0xffff_ffff, 0, T, 0, [F, T, F, T]),
            (ADDXCC, 0x7fff_ffff, 0, T, 0x8000_0000, [T, F, T, F]),
            (SUBCC, 0, 1, F, 0xffff_ffff, [T, F, F, T]),
            (SUBCC, 0x8000_0000, 1, F, 0x7fff_ffff, [F, F, T, F]),
            (SUBCC, 5, 5, F, 0, [F, T, F, F]),
            (SUBXCC, 0, 0, T, 0xffff_ffff, [T, F, F, T]),
            (SUBXCC, 0x8000_0000, 0, T, 0x7fff_ffff, [F, F, T, F]),
            (TADDCC, 1, 4, F, 5, [F, F, T, F]),
            (TADDCC, 4, 8, F, 12, [F, F, F, F]),
            (TADDCC, 0x7fff_fffc, 4, F, 0x8000_0000, [T, F, T, F]),
            (TSUBCC, 8, 2, F, 6, [F, F, T, F]),
            (TSUBCC, 8, 4, F, 4, [F, F, F, F]),
            (ANDCC, 0x8000_0000, 0xffff_ffff, T, 0x8000_0000, [T, F, F, F]),
            (UMULCC, 0xffff_ffff, 2, T, 0xffff_fffe, [T, F, F, F]),
        ];
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        for (op3, a, b, carry, result, icc) in cases {
            assert_eq!(
                run(&mut cpu, &mut mem, op3, a, b, carry),
                Ok((result, icc)),
                "op3 {op3:#x} on {a:#x}, {b:#x}"
            );
        }
    }

    #[test]
    fn tagged_overflow_traps() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        cpu.set(3, 99);
        assert_eq!(
            run(&mut cpu, &mut mem, TADDCCTV, 1, 4, false),
            Err(Trap::TagOverflow)
        );
        assert_eq!(cpu.get(3), 99);
        assert_eq!(
            run(&mut cpu, &mut mem, TADDCCTV, 4, 4, false),
            Ok((8, [false; 4]))
        );
    }

    #[test]
    fn multiply_step() {
        // operand1 = (N xor V) r[rs1]<31:1> = 0x80000001; Y<0> = 1, so
        // operand2 = 5; Y becomes r[rs1]<0> Y<31:1>.
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        cpu.y = 1;
        cpu.set(1, 3);
        cpu.set(2, 5);
        (cpu.n, cpu.z, cpu.v, cpu.c) = (true, false, false, false);
        cpu.execute(&mut mem, arith(MULSCC), 0).unwrap();
        assert_eq!(cpu.get(3), 0x8000_0006);
        assert_eq!(cpu.y, 0x8000_0000);
        assert_eq!([cpu.n, cpu.z, cpu.v, cpu.c], [true, false, false, false]);
    }

    #[test]
    fn multiply_high_word_in_y() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        run(&mut cpu, &mut mem, UMULCC, 0xffff_ffff, 2, false).unwrap();
        assert_eq!(cpu.y, 1);
        assert_eq!(
            run(&mut cpu, &mut mem, SMUL, 0xffff_ffff, 2, false)
                .unwrap()
                .0,
            0xffff_fffe
        );
        assert_eq!(cpu.y, 0xffff_ffff);
    }

    #[test]
    fn divide() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        let mut div = |op3, y, a, b| {
            cpu.y = y;
            run(&mut cpu, &mut mem, op3, a, b, false)
        };
        assert_eq!(div(UDIV, 0, 7, 2).unwrap().0, 3);
        // (Y r[rs1]) = 2^32 overflows: the largest unsigned integer.
        assert_eq!(
            div(UDIVCC, 1, 0, 1),
            Ok((0xffff_ffff, [true, false, true, false]))
        );
        // +2^31 and -2^31 / -1 overflow to 2^31 - 1.
        assert_eq!(
            div(SDIVCC, 0, 0x8000_0000, 1),
            Ok((0x7fff_ffff, [false, false, true, false]))
        );
        assert_eq!(
            div(SDIVCC, 0xffff_ffff, 0x8000_0000, 0xffff_ffff),
            Ok((0x7fff_ffff, [false, false, true, false]))
        );
        // -2^63 / -1, which overflows even 64 bits, is positive.
        assert_eq!(
            div(SDIVCC, 0x8000_0000, 0, 0xffff_ffff),
            Ok((0x7fff_ffff, [false, false, true, false]))
        );
        // -7 / 2 rounds toward zero.
        assert_eq!(
            div(SDIVCC, 0xffff_ffff, 0xffff_fff9, 2),
            Ok((0xffff_fffd, [true, false, false, false]))
        );
        assert_eq!(div(UDIV, 0, 1, 0), Err(Trap::DivisionByZero));
    }

    #[test]
    fn branches_and_annulling() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        // b<cond>[,a] .+0x40 at 0x1000, with PC and nPC advanced as in C.5
        let mut branch = |cond: u32, a: bool, z: bool| {
            cpu.z = z;
            cpu.annul = false;
            cpu.npc = 0x1008;
            cpu.execute(
                &mut mem,
                (a as u32) << 29 | cond << 25 | 2 << 22 | 0x10,
                0x1000,
            )
            .unwrap();
            (cpu.npc, cpu.annul)
        };
        assert_eq!(branch(8, true, false), (0x1040, true)); // ba,a
        assert_eq!(branch(8, false, false), (0x1040, false)); // ba
        assert_eq!(branch(9, true, false), (0x1040, false)); // bne,a taken
        assert_eq!(branch(9, true, true), (0x1008, true)); // bne,a not taken
        assert_eq!(branch(9, false, true), (0x1008, false)); // bne not taken
    }

    #[test]
    fn call_and_sethi() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        cpu.execute(&mut mem, 1 << 30 | 0x3fff_fffc, 0x2000)
            .unwrap(); // call .-16
        assert_eq!((cpu.get(15), cpu.npc), (0x2000, 0x1ff0));
        cpu.execute(&mut mem, 5 << 25 | 4 << 22 | 0x3f_ffff, 0)
            .unwrap(); // sethi %hi(0xfffffc00), %g5
        assert_eq!(cpu.get(5), 0xffff_fc00);
    }

    #[test]
    fn lddf_odd_register_traps_before_memory_access() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        // ldd [%g1], %f3 (op=3, rd=3, op3=0x23, rs1=1, i=0, rs2=0)
        let lddf_odd = 3 << 30 | 3 << 25 | 0x23 << 19 | 1 << 14;
        // Aligned but unmapped address: odd rd must trap with FpException
        // (ftt = INVALID_FP_REGISTER = 6), not DataAccessException.
        cpu.set(1, 0x4000);
        assert_eq!(
            cpu.execute(&mut mem, lddf_odd, 0x1000),
            Err(Trap::FpException)
        );
        assert_eq!(cpu.fsr >> 14 & 7, 6);
        // Unaligned address still checks alignment first.
        cpu.set(1, 0x4002);
        assert_eq!(
            cpu.execute(&mut mem, lddf_odd, 0x1000),
            Err(Trap::MemAddressNotAligned)
        );
    }

    #[test]
    fn ta_3_flushes_windows_in_step() {
        let (mut cpu, mut mem) = (Cpu::default(), Memory::default());
        mem.map(0x1000, 0x2000);
        mem.set_stack(0xf_0000..0x11_0000);
        // From the starting window, whose registers are spilled too.
        cpu.set(14, 0x10_0000);
        cpu.set(16, 0x1234);
        cpu.save(&mut mem).unwrap();
        // ta 3: op=2, rd=8 (always), op3=0x3a, rs1=0, i=1, imm=3
        let ta3 = 2 << 30 | 8 << 25 | 0x3a << 19 | 1 << 13 | 3;
        mem.write_u32(0x1000, ta3).unwrap();
        (cpu.pc, cpu.npc) = (0x1000, 0x1004);
        assert_eq!(cpu.step(&mut mem), Ok(()));
        assert_eq!((cpu.pc, cpu.npc), (0x1004, 0x1008));
        assert_eq!(mem.read_u32(0x10_0000), Ok(0x1234));
    }
}
