# O-0データ契約

実装上の列定義は [contract.py](contract.py) と [importer.py](importer.py) にあります。元データは D-1 runner のJSONLまたは既存checkerが作るCSVです。JSONLは1行ずつ読み込みます。

| キャッシュ表 | 主キー | 内容・原本 |
| --- | --- | --- |
| metadata | 単一行 | observer schema 1、adapter version 1、run ID、source schema、基準と実行元SHA（明示入力）、ファイルのSHA256、取得項目、範囲、完全性、検算報告、マスターと地理のハッシュ |
| nominal | 都市・商品 | 2232組。S供給、I加工投入、H生活、B事業・維持・補助、P公共、base基礎供給は個/日。targetは個。登録価格はG/個。欠損はNULL |
| days | 日 | 原本行、状態digest、public/private/treasury/player、最大残差（full時） |
| checkpoints | 日 | 初期・期末のB/C状態・設定・原本行。価格および在庫は対応表に格納 |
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
