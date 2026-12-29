# C-02b-1 物流報酬・旅費の感度比較

- S0360、A360〜E360は初期民間資金1000G×ランクのDay120起点。B720・D720は同じ初期状態で720日、B1440は1440日。B750は民間初期資金のみ750G×ランク。B360fはB360の詳細計測と商機試算。同じ条件の重複期間を足し合わせない。
- S0720・S01440・S0750はPR32の公開集計から照合した基準。比較表の空欄は元表で未取得。S0360は今回、移動IDと区間別の旅費・報酬を照合するため再走。
- comparison.csvは主要比較、conditions.csvは実効値、regression.csvは状態・注文・次乱数。residuals.csvの簡易欄の空欄は市場など一部日次明細未照合。許容差1e-6、数量は整数一致。
- 金額単位G。npc.csvのcash_deltaは期末−期首。net_with_unwaived_travelは現金差−免除額で、実際の行程に見積旅費を払ったと仮定した参考値。滞在・追加費用の未払いまで含む完全費用や、行動を再計算した結果ではない。
- travel.csvとnpc_travel.csvは通常空荷・回収空荷・直送・中継の第一／第二区間を分ける。moves_margin.csvの赤字は移動IDに属する業務報酬合計−見積旅費が負のケース。荷を下ろすまでに発生する滞在費や通常空荷は算入しない。確保・支払・期末確保金はcomparison.csvの独立列。空荷の費用を後続の業務へ配賦していない。
- npc_cost_periods.csvとnpc_cash_periods.csvは個人と期間。delivery_periods.csvは30/90日区間。delivery.csvは各条件の納品先・商品・輸送方式別の数量上位25行。全行はcheckerが出力する。
- city_burden.csvの確保は都市民間口座からの移出、支払は確保金の解放。足し合わせない。city_receipts.csvは旅費のサービス代・税・通行料と滞在費等の還流。役割別の内訳を維持。city_accounts.csvの公共は支払口座funds。世界資金推移はworld_timeseries.csv。
- local_industry.csv・local_markets.csvは仕様指定の対象。orders.csvは観測希望量日・割当・単一見積。見積の合算は物流能力全量を表さない。denials.csvは発生上位の候補・実行の観測件数。relay_wait_reasons.csvは倉庫保管中の業務日。
- opportunity_days.csvは現行価格・税・旅費を反映する片道の参考評価。A、B、Eで実測した時点試算。S0はPR32の同一条件を参照。価格、在庫、資金は相互に競合し得るため行数は実行可能な総便数ではない。
- npc_locations_90.csvは物流NPCの最頻所在（日末のcity_id）と出発数、buy_quotes_90.csvは90日区間の仮見積。仮見積は空きNPCの位置や同じ資金の重複利用を評価しない。
- load.csvは走行・集計時間とピークRSSの単発計測。同時実行の負荷を含む。
