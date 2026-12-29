#!/usr/bin/env bash
# Runs native/native_tests.blood for the processor that $TARGET names, with $RUN: `blood test` only builds for this machine.
# The tests are turned into functions of a program, in build/native. See tests/arm64.nix.
set -euo pipefail
cd "$(dirname "$0")/.."
blood=${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}
rm -rf build/native
mkdir -p build/native/program
cp -r wasm native build/native/
rm build/native/*/*_tests.blood
python3 - <<'P'
import re
s = open("native/native_tests.blood").read()
names = re.findall(r'(?m)^test "(.*)" \{$', s)
count = iter(range(len(names)))
s = re.sub(r'(?ms)^test ".*?" \{$(.*?)^\}$', lambda m: f"pub fn check_{next(count)}() -> bool needs {{ Machine }} {{{m[1]}    true\n}}", s)
s = s.replace("provide { std.Unsafe } { provide { Machine } {", "if true { if true {")
s = s.replace("{ return }", "{ return false }").replace("assert false", "return false")
s = re.sub(r"(?m)^( *)assert (.*)$", r"\1if !(\2) { return false }", s)
s = re.sub(r"\)\?$", ") catch { _ => return false }", s, flags=re.M)
open("build/native/native/checks.blood", "w").write(s)
runs = "".join(f'    if native.check_{i}() {{ std.sys.Stdio.eprintln("ok: {n}") }} else {{ std.sys.Stdio.eprintln("FAILED: {n}"); failed = 1 }}\n' for i, n in enumerate(names))
open("build/native/program/main.blood", "w").write(f"namespace program\n\npub fn main() -> u8 needs {{ std.sys.Stdio }} {{\n    let failed: u8 = 0\n    provide {{ std.Unsafe }} {{ provide {{ native.Machine }} {{\n{runs}    }} }}\n    failed\n}}\n")
open("build/native/program/package.blood", "w").write('Package { name: "program", version: "0.1.0", entry: "program.main", caps: [.Stdio], ffi: Ffi {}, deps: [Dep { name: "native", caps: [], allow_ffi: true }] }\n')
open("build/native/workspace.blood", "w").write('Workspace { members: ["wasm", "native", "program"], toolchain: "0.0.26" }\n')
P
cd build/native
"$blood" build program.main ${TARGET:+--target "$TARGET"} -o program/run
exec ${RUN:-} program/run
