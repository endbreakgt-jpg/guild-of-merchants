# O-0データ契約

実装上の列定義は [contract.py](contract.py) と [importer.py](importer.py) にあります。元データは D-1 runner のJSONLまたは既存checkerが作るCSVです。JSONLは1行ずつ読み込みます。

| キャッシュ表 | 主キー | 内容・原本 |
| --- | --- | --- |
| metadata | 単一行 | observer schema 1/2、adapter version 1/2、run ID、source schema、基準と実行元SHA（明示入力）、ファイルのSHA256、取得項目、範囲、完全性、検算報告、マスターと地理のハッシュ |
| nominal | 都市・商品 | 2232組。S供給、I加工投入、H生活、B事業・維持・補助、P公共、base基礎供給は個/日。targetは個。登録価格はG/個。欠損はNULL |
| days | 日 | 原本行、状態digest、public/private/treasury/player、最大残差（full時） |
| checkpoints | 日 | 初期・期末のB/C状態・設定・原本行。価格および在庫は対応表に格納。D-2aは価格状態も保持 |
| market | 日・都市・商品 | 期初/期末checkpointの在庫、または日次終値とflow15列。fullのDay479は日次終値を保持し、footerと照合 |
| city_day | 日・都市 | 生活群の階層、代替lot、希望と延期希望、サービス、設備係数、基礎、加工、維持、補助。原本行はdaysから取得 |
| aggregate | 表・都市・ID | CSVの原本行、全列。S/I/H/B/P/baseは定格日平均、targetは基準在庫、実績は累計、stock/deferred/endingは期末 |

`C.classes` は `address, u0, u, index, normal, substituted, unmet, old, decay, discard_open, eligible, requested, cap, repaid, accrued, closing, discard_close, lost_current, deferred_normal, deferred_substituted` の20列です。単位は群内充足（indexは比率）。`C.lots` は都市、群、階層、段階、代替元、代替先、充足、数量（個）の8列です。日次の価格はD-1固定、登録市場のmid/bid/askはbaseと同じです。

MAPは `map_layer.gd` の座標を既存PNGに重ねます。原点は画像左上、単位は画像pxです。現行 `world.tscn` のMAP overrideなし、実効の道路折れ点0を確認します。変換時に24都市・30道路・6港とマスターを照合し、PNGとソースのSHA256を控えます。未対応のoverrideがある場合は変換を停止します。

## API

localhostのGET専用です。queryの値はURLエンコードします。DBはSQLite `mode=ro` で開きます。以下のqueryは全項目必須で、重複項目はエラーです。 `placement` を選ばない場合は空文字を指定します。

| GET | Query | 応答 |
| --- | --- | --- |
| `/api/meta` | なし | 選択runのmanifestとマスター、または `{"empty":true}` |
| `/api/day` | `run,city,product,group,day` | 選択都市全商品と選択商品全都市の行、選択都市の明細、各都市の地図指標。aggregateではend日だけ指定可 |
| `/api/series` | `run,city,product,group,placement` | 選択対象の日別在庫、口座、同一群の充足率、配置の係数と原本行。aggregateは空配列 |
| `/map.png` | なし | DB作成時と同じSHA256の既存MAP画像 |
| `/`、`/app.js`、`/style.css` | なし | ビューア資産 |

在庫 `qty` は取得されない場合にnullとなり、理由は `qty_status` と `market_status` で表します。集計の `summary.stock` は原本CSVのセルです。登録根拠がない場合は市場状態を不明と表示します。日別セクションの未取得は該当キーの省略、観測済みで該当明細が0件の場合は空配列または空オブジェクトです。時系列で値が欠ける日はnullで、折れ線をつなぎません。原本行は1始まりです。

## O-1a 可変価格

新規DBはSQLite `user_version=2` とmanifest `observer_schema=2` を使用します。D-2aのソース `observation_schema=1` と価格チェックポイントの `schema=2` は別の契約です。旧SQLite schema 1は読み取り時だけD-1として投影し、更新しません。D-1の既存queryと既存応答キーは維持し、価格投影を追加します。

- `source_kind` はd1/d2a、 `price_policy` は `closed_fixed`、 `local_v1`、 `local_sensitive_v1`、または条件不明時のnull。D-2aではheaderの全82商品分類と係数、政策指紋、 `price_phase`、取得可能項目・原本SHAを保持します。
- `price_day` は日・都市・商品を主キーとし、原本行、phase、値を格納します。 `after_core_commit` 行の `opening_mid,mid,local_target,bid,ask` はG/個、 `target,qty` は個、 `ema,shortage,spread` は比率です。 `qty` は価格形成に使った在庫で、APIでは `pricing_qty` としても取得できます。市場明細の `qty` は最終在庫です。D-2aでは元ログ上両者が一致します。日次の `opening_mid` は当日Cの価格入力。
- 初期とoff期末は `initial_checkpoint` / `final_checkpoint`。初期中値とEMA、off期末中値とEMAは原本値です。初期気配と幅は政策のquote式から導出します。off期末の気配・日初中値は未取得。途中日の価格は、チェックポイント内に保持する60点履歴を使っても表示しません。
- 集計の `prices` は既存checkerが出力した原表を `aggregate` 行として保持します。 `end_mid_ratio` は期末中値/基準価格、 `end_stock,target_units` は個、 `end_ema` は比率。日数（empty/surplus/floor_target）と期末フラグを区別します。 `max_daily_move_pct_base` は中値の最大日次絶対差÷基準価格×100です。 `end_floor_target` は局所目標の下限を示します。
- `/api/day` は各市場に `price_info` を追加します。 `base,price_class` は参照値。相場取得時は `mid,ratio,phase,line` 等が付きます。集計では `stats` に原表を返し、中値を `end_mid_ratio × base` で導出します。日次 `move_pct` は（終値−日初）÷日初×100。 `local_floor` と `mid_floor` は対応する原値が政策下限と一致する場合に真です。未登録・非流通・未取得の相場はnullまたはキー省略で返します。
- `/api/series` は既存列に `target,base,mid,opening_mid,bid,ask,local_target,ratio,price_phase,price_line` を追加します。価格と在庫の欠損は別々です。集計は引き続き空配列です。
- 検算報告のファイルSHAは、同じpolicy/runとして登録された原本・集計と照合します。報告を伴わない集計は同名・同期間の表と対応headerを検査し、同一runの由来は未確認と表示します。

## O-1b land 入力とDB schema 3

`land_trial` schema 2/3 を専用adapterへ振り分ける。試験checkpointはfloorが3、その他が4。内部coreは2。既存importはDB schema 2、旧schema 1/2は読み取り対応。

| 表 | 内容 |
| --- | --- |
| days, checkpoints, nominal | 原本行、日次口座G、digest、端点の維持/延期、定格 |
| market | 日末の実登録在庫・中値・気配。端点のcheckpointには気配の記録がない |
| price_day, city_day | 輸送前の価格形成・価格用在庫・フロー、都市別生活/設備/サービス |
| land_day | core_digest、記録された日次カウンタ/理由/世界群集計/探索/待機/輸送前口座 |
| land_forecast | 都市商品別の記録済み整数・基準R/K/A・日付付き予測。summaryはAのみ |
| land_entity | actor / profit_actor / order / storage / arrivals / arrivals_before を日とIDで独立 |
| land_event, land_event_ref | day・phase・sequence、イベント原本と名前空間別の参照索引 |

source_shaは自己申告、別に入力SHA256を置く。未コミット補正等の由来は `--source-note`、検算結果は完全runと原本hash・観測schemaが一致する局所報告 `--audit-report` がある時だけ合格表示。land報告は checker、result=pass、source_sha256、observation_schema の項目を持つ。summaryの部分記録・offの途中日は欠損を保持。既存DBの更新は `--replace` が必要。

### land参照API

`/api/day` は選択した都市商品に絞った予測・注文・倉庫・入荷の個票、全NPCの日末状態、当日出発脚を返す。NPC位置の `leg.progress` は前後の日付から導出した表示用比率。日中の実測位置ではない。価格形成時の `pricing_qty` と市場最終 `qty` は別列。

`/api/events` は `run,start,end,kind,id,cursor` のみ。空kind/idは全種別、カーソルは空または応答の `more`。最大50件で原本行・phase・sequenceを返す。商品・都市・actorでの絞込みは記録上の関連候補で、原因確定を意味しない。`/api/settlements` の口座ID一致と同都市関連を区別する。 `/api/routes` は `run,start,end,src,dst` 指定の片方向・期間集計。出発イベントだけを数え、委託・自己売買別に出発脚・容量・容量日・空荷・実払Gを返す。記録のない容量や実払はnull。

### 2runと商機

`serve A.sqlite --compare B.sqlite` はland DBを最大2件ロードする。差分は共通の経過日、地理・画像・マスター・単位が合うときだけ。条件差は別表示。異なるrun IDが必要。 `/api/runs` は登録済みmanifestのみ、`/api/compare` は `run,other,elapsed,group,tier` の固定項目。群の率は同一群階層の希望で重み付け、比較の集計開始は両方の初日翌日。coreの件数は原イベントから導出、summaryは記録件数。異品目の個数は加算して世界の充足率にしない。

商機の別出力は `opportunity_cache.py` が既存分析器の集計を原本・分析器SHA256・観測schema・期間と組にする。 `import --opportunity` はその照合に成功した完全runへ追加保存する。明細CSVは `--opportunity-details`、記録がある際のみ `land_opportunity` に `day,product,CSV行` で保存。 `/api/opportunities` は `run,day,product,src,dst,after` で最大50件。経済判断の再実行は閲覧から行わない。

landの `/api/day` の市場行と `/api/series` の各日には `market_line`（在庫の原本行）を付ける。
価格の出典は `price_info.line` / `price_line`、日次資金・digestの出典は `source.line` / 時系列の `line`。
offの初期はheader、完了runの期末市場・中値はfooterの `checkpoints.line`。同日の資金・digestは日次行。
市場が未取得の日は市場・価格の原本行もnull。footerなしの部分runは最終完全日の市場を補わない。
