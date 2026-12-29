# 設計・仕様資料（specs）

**経済設計の入口**　[経済基本設計書 v1.0](../specs/gom_economy_basic_design.txt) ｜ [旧版6件と移行先](../archive/economy/2026-12-29/README.md)

市場・在庫は第3〜4節、価格は第5節、物流・NPC・資金は第6〜8節、収益・保留事項は第9〜11節。以下の工程別記録は各作成時点のものです。

作成当時の仕様判断と設計方針を保存するディレクトリです。
**コードの実装状況はGitHubの対象ブランチと `../引継.txt` を優先**してください。
番号は従来の資料名と対応します。内容の削除・実装済み扱いはしていません。

01 全体仕様・縦スライス
02 契約・商館・NPC
03 取引・市場・委託・定期市（旧版）
04 評判・信用・商人ランク
05 移動・ルート選択・コスト配分
06 会話UI・モーダル入力
07 イベントダイス
08 港都市・港湾物流
09 ギルド／商館倉庫
10 経済プラスα（旧計画）
11 MAP画面設計

各仕様の最新版を明示する場合は、ファイルを上書きする前に関連コード・引継との差分を確認してください。

- [Phase 4-A 到着日の再出発制限撤廃](gom_phase4a_same_day_departure_spec_2026-11-26.txt)：05・11の補足仕様／実装計画（Windows実機確認待ち）

- [Phase 4-B 平常時経済設計](gom_phase4b_economy_design_2026-11-27.txt)：全体MAP・商品・都市・市場規模の設計
- [Phase 4-C-01 経済CSV調整](gom_phase4c01_economy_csv_spec_2026-11-27.txt)：既存36品の調整。採用値は[設定比較表](gom_c01_parameters.txt)、全24都市は[理論収支表](gom_c01_balance.txt)。

- [Phase 4-C-01b-1 物流計測仕様](gom_phase4c01b1_economy_telemetry_spec_2026-11-27.txt)：NPC・水運・工房・市場の計測基盤（実装済み）

- [Phase 4-C-01b-2 委託輸送型NPC仕様](gom_phase4c01b2_commission_logistics_spec_2026-11-27.txt)：都市金庫による報酬・需給判断・空荷移動（実装済み）

- [Phase 4-C-01b-S 保存対象台帳](gom_phase4c01bs_save_state_inventory_2026-11-27.txt)／[セーブver.3仕様](gom_phase4c01bs_save_v3_spec_2026-11-27.txt)：マスター分離・旧版移行・安全な保存復元（実装済み）

- [Phase 4-C-01b-E2 世界経済収支計測仕様](gom_phase4c01be2_economic_flows_spec_2026-11-30.txt)：商品・都市財政・経済活動の計測拡張（未実装）

- [Phase 4-C-01b-E4 需要・消費再設計](gom_phase4c01be4_demand_spec_2026-11-30.txt)／[E5 MAP外交易設計方針](gom_phase4c01be5_external_trade_design_2026-11-30.txt)（未実装）

- [Phase 4-C-01b-E5-1 MAP外交易共通基盤](gom_phase4c01be51_external_trade_spec_2026-11-30.txt)／[E5-2以降 財政・民間経済・受発注方針](gom_phase4c01be52_finance_orders_design_2026-11-30.txt)（未実装）

- [Phase 4-C-01b-E5-2b 資金決済・仮想会計](gom_phase4c01be52b_finance_ledger_spec_2026-11-30.txt)／[将来構想：消費者・所得階層・投資](gom_future_consumer_investment_design_2026-11-30.txt)（未実装）

- [Phase 4-C-01b-E5-2c-1 都市民間資金・実決済](gom_phase4c01be52c1_private_finance_spec_2026-11-30.txt)（未実装）

- [E5-2c-2a NPC資金還流](gom_phase4c01be52c2a_npc_recirculation_spec_2026-11-30.txt)／[経済主体の存続・再建・景況可視化](gom_phase4c01be52c_economic_survival_design_2026-11-30.txt)（未実装）

- [E5-2c-2b 都市公共支出](gom_phase4c01be52c2b_public_spending_spec_2026-11-30.txt)（未実装）

- [E5-3 外部交易品目・貿易収支調整](gom_phase4c01be53_external_balance_spec_2026-11-30.txt)／[商品追加時の経済調整方針](gom_product_expansion_economy_policy_2026-11-30.txt)（未実装）

- [E5-2c-3a 有限資金共通基盤](gom_phase4c01be52c3a_finite_finance_spec_2026-12-01.txt)（PR #22/23実装済み）

- [3a 産業需要・NPC物流判断分離](gom_phase4c01b3a_industry_demand_spec_2026-12-01.txt)／[検証要約](../tests/gom_c01b3a_industry_demand_summary.txt)（PR #24で実装済み）。

- [3a-R-1 注文管理基盤](gom_phase4c01b3ar1_orders_spec_2026-12-01.txt)／[実装・検証結果](../tests/gom_c01b3ar1_orders_summary.txt)

- [3a-R-2 購入注文と物流NPCの接続](gom_phase4c01b3ar2_purchase_spec_2026-12-02.txt)／[実装・検証結果](../tests/gom_c01b3ar2_purchase_summary.txt)
- [営業倉庫・中継物流・中継貿易の構想](gom_warehouse_relay_trade_design_2026-12-02.txt)（方向性合意、詳細未確定）

- [3a-R-3 売却注文と物流NPCの接続](gom_phase4c01b3ar3_dual_spec_2026-12-02.txt)／[実装・検証結果](../tests/gom_c01b3ar3_dual_summary.txt)

- [3b 混載輸送](gom_phase4c01b3b_mixed_spec_2026-12-02.txt)／[実装・検証結果](../tests/gom_c01b3b_mixed_summary.txt)

- [3c-1 営業倉庫共通基盤](gom_phase4c01b3c1_warehouse_spec_2026-12-03.txt)／[実装・検証結果](../tests/gom_c01b3c1_warehouse_summary.txt)／[暫定配置](gom_c01b3c1_warehouse_placement.txt)

- [3c-2 広域物流・中継輸送](gom_phase4c01b3c2_relay_spec_2026-12-03.txt)／[実装・検証結果](../tests/gom_c01b3c2_relay_summary.txt)

- [3c-2-R 中継輸送の履行・滞留改善](gom_phase4c01b3c2r_recovery_spec_2026-12-03.txt)／[検証結果](../tests/gom_c01b3c2r_recovery_summary.txt)

- [C-02a 経済全体の現状診断](gom_phase4c02a_economy_diagnosis_spec_2026-12-06.txt)／[診断結果](../tests/gom_c02a_economy_diagnosis_summary.txt)
- [経済変動・産業発展・行商体験の構想](gom_dynamic_economy_development_design_2026-12-06.txt)（方向合意・個別仕様未確定）

- [C-02b-1 物流報酬・旅費の感度比較](gom_phase4c02b1_logistics_sensitivity_spec_2026-12-07.txt)／[試験結果](../tests/gom_c02b1_logistics_sensitivity_summary.txt)

- [C-02b-2a 物流NPCの滞留・配置・競合診断](gom_phase4c02b2a_carrier_diagnosis_spec_2026-12-07.txt)／[診断結果](../tests/gom_c02b2a_carrier_diagnosis_summary.txt)

- [C-02b-2b 物流NPCの広域探索・競合回避](gom_phase4c02b2b_carrier_search_spec_2026-12-07.txt)／[結果要約](../tests/gom_c02b2b_carrier_search_summary.txt)／[集計](../tests/gom_c02b2b_carrier_search/README.md)。

- [C-02b-2c 物流NPCの採算・混載・出発待機判断](gom_phase4c02b2c_carrier_efficiency_spec_2026-12-07.txt)／[結果要約](../tests/gom_c02b2c_carrier_efficiency_summary.txt)／[集計](../tests/gom_c02b2c_carrier_efficiency/README.md)。

- [C-02c-1b～1c 商品・生産・地域産業設定](gom_phase4c02c_production_design_2026-12-07.txt)：93品候補、産業・レシピ・24都市配置・物流の設計台帳（暫定案を含む、実装未承認）。

- [C-02c-1d 数量設計ロードマップ・生活消費第一次案](gom_phase4c02c_quantity_plan_2026-12-07.txt)／[93品商品マスター第一次案](gom_c02c_product_master_draft_2026-12-07.txt)：価格/容量は初回試算用に暫定採用。生活消費の数量は検討中。稼働データ変更なし。

- [C-02c-1d-2 基礎生産量第一次案](gom_phase4c02c_base_production_draft_2026-12-07.txt)：36種類候補、規模・共同出力・都市別配置、定格量の試算（未実装）。

- [C-02c-1d-3 加工生産量第一次案](gom_phase4c02c_processing_draft_2026-12-07.txt)：工房50種類・レシピ63件、配置75件、基準原価・参考輸送報酬、全93品の定格入出力照合（設計中、未実装）。

- [C-02c-1d-4 物流能力・輸送費第一次案](gom_phase4c02c_logistics_draft_2026-12-07.txt)：品目/経路別静的搬送負荷、NPC役割・規模・報酬候補、水運・倉庫の再設計案（未実装）。

- [C-02c-1d-5 理論収支第一次診断](gom_phase4c02c_balance_draft_2026-12-07.txt)／[全24都市×93品の2232明細](gom_phase4c02c_balance_city_product_2026-12-07.txt)：定格供給、生活・加工・維持・公共の希望需要、国内陸運・仮水運の静的搬送、基準評価額（設計中、未実装）。

- [C-02c-1d-6 第二次経済モデル・定量調整](gom_phase4c02c_adjustment_draft_2026-12-07.txt)／[都市商品別2232明細](gom_phase4c02c_adjustment_city_product_2026-12-07.txt)：第一次案への差分、全配置・レシピ、需給/物流再計算。次工程1eの暫定基準（未実装）。

- [C-02c-1e 外部市場・交易経路](gom_phase4c02c_external_market_draft_2026-12-07.txt)／[段階実装移行計画](../archive/economy/2026-12-29/specs/gom_phase4c02c_implementation_plan_2026-12-07.txt)：市場/物理経路・140日参考交易・物流再試算。1a～1eで設計を区切り、A0正本統合→A～H実装/試験後に財布/所得設計（未実装）。

- [C-02c-1 A0 統合設定正本](gom_phase4c02c_master_canonical_2026-12-07.txt)／[列定義・照合・保留・A計画](gom_phase4c02c_master_integration_2026-12-07.txt)：最新27表、2232明細再現、生成/検算ツール others/tests/gom_c02c_a0_master_check.mjs。設計用、稼働データ未変更。次はA仕様・検証票。

- [C-02c-1 A 商品・産業マスター共通基盤 実装仕様](gom_phase4c02c_a_master_spec_2026-12-08.txt)：独立profile・13CSV・型/参照/配分検証・旧経済非干渉（設計承認済み、実装前）。[検証票](../tests/gom_phase4c02c_a_master_test_2026-12-08.txt)。

- [C-02c-1 B 基礎生産・加工生産 共通基盤](gom_phase4c02c_b_production_spec_2026-12-08.txt)：独立生産システム、共同出力、原料配分、補助・維持・状態復元（設計承認済み・実装前）。[検証票](../tests/gom_phase4c02c_b_production_test_2026-12-08.txt)。

- [C-02c-1 C 人口・生活需要・代替消費](gom_phase4c02c_c_household_spec_2026-12-08.txt)：設計承認済み、実装前。[検証票](../tests/gom_phase4c02c_c_household_test_2026-12-08.txt)。[商人向け代替攻略情報原案](gom_household_substitution_guide_2026-12-08.txt)：全23群55品、充足換算、代替上限・方向・具体例（将来UI/手引き向け、暫定値）。

- [C-02c-1 D 統合設計](../archive/economy/2026-12-29/specs/gom_phase4c02c_d_integration_plan_2026-12-08.txt)：D-1～D-3の境界、旧経済互換、Pilton地区内完結のチュートリアル方針。[D-1 市場・生産・生活消費統合仕様](gom_phase4c02c_d1_market_spec_2026-12-08.txt)／[検証票](../tests/gom_phase4c02c_d1_market_test_2026-12-08.txt)（設計承認済み、実装前）。

- [C-02c-1 D-2～G 先行設計・実装待ち台帳](gom_phase4c02c_d2g_forward_design_2026-12-08.txt)／[D-2 価格・需給予測・整数注文 詳細設計原案](gom_phase4c02c_d2_demand_order_design_2026-12-08.txt)：PR50マージ後基準、暫定案・静的比較・保留台帳。実装承認/検証前。

- [C-02c-1 E NPC物流・輸送規模・費用体系 詳細設計原案](gom_phase4c02c_e_npc_logistics_design_2026-12-08.txt)：役割/profile、理論負荷、資金枠、運賃・回送採算、自己売買、比較計画（先行設計・実装前）。

- [C-02c-1 F/G 水運・外部交易・共通貨物管理 詳細設計原案](gom_phase4c02c_fg_transport_boundary_design_2026-12-08.txt)：国内便枠、共通貨物/確保金、外部共有枠・実残高、河川拡張余地（先行設計・実装前）。

- [C-02c-1 D-3 プレイヤー取引・契約・腐敗・通常保存 詳細設計原案](gom_phase4c02c_d3_game_save_design_2026-12-08.txt)：新経済の通常機能、部分参照監査・保存台帳（先行設計・実装前）。
- [経済白書外部レビューへの対応方針（ユーザー提示文の要約・反映版）](gom_economy_external_review_response_2026-12-08.txt)／[横断観測・商機評価の工程反映案](gom_phase4c_economy_review_crosscut_plan_2026-12-08.txt)：五軸、三指標、発注点・ロット、観測前倒し、段階的遊戯性評価。

- [Phase 4-C 経済観測基盤・観測者モード 詳細設計原案](gom_phase4c_economy_observer_design_2026-12-08.txt)：D-1既存出力の閲覧、日別/時系列/原因追跡、D-2観測契約、将来Godot内live、非干渉検証（先行設計・実装前）。

- [C-02c-1 D-2 発注点・安全在庫・ロット比較 詳細設計原案](gom_phase4c02c_d2_reorder_lot_design_2026-12-08.txt)：参考調達日数、日付付き入荷、5方式比較、静的初期試算。
- [C-02c-1 先行設計の整合性確認・実装再開計画](gom_phase4c02c_forward_design_review_resume_2026-12-08.txt)：共通境界と候補の整合、D-2a/b/c、O-0並行、保留事項（文書レビュー用）。

- [D-2a 価格形成・生活需要価格接続 仕様書](gom_phase4c02c_d2a_price_spec_2026-12-08.txt)：PR #53実装・検証済み。

- [O-0 経済観測・結果分析ビューア 仕様書](gom_phase4c_observer_o0_spec_2026-12-08.txt)／[データ・API契約](../../tools/economy_observer/contract.md)／[検証結果](../tests/gom_observer_o0_summary.txt)。

- [定期市（広域交易市）採用方針・後続設計メモ](gom_periodic_trade_fair_policy_2026-12-08.txt)：任意参加・周期カレンダーイベント、実需/貨物/資金、後続設計。

- [D-2b 需給予測・整数注文・既存陸運統合 仕様書](gom_phase4c02c_d2b_land_spec_2026-12-08.txt)：PR #56マージ済み。

- [O-1a 可変価格観測 仕様書](gom_phase4c_observer_o1a_spec_2026-12-08.txt)：PR #57マージ済み。

- [D-2c 発注方式比較・商機評価 仕様書](gom_phase4c02c_d2c_order_comparison_spec_2026-12-08.txt)／[検証結果](../tests/gom_c02c_d2c_order_summary.txt)／[観測契約](../tests/gom_c02c_d2c_observation_contract.txt)。O-1bは後続。

- [O-1b 物流・注文・NPC観測 仕様書](gom_phase4c_observer_o1b_spec_2026-12-08.txt)／[結果・再現](../tests/gom_observer_o1b_summary.txt)。PR #60で実装。
- [D-3a 通常売買・移動・ゲーム画面 仕様書](gom_phase4c02c_d3a_game_spec_2026-12-08.txt)／[検証票](../tests/gom_phase4c02c_d3a_game_test_2026-12-08.txt)／[検証結果](../tests/gom_c02c_d3a_game_summary.txt)。PR #61。
- [D-3b-1 契約共通基盤・商品調達 仕様書](gom_phase4c02c_d3b1_contract_foundation_spec_2026-12-09.txt)／[検証票](../tests/gom_phase4c02c_d3b1_contract_foundation_test_2026-12-09.txt)／[検証結果](../tests/gom_c02c_d3b1_contract_summary.txt)。PR #63。
- [MR市場再構築の工程計画](../archive/economy/2026-12-29/specs/gom_phase4c02c_mr_market_reconstruction_plan_2026-12-09.txt)／[MR-0仕様](gom_phase4c02c_mr0_market_foundation_spec_2026-12-09.txt)／[経路監査・共通境界契約](gom_c02c_mr0_boundary_audit.txt)。PR #66。
- [MR-1 在庫・用途別配分 仕様](gom_phase4c02c_mr1_purpose_stock_spec_2026-12-10.txt)／[結果](../tests/gom_c02c_mr1_purpose_stock_summary.txt)。PR #67。
- [MR-2 需要・注文管理 仕様](gom_phase4c02c_mr2_purpose_orders_spec_2026-12-10.txt)／[検証票](../tests/gom_phase4c02c_mr2_purpose_orders_test_2026-12-10.txt)／[結果](../tests/gom_c02c_mr2_purpose_orders_summary.txt)。PR #68。
- [MR-3 地域相場・価格形成 仕様](gom_phase4c02c_mr3_regional_price_spec_2026-12-11.txt)／[結果](../tests/gom_c02c_mr3_regional_price_summary.txt)／[実行時定格の照合](../tests/gom_c02c_mr3_nominal_summary.txt)。PR #69。
- [MR-3a 地元供給・外部調達整合](gom_phase4c02c_mr3a_local_supply_spec_2026-12-12.txt)／[検証票](../tests/gom_phase4c02c_mr3a_local_supply_test_2026-12-12.txt)／[結果](../tests/gom_c02c_mr3a_local_supply_summary.txt)。PR #71。

- MR-4 [仕様](gom_phase4c02c_mr4_player_trade_spec_2026-12-13.txt) / [実装・検証結果](../tests/gom_c02c_mr4_player_trade_summary.txt)

- [MR-5b-1 委託直送・混載・物流NPC商圏](gom_phase4c02c_mr5b1_carrier_spec_2026-12-14.txt)

- [イベント全体設計・並行開発計画（2026-12-14）](gom_event_development_design_2026-12-14.txt)：移動・個人・世界イベントの設計相談集約、未確定項目、経済との境界とEV工程。
- [EV-0 技術監査仕様](gom_ev0_event_audit_spec_2026-12-14.txt)：責任者側設計に基づく現行実装監査。コード変更なし。
