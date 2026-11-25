//! Linux/SPARC system calls, made with `ta 0x10`: the number in %g1, the
//! arguments in %o0 to %o5, and the result in %o0, or the error number with
//! the carry flag set. They are the ones in runtime/linux.h.

use crate::memory::{Fault, PAGE_SIZE};
use crate::{Machine, Stop};

pub type Errno = u32;

/// Linux/SPARC error numbers.
pub mod errno {
    use super::Errno;
    pub const EPERM: Errno = 1;
    pub const ENOENT: Errno = 2;
    pub const EINTR: Errno = 4;
    pub const EIO: Errno = 5;
    pub const EBADF: Errno = 9;
    pub const EAGAIN: Errno = 11;
    pub const EACCES: Errno = 13;
    pub const EFAULT: Errno = 14;
    pub const EEXIST: Errno = 17;
    pub const ENOTDIR: Errno = 20;
    pub const EISDIR: Errno = 21;
    pub const EINVAL: Errno = 22;
    pub const ENOTTY: Errno = 25;
    pub const ENOSPC: Errno = 28;
    pub const ESPIPE: Errno = 29;
    pub const ERANGE: Errno = 34;
    pub const ENAMETOOLONG: Errno = 63;
    pub const ENOTEMPTY: Errno = 66;
    pub const ENOSYS: Errno = 90;
}
use errno::*;

/// Linux/SPARC's FIONREAD, _IOR('f', 127, int).
const FIONREAD: u32 = 0x4004_667f;

/// The fields of Linux/SPARC's struct stat, which is also SunOS's.
#[derive(Clone, Copy, Debug, Default)]
pub struct Stat {
    pub dev: u32,
    pub ino: u32,
    pub mode: u32,
    pub nlink: u32,
    pub uid: u32,
    pub gid: u32,
    pub rdev: u32,
    pub size: u32,
    pub atime: u32,
    pub mtime: u32,
    pub ctime: u32,
    pub blksize: u32,
    pub blocks: u32,
}

/// The files and processes that system calls reach. Paths are as the
/// program passed them, and file descriptors are the program's.
pub trait Host {
    /// Returning EAGAIN means there is no input yet: the machine stops with
    /// [`Stop::NeedInput`] and makes the read again when run again.
    fn read(&mut self, fd: u32, buf: &mut [u8]) -> Result<usize, Errno>;
    fn write(&mut self, fd: u32, data: &[u8]) -> Result<usize, Errno>;
    /// Takes Linux/SPARC open flags: O_APPEND 0x8, O_CREAT 0x200, O_TRUNC
    /// 0x400 and O_EXCL 0x800, besides the access mode.
    fn open(&mut self, path: &[u8], flags: u32, mode: u32) -> Result<u32, Errno>;
    fn close(&mut self, fd: u32) -> Result<(), Errno>;
    fn lseek(&mut self, fd: u32, offset: i32, whence: u32) -> Result<u32, Errno>;
    fn link(&mut self, from: &[u8], to: &[u8]) -> Result<(), Errno>;
    fn unlink(&mut self, path: &[u8]) -> Result<(), Errno>;
    fn chdir(&mut self, path: &[u8]) -> Result<(), Errno>;
    fn getcwd(&mut self) -> Result<Vec<u8>, Errno>;
    fn stat(&mut self, path: &[u8]) -> Result<Stat, Errno>;
    fn fsync(&mut self, fd: u32) -> Result<(), Errno>;
    /// The number of bytes a read of fd would return now, for ioctl FIONREAD.
    fn readable(&mut self, fd: u32) -> Result<u32, Errno>;
    fn getpid(&mut self) -> u32;
    /// Microseconds since some fixed time, for the interval timers.
    fn clock(&mut self) -> u64;
    /// The signals sent to the program from outside since the last call,
    /// such as SIGINT for Ctrl-C, as a set with bit n - 1 for signal n.
    fn signals(&mut self) -> u32;
}

impl Machine {
    /// Makes the system call the processor trapped for, and returns past
    /// the trap. Returns why the machine must stop, if it must.
    pub(crate) fn syscall(&mut self, host: &mut dyn Host) -> Option<Stop> {
        let [a, b, c, d] = [8, 9, 10, 11].map(|r| self.cpu.get(r));
        self.signals.waiting = false;
        let path = |addr| self.mem.read_cstr(addr).map_err(Errno::from);
        let result = match self.cpu.get(1) {
            1 | 188 => return Some(Stop::Exited(a as u8)), // exit, exit_group
            3 => {
                let mut buf = vec![0; c.min(1 << 16) as usize];
                self.run_time(host);
                let result = host.read(a, &mut buf);
                // Time spent waiting is not run time.
                self.signals.clock_mark = host.clock();
                match result {
                    // Make the call again when there is input, or after a
                    // signal's handler if it has SA_RESTART.
                    Err(EAGAIN) => {
                        self.signals.waiting = true;
                        return Some(Stop::NeedInput);
                    }
                    Err(EINTR) => {
                        self.signals.waiting = true;
                        self.poll_signals(host);
                        return None;
                    }
                    result => result.and_then(|n| {
                        self.mem.write_bytes(b, &buf[..n])?;
                        Ok(n as u32)
                    }),
                }
            }
            4 => {
                let mut buf = vec![0; c as usize];
                self.mem
                    .read_bytes(b, &mut buf)
                    .map_err(Errno::from)
                    .and_then(|()| host.write(a, &buf).map(|n| n as u32))
            }
            5 => path(a).and_then(|p| host.open(&p, b, c)),
            6 => host.close(a).map(|()| 0),
            9 => path(a)
                .and_then(|from| host.link(&from, &path(b)?))
                .map(|()| 0),
            10 => path(a).and_then(|p| host.unlink(&p)).map(|()| 0),
            12 => path(a).and_then(|p| host.chdir(&p)).map(|()| 0),
            17 => Ok(self.set_brk(a)),
            19 => host.lseek(a, b as i32, c),
            20 => Ok(host.getpid()),
            37 => {
                if b > 32 {
                    Err(EINVAL)
                } else if a != host.getpid() {
                    Err(EPERM)
                } else {
                    if b != 0 {
                        self.raise(b);
                    }
                    Ok(0)
                }
            }
            38 => path(a)
                .and_then(|p| host.stat(&p))
                .and_then(|st| Ok(self.write_stat(b, &st).map(|()| 0)?)),
            // ioctl: T only asks FIONREAD, for char-ready?.
            54 if b == FIONREAD => host
                .readable(a)
                .and_then(|n| Ok(self.mem.write_words(c, &[n]).map(|()| 0)?)),
            54 => Err(ENOTTY),
            74 => Ok(0), // mprotect: memory is not protected
            83 => self.setitimer(host, a, b, c),
            86 => self.getitimer(host, a, b),
            95 => host.fsync(a).map(|()| 0),
            102 => self.sigaction(a, b, c, self.cpu.get(12)),
            103 => self.sigprocmask(a, b, c, d),
            119 => host.getcwd().and_then(|cwd| {
                if cwd.len() as u32 >= b {
                    return Err(ERANGE);
                }
                self.mem.write_bytes(a, &cwd)?;
                self.mem.write_u8(a + cwd.len() as u32, 0)?;
                Ok(cwd.len() as u32 + 1)
            }),
            216 => {
                return match self.sigreturn() {
                    Ok(()) => None,
                    Err(trap) => self.fault(trap),
                };
            }
            _ => Err(ENOSYS),
        };
        let (value, failed) = match result {
            Ok(value) => (value, false),
            Err(errno) => (errno, true),
        };
        self.cpu.set(8, value);
        self.cpu.c = failed;
        self.cpu.pc = self.cpu.npc;
        self.cpu.npc = self.cpu.npc.wrapping_add(4);
        None
    }

    /// brk(2): moves the end of the heap to end, unless that is below its
    /// start or reaches the stack, and returns the end.
    fn set_brk(&mut self, end: u32) -> u32 {
        let heap = &mut self.mem.heap;
        if end >= heap.start && end <= self.mem.stack.start {
            let old_end = std::mem::replace(&mut heap.end, end);
            // Freed pages read as zeros when the heap grows again.
            self.mem.unmap(end, old_end.next_multiple_of(PAGE_SIZE));
        }
        self.mem.heap.end
    }

    /// Writes st at addr, which need not be aligned.
    fn write_stat(&mut self, addr: u32, st: &Stat) -> Result<(), Fault> {
        let mut buf = [0; 64];
        for (offset, value) in [
            (0, st.dev),
            (8, st.mode),
            (10, st.nlink),
            (12, st.uid),
            (14, st.gid),
            (16, st.rdev),
        ] {
            buf[offset..][..2].copy_from_slice(&(value as u16).to_be_bytes());
        }
        for (offset, value) in [
            (4, st.ino),
            (20, st.size),
            (24, st.atime),
            (32, st.mtime),
            (40, st.ctime),
            (48, st.blksize),
            (52, st.blocks),
        ] {
            buf[offset..][..4].copy_from_slice(&value.to_be_bytes());
        }
        self.mem.write_bytes(addr, &buf)
    }
}
