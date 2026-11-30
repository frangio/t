// T in a terminal. The emulator runs in slices of instructions so that the
// page stays responsive; when T waits for input, the next line resumes it.
import { Terminal } from "./xterm.mjs";
import { FitAddon } from "./addon-fit.mjs";
import init, { Session } from "./t_web.js";

// Where T's files are kept. sessionStorage would keep them for this tab only.
const storage = localStorage;
const prefix = "t-file:";
// Each file's modification time, so that T can still tell which of two
// files is newer, such as a source file and its compiled object.
const mtimePrefix = "t-mtime:";

const storedPaths = () => Object.keys(storage).filter((key) => key.startsWith(prefix));

document.getElementById("clear").onclick = (event) => {
  event.preventDefault();
  for (const key of storedPaths()) {
    storage.removeItem(key);
    storage.removeItem(mtimePrefix + key.slice(prefix.length));
  }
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
const encoder = new TextEncoder();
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
  term.write(session.take_output());
  save(session.take_changes());
  if (state === "running") setTimeout(run);
  else if (state === "input") {
    // A timer that expires while T waits for input interrupts the wait.
    const ms = session.alarm_in();
    if (ms !== undefined) alarm = setTimeout(run, ms);
  } else term.write(`\n[T ${state}]\n`);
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
      term.write(`\n[no room to save ${path}]\n`);
    }
  }
}

term.onData((data) => {
  session.input(encoder.encode(data));
  term.write(session.take_output());
  if (state === "input") run();
});

run();
