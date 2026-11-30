# T 3.1

**T** is a dialect of Scheme developed at Yale University in the 1980s, known for its object-oriented operations, first-class lexical environments (*locales*), and **Orbit**, an early CPS-based optimizing native-code compiler. Its final release, T 3.1 from February 1993, targeted Unix workstations of that era such as SunOS 4 on SPARC, VAX, 68k, and MIPS.

This repository builds T 3.1 and Orbit from the 1993 sources into `t.elf`, a standalone 32-bit SPARCv8 Linux executable, and pairs it with a SPARCv8 Linux user-mode emulator written in Rust so T can run from the command line on Linux and macOS, or in the browser via WebAssembly.

## Running T

The Nix flake supports Linux (`x86_64-linux`, `aarch64-linux`) and Apple Silicon macOS (`aarch64-darwin`).

Start an interactive T 3.1 REPL directly from GitHub:

```sh
nix run github:frangio/t
```

Or from a local checkout (replace `.` with `github:frangio/t` in any command below to run without cloning):

```sh
nix run
```

On Linux, the default package runs `t.elf` under `qemu-sparc`; on macOS, where QEMU has no Linux user-mode emulation, it uses `sparc-emulator`. On Linux, you can also run `t.elf` through `sparc-emulator` directly:

```sh
nix build .#t-elf
nix run .#sparc-emulator -- ./result/t.elf
```

Build and serve the browser version (WebAssembly + `xterm.js`, with files persisted in `localStorage`):

```sh
nix build .#web
python3 -m http.server -d result 8000
```

> **Note:** Building from scratch without a binary cache boots a NetBSD/SPARC VM in QEMU to run Yale's 1993 bootstrap compiler, which takes several minutes on the first build before Nix caches the resulting image.

Inside the REPL, T evaluates expressions directly, compiles `.t` files (each starting with a `(herald ...)` form) to native SPARC `.so` object files using Orbit, and exits with `(exit)`. For example, given a `hello.t` file in the current directory:

```scheme
(herald hello)
(define (sq x) (* x x))
```

you can compile and load it from the REPL:

```scheme
> (expt 2 100)
1267650600228229401496703205376
> (compile-file "hello")
> (load "hello.so")
> (sq 12)
144
> (exit)
```

## Architecture

T and Orbit are written in T, so compiling the 1993 source distribution requires an existing T compiler. Yale's February 1993 archive (`t3.1-cag.tar`) ships both the RISC source tree (`risc_sources.tar.Z`) and a prebuilt SunOS 4 SPARC executable (`st`, inside `sparc.tar.Z`).

Rather than retargeting Orbit's code generator away from SPARC, this project keeps the 32-bit SPARCv8 architecture—preserving Orbit, the garbage collector, and runtime compilation to native code—and replaces the 1993 SunOS 4 host environment with a minimal SPARC Linux runtime.

The repository is organized into three parts:

- **`t-sparc-sunos/`** — Runs Yale's prebuilt 1993 SunOS `st` binary inside a NetBSD 11.1 SPARC VM (`qemu-system-sparc`) via NetBSD's `COMPAT_SUNOS` emulation. Because T executes dynamically compiled code in heap memory allocated with SunOS `break(2)`, the VM loads a small kernel module (`netbsd/sunos_brk`) that marks `break(2)` pages executable. This VM is only used during the build; the finished `t.elf` retains no dependency on NetBSD or `st`.
- **`t-sparc-linux/`** — Strips precompiled objects from the 1993 archive, patches the `.t` sources for Linux, compiles them using `t-sparc-sunos`, and cross-links the resulting T heap snapshot with a minimal SPARCv8 Linux C runtime into `t.elf`.
- **`sparc-emulator/`** — A SPARCv8 Linux user-mode emulator in Rust implementing the integer CPU, IEEE 754 FPU, register-window traps, signals, and Linux syscalls needed by `t.elf`. It runs either as a native CLI binary (also used on macOS to bootstrap and run `t.elf` in place of Linux-only `qemu-sparc`) or compiled to WebAssembly (`sparc-emulator/web/`) with an in-memory filesystem and cooked TTY wired up to `xterm.js`.

```text
t3.1-cag.tar (Feb 1993)
 ├── sparc.tar.Z ──► st (1993 SunOS 4 binary, run on NetBSD/SPARC via QEMU)
 │                    │
 └── risc_sources.tar.Z + linux.patch
                      ▼
        Pass 1: compile .t sources & cold-link runtime ──► new-aout.o
                                                               │ (+ Linux C shim)
                                                               ▼
                                                            new.elf
                                                               │ (qemu-sparc / sparc-emulator: load Orbit & snapshot locales)
                                                               ▼
                                                            t-aout.o
                                                               │ (+ Linux C shim)
                                                               ▼
                                                             t.elf ──► qemu-sparc / sparc-emulator / WebAssembly
```

## How the Build Works

### Two-Pass Bootstrap (`new.elf` → `t.elf`)

T's offline linker and heap dumper write frozen heaps as SunOS `a.out` object files (`new-aout.o`, `t-aout.o`), without a C entry point or OS syscalls. To turn a heap snapshot into a runnable Linux binary, `objcopy` from GNU binutils 2.30 converts the `a.out` object to `elf32-sparc`, and a freestanding SPARCv8 cross-toolchain (`sparc.nix`: Clang, `compiler-rt`, `newlib`, and GNU `ld`) links it with four C and assembly support files from `sparc.tar.Z` alongside the Linux runtime shim in `t-sparc-linux/runtime/`.

Following Yale's build script (`comp/build/sparcbuild.t`), producing `t.elf` takes two passes through an intermediate compiler-less executable (`new.elf`):

1. **Cold-linking the base runtime (`new.elf`):** In a running T system, subsystems live in separate first-class namespaces (*locales*)—`t-implementation-env` for runtime internals, `standard-env` and `user-env` for the REPL, `orbit-env` for the compiler, plus `suspend-env` and Scheme mode. T's offline bootstrap linker (`link/linker.t`) can only resolve symbols into a single flat table (`t-implementation-env`). Pass 1 compiles all `.t` sources under `t-sparc-sunos` and cold-links the runtime objects into `new-aout.o`—just enough for `new.elf` to boot on SPARC Linux with working `make-locale` and `load`.
2. **Snapshotting the full system (`t.elf`):** Pass 2 runs `new.elf` (`load-and-suspend-system`, under `qemu-sparc` on Linux or `sparc-emulator` on macOS), constructs the full locale hierarchy, loads the compiled Orbit `.so` modules into `orbit-env`, and snapshots all top-level environments out to `t-aout.o`, which is then linked with the Linux runtime into `t.elf`.

### Porting T to SPARC Linux

T and its C helpers rely on standard C library and math routines (`printf`, `sscanf`, `malloc`, `libm`). Neither of the common Linux C libraries fits 32-bit SPARCv8 well here: `musl` has no SPARC port, and `glibc` dropped plain SPARCv8 while pulling in threads, TLS, and a broad Linux syscall surface at startup. Instead, the build uses `newlib` on a freestanding `sparc-none-elf` toolchain, which expects only a handful of basic OS primitives (`read`, `write`, `open`, `sbrk`, `_exit`), keeping `t.elf` small and straightforward for `sparc-emulator/` to run.

The C and assembly shim in `t-sparc-linux/runtime/` supplies those primitives, process startup, signal trampolines, and the legacy SunOS entry points T calls directly. As a result, nearly all of Yale's 1993 `.t` sources compile unmodified; `t-sparc-linux/linux.patch` touches only three files under `sys/`:

- **`sys/unix_fault.t`** — Replaces SunOS `sigvec` with Linux `rt_sigaction`, and implements `sigblock` and `sigsetmask` on top of `rt_sigprocmask`.
- **`sys/sparckernel.t`** — Updates `interrupt_dispatcher` to read interrupted stack pointers from Linux's `struct pt_regs` (passed by `runtime/sigtramp.S`) instead of a SunOS `sigcontext`.
- **`sys/unix_float.t`** — Uses standard C `%lf` in `sscanf` instead of SunOS's `%F`.

## Development and Flake Outputs

Run the end-to-end REPL test suite (`tools/test-repl.sh`), testing both `qemu-sparc` and `sparc-emulator` on Linux and `sparc-emulator` on macOS:

```sh
nix flake check
```

Enter a development shell with the SPARCv8 cross-toolchain, `aout-objcopy`, and Rust tools (plus `qemu-sparc` on Linux), without triggering the NetBSD bootstrap build:

```sh
nix develop
```

| Flake Output | Description |
| :--- | :--- |
| `.#t` *(default)* | Shell wrapper that runs `t.elf` (under `qemu-sparc` on Linux, or `sparc-emulator` on macOS). |
| `.#t-elf` | Standalone 32-bit SPARCv8 Linux executable (C shim + T runtime + Orbit). |
| `.#t-system` | Compiled `.so` objects and cold-linked `new-aout.o` built by `t-sparc-sunos`. |
| `.#t-new` | Intermediate SPARC Linux executable (`new.elf`: C shim + T runtime, without Orbit). |
| `.#t-image` | Full heap snapshot (`t-aout.o`) produced by loading Orbit into `new.elf`. |
| `.#sparc-emulator` | Native Rust SPARCv8 Linux user-mode CLI emulator (`sparc-emulator/`). |
| `.#web` / `.#web-wasm` | Static browser app bundling `t.elf`, the WebAssembly emulator, and `xterm.js`. |
| `legacyPackages.<system>.t-sparc-sunos` | Prebuilt 1993 SunOS `st`, NetBSD VM image, and `.run` helper to evaluate T forms in a Nix derivation. |
| `legacyPackages.<system>.t-sparc-linux` | SPARC Linux build stages plus `.run` helper to evaluate T forms in a Nix derivation. |

## License

This repository's own code is under the [MIT License](LICENSE). T 3.1 itself, which the build fetches and which `t.elf` contains, is from the T Project at Yale University and is under its own terms; see [NOTICE](NOTICE) for those and for the other third-party code in the builds.
