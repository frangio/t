//! Runs a SPARC Linux executable, such as t.elf, with the host's files and
//! standard streams.
//!
//!   emulator [--trace FILE] PROGRAM [ARG...]
//!
//! --trace writes the processor state before each instruction, in the
//! format of qemu-sparc's `-one-insn-per-tb -d cpu`.

use std::fs::{self, File, OpenOptions};
use std::io::{self, BufWriter, ErrorKind, Read, Seek, SeekFrom, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::Path;
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use emulator::{Errno, Host, Machine, SIGINT, Stat, Stop, errno::*};

/// Set when the emulator gets SIGINT, to pass it on to the program.
static INTERRUPTED: AtomicBool = AtomicBool::new(false);

extern "C" fn interrupt(_: libc::c_int) {
    INTERRUPTED.store(true, Ordering::Relaxed);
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
}

fn path(p: &[u8]) -> &Path {
    Path::new(std::ffi::OsStr::from_bytes(p))
}

/// The Linux/SPARC error number for a host error.
fn errno(e: io::Error) -> Errno {
    match e.kind() {
        ErrorKind::NotFound => ENOENT,
        ErrorKind::PermissionDenied => EACCES,
        ErrorKind::AlreadyExists => EEXIST,
        ErrorKind::NotADirectory => ENOTDIR,
        ErrorKind::IsADirectory => EISDIR,
        ErrorKind::InvalidInput => EINVAL,
        ErrorKind::DirectoryNotEmpty => ENOTEMPTY,
        ErrorKind::StorageFull => ENOSPC,
        ErrorKind::NotSeekable => ESPIPE,
        ErrorKind::InvalidFilename => ENAMETOOLONG,
        ErrorKind::Interrupted => EINTR,
        _ => EIO,
    }
}

impl Native {
    fn fd(&mut self, fd: u32) -> Result<&mut Fd, Errno> {
        self.fds
            .get_mut(fd as usize)
            .and_then(Option::as_mut)
            .ok_or(EBADF)
    }
}

impl Host for Native {
    fn read(&mut self, fd: u32, buf: &mut [u8]) -> Result<usize, Errno> {
        match self.fd(fd)? {
            // Not io::stdin(), which reads ahead and retries on EINTR.
            Fd::Stdin => match unsafe { libc::read(0, buf.as_mut_ptr().cast(), buf.len()) } {
                -1 => Err(io::Error::last_os_error()),
                n => Ok(n as usize),
            },
            Fd::File(f) => f.read(buf),
            _ => return Err(EBADF),
        }
        .map_err(errno)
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

    fn open(&mut self, p: &[u8], flags: u32, mode: u32) -> Result<u32, Errno> {
        let access = flags & 3;
        let file = OpenOptions::new()
            .read(access != 1)
            .write(access != 0)
            .append(flags & 0x8 != 0)
            .truncate(flags & 0x400 != 0)
            .create(flags & 0x200 != 0)
            .create_new(flags & 0xa00 == 0xa00)
            .mode(mode)
            .open(path(p))
            .map_err(errno)?;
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

    fn lseek(&mut self, fd: u32, offset: i32, whence: u32) -> Result<u32, Errno> {
        let Fd::File(f) = self.fd(fd)? else {
            return Err(ESPIPE);
        };
        let pos = match whence {
            0 => SeekFrom::Start(offset as u32 as u64),
            1 => SeekFrom::Current(offset as i64),
            2 => SeekFrom::End(offset as i64),
            _ => return Err(EINVAL),
        };
        f.seek(pos).map(|p| p as u32).map_err(errno)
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

    fn getpid(&mut self) -> u32 {
        std::process::id()
    }

    fn clock(&mut self) -> u64 {
        self.start.elapsed().as_micros() as u64
    }

    fn signals(&mut self) -> u32 {
        if INTERRUPTED.swap(false, Ordering::Relaxed) {
            1 << (SIGINT - 1)
        } else {
            0
        }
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
        fail("usage: emulator [--trace FILE] PROGRAM [ARG...]")
    };
    let image = fs::read(program).unwrap_or_else(|e| fail(&format!("{}: {e}", program.display())));

    let argv: Vec<&[u8]> = args.iter().map(|a| a.as_bytes()).collect();
    let env: Vec<Vec<u8>> = std::env::vars_os()
        .map(|(k, v)| [k.as_bytes(), b"=", v.as_bytes()].concat())
        .collect();
    let envp: Vec<&[u8]> = env.iter().map(Vec::as_slice).collect();
    let mut machine = Machine::new(&image, &argv, &envp).unwrap_or_else(|e| fail(&e));

    // Without SA_RESTART, so that SIGINT interrupts a read from the terminal.
    unsafe {
        let mut action: libc::sigaction = std::mem::zeroed();
        action.sa_sigaction = interrupt as *const () as libc::sighandler_t;
        libc::sigaction(libc::SIGINT, &action, std::ptr::null_mut());
    }
    let mut host = Native {
        fds: vec![Some(Fd::Stdin), Some(Fd::Stdout), Some(Fd::Stderr)],
        start: Instant::now(),
    };
    loop {
        let out = trace.as_mut().map(|t| t as &mut dyn Write);
        match machine.run(&mut host, u64::MAX, out) {
            Stop::Exited(status) => return ExitCode::from(status),
            Stop::BudgetUsed | Stop::NeedInput => {}
            Stop::Killed(signal) => return ExitCode::from(128 + signal as u8),
            Stop::Fault(trap) => {
                eprintln!(
                    "emulator: {trap:?} at pc {:08x}\n{}",
                    machine.cpu.pc, machine.cpu
                );
                return ExitCode::from(139);
            }
        }
    }
}

fn fail(message: &str) -> ! {
    eprintln!("emulator: {message}");
    std::process::exit(127)
}
