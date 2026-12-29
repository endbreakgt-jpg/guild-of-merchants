# others — 資料案内

**経済設計の入口**　[経済基本設計書 v1.0](specs/gom_economy_basic_design.txt) ｜ [旧版6件と移行先](archive/economy/2026-12-29/README.md)

市場・在庫は第3〜4節、価格は第5節、物流・NPC・資金は第6〜8節、収益・保留事項は第9〜11節。以下の工程別記録は各作成時点のものです。

このフォルダは開発資料用です。**現行のコードと古い構想・作業記録を混同しない**ため、用途別に分類しています。
相談・設計・実装・レビューごとの参照範囲は「はじめに」に従います。

## 現行の入口（others直下）
- [はじめに.txt](はじめに.txt)：GitHub/PR運用、承認・検証・資料整理ルール
- [引継.txt](引継.txt)：現在の方針、実装状態、次タスク、注意点
- [並行作業ルール.txt](並行作業ルール.txt)：別担当・別環境の作業境界、担当と統合の境界
- [作業環境構築手順](specs/作業環境構築手順.txt)（ENV-0、Git操作、提出票）／[復旧・競合対応](specs/作業環境トラブル対応.txt)
- [エージェント向け入口](../AGENTS.md)／[圧縮前の引継](archive/引継_2026-12-18_before_ENV.txt)（履歴専用）
- [経済CSVの部分集計と中継照合](../tools/economy_summary/README.md)（読取専用、試験判定は個別検証票）
- [Guild of Merchants 憲法](00_Guild_of_Merchants_憲法_v1.0_2026-03-16.txt)：ゲーム設計上の最上位原則
- [Godot 4.3 共通環境構築](../tools/godot/README.md)：使用版確認、Linux公式取得・キャッシュ、Windows既存環境、代替検証時の手順
- このREADME：資料の分類・参照先

## 用途別ディレクトリ
- [specs/](specs/README.md)：設計・仕様の基礎資料（01～11）。作成年月が古いものもあり、最新コードと一致するとは限りません。
- [reference/](reference/README.md)：地域・経済・世界観の検討資料、PDF、産地初期案。確定仕様ではありません。
- [archive/](archive/README.md)：完了済みパッチ、古い差分、検証ログ。履歴保存が目的で、再適用はしません。
- [tests/](tests/README.md)：今後の検証手順・結果（原則としてPRでも検証状況を報告）。

## 現位置に残した素材
- `MAPnew.png` / `MAPnew.png.import` はGodotの `res://` リソースになり得るため、
  文書整理を理由に移動していません。素材の配置は別途リソース参照を調べて決めます。

## ファイル名と更新
- 仕様書は `others/specs/` 内に配置。後続の改訂は元の版と区別します。
- 関数差分のTXTは標準成果物ではありません。直接GitHubブランチを更新しPRでレビューします。
- 完了済みの独立したパッチ・試験ログは `others/archive/` へ移動し、古い運用説明を書き換えません。
- `引継.txt` は履歴を追記し続けず、現在有効な要点に上書き・圧縮します。

## 直近の経済調整資料
- [Phase 4-C-01b-1 物流計測仕様](specs/gom_phase4c01b1_economy_telemetry_spec_2026-11-27.txt)／[検証票](tests/gom_phase4c01b1_economy_telemetry_test_2026-11-27.txt)：実装・120日計測済み。Windows動作確認完了（ユーザー報告、個別項目未記録）。

- [Phase 4-C-01b-2 委託輸送仕様](specs/gom_phase4c01b2_commission_logistics_spec_2026-11-27.txt)／[検証票](tests/gom_phase4c01b2_commission_logistics_test_2026-11-27.txt)：実装・4条件検証済み。[経済比較結果](tests/gom_c01b2_logistics_results.txt)。

- [Phase 4-C-01b-S 保存対象台帳](specs/gom_phase4c01bs_save_state_inventory_2026-11-27.txt)／[セーブver.3仕様](specs/gom_phase4c01bs_save_v3_spec_2026-11-27.txt)／[検証票](tests/gom_phase4c01bs_save_v3_test_2026-11-27.txt)：実装済み。Windows実機確認待ち。

- [Phase 4-C-01b-E2 世界経済収支計測仕様](specs/gom_phase4c01be2_economic_flows_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be2_economic_flows_test_2026-11-30.txt)：計測拡張、経済挙動変更なし（未実装）。

- [Phase 4-C-01b-E4 需要・消費再設計](specs/gom_phase4c01be4_demand_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be4_demand_test_2026-11-30.txt)／[E5 MAP外交易設計方針](specs/gom_phase4c01be5_external_trade_design_2026-11-30.txt)：需要分離、購入延期、バージョン表示、外部交易の制約（未実装）。

- [Phase 4-C-01b-E5-1 MAP外交易共通基盤](specs/gom_phase4c01be51_external_trade_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be51_external_trade_test_2026-11-30.txt)／[財政・民間経済・受発注方針](specs/gom_phase4c01be52_finance_orders_design_2026-11-30.txt)（未実装）。

- [Phase 4-C-01b-E5-2b 資金決済・仮想会計](specs/gom_phase4c01be52b_finance_ledger_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be52b_finance_ledger_test_2026-11-30.txt)／[検証・比較結果](tests/gom_c01be52b_finance_results.txt)／[将来構想：消費者・所得階層・投資](specs/gom_future_consumer_investment_design_2026-11-30.txt)（未実装）。

- [Phase 4-C-01b-E5-2c-1 都市民間資金・実決済](specs/gom_phase4c01be52c1_private_finance_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be52c1_private_finance_test_2026-11-30.txt)／[検証・比較結果](tests/gom_c01be52c1_private_finance_results.txt)。

- [E5-2c-2a NPC資金還流](specs/gom_phase4c01be52c2a_npc_recirculation_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be52c2a_npc_recirculation_test_2026-11-30.txt)／[検証・比較結果](tests/gom_c01be52c2a_npc_recirculation_results.txt)／[存続・再建・景況可視化](specs/gom_phase4c01be52c_economic_survival_design_2026-11-30.txt)。

- [経済テスト運用](tests/economy_test_policy.txt)／[E5-2c-2b 都市公共支出](specs/gom_phase4c01be52c2b_public_spending_spec_2026-11-30.txt)／[検証票](tests/gom_phase4c01be52c2b_public_spending_test_2026-11-30.txt)／[検証要約](tests/gom_c01be52c2b_public_spending_summary.txt)。

- [E5-3 外部交易調整](specs/gom_phase4c01be53_external_balance_spec_2026-11-30.txt)／[商品追加方針](specs/gom_product_expansion_economy_policy_2026-11-30.txt)／[検証票](tests/gom_phase4c01be53_external_balance_test_2026-11-30.txt)／[実測結果・再現手順](tests/gom_c01be53_external_balance_summary.txt)（Windows確認待ち）。

- [E5-2c-3a 有限資金共通基盤](specs/gom_phase4c01be52c3a_finite_finance_spec_2026-12-01.txt)／[検証票](tests/gom_phase4c01be52c3a_finite_finance_test_2026-12-01.txt)／[結果・再現手順](tests/gom_c01be52c3a_finite_summary.txt)（Windows確認待ち）。

- [3a 産業需要・NPC物流判断分離](specs/gom_phase4c01b3a_industry_demand_spec_2026-12-01.txt)／[検証票](tests/gom_phase4c01b3a_industry_demand_test_2026-12-01.txt)／[検証要約](tests/gom_c01b3a_industry_demand_summary.txt)（PR #24で実装済み、Windows確認待ち）。

- [3a-R-1 注文管理基盤](specs/gom_phase4c01b3ar1_orders_spec_2026-12-01.txt)／[検証票](tests/gom_phase4c01b3ar1_orders_test_2026-12-01.txt)／[実装・検証結果](tests/gom_c01b3ar1_orders_summary.txt)。

- [3a-R-2 購入注文/NPC接続](specs/gom_phase4c01b3ar2_purchase_spec_2026-12-02.txt)／[検証票](tests/gom_phase4c01b3ar2_purchase_test_2026-12-02.txt)／[検証結果](tests/gom_c01b3ar2_purchase_summary.txt)、[営業倉庫・中継貿易構想](specs/gom_warehouse_relay_trade_design_2026-12-02.txt)。

- [3a-R-3 売却注文/NPC接続](specs/gom_phase4c01b3ar3_dual_spec_2026-12-02.txt)／[検証票](tests/gom_phase4c01b3ar3_dual_test_2026-12-02.txt)／[検証結果](tests/gom_c01b3ar3_dual_summary.txt)。

- [3b 混載輸送](specs/gom_phase4c01b3b_mixed_spec_2026-12-02.txt)／[検証票](tests/gom_phase4c01b3b_mixed_test_2026-12-02.txt)／[検証結果](tests/gom_c01b3b_mixed_summary.txt)。

- [3c-1 営業倉庫共通基盤](specs/gom_phase4c01b3c1_warehouse_spec_2026-12-03.txt)／[検証票](tests/gom_phase4c01b3c1_warehouse_test_2026-12-03.txt)／[検証結果](tests/gom_c01b3c1_warehouse_summary.txt)。

- [3c-2 広域物流・中継輸送](specs/gom_phase4c01b3c2_relay_spec_2026-12-03.txt)／[検証票](tests/gom_phase4c01b3c2_relay_test_2026-12-03.txt)／[検証結果](tests/gom_c01b3c2_relay_summary.txt)。

- [3c-2-R 中継輸送の履行・滞留改善](specs/gom_phase4c01b3c2r_recovery_spec_2026-12-03.txt)／[検証票](tests/gom_phase4c01b3c2r_recovery_test_2026-12-03.txt)／[検証結果](tests/gom_c01b3c2r_recovery_summary.txt)。

- [C-02a 経済全体の現状診断](specs/gom_phase4c02a_economy_diagnosis_spec_2026-12-06.txt)／[検証票](tests/gom_phase4c02a_economy_diagnosis_test_2026-12-06.txt)／[経済変動・産業発展構想](specs/gom_dynamic_economy_development_design_2026-12-06.txt)／[診断結果](tests/gom_c02a_economy_diagnosis_summary.txt)。

- [C-02b-1 物流報酬・旅費の感度比較](specs/gom_phase4c02b1_logistics_sensitivity_spec_2026-12-07.txt)／[検証票](tests/gom_phase4c02b1_logistics_sensitivity_test_2026-12-07.txt)／[試験結果](tests/gom_c02b1_logistics_sensitivity_summary.txt)。

- [C-02b-2a 物流NPCの滞留・配置・競合診断](specs/gom_phase4c02b2a_carrier_diagnosis_spec_2026-12-07.txt)／[検証票](tests/gom_phase4c02b2a_carrier_diagnosis_test_2026-12-07.txt)／[結果要約](tests/gom_c02b2a_carrier_diagnosis_summary.txt)／[集計・再現情報](tests/gom_c02b2a_carrier_diagnosis/README.md)。

- [C-02b-2b 物流NPCの広域探索・競合回避](specs/gom_phase4c02b2b_carrier_search_spec_2026-12-07.txt)／[検証票](tests/gom_phase4c02b2b_carrier_search_test_2026-12-07.txt)／[結果要約](tests/gom_c02b2b_carrier_search_summary.txt)／[集計](tests/gom_c02b2b_carrier_search/README.md)。

- [C-02b-2c 採算・混載・出発待機判断](specs/gom_phase4c02b2c_carrier_efficiency_spec_2026-12-07.txt)／[検証票](tests/gom_phase4c02b2c_carrier_efficiency_test_2026-12-07.txt)／[結果要約](tests/gom_c02b2c_carrier_efficiency_summary.txt)／[集計](tests/gom_c02b2c_carrier_efficiency/README.md)。

- [C-02c-1b～1c 商品・生産・地域産業設定](specs/gom_phase4c02c_production_design_2026-12-07.txt)：93品候補、産業・レシピ・24都市配置・物流の設計台帳（暫定案を含む、実装未承認）。

- [C-02c-1d 数量設計ロードマップ・生活消費第一次案](specs/gom_phase4c02c_quantity_plan_2026-12-07.txt)／[93品商品マスター第一次案](specs/gom_c02c_product_master_draft_2026-12-07.txt)：価格/容量は初回試算用に暫定採用。生活消費の数量は検討中。稼働データ変更なし。

- [C-02c-1d-2 基礎生産量第一次案](specs/gom_phase4c02c_base_production_draft_2026-12-07.txt)：36種類候補、規模・共同出力・都市別配置、定格量の試算（未実装）。

- [C-02c-1d-3 加工生産量第一次案](specs/gom_phase4c02c_processing_draft_2026-12-07.txt)：工房50種類・レシピ63件、配置75件、基準原価・参考輸送報酬、全93品の定格入出力照合（設計中、未実装）。

- [C-02c-1d-4 物流能力・輸送費第一次案](specs/gom_phase4c02c_logistics_draft_2026-12-07.txt)：品目/経路別静的搬送負荷、NPC役割・規模・報酬候補、水運・倉庫の再設計案（未実装）。

- [C-02c-1d-5 理論収支第一次診断](specs/gom_phase4c02c_balance_draft_2026-12-07.txt)／[全24都市×93品の2232明細](specs/gom_phase4c02c_balance_city_product_2026-12-07.txt)：定格供給、生活・加工・維持・公共の希望需要、国内陸運・仮水運の静的搬送、基準評価額（設計中、未実装）。

- [C-02c-1d-6 第二次経済モデル・定量調整](specs/gom_phase4c02c_adjustment_draft_2026-12-07.txt)／[都市商品別2232明細](specs/gom_phase4c02c_adjustment_city_product_2026-12-07.txt)：第一次案への差分、全配置・レシピ、需給/物流再計算。次工程1eの暫定基準（未実装）。

- [C-02c-1e 外部市場・交易経路](specs/gom_phase4c02c_external_market_draft_2026-12-07.txt)／[段階実装移行計画](archive/economy/2026-12-29/specs/gom_phase4c02c_implementation_plan_2026-12-07.txt)：市場/物理経路・140日参考交易・物流再試算。1a～1eで設計を区切り、A0正本統合→A～H実装/試験後に財布/所得設計（未実装）。

- [C-02c-1 A0 統合設定正本](specs/gom_phase4c02c_master_canonical_2026-12-07.txt)／[列定義・照合・保留・A計画](specs/gom_phase4c02c_master_integration_2026-12-07.txt)：最新27表、2232明細再現、生成/検算ツール others/tests/gom_c02c_a0_master_check.mjs。設計正本。Aは9表を採用。

- [C-02c-1 A マスター基盤仕様](specs/gom_phase4c02c_a_master_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_a_master_test_2026-12-08.txt)／[検証結果・再現手順](tests/gom_c02c_a_master_summary.txt)：PR #47。独立カタログとA0生成・照合、Godot 4.3の120日回帰・旧セーブ検証済み。

- [C-02c-1 B 生産基盤仕様](specs/gom_phase4c02c_b_production_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_b_production_test_2026-12-08.txt)／[検証結果・再現手順](tests/gom_c02c_b_production_summary.txt)：PR #48。独立生産・試験在庫、全2232定格明細とGodot 4.3 T1/T2/T3を確認。

- [C-02c-1 C 生活需要仕様](specs/gom_phase4c02c_c_household_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_c_household_test_2026-12-08.txt)／[結果・再現](tests/gom_c02c_c_household_summary.txt)／[代替消費・商人向け攻略情報原案](specs/gom_household_substitution_guide_2026-12-08.txt)：Godot 4.3でT1/T2/T3検証済み。代替の攻略利用に向けて継続保守。

- [C-02c-1 D 統合設計](archive/economy/2026-12-29/specs/gom_phase4c02c_d_integration_plan_2026-12-08.txt)／[D-1仕様](specs/gom_phase4c02c_d1_market_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_d1_market_test_2026-12-08.txt)／[検証結果・再現手順](tests/gom_c02c_d1_market_summary.txt)：PR #50。Godot 4.3のD-1実装・T1/T2/T3検証済み。Pilton地区内完結は維持、旧チュートリアル内容の変更可。

- [D-2～G 先行設計台帳](specs/gom_phase4c02c_d2g_forward_design_2026-12-08.txt)／[D-2価格・需給予測・整数注文](specs/gom_phase4c02c_d2_demand_order_design_2026-12-08.txt)：実装リソース回復まで設計先行。暫定案・実装/検証前。

- [E NPC物流・輸送規模・費用体系](specs/gom_phase4c02c_e_npc_logistics_design_2026-12-08.txt)：先行設計、実装前。

- [F/G 水運・外部交易・共通貨物管理](specs/gom_phase4c02c_fg_transport_boundary_design_2026-12-08.txt)：先行設計、実装前。

- [D-3 プレイヤー取引・契約・腐敗・通常保存](specs/gom_phase4c02c_d3_game_save_design_2026-12-08.txt)：先行設計、実装前。
- [経済白書外部レビュー対応方針（要約・反映版）](specs/gom_economy_external_review_response_2026-12-08.txt)／[横断観測・商機評価の工程反映案](specs/gom_phase4c_economy_review_crosscut_plan_2026-12-08.txt)：今後の経済設計/検証の追加方針。

- [経済観測基盤・観測者モード](specs/gom_phase4c_economy_observer_design_2026-12-08.txt)：結果分析/記録再生・将来live観測、先行設計。

- [D-2 発注点・ロット比較](specs/gom_phase4c02c_d2_reorder_lot_design_2026-12-08.txt)／[先行設計の整合性確認・実装再開計画](specs/gom_phase4c02c_forward_design_review_resume_2026-12-08.txt)：PR52先行設計一区切り、D-2a/O-0再開候補。

- [D-2a 価格形成・生活需要価格接続 仕様](specs/gom_phase4c02c_d2a_price_spec_2026-12-08.txt)／[検証票](tests/gom_phase4c02c_d2a_price_test_2026-12-08.txt)／[検証結果・再現・観測列](tests/gom_c02c_d2a_price_summary.txt)：PR #53。D-1固定互換、日初価格による生活需要と日終の価格確定。

- [O-0 経済観測・結果分析ビューア 仕様](specs/gom_phase4c_observer_o0_spec_2026-12-08.txt)／[検証票](tests/gom_phase4c_observer_o0_test_2026-12-08.txt)／[起動・再現](../tools/economy_observer/README.md)／[検証結果](tests/gom_observer_o0_summary.txt)。

- [定期市（広域交易市）採用方針](specs/gom_periodic_trade_fair_policy_2026-12-08.txt)：ゲーム部分で詳細設計、現経済はoff。

- [D-2b 需給予測・整数注文・既存陸運統合](specs/gom_phase4c02c_d2b_land_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_d2b_land_test_2026-12-08.txt)／[検証結果・再現](tests/gom_c02c_d2b_land_summary.txt)／[O-1観測データ契約](tests/gom_c02c_d2b_observation_contract.txt)。PR #56マージ済み、nominal/floor・有限資金・既存陸運・完了日checkpoint、追加復元検証済み。

- [O-1a 可変価格観測 仕様](specs/gom_phase4c_observer_o1a_spec_2026-12-08.txt)／[検証票](tests/gom_phase4c_observer_o1a_test_2026-12-08.txt)／[結果](tests/gom_observer_o1a_summary.txt)：PR #57マージ済み。

- [D-2c 発注方式比較・商機評価](specs/gom_phase4c02c_d2c_order_comparison_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_d2c_order_comparison_test_2026-12-08.txt)／[検証結果](tests/gom_c02c_d2c_order_summary.txt)／[観測契約](tests/gom_c02c_d2c_observation_contract.txt)。PR #58で実装。O-1bはD-2cのマージ後に直列実施。

- [O-1b 物流・注文・NPC観測](specs/gom_phase4c_observer_o1b_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c_observer_o1b_test_2026-12-08.txt)／[作業進捗・再開点](tests/gom_observer_o1b_work_progress.txt)／[検証結果・再現](tests/gom_observer_o1b_summary.txt)／[起動手順](../tools/economy_observer/README.md)。PR #60、U1〜U6を実施。
- [D-3a 通常売買・移動・ゲーム画面](specs/gom_phase4c02c_d3a_game_spec_2026-12-08.txt)／[検証手順](tests/gom_phase4c02c_d3a_game_test_2026-12-08.txt)／[進捗](tests/gom_c02c_d3a_game_work_progress.txt)／[結果](tests/gom_c02c_d3a_game_summary.txt)／[Windows起動・再現](tests/gom_c02c_d3a_game_reproduce.md)。PR #61。
- [プレイヤー情報・平時の商機・試遊評価 検討メモ](reference/gom_player_information_and_playtest_notes_2026-12-08.txt)：2026-12-08議論の記録、未確定の設計候補。D-3b/E/情報・イベント設計時に参照。
- [D-3b-1 契約共通基盤・商品調達](specs/gom_phase4c02c_d3b1_contract_foundation_spec_2026-12-09.txt)／[検証票](tests/gom_phase4c02c_d3b1_contract_foundation_test_2026-12-09.txt)／[進捗](tests/gom_c02c_d3b1_contract_work_progress.txt)／[検証結果](tests/gom_c02c_d3b1_contract_summary.txt)／[起動と再現](tests/gom_c02c_d3b1_contract_reproduce.md)。PR #63、D-3b-2委託輸送は後続。
- [市場再構想 M1〜M7](archive/economy/2026-12-29/reference/gom_market_trade_rethink_notes_2026-12-09.txt)（PR #65）／[MR作業計画](archive/economy/2026-12-29/specs/gom_phase4c02c_mr_market_reconstruction_plan_2026-12-09.txt)／[MR-0仕様](specs/gom_phase4c02c_mr0_market_foundation_spec_2026-12-09.txt)／[検証票](tests/gom_phase4c02c_mr0_market_foundation_test_2026-12-09.txt)／[進捗](tests/gom_c02c_mr0_market_foundation_work_progress.txt)。[監査・境界契約](specs/gom_c02c_mr0_boundary_audit.txt)／[結果](tests/gom_c02c_mr0_market_foundation_summary.txt)／[再現](tests/gom_c02c_mr0_market_foundation_reproduce.md)。PR #66でU1〜U4完了、T1/T2代表OK。
- [MR-1 在庫・用途別配分](specs/gom_phase4c02c_mr1_purpose_stock_spec_2026-12-10.txt)／[検証](tests/gom_phase4c02c_mr1_purpose_stock_test_2026-12-10.txt)／[進捗](tests/gom_c02c_mr1_purpose_stock_work_progress.txt)／[参考レビュー](reference/gom_mr_review_checkpoints_2026-12-10.txt)。PR #67で実装・T1/代表T2検証済。 [検証結果](tests/gom_c02c_mr1_purpose_stock_summary.txt)／[再現](tests/gom_c02c_mr1_purpose_stock_reproduce.md)／[都市・商品集計](tests/gom_c02c_mr1_purpose_stock_120/README.md)。
- [MR-2 需要・注文管理](specs/gom_phase4c02c_mr2_purpose_orders_spec_2026-12-10.txt)／[検証](tests/gom_phase4c02c_mr2_purpose_orders_test_2026-12-10.txt)／[結果](tests/gom_c02c_mr2_purpose_orders_summary.txt)／[再現](tests/gom_c02c_mr2_purpose_orders_reproduce.md)／[都市・商品・用途集計](tests/gom_c02c_mr2_purpose_orders_120/README.md)／[進捗](tests/gom_c02c_mr2_purpose_orders_work_progress.txt)。PR #68、U1〜U5・T1/代表T2完了。
- [MR-3 地域相場・価格形成](specs/gom_phase4c02c_mr3_regional_price_spec_2026-12-11.txt)／[検証](tests/gom_phase4c02c_mr3_regional_price_test_2026-12-11.txt)／[結果](tests/gom_c02c_mr3_regional_price_summary.txt)／[再現](tests/gom_c02c_mr3_regional_price_reproduce.md)／[観測集計](tests/gom_c02c_mr3_regional_price_120/README.md)／[進捗](tests/gom_c02c_mr3_regional_price_work_progress.txt)。PR #69、U0〜U5・T1/代表T2完了。

## 移動イベントの先行構想
- [移動イベント再構想・検討記録](reference/gom_travel_event_design_notes_2026-12-11.txt)：都市間ルート単位の複数d100、最大1件、ルーレット（？枠は候補）、危険度レイヤー、護衛分岐、経済とのバランス、短いイベントUI。2026-12-11議論の記録。実装未承認、日次イベントは別途検討。

- MR-3a 地元供給・外部調達整合（PR #71、U0〜U4完了）：[仕様](specs/gom_phase4c02c_mr3a_local_supply_spec_2026-12-12.txt) / [検証](tests/gom_phase4c02c_mr3a_local_supply_test_2026-12-12.txt) / [進捗](tests/gom_c02c_mr3a_local_supply_work_progress.txt) / [結果](tests/gom_c02c_mr3a_local_supply_summary.txt) / [再現](tests/gom_c02c_mr3a_local_supply_reproduce.md)

- MR-4 通常売買・移動・早期試遊（マージ済み）：[仕様](specs/gom_phase4c02c_mr4_player_trade_spec_2026-12-13.txt) / [検証](tests/gom_phase4c02c_mr4_player_trade_test_2026-12-13.txt) / [進捗](tests/gom_c02c_mr4_player_trade_work_progress.txt) / [結果](tests/gom_c02c_mr4_player_trade_summary.txt) / [起動・再現](tests/gom_c02c_mr4_player_trade_reproduce.md)

- MR-4a 試遊環境の改善・初回交易ガイド（マージ済み）：[仕様](specs/gom_phase4c02c_mr4a_playtest_ui_spec_2026-12-13.txt) / [検証](tests/gom_phase4c02c_mr4a_playtest_ui_test_2026-12-13.txt) / [進捗](tests/gom_c02c_mr4a_playtest_ui_work_progress.txt) / [結果](tests/gom_c02c_mr4a_playtest_ui_summary.txt) / [起動・再現](tests/gom_c02c_mr4a_playtest_ui_reproduce.md)
- MR-5a 利益型NPC・商人共通取引基盤（レビュー待ち） [仕様](specs/gom_phase4c02c_mr5a_profit_npc_spec_2026-12-13.txt) / [検証](tests/gom_phase4c02c_mr5a_profit_npc_test_2026-12-13.txt) / [進捗](tests/gom_c02c_mr5a_profit_npc_work_progress.txt) / [結果](tests/gom_c02c_mr5a_profit_npc_summary.txt) / [起動・再現](tests/gom_c02c_mr5a_profit_npc_reproduce.md) / [集計](tests/gom_c02c_mr5a_profit_npc_120)

- MR-5b-1 委託直送・混載・物流NPC商圏 [仕様](specs/gom_phase4c02c_mr5b1_carrier_spec_2026-12-14.txt) / [試遊と検算](tests/gom_c02c_mr5b1_carrier_reproduce.md)
- MR-5b-B 街道単位の基礎物流（#77マージ済み） [仕様](specs/gom_phase4c02c_mr5bb_background_spec_2026-12-14.txt) / [検証結果](tests/gom_c02c_mr5bb_background_summary.txt) / [再現](tests/gom_c02c_mr5bb_background_reproduce.md)
- MR-5b-Ba 基礎物流の規模調整・商機評価 [仕様](specs/gom_phase4c02c_mr5bba_scale_spec_2026-12-15.txt) / [結果](tests/gom_c02c_mr5bba_scale_summary.txt) / [再現](tests/gom_c02c_mr5bba_scale_reproduce.md) / [集計](tests/gom_c02c_mr5bba_scale_120)

## イベント開発（EV）
- [イベント全体設計・並行開発計画](specs/gom_event_development_design_2026-12-14.txt)：移動・個人・世界イベント、経済接続境界、EV-0～7の工程。詳細未確定を区別。
- [EV-0 技術監査仕様](specs/gom_ev0_event_audit_spec_2026-12-14.txt)／[検証票](tests/gom_ev0_event_audit_test_2026-12-14.txt)：コード変更なし、監査未着手。
