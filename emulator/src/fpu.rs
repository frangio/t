//! The floating-point unit: C.7 complete_fp_execution and the FPop
//! instructions of C.10, with the NaN, underflow and integer overflow rules
//! of Appendix N. Arithmetic and conversions between formats use SoftFloat,
//! which rounds in every direction of FSR.RD and detects tininess before
//! rounding, as N.5 requires; NaN operands follow N.4 here. Quad precision
//! is not implemented, as on most SPARC v8 hardware.

use softfloat_pure::softfloat::{self as sf, float32_t, float64_t};

use crate::cpu::{Cpu, Trap};

const TININESS: u8 = sf::softfloat_tininess_beforeRounding;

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

    fn is_subnormal(self) -> bool {
        let (exponent, fraction) = match self.fmt {
            S => (0x7f80_0000, 0x7f_ffff),
            D => (0x7ff0_0000_0000_0000, 0xf_ffff_ffff_ffff),
        };
        self.bits & exponent == 0 && self.bits & fraction != 0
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

/// The exceptions in SoftFloat's flags.
fn texc(flags: u8) -> u32 {
    [
        (sf::softfloat_flag_invalid, NV),
        (sf::softfloat_flag_overflow, OF),
        (sf::softfloat_flag_underflow, UF),
        (sf::softfloat_flag_infinite, DZ),
        (sf::softfloat_flag_inexact, NX),
    ]
    .into_iter()
    .filter(|&(flag, _)| flags & flag != 0)
    .fold(0, |texc, (_, exc)| texc | exc)
}

/// The result and exceptions of an operation without NaN operands, from
/// SoftFloat's result and flags; ufm is FSR.UFM.
fn finish(result: F, flags: u8, ufm: bool) -> (F, u32) {
    let mut texc = texc(flags);
    // N.5: with UFM set, a tiny result signals underflow even when exact,
    // which SoftFloat does not. An exact tiny result is subnormal.
    if ufm && result.is_subnormal() {
        texc |= UF;
    }
    // N.4: an invalid operation gives SPARC's default NaN.
    if result.is_nan() {
        return (default_nan(result.fmt), texc);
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
/// Root Instructions, rounding in SoftFloat's rounding mode rm; square root
/// passes its operand as both rs1 and rs2.
fn arith(op: Op, rs1: F, rs2: F, fmt: Fmt, rm: u8, ufm: bool) -> (F, u32) {
    if let Some(nan) = propagate_nan(rs1, rs2, fmt) {
        return nan;
    }
    let (bits, flags) = match fmt {
        S => {
            let (a, b) = (
                float32_t { v: rs1.bits as u32 },
                float32_t { v: rs2.bits as u32 },
            );
            let (r, flags) = match op {
                Op::Add => sf::f32_add(a, b, rm, TININESS),
                Op::Sub => sf::f32_sub(a, b, rm, TININESS),
                Op::Mul => sf::f32_mul(a, b, rm, TININESS),
                Op::Div => sf::f32_div(a, b, rm, TININESS),
                Op::Sqrt => sf::f32_sqrt(b, rm, TININESS),
            };
            (r.v as u64, flags)
        }
        D => {
            let (a, b) = (float64_t { v: rs1.bits }, float64_t { v: rs2.bits });
            let (r, flags) = match op {
                Op::Add => sf::f64_add(a, b, rm, TININESS),
                Op::Sub => sf::f64_sub(a, b, rm, TININESS),
                Op::Mul => sf::f64_mul(a, b, rm, TININESS),
                Op::Div => sf::f64_div(a, b, rm, TININESS),
                Op::Sqrt => sf::f64_sqrt(b, rm, TININESS),
            };
            (r.v, flags)
        }
    };
    finish(F { fmt, bits }, flags, ufm)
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
fn convert(rs2: F, fmt: Fmt, rm: u8, ufm: bool) -> (F, u32) {
    if let Some(nan) = propagate_nan(rs2, rs2, fmt) {
        return nan;
    }
    let (bits, flags) = match fmt {
        D => {
            let (r, flags) = sf::f32_to_f64(float32_t { v: rs2.bits as u32 });
            (r.v, flags)
        }
        S => {
            let (r, flags) = sf::f64_to_f32(float64_t { v: rs2.bits }, rm, TININESS);
            (r.v as u64, flags)
        }
    };
    finish(F { fmt, bits }, flags, ufm)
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
    // SoftFloat's rounding mode for FSR.RD, which orders the directions
    // toward +inf and toward -inf the other way.
    let rm = [
        sf::softfloat_round_near_even,
        sf::softfloat_round_minMag,
        sf::softfloat_round_max,
        sf::softfloat_round_min,
    ][(cpu.fsr >> 30) as usize];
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
            arith(Op::Sqrt, f, f, fmt, rm, ufm)
        }
        // C.10 Floating-Point Add and Subtract, Multiply and Divide
        // Instructions
        (0x34, 0x41 | 0x42 | 0x45 | 0x46 | 0x49 | 0x4a | 0x4d | 0x4e) => {
            let op = [Op::Add, Op::Sub, Op::Mul, Op::Div][(opf >> 2 & 3) as usize];
            arith(op, reg(fmt, rs1)?, reg(fmt, rs2)?, fmt, rm, ufm)
        }
        // FsMULd: the operands widen exactly, so only the product rounds.
        (0x34, 0x69) => {
            let (a, b) = (reg(S, rs1)?, reg(S, rs2)?);
            match propagate_nan(a, b, D) {
                Some(nan) => nan,
                None => arith(
                    Op::Mul,
                    convert(a, D, rm, ufm).0,
                    convert(b, D, rm, ufm).0,
                    D,
                    rm,
                    ufm,
                ),
            }
        }
        // C.10 Convert Integer to Floating-Point Instructions
        (0x34, 0xc4) => {
            let (r, flags) = sf::i32_to_f32(cpu.f[rs2 as usize] as i32, rm, TININESS);
            finish(
                F {
                    fmt: S,
                    bits: r.v as u64,
                },
                flags,
                ufm,
            )
        }
        (0x34, 0xc8) => {
            let r = sf::i32_to_f64(cpu.f[rs2 as usize] as i32);
            (F { fmt: D, bits: r.v }, 0)
        }
        // C.10 Convert Floating-Point to Integer Instructions
        (0x34, 0xd1 | 0xd2) => to_int(reg(if opf == 0xd1 { S } else { D }, rs2)?),
        // C.10 Convert Between Floating-Point Formats Instructions
        (0x34, 0xc9) => convert(reg(S, rs2)?, D, rm, ufm),
        (0x34, 0xc6) => convert(reg(D, rs2)?, S, rm, ufm),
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
    const FSUBD: u32 = 0x46;
    const FMULD: u32 = 0x4a;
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
        // Overflow toward zero gives the largest finite number, and signals.
        let (_, cpu) = run(FMULD, 1e300, 1e300, rd(1));
        assert_eq!((d(&cpu), cexc(&cpu)), (f64::MAX, OF | NX));
        // A quotient of subnormals is inexact and rounds in direction.
        let (_, cpu) = run(FDIVD, 5e-324, 1.5e-323, rd(2));
        assert_eq!((d(&cpu), cexc(&cpu)), ((1.0f64 / 3.0).next_up(), NX));
        // An exact difference of zero is -0 toward -inf.
        let (_, cpu) = run(FSUBD, 1.0, 1.0, rd(3));
        assert_eq!((d(&cpu).to_bits(), cexc(&cpu)), ((-0.0f64).to_bits(), 0));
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
        // N.5: an exact tiny result underflows only with UFM set, and traps.
        let (_, cpu) = run(FDTOS, 0.0, 2f64.powi(-140), 0);
        assert_eq!(cexc(&cpu), 0);
        let (result, cpu) = run(FDTOS, 0.0, 2f64.powi(-140), UF << 23);
        assert_eq!((result, cexc(&cpu)), (Err(Trap::FpException), UF));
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
