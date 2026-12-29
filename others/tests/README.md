# テスト資料（tests）

新規・更新した機能の操作手順、期待結果、実施結果を保存します。
実装PRではテスト結果を本文にも記載し、実画面確認していない項目をOKと扱いません。

命名例: `gom_weekly_market_test_2026-11-22.txt`
状態: OK / NG / 未実施 / 対象外
番号例: A-01、A-02、B-01（途中の項目番号を振り直さない）

- [Phase 4-A 検証票](gom_phase4a_same_day_departure_test_2026-11-26.txt)：同日再出発・回帰・交易テンポ（ヘッドレス結果記録済み、Windows実機確認待ち）

- [Phase 4-C-01 経済CSV検証票](gom_phase4c01_economy_csv_test_2026-11-27.txt)：[検証実績](gom_c01_results.txt)・[120日間の指定日比較](gom_c01_snapshots.txt)（Windows動作確認完了：ユーザー報告、個別項目未記録）

- [Phase 4-C-01b-1 物流計測検証票](gom_phase4c01b1_economy_telemetry_test_2026-11-27.txt)：ON/OFF同一性・120日計測・実機回帰（[120日実測](gom_c01b1_logistics_results.txt)、Windows動作確認完了：ユーザー報告、個別項目未記録）

- [Phase 4-C-01b-2 委託輸送検証票](gom_phase4c01b2_commission_logistics_test_2026-11-27.txt)：報酬保存・セーブ互換・4条件120日比較（[実測表](gom_c01b2_logistics_results.txt)、Windows実機待ち）

- [Phase 4-C-01b-S 検証票](gom_phase4c01bs_save_v3_test_2026-11-27.txt)：保存復元・旧版移行・CSV更新・ファイル保護（結果追記済み、Windows実機確認待ち）

- [Phase 4-C-01b-E2 検証票](gom_phase4c01be2_economic_flows_test_2026-11-30.txt)：収支照合と120日・360日分析（未実施）

- [Phase 4-C-01b-E4 検証票](gom_phase4c01be4_demand_test_2026-11-30.txt)（[比較結果](gom_c01be4_demand_results.txt)、Windows実機待ち）

- [Phase 4-C-01b-E5-1 検証票](gom_phase4c01be51_external_trade_test_2026-11-30.txt)（[比較結果](gom_c01be51_external_trade_results.txt)、Windows確認待ち）

- [Phase 4-C-01b-E5-2b 検証票](gom_phase4c01be52b_finance_ledger_test_2026-11-30.txt)（[資金変異監査](gom_c01be52b_finance_audit.txt)、[検証・比較結果](gom_c01be52b_finance_results.txt)）

- [Phase 4-C-01b-E5-2c-1 検証票](gom_phase4c01be52c1_private_finance_test_2026-11-30.txt)（[検証・比較結果](gom_c01be52c1_private_finance_results.txt)、Windows確認待ち）

- [E5-2c-2a NPC資金還流検証票](gom_phase4c01be52c2a_npc_recirculation_test_2026-11-30.txt)（[検証・比較結果](gom_c01be52c2a_npc_recirculation_results.txt)、Windows確認待ち）

- [経済テスト運用](economy_test_policy.txt)（T1～T4、要約・詳細分離）
- [E5-2c-2b 都市公共支出検証票](gom_phase4c01be52c2b_public_spending_test_2026-11-30.txt)（[要約](gom_c01be52c2b_public_spending_summary.txt)・[比較](gom_c01be52c2b_public_spending_comparison.csv)・[都市別](gom_c01be52c2b_public_spending_city_summary.csv)・[NPC別](gom_c01be52c2b_public_spending_npc_summary.csv)・[実行負荷](gom_c01be52c2b_public_spending_load_metrics.csv)、Windows確認待ち）

- [E5-3 外部交易調整検証票](gom_phase4c01be53_external_balance_test_2026-11-30.txt)（[要約・再現手順](gom_c01be53_external_balance_summary.txt)・[比較](gom_c01be53_external_balance_comparison.csv)・[商品](gom_c01be53_external_balance_product.csv)・[地域商品](gom_c01be53_external_balance_region_product.csv)・[交易拠点商品](gom_c01be53_external_balance_gateway_product.csv)・[都市](gom_c01be53_external_balance_city.csv)・[経路](gom_c01be53_external_balance_route.csv)・[取引品目](gom_c01be53_external_balance_trade_item.csv)・[停止検証](gom_c01be53_external_balance_outage.csv)・[負荷](gom_c01be53_external_balance_load_metrics.csv)、Windows確認待ち）

- [E5-2c-3a 有限資金検証票](gom_phase4c01be52c3a_finite_finance_test_2026-12-01.txt)（[要約・再現手順](gom_c01be52c3a_finite_summary.txt)・[比較](gom_c01be52c3a_finite_comparison.csv)・[都市別](gom_c01be52c3a_finite_city_finance.csv)・[NPC別](gom_c01be52c3a_finite_npc.csv)・[商品別](gom_c01be52c3a_finite_product.csv)・[資金制約](gom_c01be52c3a_finite_limits.csv)・[負荷](gom_c01be52c3a_finite_load_metrics.csv)、Windows確認待ち）

- [3a 産業需要・NPC物流判断分離 検証票](gom_phase4c01b3a_industry_demand_test_2026-12-01.txt)（[検証要約](gom_c01b3a_industry_demand_summary.txt)・[比較](gom_c01b3a_industry_demand/comparison.csv)・[都市](gom_c01b3a_industry_demand/city.csv)・[商品](gom_c01b3a_industry_demand/product.csv)・[工房](gom_c01b3a_industry_demand/industry.csv)・[原料](gom_c01b3a_industry_demand/industry_input.csv)・[NPC](gom_c01b3a_industry_demand/npc.csv)・[負荷](gom_c01b3a_industry_demand/load.csv)、Windows確認待ち）

- [3a-R-1 注文管理基盤 検証票](gom_phase4c01b3ar1_orders_test_2026-12-01.txt)／[結果・再現手順](gom_c01b3ar1_orders_summary.txt)／[詳細集計](gom_c01b3ar1_orders/)

- [3a-R-2 購入注文と物流NPCの接続 検証票](gom_phase4c01b3ar2_purchase_test_2026-12-02.txt)／[検証結果](gom_c01b3ar2_purchase_summary.txt)／[詳細集計](gom_c01b3ar2_purchase/)

- [3a-R-3 売却注文と物流NPCの接続 検証票](gom_phase4c01b3ar3_dual_test_2026-12-02.txt)／[検証結果](gom_c01b3ar3_dual_summary.txt)／[詳細集計](gom_c01b3ar3_dual/)

- [3b 混載輸送 検証票](gom_phase4c01b3b_mixed_test_2026-12-02.txt)／[検証結果](gom_c01b3b_mixed_summary.txt)／[詳細集計](gom_c01b3b_mixed/)

- [3c-1 営業倉庫共通基盤 検証票](gom_phase4c01b3c1_warehouse_test_2026-12-03.txt)／[検証結果](gom_c01b3c1_warehouse_summary.txt)／[詳細集計](gom_c01b3c1_warehouse/)

- [3c-2 広域物流・中継輸送 検証票](gom_phase4c01b3c2_relay_test_2026-12-03.txt)／[検証結果・再現手順](gom_c01b3c2_relay_summary.txt)／[詳細集計](gom_c01b3c2_relay/)

- [3c-2-R 中継輸送の履行・滞留改善 検証票](gom_phase4c01b3c2r_recovery_test_2026-12-03.txt)／[検証結果・再現手順](gom_c01b3c2r_recovery_summary.txt)／[詳細集計](gom_c01b3c2r_recovery/)

- [C-02a 経済全体の現状診断 検証票](gom_phase4c02a_economy_diagnosis_test_2026-12-06.txt)／[診断・再現手順](gom_c02a_economy_diagnosis_summary.txt)／[詳細結果](gom_c02a_economy_diagnosis/)

- [C-02b-1 物流報酬・旅費の感度比較 検証票](gom_phase4c02b1_logistics_sensitivity_test_2026-12-07.txt)／[結果・再現手順](gom_c02b1_logistics_sensitivity_summary.txt)／[詳細集計](gom_c02b1_logistics_sensitivity/)

- [C-02b-2a 物流NPCの滞留・配置・競合診断 検証票](gom_phase4c02b2a_carrier_diagnosis_test_2026-12-07.txt)／[結果要約](gom_c02b2a_carrier_diagnosis_summary.txt)／[集計](gom_c02b2a_carrier_diagnosis/README.md)

- [C-02b-2b 広域探索・競合回避 検証票](gom_phase4c02b2b_carrier_search_test_2026-12-07.txt)／[結果要約](gom_c02b2b_carrier_search_summary.txt)／[集計](gom_c02b2b_carrier_search/README.md)。

- [C-02b-2c 採算・混載・出発待機判断 検証票](gom_phase4c02b2c_carrier_efficiency_test_2026-12-07.txt)／[結果要約](gom_c02b2c_carrier_efficiency_summary.txt)／[集計](gom_c02b2c_carrier_efficiency/README.md)。

- [C-02c-1 A マスター検証手順](gom_phase4c02c_a_master_test_2026-12-08.txt)：A0正本照合・厳格読込・異常系・120日回帰・保存復元（未実施）。

- [C-02c-1 B 生産基盤検証手順](gom_phase4c02c_b_production_test_2026-12-08.txt)：定格2232明細、単体/異常系、旧120日回帰、独立生産360日（未実施）。

- [C-02c-1 C 生活需要検証手順](gom_phase4c02c_c_household_test_2026-12-08.txt)：2232明細・価格/代替/延期・独立状態復元・旧120日回帰・独立360日（未実施）。

- [C-02c-1 D-1 市場・生産・生活消費統合検証手順](gom_phase4c02c_d1_market_test_2026-12-08.txt)：全2232定格、初期市場/備蓄、原子性、旧120日、新360日4条件（未実施）。

- [D-2a 価格形成・生活需要価格接続 検証手順](gom_phase4c02c_d2a_price_test_2026-12-08.txt)／[検証結果](gom_c02c_d2a_price_summary.txt)：PR #53検証済み。

- [O-0 経済観測・結果分析ビューア 検証手順](gom_phase4c_observer_o0_test_2026-12-08.txt)／[実データ検証結果](gom_observer_o0_summary.txt)／[再現手順](../../tools/economy_observer/README.md)。

- [D-2b 需給予測・整数注文・既存陸運統合 検証手順](gom_phase4c02c_d2b_land_test_2026-12-08.txt)／[結果](gom_c02c_d2b_land_summary.txt)／[観測契約](gom_c02c_d2b_observation_contract.txt)：PR #56マージ済み、追加復元検証含む。

- [O-1a 可変価格観測 検証票](gom_phase4c_observer_o1a_test_2026-12-08.txt)／[結果](gom_observer_o1a_summary.txt)：PR #57マージ済み。

- [D-2c 発注方式比較・商機評価 検証手順](gom_phase4c02c_d2c_order_comparison_test_2026-12-08.txt)／[検証結果・再現](gom_c02c_d2c_order_summary.txt)／[観測契約](gom_c02c_d2c_observation_contract.txt)。

- [O-1b 物流・注文・NPC観測 検証票](gom_phase4c_observer_o1b_test_2026-12-08.txt)／[作業進捗](gom_observer_o1b_work_progress.txt)／[検証結果・再現](gom_observer_o1b_summary.txt)。Windows実機：計算/DB/直接serve/閲覧成功、bat未解決。
- [D-3a 通常売買・移動・ゲーム画面 検証票](gom_phase4c02c_d3a_game_test_2026-12-08.txt)／[作業進捗](gom_c02c_d3a_game_work_progress.txt)／[検証結果](gom_c02c_d3a_game_summary.txt)／[Windows起動・再現](gom_c02c_d3a_game_reproduce.md)。
- [D-3b-1 契約共通基盤・商品調達 検証票](gom_phase4c02c_d3b1_contract_foundation_test_2026-12-09.txt)／[進捗](gom_c02c_d3b1_contract_work_progress.txt)／[結果](gom_c02c_d3b1_contract_summary.txt)／[起動と再現](gom_c02c_d3b1_contract_reproduce.md)。
- [MR-0 市場再構築準備・共通境界 検証票](gom_phase4c02c_mr0_market_foundation_test_2026-12-09.txt)／[進捗](gom_c02c_mr0_market_foundation_work_progress.txt)／[結果](gom_c02c_mr0_market_foundation_summary.txt)／[再現](gom_c02c_mr0_market_foundation_reproduce.md)。T1/T2代表OK、T3/T4対象外。
- [MR-1 在庫・用途別配分 検証票](gom_phase4c02c_mr1_purpose_stock_test_2026-12-10.txt)／[進捗](gom_c02c_mr1_purpose_stock_work_progress.txt)／[結果](gom_c02c_mr1_purpose_stock_summary.txt)／[再現](gom_c02c_mr1_purpose_stock_reproduce.md)／[都市・商品集計](gom_c02c_mr1_purpose_stock_120/README.md)。T1/代表T2 OK、T3/T4対象外。
- [MR-2 需要・注文管理 検証票](gom_phase4c02c_mr2_purpose_orders_test_2026-12-10.txt)／[進捗](gom_c02c_mr2_purpose_orders_work_progress.txt)／[結果](gom_c02c_mr2_purpose_orders_summary.txt)／[再現](gom_c02c_mr2_purpose_orders_reproduce.md)／[全国・Pilton・都市商品用途集計](gom_c02c_mr2_purpose_orders_120/README.md)。T1/代表T2 OK、T3/T4対象外。
- [MR-3 地域相場・価格形成 検証票](gom_phase4c02c_mr3_regional_price_test_2026-12-11.txt)／[進捗](gom_c02c_mr3_regional_price_work_progress.txt)／[結果](gom_c02c_mr3_regional_price_summary.txt)／[再現](gom_c02c_mr3_regional_price_reproduce.md)／[集計](gom_c02c_mr3_regional_price_120/README.md)。T1/代表T2 OK、T3/T4対象外。
- [MR-3a 検証票](gom_phase4c02c_mr3a_local_supply_test_2026-12-12.txt)／[進捗](gom_c02c_mr3a_local_supply_work_progress.txt)／[結果](gom_c02c_mr3a_local_supply_summary.txt)／[再現](gom_c02c_mr3a_local_supply_reproduce.md)／[120日監査](gom_c02c_mr3a_local_supply_120/audit.json)／[都市商品別](gom_c02c_mr3a_local_supply_120/chain.csv)。

- MR-4 [手順書](gom_phase4c02c_mr4_player_trade_test_2026-12-13.txt) / [監査](gom_c02c_mr4_player_trade_audit.txt) / [起動・再現](gom_c02c_mr4_player_trade_reproduce.md) / [結果](gom_c02c_mr4_player_trade_summary.txt) / [比較](gom_c02c_mr4_player_trade_120/comparison.json) / [進捗](gom_c02c_mr4_player_trade_work_progress.txt)

- MR-5b-1 [検証票](gom_phase4c02c_mr5b1_carrier_test_2026-12-14.txt) / [進捗](gom_c02c_mr5b1_carrier_work_progress.txt) / [再現](gom_c02c_mr5b1_carrier_reproduce.md) / [結果](gom_c02c_mr5b1_carrier_summary.txt) / [比較表](gom_c02c_mr5b1_carrier_120/)

- [EV-0 イベント技術監査 検証票](gom_ev0_event_audit_test_2026-12-14.txt)／[進捗](gom_ev0_event_audit_work_progress.txt)：監査未着手。経済長期試験対象外。
