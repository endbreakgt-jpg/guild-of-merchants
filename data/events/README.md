# EV-1a 隔離イベントデータ (`data/events/`)

本ディレクトリは EV-1a「共通イベント実行基盤」の隔離試験用 fixture（JSON 制御定義および CSV 台本）を格納する。
既存の `data/dialogs.csv`、`data/events_travel.csv`、`data/events_daily.csv`、`data/calendar_events.csv` とは完全に分離されている。

## 構成

- `fixtures/ev1a_events.json`: 試験用イベントカタログ（`schema_version=1`）。
- `fixtures/dialogs/travel_dialogs.csv` + `.csv.import`: 移動系イベント台本。
- `fixtures/dialogs/personal_dialogs.csv` + `.csv.import`: 個人系イベント台本。

## CSV 作成規約

- 列構成は `data/dialogs.csv` と同一の `id,seq,speaker,text,portrait`。
- `id` は `evt_` 始まりとし、同一 `id` は 1 つの CSV ファイル内にまとめる。
- 選択肢ラベル用 `id` は 1 行（1 レコード）のみとし、`speaker` と `portrait` は空にする。
- `speaker=DEV` は禁止。
- Godot の `csv_translation` による `.translation` 自動生成を防ぐため、新規 CSV には `importer="keep"` の `.csv.import` を同梱する。
