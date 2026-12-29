# EV-1b「Event Lab・独立イベントUI」検証再現手順

作業ディレクトリ: `/home/antigravity/guild-of-merchants`
前提バイナリ: Godot 4.3-stable (`godot --version` が `4.3.stable` 系であること)

## 1. 自動テスト実行・機械的判定

### 1-1. EV-1b 局所自動テスト（全12検証ID: B-01〜R-03）
```bash
godot --headless -s res://scripts/events/tests/ev1b_test.gd
```
合格基準（すべて満たすこと）:
- 終了コード `0`
- 標準出力末尾に `ALL 12/12 CASES PASSED` を含む
- `SCRIPT ERROR` / `ERROR:` / `FAILED CASES` を含まない

### 1-2. EV-1a 回帰テスト（全18検証ID: B-01〜R-05）
```bash
godot --headless -s res://scripts/events/tests/ev1a_test.gd
```
合格基準（すべて満たすこと）:
- 終了コード `0`
- 標準出力末尾に `ALL 18/18 CASES PASSED` を含む
- `SCRIPT ERROR` / `ERROR:` / `FAILED CASES` を含まない

## 2. Xvfb 上での GUI 起動・操作再現（Linux）

1. 解像度別起動確認 (`1280x720` / `1920x1080`):
```bash
Xvfb :98 -screen 0 1920x1080x24 &
DISPLAY=:98 godot --rendering-driver opengl3 --audio-driver Dummy \
  --path /home/antigravity/guild-of-merchants --resolution 1920x1080 \
  res://scenes/event_lab/event_lab.tscn
```
- 証跡ディレクトリ: `others/tests/gom_ev1b_event_lab_evidence/`
  - `g01_1280x720_idle.png`, `g01_1920x1080_idle.png`: 起動初期画面
  - `g02_1_intro.png`〜`g02_3_result.png`: `ev1b_presentation_fixture` 再生・折返し・連打防止・7種効果表示
  - `g02_4_rejected.png`: 模擬拒否ON時の「適用なし」結果・保存
  - `g02_5_auto_report.png`: `祭りなし` 強制拒否ログ＋`EVT_TRAVEL_AUTO_REPORT` 即結果表示
  - `g02_6_escort_off_choice.png`: `護衛なし` 分岐（1択のみ表示＋`Return` キー進行）
  - `g02_7_restore_checkpoint.png`: チェックポイント保存→選択(+1日)→復元（巻戻し）クリック後の復元画面

## 3. 非変更境界監査
```bash
git diff --name-only origin/main -- \
  ':(glob)scripts/events/*.gd' scripts/events/tests/ev1a_test.gd \
  data/events/fixtures/ev1a_events.json data/events/fixtures/dialogs \
  ui scripts/world.gd project.godot
git diff --check
```
- 出力が空であり（変更なし）、`git diff --check` が終了コード `0` であること。
（`ev1b_test.gd` の `R-02`/`R-03` には `R-02a` チェックポイント再保存拒否および `R-03a` `form=null` 復元拒否検証を含む）
