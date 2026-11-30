//! Runs a SPARC Linux executable, such as t.elf, with the host's files and
//! standard streams.
//!
//!   sparc-emulator [--trace FILE] PROGRAM [ARG...]
//!
//! --trace writes the processor state before each instruction, in the
//! format of qemu-sparc's `-one-insn-per-tb -d cpu`.

use std::ffi::CString;
use std::fs::{self, File};
use std::io::{self, BufWriter, Read, Seek, Write};
use std::os::fd::FromRawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::ExitCode;
use std::sync::atomic::{AtomicI32, AtomicU32, Ordering};
use std::time::Instant;

use sparc_emulator::{
    Errno, Host, Machine, OpenFlags, SIGINT, SIGQUIT, SignalSet, Stat, Stop, errno::*,
};

/// The signals the emulator passes on to the program, from Ctrl-C and Ctrl-\.
const FORWARDED: [libc::c_int; 2] = [libc::SIGINT, libc::SIGQUIT];

/// The forwarded signals the emulator got, bit n - 1 for signal n, to pass
/// on to the program.
static RECEIVED: AtomicU32 = AtomicU32::new(0);
/// The write end of a pipe that gets a byte for each of those signals, so
/// that a read waiting for the terminal also waits for them.
static WAKE: AtomicI32 = AtomicI32::new(-1);

extern "C" fn forward(sig: libc::c_int) {
    RECEIVED.fetch_or(1 << (sig - 1), Ordering::Relaxed);
    unsafe { libc::write(WAKE.load(Ordering::Relaxed), [0u8].as_ptr().cast(), 1) };
}

enum Fd {
    Stdin,
    Stdout,
    Stderr,
    File(File),
}

struct Native {
    fds: Vec<Option<Fd>>,
    start: Instant,
    /// The read end of the [`WAKE`] pipe.
    wake: libc::c_int,
    /// When ITIMER_REAL expires, from [`Host::set_alarm`].
    alarm: Option<u64>,
}

fn path(p: &[u8]) -> &Path {
    Path::new(std::ffi::OsStr::from_bytes(p))
}

/// The Linux/SPARC error number for a host error. They are SunOS's numbers,
/// which differ from other systems' above ERANGE 34.
fn errno(e: io::Error) -> Errno {
    let table = [
        (libc::EPERM, 1),
        (libc::ENOENT, 2),
        (libc::ESRCH, 3),
        (libc::EINTR, 4),
        (libc::EIO, 5),
        (libc::ENXIO, 6),
        (libc::E2BIG, 7),
        (libc::ENOEXEC, 8),
        (libc::EBADF, 9),
        (libc::ECHILD, 10),
        (libc::EAGAIN, 11),
        (libc::ENOMEM, 12),
        (libc::EACCES, 13),
        (libc::EFAULT, 14),
        (libc::ENOTBLK, 15),
        (libc::EBUSY, 16),
        (libc::EEXIST, 17),
        (libc::EXDEV, 18),
        (libc::ENODEV, 19),
        (libc::ENOTDIR, 20),
        (libc::EISDIR, 21),
        (libc::EINVAL, 22),
        (libc::ENFILE, 23),
        (libc::EMFILE, 24),
        (libc::ENOTTY, 25),
        (libc::ETXTBSY, 26),
        (libc::EFBIG, 27),
        (libc::ENOSPC, 28),
        (libc::ESPIPE, 29),
        (libc::EROFS, 30),
        (libc::EMLINK, 31),
        (libc::EPIPE, 32),
        (libc::EDOM, 33),
        (libc::ERANGE, 34),
        (libc::ELOOP, 62),
        (libc::ENAMETOOLONG, 63),
        (libc::ENOTEMPTY, 66),
        (libc::EDQUOT, 69),
        (libc::ESTALE, 70),
        (libc::ENOLCK, 79),
        (libc::ENOSYS, 90),
        (libc::EOVERFLOW, 92),
    ];
    table
        .iter()
        .find(|&&(host, _)| Some(host) == e.raw_os_error())
        .map_or(EIO, |&(_, sparc)| sparc)
}

impl Native {
    fn fd(&mut self, fd: u32) -> Result<&mut Fd, Errno> {
        self.fds
            .get_mut(fd as usize)
            .and_then(Option::as_mut)
            .ok_or(EBADF)
    }

    /// Waits until standard input can be read, or fails with EINTR when a
    /// forwarded signal comes or the alarm expires.
    fn wait_for_stdin(&mut self) -> Result<(), Errno> {
        let timeout = self.alarm.map_or(-1, |deadline| {
            let us = deadline.saturating_sub(self.clock());
            us.div_ceil(1000).min(i32::MAX as u64) as libc::c_int
        });
        let mut fds = [0, self.wake].map(|fd| libc::pollfd {
            fd,
            events: libc::POLLIN,
            revents: 0,
        });
        match unsafe { libc::poll(fds.as_mut_ptr(), 2, timeout) } {
            -1 => Err(errno(io::Error::last_os_error())),
            n if n > 0 && fds[1].revents == 0 => Ok(()),
            _ => Err(EINTR),
        }
    }
}

impl Host for Native {
    /// Never pending: reads block until there is input.
    fn read(&mut self, fd: u32, buf: &mut [u8]) -> Result<Option<usize>, Errno> {
        match self.fd(fd)? {
            // Not io::stdin(), which reads ahead and retries on EINTR.
            Fd::Stdin => {
                self.wait_for_stdin()?;
                match unsafe { libc::read(0, buf.as_mut_ptr().cast(), buf.len()) } {
                    -1 => Err(io::Error::last_os_error()),
                    n => Ok(n as usize),
                }
            }
            Fd::File(f) => f.read(buf),
            _ => return Err(EBADF),
        }
        .map(Some)
        .map_err(errno)
    }

    fn set_alarm(&mut self, deadline: Option<u64>) {
        self.alarm = deadline;
    }

    fn write(&mut self, fd: u32, data: &[u8]) -> Result<usize, Errno> {
        match self.fd(fd)? {
            Fd::Stdout => io::stdout()
                .write_all(data)
                .and_then(|()| io::stdout().flush()),
            Fd::Stderr => io::stderr().write_all(data),
            Fd::File(f) => f.write_all(data),
            Fd::Stdin => return Err(EBADF),
        }
        .map(|()| data.len())
        .map_err(errno)
    }

    /// With open(2) itself, since OpenOptions refuses combinations Linux
    /// allows, such as creating or truncating a file opened for reading.
    fn open(&mut self, p: &[u8], flags: OpenFlags, mode: u32) -> Result<u32, Errno> {
        let p = CString::new(p).map_err(|_| ENOENT)?;
        let mut host = match (flags.read, flags.write) {
            (true, false) => libc::O_RDONLY,
            (false, true) => libc::O_WRONLY,
            (true, true) => libc::O_RDWR,
            (false, false) => 3,
        } | libc::O_CLOEXEC;
        for (set, flag) in [
            (flags.append, libc::O_APPEND),
            (flags.create, libc::O_CREAT),
            (flags.exclusive, libc::O_EXCL),
            (flags.truncate, libc::O_TRUNC),
        ] {
            if set {
                host |= flag;
            }
        }
        let file = match unsafe { libc::open(p.as_ptr(), host, mode as libc::c_uint) } {
            -1 => return Err(errno(io::Error::last_os_error())),
            fd => unsafe { File::from_raw_fd(fd) },
        };
        let fd = self
            .fds
            .iter()
            .position(Option::is_none)
            .unwrap_or(self.fds.len());
        if fd == self.fds.len() {
            self.fds.push(None);
        }
        self.fds[fd] = Some(Fd::File(file));
        Ok(fd as u32)
    }

    fn close(&mut self, fd: u32) -> Result<(), Errno> {
        self.fd(fd)?;
        self.fds[fd as usize] = None;
        Ok(())
    }

    fn link(&mut self, from: &[u8], to: &[u8]) -> Result<(), Errno> {
        fs::hard_link(path(from), path(to)).map_err(errno)
    }

    fn unlink(&mut self, p: &[u8]) -> Result<(), Errno> {
        fs::remove_file(path(p)).map_err(errno)
    }

    fn chdir(&mut self, p: &[u8]) -> Result<(), Errno> {
        std::env::set_current_dir(path(p)).map_err(errno)
    }

    fn getcwd(&mut self) -> Result<Vec<u8>, Errno> {
        std::env::current_dir()
            .map(|d| d.as_os_str().as_bytes().to_vec())
            .map_err(errno)
    }

    fn stat(&mut self, p: &[u8]) -> Result<Stat, Errno> {
        let m = fs::metadata(path(p)).map_err(errno)?;
        Ok(Stat {
            dev: m.dev() as u32,
            ino: m.ino() as u32,
            mode: m.mode(),
            nlink: m.nlink() as u32,
            uid: m.uid(),
            gid: m.gid(),
            rdev: m.rdev() as u32,
            size: m.size() as u32,
            atime: m.atime() as u32,
            mtime: m.mtime() as u32,
            ctime: m.ctime() as u32,
            blksize: m.blksize() as u32,
            blocks: m.blocks() as u32,
        })
    }

    fn fsync(&mut self, fd: u32) -> Result<(), Errno> {
        match self.fd(fd)? {
            Fd::File(f) => f.sync_all().map_err(errno),
            _ => Ok(()),
        }
    }

    fn readable(&mut self, fd: u32) -> Result<u32, Errno> {
        let host_fd = match self.fd(fd)? {
            Fd::File(f) => {
                let (len, pos) = (
                    f.metadata().map_err(errno)?.len(),
                    f.stream_position().map_err(errno)?,
                );
                return Ok(len.saturating_sub(pos) as u32);
            }
            Fd::Stdin => 0,
            Fd::Stdout => 1,
            Fd::Stderr => 2,
        };
        let mut n: libc::c_int = 0;
        match unsafe { libc::ioctl(host_fd, libc::FIONREAD, &mut n) } {
            -1 => Err(errno(io::Error::last_os_error())),
            _ => Ok(n as u32),
        }
    }

    fn clock(&mut self) -> u64 {
        self.start.elapsed().as_micros() as u64
    }

    fn signals(&mut self) -> SignalSet {
        // Empty the pipe first: a signal that comes after is then still
        // received, or still wakes the next wait.
        let mut drain = [0u8; 64];
        while unsafe { libc::read(self.wake, drain.as_mut_ptr().cast(), drain.len()) } > 0 {}
        let received = RECEIVED.swap(0, Ordering::Relaxed);
        let mut set = SignalSet::EMPTY;
        for (host, sig) in FORWARDED.into_iter().zip([SIGINT, SIGQUIT]) {
            if received & 1 << (host - 1) != 0 {
                set.insert(sig);
            }
        }
        set
    }
}

fn main() -> ExitCode {
    let mut args: Vec<_> = std::env::args_os().skip(1).collect();
    let mut trace = None;
    if args.first().is_some_and(|a| a == "--trace") && args.len() > 1 {
        let file =
            File::create(&args[1]).unwrap_or_else(|e| fail(&format!("{}: {e}", args[1].display())));
        trace = Some(BufWriter::new(file));
        args.drain(..2);
    }
    let Some(program) = args.first() else {
        fail("usage: sparc-emulator [--trace FILE] PROGRAM [ARG...]")
    };
    let image = fs::read(program).unwrap_or_else(|e| fail(&format!("{}: {e}", program.display())));

    let argv: Vec<&[u8]> = args.iter().map(|a| a.as_bytes()).collect();
    let env: Vec<Vec<u8>> = std::env::vars_os()
        .map(|(k, v)| [k.as_bytes(), b"=", v.as_bytes()].concat())
        .collect();
    let envp: Vec<&[u8]> = env.iter().map(Vec::as_slice).collect();
    let mut machine = Machine::new(&image, &argv, &envp).unwrap_or_else(|e| fail(&e));

    let mut pipe = [0; 2];
    unsafe {
        if libc::pipe(pipe.as_mut_ptr()) == -1 {
            fail(&format!("pipe: {}", io::Error::last_os_error()));
        }
        for fd in pipe {
            libc::fcntl(fd, libc::F_SETFL, libc::O_NONBLOCK);
            libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
        }
        WAKE.store(pipe[1], Ordering::Relaxed);
        let mut action: libc::sigaction = std::mem::zeroed();
        action.sa_sigaction = forward as *const () as libc::sighandler_t;
        for sig in FORWARDED {
            libc::sigaction(sig, &action, std::ptr::null_mut());
        }
    }
    let mut host = Native {
        fds: vec![Some(Fd::Stdin), Some(Fd::Stdout), Some(Fd::Stderr)],
        start: Instant::now(),
        wake: pipe[0],
        alarm: None,
    };
    loop {
        let out = trace.as_mut().map(|t| t as &mut dyn Write);
        match machine.run(&mut host, u64::MAX, out) {
            Stop::Exited(status) => return ExitCode::from(status),
            Stop::BudgetUsed | Stop::NeedInput => {}
            Stop::Killed(signal) => return ExitCode::from(128 + signal as u8),
            Stop::Fault { trap, pc } => {
                eprintln!("sparc-emulator: {trap:?} at pc {pc:08x}\n{}", machine.registers());
                return ExitCode::from(139);
            }
        }
    }
}

fn fail(message: &str) -> ! {
    eprintln!("sparc-emulator: {message}");
    std::process::exit(127)
}
