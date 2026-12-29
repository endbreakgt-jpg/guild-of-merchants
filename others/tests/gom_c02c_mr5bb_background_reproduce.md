# MR-5b-B 再現手順

Godot 4.3.stable.official.77dcf97d8、プロジェクト直下。試遊は次の引数で起動する。既定off。通常World保存・途中復元には対応しない。

~~~powershell
& $Godot --path . res://scenes/mr4_sandbox.tscn -- --mr5a=carrier_v1 --mr5bb=background_v1
~~~

画面の「基礎物流 ON」を確認。委託入荷の表示は個別NPC分のみ。背景の非公開情報の扱いはMR6で再検討。日終了に当日分を出荷し、翌日のcore採択後、背景便、委託便、週報、NPC行動の順。発着の物量・資金は開発用原本で確認する。

以下はLinux headlessの再現例。各条件は別々に実行し終了・footer・ログ・SHA256を確認、完了済みは再走不要。GはGodot絶対パス。出力先はリポジトリ外。試験単位でXDGを分離する。

~~~bash
R=others/tests/gom_c02c_mr5b1_carrier
B=others/tests/gom_c02c_mr5bb_background
P=others/tests/gom_c02c_mr5ap_performance
F=$(mktemp -d)
source_sha=$(git rev-parse HEAD)
run_condition() {
    local n=$1
    shift
    XDG_DATA_HOME="$F/$n-xdg" XDG_CONFIG_HOME="$F/$n-conf" XDG_CACHE_HOME="$F/$n-cache" \
        /usr/bin/time -f '%x %e %M' "$G" --headless --script "$@" > "$F/$n.log" 2>&1
}
bg=--mr5bb=background_v1
run_condition cases ${B}_cases.gd
run_condition boundary ${B}_boundary.gd -- --mr5a=carrier_v1 "$bg"
run_condition public ${B}_public.gd
run_condition smoke ${R}_run.gd -- fastD 8 "$F/smoke.jsonl" "$source_sha" "$bg"
run_condition audit ${R}_run.gd -- D 8 "$F/audit.jsonl" "$source_sha" "$bg"
python3 ${R}_check.py "$F/audit.jsonl" "$F/verified" 8
# pure/ui 各自で n に条件名を設定
run_condition "$n" ${R}_ui.gd -- "$n" "$F/$n.jsonl" "$source_sha" "$bg"
# A/D 各自で n に条件名を設定
run_condition "$n" ${P}_run.gd -- "$n" 10 "$F/$n.jsonl" "$source_sha"
python3 ${P}_check.py "$reference/$n.jsonl" "$F/$n.jsonl"
run_condition old35 ${R}_perf.gd -- D 35 "$F/old35.jsonl" "$source_sha"
run_condition new35 ${R}_perf.gd -- D 35 "$F/new35.jsonl" "$source_sha" "$bg"
python3 ${B}_perf.py "$F" "$F/result"
run_condition old120 ${R}_run.gd -- fastD 120 "$F/old120.jsonl" "$source_sha"
run_condition new120 ${R}_run.gd -- D 120 "$F/DLB.jsonl" "$source_sha" "$bg"
# DL.jsonl はMR5b-1の検算済み保存原本。消失時のみ同じD 120、背景引数なしで再取得。
python3 ${R}_check.py "$F/DL.jsonl" "$F/verified"
python3 ${R}_check.py "$F/DLB.jsonl" "$F/verified"
python3 ${R}_report.py "$F" "$F" "$F/result" --background
~~~

Dは遅延情報のプレイヤー、fastDは同一政策で詳細監査を省いたもの。両条件とも日次digestと末尾乱数を照合する。旧DLとの全日照合は時刻や診断情報を除外したdigestで行う。日次計測はadvance内、digestは別枠。計測実行時はPython monotonicと子プロセスru_maxrssで時間・KiBを記録。再現例のtimeは代替。性能表の時間はμs、scansは投影都市数、daysは投影仮想日数、searchesは投影を伴う一括確定回数から換算した全域探索回数。候補照合時間は出荷時間の内数。平均・中央値・最近順位p95・最大。
