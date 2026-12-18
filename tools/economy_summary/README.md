# 経済試験のCSVを絞って読む

リポジトリ直下で Python 3.9 以上を使用。追加パッケージ不要。入力は UTF-8（BOM可）の見出し付きCSV。標準出力にJSON、失敗時は標準エラーと非ゼロ終了。ゲーム・観測ビューア・原本を変更しない。Godotの試験を走らせる機能はない。

## 1. 知りたい列だけ集計する

まずCSVの見出しと行の単位を確認する。下記は **中継の担当区間別** の empty_cost を mode ごとに集計する例で、営業空荷全体や親契約総額とは異なる。

```sh
python tools/economy_summary/summarize.py others/tests/gom_c02c_mr5b2c_relay_profit_contracts.csv --group mode --metric empty_cost --limit 2
```

指定した数値列の件数、合計、最小、最大、負数件数、先頭の負数例（各組既定3、0〜100件、lineは見出し込みのレコード末尾行）を返す。負数の意味は指標次第。異常とは限らない。金額の集計値は十進文字列。金額等は絶対値1e18以下の通常のゲーム出力を想定。グループ数に比例して出力が増える。日次残高の合計や、区間ごとに繰り返す親の数量の合計を取らない。期間が重なる比較表も一括で加算しない。

## 2. 既存の中継試験結果を照合する

```sh
python tools/economy_summary/summarize.py others/tests/gom_c02c_mr5b2c_relay_profit_contracts.csv --relay contracts --compare others/tests/gom_c02c_mr5b2c_relay_profit_comparison.csv
python -B -m unittest discover -s tools/economy_summary
```

- contracts（MR-5b-2c）は mode × parent、支払は paid。比較表と完了組数・赤字区間数・区間最低純益・区間純益合計を照合。
- legs（MR-5b-2d）は mode × job、支払は reward。次の例は当該CSVを取得済みの環境で実行。BとCは別々に実行する。release が両端を含む指定範囲の担当区間だけを対象とする。比較表は lo/hi が一致する行に限り、legs・relay_done・parent_net を照合する。期間途中の片側区間があると親完了の扱いが違うため、比較には全件が完結した期間を使う。

```sh
python tools/economy_summary/summarize.py others/tests/gom_c02c_mr5b2d_logistics_evaluation_B_legs.csv --relay legs --window 120 179 --compare others/tests/gom_c02c_mr5b2d_logistics_evaluation_B_comparison.csv
```

同じ親で leg 1・2 の担当が異なること、重複、支払 − spent = net を検査する。金額の絶対許容差は 0.000001、件数は完全一致。片側だけの親は single_legs に数え、比較時はエラー。比較なしでは観測範囲の要約のみ。空期間や必須値欠損をゼロとして補完しない。比較モードの不足、重複、不一致も失敗する。検査は最初のエラーで停止する。

## 3. 判断を残す

対象コードSHA、seed、設定、開始日・期間、入力パス、集計版、コマンドを試験結果から辿れるようにする。出力の examples から原本の担当・親・日を特定して前後の台帳を確認する。異なるseedの同名modeを混ぜない。入力表同士の共通の欠落、重複していない誤記、全資金保存や乱数互換はこの照合だけでは検出できない。[経済テスト運用](../../others/tests/economy_test_policy.txt)と個別検証票の独立検算を維持する。
