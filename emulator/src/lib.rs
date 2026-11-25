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

pub use cpu::{Cpu, Trap};
pub use memory::Memory;
pub use syscall::{Errno, Host, Stat, errno};

pub use signal::SIGINT;

pub struct Machine {
    pub cpu: Cpu,
    pub mem: Memory,
    /// The initial and current ends of the heap, as brk(2) sees them.
    brk_start: u32,
    brk: u32,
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
    /// A trap whose signal has no handler, which ends the program.
    Fault(Trap),
    /// A signal whose default action is to end the program.
    Killed(u32),
}

impl Machine {
    /// Loads a static ELF executable and sets up its stack as Linux does.
    pub fn new(image: &[u8], argv: &[&[u8]], envp: &[&[u8]]) -> Result<Machine, String> {
        let mut mem = Memory::default();
        let elf::Loaded { entry, sp, brk } = elf::load(&mut mem, image, argv, envp)?;
        let mut cpu = Cpu::default();
        cpu.pc = entry;
        cpu.npc = entry + 4;
        cpu.set(14, sp);
        Ok(Machine {
            cpu,
            mem,
            brk_start: brk,
            brk,
            signals: Default::default(),
        })
    }

    /// Executes up to `budget` instructions. With `trace`, each executed
    /// instruction first gets the processor state in qemu's `-d cpu` format.
    pub fn run(
        &mut self,
        host: &mut dyn Host,
        budget: u64,
        mut trace: Option<&mut dyn std::io::Write>,
    ) -> Stop {
        // The time between runs is not run time.
        self.signals.clock_mark = host.clock();
        for i in 0..budget {
            if i % 0x10000 == 0 {
                self.poll_signals(host);
            }
            if self.signals.pending & !self.signals.blocked != 0
                && let Some(stop) = self.deliver_pending()
            {
                return stop;
            }
            if let Some(out) = trace.as_mut()
                && !self.cpu.annul
            {
                write!(out, "{}", self.cpu).unwrap();
            }
            let Err(trap) = self.step() else { continue };
            let stop = match trap {
                Trap::Software(0x10) => self.syscall(host),
                Trap::Software(3) => match self.cpu.flush_windows(&mut self.mem) {
                    Ok(()) => {
                        self.cpu.pc = self.cpu.npc;
                        self.cpu.npc = self.cpu.npc.wrapping_add(4);
                        None
                    }
                    Err(trap) => self.fault(trap),
                },
                trap => self.fault(trap),
            };
            if let Some(stop) = stop {
                return stop;
            }
        }
        Stop::BudgetUsed
    }

    #[cfg(test)]
    fn new_for_test() -> Machine {
        Machine {
            cpu: Cpu::default(),
            mem: Memory::default(),
            brk_start: 0,
            brk: 0,
            signals: Default::default(),
        }
    }

    /// C.5: executes the instruction at PC, or annuls it. A trap leaves PC
    /// and nPC at the trapping instruction.
    fn step(&mut self) -> Result<(), Trap> {
        let (pc, npc) = (self.cpu.pc, self.cpu.npc);
        self.cpu.pc = npc;
        self.cpu.npc = npc.wrapping_add(4);
        if self.cpu.annul {
            self.cpu.annul = false;
            return Ok(());
        }
        self.mem
            .read_u32(pc)
            .map_err(|_| Trap::InstructionAccessException)
            .and_then(|instruction| self.execute(instruction, pc))
            .inspect_err(|_| {
                self.cpu.pc = pc;
                self.cpu.npc = npc;
            })
    }
}
