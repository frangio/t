// T behind a plain input field that sits after its prompt. The emulator runs
// in slices of instructions so that the page stays responsive; when T waits
// for input, the next line resumes it.
import init, { Session } from "./t_web.js";

// Where T's files are kept. sessionStorage would keep them for this tab only.
const storage = localStorage;
const prefix = "t-file:";
// Each file's modification time, so that T can still tell which of two
// files is newer, such as a source file and its compiled object.
const mtimePrefix = "t-mtime:";

const storedPaths = () => Object.keys(storage).filter((key) => key.startsWith(prefix));

const screen = document.getElementById("screen");
const output = document.getElementById("output");
const prompt = document.getElementById("prompt");
const input = document.getElementById("input");
const decoder = new TextDecoder();
const encoder = new TextEncoder();

// Appends T's output, following it if the page was already at the bottom.
// The unfinished last line, such as T's prompt, stays in front of the input.
function write(bytes) {
  const text = typeof bytes === "string" ? bytes : decoder.decode(bytes, { stream: true });
  if (!text) return;
  document.getElementById("loading")?.remove();
  const atBottom = screen.scrollHeight - screen.scrollTop - screen.clientHeight < 4;
  const all = prompt.textContent + text;
  const end = all.lastIndexOf("\n") + 1;
  if (end) output.append(all.slice(0, end));
  prompt.textContent = all.slice(end);
  if (atBottom) screen.scrollTop = screen.scrollHeight;
}

// The help popup shows while a mouse rests over it, closing shortly after the
// mouse leaves so that it can travel to the popup, and a click or tap pins it
// open or closes it.
const help = document.getElementById("help");
const helpButton = help.querySelector("button");
let hoverTimer;
const hoverLater = (hover, ms) => {
  clearTimeout(hoverTimer);
  hoverTimer = setTimeout(() => showHelp(help.classList.contains("open"), hover), ms);
};
function showHelp(open, hover = open) {
  help.classList.toggle("open", open);
  help.classList.toggle("hover", hover);
  helpButton.setAttribute("aria-expanded", open || hover);
}
help.onpointerenter = (event) => {
  if (event.pointerType === "mouse") hoverLater(true, help.classList.contains("hover") ? 0 : 150);
};
help.onpointerleave = (event) => {
  if (event.pointerType === "mouse") hoverLater(false, 300);
};
helpButton.onclick = () => showHelp(!help.classList.contains("open"));
// Clicks in the popup stay out of the screen, which would focus the input.
help.onclick = (event) => event.stopPropagation();
document.addEventListener("click", (event) => {
  if (!help.contains(event.target)) showHelp(false);
});
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") showHelp(false);
});

const load = async (url) => new Uint8Array(await (await fetch(url)).arrayBuffer());
await init();
const session = new Session(await load("t.elf"));
for (const key of storedPaths()) {
  const path = key.slice(prefix.length);
  const mtime = Number(storage.getItem(mtimePrefix + path) ?? 0);
  session.add_file(path, Uint8Array.fromBase64(storage.getItem(key)), mtime);
}

// An evaluation that runs for 5 seconds asks whether to stop it, and asks
// again after twice as long each time the user keeps waiting.
const ask = document.getElementById("ask");
let started;
let askAfter;

let state;
let alarm;
function run() {
  clearTimeout(alarm);
  // Timing starts once T has waited for input, so starting T up never asks.
  if (state === "input") [started, askAfter] = [performance.now(), 5000];
  state = session.run(5_000_000);
  write(session.take_output());
  save(session.take_changes());
  if (state !== "running") ask.hidden = true;
  else if (ask.hidden && performance.now() - started >= askAfter) {
    document.getElementById("ask-time").textContent = Math.round((performance.now() - started) / 1000);
    ask.hidden = false;
    screen.scrollTop = screen.scrollHeight;
  }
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
  screen.scrollTop = screen.scrollHeight;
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
document.getElementById("stop").onclick = () => {
  interrupt("\x03");
  input.focus();
};
document.getElementById("continue").onclick = () => {
  ask.hidden = true;
  askAfter = 2 * (performance.now() - started);
  input.focus();
};

// Clicking the screen to read it, rather than to select text, returns to the input.
screen.onclick = () => {
  if (getSelection().toString() === "") input.focus({ preventScroll: true });
};
input.focus({ preventScroll: true });

run();
