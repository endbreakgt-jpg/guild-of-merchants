#!/usr/bin/env bash
set -eu
G=$(bash tools/godot/resolve_godot43.sh --check)
out=$(mktemp -d /tmp/f2-local-XXXXXX)
export XDG_DATA_HOME="$out/data" XDG_CONFIG_HOME="$out/conf" XDG_CACHE_HOME="$out/cache"
p=others/tests/gom_c02c_mr5b2e1a5f2_product_capacity
args=(--mr5b2a=relay_v1 --mr5b2b=auto_v1 --mr5b2c=guard_v1 --mr5bb=background_v1 --mr5bb-factor=0.025 --mr5b2e1a2=reposition_v1 --mr5b2e1a5=infra8 --mr5b2e1a5d=i7 --mr5b2e1a5d3=dispatch --mr5b2e1a5e=goods18 --mr5b2e1a5f1=road10)
echo "$out"
"$G" --version
timeout 50 "$G" --headless --script "${p}_unit.gd" -- "${args[@]}" --mr5b2e1a5f2=product >"$out/test.log" 2>&1
cat "$out/test.log"
! grep -q ERROR "$out/test.log" || exit 1
grep -q 'F2 UNIT PASS' "$out/test.log"
python3 -B "${p}_check.py" "$out/data/trace.json"
for n in 10 11; do
    timeout 50 "$G" --headless --script "${p}_unit.gd" -- "${args[@]:0:n}" >"$out/legacy$n.log" 2>&1
    if grep -q ERROR "$out/legacy$n.log"; then cat "$out/legacy$n.log"; exit 1; fi
    grep 'legacy PASS' "$out/legacy$n.log"
done
for kind in run light; do
    "$G" --headless --check-only --script "${p}_$kind.gd" >"$out/$kind.log" 2>&1
    if grep -q ERROR "$out/$kind.log"; then cat "$out/$kind.log"; exit 1; fi
done
reject() {
    timeout 40 "$G" --headless --script others/tests/gom_c02c_mr5b2e1a5f1_road_level_fault.gd -- "$@" --expect-reject >"$out/reject-$i.log" 2>&1
    if grep -q ERROR "$out/reject-$i.log"; then exit 1; fi
    grep 'REJECT PASS' "$out/reject-$i.log"
    i=$((i+1))
}
i=0
flag=--mr5b2e1a5f2=product
for bad in --mr5b2e1a5f2 --mr5b2e1a5f2= --mr5b2e1a5f2=genre; do reject "${args[@]}" "$bad"; done
reject "${args[@]}" "$flag" "$flag"
for idx in 6 7 8 9 10; do
    subset=("${args[@]}")
    unset 'subset[idx]'
    reject "${subset[@]}" "$flag"
done
reject "${args[@]}" "$flag" --mr5b2e1a5d=i6
python3 -B others/tests/gom_c02c_mr5b2e1a5f1_road_level_check.py --self-test
