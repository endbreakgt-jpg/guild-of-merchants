# EV-1a 共通イベント実行基盤 (`scripts/events/`)

本ディレクトリは Guild of Merchants の EV-1a「共通イベント実行基盤（最小隔離実装）」を格納する。
既存の `scripts/world.gd`・`ui/`・`scenes/`・`data/dialogs.csv`・`SaveManager`・経済処理には一切依存せず、グローバル `class_name` や `Autoload` も使用しない。

## モジュール構成

- `event_util.gd`: 結果辞書 (`ok/err`)、厳格な整数・有限数正規化、深いコピー/比較、64bit整数十進文字列変換。
- `event_csv_parser.gd`: 独立した1レコード1物理行 CSV パーサー（UTF-8・先頭 BOM・LF/CRLF・引用符内カンマ・`""` エスケープ対応、セル内改行・不正引用・余分な列を拒否、内容 strip なし）。
- `event_dialog_stage.gd`: **EV-1c-1 会話ステージ拡張ヘルパー**（9列 CSV の画像パス/`CLEAR`/`active_side` 厳格検証、`seq` 昇順による `stage` 状態解決、`label_dialog_id` 拡張4列空欄制約検査）。
- `event_conditions.gd`: `EventContext` 検証および `all` / `any` / 比較葉ノードの検証・評価（ネスト上限 16、欠落フィールドの葉は否定演算子を含め `false`）。
- `event_catalog.gd`: JSON 制御定義と CSV 台本の分離読込・全参照整合性検証（旧5列・新9列のファイル単位自動判定と同一カタログ内混在許可、`label_dialog_id` の 1 行かつ `speaker`/`portrait`/拡張4列空制約、`speaker=DEV` 拒否、`stage` 解決付与、SHA-256 ダイジェスト算出）。
- `event_mock_adapter.gd`: 試験用の模擬効果適用アダプタ（一括受理/拒否切替、`request_id` 冪等台帳、同 ID 異内容の拒否、`export_state`/`import_state`）。
- `event_runner.gd`: 独立実行器（`travel` / `personal` 別 `RandomNumberGenerator`、`idle -> intro_pending -> choice_pending -> effect_pending -> result_pending -> completed`、クールダウン・日付逆行防止・二重実行防止・`export_state`/`import_state`）。
- `tests/ev1a_test.gd`: EV-1a ヘッドレス自動検証スクリプト（18件）。
- `tests/ev1b_test.gd`: EV-1b Event Lab ヘッドレス自動検証スクリプト（12件）。
- `tests/ev1c1_test.gd`: EV-1c-1 会話ステージ拡張ヘッドレス自動検証スクリプト（12件）。

## 公開 API（`event_catalog.gd` / `event_runner.gd` / `event_mock_adapter.gd`）

すべての公開メソッドは `{ "ok": bool, "code": String, "message": String, ... }` を返し、失敗時は例外停止せず状態・RNG・履歴を変更しない。

### 1. カタログ読込 (`EventCatalog`)

```gdscript
const Catalog = preload("res://scripts/events/event_catalog.gd")
var res: Dictionary = Catalog.load_from_json_file("res://data/events/fixtures/ev1a_events.json")
# res.ok == true 時: res.catalog, res.warnings
```

### 2. 実行器ライフサイクル (`EventRunner`)

```gdscript
const Runner = preload("res://scripts/events/event_runner.gd")
const MockAdapter = preload("res://scripts/events/event_mock_adapter.gd")

var runner := Runner.new()
var mock := MockAdapter.new()
runner.setup(res.catalog, 12345, 67890) # travel_seed, personal_seed

var b := runner.begin("trip_01_step_1", "travel", ctx, 50, null) # force_id=null
# b.ok == true 時: b.outcome ("none" | "event"), b.phase, b.instance_id, b.event_id
```

フェーズ遷移とメソッド:

1. `idle` / `completed` → `begin(trigger_id, category, context, none_weight, force_id=null)`
   - `NONE`: `completed` へ。
   - `intro_dialog_id != null`: `intro_pending` へ。
   - `intro_dialog_id == null`（自動報告）: `auto_outcomes` を抽選し `effect_pending` へ。
2. `intro_pending` → `confirm_intro()`
   - `choices` あり: `choice_pending` へ。
   - `choices` なし: `auto_outcomes` を抽選し `effect_pending` へ。
3. `choice_pending` → `choose(choice_id)` → 結果を 1 回抽選し `effect_pending` へ。
4. `effect_pending` → `get_effect_request()` → `mock.apply_request(req)` → `submit_effect_result(receipt)` → `result_pending` へ。
5. `result_pending` → `ack_result()` → `completed` へ。
6. UI 表示用データ: `get_view()`（未確定・未適用段階では結果文や効果値を返さない。`effect_status == "rejected"` 時も成功文を返さず `reason` を返す）。
7. 保存・復元: `runner.export_state()` / `runner.import_state(data)`、`mock.export_state()` / `mock.import_state(data)`（64bit `seed`/`state` を十進文字列で保存）。

## CSV 形式（旧5列 / EV-1c-1 拡張9列）と `stage` 契約

- **ファイル単位自動判定・混在許可**: `event_catalog.gd` は CSV 先頭ヘッダからファイル単位で 5 列/9 列を判定し、1 カタログ内の混在を許可する（5 列固定と誤認しない）。
  - 旧5列ヘッダ: `id,seq,speaker,text,portrait`（行辞書は従来どおり 4 キー `seq`, `speaker`, `text`, `portrait` のみ保持）
  - 拡張9列ヘッダ: `id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background`
- **解決済み `stage` 構造（9 列 CSV の各行辞書のみに付与）**:
  - `stage = { "portrait_left": String, "portrait_right": String, "background": String, "active_side": "left" | "right" | "none" }`
  - 各会話 `id` は空状態（左右・背景とも `""`）から開始し、物理行順ではなく `seq` 昇順で独立解決される。異なる `id` や `intro`→`result` 間は状態を引き継がない。
  - 空欄は同枠直前値を維持（`active_side` のみ行単位指定で空欄=`"none"`）。`CLEAR` 指定で明示消去し `""` に戻る（`portrait` 列への `CLEAR` は不可）。
  - `portrait_left` 空欄かつ `portrait` 非空時は `portrait` を左枠へ補助適用（`portrait_left` に明示パスまたは `CLEAR` がある場合は `portrait_left` 優先）。
- **厳格検証・エラーコード例**:
  - 安全パス制約（`res://` のみ、`.png`/`.webp`/`.jpg`/`.jpeg` 限定、制御文字・`\`・`..`・`.`・`//`・先頭末尾空白・`user://`・外部 URL 禁止）→ `csv_bad_stage_path` / `csv_bad_stage_clear`
  - `active_side` 厳格検査（`left`/`right`/`none`/空欄のみ、大文字や空白不可）→ `csv_bad_active_side`
  - `active_side` で指した枠が空欄の矛盾 → `csv_active_empty_slot`
  - `label_dialog_id` の拡張4列非空 → `csv_label_stage_not_empty`
  - `stage` 列内容（画像パス・`CLEAR`・`active_side`）の違いも `catalog_digest` に反映され、旧保存データの別カタログ誤復元を防止する。

## JSON / CSV 既知制約・仕様上の注意

- JSON オブジェクト内のキー重複は Godot 標準 `JSON` パーサーの仕様上、後勝ち上書きとなる（配列内 ID 重複は厳密検出）。
- CSV は 1 レコード 1 物理行（セル内改行不可）。旧5列または新9列のいずれかに一致する必要がある。

## テスト実行コマンド

```bash
G="$(bash tools/godot/resolve_godot43.sh)"
"$G" --headless --path . --script res://scripts/events/tests/ev1c1_test.gd
"$G" --headless --path . --script res://scripts/events/tests/ev1b_test.gd
"$G" --headless --path . --script res://scripts/events/tests/ev1a_test.gd
```

全件成功時 `EXIT=0`、1 件でも失敗時 `EXIT=1` で終了する。

## 後続工程向け接続・境界メモ

- UI 側は `get_view()` の `phase` に応じて intro / choice / result を描画し、`effect_pending` では `get_effect_request()` を模擬アダプタへ渡して `submit_effect_result(receipt)` を呼ぶ。
- 強制発生は試験・Event Lab 用に `begin(..., force_id)` の第 5 引数のみを使用し、通常ゲーム側では `null` 固定とする。
- 本編会話システム（`ui/Dialog.gd`・`data/dialogs.csv`）・`world` カテゴリ・移動ダイス式・実経済決済・既存 `SaveManager` 統合・EV-1c-2/EV-2 は対象外（後続工程）。
