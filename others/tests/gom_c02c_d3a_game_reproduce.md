# D-3a sandbox 起動と検証

## Windows で試遊する

PR #61 のブランチをチェックアウトします。PowerShell で、最初の2行を実際のフォルダーに合わせて実行します。

```powershell
$Repo = 'C:\Games\guild-of-merchants'
$Godot = 'C:\Tools\Godot\Godot_v4.3-stable_win64.exe'
$ProjectFile = Join-Path $Repo 'project.godot'
if (-not (Test-Path -LiteralPath $ProjectFile)) { throw "project.godot が見つかりません。$Repo を確認してください。" }
if (-not (Test-Path -LiteralPath $Godot)) { throw "$Godot を確認してください。" }
& $Godot --editor --path $Repo
```

初回はエディターでリソースのインポート完了を待ちます。エディターを閉じ、同じ PowerShell から試したい方式の行を1つ実行します。

```powershell
& $Godot --path $Repo 'res://scenes/d3a_sandbox.tscn' -- '--order-policy=floor_v1'
& $Godot --path $Repo 'res://scenes/d3a_sandbox.tscn' -- '--order-policy=reorder_lot_v1'
```

既定のゲームを開くときは `& $Godot --path $Repo` を実行します。sandbox は Day 119、Durton、500G、容量40、空荷から始まります。セーブとロードは利用できません。途中停止時はウィンドウを閉じて再起動します。

1. 「翌日まで待機」で Day 120 に進みます。売却に必要な受入予測は最初の日次処理で生成されます。
2. 現地の市場一覧から商品を選び、数量と金額を確認して「売買を確定」を押します。Day 127 に初めて遠隔週報が届きます。観測日から受信まで7日です。
3. 「MAPへ」または都市選択で隣接する都市を選びます。「移動準備」で日数と内訳を確認し、「確認して出発」を押します。待機を進めて到着します。移動中は売買が無効です。
4. 到着後、所持品を選ぶと売却に切り替わります。受入と資金による上限、税、差引を確認します。売れない積荷は所持品に残ります。都市を離れた後に表示される市況では観測日と出典を確認してください。

## Linux / Godot 4.3 headless

以下は Bash、Godot 4.3.stable、Python 3.11 以上を使います。各条件の検証後に結果と再開点を保存してから次へ進みます。検証環境の既存セーブと分離するため子プロセスごとに一時データディレクトリを割り当てます。

```bash
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
BASE=7ee73511db4a860395fb0fa59fbd2b133af007ec
SOURCE=$(git rev-parse HEAD)
OUT=$(mktemp -d)
S=others/tests
git worktree add --detach "$OUT/base" "$BASE"
game() { XDG_DATA_HOME=$(mktemp -d "$OUT/user.XXXXXX") "$G" --headless --path "$@"; }
game "$OUT/base" --editor --import
game . --editor --import
for test in start move trade ui; do
  game . --script "res://$S/gom_c02c_d3a_${test}_cases.gd"
done
```

フルインポートが既存の検証用CSVで停止した環境では、sandboxのMAPテクスチャだけを同じ相対パスの一時 Godot プロジェクトにコピーし、インポートされた `.ctex` と `.md5` を作業treeのキャッシュへ移せます。ここで実施した検証はこの方法で既存 `ui/back/WorldMap.png` を読み込みました。

```bash
M="$OUT/map-import"
mkdir -p "$M/ui/back"
printf 'config_version=5\n' > "$M/project.godot"
cp ui/back/WorldMap.png* "$M/ui/back/"
game "$M" --import
cp "$M"/.godot/imported/WorldMap.png-* .godot/imported/
```

### A-05 互換性と観測独立性

```bash
check() { python "$S/gom_c02c_d3a_game_check.py" "$@"; }
legacy() {
  game "$1" --script "res://$S/gom_c02c_d2b_land_regression.gd" -- "$3" off off "$4" "$OUT/$2.json" "$BASE" unused > "$OUT/$2.log"
}
legacy "$OUT/base" base-default default none
legacy . new-default default none
check legacy "$OUT/"{base-default,new-default}.json

legacy "$OUT/base" base-finite finite write
legacy . new-finite finite none
cp "$OUT/base-finite.json.save" "$OUT/resume.json.save"
legacy . resume finite resume
check legacy "$OUT/"{base-finite,new-finite,resume}.json

d2() {
  game "$1" --script "res://$S/gom_c02c_d2c_order_run.gd" -- "$3" policy_default 120 off continuous "$OUT/$2.jsonl" "$(git -C "$1" rev-parse HEAD)" > "$OUT/$2.log"
}
sandbox() {
  label=$1; shift
  game . --script "res://$S/gom_c02c_d3a_game_run.gd" -- "$@" "$OUT/$label.jsonl" "$SOURCE" > "$OUT/$label.log"
}
for policy in floor_v1 reorder_lot_v1; do
  d2 "$OUT/base" "base-$policy" "$policy"
  d2 . "new-$policy" "$policy"
  sandbox "idle-$policy" "$policy" 120 idle off quiet
  check compare "$OUT/base-$policy.jsonl" "$OUT/new-$policy.jsonl" "$OUT/idle-$policy.jsonl"
done

for mode in write resume; do
  game . --script "res://$S/gom_c02c_d2c_order_process.gd" -- "$mode" "$OUT/d2-checkpoint.json" > "$OUT/d2-$mode.log"
  rg '^(checkpoint |next RNG )' "$OUT/d2-$mode.log" > "$OUT/d2-$mode.digest"
done
cmp "$OUT/d2-write.digest" "$OUT/d2-resume.digest"
```

### A-05 旧ver.2の実ファイル

```bash
git worktree add --detach "$OUT/v2" e9e087e
game "$OUT/v2" --editor --import
V2_CASE="$S/gom_c02c_d3a_v2_cases.gd"
cp "$V2_CASE" "$OUT/v2/$V2_CASE"
cp "$V2_CASE" "$OUT/base/$V2_CASE"
game "$OUT/v2" --script "res://$V2_CASE" -- write "$OUT/legacy-v2.json"
game "$OUT/base" --script "res://$V2_CASE" -- read "$OUT/legacy-v2.json" > "$OUT/v2-base.log"
game . --script "res://$V2_CASE" -- read "$OUT/legacy-v2.json" > "$OUT/v2-new.log"
cmp <(rg '^v2 migrated digest ' "$OUT/v2-base.log") <(rg '^v2 migrated digest ' "$OUT/v2-new.log")
```

### A-06 実介入

```bash
sandbox play-floor floor_v1 120 play core quiet
check verify "$OUT/play-floor.jsonl"
sandbox play-lot reorder_lot_v1 120 play core quiet
check verify "$OUT/play-lot.jsonl"
# 上記と同じ操作方針で代表条件を360日続ける。
sandbox play-long floor_v1 360 play core quiet
check verify "$OUT/play-long.jsonl"
# 同じ介入に閲覧、ターン待機、観測offを組み合わせる。
sandbox play-floor-browse floor_v1 120 play off browse
check compare "$OUT/play-floor.jsonl" "$OUT/play-floor-browse.jsonl"
```

操作決定は現在地の見積・公開地理・訪問記録・受信済み週報を使います。遠隔の現況は判断に使いません。判断後の記録には現地の拒否理由と実際のNPC納品も含みます。最大5個を買い、見込差益から売却税と積載込み旅費を引き、見込が正の場合に取引します。候補がないときは7日周期で市場を巡り、売れ残りがある場合は既知の陸路で再販を試みます。費用と在庫を照合できるよう操作時点・成否・支払と受取・貨物を保存します。観測器用データとは独立したJSONLです。長期原本はローカルの `OUT` に置き、PRには小集計を記録します。
