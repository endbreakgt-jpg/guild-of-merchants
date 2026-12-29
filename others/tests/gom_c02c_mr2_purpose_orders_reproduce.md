# MR-2 検証の再現

[結果](gom_c02c_mr2_purpose_orders_summary.txt) · [進捗](gom_c02c_mr2_purpose_orders_work_progress.txt) · [検証手順](gom_phase4c02c_mr2_purpose_orders_test_2026-12-10.txt)

Godot 4.3.stable.official.77dcf97d8、Linux x86_64、Python 3.11以上、GNU time。PR #68のプロジェクトルートで実行します。初回のアセット準備は [D-3a手順](gom_c02c_d3a_game_reproduce.md) を参照してください。

~~~bash
set -euo pipefail
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OUT=$(mktemp -d)
SRC=$(git rev-parse HEAD)
BASE=a28309a7a6233252f19f49272b0604c3bf481ec7
S=others/tests
R="res://$S/gom_c02c_mr2_purpose_orders_run.gd"
C="$S/gom_c02c_mr2_purpose_orders_check.py"
D3="$S/gom_c02c_d3a_game_check.py"

runlog() {
    local tree=$1 label=$2
    shift 2
    local data
    data=$(mktemp -d "$OUT/user.XXXXXX")
    XDG_DATA_HOME="$data" /usr/bin/time -f 'elapsed=%e maxrss_kib=%M' -o "$OUT/$label.time" \
        "$G" --headless --path "$tree" "$@" > "$OUT/$label.log" 2>&1
    if rg 'SCRIPT ERROR|Parse Error|Assertion failed' "$OUT/$label.log"; then
        return 1
    fi
}
"$G" --version
~~~

## T1

~~~bash
runlog . legacy --quit-after 2
for name in gom_c02c_mr0_market_foundation_cases gom_c02c_d3a_start_cases \
    gom_c02c_mr1_purpose_stock_cases gom_c02c_d3b1_accept_cases gom_c02c_mr2_purpose_orders_cases; do
    runlog . "$name" --script "res://$S/$name.gd"
done
rg ' OK' "$OUT"/*cases.log

runlog . write --script "$R" -- write "$OUT/checkpoint.json"
runlog . resume --script "$R" -- resume "$OUT/checkpoint.json"
diff -u <(rg '^(checkpoint|next RNG)' "$OUT/write.log") <(rg '^(checkpoint|next RNG)' "$OUT/resume.log")
runlog . full8 --script "$R" -- 8 full "$OUT/full8.jsonl" "$SRC"
runlog . off8 --script "$R" -- 8 off "$OUT/off8.jsonl" "$SRC"
python3 "$C" "$OUT/full8.jsonl" --off "$OUT/off8.jsonl"
~~~

## B-01 旧MR off 120日

MR-1のB-01候補の原本SHA256は d55f70d1fce5934c179522803323c9b582339d2d55aa2c9080221c2cb606ecac です。利用できない場合は基準main a28309a7a6233252f19f49272b0604c3bf481ec7 をworktreeに展開し、同じ D-3a runnerを同条件で実行します。旧legacy120日はMR-0/1の確認範囲と変更箇所を照合します。

~~~bash
B01=/absolute/path/to/mr1-off.jsonl
printf '%s  %s\n' d55f70d1fce5934c179522803323c9b582339d2d55aa2c9080221c2cb606ecac "$B01" | sha256sum -c -
runlog . off120 --script "res://$S/gom_c02c_d3a_game_run.gd" -- floor_v1 120 play core quiet "$OUT/off120.jsonl" "$SRC"
rg '^D-3a complete' "$OUT/off120.log"
python3 "$D3" compare "$B01" "$OUT/off120.jsonl"
python3 "$D3" verify "$OUT/off120.jsonl"
~~~

B-01原本がない場合は、比較用のrunを次の操作で作ります。既存原本のハッシュ照合行を省き、`B01="$OUT/off-baseline.jsonl"` を使います。

~~~bash
git worktree add --detach "$OUT/base" "$BASE"
runlog "$OUT/base" import-base --editor --import
B01="$OUT/off-baseline.jsonl"
runlog "$OUT/base" off-baseline --script "res://$S/gom_c02c_d3a_game_run.gd" -- \
    floor_v1 120 play core quiet "$B01" "$BASE"
~~~

日次の資金・物量・貨物・位置・フロー・NPC納品と期末原価は [MR-0の追加照合](gom_c02c_mr0_market_foundation_reproduce.md) も同じ2原本に実行します。

## B-02 新モード隔離120日

MR-1 B-02の詳細あり原本（day120〜239）を基準に使用します。原本がない場合だけ、[MR-1再現手順](gom_c02c_mr1_purpose_stock_reproduce.md) に従って基準を再取得します。既存原本を使う場合は記録済みハッシュを照合します。再取得した場合は実行SHAと新ハッシュを記録し、下記のハッシュ照合行を省き、checkerに `--baseline-sha "$(sha256sum "$B02" | cut -d " " -f 1)"` を追加します。共通の開始・全日・期末の比較条件は同じです。

~~~bash
B02=/absolute/path/to/mr1-isolated.jsonl
printf '%s  %s\n' aebf5b905aef073ad7c3893bbac9256f9921ef3eb1abdd8af077456a13b1a672 "$B02" | sha256sum -c -
runlog . orders120 --script "$R" -- 120 full "$OUT/orders120.jsonl" "$SRC"
rg '^MR-1 measure complete 120 days' "$OUT/orders120.log"
python3 "$C" "$OUT/orders120.jsonl" --baseline "$B02" --output "$OUT/report" | tee "$OUT/audit.json"
sha256sum "$OUT/"*.jsonl
wc -c "$OUT/"*.jsonl
~~~

新モードは試験checkpoint schema4、原本はMR-1と同じ物量列に注文観測schema1を追加しています。再現用ファイルはすべてローカルのOUTに出力します。詳細なしは注文・用途内訳の観測行を省略し、経済状態と日次結果の指紋は維持します。x86_64 Linuxの実行時間・最大RSSはOUTのtimeファイルを参照してください。
