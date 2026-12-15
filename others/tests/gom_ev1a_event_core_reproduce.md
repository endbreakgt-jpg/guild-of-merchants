# EV-1a 再現手順書 (`gom_ev1a_event_core_reproduce.md`)

対象ブランチ: `docs/ev1a-event-core-20261214`
検証環境: Linux VM / Godot `4.3.stable.official.77dcf97d8` (`/home/antigravity/.local/bin/godot`)

## 1. 局所自動検証および機械的合否判定（B-01〜E-03 / R-01〜R-05 / F-01）

以下のコマンド一式で、終了コード `0`・期待全 18 件の完了 (`ALL 18/18 CASES PASSED` かつ `[NG]` 不在)・実行時エラー/警告 0 件を機械的に確認する。

```bash
cd /home/antigravity/guild-of-merchants
timeout 30s godot --headless --path . --script res://scripts/events/tests/ev1a_test.gd > /tmp/ev1a_test.log 2>&1
EC=$?
cat /tmp/ev1a_test.log
echo "EXIT=$EC"
test "$EC" -eq 0 && \
  grep -qE '^ALL 18/18 CASES PASSED$' /tmp/ev1a_test.log && \
  ! grep -qE '^\[NG\]' /tmp/ev1a_test.log && \
  ! grep -qiE '^(ERROR:|SCRIPT ERROR:|WARNING:)' /tmp/ev1a_test.log && \
  echo "MECHANICAL_PASS=true" || echo "MECHANICAL_PASS=false"
```

期待結果:
- `[OK] B-01`〜`[OK] E-03` および `[OK] R-01`〜`[OK] R-05` の全 18 件が出力されること
- 各試験関数は末尾の完了フラグ (`_mark_done()`) 到達を必須とし、途中中断は `[NG]` 扱いとなること
- `EXIT=0` かつ `MECHANICAL_PASS=true`

## 2. 既存ゲーム短時間ヘッドレス起動確認（F-01）

```bash
timeout 20s godot --headless --path . --quit-after 30
echo "EXIT=$?"
```

期待結果:
- `EXIT=0`
- `World ready. Cities=24, Products=36, Routes=30` が出力され、新設ファイルに起因する新規エラーがないこと。

## 3. 非接続・依存・グローバル乱数非使用の境界監査（F-02 / R-05a）

製品コード (`scripts/events/*.gd`) と、グローバル乱数非干渉の対照試験コード (`scripts/events/tests/*.gd`) を分離して監査する。

```bash
# 1) 製品コード: グローバル乱数関数・class_name・Autoload・既存クラス参照が 0 件であること
grep -rnE '\b(randf|randi|rand_range|randomize|seed|class_name|Autoload|CsvLoader|DialogPlayer|SaveManager)\b' scripts/events/*.gd || echo "PROD_AUDIT=CLEAN"

# 2) 対照試験コード: seed()/randi() の使用がグローバル乱数非干渉テスト (R-05) のみであること
grep -rnE '\b(randf|randi|rand_range|randomize|seed)\b' scripts/events/tests/*.gd

# 3) data/events/ に .translation が生成されず、許可外ファイルの差分がないこと
find data/events -type f
git status -sb
```

期待結果:
- `scripts/events/*.gd` においてグローバル乱数関数 (`randf`/`randi`/`rand_range`/`randomize`/`seed()`) の呼び出しが 0 件であること（`_rng_travel.seed` 等の `RandomNumberGenerator` プロパティ設定のみ許可）
- `scripts/events/tests/ev1a_test.gd` の `seed()`/`randi()` は R-05 対照試験のみであること
- `data/events/` 配下に `.translation` ファイルがなく、既存 `scripts/world.gd`・`ui/`・`scenes/`・既存 `data/`・`project.godot` が無変更であること
