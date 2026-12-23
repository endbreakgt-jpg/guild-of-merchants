# Economy Test Lab (ET-1)

既存の経済試験 CSV（#104 `MR-5b-2e-1a-5d` 形式）を読取専用で独立集計・検算・比較し、再現可能な証拠一式と 80 行以内の要約を出力する支援ツールです。

- 必要環境: **Python 3.11 以上（標準ライブラリのみ）**
- 対象: Linux（検証済み）、Windows 互換パス・改行・UTF-8 対応（Windows 実機確認は未実施）
- **Godot の取得・起動、経済シミュレーション実行、Git 操作、ネットワーク通信は行いません。**
- 既存 CSV の再分析であり、資金・現物・予約・決済の原本監査（T1〜T4）の代替にはなりません。

## クイックスタート

リポジトリ直下から実行します。出力先 `--out` はリポジトリ外または一時領域の専用ディレクトリを指定してください（原本や無関係な既存ファイルは上書きしません）。

### Linux

```bash
python3 -B -m tools.economy_test_lab export \
  --plan tools/economy_test_lab/examples/infra_queue.json \
  --out /tmp/et1_out \
  --json
```

### Windows (PowerShell / cmd)

```powershell
py -3 -B -m tools.economy_test_lab export `
  --plan tools/economy_test_lab/examples/infra_queue.json `
  --out C:\Temp\et1_out `
  --json
```

※ Windows 実機での実行確認は ET-1 では未実施です。

## サブコマンド

同じ引数（`--plan`, `--out`, 任意の `--json`）で指定できます。不足する前段は内部で自動実行されます。

- `plan`: 計画検証・入力指紋確認・再利用可否確認（日次集計なし）
- `analyze`: 独立集計・日別検算・`metrics.csv` 出力
- `compare`: 基準対候補の差・参照表照合・`comparison.csv` 出力
- `export`: 人間向け要約 `summary.txt`（80 行以内）と証拠一式を出力
- `run` / `resume`: **ET-1 未対応**（終了値 `2` を返し、ET-2 で隔離 Godot 実行管理として拡張予定）
- 引数なし: ヘルプ表示

## 終了値（優先順位: `2 -> 1 -> 3 -> 0`）

- `0`: 依頼された範囲で成功
- `1`: 検査 NG（データ破損、欠落・重複・順序違反、未着残不整合、参照表不一致、出典 hash 不一致など）
- `2`: 不正な計画 JSON、入出力障害、危険なシンボリックリンク、入力内出力、二重実行、未対応コマンド（`run` / `resume`）
- `3`: 証拠不足（指定入力ファイルの欠落、`raw_audit` の明示要求、参照表に存在しない窓など）

`--json` 指定時は厳密 JSON を標準出力に返し、診断メッセージは標準エラーに出力します。

## 出力構成

`<out>/runs/run_XXXX_<plan8>/` に新規試行単位で保存します。`manifest.json` を最後に確定します。

- `plan.json`: 計画、入力指紋、実行上限（`godot_runs: 0`）
- `checks.json`: 検査 ID 別の判定、期待値、実測、最初の差異、根拠（`example_limit` 適用 + 総数）
- `metrics.csv`: 独立集計値（丸め前）、単位、分母、定義版
- `comparison.csv`: 基準値、候補値、絶対差（率はポイント）、相対変化率（基準 0 は未定義）、比較可否
- `summary.txt`: 80 行以内の人間向け要約
- `manifest.json`: 試行 ID、版、指紋、段階別再利用状態、所要時間、成果物 SHA-256

`<out>/cache/` には `validate`（日次検算・構造検査）と `metrics`（指標集計・参照照合）の完了印 `_COMPLETE.json` 付きキャッシュを保存します。

- `example_limit` のみの変更: `validate` / `metrics` を再利用し `render` のみ実行
- `metrics` や `windows` の変更: `validate` を再利用し `metrics` / `render` を実行
- 入力ファイル変更・処理版更新・完了印消失・出力破損: 該当段階以降を自動再計算

## 既存ツールとの使い分け

- **#104（`MR-5b-2e-1a-5d`）**: 本ツール `tools/economy_test_lab/` を使用
- **#89（`MR-5b-2c` 中継区間 `contracts.csv`）/ #91（`MR-5b-2d` 担当区間 `legs.csv`）**: 既存の [`tools/economy_summary/summarize.py`](../economy_summary/summarize.py) を使用（互換コードは複製していません。[economy_summary README](../economy_summary/README.md) 参照）

## 自動テスト

```bash
python3 -B -m unittest discover -s tools/economy_test_lab/tests
```

## ET-2: Godot 共通実行管理（Plan v2）

既存の `#104` `MR-5b-2e-1a-5d` 短期 I4 試験（`s4`: `seed=40401`, Day `119->127`, 8更新）を隔離実行・台帳管理・再利用するモードです。**実走は Linux x86_64・公式 `Godot 4.3.stable.official.77dcf97d8` 限定**（Windows 実走は対象外、ET-1 の CSV 再分析機能は引き続き他 OS でも利用可）。

```bash
# 1. 計画確定（Godot起動・importなし。--out はリポジトリ外の専用領域）
python3 -B -m tools.economy_test_lab plan --plan tools/economy_test_lab/examples/infra_s4.json --out /tmp/et2_out --json

# 2. 隔離実行（予算内・再利用可能なら Godot 起動 0 / 版確認 0）
python3 -B -m tools.economy_test_lab run --plan tools/economy_test_lab/examples/infra_s4.json --out /tmp/et2_out --json

# 3. 台帳ベースの再開・再検算・再利用
python3 -B -m tools.economy_test_lab resume --plan tools/economy_test_lab/examples/infra_s4.json --out /tmp/et2_out --json

# 4. 予算0の別計画で既存証拠を読取専用再利用（別 --out を指定。元ディレクトリは無変更・ロック作成なし）
python3 -B -m tools.economy_test_lab plan --plan /tmp/infra_s4_budget0.json --out /tmp/et2_zero_out --reuse-from /tmp/et2_out --json
python3 -B -m tools.economy_test_lab run --plan /tmp/infra_s4_budget0.json --out /tmp/et2_zero_out --reuse-from /tmp/et2_out --json
python3 -B -m tools.economy_test_lab resume --plan /tmp/infra_s4_budget0.json --out /tmp/et2_zero_out --reuse-from /tmp/et2_out --json
```

### 運用ルール・既知の挙動
- `plan` は `max_runs` / `max_updates` 等の予算と `#104` ローカル Git オブジェクトの有無を確認し、既存の異なる `plan.json` および `ledger.json` の計画指紋と異なる計画の上書きを拒否します（`plan.json` を単独削除しても `ledger.json` 不一致で終了値 `2`）。
- `--reuse-from` は `ET-2 v2` 計画専用で、`--out` と別（かつ非包含関係）の既存出力先を読取専用で参照します。参照元へロック作成・書込・削除は一切行いません。`v1` 計画への指定・同一ディレクトリ・シンボリックリンクは終了値 `2`、参照元や台帳の欠落・未突合証跡は終了値 `3` です。
- 既存試行ディレクトリや完了レポートに対して `ledger.json` が欠落・古い状態へ巻き戻され未記載の試行が存在する場合、`plan` / `run` / `resume` すべて終了値 `3` で保留し、既存証跡を保持したまま新規起動・版確認を行いません。
- 実行前に `GODOT_BIN` または `tools/godot/resolve_godot43.sh --check` で公式版を解決します（自動ダウンロードなし）。
- 出力ルートはリポジトリ外専用です。ET-1 と同じく絶対・相対の中間経路 symlink および管理下 symlink を拒否します。
- **時間・容量監視**: ポーリング間隔は `0.1s`（100ms）のため、タイムアウト・容量超過打切り時に微小な超過が発生し得ます（実測秒・実測 bytes をそのまま記録）。超過・割込み時は終了値 `3` となり、予約済み予算は消費されたまま維持されます。
- **異常終了で残るロック（`.et1_lock`）**: 生存不明なロックをツールが自動破棄することはありません。`.et1_lock` 内の PID が完全に停止していることを手動確認してから削除し、`resume` で継続してください。
- **禁止事項**: `analyze`/`compare`/`export` を v2 計画で呼ぶ、または `run`/`resume` を v1 計画で呼ぶと終了値 `2` です。`python -O`（assert 無効）での `run`/`resume` も終了値 `2` で拒否されます。
