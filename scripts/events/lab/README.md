# EV-1b Event Lab・独立イベント表示部品 (`scripts/events/lab/`)

本ディレクトリは EV-1a「共通イベント実行基盤」を画面操作する独立試験環境 **Event Lab** と、後続の本編でも流用可能な独立表示部品 **EventPresentation** を格納する。
既存の `ui/Dialog.gd`・`ui/dialog_player.gd`・`scripts/world.gd`・経済処理・通常セーブおよび EV-1a 本体（`scripts/events/*.gd`）には一切変更を加えず、公開 API のみを呼び出す。

## 起動方法

```bash
# ローカル環境（通常GUI）
godot --path . res://scenes/event_lab/event_lab.tscn

# Linux VM（Xvfb + OpenGL3）
Xvfb :99 -screen 0 1920x1080x24 &
DISPLAY=:99 godot --rendering-driver opengl3 --audio-driver Dummy --path . res://scenes/event_lab/event_lab.tscn
```

- Godot エディタからは [event_lab.tscn](file:///home/antigravity/guild-of-merchants/scenes/event_lab/event_lab.tscn) を開いて **F6（現在のシーンを実行）** でも起動可能。

## モジュール構成

- [event_effect_formatter.gd](file:///home/antigravity/guild-of-merchants/scripts/events/lab/event_effect_formatter.gd):
  7 種の効果辞書（`money_delta` / `cargo_delta` / `travel_days_delta` / `convoy_condition_delta` / `reputation_delta` / `information_gain` / `flag_set`）を符号付き日本語テキストへ整形する純粋ヘルパー。空配列時は `"変化なし"` を返す。
- [event_presentation.gd](file:///home/antigravity/guild-of-merchants/scripts/events/lab/event_presentation.gd) / [event_presentation.tscn](file:///home/antigravity/guild-of-merchants/scenes/event_lab/event_presentation.tscn):
  **再利用可能な独立イベント表示部品（`Control`）**。
- [event_lab_controller.gd](file:///home/antigravity/guild-of-merchants/scripts/events/lab/event_lab_controller.gd):
  `EventCatalog` / `EventRunner` / `EventMockAdapter` を所有し、セッション初期化・条件厳格検証・プリセット・自動連番 `trigger_id`・`effect_pending` 自動仲介・ログ管理（200件上限）・メモリ上の試験チェックポイント保存/復元を担当。
- [event_lab.gd](file:///home/antigravity/guild-of-merchants/scripts/events/lab/event_lab.gd) / [event_lab.tscn](file:///home/antigravity/guild-of-merchants/scenes/event_lab/event_lab.tscn):
  Event Lab メイン画面（左: 設定・抽選/強制、中央: `EventPresentation`、右: チェックポイント・実行ログ・折りたたみ診断）。

## 公開表示部品 (`EventPresentation`) の接続契約

後続工程（本編 UI 等）から再利用する際の契約は以下の通り。

- **入力メソッド**:
  - `present_view(view: Dictionary, line_index: int = 0) -> void`: `Runner.get_view().view` の辞書と表示行インデックスを受け取り描画する（`idle` / `completed` / `effect_pending` では自動で非表示）。内部で抽選・条件評価・効果適用・乱数消費を行わない。
  - `clear_presentation() -> void`: 表示を閉じて待機状態へ戻す。
  - `get_rendered_snapshot() -> Dictionary`: 現在描画中の話者・本文・立ち絵表示有無・選択肢・効果欄・操作ボタン状態に加え、EV-1c-1 ステージ状態 `stage`（`active` / `active_side` / `background` / `left` / `right` の `{ path, loaded, fallback, modulate, visible }` 等）を返す（検証・参照用）。
- **出力シグナル（操作意図のみ通知）**:
  - `line_advance_requested(target_phase: String, next_line_index: int)`: 複数行の `intro_pending` / `result_pending` で次の行へ進む要求。
  - `intro_confirm_requested`: 状況説明の最終行で「次へ」が押された（コントローラ側が `Runner.confirm_intro()` を呼ぶ）。
  - `choice_selected(choice_id: String)`: 有効選択肢ボタンが押された（コントローラ側が `Runner.choose(choice_id)` を呼ぶ）。
  - `result_ack_requested`: 結果表示（適用成功最終行または拒否時）で「閉じる / 確認」が押された（コントローラ側が `Runner.ack_result()` を呼ぶ）。
  - `portrait_warning(path: String, reason: String)`: 旧5列行で `portrait` パスが未存在または `Texture2D` でない場合の通知（描画は中立プレースホルダーで継続）。
  - `stage_image_warning(slot: String, path: String, reason: String)`: EV-1c-1 拡張行で `background` / `left` / `right` 枠の画像読込に失敗した場合の通知（同一状態の再表示時は重複抑止し、欠損枠は中立フォールバックまたは標準背景で継続）。
- **ステージ演出仕様（EV-1c-1）**:
  - レイヤー順: 最背面暗幕（`Dimmer`）→ ステージ背景（`StageBackgroundClip`/`StageBackground`、中央クロップ＋全面覆い `STRETCH_KEEP_ASPECT_COVERED`）→ 左右立ち絵（`LeftSlot` 左半 0..0.485 / `RightSlot` 右半 0.515..1.0、縦横比維持・非拡大・下辺揃え、空き枠は透明）→ 旧5列用単独立ち絵（`LegacyPortraitHolder`、拡張行時は非表示で二重描画なし）→ 下部会話ウィンドウ。
  - 発言者強調: `active_side == "left"` 時は左 `Color(1,1,1,1)` / 右 `Color(0.60,0.60,0.60,1)`、`active_side == "right"` 時は反転、`"none"`（地の文等）は両側通常色 `Color(1,1,1,1)`。
  - `idle` / `completed` / `effect_pending` / 行なし / `effect_status == "rejected"` / `clear_presentation()` 時、および旧5列カタログへ戻した際は全ステージ背景・立ち絵・色調変調を即座にリセットし残像を残さない。
- **入力ガード仕様**:
  - ボタン押下後に `_action_submitted` ラッチとボタン無効化を行い、再描画 (`present_view`) が完了するまで連打・重複接続・キーボード長押し・同一フレーム誤爆を遮断する。
  - `ui_cancel`（ESC）・背景画像・左右立ち絵枠・暗幕領域クリックによる無償キャンセル・再抽選・行進行は禁止。

## Event Lab の操作・機能

1. **カタログ選択とセッション初期化**:
   - 初期カタログは `res://data/events/fixtures/ev1a_events.json`（4 イベント）。EV-1b 拡張表示試験用として `res://data/events/fixtures/ev1b/ev1b_presentation_fixture.json`（7 種全効果・実在画像 `res://ui/portraits/guide.png`・長文）、EV-1c-1 会話ステージ拡張試験用として `res://data/events/fixtures/ev1c1/ev1c1_stage_fixture.json`（4 イベント・9列/5列混在・`data/events/fixtures/ev1c1/art/` 仮素材）を選択可能。
   - `travel_seed` / `personal_seed` は 64bit 十進整数文字列（`2^53` 超対応）。「新規セッション開始」を押すと `Runner` / `MockAdapter` / 履歴 / `trigger_id` 連番 / チェックポイントが一括初期化される（イベント進行中はロック）。
   - 外部エディタで CSV / JSON を修正した場合は「新規セッション開始」またはシーン再起動（F6）で再読込する（ホットリロードは対象外）。
2. **条件プリセット・Context 検証**:
   - `護衛あり` / `護衛なし` / `祭りあり` / `祭りなし` プリセットは対象 `category` と関連欄のみを変更し、`seed`・履歴・`day` を巻き戻さない。
   - 「詳細 Context 項目」を展開すると各任意フィールドの `CheckBox` により省略（`undefined`）テストが可能。小数や範囲外等の不正値は厳格検証で拒否され、`trigger_id`・乱数は不変。
3. **通常抽選 / 強制発生 / 模擬効果拒否**:
   - `trigger_id` は `lab_trig_0001` からの非乱数連番で自動採番され、受理時のみ進む。
   - 「模擬効果を一括拒否する」設定は `begin` 時に固定され、進行中は変更不可。拒否時は成功台詞を出さず `"効果を適用できませんでした（試験）"`・`reason`・`"適用なし"` を表示し、論理適用件数も増えない。
4. **ログ・診断（ネタバレあり）・試験チェックポイント**:
   - 右パネルの実行ログは最新 200 件・コピー可能（`STAGE WARN [slot]: path (reason)` 含む）。「診断（ネタバレあり）」は初期非表示で、明示トグル時のみ `get_debug_state()` / `mock_state` を表示する（閲覧のみで状態変化なし）。
   - 右上の試験チェックポイントはメモリ上に 1 スロット保持し、`intro_pending`（任意行カーソル含む）/ `choice_pending` / `result_pending` / `idle` / `completed` を `JSON` 往復可能構造で保存・復元できる。復元時はカタログ一致/プリセット選択同期・`stage` 表示・`active_side` 色調も保存時点と完全一致し、結果待ちの復元でも効果を再適用しない。

## 既知制約・分割境界（EV-1c-2 との切り分け）

- `.godot/imported/` が未構築の Linux 環境でも動作するよう、フォント（`NotoSansJP-Regular.ttf`）は `FontFile.load_dynamic_font()`、画像はヘッダ検査付き `Image.load_from_file()` + `ResourceLoader` フォールバックで読み込む（新9列ステージでは許可拡張子の破損ビットマップ再読込を抑止しつつ、**旧5列 `portrait` では `res://icon.svg` 等の SVG や `.tres`/`.res` 既存 `Texture2D` リソースの読込互換を維持**し、`.gd` 等の非 `Texture2D` や破損ビットマップは安全に `not_texture2d` フォールバック）。
- 左右の欠損画像フォールバック枠（`LeftFallback` / `RightFallback`）はコンテナの自動伸縮による肥大化を防ぐため定寸同期 `Panel` として配置し、リサイズ時も左右の高さ・Y 座標を揃えて各スロット内へ収める。
- 既存 `ev1a_events.json` 内の `res://ui/portraits/hero_01.png` はリポジトリ未配置のため、Event Lab 上では中立フォールバック表示＋診断警告として扱う仕様。
- 本工程（EV-1c-1）は Event Lab / `EventPresentation` の独立ステージ表示拡張までとし、後続の EV-1c-2（PR #103）で共通受動表示部品 `scripts/events/ui/dialog_stage_view.gd` を抽出し、Event Lab と本編会話（`ui/Dialog.gd`・`ui/dialog_player.gd`・`data/dialogs.csv` `prologue_1`）で外観・配置・右枠自動水平反転（`flip_h` + 素材別反転禁止一覧 `DEFAULT_RIGHT_FLIP_FORBIDDEN_PATHS`）を共有している。
- EV-2 移動ダイス演出・EV-3 日次抽選・EV-4 世界イベント・実経済決済・Windows 実機画面確認は本工程の対象外。
