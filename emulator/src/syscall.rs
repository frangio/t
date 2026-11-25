//! Linux/SPARC system calls, made with `ta 0x10`: the number in %g1, the
//! arguments in %o0 to %o5, and the result in %o0, or the error number with
//! the carry flag set. They are the ones in runtime/linux.h.

use crate::memory::Fault;
use crate::signal::SignalSet;
use crate::{Machine, Stop};

pub type Errno = u32;

/// Linux/SPARC error numbers.
pub mod errno {
    use super::Errno;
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
    pub const ERANGE: Errno = 34;
    pub const ENAMETOOLONG: Errno = 63;
    pub const ENOTEMPTY: Errno = 66;
    pub const ENOSYS: Errno = 90;
}
use errno::*;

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

/// How [`Host::open`] opens a file, decoded from Linux/SPARC's open flags.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct OpenFlags {
    /// Whether the file descriptor may be read, and written.
    pub read: bool,
    pub write: bool,
    /// Writes go to the end of the file. Only with write.
    pub append: bool,
    /// A missing file is created.
    pub create: bool,
    /// An existing file is an error, EEXIST. Only with create.
    pub exclusive: bool,
    /// An existing file is emptied. Only with write.
    pub truncate: bool,
}

impl OpenFlags {
    /// Decodes the access mode, O_RDONLY 0, O_WRONLY 1 or O_RDWR 2, and
    /// O_APPEND 0x8, O_CREAT 0x200, O_TRUNC 0x400 and O_EXCL 0x800.
    fn decode(flags: u32) -> Result<OpenFlags, Errno> {
        let (read, write) = match flags & 3 {
            0 => (true, false),
            1 => (false, true),
            2 => (true, true),
            _ => return Err(EINVAL),
        };
        let create = flags & 0x200 != 0;
        Ok(OpenFlags {
            read,
            write,
            append: write && flags & 0x8 != 0,
            create,
            exclusive: create && flags & 0x800 != 0,
            truncate: write && flags & 0x400 != 0,
        })
    }
}

/// The files and processes that system calls reach. Paths are as the
/// program passed them, and file descriptors are the program's.
pub trait Host {
    /// Returns the number of bytes read, or None if fd has no input yet:
    /// then the machine stops with [`Stop::NeedInput`] and makes the read
    /// again when run again. EINTR makes the read again too, unless a
    /// signal's handler without SA_RESTART runs first; other errors,
    /// including EAGAIN, are the program's.
    fn read(&mut self, fd: u32, buf: &mut [u8]) -> Result<Option<usize>, Errno>;
    fn write(&mut self, fd: u32, data: &[u8]) -> Result<usize, Errno>;
    fn open(&mut self, path: &[u8], flags: OpenFlags, mode: u32) -> Result<u32, Errno>;
    fn close(&mut self, fd: u32) -> Result<(), Errno>;
    fn link(&mut self, from: &[u8], to: &[u8]) -> Result<(), Errno>;
    fn unlink(&mut self, path: &[u8]) -> Result<(), Errno>;
    fn chdir(&mut self, path: &[u8]) -> Result<(), Errno>;
    fn getcwd(&mut self) -> Result<Vec<u8>, Errno>;
    fn stat(&mut self, path: &[u8]) -> Result<Stat, Errno>;
    fn fsync(&mut self, fd: u32) -> Result<(), Errno>;
    /// The number of bytes a read of fd would return now, for poll.
    fn readable(&mut self, fd: u32) -> Result<u32, Errno>;
    /// Microseconds since some fixed time, for the interval timers.
    fn clock(&mut self) -> u64;
    /// The signals sent to the program from outside since the last call,
    /// such as [`crate::SIGINT`] for Ctrl-C.
    fn signals(&mut self) -> SignalSet;
}

impl Machine {
    /// Makes the system call the processor trapped for, and returns past
    /// the trap. Returns why the machine must stop, if it must.
    pub(crate) fn syscall(&mut self, host: &mut dyn Host) -> Option<Stop> {
        let [a, b, c, d] = [8, 9, 10, 11].map(|r| self.cpu.get(r));
        self.signals.set_waiting(false);
        let path = |addr| self.mem.read_cstr(addr).map_err(Errno::from);
        let result = match self.cpu.get(1) {
            1 | 188 => return Some(Stop::Exited(a as u8)), // exit, exit_group
            3 => {
                let mut buf = vec![0; c.min(1 << 16) as usize];
                // Time spent waiting is not run time.
                self.signals.pause_clock(host.clock());
                let result = host.read(a, &mut buf);
                self.signals.resume_clock(host.clock());
                match result {
                    // Make the call again when there is input, or after a
                    // signal's handler if it has SA_RESTART.
                    Ok(None) => {
                        self.signals.set_waiting(true);
                        return Some(Stop::NeedInput);
                    }
                    Err(EINTR) => {
                        self.signals.set_waiting(true);
                        self.poll_signals(host);
                        return None;
                    }
                    Ok(Some(n)) => self
                        .mem
                        .write_bytes(b, &buf[..n])
                        .map(|()| n as u32)
                        .map_err(Errno::from),
                    Err(errno) => Err(errno),
                }
            }
            4 => self.sys_write(host, a, b, c),
            5 => path(a).and_then(|p| host.open(&p, OpenFlags::decode(b)?, c)),
            6 => host.close(a).map(|()| 0),
            9 => path(a)
                .and_then(|from| host.link(&from, &path(b)?))
                .map(|()| 0),
            10 => path(a).and_then(|p| host.unlink(&p)).map(|()| 0),
            12 => path(a).and_then(|p| host.chdir(&p)).map(|()| 0),
            17 => Ok(self.mem.set_brk(a)),
            20 => Ok(1), // getpid: the program is the only process
            38 => path(a)
                .and_then(|p| host.stat(&p))
                .and_then(|st| Ok(self.write_stat(b, &st).map(|()| 0)?)),
            74 => Ok(0), // mprotect: memory is not protected
            83 => self.setitimer(host, a, b, c),
            86 => self.getitimer(host, a, b),
            95 => host.fsync(a).map(|()| 0),
            102 => self.sigaction(a, b, c, self.cpu.get(12)),
            103 => self.sigprocmask(a, b, c, d),
            117 => self.getrusage(host, b),
            119 => host.getcwd().and_then(|cwd| {
                if cwd.len() as u32 >= b {
                    return Err(ERANGE);
                }
                self.mem.write_bytes(a, &cwd)?;
                self.mem.write_u8(a.checked_add(cwd.len() as u32).ok_or(EFAULT)?, 0)?;
                Ok(cwd.len() as u32 + 1)
            }),
            153 => self.poll(host, a, b),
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
        self.cpu.advance();
        None
    }

    /// write(2): copies and writes in bounded chunks so a bogus huge count
    /// faults without allocating a giant buffer, while valid large writes
    /// still complete.
    fn sys_write(
        &mut self,
        host: &mut dyn Host,
        fd: u32,
        addr: u32,
        len: u32,
    ) -> Result<u32, Errno> {
        const CHUNK: u32 = 1 << 16;
        if len == 0 {
            return host.write(fd, &[]).map(|n| n as u32);
        }
        let mut buf = vec![0; len.min(CHUNK) as usize];
        let mut written = 0u32;
        while written < len {
            let n = (len - written).min(CHUNK);
            let chunk = &mut buf[..n as usize];
            let chunk_addr = addr.checked_add(written).ok_or(EFAULT)?;
            self.mem.read_bytes(chunk_addr, chunk)?;
            match host.write(fd, chunk) {
                Ok(0) => break,
                Ok(k) => {
                    written += k as u32;
                    if k < n as usize {
                        break;
                    }
                }
                Err(e) if written == 0 => return Err(e),
                Err(_) => break,
            }
        }
        Ok(written)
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

impl Machine {
    /// poll(2), without waiting: T asks only whether input is ready, with a
    /// timeout of 0, for char-ready?. Each struct pollfd is fd, events and
    /// revents; input is ready when a read would return bytes now.
    fn poll(&mut self, host: &mut dyn Host, fds: u32, n: u32) -> Result<u32, Errno> {
        const POLLIN: u16 = 1;
        const POLLNVAL: u16 = 0x20;
        let mut ready = 0;
        for i in 0..n {
            let entry = fds.checked_add(i.checked_mul(8).ok_or(EFAULT)?).ok_or(EFAULT)?;
            let fd = self.mem.read_u32(entry)?;
            let events = self.mem.read_u16(entry + 4)?;
            let revents = match host.readable(fd) {
                Ok(bytes) if bytes > 0 => events & POLLIN,
                Ok(_) => 0,
                Err(_) => POLLNVAL,
            };
            self.mem.write_u16(entry + 6, revents)?;
            if revents != 0 {
                ready += 1;
            }
        }
        Ok(ready)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;

    /// A host whose reads give the results it is told to, which reads
    /// fill with b'x', and which records writes and the flags of the last open.
    #[derive(Default)]
    struct Script {
        reads: VecDeque<Result<Option<usize>, Errno>>,
        written: Vec<u8>,
        opened: Option<OpenFlags>,
    }

    impl Host for Script {
        fn read(&mut self, _: u32, buf: &mut [u8]) -> Result<Option<usize>, Errno> {
            buf.fill(b'x');
            self.reads.pop_front().unwrap()
        }
        fn open(&mut self, _: &[u8], flags: OpenFlags, _: u32) -> Result<u32, Errno> {
            self.opened = Some(flags);
            Ok(3)
        }
        fn clock(&mut self) -> u64 {
            0
        }
        fn signals(&mut self) -> SignalSet {
            SignalSet::EMPTY
        }
        fn write(&mut self, _: u32, data: &[u8]) -> Result<usize, Errno> {
            self.written.extend_from_slice(data);
            Ok(data.len())
        }
        fn close(&mut self, _: u32) -> Result<(), Errno> {
            unreachable!()
        }
        fn link(&mut self, _: &[u8], _: &[u8]) -> Result<(), Errno> {
            unreachable!()
        }
        fn unlink(&mut self, _: &[u8]) -> Result<(), Errno> {
            unreachable!()
        }
        fn chdir(&mut self, _: &[u8]) -> Result<(), Errno> {
            unreachable!()
        }
        fn getcwd(&mut self) -> Result<Vec<u8>, Errno> {
            unreachable!()
        }
        fn stat(&mut self, _: &[u8]) -> Result<Stat, Errno> {
            unreachable!()
        }
        fn fsync(&mut self, _: u32) -> Result<(), Errno> {
            unreachable!()
        }
        fn readable(&mut self, _: u32) -> Result<u32, Errno> {
            unreachable!()
        }
    }

    /// Makes system call number with %o0 to %o2 from a trap at 0x1000,
    /// giving the stop and then %o0, the carry flag and PC.
    fn call(
        m: &mut Machine,
        host: &mut Script,
        number: u32,
        args: [u32; 3],
    ) -> (Option<Stop>, u32, bool, u32) {
        (m.cpu.pc, m.cpu.npc) = (0x1000, 0x1004);
        m.cpu.set(1, number);
        for (r, value) in (8..).zip(args) {
            m.cpu.set(r, value);
        }
        let stop = m.syscall(host);
        (stop, m.cpu.get(8), m.cpu.c, m.cpu.pc)
    }

    #[test]
    fn pending_read_waits_and_eagain_returns() {
        let mut m = Machine::new_for_test();
        m.mem.set_stack(0x1_0000..0x2_0000);
        let mut host = Script {
            reads: [Ok(None), Err(EINTR), Err(EAGAIN), Ok(Some(2))].into(),
            ..Script::default()
        };
        let read = [0, 0x1_8000, 16];
        // No input yet: the machine stops at the trap, to read again.
        assert_eq!(
            call(&mut m, &mut host, 3, read),
            (Some(Stop::NeedInput), 0, false, 0x1000)
        );
        assert!(m.signals.is_waiting());
        // Interrupted without a signal to deliver: read again.
        assert_eq!(call(&mut m, &mut host, 3, read).3, 0x1000);
        // EAGAIN is the program's to see.
        assert_eq!(
            call(&mut m, &mut host, 3, read),
            (None, EAGAIN, true, 0x1004)
        );
        assert!(!m.signals.is_waiting());
        assert_eq!(call(&mut m, &mut host, 3, read), (None, 2, false, 0x1004));
        let mut got = [0; 3];
        m.mem.read_bytes(0x1_8000, &mut got).unwrap();
        assert_eq!(got, *b"xx\0", "only the bytes read are stored");
    }

    #[test]
    fn write_chunks_large_buffers_and_rejects_bogus_count() {
        let mut m = Machine::new_for_test();
        let len: u32 = 150_000; // > 64 KiB, spans multiple chunks
        m.mem.map(0x10_0000, 0x10_0000 + len);
        let payload: Vec<u8> = (0..len).map(|i| (i % 251) as u8).collect();
        m.mem.write_bytes(0x10_0000, &payload).unwrap();

        let mut host = Script::default();
        assert_eq!(
            call(&mut m, &mut host, 4, [1, 0x10_0000, len]),
            (None, len, false, 0x1004)
        );
        assert_eq!(host.written, payload);

        // Unmapped address with u32::MAX length must EFAULT without OOMing.
        let mut host = Script::default();
        assert_eq!(
            call(&mut m, &mut host, 4, [1, 0, u32::MAX]),
            (None, EFAULT, true, 0x1004)
        );
        assert!(host.written.is_empty());
    }

    #[test]
    fn open_flags_are_decoded() {
        let mut m = Machine::new_for_test();
        m.mem.set_stack(0x1_0000..0x2_0000);
        m.mem.write_bytes(0x1_8000, b"f\0").unwrap();
        let mut open = |flags| {
            let mut host = Script::default();
            let (_, result, failed, _) = call(&mut m, &mut host, 5, [0x1_8000, flags, 0o644]);
            (host.opened, failed.then_some(result))
        };
        let flags = |read, write, append, create, exclusive, truncate| {
            (
                Some(OpenFlags {
                    read,
                    write,
                    append,
                    create,
                    exclusive,
                    truncate,
                }),
                None,
            )
        };
        // O_RDONLY | O_TRUNC | O_APPEND neither truncates nor writes.
        assert_eq!(open(0x408), flags(true, false, false, false, false, false));
        // O_WRONLY | O_CREAT | O_EXCL
        assert_eq!(open(0xa01), flags(false, true, false, true, true, false));
        // O_RDWR | O_APPEND | O_TRUNC, and O_EXCL without O_CREAT
        assert_eq!(open(0xc0a), flags(true, true, true, false, false, true));
        assert_eq!(open(3), (None, Some(EINVAL)));
    }
}
