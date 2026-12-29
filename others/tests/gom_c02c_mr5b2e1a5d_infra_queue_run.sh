#!/usr/bin/env bash
set -eu
G=$(bash tools/godot/resolve_godot43.sh --check)
d=$(realpath "$1")
name=$2
n=$3
shift 3
export XDG_DATA_HOME="$d/$name-data" XDG_CONFIG_HOME="$d/$name-conf" XDG_CACHE_HOME="$d/$name-cache"
p=others/tests/gom_c02c_mr5b2e1a5d_infra_queue
test ! -e "$d/$name.jsonl"
time "$G" --headless --script ${p}_run.gd -- "$d/$name.jsonl" "$n" --mr5b2a=relay_v1 --mr5b2b=auto_v1 --mr5b2c=guard_v1 --mr5bb=background_v1 --mr5bb-factor=0.025 --mr5b2e1a2=reposition_v1 --mr5b2e1a5=infra8 "$@" >"$d/$name.log" 2>&1
grep "autonomy PASS $((119+n))" "$d/$name.log"
if grep ERROR "$d/$name.log"; then exit 1; fi
