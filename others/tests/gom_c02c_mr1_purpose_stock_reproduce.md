# MR-1 検証の再現

[検証票](gom_phase4c02c_mr1_purpose_stock_test_2026-12-10.txt) · [結果](gom_c02c_mr1_purpose_stock_summary.txt) · [進捗](gom_c02c_mr1_purpose_stock_work_progress.txt)

PR #67のプロジェクトルートで実行します。Godot 4.3.stable.official.77dcf97d8、Linux x86_64、Python 3.11以上。各プロセスはXDG_DATA_HOMEを分離します。初回のアセット準備は [D-3aのインポート手順](gom_c02c_d3a_game_reproduce.md) を参照してください。基準treeから原本を作る場合はそちらにもインポートが必要です。

~~~bash
set -euo pipefail
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OUT=$(mktemp -d)
BASE=ef1c8eadb1e075fc7a2014fd7de9445229530399
SOURCE=$(git rev-parse HEAD)
S=others/tests
R="res://$S/gom_c02c_mr1_purpose_stock_run.gd"
C="$S/gom_c02c_mr1_purpose_stock_check.py"
D="$S/gom_c02c_d3a_game_check.py"

runlog() {
    local tree=$1 label=$2
    shift 2
    local userdata
    userdata=$(mktemp -d "$OUT/user.XXXXXX")
    XDG_DATA_HOME="$userdata" "$G" --headless --path "$tree" "$@" > "$OUT/$label.log" 2>&1
    if rg 'SCRIPT ERROR|Parse Error|Assertion failed' "$OUT/$label.log"; then
        return 1
    fi
}
"$G" --version
~~~

## T1

~~~bash
runlog . legacy --quit-after 2
for fixture in gom_c02c_mr0_market_foundation_cases gom_c02c_d3a_start_cases \
    gom_c02c_d3b1_offer_cases gom_c02c_d3b1_delivery_cases gom_c02c_mr1_purpose_stock_cases; do
    runlog . "$fixture" --script "res://$S/$fixture.gd"
done
rg 'World ready| OK' "$OUT"/legacy.log "$OUT"/*cases.log

runlog . checkpoint-write --script "$R" -- write "$OUT/checkpoint.json"
runlog . checkpoint-resume --script "$R" -- resume "$OUT/checkpoint.json"
diff -u <(rg '^(checkpoint|next RNG)' "$OUT/checkpoint-write.log") \
    <(rg '^(checkpoint|next RNG)' "$OUT/checkpoint-resume.log")
runlog . observation-full --script "$R" -- 8 full "$OUT/observation-full.jsonl" "$SOURCE"
runlog . observation-off --script "$R" -- 8 off "$OUT/observation-off.jsonl" "$SOURCE"
python3 "$C" "$OUT/observation-full.jsonl" --compare-off "$OUT/observation-off.jsonl"
~~~

旧ver.2セーブの追加回帰は [D-3a再現手順](gom_c02c_d3a_game_reproduce.md) の実ファイル検証と同じです。旧原本を使う場合はSHA256を照合し、旧基準の移行digestと比較します。

## T2 B-01 旧sandbox代表120日

MR-0のB-02候補原本 SHA256 8e5cbe148ef5d69c37d83feb6410394658197ba56d68538fc1d1bc8936707c4c を再利用する場合は、下記の準備・基準runを省略し、B01_BASEにその原本の絶対パスを指定します。原本がなければ基準mainから同じ条件を作ります。

~~~bash
git worktree add --detach "$OUT/base" "$BASE"
runlog "$OUT/base" import-base --editor --import
B01_BASE="$OUT/baseline.jsonl"
runlog "$OUT/base" baseline --script "res://$S/gom_c02c_d3a_game_run.gd" -- \
    floor_v1 120 play core quiet "$B01_BASE" "$BASE"
~~~

~~~bash
runlog . mr-off --script "res://$S/gom_c02c_d3a_game_run.gd" -- \
    floor_v1 120 play core quiet "$OUT/mr-off.jsonl" "$SOURCE"
rg '^D-3a complete' "$OUT/mr-off.log"
python3 "$D" compare "$B01_BASE" "$OUT/mr-off.jsonl"
python3 "$D" verify "$OUT/mr-off.jsonl"
~~~

日次の資金・貨物・位置・物量・フロー・NPC納品および期末原価の照合は [MR-0再現手順](gom_c02c_mr0_market_foundation_reproduce.md) の追加比較を同じ2原本に使います。既定legacy 120日の結果はMR-0 B-01を参照。MR-1の新しい分岐はlegacyから到達せず、旧シーン起動と通常saveはT1で比較しました。

## T2 B-02 用途別在庫の隔離120日

~~~bash
runlog . isolated --script "$R" -- 120 full "$OUT/isolated.jsonl" "$SOURCE"
rg '^MR-1 measure complete 120 days' "$OUT/isolated.log"
python3 "$C" "$OUT/isolated.jsonl" --output "$OUT/report"
sha256sum "$OUT/"*.jsonl
wc -c "$OUT/"*.jsonl
~~~

集計には day 120〜239 の終値を使用し、Day119の開始は分母から除きます。小数数量・整数購入上限・容量換算・品目数は別指標です。保護で除かれた日次数量の合計は、累積で別の物資が何個流通したかを表しません。全在庫購入上限と全量保護対照は各日同じ物理在庫に対する比較です。

生JSONLはGitに登録しません。MR-1専用観測schema 1、試験checkpoint schema 3です。詳細ありの flows・balances・price はヘッダ列定義を使います。check.py は1日ずつ読み、物量・用途/保護・従来価格・資金・既存フローを照合して city.csv、city_product.csv、product.csv、regions.json を出力します。観測offの行は詳細を省略します。保存原本は既存の無損失float表現です。

## 追加レビュー 地元生産を控除しない保護の対照

既存B-02の詳細あり原本だけを使います。原本がない場合は未集計として引き継ぎます。

~~~bash
B02=/absolute/path/to/isolated.jsonl
printf '%s  %s\n' aebf5b905aef073ad7c3893bbac9256f9921ef3eb1abdd8af077456a13b1a672 "$B02" | sha256sum -c -
python3 others/tests/gom_c02c_mr1_purpose_stock_check.py "$B02" --without-supply
~~~

標準出力の `without_supply` が全国・Pilton圏の追加集計です。保護行の `without_supply` は用途確定控除後・供給控除前の翌日需要です。詳細あり原本の疎な保護行がない場合は0として扱います。小数・整数容量と丸め境界の扱いは結果文書に記録しています。
