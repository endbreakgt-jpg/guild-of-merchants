# MR-5a 試遊と検証再現

## Windows 手動試遊 W-01

Godot 4.3でインポート完了後、専用 `scenes/mr4_sandbox.tscn` を開きます。通常のF6は競争off、丸太ガイドあり。競争時はルートMR4SandboxのInspectorでCompetitionをprofit_v1にしてF6。終了後はoffに戻します。シーンファイルを変更せずに起動する場合はプロジェクト直下で以下を実行します。

~~~powershell
$Godot = Read-Host 'Godot 4.3 実行ファイル'
& $Godot --path (Get-Location).Path res://scenes/mr4_sandbox.tscn -- --mr5a=profit_v1
~~~

1. 上部「利益型NPC 3人と競争中」、Day119 Durton、500G、積載0/40を確認します。初日の行動は自由です。
2. 商品を購入し、隣接地を選択、移動準備、出発、日送り。到着後の注文残を見て売却先・数量を選びます。朝はNPCが先に動くため、訪問時・週報の注文は確約されません。
3. 行動ログが自分の売買・移動・日次だけか、現金増減＋残原価と実現損益が合うか確認。ウィンドウ拡縮、反復時に待ち時間や操作で迷った点も記録します。保存・ロードは不可。ガイドなしの本格的な体験評価はMR6です。

## Linux x86_64 Godot 4.3.stable.official.77dcf97d8 / Python 3.12

[MR4準備](gom_c02c_mr4_player_trade_reproduce.md)に従いクラスキャッシュ・WorldMap.pngを準備。Gは実行ファイル絶対パス、OLDは検算済みMR3a・MR4原本を置いた作業用ディレクトリ。MR4原本ファイル名はmr4-A.jsonl、mr4-B.jsonl、mr4-b01.jsonl。原本はGit管理外です。原本がない場合は同手順の該当条件のみ元SHAで生成。既存の完了条件を日常的に再実行する必要はありません。

~~~bash
set -eu
T=others/tests
P=$T/gom_c02c_mr5a_profit_npc
M=$T/gom_c02c_mr4_player_trade
UI=$T/gom_c02c_mr4a_playtest_ui
D=$(mktemp -d)
SRC=$(git rev-parse HEAD)
export XDG_CONFIG_HOME=$D/config XDG_CACHE_HOME=$D/cache PYTHONDONTWRITEBYTECODE=1
game() {
    local label=$1
    shift
    XDG_DATA_HOME="$D/$label-xdg" "$G" --headless "$@" >"$D/$label.log" 2>&1
    if grep 'ERROR:' "$D/$label.log"; then exit 1; fi
}
for name in A01 A02 A03 A04 A05 A06 A07 A08 public; do
    game "$name" --script "${P}_cases.gd" -- "$name"
    grep "OK" "$D/$name.log"
done
for name in layout ledger guide; do game "$name" --script "${UI}_$name.gd"; done
game cases --script "${M}_cases.gd"
game supply --script "${M}_supply.gd" -- A03
for name in start ui; do game "d3a-$name" --script "$T/gom_c02c_d3a_${name}_cases.gd"; done
game cli --quit-after 10 scenes/mr4_sandbox.tscn -- --mr5a=profit_v1
for kind in full off; do
    game "mr4-$kind" --script "${M}_passive.gd" -- "$kind"
    cp "$OLD/local-$kind.jsonl" "$D/"
done
python3 "${M}_passive.py" "$D"
for kind in full off C D; do
    days=8
    if [[ $kind == C || $kind == D ]]; then days=120; fi
    game "$kind" --script "${P}_run.gd" -- "$kind" "$days" "$D/$kind.jsonl" "$SRC"
    python3 "${P}_check.py" "$D/$kind.jsonl" "$D/result"
done
python3 - "$D/result" <<'PY'
import sys, json
a,b=[json.load(open(sys.argv[1]+'/'+k+'.json')) for k in ('full','off')]
assert a['state_hash']==b['state_hash'] and a['rng']==b['rng']
PY
for kind in A B; do
    python3 "${M}_check.py" "$OLD/mr4-$kind.jsonl" "$D/old"
    python3 "${P}_check.py" "$OLD/mr4-$kind.jsonl" "$D/result"
done
python3 "$T/gom_c02c_d3a_game_check.py" compare "$OLD/local-b01.jsonl" "$OLD/mr4-b01.jsonl"
python3 "$T/gom_c02c_d3a_game_check.py" verify "$OLD/mr4-b01.jsonl" >"$D/b01.json"
game regression --script "${M}_run.gd" -- A 120 "$D/regression.jsonl" "$SRC"
python3 "${M}_check.py" "$D/regression.jsonl" "$D/reg"
python3 "${P}_compare.py" "$OLD/mr4-A.jsonl" "$D/regression.jsonl"
python3 "${P}_report.py" "$D" "$OLD" "$D/summary"
~~~

通常起動は引数なしに --headless --quit-after 10 を指定。既存Linuxエラーはsummary参照。
計時は起動ごとにPythonのsubprocess.run前後のmonotonic、resource.getrusage(RUSAGE_CHILDREN).ru_maxrss。ログと原本は条件名で分離。B00 full/off、C/Dは各別プロセスで並行、一部回帰試験と重なる。実時間・ファイルhashは計時値や実行SHAが含まれるため再現一致条件にしません。Godotのassert有効なエディタ版とPython通常モードを使用。GitHub連携で同一treeのコミットを登録、実行元SHAはPRの対応コミット。設定と観測項目は各headerとsummaryを参照。
