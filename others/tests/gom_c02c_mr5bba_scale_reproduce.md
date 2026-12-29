# MR-5b-Ba 試遊と検証

Godot 4.3、プロジェクト直下から起動。ログ・XDGは条件ごとに分離。通常保存は対象外。

~~~powershell
& $Godot --path . res://scenes/mr4_sandbox.tscn -- --mr5a=carrier_v1 --mr5bb=background_v1 --mr5bb-factor=0.025
~~~

基礎物流の表示で係数を確認。末尾の係数引数を外すと0.05。背景の明示がない場合はoff。係数の重複や未知値は起動エラー。変更時は再起動。

## 再現コマンド

Linux headless。GはGodot実行ファイル、Fは出力先の絶対パス。DL.jsonlとDLB.jsonlには前工程の検算済み原本を配置する。欠損時は対応項目を未取得とし、旧条件の120日再走は別判断。必要な条件だけ個別に実施。監査原本はリポジトリに含めない。

~~~bash
R=others/tests/gom_c02c_mr5b1_carrier
B=others/tests/gom_c02c_mr5bba_scale
P=others/tests/gom_c02c_mr5ap_performance
src=$(git rev-parse HEAD)
bg=--mr5bb=background_v1
half=--mr5bb-factor=0.025
mkdir -p "$F/verified" "$F/results"
run_scale() {
    local n=$1
    shift
    XDG_DATA_HOME="$F/$n-xdg" XDG_CONFIG_HOME="$F/$n-conf" XDG_CACHE_HOME="$F/$n-cache" \
        /usr/bin/time -f '%x %e %M' "$G" --headless --script "$@" > "$F/$n.log" 2>&1
}
run_scale cases ${B}_cases.gd -- "$half"
run_scale fast ${R}_run.gd -- fastD 10 "$F/fast.jsonl" "$src" "$bg" "$half"
run_scale audit ${R}_run.gd -- D 10 "$F/audit.jsonl" "$src" "$bg" "$half"
python3 ${R}_check.py "$F/audit.jsonl" "$F/verified" 10
python3 ${B}_mutations.py "$F/audit.jsonl"
python3 ${B}_fixture.py
run_scale DLshort ${R}_run.gd -- fastD 10 "$F/DLshort.jsonl" "$src"
run_scale default ${R}_run.gd -- fastD 10 "$F/default.jsonl" "$src" "$bg"
run_scale explicit ${R}_run.gd -- fastD 10 "$F/explicit.jsonl" "$src" "$bg" --mr5bb-factor=0.05
run_scale off ${P}_run.gd -- A 10 "$F/off.jsonl" "$src"
python3 ${P}_check.py "$F/new-A.jsonl" "$F/off.jsonl"
run_scale pure ${R}_ui.gd -- pure "$F/pure.jsonl" "$src" "$bg" "$half"
run_scale ui ${R}_ui.gd -- ui "$F/ui.jsonl" "$src" "$bg" "$half"
run_scale old35 ${R}_perf.gd -- D 35 "$F/old35.jsonl" "$src" "$bg"
run_scale new35 ${R}_perf.gd -- D 35 "$F/new35.jsonl" "$src" "$bg" "$half"
run_scale DLBa ${R}_run.gd -- D 120 "$F/DLBa.jsonl" "$src" "$bg" "$half"
for name in DL DLB DLBa; do
    python3 ${R}_check.py "$F/$name.jsonl" "$F/verified"
done
python3 ${R}_report.py "$F" "$F" "$F/results" --scale
python3 ${B}_trace.py "$F/results" "$F/DL.jsonl" "$F/DLB.jsonl" "$F/DLBa.jsonl"
python3 others/tests/gom_c02c_mr5bb_background_perf.py "$F" "$F/results"
python3 ${B}_validate.py "$F" "$F/results"
~~~

new-A.jsonlはMR5a-Pの既存A10原本。比較時は新旧の初期digest（性能版はinitial）、共通期間の全日digestと終了時次乱数を確認。fastとaudit、DLshortとDL、default・explicit・old35とDLB、new35とDLBa、pureとui（初期・末尾）を比較。処理時刻は除外。各runはPython monotonic・子プロセスru_maxrssで経過秒とKiBを記録。上記timeは再現時の代替。

## 集計定義

- DLは背景off、DLBは0.05、DLBaは0.025。全条件で遅延D、Day119から239まで120回更新。各フレームに前日のプレイヤー行動と当日の朝・NPC行動後が格納される。初期Day119を含む全期間とDay120〜149に出発を計画した行を抽出。cross149は後者のうち150日以降の到着予定。
- lines.csvの単位は計画中の商品。targetは都市・用途・商品・buy。observedは週報取得元の朝または現地最終訪問時点、receivedは受信日。旧原本では週報はmorning、訪問はNPC後にプレイヤー売買のchangesを反映して復元。新原本で公開観測のID・価格・数量に一致することを確認。出発直前は購入後、到着preは確定納品後のNPC行動前、postはNPC行動後。各時点のothersは同商品別用途。価格は税引前。実移動費fareは便の先頭行に一度。FIFOで購入日・都市・商品が合う数量のみを当該購入に帰属させる。
- planned/bought/loadedは計画・購入・積載数量。staleは観測IDで出発時に売れない数量（ID交代含む）。baseは出発時の現行targetで買い手資金・残・積載数量の最小。pre_same/post_sameはこの数量に対する同IDの有効残。same_rateはpost_same/base。observed_sameは観測IDで到着後に残る注文数量上限。other_idは観測IDと異なる現行targetの件数。lowerは観測bidより到着後の同一キーのbidが低い件数。loss_beforeとloss_npcは上限の段階別減少。fill列は出発時の同IDへの直接充当を出発日の背景出荷から到着日NPC行動まで数え、購入数を超え得る。予測や注文変更による減少の帰属には使わない。
- anyは同商品全用途の数量上限。fundedは注文単価の高い順に購入用途口座を仮控除。公共・民間を区別し、朝残高はNPC後の残高と取引・運賃・決済から逆算。各計画の同商品は一行のみ。異なる商品の同一口座は品目別の可能性で、同時売却保証ではない。any_base_unitsはbase内の全用途上限。post_fundedは積載全体に対する上限。
- unbought/failed/left/transitは未購入・出発失敗・積み残し・期末輸送中。censoredは期末到着で翌操作の売却を観測できない。arrivedは到着日の操作まで確認済み。sold_rateは当日の実売却数量/sale_units（確認済み積載）。other_useは別用途売却、laterは翌日以降の売却。first_saleは初回売却日。sale_detailsは売却先キー・ID・数量・単価。末尾unsoldは当該購入ロットの期末未売却数量。
- comparisonのdeliveredは個別と背景の明細数、carrier_deliveredは個別分。背景納品数量はbg_in、個別納品数量はcitiesのunits_delivered合計。容量日は予定全行程。都市別のage_sum/order_daysは日末の注文平均年齢、end_qtyはDay239の残。理論黒字はPilton域内の隣接ペア、500G・容量40・往復費控除後。performance.csvはμs（scansは投影都市数、daysは仮想日、searchesは投影を伴う一括確定回数から算出）。old35は0.05、new35は0.025。
