# MR-5b-Bb-2 再現と検算

リポジトリ直下、Godot 4.3 stable Linux。GODOT は実行ファイルの絶対パス、OLD はPR83の検算済み原本ディレクトリ。インポート済み環境を使用。MR4専用試遊は次で起動する。

```bash
"$GODOT" --path . res://scenes/mr4_sandbox.tscn -- --mr5a=carrier_v1 --mr5bb=background_v1 --mr5bb-factor=0.025 --mr5bbb2=ale_v1
```

## 直列実行

```bash
set -eu
d=$(mktemp -d)
s=$(git rev-parse HEAD)
r=others/tests/gom_c02c_mr5b1_carrier
q=others/tests/gom_c02c_mr5bbb2_demand_shock
b=others/tests/gom_c02c_mr5bbb1_road_shock
run_case() {
    name=$1
    shift
    export XDG_DATA_HOME="$d/$name-data" XDG_CONFIG_HOME="$d/$name-conf" XDG_CACHE_HOME="$d/$name-cache"
    /usr/bin/time -f '%x %e %M' "$GODOT" --headless --path . --script "$@" >"$d/$name.log" 2>&1
    tail -5 "$d/$name.log"
    if grep -E 'SCRIPT ERROR|^ERROR:' "$d/$name.log"; then exit 1; fi
}
carrier_case() {
    id=$1 mode=$2 days=$3
    shift 3
    run_case "$id" "${r}_run.gd" -- "$mode" "$days" "$d/$id.jsonl" "$s" "$@"
    sha256sum "$d/$id.jsonl"
    wc -c "$d/$id.jsonl"
}
bg=--mr5bb=background_v1
scale=--mr5bb-factor=0.025
ale=--mr5bbb2=ale_v1
ln -s "$OLD/S0.jsonl" "$d/S0.jsonl"
carrier_case S2 D 45 "$bg" "$scale" --road-audit "$ale"
for id in S0 S2; do
    python3 -B "${r}_check.py" "$d/$id.jsonl" "$d/verified" 45
done
python3 -B "${b}_report.py" "$d" "$d/all" --ale
python3 -B "${q}_report.py" "$d" "$d/tables"
cp "$d/all/"{performance,phase,people,opportunity,trace,road}.csv "$d/tables/"
carrier_case fast fastD 26 "$bg" "$scale" --road-audit "$ale"
run_case off others/tests/gom_c02c_mr5ap_performance_run.gd -- A 10 "$d/off.jsonl" "$s"
carrier_case DL fastD 8
carrier_case DLB fastD 8 "$bg"
python3 -B "${q}_regression.py" "$d" "$OLD"
run_case ui "${q}_cases.gd" -- "$ale" "$scale"
grep 'ale PASS' "$d/ui.log"
run_case zero "${q}_zero.gd" -- "$ale" "$scale"
grep "zero PASS" "$d/zero.log"
```

OLD は S0/S1、verified/S0・S1、off・DL・DLB のPR83原本を使う。原本は巨大なためGit非登録。S0は指定SHAの原本を前提とする。新規取得時はPR83手順で同条件を再現し、時刻・実行SHAによって変わるファイルSHAの代わりに全日状態列SHA（60bfed79e4a573e65ffe9fdf4dc4d698df616da1da6aaffd70d60cea506e52e6）と設定を先に照合する。既存原本との照合と再取得を区別する。

## 読み方

- PR83の共通列定義・会計・商機追跡を継承。shock は両条件とも134〜143。採択・入荷120〜164（14/10/21日）、出発・player119〜163（15/10/20日）、NPC朝会計120〜164。最終日NPCの新規出発は監査対象のみ。発生前は初期から133採択までのdigest、133行動・終業出荷の非時刻項目を比較。日程と状態指紋は経済digestから分離。
- classes はPiltonの階層・商品別通常希望 ordinary と補正後 wanted。前日参照価格からPythonで再計算。初回は同一初期状態のS2開場価格、他都市は構造固定の初日参照値を使用。S2ではGodotの階層別希望・利用可能在庫・消費・代替元先・不足・繰越・当日新価格によるoffset0を検算。S0の階層別実消費配分は旧原本に含まれず、商品別実消費と代替使用量を再利用。
- detail はPilton酒類と大麦、他2醸造都市のエール・大麦の日計。comparison は周辺2都市と全国も含む期間合計。stock/free/assigned/protected は現物・自由・用途付き・保護の数量日、unprotected は自由から保護を引いた量、実際の公開売残は sell。buy は買残数量日。bid/bids・ask/asks が平均価格。reserved は確定入荷残。normal は直接消費、substitute は当該品を代替先として消費、short_before_sub は代替前の希望未達。酒類のみ希望を集計。空欄相当の0は対象外を含む。
- active は醸造稼働日数、barley_used は投入量。大麦使用レシピはALEのみ。barley_nominal_gap は名目上限から実投入を引いた差で設備制約を含み、純粋な原料不足と同一視できない。brew_buy は醸造用途の買残。shipments は背景・委託の確定便、merchant_purchase/sale は通常商人の仕入/売却、Gは取引総額。sellers/adjacent はPilton生活買注文がある日の全国/隣接売り手都市数の和。cash_short と cap_short は1個に対する目的地民間残高・player容量の簡易判定。個別政策の拒否理由を推測しない。
- performance はadvance内部（player判断・外側JSON処理除外、内部監査込み）、p95は最近順位、boundaryは134/144の2件。scans はNPC、委託到着、背景の局所投影都市数、projected_days は日次投影都市日。異種商品の数量合算は物量規模の参考に限る。
