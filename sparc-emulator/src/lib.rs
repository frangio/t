//! A SPARC v8 user-mode emulator for the 32-bit Linux binaries that T is
//! built as. It plays both the processor and the kernel: window overflow,
//! underflow and flush traps and system calls are handled here, and the
//! outside world is reached through a [`Host`].

mod cpu;
mod elf;
mod exec;
mod fpu;
mod memory;
mod signal;
mod syscall;

pub use cpu::Trap;
pub use signal::{SIGINT, SIGQUIT, SignalSet};
pub use syscall::{Errno, Host, OpenFlags, Stat, errno};

pub struct Machine {
    cpu: cpu::Cpu,
    mem: memory::Memory,
    signals: signal::Signals,
}

/// Why [`Machine::run`] returned.
#[derive(Debug, PartialEq, Eq)]
pub enum Stop {
    Exited(u8),
    /// The program reads from a file that has no input yet. Running again
    /// retries the read.
    NeedInput,
    BudgetUsed,
    /// A trap whose signal has no handler, which ends the program, and the
    /// address of the instruction that trapped.
    Fault {
        trap: Trap,
        pc: u32,
    },
    /// A signal whose default action is to end the program.
    Killed(u32),
}

impl Machine {
    /// Loads a static ELF executable and sets up its stack as Linux does.
    pub fn new(image: &[u8], argv: &[&[u8]], envp: &[&[u8]]) -> Result<Machine, String> {
        let mut mem = memory::Memory::default();
        let elf::Loaded { entry, sp } = elf::load(&mut mem, image, argv, envp)?;
        let mut cpu = cpu::Cpu::default();
        cpu.pc = entry;
        cpu.npc = entry + 4;
        cpu.set(14, sp);
        Ok(Machine {
            cpu,
            mem,
            signals: Default::default(),
        })
    }

    /// Executes up to `budget` instructions. With `trace`, each executed
    /// instruction first gets the processor state in qemu's `-d cpu` format.
    pub fn run(
        &mut self,
        host: &mut dyn Host,
        budget: u64,
        trace: Option<&mut dyn std::io::Write>,
    ) -> Stop {
        // The time between runs is not run time.
        self.signals.resume_clock(host.clock());
        let stop = self.run_slice(host, budget, trace);
        self.signals.pause_clock(host.clock());
        stop
    }

    fn run_slice(
        &mut self,
        host: &mut dyn Host,
        budget: u64,
        mut trace: Option<&mut dyn std::io::Write>,
    ) -> Stop {
        for i in 0..budget {
            if i % 0x10000 == 0 {
                self.poll_signals(host);
            }
            if let Some(stop) = self.deliver_pending() {
                return stop;
            }
            if let Some(out) = trace.as_mut()
                && !self.cpu.annul
            {
                write!(out, "{}", self.cpu).unwrap();
            }
            let Err(trap) = self.cpu.step(&mut self.mem) else {
                continue;
            };
            let stop = match trap {
                Trap::Software(0x10) => self.syscall(host),
                trap => self.fault(trap),
            };
            if let Some(stop) = stop {
                return stop;
            }
        }
        Stop::BudgetUsed
    }

    /// The processor state, in the format of qemu's `-d cpu` log, for
    /// reporting a [`Stop::Fault`].
    pub fn registers(&self) -> impl std::fmt::Display + '_ {
        &self.cpu
    }

    #[cfg(test)]
    fn new_for_test() -> Machine {
        Machine {
            cpu: cpu::Cpu::default(),
            mem: memory::Memory::default(),
            signals: Default::default(),
        }
    }
}
