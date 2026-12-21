#!/usr/bin/env bash
set -eu
G=$(bash tools/godot/resolve_godot43.sh --check)
d=$(realpath "$1")
cd "$2"
export XDG_DATA_HOME="$d/$3-data" XDG_CONFIG_HOME="$d/$3-conf" XDG_CACHE_HOME="$d/$3-cache"
label=$3
count=$4
shift 4
runner=others/tests/gom_c02c_mr5b2e1a2_carrier_position_run.gd
if [[ " $* " == *" --infra-light "* ]]; then runner=others/tests/gom_c02c_mr5b2e1a5a_infra_light.gd; fi
time "$G" --headless --script "$runner" -- "$d/$label.jsonl" "$count" --mr5b2a=relay_v1 --mr5b2b=auto_v1 --mr5b2c=guard_v1 --mr5bb=background_v1 --mr5bb-factor=0.025 --mr5b2e1a2=reposition_v1 "$@" >"$d/$label.log" 2>&1
grep 'autonomy PASS' "$d/$label.log"
if grep ERROR "$d/$label.log"; then exit 1; fi
