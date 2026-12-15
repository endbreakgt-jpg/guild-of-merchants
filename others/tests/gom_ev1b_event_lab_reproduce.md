# EV-1b Event Lab・独立イベントUI 再現手順書 (`gom_ev1b_event_lab_reproduce.md`)

対象ブランチ: `docs/ev1b-event-lab-20261215`
検証環境: Linux VM (Ubuntu 24.04) / Godot `4.3.stable.official.77dcf97d8` (`/home/antigravity/.local/bin/godot`)

## 1. EV-1b 局所自動検証（E-01 / B-01〜D-03）

```bash
cd /home/antigravity/guild-of-merchants
timeout 30s godot --headless --path . --script res://scripts/events/tests/ev1b_test.gd > /tmp/ev1b_test.log 2>&1
EC=$?
cat /tmp/ev1b_test.log
echo "EXIT=$EC"
test "$EC" -eq 0 && \
  grep -qE '^ALL 9/9 CASES PASSED$' /tmp/ev1b_test.log && \
  ! grep -qE '^\[NG\]' /tmp/ev1b_test.log && \
  ! grep -qiE '^(ERROR:|SCRIPT ERROR:|WARNING:)' /tmp/ev1b_test.log && \
  echo "EV1B_MECHANICAL_PASS=true" || echo "EV1B_MECHANICAL_PASS=false"
```

期待結果:
- `[OK] B-01`、`[OK] B-02`、`[OK] C-01`〜`[OK] C-04`、`[OK] D-01`〜`[OK] D-03` の全 9 件が揃って出力されること
- `EXIT=0` かつ `EV1B_MECHANICAL_PASS=true`

## 2. EV-1a 回帰試験（E-02）

```bash
cd /home/antigravity/guild-of-merchants
timeout 30s godot --headless --path . --script res://scripts/events/tests/ev1a_test.gd > /tmp/ev1a_reg.log 2>&1
EC=$?
cat /tmp/ev1a_reg.log
echo "EXIT=$EC"
test "$EC" -eq 0 && \
  grep -qE '^ALL 18/18 CASES PASSED$' /tmp/ev1a_reg.log && \
  ! grep -qE '^\[NG\]' /tmp/ev1a_reg.log && \
  ! grep -qiE '^(ERROR:|SCRIPT ERROR:|WARNING:)' /tmp/ev1a_reg.log && \
  echo "EV1A_REGRESSION_PASS=true" || echo "EV1A_REGRESSION_PASS=false"
```

期待結果:
- `ALL 18/18 CASES PASSED`
- `EXIT=0` かつ `EV1A_REGRESSION_PASS=true`

## 3. 非接続・境界・通常起動確認（E-03）

```bash
cd /home/antigravity/guild-of-merchants
timeout 20s godot --headless --path . --quit-after 30
echo "QUIT30_EXIT=$?"
grep -rnE '\b(randf|randi|rand_range|randomize|class_name|Autoload|CsvLoader|DialogPlayer|SaveManager)\b' scripts/events/lab/ scripts/events/tests/ev1b_test.gd scenes/event_lab/ || echo "AUDIT_CLEAN"
find data/events/fixtures/ev1b -type f
```

期待結果:
- `QUIT30_EXIT=0`（既存 baseline 警告のみ、新規異常なし）
- `AUDIT_CLEAN`、かつ `data/events/fixtures/ev1b/` 配下に `.translation` が存在しないこと

## 4. Event Lab GUI 起動・実操作確認（G-01 / G-02）

```bash
# ローカル通常環境
godot --path . res://scenes/event_lab/event_lab.tscn

# Linux Xvfb + OpenGL3 環境 (1280x720 / 1920x1080)
Xvfb :98 -screen 0 1920x1080x24 &
DISPLAY=:98 godot --rendering-driver opengl3 --audio-driver Dummy --path . --resolution 1920x1080 res://scenes/event_lab/event_lab.tscn
```

- 画面証跡: `others/tests/gom_ev1b_event_lab_evidence/` 配下の 6 枚の PNG（`g01_1280x720_idle.png`, `g01_1920x1080_idle.png`, `g02_1_intro.png`, `g02_2_choice.png`, `g02_3_result.png`, `g02_4_rejected.png`）。
- ※ Windows 実機画面確認は対象外（未実施・別途責任者試遊で判定）。
