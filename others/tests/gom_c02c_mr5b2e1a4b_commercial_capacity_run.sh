set -eu
d=$(realpath "$1")
z=others/tests/gom_c02c_mr5b2e1a4b_commercial_capacity
b=others/tests/gom_c02c_mr5b2e1b1_tool_supply
test ! -e "$d/snap.jsonl"
test ! -d "$d/view"
cp -a "$d/r" "$d/view"
python3 -B ${z}_inject.py "$d/view"
if ! test -s "$d/plain.jsonl"; then bash ${b}_run.sh "$d" "$d/r" plain 8; fi
bash ${b}_run.sh "$d" "$d/view" short100 8
export PYTHONPATH=others/tests
python3 -B -c 'from gom_c02c_mr5b2e1a2_carrier_position_check import *;d=Path(sys.argv[1]);compare(d/"plain.jsonl",d/"short100.jsonl",8)' "$d"
test "$(wc -l < "$d/short100.jsonl.view")" -ge 72
bash ${b}_run.sh "$d" "$d/view" snap 60
python3 -B -c 'from gom_c02c_mr5b2e1a2_carrier_position_check import *;d=Path(sys.argv[1]);compare(d/"R1.jsonl",d/"snap.jsonl",60);check(d/"snap.jsonl",60,MODES[1])' "$d"
