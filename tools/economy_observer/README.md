# Guild of Merchants 経済観測

D-1、D-2a、D-2b、D-2cの試験結果をSQLiteへ取り込み、既存MAPから市場・生活・産業・物流を調べるローカルビューアです。日付操作は記録の再生です。ビューアの起動にGodotは不要です。


## O-1b 物流・注文・NPC観測

| 既存の入力 | 閲覧できる範囲 |
| --- | --- |
| D-2b schema 2 / D-2c schema 3 の core / detail | NPC、実脚、注文、倉庫、予定入荷、価格形成・最終在庫、生活・設備、資金・決済。detailのみ拒否標本 |
| D-2c summary | 市場最終値、受入A、日末入荷、利益型の限定位置、世界の群×階層・件数集計。全物流NPCや個別決済は未取得 |
| land off | 初期・期末のcheckpoint、日次資金と状態digest。中間日の市場・物流・注文は未取得 |

land SQLiteはschema 3。既存のDB schema 1/2はそのまま読み取れます。**手元に使えるJSONLまたはSQLiteがある場合は、Godotでのログ生成を省けます。**

### Windows 初回準備

1. [O-1bの作業ブランチ](https://github.com/endbreakgt-jpg/guild-of-merchants/pull/60) をチェックアウトし、PowerShellでリポジトリのルートに移動します。
2. Python 3.12を用意し、`py -3.12 --version` を確認します。既存JSONLがある場合は「既存ログからDBを作成」へ進みます。
3. JSONLが無い場合はGodot 4.3のconsole実行ファイルを用意し、次の例で30日coreを生成します。出力は新規の作業フォルダへ保存されます。

~~~powershell
$GodotDir = 'C:/Godot' # Godotのconsole実行ファイルがあるフォルダに変更
$Godot = Join-Path $GodotDir 'Godot_v4.3-stable_win64_console.exe'
$Repo = (Get-Location).Path
$Tool = Join-Path (Join-Path $Repo 'tools') 'economy_observer'
$Observer = Join-Path $Tool 'observer.py'
$Launcher = Join-Path $Tool 'launch_observer.bat'
if (-not (Test-Path -LiteralPath $Godot -PathType Leaf)) { throw "Godotが見つかりません: $Godot" }
if (-not (Test-Path -LiteralPath $Observer -PathType Leaf)) { throw 'リポジトリのルートで実行してください' }
$Out = Join-Path ([IO.Path]::GetTempPath()) ('gom-observer-' + [guid]::NewGuid().ToString('N'))
$Trial = Join-Path $Out 'isolated-user-data'
New-Item -ItemType Directory -Path $Trial -Force | Out-Null
$Raw = Join-Path $Out 'reorder-lot-30.jsonl'
$Db = Join-Path $Out 'reorder-lot-30.sqlite'
$SourceSha = git -C $Repo rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw '実行元のGit SHAを取得できません' }
$Base = '53895c518a3e2ca36bb3495a0d97a593fc5a02c7'
$OldAppData = $env:APPDATA
$OldXdg = $env:XDG_DATA_HOME
try {
    $env:APPDATA = $Trial
    $env:XDG_DATA_HOME = $Trial
    & $Godot --headless --path $Repo --editor --import
    if ($LASTEXITCODE -ne 0) { throw 'Godotの初回インポートに失敗' }
    & $Godot --headless --path $Repo --script res://others/tests/gom_c02c_d2c_order_run.gd -- reorder_lot_v1 policy_default 30 core continuous $Raw $SourceSha
    if ($LASTEXITCODE -ne 0) { throw '観測ログ生成に失敗' }
} finally {
    $env:APPDATA = $OldAppData
    $env:XDG_DATA_HOME = $OldXdg
}
py -3.12 $Observer import $Raw $Db --run-id reorder-lot-30 --base-sha $Base --implementation-sha $SourceSha
if ($LASTEXITCODE -ne 0) { throw '観測DBの変換に失敗' }
& $Launcher $Db
~~~

#### 既存ログからDBを作成

リポジトリのルートで、`$Raw`、`$Db`、`$SourceSha` を手元の値に変更します。PR #58の補正済み作業ツリー由来などは `--source-note "…"` で記録できます。

~~~powershell
$Repo = (Get-Location).Path
$Tool = Join-Path (Join-Path $Repo 'tools') 'economy_observer'
$Observer = Join-Path $Tool 'observer.py'
$Launcher = Join-Path $Tool 'launch_observer.bat'
$Raw = Join-Path 'C:/観測結果' '試験 1.jsonl'
$Db = Join-Path 'C:/観測結果' '試験 1.sqlite'
$SourceSha = '53895c518a3e2ca36bb3495a0d97a593fc5a02c7' # ログを生成した40桁のSHAに変更
$Base = '53895c518a3e2ca36bb3495a0d97a593fc5a02c7'
py -3.12 $Observer import $Raw $Db --run-id land-existing --base-sha $Base --implementation-sha $SourceSha
if ($LASTEXITCODE -ne 0) { throw '観測DBの変換に失敗' }
& $Launcher $Db
~~~

#### 既存DBを任意の作業フォルダから開く

エクスプローラーでは `launch_observer.bat` をダブルクリックしてSQLiteのパスを入力するか、SQLiteをbatにドラッグします。PowerShellではリポジトリとSQLiteのパスを手元の値に変更します。

~~~powershell
$Repo = 'C:/work/guild-of-merchants'
$Tool = Join-Path (Join-Path $Repo 'tools') 'economy_observer'
$Launcher = Join-Path $Tool 'launch_observer.bat'
$Db = Join-Path 'C:/観測結果' '試験 1.sqlite'
& $Launcher $Db
~~~

- 固定ポートを指定する場合は第2引数、比較DBは第3引数です。第2引数の `0` は空きポートの自動選択です。
- 繰り返し同じDBを開く場合は `GOM_OBSERVER_DB` を設定します。明示した第1引数が優先です。
- 当日の実出発は地図レイヤ「物流の当日出発脚」、注文や決済は「注文・物流・資金」で選びます。終了はサーバー端末の **Ctrl+C** です。

batは生成・削除・変換を行いません。ブラウザを開けない場合は端末に出る実際のURLを開きます。固定ポートが競合した場合は空きポートを指定します。Windows実機でのbat実行は未確認です。

### Linuxと商機・複数run

以下は既存のrawを使う例です。新規ログ生成は上のGodotコマンドと同じ7引数で `XDG_DATA_HOME="$(mktemp -d)"` を指定します。期間は `30`、`120`、`360` を目的に応じて選びます。物流の全NPCを見たい場合は `core` を使います。

~~~bash
O=tools/economy_observer
RAW=/absolute/path/to/run.jsonl
BASE=53895c518a3e2ca36bb3495a0d97a593fc5a02c7
SOURCE_SHA=$(git -C /absolute/path/to/the/checkout-used-to-run-godot rev-parse HEAD)
# 商機が必要なら、既存分析器を使って明示的に生成する
python3 "$O/opportunity_cache.py" "$RAW" opportunity.json --details opportunity.csv
python3 "$O/observer.py" import "$RAW" run.sqlite --run-id run --base-sha "$BASE" --implementation-sha "$SOURCE_SHA"   --opportunity opportunity.json --opportunity-details opportunity.csv
python3 "$O/observer.py" serve run.sqlite --port 0 --open-browser
# 2本目は別run IDのDBとして変換
python3 "$O/observer.py" serve run.sqlite --compare another.sqlite
~~~

商機分析を使わない場合は `opportunity_cache.py` と2個の商機指定を省略します。集計JSONだけなら `--details` と `--opportunity-details` を省略できます。比較runは経過日で対応し、条件差と取得できなかった指標を表示します。商機は非介入の候補で、プレイヤーの実取引とは分けて表示します。


## D-1・D-2a 起動

Python 3.12系とローカルブラウザを使用します。以下のコマンドはリポジトリのルートで実行します。Linuxでは `python3`、WindowsのPowerShellでは `py -3.12` を使用できます。DBの保存先には既存の書き込み可能なディレクトリを指定してください。

**Linux**

```bash
O=tools/economy_observer
D=/absolute/path/to/d1-results
BASE=c623859621bbcd4ae3f10168e00da18a6f67a912
SOURCE_SHA=$(git rev-parse HEAD)  # 実際にD-1を走らせたcheckoutのSHA
python3 "$O/observer.py" import "$D/standard.jsonl" "$D/full.sqlite" --run-id standard --base-sha "$BASE" --implementation-sha "$SOURCE_SHA"
python3 "$O/observer.py" serve "$D/full.sqlite"
```

**Windows PowerShell**

```powershell
$O = "tools/economy_observer"
$D = "C:\work\d1-results"
$Base = "c623859621bbcd4ae3f10168e00da18a6f67a912"
$SourceSha = git rev-parse HEAD # 実際にD-1を走らせたcheckoutのSHA
py -3.12 "$O/observer.py" import "$D/standard.jsonl" "$D/full.sqlite" --run-id standard --base-sha "$Base" --implementation-sha "$SourceSha"
py -3.12 "$O/observer.py" serve "$D/full.sqlite"
```

ブラウザで [http://127.0.0.1:8765/](http://127.0.0.1:8765/) を開きます。ポートは `serve ... --port 8766` で変更できます。端末の **Ctrl+C** で停止します。表示するrunを切り替えるときは、対象のSQLiteを指定して再起動します。DBを省略するとデータ指定案内を表示します。

### 入力形式と再現

| 入力 | 観測できる範囲 |
| --- | --- |
| D-1 full JSONL | Day 119の初期状態、Day 120–479の日次記録、期末チェックポイント |
| D-1 off JSONL | 初期・期末の在庫・B/C状態、日別の固定資金・digest。中間日の在庫や日次明細は未取得 |
| D-1 checker CSV | 120日または360日の定格日平均、実量累計、期末値。日付再生と日次時系列は未取得 |

同名・同期間の `markets`、`groups`、`substitutions`、`equipment` の4表を指定します。例は `standard-120-markets.csv` です。リポジトリ内の対応するマスターと既存MAPを読みます。 `--header` で対応するrawを指定すると初期市場登録を参照できます。headerなしでは通常商品の市場登録は不明です。同名の4表の由来は、検算報告との照合ができる場合に確認できます。

```bash
python3 "$O/observer.py" aggregate "$D/aggregate" "$D/a120.sqlite" --label standard --period 120 \
  --run-id standard-120 --base-sha "$BASE" --implementation-sha "$SOURCE_SHA" --header "$D/standard.jsonl"
```

- 既存ログから独立監査を再現するには `python3 "$O/reproduce.py" "$D"` を実行します。既存D-1チェッカーの `audit` を標準full/offへ適用し、集計と `audit.json` を生成します。この操作は既存の同名集計と検算報告を更新します。
- 新規に試験を走らせる場合は、Godot 4.3で対象チェックアウトをエディタインポートした後、空の出力フォルダに対し `python3 "$O/reproduce.py" "$D" --godot /absolute/path/to/Godot_v4.3-stable_linux.x86_64` を実行します。Windowsでも `--godot` に実行ファイルの絶対パスを指定できます。Godot 4.3の既知インポート条件は[D-1の再現記録](../../others/tests/gom_c02c_d1_market_summary.txt)を参照してください。
- 変換時に `--audit-report "$D/audit.json"` を指定すると、全入力のSHA256が報告と一致するときだけ独立検算の合格を表示します。省略時は「未確認」です。報告はローカル再現用で署名付き証明ではありません。
- 既定では未知形式・不整合・不完全runを拒否します。 `--allow-partial` はJSONLの連続した完全日までと認識可能な末尾切断を許可し、画面に部分記録を表示します。DBの更新は `--replace` を明示します。rawは読み取り専用です。キャッシュ完成時に同一ディレクトリ内で公開するため、新規DBの作成先にはハードリンク対応のローカルファイルシステム（NTFS、ext4等）を使用します。

### D-2a 可変価格

`local_v1` と `local_sensitive_v1` のfull、off、120/360日の集計5表を閲覧できます。DBはschema 2で作成します。O-0で作ったschema 1のDBも、これまでどおり `serve` に渡して閲覧できます。再変換で上書きする場合だけ `--replace` を指定します。

以下はLinuxの例です。PowerShellでは `python3` を `py -3.12` に置き換え、上記と同様に変数を設定してください。 `$D` はD-2a結果のディレクトリ、 `$SOURCE_SHA` は試験を実行したチェックアウトのSHAです。

~~~bash
O=tools/economy_observer
D=/absolute/path/to/d2a-results
BASE=153b1b9171b1853f119c7760a102ad4f4fc52e31
SOURCE_SHA=$(git rev-parse HEAD)  # 試験を実行したチェックアウト
python3 "$O/reproduce_prices.py" "$D"
for label in local sensitive off; do
  python3 "$O/observer.py" import "$D/$label.jsonl" "$D/$label.sqlite" --run-id "$label" --base-sha "$BASE" --implementation-sha "$SOURCE_SHA" --audit-report "$D/audit.json"
done
for label in local sensitive; do
  for period in 120 360; do
    python3 "$O/observer.py" aggregate "$D/aggregate" "$D/$label-$period.sqlite" --format d2a --header "$D/$label.jsonl" --label "$label" --period "$period" --run-id "$label-$period" --base-sha "$BASE" --implementation-sha "$SOURCE_SHA" --audit-report "$D/audit.json"
  done
done
python3 "$O/observer.py" serve "$D/local.sqlite"
~~~

- 生ログがある場合は `local.jsonl`、`sensitive.jsonl`、`off.jsonl` と同名の `.log` を配置します。 `reproduce_prices.py` は既存D-2aチェッカーで監査し、 `aggregate/` の同名表と `audit.json` を更新します。生ログがない場合は Godot 4.3でリポジトリをエディタインポートした後、空の出力先に `--godot /absolute/path/to/Godot_v4.3-stable_linux.x86_64` を指定すると、既存runnerで3条件を生成できます。
- D-2a集計は対応するfullの `--header` と、既存4表に `prices.csv` を加えた同一label・期間の5表が必要です。D-1では従来の4表を使用できます。headerなしの4表では固定相場・市場登録・価格政策は未確認です。D-2a入力で `--format d2a` を指定すると、headerや価格表の欠落を拒否します。
- offは初期と期末の中値・在庫・EMAを表示します。初期の売買気配と幅は価格政策から導出し、期末の気配は未取得です。期末チェックポイントの60点履歴は検証・保存し、途中日の表示には使用しません。集計では保存済み倍率から導出した期末中値と期間統計を表示します。
- 全行照合は `python3 "$O/verify_prices.py" "$D" --d1 /absolute/path/to/d1-results` で再現できます。 `--d1` のフォルダにはO-0版で作った `full.sqlite`、`off.sqlite`、`a120.sqlite`、`a360.sqlite` と対応するraw・集計4表を置きます。旧変換には基準main `153b1b9171b1853f119c7760a102ad4f4fc52e31` の `observer.py` を使用できます。

## 調べ方

- 地図をズーム・ドラッグし、都市マーカーまたは都市表から選択します。青枠は港。道路は既存の接続を示します。
- 商品ID・名称で検索し、在庫、在庫偏差、群内の現在充足率、設備係数が1未満の配置数、都市資金、固定相場を切り替えます。地図と表で対象を共有し、列見出しでソートできます。
- 「中値」「中値 / 基準価格」レイヤは固定色区分で地域差を示します。D-2aの商品・都市表には日初・日終中値、売却・購入気配、スプレッド、EMA、局所目標価格、価格計算用在庫が出ます。気配値は開発試験の観測値です。
- 比較日は在庫・価格・倍率・群別充足率・選択設備・口座の差を表示します。時系列の「価格」はG/個、「在庫と基準在庫」は個の別グラフです。記録のない区間では線が途切れ、明細表から原本行と記録日を確認できます。
- 生活需要のu0は基準希望、uは日初中値による価格調整後の希望、indexは同じ群・階層の価格指数です。実際の未充足と延期は別列です。
- 産業で配置を選ぶと当日の原料・維持・補助の要求と実績、周期残、関連する原本行を確認できます。資材をクリックすると、同じ日の商品別24都市表で在庫と定格純収支を照合できます。
- 代替は当日と延期返済、代替元と代替先を分けて表示します。現在充足率の分母は同じ群の調整希望です。希望0は対象外です。設備係数とレシピの実績÷定格は別指標です。
- 非流通、未登録、登録不明、未取得、実測ゼロを状態欄で識別します。D-1のNPC・注文・物流・水運・外部取引・変動価格・実決済は未接続です。

[列・SQLite・API定義](contract.md) · [検証手順](../../others/tests/gom_phase4c_observer_o0_test_2026-12-08.txt) · [O-0実測結果](../../others/tests/gom_observer_o0_summary.txt) · [O-1a実測結果](../../others/tests/gom_observer_o1a_summary.txt)
