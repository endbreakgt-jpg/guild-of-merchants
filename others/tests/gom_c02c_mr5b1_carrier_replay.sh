#!/usr/bin/env bash
# Serial only. Pass one or more labels as arguments, e.g. area mixed CL.
set -eu
: "${G:?absolute Godot 4.3 binary}" "${F:?absolute output path}"
mkdir -p "$F"
T=others/tests
M=$T/gom_c02c_mr4_player_trade
P=$T/gom_c02c_mr5a_profit_npc
Q=$T/gom_c02c_mr5b1_carrier
R=$T/gom_c02c_mr5ap_performance
root=$PWD
export PYTHONDONTWRITEBYTECODE=1 XDG_CONFIG_HOME=$F/config XDG_CACHE_HOME=$F/cache
game() {
    XDG_DATA_HOME="$F/$name-xdg" python3 - "$F/$name" "$G" --headless "$@" <<'PY'
import os,resource,subprocess,sys,time
path=sys.argv[1]
start=time.monotonic()
with open(path+'.log','w') as output:
    code=subprocess.call(sys.argv[2:],stdout=output,stderr=output)
with open(path+'.time','w') as f:
    print(code,round(time.monotonic()-start,3),resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss,file=f)
sys.exit(code)
PY
    if [ "$name" != world ] && grep 'ERROR:' "$F/$name.log"; then exit 1; fi
}
run() {
    game --script "$1.gd" -- "$2" "$3" "$F/$name.jsonl" "$src"
    tail -1 "$F/$name.jsonl" | grep '"complete":true'
}
for name in "$@"; do
    cd "$root"
    if [[ $name == ref-* ]]; then cd "${BASE:?path to PR75 worktree}"; fi
    src=$(git rev-parse HEAD)
    case "$name" in
        area) game --script "${Q}_cases.gd";;
        mixed) game --script "${Q}_atomic.gd";;
        CL|DL) run "${Q}_run" "${name%L}" 120;;
        audit-*) run "${Q}_run" "${name#audit-}" 10;;
        ref-long|post-long) run "${R}_run" D 35;;
        ref-off|ref-profit_v1|post-off|post-profit_v1)
            game --script "${R}_chain.gd" -- "${name#*-}" "$F/$name.jsonl" "$src";;
        ref-A|post-[ABCD]) run "${R}_run" "${name#*-}" 10;;
        load35) run "${Q}_perf" D 35;;
        pure|ui) game --script "${Q}_ui.gd" -- "$name" "$F/$name.jsonl" "$src";;
        layout|ledger|guide) game --script "${T}/gom_c02c_mr4a_playtest_ui_$name.gd";;
        d3a-start|d3a-ui) game --script "${T}/gom_c02c_d3a_${name#d3a-}_cases.gd";;
        oldnpc) game --script "${P}_cases.gd" -- A08;;
        cli) game --quit-after 12 scenes/mr4_sandbox.tscn -- --mr5a=carrier_v1;;
        world) game --quit-after 10 scenes/world.tscn;;
        oldA) run "${M}_run" A 120;;
        oldD) run "${P}_run" D 120;;
        *) echo "Unknown label $name" >&2; exit 2;;
    esac
done
