//! The floating-point unit: C.7 complete_fp_execution and the FPop
//! instructions of C.10, with the NaN, underflow and integer overflow rules
//! of Appendix N. Single and double operations compute in f64, which rounds
//! single results correctly since 53 >= 2 * 24 + 2. Directed rounding and
//! the inexact exception come from the sign of each operation's exact error.
//! Quad precision is not implemented, as on most SPARC v8 hardware.

use std::cmp::Ordering;
use std::cmp::Ordering::{Equal, Greater, Less};

use crate::cpu::{Cpu, Trap};

// Exceptions, as in FSR.cexc.
const NV: u32 = 0x10;
const OF: u32 = 0x08;
const UF: u32 = 0x04;
const DZ: u32 = 0x02;
const NX: u32 = 0x01;

// FSR.ftt values.
const IEEE_754_EXCEPTION: u32 = 1;
const UNIMPLEMENTED_FPOP: u32 = 3;
const INVALID_FP_REGISTER: u32 = 6;

const FTT: u32 = 7 << 14;
const CEXC: u32 = 0x1f;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Fmt {
    S,
    D,
}
use Fmt::{D, S};

/// A floating-point value in the bits of its format.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct F {
    fmt: Fmt,
    bits: u64,
}

impl F {
    fn is_nan(self) -> bool {
        match self.fmt {
            S => self.bits & 0x7fff_ffff > 0x7f80_0000,
            D => self.bits & !(1 << 63) > 0x7ff0_0000_0000_0000,
        }
    }

    fn is_snan(self) -> bool {
        let quiet = match self.fmt {
            S => 1 << 22,
            D => 1 << 51,
        };
        self.is_nan() && self.bits & quiet == 0
    }

    fn sign(self) -> bool {
        match self.fmt {
            S => self.bits >> 31 & 1 != 0,
            D => self.bits >> 63 != 0,
        }
    }

    fn value(self) -> f64 {
        match self.fmt {
            S => f32::from_bits(self.bits as u32) as f64,
            D => f64::from_bits(self.bits),
        }
    }

    /// N.4 NaN transformation: the NaN in fmt with this NaN's sign and the
    /// leading bits of its fraction, made quiet.
    fn nan_to(self, fmt: Fmt) -> F {
        let fraction = match self.fmt {
            S => (self.bits & 0x7f_ffff) << 29,
            D => self.bits & 0xf_ffff_ffff_ffff,
        };
        let sign = self.sign() as u64;
        let bits = match fmt {
            S => sign << 31 | 0x7fc0_0000 | fraction >> 29,
            D => sign << 63 | 0x7ff8_0000_0000_0000 | fraction,
        };
        F { fmt, bits }
    }
}

/// N.4: the quiet NaN with sign 0 and all ones in exponent and fraction.
fn default_nan(fmt: Fmt) -> F {
    let bits = match fmt {
        S => 0x7fff_ffff,
        D => 0x7fff_ffff_ffff_ffff,
    };
    F { fmt, bits }
}

/// N.4: the result of an operation on rs1 and rs2 if either is a NaN. An
/// operation with one operand passes it as both.
fn propagate_nan(rs1: F, rs2: F, fmt: Fmt) -> Option<(F, u32)> {
    let nan = [rs2, rs1]
        .into_iter()
        .find(|f| f.is_snan())
        .or([rs2, rs1].into_iter().find(|f| f.is_nan()))?;
    let texc = if rs1.is_snan() || rs2.is_snan() {
        NV
    } else {
        0
    };
    Some((nan.nan_to(fmt), texc))
}

/// Steps x by one unit in the last place towards the exact value, which
/// lies in direction err from it, if rounding direction rd (FSR.RD) calls
/// for it. Returns the new value and its error.
macro_rules! direct {
    ($x:expr, $err:expr, $rd:expr) => {{
        let (x, err) = ($x, $err);
        let step = match $rd {
            1 => (x > 0.0 && err == Less) || (x < 0.0 && err == Greater), // toward 0
            2 => err == Greater,                                          // toward +inf
            3 => err == Less,                                             // toward -inf
            _ => false,                                                   // nearest
        };
        match (step, err) {
            (true, Greater) => (x.next_up(), Less),
            (true, _) => (x.next_down(), Greater),
            (false, _) => (x, err),
        }
    }};
}

/// Rounds r to fmt in rounding direction rd, where r is an f64 rounded to
/// nearest and err is the direction of the exact result from it. Adds the
/// overflow, underflow and inexact exceptions; ufm is FSR.UFM.
fn round(fmt: Fmt, r: f64, err: Ordering, rd: u32, ufm: bool) -> (F, u32) {
    let min_normal = match fmt {
        S => f32::MIN_POSITIVE as f64,
        D => f64::MIN_POSITIVE,
    };
    // N.5, N.6: tininess is detected before rounding.
    let toward_zero = (r > 0.0 && err == Less) || (r < 0.0 && err == Greater);
    let tiny = (r != 0.0 || err != Equal)
        && (r.abs() < min_normal || (r.abs() == min_normal && toward_zero));
    let (r, err) = direct!(r, err, rd);
    let (result, err, overflow) = match fmt {
        D => (
            F {
                fmt,
                bits: r.to_bits(),
            },
            err,
            r.is_infinite() && err != Equal,
        ),
        S => {
            let s = r as f32;
            let err = if s as f64 == r {
                err
            } else {
                r.partial_cmp(&(s as f64)).unwrap()
            };
            let overflow = s.is_infinite() && err != Equal;
            let (s, err) = direct!(s, err, rd);
            (
                F {
                    fmt,
                    bits: s.to_bits() as u64,
                },
                err,
                overflow,
            )
        }
    };
    let inexact = err != Equal;
    let mut texc = if inexact { NX } else { 0 };
    if overflow {
        texc |= OF;
    }
    if tiny && (inexact || ufm) {
        texc |= UF;
    }
    (result, texc)
}

#[derive(Clone, Copy)]
enum Op {
    Add,
    Sub,
    Mul,
    Div,
    Sqrt,
}

/// C.10 Floating-Point Add and Subtract, Multiply and Divide, and Square
/// Root Instructions; square root passes its operand as both rs1 and rs2.
fn arith(op: Op, rs1: F, rs2: F, fmt: Fmt, rd: u32, ufm: bool) -> (F, u32) {
    if let Some(nan) = propagate_nan(rs1, rs2, fmt) {
        return nan;
    }
    let (a, b) = (rs1.value(), rs2.value());
    let r = match op {
        Op::Add => a + b,
        Op::Sub => a - b,
        Op::Mul => a * b,
        Op::Div => a / b,
        Op::Sqrt => b.sqrt(),
    };
    if r.is_nan() {
        return (default_nan(fmt), NV);
    }
    if let Op::Div = op
        && b == 0.0
        && a.is_finite()
    {
        return (round(fmt, r, Equal, rd, ufm).0, DZ);
    }
    let err = if !(a.is_finite() && b.is_finite()) {
        Equal
    } else if r.is_infinite() {
        // Overflow: the exact result is finite.
        if r > 0.0 { Less } else { Greater }
    } else {
        // The exact error, or a value with its sign.
        let e = match op {
            Op::Add | Op::Sub => {
                let b = if let Op::Sub = op { -b } else { b };
                let bb = r - a;
                (a - (r - bb)) + (b - bb)
            }
            Op::Mul => a.mul_add(b, -r),
            Op::Div => (-r).mul_add(b, a) * b.signum(),
            Op::Sqrt => (-r).mul_add(r, b),
        };
        e.partial_cmp(&0.0).unwrap()
    };
    round(fmt, r, err, rd, ufm)
}

/// C.10 Floating-Point Compare Instructions: fcc, as in Table 4-5. FCMPE
/// (signal) also signals on quiet NaNs.
fn compare(rs1: F, rs2: F, signal: bool) -> (u32, u32) {
    if rs1.is_nan() || rs2.is_nan() {
        let invalid = signal || rs1.is_snan() || rs2.is_snan();
        return (3, if invalid { NV } else { 0 });
    }
    let (a, b) = (rs1.value(), rs2.value());
    (
        if a == b {
            0
        } else if a < b {
            1
        } else {
            2
        },
        0,
    )
}

/// C.10 Convert Floating-Point to Integer Instructions, rounding toward
/// zero, with N.7 for NaNs and results out of range.
fn to_int(rs2: F) -> (F, u32) {
    let v = rs2.value().trunc();
    let (bits, texc) = if rs2.is_nan() || !(-2147483648.0..2147483648.0).contains(&v) {
        (if rs2.sign() { 0x8000_0000 } else { 0x7fff_ffff }, NV)
    } else {
        (v as i32 as u32, if v != rs2.value() { NX } else { 0 })
    };
    (
        F {
            fmt: S,
            bits: bits as u64,
        },
        texc,
    )
}

/// C.10 Convert Between Floating-Point Formats Instructions.
fn convert(rs2: F, fmt: Fmt, rd: u32, ufm: bool) -> (F, u32) {
    match propagate_nan(rs2, rs2, fmt) {
        Some(nan) => nan,
        None => round(fmt, rs2.value(), Equal, rd, ufm),
    }
}

enum Out {
    Reg(F),
    Fcc(u32),
}

/// Executes an FPop, giving its result and exceptions (texc), or the ftt of
/// an fp_exception trap.
fn operate(cpu: &Cpu, insn: u32) -> Result<(Out, u32), u32> {
    let (rs1, rs2) = (insn >> 14 & 31, insn & 31);
    let opf = insn >> 5 & 0x1ff;
    let rd = cpu.fsr >> 30;
    let ufm = cpu.fsr & 1 << 25 != 0;
    let reg = |fmt, r: u32| {
        let r = r as usize;
        match fmt {
            S => Ok(F {
                fmt,
                bits: cpu.f[r] as u64,
            }),
            D if r & 1 == 0 => Ok(F {
                fmt,
                bits: (cpu.f[r] as u64) << 32 | cpu.f[r + 1] as u64,
            }),
            D => Err(INVALID_FP_REGISTER),
        }
    };
    // The low bits of opf give the operand format: 1 single, 2 double.
    let fmt = if opf & 3 == 1 { S } else { D };
    let (result, texc) = match (insn >> 19 & 63, opf) {
        // C.10 Floating-Point Move Instructions
        (0x34, 0x01 | 0x05 | 0x09) => {
            let f = reg(S, rs2)?.bits;
            let sresult = match opf {
                0x01 => f,               // FMOVs
                0x05 => f ^ 0x8000_0000, // FNEGs
                _ => f & 0x7fff_ffff,    // FABSs
            };
            (
                F {
                    fmt: S,
                    bits: sresult,
                },
                0,
            )
        }
        // C.10 Floating-Point Square Root Instructions
        (0x34, 0x29 | 0x2a) => {
            let f = reg(fmt, rs2)?;
            arith(Op::Sqrt, f, f, fmt, rd, ufm)
        }
        // C.10 Floating-Point Add and Subtract, Multiply and Divide
        // Instructions
        (0x34, 0x41 | 0x42 | 0x45 | 0x46 | 0x49 | 0x4a | 0x4d | 0x4e) => {
            let op = [Op::Add, Op::Sub, Op::Mul, Op::Div][(opf >> 2 & 3) as usize];
            arith(op, reg(fmt, rs1)?, reg(fmt, rs2)?, fmt, rd, ufm)
        }
        (0x34, 0x69) => arith(Op::Mul, reg(S, rs1)?, reg(S, rs2)?, D, rd, ufm), // FsMULd
        // C.10 Convert Integer to Floating-Point Instructions
        (0x34, 0xc4) => round(S, cpu.f[rs2 as usize] as i32 as f64, Equal, rd, ufm),
        (0x34, 0xc8) => round(D, cpu.f[rs2 as usize] as i32 as f64, Equal, rd, ufm),
        // C.10 Convert Floating-Point to Integer Instructions
        (0x34, 0xd1 | 0xd2) => to_int(reg(if opf == 0xd1 { S } else { D }, rs2)?),
        // C.10 Convert Between Floating-Point Formats Instructions
        (0x34, 0xc9) => convert(reg(S, rs2)?, D, rd, ufm),
        (0x34, 0xc6) => convert(reg(D, rs2)?, S, rd, ufm),
        // C.10 Floating-Point Compare Instructions
        (0x35, 0x51 | 0x52 | 0x55 | 0x56) => {
            let (fcc, texc) = compare(reg(fmt, rs1)?, reg(fmt, rs2)?, opf & 4 != 0);
            return Ok((Out::Fcc(fcc), texc));
        }
        _ => return Err(UNIMPLEMENTED_FPOP),
    };
    Ok((Out::Reg(result), texc))
}

/// Executes an FPop and completes it as in C.7 complete_fp_execution.
pub fn fpop(cpu: &mut Cpu, insn: u32) -> Result<(), Trap> {
    let rd = (insn >> 25 & 31) as usize;
    let (out, texc) = match operate(cpu, insn) {
        Ok((Out::Reg(F { fmt: D, .. }), _)) if rd & 1 != 0 => {
            return Err(fp_exception(cpu, INVALID_FP_REGISTER));
        }
        Ok(done) => done,
        Err(ftt) => return Err(fp_exception(cpu, ftt)),
    };
    let tem = cpu.fsr >> 23 & 0x1f;
    if texc & tem != 0 {
        let cexc = 1 << (31 - (texc & tem).leading_zeros());
        cpu.fsr = cpu.fsr & !CEXC | cexc;
        return Err(fp_exception(cpu, IEEE_754_EXCEPTION));
    }
    // cexc <- texc; aexc <- aexc or texc; ftt <- 0
    cpu.fsr = cpu.fsr & !(FTT | CEXC) | texc << 5 | texc;
    match out {
        Out::Reg(F { fmt: S, bits }) => cpu.f[rd] = bits as u32,
        Out::Reg(F { fmt: D, bits }) => {
            cpu.f[rd] = (bits >> 32) as u32;
            cpu.f[rd + 1] = bits as u32;
        }
        Out::Fcc(fcc) => cpu.fsr = cpu.fsr & !(3 << 10) | fcc << 10,
    }
    Ok(())
}

fn fp_exception(cpu: &mut Cpu, ftt: u32) -> Trap {
    cpu.fsr = cpu.fsr & !FTT | ftt << 14;
    Trap::FpException
}

/// The trap for a double-precision load or store with an odd register.
pub fn invalid_fp_register(cpu: &mut Cpu) -> Trap {
    fp_exception(cpu, INVALID_FP_REGISTER)
}

/// LDFSR: the FSR after loading word. ver, ftt and qne (always 0) keep
/// their values, and the reserved and unused bits read as zero.
pub fn load_fsr(fsr: u32, word: u32) -> u32 {
    word & 0xcfc0_0fff | fsr & 0x000f_c000
}

/// Expectations from IEEE 754 and Appendix N.
#[cfg(test)]
mod tests {
    use super::*;

    const FADDD: u32 = 0x42;
    const FDIVD: u32 = 0x4e;
    const FDTOI: u32 = 0xd2;
    const FDTOS: u32 = 0xc6;
    const FCMPD: u32 = 0x52;
    const FCMPED: u32 = 0x56;

    /// Runs FPop opf on %f0 = a and %f2 = b into %f4, with FSR fsr.
    fn run(opf: u32, a: f64, b: f64, fsr: u32) -> (Result<(), Trap>, Cpu) {
        let mut cpu = Cpu::default();
        cpu.fsr = fsr;
        for (r, x) in [(0, a), (2, b)] {
            cpu.f[r] = (x.to_bits() >> 32) as u32;
            cpu.f[r + 1] = x.to_bits() as u32;
        }
        let op3 = if opf & 0x1f0 == 0x50 { 0x35 } else { 0x34 };
        let result = fpop(
            &mut cpu,
            2 << 30 | 4 << 25 | op3 << 19 | opf << 5 | 2, // rs1 = 0
        );
        (result, cpu)
    }

    fn d(cpu: &Cpu) -> f64 {
        f64::from_bits((cpu.f[4] as u64) << 32 | cpu.f[5] as u64)
    }

    fn cexc(cpu: &Cpu) -> u32 {
        cpu.fsr & CEXC
    }

    #[test]
    fn rounding_directions() {
        let tiny = 2f64.powi(-60);
        let rd = |mode: u32| mode << 30;
        let (_, cpu) = run(FADDD, 1.0, tiny, rd(0));
        assert_eq!((d(&cpu), cexc(&cpu)), (1.0, NX));
        assert_eq!(cpu.fsr >> 5 & 0x1f, NX, "aexc accrues");
        assert_eq!(d(&run(FADDD, 1.0, tiny, rd(2)).1), 1.0f64.next_up());
        assert_eq!(d(&run(FADDD, -1.0, -tiny, rd(1)).1), -1.0);
        assert_eq!(d(&run(FADDD, -1.0, -tiny, rd(3)).1), -(1.0f64.next_up()));
        assert_eq!(cexc(&run(FADDD, 1.0, 2.0, rd(2)).1), 0);
    }

    #[test]
    fn invalid_and_division_by_zero() {
        let (_, cpu) = run(FDIVD, 1.0, 0.0, 0);
        assert_eq!((d(&cpu), cexc(&cpu)), (f64::INFINITY, DZ));
        let (_, cpu) = run(FDIVD, 0.0, 0.0, 0);
        assert_eq!((d(&cpu).to_bits(), cexc(&cpu)), (0x7fff_ffff_ffff_ffff, NV));
    }

    #[test]
    fn nan_operands() {
        // N.4: of two quiet NaNs, the result is rs2.
        let q1 = f64::from_bits(0x7ff8_0000_0000_0001);
        let q2 = f64::from_bits(0x7ff8_0000_0000_0002);
        let (_, cpu) = run(FADDD, q1, q2, 0);
        assert_eq!((d(&cpu).to_bits(), cexc(&cpu)), (q2.to_bits(), 0));
        // A signaling NaN is made quiet and signals invalid.
        let s1 = f64::from_bits(0x7ff0_0000_0000_0001);
        let (_, cpu) = run(FADDD, s1, 1.0, 0);
        assert_eq!((d(&cpu).to_bits(), cexc(&cpu)), (0x7ff8_0000_0000_0001, NV));
    }

    #[test]
    fn compare() {
        let fcc = |cpu: &Cpu| cpu.fsr >> 10 & 3;
        assert_eq!(fcc(&run(FCMPD, 1.0, 2.0, 0).1), 1);
        assert_eq!(fcc(&run(FCMPD, 2.0, 1.0, 0).1), 2);
        assert_eq!(fcc(&run(FCMPD, 0.0, -0.0, 0).1), 0);
        let (_, cpu) = run(FCMPD, f64::NAN, 1.0, 0);
        assert_eq!((fcc(&cpu), cexc(&cpu)), (3, 0));
        let (_, cpu) = run(FCMPED, f64::NAN, 1.0, 0);
        assert_eq!((fcc(&cpu), cexc(&cpu)), (3, NV));
    }

    #[test]
    fn to_integer() {
        // Toward zero regardless of FSR.RD, and N.7 on overflow.
        let (_, cpu) = run(FDTOI, 0.0, -2.5, 2 << 30);
        assert_eq!((cpu.f[4], cexc(&cpu)), (-2i32 as u32, NX));
        let (_, cpu) = run(FDTOI, 0.0, 3e9, 0);
        assert_eq!((cpu.f[4], cexc(&cpu)), (0x7fff_ffff, NV));
        let (_, cpu) = run(FDTOI, 0.0, -f64::NAN, 0);
        assert_eq!((cpu.f[4], cexc(&cpu)), (0x8000_0000, NV));
    }

    #[test]
    fn narrowing_underflow() {
        let (_, cpu) = run(FDTOS, 0.0, 1e-40, 0);
        assert_eq!((f32::from_bits(cpu.f[4]), cexc(&cpu)), (1e-40f32, UF | NX));
        let (_, cpu) = run(FDTOS, 0.0, 1e300, 0);
        assert_eq!(
            (f32::from_bits(cpu.f[4]), cexc(&cpu)),
            (f32::INFINITY, OF | NX)
        );
    }

    #[test]
    fn enabled_exception_traps() {
        // N.3: the destination and aexc are unchanged, and cexc holds the
        // exception that trapped.
        let nvm = NV << 23;
        let (result, cpu) = run(FDIVD, 0.0, 0.0, nvm);
        assert_eq!(result, Err(Trap::FpException));
        assert_eq!(cpu.fsr >> 14 & 7, IEEE_754_EXCEPTION);
        assert_eq!((cexc(&cpu), cpu.fsr >> 5 & 0x1f), (NV, 0));
        assert_eq!(cpu.f[4], 0);
    }
}
