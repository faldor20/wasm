#!/usr/bin/env bash
# The modules of tests/shapes, each made for a fault that the compiler had, and generated ones (tests/fuzz/mixed.py): what
# they do interpreted, as machine code, as machine code that is interrupted every few branches, and as machine code that
# looks at run time whether what the compiler took for granted holds (CHECKED in wasm/arm64.blood, HAS_CHECKS in x64.blood).
# All are compared with V8.
# It needs wasm-tools, python3 and node. Everything it makes is in build/shapes.
#
#   tests/shapes.sh [SEED] [COUNT]     another seed gives other modules; there are 300
set -euo pipefail
cd "$(dirname "$0")/.."
blood=${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}
seed=${1:-0} count=${2:-300} out=$PWD/build/shapes failed=0
rm -rf "$out"; mkdir -p "$out"/{made,source}
cp -r wasm native fuzz "$out/source/"
rm -f "$out"/source/*/*_tests.blood
echo 'Workspace { members: ["wasm", "native", "fuzz"], toolchain: "0.0.30" }' >"$out/source/workspace.blood"
sed -i.bak 's/^priv const CHECKED: bool = false$/priv const CHECKED: bool = true/' "$out/source/wasm/arm64.blood"
grep -q '^priv const CHECKED: bool = true$' "$out/source/wasm/arm64.blood"
"$blood" build fuzz.main ${TARGET:+--target "$TARGET"} -o "$out/fuzz" & a=$!
(cd "$out/source" && "$blood" build fuzz.main ${TARGET:+--target "$TARGET"} -o "$out/fuzz-checked") & b=$!
wait $a; wait $b

for f in tests/shapes/*.wat; do wasm-tools parse "$f" -o "$out/made/0-$(basename "$f" .wat).wasm"; done
for n in 1000 9500 30000; do python3 tests/shapes/far.py $n | wasm-tools parse - -o "$out/made/0-far-$n.wasm"; done
seq $((seed * count + 1)) $((seed * count + count)) |
    xargs -P 4 -I{} sh -c 'python3 tests/fuzz/mixed.py "$1" | wasm-tools parse - -o "$0/$1.wasm"' "$out/made" {}

# In four parts at once. A part goes through the ways one after the other.
find "$out/made" -name '*.wasm' | sort >"$out/list"
part() {
    awk "NR % 4 == $1" "$out/list" >"$out/list.$1"
    ${RUN:-} "$out/fuzz" run "$out/list.$1" >"$out/interpreted.$1"
    ${RUN:-} "$out/fuzz" --compile run "$out/list.$1" >"$out/compiled.$1" || echo "crashed" >>"$out/compiled.$1"
    ${RUN:-} "$out/fuzz" --compile --fuel $((seed + 7)) run "$out/list.$1" >"$out/interrupted.$1" || echo "crashed" >>"$out/interrupted.$1"
    ${RUN:-} "$out/fuzz-checked" --has 2147483679 --fuel $((seed + 8)) run "$out/list.$1" >"$out/checked.$1" || echo "crashed" >>"$out/checked.$1"
    # V8 has one name for two of the traps.
    node tests/fuzz/run.mjs "$out/list.$1" | sed 's/ conversion$/ overflow/' >"$out/v8.$1"
}
for k in 0 1 2 3; do part $k & done
wait
for way in interpreted compiled interrupted checked v8; do cat "$out"/$way.[0-3] | sed 's/ conversion$/ overflow/' >"$out/$way"; done
for way in compiled interrupted checked v8; do
    if diff "$out/interpreted" "$out/$way" >"$out/$way.diff"; then echo "ok: $way"; else echo "FAILED: $way, see $out/$way.diff"; failed=1; fi
done
echo "$(wc -l <"$out/list") modules, $(grep -c '^  [0-9]' "$out/interpreted") calls, of which $(grep -cE '^  [0-9.]+ [a-z]+$' "$out/interpreted" || true) trap; $(grep -c 'no machine code\|long' "$out/compiled" || true) not compiled or too long"
exit $failed
