# wasm

A WebAssembly runtime written in Blood: a package for other Blood programs, and a command that runs `.wasm` files.

The runtime is an interpreter, with a compiler to machine code for 64-bit ARM (macOS, Linux, Android) and x86-64 (Linux) as an
option. It runs WebAssembly 1 and 2 (including SIMD), tail calls and extended constant expressions. It started as a copy of
`src/wasm` in the Blood port of PocketOne, branch `bloodbase`, commit
`d09aaeb4285ab82bcccdc24aaea780e81a95f140`.

## Install

There are two packages: `wasm` is the runtime, and `wasi` runs whole programs. Install the ones you use.

### Command line

```bash
blood pkg add github:bloodhq/wasm@v0.1.0 --path wasm
blood pkg add github:bloodhq/wasm@v0.1.0 --name wasi --path wasi --caps Clock,Fs,Random,Stdio --allow-ffi
```

This adds the packages to `package.blood` and records the exact commits in `package.lock`.

### By hand

Add this to `package.blood`:

```blood
deps: [
    Dep {
        name: "wasm"
        source: .Git {
            url: "https://github.com/bloodhq/wasm.git"
            tag: "v0.1.0"
            path: "wasm"
        }
    }
    Dep {
        name: "wasi"
        source: .Git {
            url: "https://github.com/bloodhq/wasm.git"
            tag: "v0.1.0"
            path: "wasi"
        }
        caps: [.Clock, .Fs, .Random, .Stdio]
        allow_ffi: true
    }
]
```

Then run `blood pkg lock`.

## Use

### The package `wasm`

It needs no capabilities: it reads no files and has no clock. The caller gives it the module's bytes and answers its events.

```blood
/// Calls the function "add" of a module.
fn add(file: [u8], a: u32, b: u32) -> Result<u32, str> fails { wasm.Bad } {
    let s = wasm.Store {}
    let m = s.add_module(wasm.compile(file, 1000)?)
    let (inst, trap) = s.instantiate(m, [])
    if trap != 0 { return .Err(wasm.trap_text(trap)) }
    let .Some(.Function(f)) = s.exported(inst, "add") else { return .Err("there is no function add") }
    let .Some(t) = s.begin(f) else { return .Err("the instance is closed") }
    t.stack[0] = a.to_u64()
    t.stack[1] = b.to_u64()
    let out: Result<u32, str> = loop {
        match s.run(mut t) {
            .Done => break .Ok(t.stack[0].to_u32())
            .Trap(why) => break .Err(wasm.trap_text(why))
            .Tick => {} // Look at the time here to stop a call that takes too long.
            .Memory(_) => break .Err("the memory is in use")
            .Host { .. } | .Grow { .. } => break .Err("it has no imports and no memory")
        }
    }
    s.finish(mut t)
    out
}
```

A module's imports are given to `instantiate`, and a call of one stops `run` with `Event.Host`: the caller does what the
function does, writes its result to the task's stack, and calls `run` again. [wasi/run.blood](wasi/run.blood) is a whole example.

`wasm.compile_while` takes a function as its last argument and gives up when that returns false, for example when a time limit
has passed. It is asked every few thousand instructions.

### The package `native`

The package `native` compiles a module to machine code for 64-bit ARM, on macOS, Linux and Android, and for x86-64 on Linux. It
works on the same stack as the interpreter, and leaves SIMD, calls to the host, bulk memory and every trap to it, one instruction
at a time. So results, traps, stack traces and time limits are the same. A function that would hand over too often, such as one
with a loop of SIMD, is left to the interpreter whole.

Blood 0.0.25 refuses its unsafe code in a package fetched from another repository, so `native` only works for packages in this
repository's workspace, as in [cmd/package.blood](cmd/package.blood):

```blood
Dep { name: "native", caps: [], allow_ffi: true }
```

```blood
let codes = native.Codes {}
if native.compile(s.module(m), { => true }) is .Some(code) { codes.set(m, move code) } else { codes.remove(m) }
// Then, instead of s.run(mut t):
s.run_with(mut t, { k, c, st, mem, g, e => codes.run(k, mut c, mut st, mut mem, mut g, mut e) })
```

`native.compile` gives none where it can't work, or where the system refuses executable memory, and a module without machine
code is interpreted. The store gives the number of a module that was dropped to a later one, so a module without machine
code needs `codes.remove`: otherwise the old module's code would run in its place. `codes.drop()` gives the memory back. The caller
provides `native.Machine` inside `provide { std.Unsafe }`. An app that is signed with the hardened runtime needs the entitlement
`com.apple.security.cs.allow-jit`. The interpreter's memory accesses are checked by Blood. In machine code the checks are part of
what is generated, so a mistake in the compiler could let a module reach the host's memory.

A large module takes a while to compile: 10 MB about a second. `native.save` gives the machine code as bytes, and `native.load`
takes them instead of `compile`:

```blood
// m is what wasm.compile made of file.
let saved = native.save(file, m, .Arm64) { => true } // Option<Vec<u8>>, for any processor, made on any machine
let code = native.load(file, m, bytes)               // Option<native.Code>
```

`load` gives none unless the bytes were made of the same module, for this processor and its extensions, by the same version of
the compiler, and are undamaged: use `compile` then. `native.compile_saved` does all that, with functions that read and write
the bytes by a name. **Load only what you made or trust.** The bytes are machine code: whoever can change them runs what they
want as you. After a change of a compiler, raise `GENERATOR` in [native/saved.blood](native/saved.blood); a test says when.

`wasi.run_module` takes the same function for a whole program; [cmd/main.blood](cmd/main.blood) uses it.

### The package `wasi`

`wasi` runs a whole program, as the command does:

```blood
let file = std.sys.Fs.read("hello.wasm")?
let options = wasi.Options { args: ["hello", "you"] }

match wasi.run(file, options)? {
    .Exit(status) => status.to_u8()
    .Trap { why, .. } => {
        std.sys.Stdio.eprintln(why)
        134
    }
}
```

`wasi.Options` also has the variables, the folders, and the limits for memory and time. The caller provides `std.sys.Host` and
`std.os.Libc`, and its own package needs `ffi: Ffi {}`.

The program's standard streams are the caller's `std.sys.Stdio`. With that of `std.sys.Host`, set `Options.stdin` to `.Some(0)`:
only then does a time limit also end a wait for input, and does `poll_oneoff` know whether there is any. Without it, no
descriptor is touched and input always counts as ready, so a caller with a Stdio of its own leaves it out.

`wasi.run_stoppable` is `run_module` for a program that another thread can stop:

```blood
let stop = std.sync.Atomic.new(false)
let end = scope {
    let program = fork { run_it(module, stop) } // calls wasi.run_stoppable(move m, options, until, stop) { ... }
    // ...
    stop.store(true, .Relaxed)
    std.tasks.Task.join_ok(move program) // .Trap { why: "it was stopped", .. }
}
```

It mostly takes less than 10 ms. A caller whose Stdio waits in `read_in_max` has to end that itself after it sets `stop`, for
example with the end of the input. `wasm.compile_while` and `native.compile` can look at the same flag in their `go_on`.

For a local clone with a `file://` address, set `BLOOD_PKG_ALLOW_LOCAL=1`, as `wasi` depends on `wasm` from the same place.

### The command

```bash
blood build blood_wasm.main -o build/blood-wasm
```

```bash
build/blood-wasm run --dir ./data::/data --env LANG program.wasm -- first second
```

It runs programs compiled for WASI preview 1, such as those of `zig cc -target wasm32-wasi` and
`GOOS=wasip1 GOARCH=wasm go build`. A program gets no files, folders or environment variables unless these options name them:

| Option | |
|---|---|
| `--dir PATH[::NAME]` | a folder it may read and change; `NAME` is what the program calls it |
| `--read-dir PATH[::NAME]` | a folder it may only read |
| `--env NAME[=VALUE]` | a variable; without a value, the one of the shell |
| `--max-memory MIB` | the most memory it may have (default 4096) |
| `--timeout SECONDS` | how long it may take, with loading; a program that waits for its output to be read isn't stopped |
| `--compile` | make machine code of the program first, on 64-bit ARM and x86-64 Linux; elsewhere it is interpreted |
| `--code-cache DIR` | with `--compile`: keep the machine code in this folder and use what is there; who can write to it can run anything as you |

It always has its arguments, standard input and output, the clocks and random numbers. The exit status is the program's own,
134 when the program is stopped by a trap or `--timeout`, 126 when the file can't be run, and 2 for a wrong command line.

`blood-wasm precompile [--processor x64|arm64] [--has N] program.wasm -o OUT` writes the machine code that `native.load` takes, for
this machine or another one. `N` is the sum of the extensions of x86-64 it may use, all by default; it is only loaded where the
processor has the same ones.

A path is opened one part at a time without following links, and links are followed by the runtime, so `..`, absolute paths
and links can't leave a granted folder, even when another process swaps a folder for a link meanwhile. There are no
sockets, and `proc_raise` and `fd_fdstat_set_rights` answer "not supported".

## Tests

```bash
blood test
```

```bash
tests/spec.sh
```

```bash
tests/wasi.sh
```

`tests/spec.sh` fetches WebAssembly's own tests at fixed commits and runs them. It needs `wast2json` from wabt. Results on
2026-12-28:

| Tests | Files | Passed | Failed | Skipped |
|---|---|---|---|---|
| Version 1 | 73 | 18,828 | 0 | 442 |
| Version 2 | 148 | 52,915 | 0 | 1,091 |
| Tail calls | 2 | 108 | 0 | 11 |
| Extended constant expressions | 3 | 287 | 0 | 3 |

The skipped ones test the text format, which the runtime doesn't read, except for 12 of version 1 that version 2 changed;
`CHANGED` in [spec/main.blood](spec/main.blood) lists those.

`tests/wasi.sh` needs zig, Go, Rust with the target `wasm32-wasip1`, wat2wasm and wasmtime. It compares a C program, a Go program,
a Rust program and `gofmt` with what they do elsewhere, and tries 163 ways out of the granted folders.

`tests/wasi-suite.sh` fetches the [WASI test suite](https://github.com/WebAssembly/wasi-testsuite) at a fixed commit and runs its
72 programs for preview 1. All pass, as they do in wasmtime with the same script.

`tests/fuzz.sh [seed]` needs wasm-tools, node and the files that `tests/spec.sh` makes. It calls the functions of 1,500 generated
modules here and in V8 and compares the results, does the same with 4,000 modules made for the compilers (on x86-64, 1,000 of them
with machine code that checks itself, with and without the processor's extensions), compiles and runs 300,000 damaged modules, and
compares which of 2,000 damaged modules are valid with `wasm-tools`.

With `COMPILE=1` before them, `tests/spec.sh`, `tests/wasi.sh`, `tests/wasi-suite.sh` and `tests/slow.sh` run everything as machine
code, with the same results. `tests/fuzz.sh` always does both.

`tests/shapes.sh [seed]` runs 300 other generated modules, which are made for the machine code: values in many registers where
ways come together, loops with calls and instructions for the interpreter, long functions. They run interpreted, as machine code,
interrupted every few branches, and with checks at run time of what the arm64 compiler takes for granted, and all that is
compared with V8.

`tests/attack.sh [from] [count]` runs modules that were made to get out of their memory, see tests/attack/README.md. It compares
the same ways and V8, with 250 generated modules of each of four kinds.

On an x86-64 Linux machine with Nix, the same scripts test the machine code for arm64 in qemu:

```bash
nix-shell tests/arm64.nix --run 'tests/native.sh; COMPILE=1 tests/spec.sh; tests/fuzz.sh; tests/shapes.sh; tests/attack.sh; COMPILE=1 tests/slow.sh'
```

`tests/slow.sh` runs small modules that are made to take long, and checks that a time limit of 2 seconds stops them.

## Speed and memory

Processor time and the most memory of a whole run, the least of 4 runs, on an Apple M1 Max with macOS 27.2 on 2026-12-28.
Other programs kept the machine busy: the load average was 57 to 107 on 10 cores. wazero is 1.12.0; wasmtime is 52.0.1 with its cache
off. "Native" is the same C compiled by clang.

| Program | blood-wasm, interpreter | blood-wasm, compiler | wazero, interpreter | wazero, compiler | wasmtime | native |
|---|---|---|---|---|---|---|
| Recursive calls | 313 ms, 3 MB | 73 ms, 3 MB | 2250 ms, 89 MB | 62 ms, 55 MB | 69 ms, 21 MB | 31 ms, 2 MB |
| Prime sieve | 342 ms, 4 MB | 105 ms, 4 MB | 2046 ms, 49 MB | 80 ms, 55 MB | 59 ms, 22 MB | 29 ms, 3 MB |
| Matrix product, doubles | 290 ms, 3 MB | 53 ms, 3 MB | 1993 ms, 49 MB | 54 ms, 55 MB | 50 ms, 21 MB | 24 ms, 2 MB |
| SHA-256 | 321 ms, 3 MB | 34 ms, 3 MB | 2000 ms, 49 MB | 45 ms, 55 MB | 47 ms, 19 MB | 19 ms, 2 MB |
| SQLite: 10,000 inserts and a join | 735 ms, 8 MB | 90 ms, 16 MB | 3198 ms, 100 MB | 497 ms, 96 MB | 842 ms, 92 MB | 19 ms, 4 MB |

Each figure includes loading the module. This is what loading takes alone:

| Module | blood-wasm, interpreter | blood-wasm, compiler | wazero, interpreter | wazero, compiler | wasmtime |
|---|---|---|---|---|---|
| Empty | 3 ms, 2 MB | 3 ms, 2 MB | 5 ms, 6 MB | 5 ms, 7 MB | 8 ms, 11 MB |
| The first four programs, 23 KB | 3 ms, 3 MB | 4 ms, 3 MB | 14 ms, 49 MB | 25 ms, 55 MB | 34 ms, 21 MB |
| SQLite, 1 MB | 13 ms, 6 MB | 25 ms, 13 MB | 60 ms, 81 MB | 456 ms, 96 MB | 860 ms, 90 MB |
| gofmt, 4.8 MB | 44 ms, 30 MB | 68 ms, 52 MB | 149 ms, 132 MB | 1298 ms, 93 MB | 2515 ms, 182 MB |

After loading, SQLite takes 65 ms with the compiler, 722 ms with the interpreter and about 41 ms with wazero's compiler.
`tests/speed/speed.py` repeats the measurement. It needs zig and wat2wasm, and `SQLITE` set to a folder with `sqlite3.c`.

## License

[MIT](LICENSE)
