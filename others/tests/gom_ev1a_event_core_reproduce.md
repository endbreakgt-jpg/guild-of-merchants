# EV-1a 再現手順書 (`gom_ev1a_event_core_reproduce.md`)

対象ブランチ: `docs/ev1a-event-core-20261214`
検証環境: Linux VM / Godot `4.3.stable.official.77dcf97d8` (`/home/antigravity/.local/bin/godot`)

## 1. 局所自動検証（B-01〜E-03 / F-01）

```bash
cd /home/antigravity/guild-of-merchants
timeout 30s godot --headless --path . --script res://scripts/events/tests/ev1a_test.gd
echo "EXIT=$?"
```

期待結果:
- `B-01`〜`E-03` および `R-01`〜`R-05` の全 18 件が `[OK]`
- `ALL 18 CASES PASSED`
- 実行ログに `ERROR:` / `SCRIPT ERROR:` / `WARNING:` が出ないこと
- `EXIT=0`

## 2. 既存ゲーム短時間ヘッドレス起動確認（F-01）

```bash
timeout 20s godot --headless --path . --quit-after 30
echo "EXIT=$?"
```

期待結果:
- `EXIT=0`
- `World ready. Cities=24, Products=36, Routes=30` が出力され、新設ファイルに起因する新規エラーがないこと。

## 3. 非接続・依存境界監査（F-02）

```bash
grep -rnE "\b(randf|randi|rand_range|randomize|class_name|Autoload|CsvLoader|DialogPlayer|SaveManager)\b" scripts/events/
find data/events -type f
git status -sb
```

期待結果:
- `grep` の一致 0 件
- `data/events/` 配下に `.translation` ファイルが生成されていないこと
- `scripts/world.gd`・`ui/`・`scenes/`・既存 `data/`・`project.godot` に変更がないこと
