# D-3b-1 起動と検証

## Windows / Godot 4.3

PR #63 のブランチをチェックアウトします。PowerShell の最初の2行を実際のパスに合わせてください。初回はエディターでインポートを終えてから閉じます。

```powershell
$Repo = 'C:\Games\guild-of-merchants'
$Godot = 'C:\Tools\Godot\Godot_v4.3-stable_win64.exe'
Test-Path -LiteralPath (Join-Path $Repo 'project.godot')
Test-Path -LiteralPath $Godot
& $Godot --editor --path $Repo
```

```powershell
& $Godot --path $Repo 'res://scenes/d3a_sandbox.tscn' -- '--order-policy=floor_v1' '--contract-mode=procurement_v1'
```

比較用に `--order-policy=reorder_lot_v1` や `--contract-mode=off` を指定できます。通常のゲームは `& $Godot --path $Repo` です。

1. Durtonで Day 120 まで待機し、都市画面の「契約」を開きます。掲示は実需と予算により空くことがあります。
2. 募集の納品先、数量、商品対価、手数料、期限を確認して受諾します。受諾で依頼主の報酬が確保されます。仕入れと旅費は自己資金で支払います。
3. 納品先以外の都市で購入し、陸路で納品先に到着します。期限当日までに適格貨物が揃えば、到着時に一括納品します。
4. 受諾済み・履歴で状態と発行州の信用を確認できます。取消時は報酬を依頼主へ返し、自己貨物は残ります。sandboxの通常セーブは対象外です。

## Linux / ヘッドレス

Godot 4.3とPython 3.11以上。リソースは [D-3a再現手順](gom_c02c_d3a_game_reproduce.md) のインポートを参照。以下の出力先には一時ファイルを分離します。

```bash
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OUT=$(mktemp -d)
SOURCE=$(git rev-parse HEAD)
S=others/tests
game() { XDG_DATA_HOME=$(mktemp -d "$OUT/user.XXXXXX") "$G" --headless --path . "$@"; }
for test in offer accept delivery ui; do
    game --script "res://$S/gom_c02c_d3b1_${test}_cases.gd"
done
run() {
    label=$1; shift
    game --script "res://$S/gom_c02c_d3b1_contract_run.gd" -- "$@" "$OUT/$label.jsonl" "$SOURCE" > "$OUT/$label.log"
    python "$S/gom_c02c_d3b1_contract_check.py" "$OUT/$label.jsonl"
}
run idle floor_v1 120 idle off quiet
run diagnostic floor_v1 120 diagnostic core quiet
run procurement floor_v1 120 procurement core quiet
run mixed floor_v1 120 mixed core quiet
run browse floor_v1 120 mixed off browse
run lot-mixed reorder_lot_v1 120 mixed core quiet
run mixed-long floor_v1 360 mixed core quiet
run rotation floor_v1 120 rotation core quiet
python "$S/gom_c02c_d3b1_contract_check.py" "$OUT/mixed.jsonl" --compare "$OUT/browse.jsonl"
```

`diagnostic` は観測時点の全国市況を使うテスト専用の通常売買です。未来値は読みません。`procurement` は現在地の掲示・訪問・受信済み週報と公開陸路で正の見込差益の契約を選び、一度に1件を追います。成立条件を満たす経路がなければ待機します。`mixed` は追っている案件や受諾候補がないときにD-3aの遅延通常売買を行います。`rotation` は4件納品するごとに7日間の遅延通常売買を優先する補足条件です。契約優先の併用で通常売買が発生しなかったため、両方を実際に行う場合の比較に使います。戦略ごとの結果であり、収益上限の推計ではありません。比較は同一seed、Day119、500G、容量40、Pilton圏内です。

JSONL schema1の `scope: d3b1` はD-3b-1試遊用です。日次D-2状態は `digest/core_digest`、契約・プレイヤーを含む最終境界は `contract_digest`。 `pre_auto_funds` は期限処理・NPCフェーズの後、到着AUTO前です。原本はGitHubに登録せず、収支・レシートと結果を独立checkerで照合します。

## D-3b-2への接続点

- 台帳は `PlayerContracts`、調達の型別処理は `player_procurement_contract.gd`。候補、受諾準備と警告、納品準備、実移転、適格貨物・表示を扱う型別ハンドラを登録する構成です。共通項目はID、状態、掲示、依頼主、期限、報酬確保、信用。商品と容量は型固有payloadです。
- 荷主所有貨物の受領・返品・所在は自己貨物の `player.cargo` と取得都市表から分離します。実貨物を積む段階で、積載と `d3a_quantities` の物量に一度だけ加えます。未取得の注文予約には物量を持たせません。
- 報酬はFinance管理口座と一括決済を利用できます。荷主貨物と商品代・報酬の帰属、受領時点、期限・破損・返却時の所在はD-3b-2で決定します。型別の prepare_resolution / apply_resolution は納品・失効・取消で呼ばれます。荷主貨物を返す準備・移転をこの境界に追加します。受諾準備のreservationは任意です。


## 追加レビュー後の再検証範囲

掲示都市と納品先が同じ調達契約を除外した後の120日は、上記の `procurement`、`mixed`、`lot-mixed`、`rotation` を実行。保存済み原本を日次で走査し、`contracts` の `post`、`accept`、`deliver` すべてで `contract.board_city != contract.payload.dst` を確認します。
無受諾は `idle off quiet` を12日、観測・閲覧は `mixed off browse` を30日実行しました。閲覧条件は120日版との共通操作期間で日次・契約digest、レシート、資金、貨物と来歴、信用を照合しました。
360日の数値は追加レビュー前の原本に由来します。
