# MR-3 地域相場・価格形成の検証再現

Godot 4.3.stable.official.77dcf97d8、Linux x86_64、Python 3.11以上。プロジェクトルートで実行します。作業と結果をU0、T1、B-01、B-02の順に区切ります。[検証票](gom_phase4c02c_mr3_regional_price_test_2026-12-11.txt) · [進捗](gom_c02c_mr3_regional_price_work_progress.txt) · [結果](gom_c02c_mr3_regional_price_summary.txt)

~~~bash
set -euo pipefail
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OUT=$(mktemp -d)
BASE=8c3efbd922bd70390abda7eab8d63ead97f7ec44
SOURCE=$(git rev-parse HEAD)
T=others/tests
RUN="res://$T/gom_c02c_mr3_regional_price_run.gd"
D3="res://$T/gom_c02c_d3a_game_run.gd"
CHECK="$T/gom_c02c_mr3_regional_price_check.py"
git worktree add --detach "$OUT/base" "$BASE"

game() {
    local tree=$1 label=$2 data
    shift 2
    data=$(mktemp -d "$OUT/user.XXXXXX")
    XDG_DATA_HOME="$data" "$G" --headless --path "$tree" "$@" > "$OUT/$label.log" 2>&1
}
"$G" --version
~~~

初回は候補と基準でそれぞれ `--editor --import` を実行します。既存検証CSVを走査するとGodot 4.3が途中停止する場合があります。クラスキャッシュが作成済みなら、[D-3a再現手順](gom_c02c_d3a_game_reproduce.md#linux--godot-43-headless) に従いMAPだけを一時プロジェクトでインポートし、各作業ツリーのキャッシュにコピーできます。候補・基準で既存データと個人セーブを分離します。

## U0 実行時定格と静的試算

[GDScriptでの出力・独立計算・定格差](gom_c02c_mr3_nominal_summary.txt) を参照。試験はDay119の起動のみです。

## T1 局所・保存復元・観測切替

~~~bash
for name in gom_c02c_mr0_market_foundation_cases gom_c02c_mr1_purpose_stock_cases \
    gom_c02c_mr2_purpose_orders_cases gom_c02c_d3a_start_cases \
    gom_c02c_mr3_regional_routes_cases gom_c02c_mr3_regional_structure_cases \
    gom_c02c_mr3_regional_price_cases gom_c02c_mr3_regional_save_cases; do
    game . "$name" --script "res://$T/$name.gd"
    rg 'OK' "$OUT/$name.log"
    if rg 'SCRIPT ERROR|Assertion failed' "$OUT/$name.log"; then exit 1; fi
done

game "$OUT/base" legacy-base --quit-after 2
game . legacy-current --quit-after 2
diff -u "$OUT/legacy-base.log" "$OUT/legacy-current.log"
rg 'World ready' "$OUT/legacy-current.log"

game . save-write --script "$RUN" -- write "$OUT/checkpoint.json"
game . save-resume --script "$RUN" -- resume "$OUT/checkpoint.json"
diff -u <(rg '^(checkpoint|next RNG)' "$OUT/save-write.log") \
    <(rg '^(checkpoint|next RNG)' "$OUT/save-resume.log")

game . full8 --script "$RUN" -- 8 full "$OUT/full8.jsonl" "$SOURCE"
game . off8 --script "$RUN" -- 8 off "$OUT/off8.jsonl" "$SOURCE"
python3 "$CHECK" --fixture "$OUT/full8.jsonl" --off "$OUT/off8.jsonl" --output "$OUT/short"
game "$OUT/base" mr2-full8 --script "res://$T/gom_c02c_mr2_purpose_orders_run.gd" -- \
    8 full "$OUT/mr2-full8.jsonl" "$BASE"
python3 "$CHECK" "$OUT/full8.jsonl" --mr2 "$OUT/mr2-full8.jsonl" --output "$OUT/short"
~~~

旧シーンのLinux起動は `Worldmap.png` の既存の大小文字差と終了時のリソース残存ログが両ツリーに出ます。合否は起動出力の一致と `World ready`、D-3a専用sandboxのfixtureで判断します。画面の実機操作は別検証です。

## B-01 旧市場の120日回帰

MR-2の原本を使う場合はB01_BASEにパスを指定し、SHA256 `19bca30f22fb1baf218c3cfe72da1a780763629c56c280ba14b9d840909c3269` を照合してください。今回の実施では基準mainで同じ条件を再取得しました。基準mainと前回B-01対象 `b66fecb8bfda21529286446c31eeaba59db94dfb` は稼働コード、マスター、シーン、D-3a runnerに差分がありません。

~~~bash
B01_BASE="$OUT/b01-base.jsonl"
game "$OUT/base" b01-base --script "$D3" -- floor_v1 120 play core quiet "$B01_BASE" "$BASE"
game . b01-current --script "$D3" -- floor_v1 120 play core quiet "$OUT/b01-current.jsonl" "$SOURCE"
rg '^D-3a complete' "$OUT/b01-current.log"
D3_CHECK="$T/gom_c02c_d3a_game_check.py"
python3 "$D3_CHECK" compare "$B01_BASE" "$OUT/b01-current.jsonl"
python3 "$D3_CHECK" verify "$OUT/b01-current.jsonl" > "$OUT/b01-audit.json"
~~~

資金・物量・貨物・フロー・NPC納品・期末原価の追加照合は [MR-0再現手順](gom_c02c_mr0_market_foundation_reproduce.md) のB-02比較を使います。今回の候補はcoreのみなので比較先は `b01-current.jsonl` の1本です。

## B-02 新モードの120日計測

~~~bash
game . b02 --script "$RUN" -- 120 full "$OUT/b02.jsonl" "$SOURCE"
rg '^MR-3 measure complete 120 days' "$OUT/b02.log"
python3 "$CHECK" "$OUT/b02.jsonl" --output "$OUT/report"
sha256sum "$OUT/"*.jsonl
wc -c "$OUT/"*.jsonl
~~~

旧MR-2のB-02原本がある場合は原本SHA256 `7cdcab693444167aebcb52facf1a33c69694ddf1773a738697a086a18bf9e934` を照合し、同じDay120〜239の原本をcheckerの `--mr2` に指定できます。今回の120日比較は、Git登録済みの [MR-2集計](gom_c02c_mr2_purpose_orders_120/README.md) が保有する指標に限ります。初期物量・資金は直接照合し、Cの差は独立式による同一価格状態の照合とDay120〜127のMR-2短期対照を使いました。

## 原本・集計の読み方

- 観測schema1、保存schema5。ヘッダに全都市商品構造、原価内訳・標準設定、初期市場と資金、加工材料差益を収録します。
- 日次は列定義 `flows`、`balances`、`order`、`offer`、`events` を使います。購入offer配列の末尾に小口特例・参照実余剰区分・供給元・距離・係数1の希望数・単独資金上限があります。日次資金、独立計算した物量残差、状態指紋を照合します。
- 地域Rの欠損はnull、Bへの参照fallbackは別列。登録外の参照値を既存市場の件数に含めません。実約定・実入荷の記録はありません。
- 単一商品便は同日の売りOPENと別都市の用途別買いOPENを対応付け、数量・枠40・商人500G・買い手の単独資金を使用。仕入代に加え片道費用まで出発時に負担可能な数量で試算し、売上税を差し引きます。復路は空荷で別計算します。
- 同じ日・同じ経路で複数商品に片道参考差益があった組を混載候補として数えます。現金、容量、在庫、買い手資金を同時配賦する段階は後続です。
- `city_product.csv` の数量・希望・売買提示は、期間中に同じ在庫や注文が複数日現れる延べ観測です。価格列は基準B、地域R、参照の順。商品を横断する需要・消費・産出量は容量換算を使います。
- 実測時間・RSSを記録する場合は `game` 内のGodot起動にGNU timeを付けるか、Pythonの `time.monotonic()` と `resource.getrusage(resource.RUSAGE_CHILDREN)` を使います。生原本は作業ディレクトリに出力し、Gitには集計を登録します。
