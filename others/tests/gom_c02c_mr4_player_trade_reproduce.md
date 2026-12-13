# MR-4 起動・試遊・検証

## Windows 試遊

Godot 4.3でプロジェクトを開き、インポート終了後に `scenes/mr4_sandbox.tscn` を選んで F6。
通常起動は変更していない。コマンドの場合はプロジェクト直下の PowerShell で実行する。

~~~powershell
$Godot = Read-Host 'Godot 4.3 の exe のフルパス'
& $Godot --path (Get-Location).Path 'res://scenes/mr4_sandbox.tscn'
~~~

1. Day119 Durton、500G、容量40で開始。「購入」の丸太を選び、注文残・地元保護・外販上限・容量・金額を確認する。
2. 数量1で確定し、貨物と残を確認する。価格は当日固定。新規発注と増量は翌日まで反映されない。
3. 「MAPへ」または都市一覧から隣接都市を選ぶ。Boroughambeまでは2日。初回は遠隔情報なし。
4. 「移動準備」で費用を確認して出発する。「翌日まで待機」で1日ずつ進める。移動中は売買不可。
5. 到着後「売却」で現地の用途別注文を選択する。貨物欄からも該当する最初の注文を選べる。注文ごとに価格・残・支払余力が違う。買い手や利益の保証はない。
6. MAPからはEscまたは「都市画面へ」で現在地へ戻る。訪問情報は出発時点、週報はDay120採取・127初着、以後7日ごと。古い報告は新しい訪問に優先しない。
7. 専用sandboxには通常保存・ロードなし。終了で試遊状態は破棄される。毎日の経済計算中は画面更新を待つ。

## 自動検証

Linux x86_64、Godot 4.3.stable.official.77dcf97d8、Python 3.12。クラスキャッシュとMAPは
[MR-3の準備手順](gom_c02c_mr3_regional_price_reproduce.md)に従う。
`OLD` は [MR-3a](gom_c02c_mr3a_local_supply_reproduce.md) の原本ディレクトリ。旧条件の再取得は原本がない場合に限定する。
検算にはPythonのassertを有効にする。旧8日full/offとB01はそれぞれ local-full.jsonl、local-off.jsonl、local-b01.jsonl として参照する。

~~~bash
set -euo pipefail
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OLD=/absolute/path/to/mr3a-work
OUT=$(mktemp -d)
T=others/tests
P=$T/gom_c02c_mr4_player_trade
SRC=$(git rev-parse HEAD)
game() {
    local name=$1 script=$2
    shift 2
    XDG_DATA_HOME=$(mktemp -d "$OUT/user.XXXXXX") /usr/bin/time -f '%e %M' -o "$OUT/$name.time" \
        "$G" --headless --path . --script "res://$script.gd" -- "$@" >"$OUT/$name.log" 2>&1
    if grep -E 'SCRIPT ERROR|Assertion failed|ERROR:' "$OUT/$name.log"; then exit 1; fi
    tail -5 "$OUT/$name.log"
}
game compat "$T/gom_c02c_mr3a_local_supply_compat"
game startup "$T/gom_c02c_d3a_start_cases"
game cases "${P}_cases"
game registration "${P}_supply" A02
game production "${P}_supply" A03
for detail in full off; do
    game "mr4-$detail" "${P}_passive" "$detail"
    cp "$OLD/local-$detail.jsonl" "$OUT/local-$detail.jsonl"
done
python3 "${P}_passive.py" "$OUT"
D=$T/gom_c02c_d3a_game
game b01 "${D}_run" floor_v1 120 play core quiet "$OUT/b01.jsonl" "$SRC"
python3 "${D}_check.py" compare "$OLD/local-b01.jsonl" "$OUT/b01.jsonl"
python3 "${D}_check.py" verify "$OUT/b01.jsonl" > "$OUT/b01.json"
for mode in A B; do
    game "$mode" "${P}_run" "$mode" 120 "$OUT/$mode.jsonl" "$SRC"
    python3 "${P}_check.py" "$OUT/$mode.jsonl" "$OUT/result"
done
sha256sum "$OUT/"*.jsonl
~~~

compatは基準の同probeと出力を比較する。legacyは同じ環境で基準と候補を
`--headless --path . --quit-after 2` で起動して比較する。既存のLinux向け画像大小文字差は結果参照。
実測は独立プロセスでsubprocessとresource.getrusageを使用。elapsed・実行SHAを含むため再生成時のhashは異なる。
実行ごとに分離し、停止時はログとfooterを確認する。途中の原本を正常完走に混ぜない。

## ログ・集計

- playの各行は前の日付の最大10操作（現地卸6・仕入3・出発1）と、進めた日の経済フロー・日終状態。最終日は日終まで。通常保存に使えない。
- stockの配列はfree、用途確定、外販保護総量、物理量。bookはID、残、単価、発行日。changesは変更前残、直接履行、再投影整数希望、公開残、再投影raw。
- A/B.jsonのtotalsは回数・数量・G。incomeは税後卸収入からFIFO原価と全移動費を控除。空荷復路の見積は選択時のみ。actionsは経路別出発回数、都市/用途別卸数量。
- CSVの都市/商品行は掲載日数または用途別延べ件数と数量、基礎・加工産出、加工投入、生活使用、加工稼働日。商品単独行はプレイヤー取引数量。全日掲載を合算した数量には同じ現物の重複がある。
- Aはrunnerだけが当日公開行を参照。Bは訪問・受信済み週報。両条件とも経済状態は監査用に出力し、探索には使用しない。

## 非介入との事後比較

MR-3a B02原本を local-b02.jsonl として置き、上の自動検証後に実行する。

~~~bash
python3 "${P}_compare.py" "$OLD/local-b02.jsonl" "$OUT/A.jsonl" "$OUT/B.jsonl" "$OUT/result/comparison.json"
~~~

Day120〜239の日終。Pilton圏の同商品・異都市・隣接路ごとに用途別注文と売りを組み合わせる。
数量は双方の公開残と容量40の最小値。卸税、実積載往路と空荷復路の旅費・通行税・toll控除後が正の組を数える。
同じ在庫や口座を重複利用し得る。資金、経過日数による注文変化や品質は考慮しない。判断入力への使用なし。
chainのactiveは産出が正の日数、sales/wantedは掲載延べ数量。regionのsale_pid_daysは販売品目の日別異なり数の合計。
