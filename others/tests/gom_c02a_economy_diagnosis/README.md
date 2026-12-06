# Phase 4-C-02a 診断データ

- fullは基準360日詳細、midは基準720日簡易、longは基準1440日簡易、sensitivityは初期民間資金75%の360日簡易。各走行はDay120開始。同一条件の重複期間を加算しない。
- conditions.csvは開始値と終了状態、baseline_settings.jsonは使用設定、masters_sha256.csvはマスター。load.csvの時間は各1回の実測。residuals.csvの空欄は簡易計測で明細なし、許容差は1e-6。
- world_timeseries.csv、supply_periods.csvは30/90日区間。city_cash_periods.csvは主要90日区間、npc_cash_periods.csvは個人別30/90日区間。city_accounts.csvの公共は支払口座funds。7/30日必要費用は最終90日の実支出の日平均を延長した参考額。
- 通貨単位G。npc.csvのrealized_goods_marginは税引後売上からFIFO売却分原価を控除し、unsold_costは期末未売却分。net_after_travel_before_overheadは売上・仕入・報酬・旅費の現金収支で、滞在費・追加支出を含まない。actual_travel_empty_otherは回収以外の空荷。免除は支払われなかった費用。
- city.csv、product.csvは各期間の合計。market_focus.csvは生活・工房の不足上位と過剰在庫の上位候補。過剰は当日目標の2倍超の参考値。order_focus.csvは希望数量×観測日数の上位。成立可能量は単一候補の上限で、実行可能な総量ではない。未割当は当日の発注量から実割当を引いた値。
- industry.csvは希望・実産出とゼロ稼働日。industry_input.csvはフル稼働投入希望に対する実消費・不足・連続日数。warehouse.csvの平均容量は全走行日が分母、max_combinedは占有＋予約の同時最大。relay_wait_reasons.csvは現物保管中の業務日。
- external.csvは相手・都市・商品・方向別。actual_cashは財務元帳境界の実取引を照合したG、value_refは既存外部交易明細の参照値。
- opportunity_days.csvは片道・1商品、観測時点の価格評価。allにpiltonを含む。opportunity_recurrence.csvの再現回数は30日間隔の観測点数で、実現利益や毎日買付可能な件数とは区別する。
- 明細選定前の全行照合と詳細出力はrunner/checkerで再現できる。過去資料はsources.csvと検証要約を参照。
