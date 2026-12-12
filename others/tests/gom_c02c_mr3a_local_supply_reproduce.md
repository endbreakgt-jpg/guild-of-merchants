# MR-3a 地元供給・外部調達整合の再現

Linux x86_64、Godot 4.3.stable.official.77dcf97d8、Python 3.12。ルートから実行する。
初回のクラスキャッシュとMAPの用意は [MR-3再現手順](gom_c02c_mr3_regional_price_reproduce.md) と共通。
Godot 4.3で既存CSVの全インポートが途中終了する場合は同手順のMAP単独importを利用する。
試験原本はGit外の作業領域を指定する。既存MR-3原本の対応は [結果](gom_c02c_mr3a_local_supply_summary.txt) を参照。

~~~bash
set -euo pipefail
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OUT=$(mktemp -d)
OLD=/absolute/path/to/mr3-work
T=others/tests
P=$T/gom_c02c_mr3a_local_supply
SRC=$(git rev-parse HEAD)
game() {
    local tag=$1 file=$2
    shift 2
    XDG_DATA_HOME=$(mktemp -d "$OUT/data.XXXXXX") /usr/bin/time -f '%e %M' -o "$OUT/$tag.time" \
        "$G" --headless --path . --script "res://$file.gd" -- "$@" >"$OUT/$tag.log" 2>&1
    if grep -E 'SCRIPT ERROR|Assertion failed|ERROR:' "$OUT/$tag.log"; then exit 1; fi
    tail -4 "$OUT/$tag.log"
}
"$G" --version
for f in "$T"/gom_c02c_mr{0,1,2,3}_*cases.gd; do
    game "$(basename "$f")" "${f%.gd}"
done
game physical "${P}_test"
game atomic "${P}_cases"
for action in write resume; do
    game "$action" "${P}_run" "$action" "$OUT/day123.json"
done
diff <(grep -E '^(checkpoint|next RNG)' "$OUT/write.log") <(grep -E '^(checkpoint|next RNG)' "$OUT/resume.log")
for level in full off; do
    game "$level" "${P}_run" 8 "$level" "$OUT/$level.jsonl" "$SRC"
done
python3 "${P}_check.py" "$OUT/full.jsonl" "$OLD/full8-final.jsonl" "$OUT/short" "$OUT/off.jsonl"
~~~

[MR-3](gom_c02c_mr3_regional_price_reproduce.md) のfull8相当が無ければ旧runnerを同一ツリーで8日だけ実行する。
B01は既存D-3a原本と比較する。MR3の120日原本が無ければB02のためだけに旧市場120日を再走行しない。
その場合は短期直接比較と登録済み集計を利用し、以下の全日比較は未実施と記録する。

~~~bash
D=$T/gom_c02c_d3a_game
sha256sum "$OLD/b01-current.jsonl" "$OLD/b02.jsonl"
game b01 "${D}_run" floor_v1 120 play core quiet "$OUT/b01.jsonl" "$SRC"
python3 "${D}_check.py" compare "$OLD/b01-current.jsonl" "$OUT/b01.jsonl"
python3 "${D}_check.py" verify "$OUT/b01.jsonl" >"$OUT/b01-audit.json"
game b02 "${P}_run" 120 full "$OUT/b02.jsonl" "$SRC"
python3 "${P}_check.py" "$OUT/b02.jsonl" "$OLD/b02.jsonl" "$OUT/result"
sha256sum "$OUT/"*.jsonl
~~~

実測はPython subprocessとresource.getrusageによる起動から終了までの秒・子プロセス最大RSS（KiB）。
ヘッダに実行SHA、footerに経過時間を含むため再走行では原本hashが変わる。検算はassert有効で行う。
途中停止した原本やfooter無しを混ぜない。観測のみの期間はDay120〜239、保存比較はDay124〜127。

## 観測列

- schema6は日終の追加保護がある商品に限り保護総量を記録。sourcesは候補変更時の暫定種別・都市・L、最終種別・都市・日数。日数は保存時の型を保つため文字列。変更なしは従来候補と同じ。
- 観測schema1のbalancesは旧MR1。external.protectionを優先した残りを整数化する。forecastはL、W、調整済み加工日量、通常希望、累積不足、初期free使用、地元産使用、raw、発注点、小口純不足、同じ既存OPENを起点としたMR3希望整数、初回不足日。offersの買い追加列は小口、最終種別・都市・距離、MR3対照希望整数、口座単独上限。
- simulation.traceは開始・終了（両端含む予測日差）、段階、商品または生産ID、用途、値。0〜4は定格請求・用途確定・入荷・初期free・生産からの配分。5/6は基礎/加工の設備と投入可能率。modelの定格×投入可能率で使用原料を算出。実在庫と別に検算する。
- audit.jsonのold/newは各系列、controlは当日の新系列既存OPENから旧式を一度評価。capは個数×積載容量、distinct_pid_daysは地域内同品を日別に一度だけ数える。overlapは同一最寄売り手に集まる注文が売り上限を超える都市商品日。outside_onlyは都市所在州外にしか売りがない件数。lost_actualは需要のある都市商品で現物候補が消えた延べ数。口座は単独試算、重複分を資金確保しない。
- chain.csvのactualは期間内実績、nextは各日終から翌日への予測（最終日は翌実績なし）。同日付比較はauditのmatched/real/absolute_errorにDay121〜239だけを集計する。input_order_togetherは完成品買いと同都市の対応原料買いの併存。全表で同一在庫や注文の連日掲載を含む。

## 旧schemaの短期照合

同じクラスキャッシュ・データを用意した基準9ea897aと候補に
[互換probe](gom_c02c_mr3a_local_supply_compat.gd)を同じパスへ置き、
各ツリーのルートで上の関数を使い `game compat "${P}_compat"` を実行する。
ログのcompat行を比較する。今回の基準は候補の隔離コピーに9ea897aの変更前3スクリプトを戻し、
新規local_supply.gdを除いたもの。Day119/120/121のチェックポイント全体と次乱数を比較した。
