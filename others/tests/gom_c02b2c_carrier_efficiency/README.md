# C-02b-2c 物流NPCの採算・混載・出発待機判断

[結果要約・再現手順](../gom_c02b2c_carrier_efficiency_summary.txt) ／ [検証票](../gom_phase4c02b2c_carrier_efficiency_test_2026-12-07.txt)

| 集計 | 内容 |
|---|---|
| `checkpoints`, `comparison`, `conditions`, `prior_p0`, `prior_long`, `prior_checkpoints` | 360/720/1440日、末期90日、走行設定と前工程の対照 |
| `periods`, `npc_periods`, `npc`, `locations`, `waiting` | 回送後受注・納品、物流NPCごとの支払・滞在・収支、右打切り |
| `wait_episode`, `wait_reasons`, `score_audit` | 見送りの件数、上限・例外・他者受注、見積式とスコア順位の照合 |
| `priority`, `product_delivery`, `live_priority_120` | 期間・都市別の生活/工房注文、劣化品、長期購入注文、および120日再走で実受注時に確認した待機ガード |
| `moves_margin`, `city_accounts`, `city_burden`, `relay_wait_reasons` | 積載、区間採算、都市負担、中継待機 |
| `regression`, `residuals` | 全日状態・乱数、世界資金・管理口座・商品等の独立検算 |

- P0=off、P1=profit_v1、P2=wait_v1、P3=combined_v1。S0は基礎報酬3G、Bは5G。R1（重複緩和）が主条件、R2（2区間探索）は別記。R0probeは探索offの120日採算補正の確認。
- 分母は実納品の個数または容量。空荷と中継を含む全区間の旅費・滞在等・報酬を累計する。見積、実払、免除は別列。該当なしはNA。通期の個数分母は当該期間内の実納品で、期外に仕掛かる仕事も費用には含まれ得る。
- 待機エピソードの他者受注は同じ起点注文IDとの照合。候補の全量消滅を意味しない。積載増、同じ注文の受注、同じ注文を含む品目増を別列にする。回送や納品は業務IDの実績で照合し、右打切りを別に記録。
- `priority` は朝の注文理由・商品マスターで分類した通期の代理指標。全期間で受注時の不足率を追った集計ではない。 `live_priority_120` は直接便の実受注時にガードを計算し、その後の納品をIDで追跡。1件に複数ラベル可、anyは合計の重複を除く。
- 巨大な生CSV、日次JSONL、セーブは登録しない。
