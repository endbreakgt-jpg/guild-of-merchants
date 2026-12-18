# EV-1c-1 会話ステージ拡張（左右立ち絵・背景）検証再現手順

- 作成日: 2026-12-18
- 対象ブランチ: `docs/ev1c1-dialog-stage-20261218`
- 対象 PR: `#90`
- 仕様書: [gom_ev1c1_dialog_stage_spec_2026-12-18.txt](file:///home/antigravity/guild-of-merchants/others/specs/gom_ev1c1_dialog_stage_spec_2026-12-18.txt)
- 検証手順: [gom_ev1c1_dialog_stage_test_2026-12-18.txt](file:///home/antigravity/guild-of-merchants/others/tests/gom_ev1c1_dialog_stage_test_2026-12-18.txt)

## 1. Godot 4.3 解決とバージョン確認

Linux 環境では共通 resolver（`tools/godot/resolve_godot43.sh`）を使用する。

```bash
G="$(bash tools/godot/resolve_godot43.sh)"
"$G" --version
# 期待: 4.3.stable.official.77dcf97d8
```

## 2. ヘッドレス自動検証・回帰試験（F-01）

EV-1c-1（12件）、EV-1b（12件・無改変）、EV-1a（18件・無改変）をすべて `EXIT=0` かつ `SCRIPT ERROR` / `ERROR:` なしで実行確認する。

```bash
G="$(bash tools/godot/resolve_godot43.sh)"
"$G" --headless --path . --script res://scripts/events/tests/ev1c1_test.gd
echo "EV1C1 EXIT=$?"

"$G" --headless --path . --script res://scripts/events/tests/ev1b_test.gd
echo "EV1B EXIT=$?"

"$G" --headless --path . --script res://scripts/events/tests/ev1a_test.gd
echo "EV1A EXIT=$?"
```

## 3. Event Lab 実 GUI 起動・操作再現（E-01〜E-03）

### 通常環境（Windows / デスクトップ Linux / Godot Editor）

1. Godot Editor で `res://scenes/event_lab/event_lab.tscn` を開いて **F6** 実行、または CLI から起動する。
   ```bash
   "$G" --path . res://scenes/event_lab/event_lab.tscn
   ```
2. 左上 `1. カタログ / セッション初期化` から `EV-1c-1ステージ: ev1c1_stage_fixture.json` を選び、`新規セッション開始` を押す。
3. `強制発生イベント` で以下を選択・実行して目視確認する：
   - `EVT_EV1C1_STAGE_SHOWCASE`: 昼街道背景 + 左右立ち絵、`left -> right -> CLEAR + 夕暮れ背景 -> none（地の文）-> 再登場`、選択肢2択、`全7種効果 + 最終行 CLEAR`。
   - 中間行（`line=3`）・`choice_pending`・`result_pending`（`line=1`）の各段階で右上 `保存` を押し、進行または完了後に `復元（巻戻し）` で同じ行・選択肢・結果効果・`active_side` 色調へ戻り、`result_pending` 復元時も模擬適用件数が増えないことを確認。
   - 左パネルの `模擬効果を一括拒否する (begin時固定)` を ON にして開始し、選択肢選択後に `"効果を適用できませんでした（試験）"`・`理由: mock_rejected`・`"適用なし"` が表示され成功背景・立ち絵が消去されることを確認。
   - 再生中にウィンドウサイズを `1920x1080 <-> 1280x720` へリサイズし、長文・結果効果欄・右実行ログでマウスホイールスクロールしても欠け・はみ出しがないことを確認。
   - `EVT_EV1C1_STAGE_SOLO_MISSING`: 欠損画像・破損偽PNG時の左右同寸法/同Y座標コンパクトフォールバック枠と `STAGE WARN` ログ、進行継続を確認。
   - 左パネルから旧カタログ `ev1a_events.json` へ戻して `新規セッション開始` を押し、背景・左右立ち絵の残像がないことを確認。

### Linux ヘッドレス VM 環境（Xvfb + OpenGL3）

1920x1080 および 1280x720 でそれぞれ起動可能（解像度引数 `--resolution 1920x1080` / `1280x720`）：

```bash
Xvfb :97 -screen 0 1920x1080x24 &
XVFB_PID=$!
DISPLAY=:97 "$G" --rendering-driver opengl3 --audio-driver Dummy \
  --path . --resolution 1920x1080 res://scenes/event_lab/event_lab.tscn &
GD_PID=$!
# xdotool 等でプリセット切替 -> 強制発生 -> 送り -> 選択 -> 復元を実施
```

## 4. 新9列 CSV 制作例・fixture パス

### 関連 fixture ファイル

- カタログ JSON: `res://data/events/fixtures/ev1c1/ev1c1_stage_fixture.json`
- 9列ステージ CSV: `res://data/events/fixtures/ev1c1/dialogs/ev1c1_stage_dialogs.csv`（`.import` は `importer="keep"`）
- 同一カタログ内混在用 5列 CSV: `res://data/events/fixtures/ev1c1/dialogs/ev1c1_legacy_compat.csv`（`.import` は `importer="keep"`）
- 試験用仮素材ディレクトリ: `res://data/events/fixtures/ev1c1/art/`

### 9列 CSV 記述ルール例

```csv
id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background
evt_ex,10,商人,出発前の確認だ。,,res://data/events/fixtures/ev1c1/art/chara_left_merchant.png,res://data/events/fixtures/ev1c1/art/chara_right_escort.png,left,res://data/events/fixtures/ev1c1/art/bg_highway_day.png
evt_ex,20,護衛,道は開けています。,,,,right,
evt_ex,30,,"風が通り過ぎた。",,,,none,
evt_ex,40,商人,夕方までに宿へ着くぞ。,,,CLEAR,left,res://data/events/fixtures/ev1c1/art/bg_town_dusk.png
evt_ex,50,,"宿へ入った。",,,,none,CLEAR
evt_ex_lbl,10,,方針を決める,,,,,
```

- 必須列順: `id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background`
- `portrait_left` / `portrait_right` / `background` は空欄で同枠直前値を維持、`CLEAR` で明示消去（`""` に戻る）。
- `active_side` のみ **行単位**（`left` / `right` / `none` / 空欄=`none`、大文字小文字厳密）で維持されない。指した枠が空欄ならロードエラーとなる。
- `choices[].label_dialog_id` で参照する行では `speaker` / `portrait` に加え拡張4列もすべて空欄必須。

## 5. インポート確認・既知制約（F-02）

- `.csv` には `.translation` を生成しない `importer="keep"` の `.import` を配置済み。
- 全件 `--editor --import` は既知 300s タイムアウト制約のため本手順の対象外。実行時は `Image.load_from_file()` + `ResourceLoader` フォールバック（非画像ファイルはヘッダ検査で安全に弾き C++ エラーを出さない）で `.godot/imported/` 未構築環境でも動作する。
- Windows 実機 GUI 確認・本編 `ui/Dialog.gd` 接続（EV-1c-2）・EV-2 移動ダイス演出・経済長期試験は本工程対象外。
