set -eu
d=$(realpath "$1")
b=others/tests/gom_c02c_mr5b2e1b1_tool_supply
z=others/tests/gom_c02c_mr5b2e1a4a_bulk_network
test ! -e "$d/R1.jsonl"
test -s "$d/r/.godot/global_script_class_cache.cfg"
cp -a "$d/r" "$d/probe"
python3 -B ${b}_inject.py "$d/probe"
python3 -B ${z}_probe.py "$d/probe"
bash ${b}_run.sh "$d" "$d/r" plain 8
bash ${b}_run.sh "$d" "$d/probe" traced 8
PYTHONPATH=others/tests python3 -B -c 'from gom_c02c_mr5b2e1a2_carrier_position_check import *;d=Path(sys.argv[1]);compare(d/"plain.jsonl",d/"traced.jsonl",8)' "$d"
test "$(wc -l < "$d/traced.jsonl.board")" = 8
bash ${b}_run.sh "$d" "$d/probe" R1 60
python3 -B ${z%_mr5b*}_mr5b2e1a3_carrier_evaluation_audit.py "$d" R1
