# MR-5b-Bb-1 再現・集計

Godot 4.3 stable Linux。リポジトリ直下、GODOT は実行ファイルの絶対パス。試遊は次の指定で開始する。

```bash
"$GODOT" --path . res://scenes/mr4_sandbox.tscn -- --mr5a=carrier_v1 --mr5bb=background_v1 --mr5bb-factor=0.025 --mr5bbb1=rt01_v1
```

Day119初期、seed40401。以下は原本のない環境での直列再現。旧原本がある場合は検算済みの同一条件・同一列を再利用する。生ログは登録しない。エディタの初回インポートを済ませておく。

```bash
set -eu
d=$(mktemp -d)
r=others/tests/gom_c02c_mr5b1_carrier
q=others/tests/gom_c02c_mr5bbb1_road_shock
s=$(git rev-parse HEAD)
run_case() {
    name=$1
    shift
    export XDG_DATA_HOME="$d/$name-data" XDG_CONFIG_HOME="$d/$name-conf" XDG_CACHE_HOME="$d/$name-cache"
    /usr/bin/time -f '%x %e %M' "$GODOT" --headless --path . --script "$@" >"$d/$name.log" 2>&1
    tail -5 "$d/$name.log"
    if grep -E 'SCRIPT ERROR|^ERROR:' "$d/$name.log"; then exit 1; fi
}
carrier_case() {
    id=$1 mode=$2 days=$3
    shift 3
    run_case "$id" "${r}_run.gd" -- "$mode" "$days" "$d/$id.jsonl" "$s" "$@"
    sha256sum "$d/$id.jsonl"
    wc -c "$d/$id.jsonl"
}
bg=--mr5bb=background_v1
scale=--mr5bb-factor=0.025
shock=--mr5bbb1=rt01_v1
carrier_case S0 D 45 "$bg" "$scale" --road-audit
carrier_case S1 D 45 "$bg" "$scale" --road-audit "$shock"
for id in S0 S1; do
    python3 -B "${r}_check.py" "$d/$id.jsonl" "$d/verified" 45
done
python3 -B "${q}_report.py" "$d" "$d/tables"
carrier_case fast fastD 26 "$bg" "$scale" --road-audit "$shock"
run_case off others/tests/gom_c02c_mr5ap_performance_run.gd -- A 10 "$d/off.jsonl" "$s"
carrier_case DL fastD 8
carrier_case DLB fastD 8 "$bg"
run_case ui "${q}_ui.gd" -- "$shock" "$scale"
grep 'UI PASS' "$d/ui.log"
run_case cargo "${q}_cargo.gd" -- "$scale"
grep "cargo PASS" "$d/cargo.log"
# PERF は MR-5a-P new-A.jsonl、BB は MR-5b-B DL.jsonl と DLB.jsonl の保管先
python3 -B "${q}_regression.py" "$d" "$PERF" "$BB"
```

## 判定と列

- carrier_check は物量、FIFO、全口座、用途保護、予約・精算、背景優先配分、ETA、次乱数を再演。report は原本SHAを確認し、road_shock_check で全点最短日数・開放隣接・既知供給元lead（距離＋1）・構造指紋の切替と復帰・出発日を照合。regression は短期比較と負例。旧原本なしでは最後の比較は省略し未実施扱い。
- before / closed / after は両条件とも Day134 と144で分割。移動・player行動・背景出荷は119〜163、NPC行動は120開始。Day164のNPC新規出発は監査のみ。採択状態・実到着・NPC会計は120〜164（14/10/21観測）、player会計は119〜163。日別表の期間外セルは集計対象なし。NPC朝処理と前日playerのイベントを同じ日とみなさない。
- phase / daily は全国合計。city は24都市、local は3都市の日計。期間中の在庫・残高・注文残などは日別値の和。samples は採択数。buy は買注文残数量、need は用途別買残（実消費不足の代用指標）、use は充足係数換算消費。age / orders は平均買残年齢、lifetime / ended は観測した終了注文の平均寿命。期末未終了は除外。visits は空荷を含む商人到着、cargo_arrived は積荷通過量で販売・消費とは別。
- product は3都市の期間合計。reference / ref_count、ask / asks、bid / bids、lead / bids、spread / pairs で平均。spread は同日自都市askに対する相手都市の用途平均bid差。src は供給元別件数。road / daily_road は路線・主体別で未掲載は0、BGは出荷明細単位。movement の via4 は同一商人が両端間をHighmoor経由で連続移動した第2区間。意図は推定しない。
- people / daily_people の income は現金とFIFO残原価の増減、cash / cost は最終残高。sell_orders_filled は商人仕入、buy_orders_filled は商人売却。positive / post はPR82のPilton圏往復採算候補数（朝 / NPC後）、閉鎖辺を除外。trace / opportunity はPR82再現手順の実商機定義。出発時に目的地へ入金した旅費と税・道路料を反映。出発日で分類し到着時・後日売却まで追跡。
- performance は advance のμ秒。監査用の内部記録を含み、player行動・外側の指紋化・JSON出力を除く。p95は昇順切上げ。boundary は134・144の2件。scans はNPC・委託到着・背景の局所都市投影数、projected_days は日次都市投影日数合計。起動・書出し込みの秒と最大RSS KiBは進捗参照。
