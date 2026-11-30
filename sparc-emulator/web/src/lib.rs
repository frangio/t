//! T in a web page. The page feeds raw terminal bytes into the cooked [`Tty`],
//! displays its output, and persists files that change in browser storage while
//! they live here in memory for synchronous system calls.

mod tty;

use std::collections::{BTreeMap, BTreeSet};

use sparc_emulator::{
    Errno, Host, Machine, OpenFlags, SIGINT, SIGQUIT, SignalSet, Stat, Stop, errno::*,
};
use tty::Tty;
use wasm_bindgen::prelude::*;

const HOME: &str = "/home/t";
const BIN_PATH: &str = "/bin/t";

#[cfg(target_arch = "wasm32")]
#[wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_namespace = performance)]
    fn now() -> f64;
}

#[cfg(target_arch = "wasm32")]
fn clock_micros() -> u64 {
    (now() * 1000.0) as u64
}

#[cfg(not(target_arch = "wasm32"))]
fn clock_micros() -> u64 {
    use std::sync::OnceLock;
    use std::time::Instant;
    static START: OnceLock<Instant> = OnceLock::new();
    START.get_or_init(Instant::now).elapsed().as_micros() as u64
}

struct File {
    data: Vec<u8>,
    ino: u32,
    mtime: u32,
}

struct OpenFile {
    path: String,
    pos: usize,
    /// The open flags, for the access the file descriptor allows.
    flags: OpenFlags,
}

enum Fd {
    Terminal,
    File(OpenFile),
}

struct Browser {
    files: BTreeMap<String, File>,
    fds: Vec<Option<Fd>>,
    cwd: String,
    tty: Tty,
    /// Files written, created or removed since the page last asked (excluding
    /// system startup files).
    changed: BTreeSet<String>,
    /// Counts modifications, for inode numbers and modification times that
    /// order files as T expects.
    clock: u32,
    /// When ITIMER_REAL expires, from [`Host::set_alarm`].
    alarm: Option<u64>,
}

impl Browser {
    /// The absolute, normalized form of path p.
    fn resolve(&self, p: &[u8]) -> Result<String, Errno> {
        let p = std::str::from_utf8(p).map_err(|_| ENOENT)?;
        let mut parts: Vec<&str> = Vec::new();
        if !p.starts_with('/') {
            parts.extend(self.cwd.split('/').filter(|c| !c.is_empty()));
        }
        for c in p.split('/') {
            match c {
                "" | "." => {}
                ".." => _ = parts.pop(),
                c => parts.push(c),
            }
        }
        Ok(format!("/{}", parts.join("/")))
    }

    /// Directories exist as the home directory, the current working directory,
    /// and the files' parents.
    fn is_dir(&self, path: &str) -> bool {
        let prefix = format!("{}/", path.trim_end_matches('/'));
        format!("{HOME}/").starts_with(&prefix)
            || format!("{}/", self.cwd.trim_end_matches('/')).starts_with(&prefix)
            || self.files.keys().any(|k| k.starts_with(&prefix))
    }

    fn tick(&mut self) -> u32 {
        self.clock += 1;
        self.clock
    }

    fn add(&mut self, path: String, data: Vec<u8>) {
        let ino = self.tick();
        self.files.insert(
            path,
            File {
                data,
                ino,
                mtime: ino,
            },
        );
    }

    fn is_system_path(path: &str) -> bool {
        path == BIN_PATH
    }

    fn note_changed(&mut self, path: &str) {
        if !Self::is_system_path(path) {
            self.changed.insert(path.to_string());
        }
    }

    fn file_mut(&mut self, path: &str) -> Result<&mut File, Errno> {
        let mtime = self.tick();
        self.note_changed(path);
        let file = self.files.get_mut(path).ok_or(EBADF)?;
        file.mtime = mtime;
        Ok(file)
    }
}

fn get(fds: &mut [Option<Fd>], fd: u32) -> Result<&mut Fd, Errno> {
    fds.get_mut(fd as usize)
        .and_then(Option::as_mut)
        .ok_or(EBADF)
}

impl Host for Browser {
    fn read(&mut self, fd: u32, buf: &mut [u8]) -> Result<Option<usize>, Errno> {
        let file = match get(&mut self.fds, fd)? {
            Fd::File(f) if f.flags.read => f,
            Fd::File(_) => return Err(EBADF),
            Fd::Terminal => {
                return match self.tty.read(buf) {
                    // An expired alarm interrupts the wait, as SIGALRM would.
                    None if self.alarm.is_some_and(|t| t <= clock_micros()) => Err(EINTR),
                    read => Ok(read),
                };
            }
        };
        let data = self.files.get(&file.path).map_or(&[][..], |f| &f.data);
        let n = buf.len().min(data.len().saturating_sub(file.pos));
        buf[..n].copy_from_slice(&data[file.pos..][..n]);
        file.pos += n;
        Ok(Some(n))
    }

    fn write(&mut self, fd: u32, bytes: &[u8]) -> Result<usize, Errno> {
        let f = match get(&mut self.fds, fd)? {
            Fd::File(f) if f.flags.write => f,
            Fd::File(_) => return Err(EBADF),
            Fd::Terminal => {
                self.tty.write(bytes);
                return Ok(bytes.len());
            }
        };
        let (path, mut pos, append) = (f.path.clone(), f.pos, f.flags.append);
        let data = &mut self.file_mut(&path)?.data;
        if append {
            pos = data.len();
        }
        if data.len() < pos + bytes.len() {
            data.resize(pos + bytes.len(), 0);
        }
        data[pos..][..bytes.len()].copy_from_slice(bytes);
        if let Some(Fd::File(f)) = &mut self.fds[fd as usize] {
            f.pos = pos + bytes.len();
        }
        Ok(bytes.len())
    }

    fn open(&mut self, p: &[u8], flags: OpenFlags, _mode: u32) -> Result<u32, Errno> {
        let path = self.resolve(p)?;
        if self.is_dir(&path) {
            return Err(EISDIR);
        }
        if !self.files.contains_key(&path) {
            let parent = &path[..path.rfind('/').unwrap()];
            if !flags.create || !(parent.is_empty() || self.is_dir(parent)) {
                return Err(ENOENT);
            }
            self.add(path.clone(), Vec::new());
            self.note_changed(&path);
        } else if flags.exclusive {
            return Err(EEXIST);
        } else if flags.truncate {
            self.file_mut(&path)?.data.clear();
        }
        let fd = self
            .fds
            .iter()
            .position(Option::is_none)
            .unwrap_or(self.fds.len());
        if fd == self.fds.len() {
            self.fds.push(None);
        }
        self.fds[fd] = Some(Fd::File(OpenFile {
            path,
            pos: 0,
            flags,
        }));
        Ok(fd as u32)
    }

    fn close(&mut self, fd: u32) -> Result<(), Errno> {
        get(&mut self.fds, fd)?;
        self.fds[fd as usize] = None;
        Ok(())
    }

    /// Links by copying: no file here is linked and then changed.
    fn link(&mut self, from: &[u8], to: &[u8]) -> Result<(), Errno> {
        let (from, to) = (self.resolve(from)?, self.resolve(to)?);
        if self.files.contains_key(&to) {
            return Err(EEXIST);
        }
        let data = self.files.get(&from).ok_or(ENOENT)?.data.clone();
        self.add(to.clone(), data);
        self.note_changed(&to);
        Ok(())
    }

    fn unlink(&mut self, p: &[u8]) -> Result<(), Errno> {
        let path = self.resolve(p)?;
        self.files.remove(&path).ok_or(ENOENT)?;
        self.note_changed(&path);
        Ok(())
    }

    fn chdir(&mut self, p: &[u8]) -> Result<(), Errno> {
        let path = self.resolve(p)?;
        if !self.is_dir(&path) {
            return Err(if self.files.contains_key(&path) {
                ENOTDIR
            } else {
                ENOENT
            });
        }
        self.cwd = path;
        Ok(())
    }

    fn getcwd(&mut self) -> Result<Vec<u8>, Errno> {
        Ok(self.cwd.clone().into_bytes())
    }

    fn stat(&mut self, p: &[u8]) -> Result<Stat, Errno> {
        let path = self.resolve(p)?;
        let stat = Stat {
            nlink: 1,
            blksize: 4096,
            ..Stat::default()
        };
        if let Some(f) = self.files.get(&path) {
            let size = f.data.len() as u32;
            let (ino, mtime) = (f.ino, f.mtime);
            Ok(Stat {
                ino,
                mode: 0o100644,
                size,
                atime: mtime,
                mtime,
                ctime: mtime,
                blocks: size.div_ceil(512),
                ..stat
            })
        } else if self.is_dir(&path) {
            Ok(Stat {
                mode: 0o040755,
                ..stat
            })
        } else {
            Err(ENOENT)
        }
    }

    fn fsync(&mut self, fd: u32) -> Result<(), Errno> {
        get(&mut self.fds, fd).map(|_| ())
    }

    fn readable(&mut self, fd: u32) -> Result<u32, Errno> {
        let n = match get(&mut self.fds, fd)? {
            Fd::Terminal => self.tty.readable(),
            Fd::File(f) => self
                .files
                .get(&f.path)
                .map_or(0, |file| file.data.len().saturating_sub(f.pos)),
        };
        Ok(n as u32)
    }

    fn clock(&mut self) -> u64 {
        clock_micros()
    }

    fn signals(&mut self) -> SignalSet {
        let mut set = SignalSet::EMPTY;
        if self.tty.take_interrupted() {
            set.insert(SIGINT);
        }
        if self.tty.take_quit() {
            set.insert(SIGQUIT);
        }
        set
    }

    fn set_alarm(&mut self, deadline: Option<u64>) {
        self.alarm = deadline;
    }
}

/// A run of T in the page.
#[wasm_bindgen]
pub struct Session {
    machine: Machine,
    host: Browser,
}

#[wasm_bindgen]
impl Session {
    /// Starts the executable image as /bin/t, in an empty home directory.
    #[wasm_bindgen(constructor)]
    pub fn new(image: Vec<u8>) -> Result<Session, JsError> {
        let envp: &[&[u8]] = &[b"HOME=/home/t"];
        let machine = Machine::new(&image, &[BIN_PATH.as_bytes()], envp)
            .map_err(|e| JsError::new(&e))?;
        let mut host = Browser {
            files: BTreeMap::new(),
            fds: vec![Some(Fd::Terminal), Some(Fd::Terminal), Some(Fd::Terminal)],
            cwd: HOME.to_string(),
            tty: Tty::default(),
            changed: BTreeSet::new(),
            clock: 0,
            alarm: None,
        };
        // T only looks for its own executable, so that it need not complain
        // it cannot find its full path name.
        host.add(BIN_PATH.into(), Vec::new());
        Ok(Session { machine, host })
    }

    /// Runs up to budget instructions. Returns "running" if there are more
    /// to run, "input" if T waits for a line, or why it ended.
    pub fn run(&mut self, budget: u32) -> String {
        match self.machine.run(&mut self.host, budget as u64, None) {
            Stop::BudgetUsed => "running".into(),
            Stop::NeedInput => "input".into(),
            Stop::Exited(status) => format!("exited with status {status}"),
            Stop::Killed(signal) => format!("killed by signal {signal}"),
            Stop::Fault { trap, pc } => format!("{trap:?} at pc {pc:08x}"),
        }
    }

    /// Feeds raw bytes from the terminal widget through the cooked line
    /// discipline.
    pub fn input(&mut self, bytes: &[u8]) {
        self.host.tty.input(bytes);
    }

    /// What T and terminal echo wrote since the last call.
    pub fn take_output(&mut self) -> Vec<u8> {
        self.host.tty.take_output()
    }

    /// The paths of the files that changed since the last call.
    pub fn take_changes(&mut self) -> Vec<String> {
        std::mem::take(&mut self.host.changed).into_iter().collect()
    }

    /// The contents of the file at an absolute path, if it exists.
    pub fn file(&self, path: &str) -> Option<Vec<u8>> {
        self.host.files.get(path).map(|f| f.data.clone())
    }

    /// The modification time of the file at an absolute path, to save with
    /// it so that T still sees which of two files is newer after a reload.
    pub fn mtime(&self, path: &str) -> Option<u32> {
        self.host.files.get(path).map(|f| f.mtime)
    }

    /// While T waits for input, the milliseconds until its ITIMER_REAL
    /// expires, after which running it again delivers SIGALRM.
    pub fn alarm_in(&self) -> Option<f64> {
        let deadline = self.host.alarm?;
        Some(deadline.saturating_sub(clock_micros()) as f64 / 1000.0)
    }

    /// Creates or replaces a user file, with the modification time it was
    /// saved with, without counting it as a change. Files modified later
    /// are newer. System startup files (/bin/t) are protected.
    pub fn add_file(&mut self, path: &str, data: Vec<u8>, mtime: u32) {
        if let Ok(resolved) = self.host.resolve(path.as_bytes())
            && !Browser::is_system_path(&resolved)
        {
            self.host.add(resolved.clone(), data);
            self.host.files.get_mut(&resolved).unwrap().mtime = mtime;
            self.host.clock = self.host.clock.max(mtime);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn browser() -> Browser {
        let mut host = Browser {
            files: BTreeMap::new(),
            fds: vec![Some(Fd::Terminal)],
            cwd: HOME.to_string(),
            tty: Tty::default(),
            changed: BTreeSet::new(),
            clock: 0,
            alarm: None,
        };
        host.add(format!("{HOME}/f"), b"old".to_vec());
        host
    }

    /// Terminal reads of up to n bytes until one finds no input.
    fn reads(host: &mut Browser, n: usize) -> Vec<String> {
        let mut got = Vec::new();
        let mut buf = vec![0; n];
        while let Some(k) = host.read(0, &mut buf).unwrap() {
            got.push(String::from_utf8(buf[..k].to_vec()).unwrap());
        }
        got
    }

    #[test]
    fn terminal_reads_keep_submissions_apart() {
        let mut host = browser();
        assert_eq!(host.read(0, &mut [0; 8]), Ok(None), "no input is pending");
        // "ab" and Ctrl-D, Ctrl-D, "cdefg" and Enter, Ctrl-D, Ctrl-D.
        host.tty.input(b"ab\x04\x04cdefg\r\x04\x04");
        assert_eq!(host.readable(0), Ok(8));
        assert_eq!(host.read(0, &mut []), Ok(Some(0)), "reading nothing");
        assert_eq!(reads(&mut host, 4), ["ab", "", "cdef", "g\n", "", ""]);
        assert_eq!(host.readable(0), Ok(0));
    }

    #[test]
    fn browser_terminal_signals_and_clock() {
        let mut host = browser();
        let t0 = host.clock();
        let t1 = host.clock();
        assert!(t1 >= t0);

        host.tty.input(b"queued\npartial\x03");
        assert_eq!(host.signals(), SignalSet::of(SIGINT));
        assert_eq!(host.signals(), SignalSet::EMPTY);
        assert_eq!(host.readable(0), Ok(0));
        assert_eq!(host.read(0, &mut [0; 8]), Ok(None));
    }

    #[test]
    fn cwd_remains_a_directory_after_unlinking_last_file() {
        let mut host = browser();
        host.add(format!("{HOME}/sub/nested/only.t"), b"data".to_vec());
        host.chdir(b"sub/nested").unwrap();
        assert_eq!(host.getcwd().unwrap(), format!("{HOME}/sub/nested").into_bytes());

        host.unlink(b"only.t").unwrap();
        assert!(host.is_dir(&format!("{HOME}/sub/nested")));
        assert!(host.is_dir(&format!("{HOME}/sub")));
        assert_eq!(host.stat(b".").unwrap().mode, 0o040755);

        // Creating a new file in the now-empty cwd still succeeds.
        let flags = OpenFlags {
            write: true,
            create: true,
            ..OpenFlags::default()
        };
        let fd = host.open(b"fresh.t", flags, 0).unwrap();
        assert_eq!(host.write(fd, b"ok"), Ok(2));
        assert_eq!(host.files[&format!("{HOME}/sub/nested/fresh.t")].data, b"ok");
    }

    #[test]
    fn file_descriptors_keep_their_access() {
        let mut host = browser();
        let rdonly = OpenFlags {
            read: true,
            ..OpenFlags::default()
        };
        let fd = host.open(b"f", rdonly, 0).unwrap();
        assert_eq!(host.write(fd, b"new"), Err(EBADF));
        let mut buf = [0; 8];
        assert_eq!(host.read(fd, &mut buf), Ok(Some(3)));
        assert_eq!(&buf[..3], b"old");

        let wronly = OpenFlags {
            write: true,
            append: true,
            ..OpenFlags::default()
        };
        let fd = host.open(b"f", wronly, 0).unwrap();
        assert_eq!(host.read(fd, &mut buf), Err(EBADF));
        assert_eq!(host.write(fd, b"!"), Ok(1));
        assert_eq!(host.files[&format!("{HOME}/f")].data, b"old!");
    }

    #[test]
    fn add_file_does_not_overwrite_system_startup_files() {
        // Minimal valid 32-bit big-endian SPARC ELF header with 0 program headers.
        let mut elf = vec![0u8; 52];
        elf[0..6].copy_from_slice(b"\x7fELF\x01\x02");
        elf[18..20].copy_from_slice(&2u16.to_be_bytes());
        elf[42..44].copy_from_slice(&32u16.to_be_bytes());

        let mut session = Session::new(elf).unwrap();
        assert_eq!(session.file(BIN_PATH), Some(Vec::new()));

        session.add_file(BIN_PATH, b"clobbered".to_vec(), 9);
        session.add_file("/bin/../bin/t", b"clobbered".to_vec(), 9);
        session.add_file("//bin/t", b"clobbered".to_vec(), 9);
        session.add_file("/home/t/user.t", b"(+ 1 2)".to_vec(), 9);

        assert_eq!(session.file(BIN_PATH), Some(Vec::new()));
        assert_eq!(session.file("/home/t/user.t"), Some(b"(+ 1 2)".to_vec()));
    }

    /// Restored files keep their saved order whatever order they are added
    /// in, and files written afterwards are newer than all of them.
    #[test]
    fn restored_files_keep_their_modification_order() {
        let mut elf = vec![0u8; 52];
        elf[0..6].copy_from_slice(b"\x7fELF\x01\x02");
        elf[18..20].copy_from_slice(&2u16.to_be_bytes());
        elf[42..44].copy_from_slice(&32u16.to_be_bytes());
        let mut session = Session::new(elf).unwrap();
        // hello.t was edited after hello.so was compiled, but comes first.
        session.add_file("/home/t/hello.t", b"new".to_vec(), 40);
        session.add_file("/home/t/hello.so", b"old".to_vec(), 30);
        let mtime = |s: &Session, p| s.mtime(p).unwrap();
        assert!(mtime(&session, "/home/t/hello.t") > mtime(&session, "/home/t/hello.so"));
        let flags = OpenFlags {
            write: true,
            create: true,
            ..OpenFlags::default()
        };
        let fd = session.host.open(b"x.so", flags, 0).unwrap();
        session.host.write(fd, b"x").unwrap();
        assert!(mtime(&session, "/home/t/x.so") > mtime(&session, "/home/t/hello.t"));
    }
}
