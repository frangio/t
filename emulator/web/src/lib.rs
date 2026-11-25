//! T in a web page. The page gives the program its terminal input a line at
//! a time, shows its output, and keeps its files: they live here in memory,
//! where the synchronous system calls reach them, and the page saves the
//! ones that change.

use std::collections::{BTreeMap, BTreeSet, VecDeque};

use emulator::{Errno, Host, Machine, SIGINT, Stat, Stop, errno::*};
use wasm_bindgen::prelude::*;

const PROGRAM: &str = "/bin/t";
const HOME: &str = "/home/t";
/// Where T looks for tfix13.t, which the page provides.
const TSYSTEM: &str = "/tsystem";

#[wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_namespace = performance)]
    fn now() -> f64;
}

struct File {
    data: Vec<u8>,
    ino: u32,
    mtime: u32,
}

struct OpenFile {
    path: String,
    pos: usize,
    append: bool,
}

enum Fd {
    Terminal,
    File(OpenFile),
}

struct Browser {
    files: BTreeMap<String, File>,
    fds: Vec<Option<Fd>>,
    cwd: String,
    input: VecDeque<u8>,
    end_of_input: bool,
    output: Vec<u8>,
    interrupted: bool,
    /// Files written, created or removed since the page last asked.
    changed: BTreeSet<String>,
    /// Counts modifications, for inode numbers and modification times that
    /// order files as T expects.
    clock: u32,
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

    /// Directories exist only as the home directory and the files' parents.
    fn is_dir(&self, path: &str) -> bool {
        let prefix = format!("{}/", path.trim_end_matches('/'));
        format!("{HOME}/").starts_with(&prefix) || self.files.keys().any(|k| k.starts_with(&prefix))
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

    fn file_mut(&mut self, path: &str) -> Result<&mut File, Errno> {
        let mtime = self.tick();
        self.changed.insert(path.to_string());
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
    fn read(&mut self, fd: u32, buf: &mut [u8]) -> Result<usize, Errno> {
        let file = match get(&mut self.fds, fd)? {
            Fd::File(f) => f,
            // A terminal read gives at most one line.
            Fd::Terminal if self.input.is_empty() && self.end_of_input => {
                self.end_of_input = false;
                return Ok(0);
            }
            Fd::Terminal if self.input.is_empty() => return Err(EAGAIN),
            Fd::Terminal => {
                let line = self
                    .input
                    .iter()
                    .position(|&b| b == b'\n')
                    .map_or(self.input.len(), |i| i + 1);
                let n = line.min(buf.len());
                for (b, byte) in buf.iter_mut().zip(self.input.drain(..n)) {
                    *b = byte;
                }
                return Ok(n);
            }
        };
        let data = self.files.get(&file.path).map_or(&[][..], |f| &f.data);
        let n = buf.len().min(data.len().saturating_sub(file.pos));
        buf[..n].copy_from_slice(&data[file.pos..][..n]);
        file.pos += n;
        Ok(n)
    }

    fn write(&mut self, fd: u32, bytes: &[u8]) -> Result<usize, Errno> {
        let Fd::File(f) = get(&mut self.fds, fd)? else {
            self.output.extend_from_slice(bytes);
            return Ok(bytes.len());
        };
        let (path, mut pos, append) = (f.path.clone(), f.pos, f.append);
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

    fn open(&mut self, p: &[u8], flags: u32, _mode: u32) -> Result<u32, Errno> {
        let path = self.resolve(p)?;
        let writable = flags & 3 != 0;
        if self.is_dir(&path) {
            return Err(EISDIR);
        }
        if !self.files.contains_key(&path) {
            let parent = &path[..path.rfind('/').unwrap()];
            if flags & 0x200 == 0 || !(parent.is_empty() || self.is_dir(parent)) {
                return Err(ENOENT);
            }
            self.add(path.clone(), Vec::new());
            self.changed.insert(path.clone());
        } else if flags & 0xa00 == 0xa00 {
            return Err(EEXIST);
        } else if flags & 0x400 != 0 && writable {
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
            append: flags & 0x8 != 0,
        }));
        Ok(fd as u32)
    }

    fn close(&mut self, fd: u32) -> Result<(), Errno> {
        get(&mut self.fds, fd)?;
        self.fds[fd as usize] = None;
        Ok(())
    }

    fn lseek(&mut self, fd: u32, offset: i32, whence: u32) -> Result<u32, Errno> {
        let Fd::File(f) = get(&mut self.fds, fd)? else {
            return Err(ESPIPE);
        };
        let base = match whence {
            0 => 0,
            1 => f.pos as i64,
            2 => self.files.get(&f.path).map_or(0, |file| file.data.len()) as i64,
            _ => return Err(EINVAL),
        };
        let pos = u32::try_from(base + offset as i64).map_err(|_| EINVAL)?;
        if let Some(Fd::File(f)) = &mut self.fds[fd as usize] {
            f.pos = pos as usize;
        }
        Ok(pos)
    }

    /// Links by copying: no file here is linked and then changed.
    fn link(&mut self, from: &[u8], to: &[u8]) -> Result<(), Errno> {
        let (from, to) = (self.resolve(from)?, self.resolve(to)?);
        if self.files.contains_key(&to) {
            return Err(EEXIST);
        }
        let data = self.files.get(&from).ok_or(ENOENT)?.data.clone();
        self.add(to.clone(), data);
        self.changed.insert(to);
        Ok(())
    }

    fn unlink(&mut self, p: &[u8]) -> Result<(), Errno> {
        let path = self.resolve(p)?;
        self.files.remove(&path).ok_or(ENOENT)?;
        self.changed.insert(path);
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
            Fd::Terminal => self.input.len(),
            Fd::File(f) => self
                .files
                .get(&f.path)
                .map_or(0, |file| file.data.len().saturating_sub(f.pos)),
        };
        Ok(n as u32)
    }

    fn getpid(&mut self) -> u32 {
        1
    }

    fn clock(&mut self) -> u64 {
        (now() * 1000.0) as u64
    }

    fn signals(&mut self) -> u32 {
        if std::mem::take(&mut self.interrupted) {
            1 << (SIGINT - 1)
        } else {
            0
        }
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
    /// Starts the executable image as /bin/t, in an empty home directory,
    /// with TSYSTEM set to /tsystem, where tfix13.t should be added.
    #[wasm_bindgen(constructor)]
    pub fn new(image: Vec<u8>) -> Result<Session, JsError> {
        let env = [format!("HOME={HOME}"), format!("TSYSTEM={TSYSTEM}")];
        let envp = env.each_ref().map(|e| e.as_bytes());
        let machine =
            Machine::new(&image, &[PROGRAM.as_bytes()], &envp).map_err(|e| JsError::new(&e))?;
        let mut host = Browser {
            files: BTreeMap::new(),
            fds: vec![Some(Fd::Terminal), Some(Fd::Terminal), Some(Fd::Terminal)],
            cwd: HOME.to_string(),
            input: VecDeque::new(),
            end_of_input: false,
            output: Vec::new(),
            interrupted: false,
            changed: BTreeSet::new(),
            clock: 0,
        };
        host.add(PROGRAM.to_string(), image);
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
            Stop::Fault(trap) => format!("{trap:?} at pc {:08x}", self.machine.cpu.pc),
        }
    }

    /// Gives T terminal input.
    pub fn input(&mut self, bytes: &[u8]) {
        self.host.input.extend(bytes);
    }

    /// Makes T's next terminal read that finds no input return 0, as Ctrl-D does.
    pub fn end_input(&mut self) {
        self.host.end_of_input = true;
    }

    /// Sends T SIGINT, as Ctrl-C does.
    pub fn interrupt(&mut self) {
        self.host.interrupted = true;
    }

    /// What T wrote to its terminal since the last call.
    pub fn take_output(&mut self) -> Vec<u8> {
        std::mem::take(&mut self.host.output)
    }

    /// The paths of the files that changed since the last call.
    pub fn take_changes(&mut self) -> Vec<String> {
        std::mem::take(&mut self.host.changed).into_iter().collect()
    }

    /// The contents of the file at an absolute path, if it exists.
    pub fn file(&self, path: &str) -> Option<Vec<u8>> {
        self.host.files.get(path).map(|f| f.data.clone())
    }

    /// Creates or replaces a file, without counting it as a change.
    pub fn add_file(&mut self, path: &str, data: Vec<u8>) {
        self.host.add(path.to_string(), data);
    }
}
