# MR-4a 試遊と短期再現

## Windowsでの試遊

Godot 4.3のインポート完了後に `scenes/mr4_sandbox.tscn` を開き F6。再度F6で新規開始。保存はできません。

1. Day119 Durtonで「対象を選択」を押し、丸太2個、容量16、支払20Gを確認して「購入を確定」。手動で注文と数量を選んでも進行します。最大は購入可能な全量です。
2. 「対象を選択」または右の隣接一覧・地図からBoroughambeを選択。「移動準備」で費用を確認して「出発」。出発前はEscか「現在地に戻る」で取り消せます。
3. 右上の「移動を1日進める」を2回。処理中は完了を待ちます。
4. 到着後「対象を選択」、または所持品の丸太から売却タブを開き、製材の注文と数量2、税・手取を確認して「売却を確定」。所持品選択時は最初の該当行を選ぶので用途も確認してください。
5. 行動ログと実現損益を確認して「自由交易へ」。当初の条件では差益が小さく、帰路の費用は別です。待機や別取引で注文や収支は変化します。ガイドは途中終了可能で、再表示は説明のみです。

左の市場一覧で他都市も閲覧できます。取引は現地のみ。訪問記録と週報は観測日を確認してください。週報はDay120採取・127初着で14日前の情報は失効します。注文行や見積にマウスを置くと参考価格などを表示します。ウィンドウ拡縮時の文字・スクロール・クリックも確認してください。

## Linux / Godot 4.3

Godot 4.3のクラスキャッシュとWorldMap.pngを[MR-4の手順](gom_c02c_mr4_player_trade_reproduce.md)で準備し、プロジェクト直下で以下を実行。Gは実行ファイルの絶対パスに設定します。旧実績との比較は8日までです。

~~~bash
set -eu
OUT=$(mktemp -d)
export XDG_CONFIG_HOME="$OUT/config" XDG_CACHE_HOME="$OUT/cache"
T=others/tests
P=$T/gom_c02c_mr4a_playtest_ui
M=$T/gom_c02c_mr4_player_trade
run_case() {
    name=$1
    script=$2
    shift 2
    XDG_DATA_HOME="$OUT/$name" timeout 240 "$G" --headless --script "$script.gd" -- "$@" >"$OUT/$name.log" 2>&1
    if grep 'ERROR:' "$OUT/$name.log"; then exit 1; fi
    tail -2 "$OUT/$name.log"
}
for test in route layout guide ledger; do run_case "$test" "${P}_$test"; done
for test in start ui; do run_case "d3a-$test" "$T/gom_c02c_d3a_${test}_cases"; done
run_case cases "${M}_cases"
for test in A02 A03; do run_case "$test" "${M}_supply" "$test"; done
for level in full off; do
    run_case "local-$level" "$T/gom_c02c_mr3a_local_supply_run" 8 "$level" "$OUT/local-$level.jsonl" "$(git rev-parse HEAD)"
    run_case "mr4-$level" "${M}_passive" "$level"
done
python3 "${M}_passive.py" "$OUT"
for scene in mr4_sandbox d3a_sandbox world; do
    XDG_DATA_HOME="$OUT/$scene" "$G" --headless --quit-after 10 "res://scenes/$scene.tscn" >"$OUT/$scene.log" 2>&1
done
~~~

通常起動の既知エラーは[結果](gom_c02c_mr4a_playtest_ui_summary.txt)参照。試遊専用sceneと区別します。
