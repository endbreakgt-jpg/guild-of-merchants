# MR-5a-P 再現手順

Linux x86_64、Godot 4.3.stable.official.77dcf97d8、Python 3.12。実行ファイルSHA256は6e100966e49c69a2d4c163673f606eec1bafe54b4c6170eec5a6a2ee50756ddd。seed40401、Day119、ゲーム内設定は各原本先頭。各worktreeで[MR4準備](gom_c02c_mr4_player_trade_reproduce.md)のクラスキャッシュ・地図準備を済ませる。GはGodot絶対パス、OLDはMR5a検算済み原本の絶対ディレクトリ。既存原本と完了記録がある条件は再走不要。欠落条件は[前工程](gom_c02c_mr5a_profit_npc_reproduce.md)に従う。

## 短期性能と等価性

基準と変更を同じホストで直列実行。各回別プロセス、初期構築後4フレーム、初日を含む。下記はbashでPRのルートから実行する。計測用出力はGit管理外。時間・最大RSSはPythonのmonotonicと子プロセスru_maxrssでも記録可能。

~~~bash
set -eu
T=others/tests
Q=$T/gom_c02c_mr5ap_performance
P=$T/gom_c02c_mr5a_profit_npc
M=$T/gom_c02c_mr4_player_trade
S=$PWD
F=$(mktemp -d)
BASE=fc8da78d54e488d6d35e12dc31f19b4f9d059131
export XDG_CONFIG_HOME=$F/config XDG_CACHE_HOME=$F/cache PYTHONDONTWRITEBYTECODE=1
for tree in old traced; do
    git worktree add --detach "$F/$tree" "$BASE"
    cp "${Q}_run.gd" "${Q}_chain.gd" "$F/$tree/$T/"
    # 各treeでMR4準備を行う
done
# 以下は使い捨ての計測用worktree内だけで行う
(cd "$F/traced" && python3 "$S/${Q}_instrument.py")
game() {
    local label=$1
    shift
    XDG_DATA_HOME="$F/$label-xdg" /usr/bin/time -f '%x %e %M' -o "$F/$label.time" \
        "$G" --headless "$@" >"$F/$label.log" 2>&1
    if grep 'ERROR:' "$F/$label.log"; then return 1; fi
}
daily() {
    local label=$1
    game "$label" --script "${Q}_run.gd" -- "$2" "$3" "$F/$label.jsonl" "$(git rev-parse HEAD)"
}
for side in old traced new; do
    (
        if [ "$side" != new ]; then cd "$F/$side"; fi
        for kind in D A B C base chain ui; do
            if [[ $side == traced && $kind != D && $kind != ui ]]; then continue; fi
            days=10
            case $kind in base|chain|ui) days=7;; esac
            daily "$side-$kind" "$kind" "$days"
        done
        if [ "$side" != traced ]; then
            for mode in off profit_v1; do
                game "$side-$mode" --script "${Q}_chain.gd" -- "$mode" "$F/$side-$mode.jsonl" "$(git rev-parse HEAD)"
            done
            daily "$side-long" D 35
        fi
    )
done
compare() { python3 "${Q}_check.py" "$1.jsonl" "$2.jsonl"; }
for kind in A B C D base chain ui off profit_v1 long; do compare "$F/old-$kind" "$F/new-$kind"; done
for kind in D ui; do compare "$F/old-$kind" "$F/traced-$kind"; done
for side in old new; do compare "$F/$side-chain" "$F/$side-ui"; done
python3 "${Q}_stats.py" "$F" >"$F/comparison.csv"
~~~

tracedのログ末尾JSONは関数別の回数、包括μs、自己μsの順。注入した計時は比較用の非計測版と混ぜない。driverのusは同期advance（uiでは押下からbusy解除まで）、プレイヤー操作とdigest・ファイル出力は範囲外。NPCは同期内。tradeは各売買イベントのusec、actorsは各日の3人の判断・実行時間の和。npc_0/1/4はNPC売買0、1〜3、4件以上。windowは連続区間の同期時間の和で重複あり。純連続prefixはchain.gdだけを用いる。run.gdのprefixには日境界の観測処理も含まれる。headlessには実画面の描画負荷は含まれない。

## 局所・回帰

[前工程の局所コマンド](gom_c02c_mr5a_profit_npc_reproduce.md)でA01〜08・public、layout/ledger/guide、cases、supply A03、D3a start/ui、CLI、MR4 passive full/offを実施する。world、d3a_sandbox、mr4_sandboxは[MR4a](gom_c02c_mr4a_playtest_ui_reproduce.md)の起動確認に従い、world既知エラーを分離する。

~~~bash
game caps --script "${Q}_cases.gd"
src=$(git rev-parse HEAD)
for kind in full off D; do
    days=8
    if [ "$kind" = D ]; then days=120; fi
    game "$kind" --script "${P}_run.gd" -- "$kind" "$days" "$F/$kind.jsonl" "$src"
    compare "$OLD/$kind" "$F/$kind"
    python3 "${P}_check.py" "$F/$kind.jsonl" "$F/results"
done
python3 - "$F/results" <<'PY'
import json,sys
a,b = [json.load(open(sys.argv[1]+'/'+k+'.json')) for k in ('full','off')]
assert a['state_hash']==b['state_hash'] and a['rng']==b['rng']
PY
game A --script "${M}_run.gd" -- A 120 "$F/A.jsonl" "$src"
compare "$OLD/regression" "$F/A"
python3 "${M}_check.py" "$F/A.jsonl" "$F/results"
# MR4のAに含まれない個人履歴等の補足
(cd "$F/old" && daily old-history A 120)
daily new-history A 120
compare "$F/old-history" "$F/new-history"
~~~

比較はsource・時間のみ除外し、uiとchainの試験名を正規化。sessionのinstance IDは既存runnerと同様に生成時除外。原本行数、完了、終了日、次乱数も確認。検算時のPython最適化は禁止。Windowsは前工程W-01に従い両モードで売買・単日・移動中の1/3/5/7回の逐日操作、処理中表示・復帰・連打を確認する。自動早送り操作は未接続。

## Dの取引候補と意思決定入力

上のgameとdailyを使い、準備済みの別worktreeを3つ用意する。baselineはBASEに同じrun.gdを追加、referenceとmeasuredは変更版。通常の作業treeには注入しない。

~~~bash
for side in baseline reference measured; do
    (
        cd "$F/$side"
        if [ "$side" = measured ]; then
            python3 "${Q}_instrument.py"
        else
            python3 "$S/${Q}_shadow.py" "$side"
        fi
        daily "$side-D" D 10
    )
    compare "$F/old-D" "$F/$side-D"
    if [ "$side" != measured ]; then
        grep -E '^(payload|candidate) ' "$F/$side-D.log" >"$F/$side.sha"
        test "$(grep -c '^candidate ' "$F/$side.sha")" = 23
        test "$(grep -c '^payload ' "$F/$side.sha")" = 25
    fi
done
cmp "$F/baseline.sha" "$F/reference.sha"
~~~

referenceは取引ごとに未採択の同一正本から別候補を作り、全都市との一致をassertする。全都市側は未操作都市も繰越計算するため、繰越の参照比較は該当都市のみ。基準と変更の候補hashは全都市の繰越を含む。measuredは関数計測のみ。追加観測の壁時計時間は性能目標の判定に使用しない。
