// T in a terminal. The emulator runs in slices of instructions so that the
// page stays responsive; when T waits for input, the next line resumes it.
import { Terminal } from "./xterm.mjs";
import { FitAddon } from "./addon-fit.mjs";
import init, { Session } from "./t_web.js";

// Where T's files are kept. sessionStorage would keep them for this tab only.
const storage = localStorage;
const prefix = "t-file:";

const storedPaths = () => Object.keys(storage).filter((key) => key.startsWith(prefix));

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
const encoder = new TextEncoder();
await init();
const session = new Session(await load("t.elf"), await load("tfix19.t"));
for (const key of storedPaths()) {
  session.add_file(key.slice(prefix.length), Uint8Array.fromBase64(storage.getItem(key)));
}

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
      else storage.setItem(prefix + path, data.toBase64());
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
