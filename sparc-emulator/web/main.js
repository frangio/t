// T behind a plain input field. The emulator runs in slices of instructions so
// that the page stays responsive; when T waits for input, the next line
// resumes it.
import init, { Session } from "./t_web.js";

// Where T's files are kept. sessionStorage would keep them for this tab only.
const storage = localStorage;
const prefix = "t-file:";
// Each file's modification time, so that T can still tell which of two
// files is newer, such as a source file and its compiled object.
const mtimePrefix = "t-mtime:";

const storedPaths = () => Object.keys(storage).filter((key) => key.startsWith(prefix));

const output = document.getElementById("output");
const input = document.getElementById("input");
const decoder = new TextDecoder();
const encoder = new TextEncoder();

// Appends T's output, following it if the page was already at the bottom.
function write(bytes) {
  const text = typeof bytes === "string" ? bytes : decoder.decode(bytes, { stream: true });
  if (!text) return;
  const atBottom = output.scrollHeight - output.scrollTop - output.clientHeight < 4;
  output.append(text);
  if (atBottom) output.scrollTop = output.scrollHeight;
}

const load = async (url) => new Uint8Array(await (await fetch(url)).arrayBuffer());
await init();
const session = new Session(await load("t.elf"));
for (const key of storedPaths()) {
  const path = key.slice(prefix.length);
  const mtime = Number(storage.getItem(mtimePrefix + path) ?? 0);
  session.add_file(path, Uint8Array.fromBase64(storage.getItem(key)), mtime);
}

let state;
let alarm;
function run() {
  clearTimeout(alarm);
  state = session.run(5_000_000);
  write(session.take_output());
  save(session.take_changes());
  if (state === "running") setTimeout(run);
  else if (state === "input") {
    // A timer that expires while T waits for input interrupts the wait.
    const ms = session.alarm_in();
    if (ms !== undefined) alarm = setTimeout(run, ms);
  } else write(`\n[T ${state}]\n`);
}

// Called after every slice, so a file is saved before the page could close.
function save(paths) {
  for (const path of paths) {
    const data = session.file(path);
    try {
      if (data === undefined) {
        storage.removeItem(prefix + path);
        storage.removeItem(mtimePrefix + path);
      } else {
        storage.setItem(prefix + path, data.toBase64());
        storage.setItem(mtimePrefix + path, String(session.mtime(path)));
      }
    } catch {
      write(`\n[no room to save ${path}]\n`);
    }
  }
}

// Sends text to T's terminal, which echoes it: a line ending in "\n", or a
// control character such as Ctrl-C ("\x03") or Ctrl-\ ("\x1c").
function send(text) {
  session.input(encoder.encode(text));
  output.scrollTop = output.scrollHeight;
  write(session.take_output());
  if (state === "input") run();
}

const history = [];
let recalled = 0;

document.getElementById("line").onsubmit = (event) => {
  event.preventDefault();
  const line = input.value;
  if (line && line !== history.at(-1)) history.push(line);
  recalled = history.length;
  input.value = "";
  send(line + "\n");
};

input.onkeydown = (event) => {
  if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
  event.preventDefault();
  recalled = Math.max(0, Math.min(history.length, recalled + (event.key === "ArrowUp" ? -1 : 1)));
  input.value = history[recalled] ?? "";
};

// Ctrl-C (unless text is selected, so that it still copies) and Ctrl-\
// interrupt T and discard the line being typed.
function interrupt(ctrl) {
  input.value = "";
  recalled = history.length;
  send(ctrl);
}
document.onkeydown = (event) => {
  if (!event.ctrlKey || event.altKey || event.metaKey) return;
  const selected =
    getSelection().toString() !== "" || input.selectionStart !== input.selectionEnd;
  if (event.key === "c" && !selected) interrupt("\x03");
  else if (event.key === "\\") interrupt("\x1c");
  else return;
  event.preventDefault();
};
document.getElementById("interrupt").onclick = (event) => {
  event.preventDefault();
  interrupt("\x03");
  input.focus();
};

// Clicking the output to read it, rather than to select text, returns to the input.
output.onclick = () => {
  if (getSelection().toString() === "") input.focus({ preventScroll: true });
};
input.focus({ preventScroll: true });

run();
