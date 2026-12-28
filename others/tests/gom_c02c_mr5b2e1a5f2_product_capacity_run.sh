#!/usr/bin/env bash
set -eu
G=$(bash tools/godot/resolve_godot43.sh --check)
base_dir=$(realpath "$1")
src_dir=$(realpath "$2")
run_id="$3"
count="$4"
shift 4

run_dir="$base_dir/$run_id"
if [ -e "$run_dir" ]; then
  echo "run_dir already exists: $run_dir" >&2
  exit 2
fi
mkdir -p "$run_dir/data" "$run_dir/conf" "$run_dir/cache"
export XDG_DATA_HOME="$run_dir/data"
export XDG_CONFIG_HOME="$run_dir/conf"
export XDG_CACHE_HOME="$run_dir/cache"

runner="others/tests/gom_c02c_mr5b2e1a5f2_product_capacity_run.gd"
if [[ " $* " == *" --infra-light "* ]]; then
  runner="others/tests/gom_c02c_mr5b2e1a5f2_product_capacity_light.gd"
fi

gver=$("$G" --version)
gsha=$(sha256sum "$G" | awk '{print $1}')
t0=$(date +%s%3N)
rss_kb="null"
set +e
if command -v /usr/bin/time >/dev/null 2>&1; then
  (cd "$src_dir" && /usr/bin/time -v -o "$run_dir/time.txt" "$G" --headless --script "$runner" -- "$run_dir/$run_id.jsonl" "$count" \
    --mr5b2a=relay_v1 --mr5b2b=auto_v1 --mr5b2c=guard_v1 --mr5bb=background_v1 \
    --mr5bb-factor=0.025 --mr5b2e1a2=reposition_v1 --mr5b2e1a5=infra8 "$@") >"$run_dir/$run_id.log" 2>&1
  rc=$?
  rss_val=$(awk -F': ' '/Maximum resident set size/{print $2}' "$run_dir/time.txt" 2>/dev/null | tr -d '[:space:]' || true)
  if [ -n "$rss_val" ]; then rss_kb="$rss_val"; fi
else
  (cd "$src_dir" && "$G" --headless --script "$runner" -- "$run_dir/$run_id.jsonl" "$count" \
    --mr5b2a=relay_v1 --mr5b2b=auto_v1 --mr5b2c=guard_v1 --mr5bb=background_v1 \
    --mr5bb-factor=0.025 --mr5b2e1a2=reposition_v1 --mr5b2e1a5=infra8 "$@") >"$run_dir/$run_id.log" 2>&1
  rc=$?
fi
set -e
t1=$(date +%s%3N)
wall_ms=$((t1 - t0))

pass_day=""
if grep -q "autonomy PASS $((119 + count))" "$run_dir/$run_id.log"; then
  pass_day=$((119 + count))
fi
err_cnt=$(grep -c "ERROR" "$run_dir/$run_id.log" || true)
j_sz=$(stat -c%s "$run_dir/$run_id.jsonl" 2>/dev/null || echo 0)
j_sha=$(sha256sum "$run_dir/$run_id.jsonl" 2>/dev/null | awk '{print $1}' || echo "")
l_sz=$(stat -c%s "$run_dir/$run_id.log" 2>/dev/null || echo 0)
l_sha=$(sha256sum "$run_dir/$run_id.log" 2>/dev/null | awk '{print $1}' || echo "")
csv18_sha=$(sha256sum "$src_dir/data/economy_v1/mr/infra_goods_18.csv" 2>/dev/null | awk '{print $1}' || echo "")
road_sha=$(sha256sum "$src_dir/data/economy_v1/mr/infra_road_levels.csv" 2>/dev/null | awk '{print $1}' || echo "")

cat >"$run_dir/meta.json" <<EOF
{
  "run_id": "$run_id",
  "target_code_sha": "$(git -C "$src_dir" rev-parse HEAD 2>/dev/null || echo unknown)",
  "godot_version": "$gver",
  "godot_binary_sha256": "$gsha",
  "infra_goods_18_sha256": "$csv18_sha",
  "infra_road_levels_sha256": "$road_sha",
  "seed": 40401,
  "initial_day": 119,
  "updates": $count,
  "runner": "$runner",
  "args": $(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@"),
  "exit_code": $rc,
  "pass_day": ${pass_day:-null},
  "error_count": $err_cnt,
  "wall_ms": $wall_ms,
  "peak_rss_kb": $rss_kb,
  "raw_jsonl": {"path": "$run_id.jsonl", "size_bytes": $j_sz, "sha256": "$j_sha"},
  "run_log": {"path": "$run_id.log", "size_bytes": $l_sz, "sha256": "$l_sha"}
}
EOF

echo "DONE $run_id rc=$rc pass_day=${pass_day:-NONE} err=$err_cnt wall_ms=$wall_ms peak_rss_kb=$rss_kb jsonl_bytes=$j_sz sha=${j_sha:0:16}"
if [ "$rc" -ne 0 ] || [ -z "$pass_day" ] || [ "$err_cnt" -ne 0 ]; then
  cat "$run_dir/$run_id.log" | tail -n 30 >&2
  exit 1
fi
