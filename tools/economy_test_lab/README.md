# Economy Test Lab

経済検証を始めるときは[試験規約](../../others/tests/economy_test_policy.txt)と個別検証票を確認し、保存済みの結果と入力形式から使う機能を選びます。各機能は単独で利用できます。

| 目的 | 入口 | 対応範囲 |
|---|---|---|
| 保存表を再集計・比較する | ET-1 `analyze` / `compare` / `export` | #104 形式のCSV。原本台帳の監査は含みません。 |
| 実行計画・再利用・条件別復旧を管理する | ET-2 `plan` / `run` / `resume` | #104 固定版の短期 I4（s4、8更新）限定。新規実走は Linux x86_64、公式 Godot 4.3 限定。 |
| 人工データで回帰比較と検算を試す | ET-3a `audit` | `et3-audit-v1` の fixture 専用。 |
| インフラ物流の原本と既存監査を照合する | ET-3b `infra-audit` | #106 等の対応する `5d-jsonl-v1` と実行証跡。C01 全日比較、C02 台帳検算、C03 新旧照合。 |

ET-1・3a・3bはGodotを起動しません。ET-2で再利用だけを行う場合は、走数・更新数の上限を両方0にした別計画と、新しい `--out`、既存出力を指す `--reuse-from` を使います。通常の `run` や `resume` は予算が残っていれば起動し得ます。

未対応の実走には工程別runnerを使います。実走前に必要な原本列を確認し、実走後は要約と不一致箇所から確認してください。[実案件の照合例](../../others/tests/gom_et3b_summary.txt)では、終端乱数の一致と日次乱数の未実施を分けています。

## ET-1 既存CSVの再分析

既存の経済試験 CSV（#104 `MR-5b-2e-1a-5d` 形式）を読取専用で独立集計・検算・比較し、再現可能な証拠一式と 80 行以内の要約を出力する支援ツールです。

- 必要環境: **Python 3.11 以上（標準ライブラリのみ）**
- 対象: Linux（検証済み）、Windows 互換パス・改行・UTF-8 対応（Windows 実機確認は未実施）
- **Godot の取得・起動、経済シミュレーション実行、Git 操作、ネットワーク通信は行いません。**
- 既存 CSV の再分析であり、資金・現物・予約・決済の原本監査（T1〜T4）の代替にはなりません。

## ET-1 クイックスタート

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

## ET-1 サブコマンド

同じ引数（`--plan`, `--out`, 任意の `--json`）で指定できます。不足する前段は内部で自動実行されます。

- `plan`: 計画検証・入力指紋確認・再利用可否確認（日次集計なし）
- `analyze`: 独立集計・日別検算・`metrics.csv` 出力
- `compare`: 基準対候補の差・参照表照合・`comparison.csv` 出力
- `export`: 人間向け要約 `summary.txt`（80 行以内）と証拠一式を出力
- `run` / `resume`: **ET-1 未対応**（終了値 `2` を返し、ET-2 で隔離 Godot 実行管理として拡張予定）
- 引数なし: ヘルプ表示

## ET-1 終了値（優先順位: `2 -> 1 -> 3 -> 0`）

- `0`: 依頼された範囲で成功
- `1`: 検査 NG（データ破損、欠落・重複・順序違反、未着残不整合、参照表不一致、出典 hash 不一致など）
- `2`: 不正な計画 JSON、入出力障害、危険なシンボリックリンク、入力内出力、二重実行、未対応コマンド（`run` / `resume`）
- `3`: 証拠不足（指定入力ファイルの欠落、`raw_audit` の明示要求、参照表に存在しない窓など）

`--json` 指定時は厳密 JSON を標準出力に返し、診断メッセージは標準エラーに出力します。

## ET-1 出力構成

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

## ET-1 既存ツールとの使い分け

- **#104（`MR-5b-2e-1a-5d`）**: 本ツール `tools/economy_test_lab/` を使用
- **#89（`MR-5b-2c` 中継区間 `contracts.csv`）/ #91（`MR-5b-2d` 担当区間 `legs.csv`）**: 既存の [`tools/economy_summary/summarize.py`](../economy_summary/summarize.py) を使用（互換コードは複製していません。[economy_summary README](../economy_summary/README.md) 参照）

## ET-1 自動テスト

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

## ET-3a: 全日比較・独立検算エンジン（`audit` / `schema = "et3-audit-v1"`）

既存の実行・予算管理（ET-2 `runner`）から分離された、読取専用の全日回帰比較（C01）および期首＋取引明細からの独立残高・預託・予約・決済検算（C02）エンジンです。

- **Godot 起動 0（版確認含む）・新規経済更新 0・Git 操作なし・ネットワーク通信なし**。
- **ET-3a の対象**: 登録済み模擬形式（`data_class: "fixture"`, `observation_version: "et3a-sim-obs-v1"`）のみ。実データを `fixture` 扱いで認定しません。`#106`（`MR-5b-2e-1a-5d-2`）の実原本変換と既存監査との実照合は **ET-3b** で別途実施します（ET-3a 合格は実案件 C01〜C03 の保証を含みません）。
- **出力隔離**: `--out` はリポジトリ外の新規（または空）ディレクトリ専用です。入力ディレクトリとの同一・親子関係、シンボリックリンク（中間経路含む）、既存結果の上書きはディレクトリ作成・ロック取得前に終了値 `2` で拒否します。出力物に端末絶対パス・生ログは含めません。

```bash
python3 -B -m tools.economy_test_lab audit \
  --plan tools/economy_test_lab/examples/et3a_audit_minimal.json \
  --out "/tmp/et3a_out/日本語 空白" \
  --json
```

### 既存監査（5a / 5c / 5d）との概念対応と不足列（U0 整理）

| 中間表現・検査項目 | 既存監査の対応実装 | 既存出力で充足される情報 | 既存出力の不足列・ET-3b / `#106` 接続時の注意点 |
| --- | --- | --- | --- |
| 日次共通状態・完了確認（C01 `state` / `footer`） | `5a_infra_audit.compare`、`5b2e1a2_carrier_position_check.compare`（`OMIT`）、`5d_infra_queue_audit.read` | JSONL 各日 `frame()`（`funds`, `stock`, `book`, `bg`, `receipts`, `contracts`, `fleet`, `player`, `digest`）と末尾 `footer`（`complete`, `day`, `rng`） | 集計 CSV（`*_daily.csv` 等）には日次 `state`・`digest` が存在しない（原本 JSONL 必須）。除外列は `OMIT` 相当の時刻・計測負荷パスのみをコード側で事前登録する。 |
| 全日の次乱数（C01 `next_rng`） | `5a` / `5d` の末尾 `footer["rng"]`（終了時に `randi()` 1回消費） | 最終日終了時点の `rng` のみ | **不足列**: 既存 5a/5c/5d の日次 JSONL 行には**各日の非消費 `next_rng`（乱数内部状態）がない**。終端一致だけでは途中日の乱数乖離→再収束や初差日を特定できないため、全日乱数比較には各日行の非消費 `next_rng` 記録が必要。 |
| 現金・預託残高（C02 `cash` / `escrow`） | `5b2a_relay_foundation_check.accounts`・`physical`、`5a_infra_audit.activity`・`ledger`、`5c Escrow.step`・`immediate` | JSONL `funds`（`player`, `private`, `public`）、`fleet[*].cash`、`contracts[*].cash`、`bg[*].reserved_goods` / `freight`（総資金 `94,700G` 検算） | 背景物流（`bg`）の預託拘束・解放は `shipment.jobs` / `received.jobs` / `received.edges` から暗黙再構成されており、中継契約 `events[*].legs` のような**明示的な単一決済台帳 ID（`escrow_id` / `settlement_id`）列がない**。集計 `settlement.csv` は20日窓集計のみで日次明細を持たない。 |
| 現物在庫・輸送中・中継・分納（C02 `stock` / `in_transit`） | `5b2a.physical`、`5b2e1a2.transport`、`5a.replay`、`5d.replay` | JSONL `stock[city][pid]`、`flows`、`shipment.jobs`、`received.jobs`、`bg`（`state='transit'/'waiting'`、`index`、`edge_eta`） | 既存背景 job は `quantity == 1` 固定前提のため、分納を扱う場合は**分納明細 ID（`delivery_id`）と `shipment_id` 残量対応**が必要。中継辺通過（`received.edges` / `shipment.resumed`）は再出荷・最終納品と区別する。 |
| 予約拘束と解除（C02 `reserved`） | `5b2a.physical`（`stock` の `protected` および `receipts`）、`5c Escrow.step`（`reservations` 突合） | JSONL `receipts[job_id]`（`remaining`, `eta`, `city`, `pid`, `state='reserved'`）および `stock` の `protected` | 買手到着予約（`receipts`）と売手保護在庫（`protected`）が別構造で保持され、明示的な予約変更イベント列（`reservation_id` 単位の `reserve` / `release` 履歴）がない（日次スナップショット差からの変換が ET-3b で必要）。また `#106` 固有の出荷元キー別容量台帳は 5d `shipment.ticks`（辺スカラー）には未収録。 |

### 入力仕様（`et3-audit-v1`）と照合単位・終了値

- **計画 JSON（`schema: "et3-audit-v1"`）**:
  - 必須トップキー: `schema`, `data_class`, `case_id`, `comparison_kind`, `observation_version`, `input_dir`, `check_scopes`, `roles`（未知キー・重複キー・`NaN`/`Infinity`・`bool` 数値は終了値 `2`）。
  - `comparison_kind`（コード固定ルール）:
    - `legacy_vs_disabled_120d`: `initial_day=119`, `updates=120`（Day `120..239`）。役割別 `source_sha` と許可済み `mode` ペア（`legacy`/`disabled` 等）のみ差異可。除外パスは事前登録された時刻系（`timing.us`, `timing.logistics_us`, `timing.elapsed_us`, `timing.wall_clock_utc`, `detail.elapsed`）のみ。
    - `instrumentation_on_off_8d`: `updates=8`、同一 `source_sha`・同一 `mode`・同一 `seed`、`instrumentation.enabled` のみ差異可。
    - `detail_off_8d`: `updates=8`、同一 `source_sha`・同一 `mode`・同一 `seed`、`instrumentation`（`detail` ON/OFF）のみ差異可。事前登録された `detail.{classes,industry,public,elapsed}` と時刻系のみ除外。
    - `c02_only`: `check_scopes: ["c02"]` 専用。
  - 各役割（`baseline`, 必要に応じて `candidate`）は `source_sha`（40桁16進）、`seed`、`initial_day`、`updates`、`mode`、`instrumentation`（`enabled`, `detail`）、`artifacts`（`input_dir` からの厳密相対パス `path` と 64桁 `sha256`）を持つ。`..` や絶対パス等の参照逸脱は終了値 `2`。
- **登録済み模擬データ形式（`observation_version: "et3a-sim-obs-v1"`）**:
  - `daily_trace`（UTF-8 JSONL）: `record_type="header"`（1行）＋ `record_type="daily"`（各日 `day`, `next_rng`, `state_digest`, `state`, `timing`, `detail`）＋ `record_type="footer"`（1行）。終端のみの資料（`trace_granularity="terminal_only"`）は全日保証不可（`未実施` → 終了値 `3`）。
  - C02 4表（UTF-8 CSV、未知列・重複見出し・列数不一致・`bool`/`NaN` は終了値 `2`）:
    - `balances`: `day,owner,asset_kind,asset_id,opening,closing,unit`（`asset_kind` は `cash`/`escrow` [`unit=G`] または `stock`/`in_transit`/`reserved` [`unit=qty`]）
    - `transactions`: `tx_id,day,event_type,shipment_id,delivery_id,product,qty,from_owner,to_owner,edge_id,cash_amount,notes`
    - `reservations`: `event_id,day,action,reservation_id,kind,owner,product,qty,shipment_id,delivery_id`
    - `settlements`: `settlement_id,day,action,escrow_id,shipment_id,delivery_id,payer,payee,amount`
- **照合単位・丸め**: 途中丸めなし。既存 5a/5c/5d に合わせ、金額（`G`: `cash`, `escrow`）は絶対許容差 `1e-7`（`5a eq` 準拠）、物量・予約数（`qty` / 個: `stock`, `in_transit`, `reserved`）は絶対許容差 `1e-8`（`5a/5d` 準拠）で所有者別・商品別・日別に突合します（総額一致のみで合格としません）。
- **同梱最小例（[`examples/et3a_audit_minimal.json`](examples/et3a_audit_minimal.json)）の事前固定期待値**:
  - Day 119 初期: `A cash=100G, stock(P1)=10`, `B cash=20G, stock(P1)=0`（預託・輸送中・予約すべて `0`）。
  - Day 120 期末: `A` が `B` へ `P1` 3個出荷（`SH1`）、`B` が `6G` 預託（`ESC1`）・到着予約3個（`RES1`）→ `A cash=100G, stock=7, in_transit=3`, `B cash=14G, escrow=6G, stock=0, reserved=3`。
  - Day 121〜127 期末: `SH1` 全着（`DL1`）・予約解除・売手決済完了 → `A cash=106G, escrow=0G, stock=7, in_transit=0`, `B cash=14G, escrow=0G, stock=3, reserved=0`。C01 は8日とも共通状態・`next_rng`（`197902701..197902708`）完全一致。
- **終了値優先順位（`2 -> 1 -> 3 -> 0`）**: `2`=計画/入力形式不正・未知列・パス逸脱・リンク・上書き・IO障害、`1`=比較不一致・検算NG・欠番/重複/逆順、`3`=原本欠落・SHA-256不一致・必須資料一式欠落・終端のみで全日証拠不足、`0`=要求検査（1件以上）全件成功。

### C03 / ET-3b 実案件（`#106`）への引渡し条件

- `#106` 担当は原本削除前に同一環境で照合できるよう、**対象コード SHA・起動設定・実行終了記録・原本 JSONL/ログの SHA-256・既存監査結果と原本の対応**を保全してください（巨大原本は Git 非登録）。
- ET-3b では同一原本を既存監査と本ツール（専用変換アダプタ経由）の双方へ渡し、判定・初差・集計値を突合します。原本が不在の場合は `未実施` とし、無断での再走・再生成や指標採否・期待値の自動変更は行いません（60更新走行を T3 と呼ばず、T3/T4 は正式採用検討時に別途判断）。

## ET-3b: 実原本接続・旧監査照合（`infra-audit` / `schema = "et3b-infra-v1"`）

`#106`（`MR-5b-2e-1a-5d-2`）の `5d` / `5d2` 形式原本 JSONL・実行ログ・旧監査集計を**読取専用・逐次処理**で照合する専用入口です。既存の `audit`（ET-3a `et3-audit-v1` / `fixture` 限定）は無改変のまま維持します。

- **ET-3b 予算**: Godot 版確認・起動・新規経済更新は**常に 0**。Git 操作・ネットワーク通信・任意スクリプト実行なし。
- **対象範囲（U0〜U2 先行実装時点）**: 模擬データ（`data_class: "fixture"`）で接続検証済み。実データ（`data_class: "real"`）は `#106` U2〜U4 の原本生成後の U3〜U4 で接続します。
- **5d `run.gd` 継承関係（U0 確認済み）**: `5d_infra_queue_run.gd` → `5b2e1a2_carrier_position_run.gd` → `5b2e1_staple_diagnosis_run.gd` → `5b2d_logistics_evaluation_run.gd` → `5b2a_relay_foundation_run.gd`（`5a`/`5c`/`5d` 監査は読取専用で参照、無改変）。

```bash
python3 -B -m tools.economy_test_lab infra-audit \
  --plan tools/economy_test_lab/examples/et3b_infra_minimal.json \
  --out /tmp/et3b_out \
  --json
```

### 原本キー → 単位 → 変換 → 検査 ID → 不足時の扱い（U0 対応表）

| 原本キー（`5d-jsonl-v1`） | 単位 | ET-3b 内部変換 | 検査 ID | 不足・異常時の扱い |
| --- | --- | --- | --- | --- |
| `header.seed`, `header.initial.day`, `header.initial.launch.queue` | 整数 / 設定辞書 | 計画の `seed`/`initial_day`/`settings` と突合。`I2〜I5`=8刻み/サイズ、`I6〜I8`=16刻み/サイズ（混在拒否） | `c01:provenance`, `c02:*:capacity_ledger` | 計画と不一致または単位混在 → 終了値 `2`（形式/契約）または `3`（由来不一致） |
| `header.master.fingerprint`, `header.geo` | 64桁16進 | 計画の `master_fingerprint` / `geo_fingerprint` と照合 | `c01:provenance` | 不一致 → `未実施` / 由来不一致（終了値 `3`） |
| `daily.day`, `shipment.day`, `received.day` | 絶対日（整数） | `day = initial_day + i`, `shipment.day = day - 1`, `received.day = day` を逐次検証 | `c01:day_continuity`, `c02:*:day_continuity` | 欠番・重複・逆順・日付不整合 → `NG`（終了値 `1`、初差日と元行番号記録） |
| `daily.*`（除外パス以外） | JSON 値 | 事前登録済み時刻系（`timing.*`, `us`, `elapsed` 等）および `next_rng*` を除き逐次比較。乖離後の再収束日も追跡 | `c01:daily_state`, `c01:excluded_diff` | 未知差分 → `NG`（終了値 `1`、初差・元行記録）。意図的方式差（例: `I5` 対 `I7`）は `対象外` |
| `daily.next_rng_state` / `next_rng_output` ＋ `rng_stage`, `rng_generator`, `rng_consuming` | 内部状態 / 出力整数 | **生の内部状態と次出力値を別キーで厳密分離**。両側とも非消費・同段階・同生成器の場合のみ全日比較 | `c01:daily_rng` | `footer.rng` のみ・片側欠落・消費観測 → `未実施`（終了値 `3`、補完禁止）。不一致 → `NG`（終了値 `1`） |
| `footer.complete`, `footer.day`, `footer.rng`, `footer.digest` ＋ log `PASS`/`ERROR` | 真偽 / 整数 / 64桁 | 終端日・最終 digest・最終 rng・ログの `ERROR` 件数 0・`PASS <final_day>` を照合 | `c01:terminal` | 終端のみ原本（`terminal_only`）でも照合可。ログ不一致/ERROR → `NG`（終了値 `1`） |
| `shipment.jobs[*]`（`job_id`, `src`, `dest`, `pid`, `quantity`, `size`, `goods`/`ask`, `fee`, `freight`, `reserved_goods`, `payer`） | 個 / G / サイズ | 初回出荷として登録。契約時売手都市 `src` を原出荷元として固定。買手預託残高 `escrow[src] += goods` | `c02:*:jobs_and_flow`, `c02:*:origin_immutability`, `c02:*:escrow_and_settlement` | `job_id` 重複・負額・出荷元欠落/不正 → `NG`（終了値 `1`） |
| `shipment.resumed[*]`（`job_id`） | ID 列 | 待機からの再出発として計上（初回出荷・最終着荷に加算しない） | `c02:*:jobs_and_flow` | 未知 ID / 重複再出発 → `NG`（終了値 `1`） |
| `received.edges[*]`（`[job_id, edge_id, from_city, to_city, ...]` または辞書形式） | ID / G | 中継辺通過として計上（最終着荷と区別）。辞書形式の `src`/`origin` が原出荷元と一致することを検証 | `c02:*:jobs_and_flow`, `c02:*:origin_immutability` | 中継時の出荷元変更 → `NG`（終了値 `1`、初差・元行記録） |
| `received.jobs[*]`（`job_id`, `src`, `dest`, `pid`, `quantity`, `goods`, `eta`, `reserved_goods`） | 個 / G / 日 | 最終着荷として計上。買手預託を解除し売手へ支払（二重決済を拒否）。`src` 固定を検証 | `c02:*:jobs_and_flow`, `c02:*:escrow_and_settlement`, `c02:*:origin_immutability` | 未出荷着荷・二重決済・預託/元本不一致・出荷元変更 → `NG`（終了値 `1`） |
| `bg[job_id]`（`state`, `src`, `dest`, `pid`, `quantity`, `eta`, `reserved_goods`） | 個 / G / 日 | 期末未着（`transit`＋`waiting`）として日次連続性 `sent - arrived == pending_end - pending_prev` を検証 | `c02:*:jobs_and_flow`, `c02:*:escrow_and_settlement` | 収支不一致・`src` 変更・`eta<=day` → `NG`（終了値 `1`） |
| `receipts[job_id]`（`remaining`, `eta`, `city`, `pid`, 任意 `owner`）＋ `protected` | 個 / 日 / ID | 買手到着予約（`receipts`）と売手保護在庫（`protected`）を分離し現物へ再加算しない | `c02:*:reservations` | 予約欠落・余剰・数量/都市/商品/予約者(`owner`)入替 → `NG`（終了値 `1`） |
| `funds`（`player`, `private`, `public`） | G | 総額（`94,700G` 等）だけで合格にせず、所有者別負残禁止・預託込み整合を検証（明細欠落時は純増減のみ） | `c02:*:escrow_and_settlement` | 負残高・不整合 → `NG`（終了値 `1`）。所有者別明細不足 → `未実施`（終了値 `3`） |
| `origin_ticks`（キー `edge_id\|origin_city_id` ごとに `prev`, `added`, `overflow`, `used`, `closing`, 任意 `materialized`）＋ `blocked_edges` | 16刻み/サイズ（`I6〜I8`） | `prev + added - overflow - used == closing`、負残禁止、`used == 16 * Σsize(辺出発)`、封鎖時変動禁止。未実体化と欠測を分離 | `c02:*:capacity_ledger` | 式不一致・負残・封鎖時変動・出発ありキー欠落 → `NG`（終了値 `1`）。`I6〜I8` で台帳自体欠落 → `未実施`（終了値 `3`） |
| `shipment.ticks`（無向街道 ID → 残刻み） | 8刻み/サイズ（`I2〜I5`） | `I2〜I5` の街道共有枠。日次残高非負と出発控除を確認（産地別列は要求しない） | `c02:*:capacity_ledger` | 負残・欠落 → `NG`（終了値 `1`）/ 補助明細なし → `未実施`（終了値 `3`） |
| `legacy_audit` JSON（`auditor_version`, `target_raw_sha256`, `verdict`, `totals`, `windows`, `first_diff`） | 件数 / G / 判定 | 同一 `target_raw_sha256` の場合に全期間・20更新窓（前窓末未着を繰越）で新旧突合。旧集計のみの項目は `集計一致` と明示 | `c03:provenance`, `c03:full_period`, `c03:windows` | `target_raw_sha256` 不一致 → 終了値 `3`。件数/判定/初差不一致 → `NG`（終了値 `1`） |

### `#106`（`MR-5b-2e-1a-5d-2`）側へ引き渡す取得項目（実案件接続前に確認必須）

1. **条件別プロヴェナンス**: `run_id`, `baseline_code_sha`, `target_code_sha`, `observer_code_sha`, `godot_version`（完全版文字列）, `godot_binary_sha256`, `seed`, `initial_day`（`119`）, `updates`（U2=`120` or `8` / U3=`60`）, `settings`（`mode`, `factor`, `preserve`, `threshold`, `instrumentation.enabled`, `instrumentation.detail`, `capacity_unit`）, `master_fingerprint`, `geo_fingerprint`, `exit_code`, `pass_day`, `error_count`, `final_digest`, `final_rng`。
2. **原本ファイル参照（相対パス・byte サイズ・SHA-256）**:
   - `raw_jsonl`: 原本 JSONL（Git 外保全）。`I6〜I8` では 16刻み/サイズ単位の `origin_ticks`（`edge_id|origin_city_id` ごとの `prev`/`added`/`overflow`/`used`/`closing`）および `blocked_edges` を含むこと。
   - `run_log`: `Godot` 完全版・`autonomy PASS <day>`・`ERROR` 行の確認用ログ。
   - `aux_observations`（任意）: 別ファイルに出力した補助観測がある場合のみ。
   - `legacy_audit`（C03 用）: 旧監査の版・判定・全期間/20更新窓集計・`first_diff`・対象原本の `target_raw_sha256`。
3. **非消費の日次乱数観測**: `c01:daily_rng` の全日照合を有効にする場合のみ、既存乱数列を変えない非消費観測（`next_rng_state` または `next_rng_output`, `rng_stage`, `rng_generator`, `rng_consuming: false`）を両側同段階で出力すること。**取得不能な場合は観測用 `randi()` を追加せず `footer.rng` のみで終端照合とし、`c01:daily_rng` は `未実施` として報告**します。
4. **未実体化キーの表現**: `#106` の遅延実体化において、未利用で生成されていない `(edge_id, origin_city_id)` は出力省略して構いません（ET-3b は「未利用＝未実体化」と「出発あり・既実体化後の消失＝欠測」を区別します）。

### 最小入力 JSON 例

同梱の [`examples/et3b_infra_minimal.json`](examples/et3b_infra_minimal.json) を参照してください（`data_class: "fixture"`, `raw_format: "5d-jsonl-v1"`, `check_scopes: ["c01", "c02", "c03"]`）。終了値優先順位は `2（形式/IO/隔離） -> 1（不一致/完備範囲欠落） -> 3（証拠不足/由来不一致） -> 0（要求全件成功）` です。

