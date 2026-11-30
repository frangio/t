//! A cooked terminal line discipline (`ICANON | ECHO | ISIG | ICRNL`).
//!
//! Raw bytes from `xterm.js` enter through [`Tty::input`]: VT escape sequences
//! are filtered out, characters are edited in a canonical line buffer and
//! echoed to the output buffer, newlines and `Ctrl-D` commit delimited records
//! for [`Tty::read`], and `Ctrl-C` and `Ctrl-\` flush pending input and raise
//! `SIGINT` and `SIGQUIT`.

use std::collections::VecDeque;

#[derive(Default)]
enum Esc {
    #[default]
    Ground,
    /// Saw `ESC` (`0x1b`).
    Esc,
    /// Inside CSI (`ESC [`), waiting for a final byte in `0x40..=0x7e`.
    Csi,
    /// Inside SS3 (`ESC O`), consuming one byte.
    Ss3,
    /// Inside OSC (`ESC ]`), waiting for `BEL` (`0x07`) or `ST` (`ESC \`).
    Osc,
    /// Saw `ESC` inside OSC, checking for `\` to complete `ST`.
    OscEsc,
}

#[derive(Default)]
pub struct Tty {
    /// Uncommitted canonical edit buffer.
    line: Vec<u8>,
    /// Committed canonical records; an empty record represents EOF.
    ready: VecDeque<Vec<u8>>,
    /// Echoed input and program output waiting to be written to the terminal.
    output: Vec<u8>,
    /// Whether `Ctrl-C` raised `SIGINT`, and `Ctrl-\` `SIGQUIT`, since they
    /// were last polled.
    interrupted: bool,
    quit: bool,
    esc: Esc,
    /// True immediately after `\r`, so a following `\n` in a CRLF pair is ignored.
    last_cr: bool,
}

impl Tty {
    /// Feeds raw bytes from `xterm.onData` through the cooked line discipline.
    pub fn input(&mut self, bytes: &[u8]) {
        for &b in bytes {
            self.push_byte(b);
        }
    }

    fn push_byte(&mut self, b: u8) {
        match self.esc {
            Esc::Ground => self.push_ground(b),
            Esc::Esc => match b {
                b'[' => self.esc = Esc::Csi,
                b'O' => self.esc = Esc::Ss3,
                b']' => self.esc = Esc::Osc,
                0x1b => {}
                0x03 | 0x1c => {
                    self.esc = Esc::Ground;
                    self.interrupt(b);
                }
                _ => self.esc = Esc::Ground,
            },
            Esc::Csi => match b {
                0x20..=0x3f => {}
                0x40..=0x7e => self.esc = Esc::Ground,
                0x1b => self.esc = Esc::Esc,
                0x03 | 0x1c => {
                    self.esc = Esc::Ground;
                    self.interrupt(b);
                }
                _ => self.esc = Esc::Ground,
            },
            Esc::Ss3 => match b {
                0x1b => self.esc = Esc::Esc,
                0x03 | 0x1c => {
                    self.esc = Esc::Ground;
                    self.interrupt(b);
                }
                _ => self.esc = Esc::Ground,
            },
            Esc::Osc => match b {
                0x07 => self.esc = Esc::Ground,
                0x1b => self.esc = Esc::OscEsc,
                0x03 | 0x1c => {
                    self.esc = Esc::Ground;
                    self.interrupt(b);
                }
                _ => {}
            },
            Esc::OscEsc => match b {
                b'\\' => self.esc = Esc::Ground,
                b'[' => self.esc = Esc::Csi,
                b'O' => self.esc = Esc::Ss3,
                b']' => self.esc = Esc::Osc,
                0x1b => self.esc = Esc::Esc,
                0x03 | 0x1c => {
                    self.esc = Esc::Ground;
                    self.interrupt(b);
                }
                _ => self.esc = Esc::Ground,
            },
        }
    }

    fn push_ground(&mut self, b: u8) {
        let was_cr = std::mem::replace(&mut self.last_cr, false);
        match b {
            0x1b => self.esc = Esc::Esc,
            b'\r' => {
                self.last_cr = true;
                self.commit_newline();
            }
            b'\n' if was_cr => {}
            b'\n' => self.commit_newline(),
            0x03 | 0x1c => self.interrupt(b),
            0x04 => self.ready.push_back(std::mem::take(&mut self.line)),
            0x08 | 0x7f => {
                if self.pop_char() {
                    self.output.extend_from_slice(b"\x08 \x08");
                }
            }
            b'\t' | 0x20..=0x7e | 0x80..=0xff => {
                self.line.push(b);
                self.output.push(b);
            }
            _ => {}
        }
    }

    fn commit_newline(&mut self) {
        self.output.push(b'\n');
        self.line.push(b'\n');
        self.ready.push_back(std::mem::take(&mut self.line));
    }

    /// Ctrl-C raises SIGINT and Ctrl-\ SIGQUIT, and both flush pending input.
    fn interrupt(&mut self, ctrl: u8) {
        let quit = ctrl == 0x1c;
        self.output
            .extend_from_slice(if quit { b"^\\\n" } else { b"^C\n" });
        self.line.clear();
        self.ready.clear();
        if quit {
            self.quit = true;
        } else {
            self.interrupted = true;
        }
    }

    /// Pops one UTF-8 scalar value from the edit buffer, returning whether
    /// anything was removed.
    fn pop_char(&mut self) -> bool {
        let mut popped = false;
        while let Some(b) = self.line.pop() {
            popped = true;
            if b & 0xc0 != 0x80 {
                break;
            }
        }
        popped
    }

    /// Reads from the first committed record. A zero-length read returns
    /// `Some(0)` without consuming a pending EOF record.
    pub fn read(&mut self, buf: &mut [u8]) -> Option<usize> {
        if buf.is_empty() {
            return Some(0);
        }
        let record = self.ready.front_mut()?;
        let n = record.len().min(buf.len());
        buf[..n].copy_from_slice(&record[..n]);
        record.drain(..n);
        if record.is_empty() {
            self.ready.pop_front();
        }
        Some(n)
    }

    /// Appends program output to the terminal output buffer.
    pub fn write(&mut self, bytes: &[u8]) {
        self.output.extend_from_slice(bytes);
    }

    /// Total bytes across committed records (for `FIONREAD`), excluding
    /// uncommitted bytes in the edit buffer.
    pub fn readable(&self) -> usize {
        self.ready.iter().map(Vec::len).sum()
    }

    /// Drains echoed input and program output for the terminal widget.
    pub fn take_output(&mut self) -> Vec<u8> {
        std::mem::take(&mut self.output)
    }

    /// Returns and clears the pending `SIGINT` flag.
    pub fn take_interrupted(&mut self) -> bool {
        std::mem::take(&mut self.interrupted)
    }

    /// Returns and clears the pending `SIGQUIT` flag.
    pub fn take_quit(&mut self) -> bool {
        std::mem::take(&mut self.quit)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn drain_reads(tty: &mut Tty, chunk: usize) -> Vec<String> {
        let mut out = Vec::new();
        let mut buf = vec![0; chunk];
        while let Some(n) = tty.read(&mut buf) {
            out.push(String::from_utf8(buf[..n].to_vec()).unwrap());
        }
        out
    }

    #[test]
    fn line_editing_echo_and_backspace_ascii_and_utf8() {
        let mut tty = Tty::default();
        // Backspace on empty line does nothing and echoes nothing.
        tty.input(b"\x7f\x08");
        assert_eq!(tty.take_output(), b"");

        // Type ASCII + 2-byte, 3-byte, and 4-byte UTF-8, then erase them.
        tty.input("aé€😀".as_bytes());
        assert_eq!(tty.take_output(), "aé€😀".as_bytes());
        assert_eq!(tty.readable(), 0);

        tty.input(b"\x7f"); // pop 😀 (4 bytes)
        assert_eq!(tty.take_output(), b"\x08 \x08");
        tty.input(b"\x08"); // pop € (3 bytes)
        assert_eq!(tty.take_output(), b"\x08 \x08");
        tty.input(b"\x7f"); // pop é (2 bytes)
        assert_eq!(tty.take_output(), b"\x08 \x08");
        tty.input(b"b\r");
        assert_eq!(tty.take_output(), b"b\n");
        assert_eq!(drain_reads(&mut tty, 16), ["ab\n"]);
    }

    #[test]
    fn tabs_and_multiline_lf_and_crlf_paste_with_comments() {
        let mut tty = Tty::default();
        tty.input(b"; header\n(+ 1\n\t2)\n");
        assert_eq!(tty.take_output(), b"; header\n(+ 1\n\t2)\n");
        assert_eq!(
            drain_reads(&mut tty, 32),
            ["; header\n", "(+ 1\n", "\t2)\n"]
        );

        // CRLF counts as a single newline, even across chunks, while doubled
        // LF or CR submits an empty second line.
        tty.input(b"; a\r");
        tty.input(b"\n(+ 1\t2)\r\n\r\n");
        assert_eq!(tty.take_output(), b"; a\n(+ 1\t2)\n\n");
        assert_eq!(drain_reads(&mut tty, 32), ["; a\n", "(+ 1\t2)\n", "\n"]);

        tty.input(b"\r\r\n\n");
        assert_eq!(tty.take_output(), b"\n\n\n");
        assert_eq!(drain_reads(&mut tty, 32), ["\n", "\n", "\n"]);
    }

    #[test]
    fn escape_sequences_are_filtered_without_echo_or_insertion() {
        let mut tty = Tty::default();
        // CSI arrows & Delete, split CSI, SS3 F1, OSC with BEL, OSC with ST, 2-byte ESC.
        tty.input(b"a\x1b[D\x1b[3~b");
        tty.input(b"\x1b[1;");
        tty.input(b"5Cc");
        tty.input(b"\x1bOPd");
        tty.input(b"\x1b]0;title\x07e");
        tty.input(b"\x1b]10;rgb:ffff/ffff/ffff\x1b\\f");
        tty.input(b"\x1bbg\r");

        assert_eq!(tty.take_output(), b"abcdefg\n");
        assert_eq!(drain_reads(&mut tty, 32), ["abcdefg\n"]);
    }

    #[test]
    fn ctrl_c_flushes_edit_and_ready_queues_and_sets_sigint() {
        let mut tty = Tty::default();
        tty.input(b"first\nsecond\npartial");
        assert_eq!(tty.readable(), 13);
        let _ = tty.take_output();

        tty.input(b"\x03");
        assert_eq!(tty.take_output(), b"^C\n");
        assert!(tty.take_interrupted());
        assert!(!tty.take_interrupted(), "flag clears once taken");
        assert_eq!(tty.readable(), 0);
        assert_eq!(tty.read(&mut [0; 8]), None);

        // Fresh input works after Ctrl-C.
        tty.input(b"after\r");
        assert_eq!(tty.take_output(), b"after\n");
        assert_eq!(drain_reads(&mut tty, 16), ["after\n"]);

        // Ctrl-\ flushes too, but raises SIGQUIT.
        tty.input(b"more\nx\x1c");
        assert_eq!(tty.take_output(), b"more\nx^\\\n");
        assert_eq!((tty.take_quit(), tty.take_interrupted()), (true, false));
        assert_eq!(tty.readable(), 0);
    }

    #[test]
    fn ctrl_d_commits_midline_and_empty_eof_records_in_order() {
        let mut tty = Tty::default();
        assert_eq!(tty.read(&mut [0; 8]), None);

        // "ab" + Ctrl-D, Ctrl-D (EOF), "cdefg" + Enter, Ctrl-D, Ctrl-D.
        tty.input(b"ab\x04\x04cdefg\r\x04\x04");
        assert_eq!(tty.take_output(), b"abcdefg\n");
        assert_eq!(tty.readable(), 8);

        // Zero-length read does not consume a pending record or EOF.
        assert_eq!(tty.read(&mut []), Some(0));
        assert_eq!(drain_reads(&mut tty, 4), ["ab", "", "cdef", "g\n", "", ""]);
        assert_eq!(tty.readable(), 0);
    }

    #[test]
    fn zero_length_read_preserves_leading_eof_record() {
        let mut tty = Tty::default();
        tty.input(b"\x04");
        assert_eq!(tty.readable(), 0);
        assert_eq!(tty.read(&mut []), Some(0));
        assert_eq!(tty.read(&mut [0; 4]), Some(0), "EOF still delivered");
        assert_eq!(tty.read(&mut [0; 4]), None, "EOF consumed once");
    }

    #[test]
    fn readable_excludes_uncommitted_line_until_newline_or_ctrl_d() {
        let mut tty = Tty::default();
        tty.input(b"hello");
        assert_eq!(tty.readable(), 0);

        tty.input(b"\n");
        assert_eq!(tty.readable(), 6);

        tty.input(b"world");
        assert_eq!(tty.readable(), 6);

        tty.input(b"\x04");
        assert_eq!(tty.readable(), 11);

        let mut buf = [0; 4];
        assert_eq!(tty.read(&mut buf), Some(4));
        assert_eq!(tty.readable(), 7);
    }
}
