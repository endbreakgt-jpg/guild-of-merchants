# EV-1c-2 本編会話とEvent Labの表示共通化・プロローグ接続 再現手順

- 作成日: 2026-12-22
- 作業ブランチ: `docs/ev1c2-dialog-integration-20261222`
- PR: `#103`

## 1. Godot 4.3 解決

```bash
G="$(bash tools/godot/resolve_godot43.sh)"
"$G" --version
# 期待: 4.3.stable.official.77dcf97d8
```

## 2. 自動検証・回帰試験

```bash
G="$(bash tools/godot/resolve_godot43.sh)"
"$G" --headless --path . --script res://scripts/events/tests/ev1c2_test.gd
"$G" --headless --path . --script res://scripts/events/tests/ev1c1_test.gd
"$G" --headless --path . --script res://scripts/events/tests/ev1b_test.gd
"$G" --headless --path . --script res://scripts/events/tests/ev1a_test.gd
```

- 期待値:
  - `ev1c2_test.gd`: `ALL 6/6 CASES PASSED` (`EXIT=0`)
  - `ev1c1_test.gd`: `ALL 12/12 CASES PASSED` (`EXIT=0`)
  - `ev1a_test.gd`: `ALL 18/18 CASES PASSED` (`EXIT=0`)
  - `ev1b_test.gd`: `11/12`（`B-01: missing hero_01.png` は `main` への実素材追加による既知基準NG）

## 3. 実画面確認（Windows / Linux Xvfb）

1. `res://scenes/world.tscn` を起動し、上バーの `Story` ボタンでプロローグを開始する。
2. `prologue_1` で以下を確認する：
   - `seq=5`: 部屋背景 + 右枠父親（水平反転）+ 右強調
   - `seq=10`: 左枠マルク（原画・強調）+ 右枠父親（反転・RGB 0.60減光）
   - `seq=15`/`20`: 父親強調・マルク減光・画像保持
   - `seq=56`: `beat` で窓一時非表示→0.2秒後に `seq=60` で部屋・両立ち絵復帰
   - `seq=62`: システム通知、両立ち絵通常色（`none`）・背景保持
   - `seq=111`: 部屋・立ち絵が全消去され、`RE0001 -> RE0003` MAP演出が表示される
3. `res://scenes/event_lab/event_lab.tscn` で `EV-1c-1ステージ` を起動し、本編と同じ金枠・背景・左右枠外観と右枠水平反転（護衛の槍が外側向き）を確認する。

## 4. 共通表示部品・反転禁止一覧 API

- 共通部品: `scripts/events/ui/dialog_stage_view.gd`
- 右枠反転禁止一覧: `DEFAULT_RIGHT_FLIP_FORBIDDEN_PATHS`（初期値 `[]`）。将来、右向き専用差分や非対称装備の素材を追加する場合は正規化済み `res://` パスを登録する。実行時テストでは `set_right_flip_forbidden_paths(paths)` で切替可能。
- 既知制約: `res://ui/portraits/father_01.png`, `hero_01.png`, `res://ui/back/room_01.png` は `.import` 未配置のため `DialogStageView` の実行時安全読込で表示する。`res://ui/back/Worldmap.png`（大文字小文字不一致）はLinux上の既存ベースライン事象。

## 5. EV-1c-2-R1 追加検証の環境条件

- **E-01-R1（実MAP描画・自然終了）**: Linux Xvfb (`1920x1080x24`, OpenGL3 `llvmpipe`) で実施。共有 `scripts/map_layer.gd` および `res://ui/back/WorldMap.png` は変更せず、試験スクリプト内のみで `Image.load_from_file(ProjectSettings.globalize_path("res://ui/back/WorldMap.png"))` を `ImageTexture.create_from_image()` で `map_layer.base_map` に注入し、実地図（8192x3984）上の `Durton -> Pilton` 移動演出を自然終了（`story_map_travel_finished`）まで確認。
- **D-01-R1（実GUI 3周開閉・入力制御）**: Linux Xvfb (`1920x1080x24`, OpenGL3 `llvmpipe`) で実施。`chars_per_sec=4.0` で文字送り途中を安定捕捉したうえで、実 `KEY_ENTER` 早送り→実 `KEY_ENTER` 単送り→会話中背面 `MenuBtn` 座標への実左クリック遮断（`project.godot` の `talk` バインドにより左クリックは台詞早送りとして消費され、背面押下は0件）→終了後残像ゼロ→`MenuBtn` 実クリック復帰を3周確認。
- **E-02-R1（隔離 `user://` 実保存・再起動・復元）**: `XDG_DATA_HOME=/tmp/ev1c2_r1_save_xdg` を指定し、リポジトリ外の隔離領域へ `slot01.json` を実保存（Process 1: 会話中保存拒否→停止後保存許可→slot 1 保存）し、別プロセス新規起動（Process 2: 初期値確認→slot 1 読込→状態復元・通知表示確認）を実施後に一時ディレクトリを削除。
- **未実施 / 範囲外**: Windows 実機 GUI・通常プレイ保存再起動は未実施。経済長期試験は対象外。`ev1b_test.gd` の既存 NG (`B-01: missing hero_01.png`) は未変更。
