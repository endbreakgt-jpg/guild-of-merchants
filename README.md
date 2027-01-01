# Guild of Merchants　M2 実装前監査用

最初に [監査依頼と設計案](gom_m2_design_audit_2027-01-01.txt) をお読みください。末尾の第8節に回答の希望形式があります。

基準は main の PR #124 マージ時点（56f802974ae5f5a215ceadef78e34c0fbbe5e9cb）。設計案は将来の変更で、収録コードは比較元です。全40ファイルを元のパスのまま抜粋しました。対象とGit blob SHAは [一覧](MANIFEST.tsv) を参照してください。

- 既存設計と観測値は others/specs と others/tests にあります。
- scripts/world.gd は大きいため、水運は _tick_water_logistics、外部取引は _external_trade、試験分岐は _is_purpose_stock_trial を検索してください。
- 所有済み貨物の決済は scripts/mr5b_dispatch.gd と finance_system.gd、部分受注は player_contract_system.gd、在庫と注文は purpose_stock.gd と purpose_orders.gd が入口です。
- 経済試験の生産設定は data/economy_v1、旧航路は data/water_routes.csv、域外取引は data/external_trade/balanced_v1 にあります。

静的レビュー専用。依存関係の全量、素材、実行環境、原本ログは含みません。未収録の機能は確認不能として扱ってください。このブランチをmainへマージしないでください。履歴を除くにはこのブランチのZIP、または --depth 1 --single-branch で取得してください。
