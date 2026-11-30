//! Signals and interval timers, as Linux provides them to a 32-bit SPARC
//! process that does not ask for SA_SIGINFO: the handler runs on a struct
//! signal_frame pushed below the interrupted %sp, and sigreturn(2) unwinds
//! it. The frame layout is the kernel's, and qemu's.

use crate::cpu::Trap;
use crate::memory::Fault;
use crate::syscall::{Errno, Host, errno::*};
use crate::{Machine, Stop};

pub const SIGINT: u32 = 2;
pub const SIGQUIT: u32 = 3;
const SIGILL: u32 = 4;
const SIGTRAP: u32 = 5;
const SIGEMT: u32 = 7;
const SIGFPE: u32 = 8;
const SIGKILL: u32 = 9;
const SIGBUS: u32 = 10;
const SIGSEGV: u32 = 11;
const SIGSTOP: u32 = 17;

/// A set of POSIX signals, returned by [`Host::signals`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SignalSet(u32);

impl SignalSet {
    pub const EMPTY: SignalSet = SignalSet(0);

    /// A set containing only signal `sig` (1..=32), or empty if out of range.
    pub const fn of(sig: u32) -> SignalSet {
        if sig >= 1 && sig <= 32 {
            SignalSet(1 << (sig - 1))
        } else {
            SignalSet::EMPTY
        }
    }

    pub fn insert(&mut self, sig: u32) {
        self.0 |= Self::of(sig).0;
    }

    pub const fn is_empty(self) -> bool {
        self.0 == 0
    }
}

/// A set of signals, as in sigset_t: bit n - 1 for signal n.
fn bit(sig: u32) -> u32 {
    1 << (sig - 1)
}

const fn set(signals: &[u32]) -> u32 {
    let (mut set, mut i) = (0, 0);
    while i < signals.len() {
        set |= 1 << (signals[i] - 1);
        i += 1;
    }
    set
}

const UNBLOCKABLE: u32 = set(&[SIGKILL, SIGSTOP]);
/// Signals whose default action is to do nothing: SIGURG, SIGCHLD and
/// SIGWINCH, and the job control ones, since a process here cannot stop.
const IGNORED_BY_DEFAULT: u32 = set(&[16, 17, 18, 19, 20, 21, 22, 28]);

const SIG_DFL: u32 = 0;
const SIG_IGN: u32 = 1;
const SA_RESTART: u32 = 2;
const SA_RESETHAND: u32 = 4;
const SA_NODEFER: u32 = 0x20;

/// struct sigaction, but for sa_restorer, which Linux/SPARC does not use.
#[derive(Clone, Copy, Default)]
struct Action {
    handler: u32,
    flags: u32,
    mask: u32,
}

impl Action {
    fn is_ignored(self, sig: u32) -> bool {
        self.handler == SIG_IGN || (self.handler == SIG_DFL && IGNORED_BY_DEFAULT & bit(sig) != 0)
    }
}

/// An interval timer, in microseconds of its clock.
#[derive(Clone, Copy, Default)]
struct Timer {
    interval: u64,
    deadline: Option<u64>,
}

#[derive(Default)]
pub(crate) struct Signals {
    actions: [Action; 32],
    pending: u32,
    blocked: u32,
    /// Set while a system call waits to be made again, so that a signal
    /// delivered meanwhile makes it fail with EINTR, without SA_RESTART.
    waiting: bool,
    /// ITIMER_REAL, ITIMER_VIRTUAL and ITIMER_PROF.
    timers: [Timer; 3],
    /// The time the virtual and profiling timers count.
    run_clock: RunClock,
}

impl Signals {
    pub(crate) fn set_waiting(&mut self, waiting: bool) {
        self.waiting = waiting;
    }

    #[cfg(test)]
    pub(crate) fn is_waiting(&self) -> bool {
        self.waiting
    }

    /// Whether a pending signal is not blocked.
    pub(crate) fn deliverable(&self) -> bool {
        self.pending & !self.blocked != 0
    }

    /// When ITIMER_REAL expires, in host clock time.
    pub(crate) fn alarm(&self) -> Option<u64> {
        self.timers[0].deadline
    }

    pub(crate) fn resume_clock(&mut self, now: u64) {
        self.run_clock.resume(now);
    }

    pub(crate) fn pause_clock(&mut self, now: u64) {
        self.run_clock.pause(now);
    }
}

/// The microseconds of host clock the program has run: while the machine
/// runs, but not between runs or while a system call waits.
#[derive(Default)]
struct RunClock {
    /// The time run up to the last pause.
    paused: u64,
    /// The host clock at the last resume, while running.
    resumed: Option<u64>,
}

impl RunClock {
    fn resume(&mut self, now: u64) {
        self.resumed = Some(now);
    }

    fn pause(&mut self, now: u64) {
        self.paused = self.time(now);
        self.resumed = None;
    }

    /// The time run when the host clock reads now.
    fn time(&self, now: u64) -> u64 {
        self.paused + self.resumed.map_or(0, |t| now.saturating_sub(t))
    }
}

// Offsets in struct signal_frame: a stack frame, struct pt_regs { psr, pc,
// npc, y, u_regs[16] }, si_mask, fpu_save, insns[2], extramask, extra_size
// and rwin_save. The struct siginfo_fpu that fpu_save points to follows.
const REGS: u32 = 96;
const MASK: u32 = 176;
const INSNS: u32 = 184;
const FPU: u32 = 208;
const FRAME_SIZE: u32 = FPU + 264;

/// The signal Linux sends for a trap.
fn signal_for(trap: Trap) -> u32 {
    match trap {
        Trap::InstructionAccessException | Trap::DataAccessException => SIGSEGV,
        Trap::MemAddressNotAligned => SIGBUS,
        // ta 1 is the breakpoint trap and ta 2 the divide-by-zero trap.
        Trap::Software(1) => SIGTRAP,
        Trap::FpException | Trap::DivisionByZero | Trap::Software(2) => SIGFPE,
        Trap::TagOverflow => SIGEMT,
        Trap::IllegalInstruction | Trap::PrivilegedInstruction | Trap::Software(_) => SIGILL,
    }
}

impl Machine {
    /// Makes sig pending, unless it would be ignored.
    pub(crate) fn raise(&mut self, sig: u32) {
        if !self.signals.actions[sig as usize - 1].is_ignored(sig) {
            self.signals.pending |= bit(sig);
        }
    }

    /// Takes the signals from outside and those of expired timers.
    pub(crate) fn poll_signals(&mut self, host: &mut dyn Host) {
        let mut from_host = host.signals().0;
        while from_host != 0 {
            self.raise(from_host.trailing_zeros() + 1);
            from_host &= from_host - 1;
        }
        let now = host.clock();
        let now = [now, self.signals.run_clock.time(now)];
        for (which, sig) in [(0, 14), (1, 26), (2, 27)] {
            let timer = &mut self.signals.timers[which];
            let now = now[which.min(1)];
            if timer.deadline.is_some_and(|d| d <= now) {
                timer.deadline = (timer.interval > 0).then(|| now + timer.interval);
                self.raise(sig);
            }
        }
    }

    /// Delivers the lowest pending signal that is not blocked, if any.
    pub(crate) fn deliver_pending(&mut self) -> Option<Stop> {
        let deliverable = self.signals.pending & !self.signals.blocked;
        if deliverable == 0 {
            return None;
        }
        let sig = deliverable.trailing_zeros() + 1;
        self.signals.pending &= !bit(sig);
        let action = self.signals.actions[sig as usize - 1];
        if action.is_ignored(sig) {
            None
        } else if action.handler == SIG_DFL {
            Some(Stop::Killed(sig))
        } else {
            self.enter_handler(sig).err().map(|_| Stop::Killed(SIGSEGV))
        }
    }

    /// Sends the signal for a trap, which only a handler can survive.
    pub(crate) fn fault(&mut self, trap: Trap) -> Option<Stop> {
        let pc = self.cpu.pc;
        let sig = signal_for(trap);
        let handler = self.signals.actions[sig as usize - 1].handler;
        if handler <= SIG_IGN
            || self.signals.blocked & bit(sig) != 0
            || self.enter_handler(sig).is_err()
        {
            return Some(Stop::Fault { trap, pc });
        }
        None
    }

    /// setup_frame: pushes a signal frame and enters sig's handler, in the
    /// interrupted register window.
    fn enter_handler(&mut self, sig: u32) -> Result<(), Trap> {
        let action = self.signals.actions[sig as usize - 1];
        let cpu = &mut self.cpu;
        if cpu.annul {
            cpu.annul = false;
            cpu.advance();
        }
        if std::mem::take(&mut self.signals.waiting) && action.flags & SA_RESTART == 0 {
            cpu.set(8, EINTR);
            cpu.c = true;
            cpu.advance();
        }
        cpu.flush_windows(&mut self.mem)?;

        let sf = (cpu.get(14).wrapping_sub(FRAME_SIZE)) & !15;
        let mem = &mut self.mem;
        let regs = |base: u32| -> [u32; 16] { std::array::from_fn(|r| cpu.get(base + r as u32)) };
        mem.write_words(sf, &regs(16))?; // the window's locals and ins
        mem.write_words(sf + REGS, &[cpu.psr(), cpu.pc, cpu.npc, cpu.y])?;
        mem.write_words(sf + REGS + 16, &regs(0))?; // the globals and outs
        mem.write_words(sf + MASK, &[self.signals.blocked, sf + FPU])?; // si_mask, fpu_save
        // mov 216, %g1 (sigreturn); ta 0x10
        mem.write_words(sf + INSNS, &[0x8210_2000 | 216, 0x91d0_2010])?;
        mem.write_words(sf + INSNS + 8, &[0; 3])?; // extramask, extra_size, rwin_save
        mem.write_words(sf + FPU, &cpu.f)?;
        mem.write_words(sf + FPU + 128, &[cpu.fsr, 0])?; // si_fpqdepth

        cpu.set(14, sf);
        cpu.set(8, sig);
        cpu.set(9, sf + REGS);
        cpu.set(10, sf + REGS);
        cpu.set(15, sf + INSNS - 8); // return to insns, as Linux arranges
        cpu.pc = action.handler;
        cpu.npc = action.handler.wrapping_add(4);
        if action.flags & SA_NODEFER == 0 {
            self.signals.blocked |= bit(sig);
        }
        self.signals.blocked |= action.mask & !UNBLOCKABLE;
        if action.flags & SA_RESETHAND != 0 {
            self.signals.actions[sig as usize - 1].handler = SIG_DFL;
        }
        Ok(())
    }

    /// sigreturn(2): restores the state saved in the signal frame at %sp.
    pub(crate) fn sigreturn(&mut self) -> Result<(), Trap> {
        let sf = self.cpu.get(14);
        if sf & 15 != 0 {
            return Err(Trap::DataAccessException);
        }
        let mem = &self.mem;
        let at = |offset: u32| sf.wrapping_add(offset);
        let [psr, pc, npc, y] = mem.read_words(at(REGS))?;
        let regs: [u32; 16] = mem.read_words(at(REGS + 16))?;
        let [mask, fpu_save] = mem.read_words(at(MASK))?;
        let rwin_save = mem.read_u32(at(INSNS + 16))?;
        if regs[14] & 7 != 0 || (pc | npc) & 3 != 0 || fpu_save & 3 != 0 || rwin_save != 0 {
            return Err(Trap::DataAccessException);
        }
        let saved_fpu = if fpu_save != 0 {
            let f: [u32; 32] = mem.read_words(fpu_save)?;
            let saved_fsr = mem.read_u32(fpu_save.wrapping_add(128))?;
            Some((f, saved_fsr))
        } else {
            None
        };

        let cpu = &mut self.cpu;
        cpu.set_icc_from_psr(psr);
        cpu.y = y;
        for (r, &value) in regs.iter().enumerate() {
            cpu.set(r as u32, value);
        }
        if let Some((f, saved_fsr)) = saved_fpu {
            cpu.f = f;
            cpu.set_fsr(saved_fsr);
        }
        (cpu.pc, cpu.npc) = (pc, npc);
        self.signals.blocked = mask & !UNBLOCKABLE;
        Ok(())
    }

    /// rt_sigaction(2), with a struct sigaction of { handler, flags,
    /// restorer, mask[2] }. Neither restorer, there or in the restorer
    /// argument, is used: handlers return through the frame's insns.
    pub(crate) fn sigaction(
        &mut self,
        sig: u32,
        act: u32,
        oact: u32,
        size: u32,
    ) -> Result<u32, Errno> {
        if size != 8 || !(1..=32).contains(&sig) || (act != 0 && UNBLOCKABLE & bit(sig) != 0) {
            return Err(EINVAL);
        }
        let old = self.signals.actions[sig as usize - 1];
        if act != 0 {
            let [handler, flags, _, mask] = self.mem.read_words(act)?;
            let new = Action {
                handler,
                flags,
                mask,
            };
            self.signals.actions[sig as usize - 1] = new;
            if new.is_ignored(sig) {
                self.signals.pending &= !bit(sig);
            }
        }
        if oact != 0 {
            self.mem
                .write_words(oact, &[old.handler, old.flags, 0, old.mask, 0])?;
        }
        Ok(0)
    }

    /// rt_sigprocmask(2): how is SIG_BLOCK 1, SIG_UNBLOCK 2 or SIG_SETMASK 4.
    pub(crate) fn sigprocmask(
        &mut self,
        how: u32,
        set: u32,
        oset: u32,
        size: u32,
    ) -> Result<u32, Errno> {
        if size != 8 {
            return Err(EINVAL);
        }
        let old = self.signals.blocked;
        if set != 0 {
            let set = self.mem.read_u32(set)? & !UNBLOCKABLE;
            self.signals.blocked = match how {
                1 => old | set,
                2 => old & !set,
                4 => set,
                _ => return Err(EINVAL),
            };
        }
        if oset != 0 {
            self.mem.write_words(oset, &[old, 0])?;
        }
        Ok(0)
    }

    /// The current time of timer which, and the timer.
    fn timer(&mut self, host: &mut dyn Host, which: u32) -> Result<(u64, &mut Timer), Errno> {
        let now = host.clock();
        let now = match which {
            0 => now,
            1 | 2 => self.signals.run_clock.time(now),
            _ => return Err(EINVAL),
        };
        Ok((now, &mut self.signals.timers[which as usize]))
    }

    /// getrusage(2) for RUSAGE_SELF 0, RUSAGE_THREAD 1 or RUSAGE_CHILDREN -1:
    /// the user time is the time the program has run, as the virtual timer
    /// counts it, or 0 for the children it has none of; the rest of the
    /// struct rusage is 0.
    pub(crate) fn getrusage(
        &mut self,
        host: &mut dyn Host,
        who: u32,
        addr: u32,
    ) -> Result<u32, Errno> {
        let user = match who {
            0 | 1 => self.signals.run_clock.time(host.clock()),
            u32::MAX => 0,
            _ => return Err(EINVAL),
        };
        let mut rusage = [0u32; 18];
        rusage[0] = (user / 1_000_000) as u32;
        rusage[1] = (user % 1_000_000) as u32;
        self.mem.write_words(addr, &rusage)?;
        Ok(0)
    }

    /// getitimer(2), into a struct itimerval of { interval, value }, each a
    /// struct timeval of { seconds, microseconds }.
    pub(crate) fn getitimer(
        &mut self,
        host: &mut dyn Host,
        which: u32,
        addr: u32,
    ) -> Result<u32, Errno> {
        let (now, timer) = self.timer(host, which)?;
        let value = timer.deadline.map_or(0, |d| d.saturating_sub(now));
        let interval = timer.interval;
        let itimerval = [
            interval / 1_000_000,
            interval % 1_000_000,
            value / 1_000_000,
            value % 1_000_000,
        ];
        self.mem.write_words(addr, &itimerval.map(|x| x as u32))?;
        Ok(0)
    }

    /// setitimer(2): a value of 0 stops the timer, as does a null new, which
    /// Linux takes as all zero.
    pub(crate) fn setitimer(
        &mut self,
        host: &mut dyn Host,
        which: u32,
        new: u32,
        old: u32,
    ) -> Result<u32, Errno> {
        let [interval_s, interval_us, value_s, value_us] = match new {
            0 => [0; 4],
            _ => self.mem.read_words(new)?,
        };
        if interval_us >= 1_000_000 || value_us >= 1_000_000 {
            return Err(EINVAL);
        }
        let us = [
            interval_s as u64 * 1_000_000 + interval_us as u64,
            value_s as u64 * 1_000_000 + value_us as u64,
        ];
        if old != 0 {
            self.getitimer(host, which, old)?;
        }
        let (now, timer) = self.timer(host, which)?;
        *timer = Timer {
            interval: us[0],
            deadline: (us[1] > 0).then(|| now + us[1]),
        };
        Ok(0)
    }
}

impl From<Fault> for Errno {
    fn from(_: Fault) -> Errno {
        EFAULT
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Machine;

    /// A machine whose stack is at 0x10000 to 0x20000, with SIGSEGV's
    /// handler at 0x4000 set through rt_sigaction.
    fn machine() -> Machine {
        let mut m = Machine::new_for_test();
        m.mem.set_stack(0x1_0000..0x2_0000);
        let act = 0x1_f000;
        for (i, value) in [0x4000, SA_RESTART, 0xdead, 1 << (SIGINT - 1), 0]
            .into_iter()
            .enumerate()
        {
            m.mem.write_u32(act + 4 * i as u32, value).unwrap();
        }
        assert_eq!(m.sigaction(SIGSEGV, act, 0, 8), Ok(0));
        m
    }

    #[test]
    fn fault_enters_handler_and_sigreturn_resumes() {
        let mut m = machine();
        // One call deeper than the starting window, whose caller's is invalid.
        m.cpu.set(14, 0x1_9000);
        m.cpu.save(&mut m.mem).unwrap();
        (m.cpu.pc, m.cpu.npc) = (0x2000, 0x2004);
        m.cpu.set(14, 0x1_8008); // %sp, 8- but not 16-byte aligned
        m.cpu.set(8, 0x1234);
        m.cpu.set(16, 0x5678); // %l0
        (m.cpu.z, m.cpu.c) = (false, true);
        assert_eq!(m.fault(Trap::DataAccessException), None);

        // struct signal_frame of 472 bytes, 16-byte aligned below %sp.
        let sf = (0x1_8008 - 472) & !15;
        assert_eq!((m.cpu.pc, m.cpu.npc), (0x4000, 0x4004));
        assert_eq!(
            [8, 9, 10, 14].map(|r| m.cpu.get(r)),
            [SIGSEGV, sf + 96, sf + 96, sf]
        );
        let word = |offset| m.mem.read_u32(sf + offset).unwrap();
        assert_eq!(word(0), 0x5678, "the window's %l0");
        assert_eq!(
            [word(100), word(104)],
            [0x2000, 0x2004],
            "pt_regs pc and npc"
        );
        assert_eq!(word(96 + 16 + 4 * 8), 0x1234, "pt_regs %o0");
        assert_eq!(word(96) >> 20 & 15, 1, "pt_regs psr.icc");
        assert_eq!(word(176), 0, "si_mask");
        // The handler runs with its signal and sa_mask blocked.
        assert_eq!(m.signals.blocked, bit(SIGSEGV) | bit(SIGINT));

        m.cpu.set(8, 0);
        m.cpu.c = false;
        m.cpu.set(14, sf);
        assert_eq!(m.sigreturn(), Ok(()));
        assert_eq!((m.cpu.pc, m.cpu.npc), (0x2000, 0x2004));
        assert_eq!(
            (m.cpu.get(8), m.cpu.get(14), m.cpu.c),
            (0x1234, 0x1_8008, true)
        );
        assert_eq!(m.signals.blocked, 0);
    }

    /// Unaligned pointers that cross into the next page, which Memory's
    /// word accesses cannot make.
    #[test]
    fn unaligned_pointers_across_a_page() {
        let mut m = machine();
        m.mem.write_u32(0x1_8ffc, 0).unwrap(); // map the page at 0x18000
        m.signals.blocked = 0x1234_5678;
        assert_eq!(m.sigprocmask(1, 0, 0x1_8ffe, 8), Ok(0));
        let mut oset = [0; 8];
        m.mem.read_bytes(0x1_8ffe, &mut oset).unwrap();
        assert_eq!(oset, [0x12, 0x34, 0x56, 0x78, 0, 0, 0, 0]);
        // A frame whose saved pc is at 0x18ffe.
        m.cpu.set(14, 0x1_8ffe - 100);
        assert_eq!(m.sigreturn(), Err(Trap::DataAccessException));
    }

    /// A host whose clock moves only when told: a microsecond for each
    /// write, while the program runs, and a millisecond for each read, which
    /// waits for input.
    struct ScriptedClock(u64);

    impl Host for ScriptedClock {
        fn read(&mut self, _: u32, _: &mut [u8]) -> Result<Option<usize>, Errno> {
            self.0 += 1000;
            Ok(Some(0))
        }
        fn write(&mut self, _: u32, _: &[u8]) -> Result<usize, Errno> {
            self.0 += 1;
            Ok(0)
        }
        fn clock(&mut self) -> u64 {
            self.0
        }
        fn signals(&mut self) -> SignalSet {
            SignalSet::EMPTY
        }
        fn open(&mut self, _: &[u8], _: crate::OpenFlags, _: u32) -> Result<u32, Errno> {
            unimplemented!()
        }
        fn close(&mut self, _: u32) -> Result<(), Errno> {
            unimplemented!()
        }
        fn link(&mut self, _: &[u8], _: &[u8]) -> Result<(), Errno> {
            unimplemented!()
        }
        fn unlink(&mut self, _: &[u8]) -> Result<(), Errno> {
            unimplemented!()
        }
        fn chdir(&mut self, _: &[u8]) -> Result<(), Errno> {
            unimplemented!()
        }
        fn getcwd(&mut self) -> Result<Vec<u8>, Errno> {
            unimplemented!()
        }
        fn stat(&mut self, _: &[u8]) -> Result<crate::Stat, Errno> {
            unimplemented!()
        }
        fn fsync(&mut self, _: u32) -> Result<(), Errno> {
            unimplemented!()
        }
        fn readable(&mut self, _: u32) -> Result<u32, Errno> {
            unimplemented!()
        }
    }

    /// Runs 100 iterations of a loop that writes and then reads, in slices
    /// of the given budgets with 10 ms between them, and gives the time
    /// ITIMER_REAL and ITIMER_VIRTUAL have counted.
    fn timed_loop(slices: &[u64]) -> [u64; 2] {
        let mut m = Machine::new_for_test();
        m.mem.map(0x1000, 0x2000);
        // 0x1000: mov 4, %g1; ta 0x10; mov 3, %g1; ta 0x10; ba 0x1000; nop
        let program = [
            0x8210_2004,
            0x91d0_2010,
            0x8210_2003,
            0x91d0_2010,
            0x10bf_fffc,
            0x0100_0000,
        ];
        m.mem.write_words(0x1000, &program).unwrap();
        (m.cpu.pc, m.cpu.npc) = (0x1000, 0x1004);
        let mut host = ScriptedClock(5);
        let itimerval = 0x1800;
        m.mem.write_words(itimerval, &[0, 0, 1000, 0]).unwrap();
        for which in [0, 1] {
            assert_eq!(m.setitimer(&mut host, which, itimerval, 0), Ok(0));
        }
        assert_eq!(slices.iter().sum::<u64>(), 600);
        for &budget in slices {
            host.0 += 10_000;
            assert_eq!(m.run(&mut host, budget, None), Stop::BudgetUsed);
        }
        host.0 += 10_000;
        [0, 1].map(|which| {
            assert_eq!(m.getitimer(&mut host, which, itimerval), Ok(0));
            let [_, _, s, us] = m.mem.read_words(itimerval).unwrap();
            1_000_000_000 - (s as u64 * 1_000_000 + us as u64)
        })
    }

    /// Virtual time counts the writes however the run is sliced, and not the
    /// reads' waiting or the time between slices; real time counts it all.
    #[test]
    fn virtual_time_is_independent_of_slices() {
        let real = |slices: u64| 100 + 100 * 1000 + (slices + 1) * 10_000;
        assert_eq!(timed_loop(&[600]), [real(1), 100]);
        // Slices that end after a write and before its read, and mid-loop.
        assert_eq!(timed_loop(&[2, 7, 53, 1, 200, 337]), [real(6), 100]);
        assert_eq!(timed_loop(&[60; 10]), [real(10), 100]);
    }

    #[test]
    fn fault_without_handler_stops() {
        let mut m = machine();
        (m.cpu.pc, m.cpu.npc) = (0x2468, 0x246c);
        assert_eq!(
            m.fault(Trap::DivisionByZero),
            Some(Stop::Fault {
                trap: Trap::DivisionByZero,
                pc: 0x2468
            })
        );
    }

    #[test]
    fn deliver_pending_is_noop_when_nothing_is_unblocked() {
        let mut m = machine();
        // Nothing pending.
        assert_eq!(m.deliver_pending(), None);
        // Pending, but blocked.
        m.signals.blocked = bit(SIGINT);
        m.raise(SIGINT);
        assert_eq!(m.deliver_pending(), None);
        assert_eq!(m.signals.pending, bit(SIGINT));
        // Unblocking makes it deliverable.
        m.signals.blocked = 0;
        assert_eq!(m.deliver_pending(), Some(Stop::Killed(SIGINT)));
        assert_eq!(m.signals.pending, 0);
    }
}
