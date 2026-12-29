# MR-5b-1 再現手順

## 試遊

Godot 4.3で専用の scenes/mr4_sandbox.tscn をF6。ルートの Competition は既定 off、利益3人は profit_v1、利益3人・物流6人は carrier_v1。シーン保存なしで起動する場合は次を使う。

~~~powershell
$Godot = Read-Host 'Godot 4.3 実行ファイル'
& $Godot --path (Get-Location).Path res://scenes/mr4_sandbox.tscn -- --mr5a=carrier_v1
~~~

Day119 Durton 500G・0/40。競争中は初回ガイド無効。都市選択で担当商圏の内外、確定入荷件数を確認。マウスを重ねて商品・個数・到着日、注文の発行日と観測日を確認。未受信なら遠隔注文は見えない。購入、移動、日送り、卸、収支・ログ、処理中の連打と復帰を確認。1/3/5/7日は日ごとに操作。通常保存、途中の競争切替、プレイヤーからの委託はできない。Windows実機W-01は別確認。

## Linux x86_64 Godot 4.3.stable.official.77dcf97d8 / Python 3.12

[MR-5a-P](gom_c02c_mr5ap_performance_reproduce.md)と同じエンジン。基準と変更を別worktreeに置き、各々で[MR4準備](gom_c02c_mr4_player_trade_reproduce.md)のクラスキャッシュ、地図を用意。Gはバイナリ絶対パス。FはGit管理外の空の絶対パス。OLDはMR5aの検算済みC.jsonl、D.jsonl、PREはMR5a-Pのnew-A〜D、new-off、new-profit_v1、new-long、new120A、new120Dの各jsonlがある絶対パス。保存原本がない場合は各元手順の必要条件だけを再生成する。完了済条件はハッシュと設定を確認し再利用。

~~~bash
set -eu
export G F OLD PRE BASE
export PYTHONDONTWRITEBYTECODE=1
T=others/tests
Q=$T/gom_c02c_mr5b1_carrier
P=$T/gom_c02c_mr5a_profit_npc
R=$T/gom_c02c_mr5ap_performance
M=$T/gom_c02c_mr4_player_trade
BASE=$F/before
git worktree add --detach "$BASE" 0d33fb1bf7ee4861d5e7e65ed553fa4ffbbcb722
# 両方のツリーで準備を済ませてから必要なラベルを選ぶ
bash "${Q}_replay.sh" ref-A ref-off ref-profit_v1 ref-long
bash "${Q}_replay.sh" area mixed audit-off audit-full
bash "${Q}_replay.sh" CL DL
bash "${Q}_replay.sh" post-A post-B post-C post-D post-off post-profit_v1 post-long load35 pure ui
bash "${Q}_replay.sh" layout ledger guide d3a-start d3a-ui oldnpc cli world
bash "${Q}_replay.sh" oldA oldD
~~~

各ラベルは単独指定可。並列起動禁止。終了値・経過秒・最大RSS KiBは.time、stdout/stderrは.log。エンジンのassertが終了しない場合はログを調べ、途中行を完了扱いしない。worldだけは既知のLinux地図参照と終了時リソース警告を個別確認。初期pilot/fullは正式なaudit-off/fullに置き換え済み。

~~~bash
mkdir -p "$F/verified"
for k in C D; do
    grep -F "$(sha256sum "$OLD/$k.jsonl" | cut -d' ' -f1)" "${P}_work_progress.txt"
    python3 "${P}_check.py" "$OLD/$k.jsonl" "$F/verified"
done
for k in CL DL audit-off audit-full; do
    python3 "${Q}_check.py" "$F/$k.jsonl" "$F/verified"
done
for k in A B C D off profit_v1 long; do
    python3 "${R}_check.py" "$PRE/new-$k.jsonl" "$F/post-$k.jsonl"
done
for k in A D; do
    python3 "${R}_check.py" "$PRE/new120$k.jsonl" "$F/old$k.jsonl"
done
python3 "${M}_check.py" "$F/oldA.jsonl" "$F/old"
python3 "${P}_check.py" "$F/oldD.jsonl" "$F/old"
python3 "${R}_check.py" "$F/pure.jsonl" "$F/ui.jsonl"
python3 - "$F" <<'PY'
import json,sys
from pathlib import Path
def read(k):
    return list(map(json.loads,(Path(sys.argv[1])/(k+'.jsonl')).open()))
a,b=map(read,('audit-off','audit-full'))
assert len(a)==len(b)==12 and a[-1]==b[-1]
assert all(x['digest']==y['digest'] for x,y in zip(a[:-1],b[:-1]))
a,b=map(read,('load35','DL'))
assert len(a)==37 and a[-1]['complete'] and a[-1]['rng']==b[-1]['rng']
assert all(x['digest']==y['digest'] for x,y in zip(a[1:36],b[1:36],strict=True))
PY
python3 "${Q}_report.py" "$F" "$OLD" "$F/results"
python3 "${Q}_stats.py" "$F" "$F/results"
~~~

120日監査はDay119開幕→Day239、seed40401。schema3で通常のMR5a記録に到着前book、受託便、確定入荷、到着処理を追加。時刻・実行SHA・instance IDは状態一致対象外。計時の比較はheadlessで4フレーム準備後の同期advanceを対象とし、プレイヤー行動、日別digest、出力は除外。取引は個別測定。受注時間は選択後の照会から出発確定まで。朝行動は9人の判断と実行で、別途到着処理を計測。純連続は同じRE0001→RE0002出発後、到着後も含め7回のadvanceの累積。uiは境界フレームと連打を含み実機描画時間は含まない。120日監査の処理時間と非監査の性能試験を混ぜない。
