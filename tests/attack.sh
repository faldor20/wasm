#!/usr/bin/env bash
# Modules that try to get out of their memory, or to make machine code do something else than the interpreter: those of
# tests/attack/cases and findings, and generated ones (tests/attack/gen). As tests/shapes.sh does, it compares what they do
# interpreted, as machine code, as machine code that looks whether what the compiler took for granted holds, and in V8.
# findings/nan_minmax.wat is left out: WebAssembly leaves open which NaN those give. This needs wasm-tools, python3 and node.
# Everything it makes is in build/attack.
#
#   tests/attack.sh [FROM] [COUNT]     COUNT seeds from FROM on, for each of the four generators; there are 250
set -euo pipefail
cd "$(dirname "$0")/.."
blood=${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}
from=${1:-0} count=${2:-250} out=$PWD/build/attack failed=0
rm -rf "$out"; mkdir -p "$out"/{made,wat,source}
cp -r wasm native fuzz "$out/source/"
rm -f "$out"/source/*/*_tests.blood
echo 'Workspace { members: ["wasm", "native", "fuzz"], toolchain: "0.0.30" }' >"$out/source/workspace.blood"
sed -i.bak 's/^priv const CHECKED: bool = false$/priv const CHECKED: bool = true/' "$out/source/wasm/arm64.blood"
grep -q '^priv const CHECKED: bool = true$' "$out/source/wasm/arm64.blood"
"$blood" build fuzz.main ${TARGET:+--target "$TARGET"} -o "$out/fuzz" & a=$!
(cd "$out/source" && "$blood" build fuzz.main ${TARGET:+--target "$TARGET"} -o "$out/fuzz-checked") & b=$!
wait $a; wait $b

cp tests/attack/cases/*.wat tests/attack/findings/*.wat "$out/wat/"; rm "$out/wat/nan_minmax.wat"
jobs=()
for name in attack jval mvrand narrowstress; do python3 tests/attack/gen/many.py $name "$from" $((from + count)) "$out/wat" & jobs+=($!); done
for j in "${jobs[@]}"; do wait "$j"; done
(cd "$out/made" && mkdir dyn && python3 "$OLDPWD/tests/attack/gen/dynarith.py" >/dev/null)
find "$out/wat" -name '*.wat' | xargs -P 4 -n 100 sh -c 'for f; do wasm-tools parse "$f" -o "$0/$(basename "$f" .wat).wasm" || exit 255; done' "$out/made"
find "$out/made" -name '*.wat' | xargs -r -n 1 sh -c 'wasm-tools parse "$0" -o "${0%.wat}.wasm"'

# In four parts at once. A part goes through the ways one after the other.
find "$out/made" -name '*.wasm' | sort >"$out/list"
part() {
    awk "NR % 4 == $1" "$out/list" >"$out/list.$1"
    ${RUN:-} "$out/fuzz" run "$out/list.$1" >"$out/interpreted.$1" || echo "crashed" >>"$out/interpreted.$1"
    ${RUN:-} "$out/fuzz" --compile run "$out/list.$1" >"$out/compiled.$1" || echo "crashed" >>"$out/compiled.$1"
    ${RUN:-} "$out/fuzz-checked" --has 2147483679 --fuel 9 run "$out/list.$1" >"$out/checked.$1" || echo "crashed" >>"$out/checked.$1"
    # For an x86-64 processor without extensions.
    ${RUN:-} "$out/fuzz-checked" --has 2147483648 run "$out/list.$1" >"$out/plain.$1" || echo "crashed" >>"$out/plain.$1"
    node tests/fuzz/run.mjs "$out/list.$1" >"$out/v8.$1"
}
for k in 0 1 2 3; do part $k & done
wait
# V8 has one name for two of the traps.
for way in interpreted compiled checked plain v8; do cat "$out"/$way.[0-3] | sed 's/ conversion$/ overflow/' >"$out/$way"; done
for way in compiled checked plain v8; do
    if diff "$out/interpreted" "$out/$way" >"$out/$way.diff"; then echo "ok: $way"; else echo "FAILED: $way, see $out/$way.diff"; failed=1; fi
done
echo "$(wc -l <"$out/list") modules, $(grep -c '^  [0-9]' "$out/interpreted") calls; $(grep -c 'no machine code\|long' "$out/compiled" || true) not compiled or too long"
exit $failed
