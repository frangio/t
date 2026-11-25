// T in a terminal. The emulator runs in slices of instructions so that the
// page stays responsive; when T waits for input, the next line resumes it.
import { Terminal } from "./xterm.mjs";
import { FitAddon } from "./addon-fit.mjs";
import init, { Session } from "./t_web.js";

// Where T's files are kept. sessionStorage would keep them for this tab only.
const storage = localStorage;
const prefix = "t-file:";

// Base64, since Web Storage holds only strings.
function encode(bytes) {
  let text = "";
  for (let i = 0; i < bytes.length; i += 0x8000)
    text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(text);
}
const decode = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

const storedPaths = () =>
  Array.from({ length: storage.length }, (_, i) => storage.key(i)).filter((key) => key.startsWith(prefix));

document.getElementById("clear").onclick = (event) => {
  event.preventDefault();
  for (const key of storedPaths()) storage.removeItem(key);
  location.reload();
};

const term = new Terminal({ convertEol: true, cursorBlink: true });
const fit = new FitAddon();
term.loadAddon(fit);
term.open(document.getElementById("terminal"));
fit.fit();
window.onresize = () => fit.fit();
term.focus();

const load = async (url) => new Uint8Array(await (await fetch(url)).arrayBuffer());
await init();
const session = new Session(await load("t.elf"));
session.add_file("/tsystem/tfix13.t", await load("tfix13.t"));
for (const key of storedPaths()) session.add_file(key.slice(prefix.length), decode(storage.getItem(key)));

let state;
function run() {
  state = session.run(5_000_000);
  term.write(session.take_output());
  save(session.take_changes());
  if (state === "running") setTimeout(run);
  else if (state !== "input") term.write(`\n[T ${state}]\n`);
}

// Called after every slice, so a file is saved before the page could close.
function save(paths) {
  for (const path of paths) {
    const data = session.file(path);
    try {
      if (data === undefined) storage.removeItem(prefix + path);
      else storage.setItem(prefix + path, encode(data));
    } catch {
      term.write(`\n[no room to save ${path}]\n`);
    }
  }
}

// The line discipline of a cooked terminal: echo, erase, and a line goes to
// T when Enter ends it, or Ctrl-D, which on an empty line means end of file.
// Ctrl-C discards the line and interrupts T.
let line = "";
function send(text) {
  session.input(new TextEncoder().encode(text));
  if (state === "input") run();
}
term.onData((data) => {
  for (const c of data) {
    if (c === "\r") {
      term.write("\n");
      send(line + "\n");
      line = "";
    } else if (c === "\x7f" || c === "\b") {
      if (line) term.write("\b \b");
      line = line.slice(0, -1);
    } else if (c === "\x03") {
      term.write("^C\n");
      line = "";
      session.interrupt();
      if (state === "input") run();
    } else if (c === "\x04") {
      if (line) send(line);
      else {
        session.end_input();
        if (state === "input") run();
      }
      line = "";
    } else if (c >= " ") {
      line += c;
      term.write(c);
    }
  }
});

run();
