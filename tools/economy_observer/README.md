# Guild of Merchants 経済観測 O-0

D-1とD-2aの試験結果をSQLiteへ取り込み、既存MAPから都市、商品、生活群、産業配置を調べるローカルビューアです。日付操作は記録の再生です。ビューアの起動にGodotは不要です。

## 起動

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
