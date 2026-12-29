#!/usr/bin/env bash
set -eu
G=$(bash tools/godot/resolve_godot43.sh --check)
script=others/tests/gom_c02c_mr5b2e1a2_carrier_position_config.gd
cp "$script" "$1/$script"
cd "$1"
d=$2
n=0
reject() {
    n=$((n+1))
    export XDG_DATA_HOME="$d/$n-data" XDG_CACHE_HOME="$d/$n-cache" XDG_CONFIG_HOME="$d/$n-config"
    timeout 30 "$G" --headless --script "$script" -- "$@" >"$d/reject$n.log" 2>&1
    grep 'REJECT PASS' "$d/reject$n.log"
    ! grep -q ERROR "$d/reject$n.log"
}
base=(--mr5bb=background_v1 --mr5bb-factor=0.025 --mr5b2a=relay_v1 --mr5b2b=auto_v1 --mr5b2c=guard_v1)
flag=--mr5b2e1a2=both_v1
reject "${base[@]}" --mr5b2e1a2=unknown
reject "${base[@]}" "$flag" --mr5b2e1a2=off
reject "${base[@]}" --mr5b2e1a2
reject "${base[@]}" "$flag" --mr5bbb1=rt01_v1
reject "${base[@]}" "$flag" --mr5bbb2=ale_v1
reject "${base[@]}" "$flag" --mr5a=profit_v1
for i in 0 1 2 3 4; do
    args=("${base[@]}")
    unset 'args[i]'
    reject "${args[@]}" "$flag"
done
