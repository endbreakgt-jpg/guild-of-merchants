# MR-0 検証の再現

[結果](gom_c02c_mr0_market_foundation_summary.txt)・[進捗](gom_c02c_mr0_market_foundation_work_progress.txt)・[検証票](gom_phase4c02c_mr0_market_foundation_test_2026-12-09.txt)

Godot 4.3.stable.official.77dcf97d8、Linux x86_64、Python 3.11 以上。PR #66ブランチのプロジェクトルートで実行します。B-01/B-02/B-04の基準原本を保持している場合はSHA256を結果文書と照合して再利用できます。原本がない項目は下記手順で基準mainから作成します。B-02の候補core原本はB-03にも使います。

初回はすべての利用treeでアセットをインポートします。実行環境は既存のインポート成果を使いました。既存検証CSVのためフルインポートが停止する場合のMAPテクスチャ準備は [D-3a再現手順](gom_c02c_d3a_game_reproduce.md) を参照してください。Windowsの通常起動・試遊手順は [D-3b-1再現手順](gom_c02c_d3b1_contract_reproduce.md) にあります。

## 共通準備

~~~bash
set -euo pipefail
G=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
OUT=$(mktemp -d)
BASE=8211cfc6635f14f662dd0cd0c15e279b0760d838
LEGACY_LABEL=7ee73511db4a860395fb0fa59fbd2b133af007ec
SOURCE=$(git rev-parse HEAD)
S=others/tests
game() {
    local tree=$1 name=$2
    shift 2
    local userdata
    userdata=$(mktemp -d "$OUT/user.XXXXXX")
    XDG_DATA_HOME="$userdata" "$G" --headless --path "$tree" "$@" > "$OUT/$name.log" 2>&1
    if rg 'SCRIPT ERROR|Parse Error|Assertion failed' "$OUT/$name.log"; then
        return 1
    fi
}
"$G" --version
git worktree add --detach "$OUT/base" "$BASE"
game "$OUT/base" import-base --editor --import
game . import-mr0 --editor --import
~~~

## T1 A-01〜A-05

~~~bash
game "$OUT/base" legacy-start-base --quit-after 2
game . legacy-start --quit-after 2
rg 'World ready' "$OUT/legacy-start.log"
diff -u "$OUT/legacy-start-base.log" "$OUT/legacy-start.log"
game . start --script "res://$S/gom_c02c_d3a_start_cases.gd"
game . procurement-start res://scenes/d3a_sandbox.tscn --quit-after 2 -- \
    --order-policy=floor_v1 --contract-mode=procurement_v1
game . config --script "res://$S/gom_c02c_mr0_market_foundation_cases.gd"
rg 'A-02.*OK' "$OUT/config.log"
~~~

A-03は [監査台帳・共通境界契約](../specs/gom_c02c_mr0_boundary_audit.txt) の呼出・ガード・正本・移転相をコードと照合します。通常の起動ログには既存のLinuxケース差 Worldmap.png と終了時警告が出ます。

~~~bash
CHECKPOINT="res://$S/gom_c02c_d2c_order_process.gd"
game "$OUT/base" cp-base --script "$CHECKPOINT" -- write "$OUT/base-checkpoint.json"
game . cp-write --script "$CHECKPOINT" -- write "$OUT/checkpoint.json"
cmp "$OUT/base-checkpoint.json" "$OUT/checkpoint.json"
game . cp-resume --script "$CHECKPOINT" -- resume "$OUT/base-checkpoint.json"
for test in cp-base cp-write cp-resume; do
    rg '^(checkpoint |next RNG )' "$OUT/$test.log" > "$OUT/$test.digest"
done
cmp "$OUT/cp-base.digest" "$OUT/cp-write.digest"
cmp "$OUT/cp-write.digest" "$OUT/cp-resume.digest"
sha256sum "$OUT/"{base-checkpoint,checkpoint}.json

game . trade --script "res://$S/gom_c02c_d3a_trade_cases.gd"
for test in offer accept delivery; do
    game . "$test" --script "res://$S/gom_c02c_d3b1_${test}_cases.gd"
done
rg ' OK' "$OUT/"{start,trade,offer,accept,delivery}.log
~~~

A-04の通常save追加確認は [D-3a ver.2再現手順](gom_c02c_d3a_game_reproduce.md#a-05-旧ver2の実ファイル) の e9e087e で旧原本を作成し、基準treeと候補treeで read して移行digestを比較します。既存原本SHA256は結果文書に記録しています。

## T2 B-01〜B-04

各条件の検証と進捗記録を終えてから次の条件に進みます。B-01の LEGACY_LABEL は既存runnerが要求するメタデータ用の引数です。

~~~bash
legacy() {
    game "$1" "$2" --script "res://$S/gom_c02c_d2b_land_regression.gd" -- \
        default off off none "$OUT/$2.json" "$LEGACY_LABEL" unused
}
sandbox() {
    local tree=$1 label=$2 sha=$3
    shift 3
    game "$tree" "$label" --script "res://$S/gom_c02c_d3a_game_run.gd" -- \
        "$@" "$OUT/$label.jsonl" "$sha"
}
contracts() {
    local tree=$1 label=$2 sha=$3
    shift 3
    game "$tree" "$label" --script "res://$S/gom_c02c_d3b1_contract_run.gd" -- \
        "$@" "$OUT/$label.jsonl" "$sha"
}
d3a() { python3 "$S/gom_c02c_d3a_game_check.py" "$@"; }
d3b() { python3 "$S/gom_c02c_d3b1_contract_check.py" "$@"; }

# B-01: 旧原本がある場合は基準runを省略し、そのファイルを比較に渡す
legacy "$OUT/base" legacy-base
legacy . legacy
d3a legacy "$OUT/"{legacy-base,legacy}.json

# B-02: 既存D-3a・D-3b-1契約offのcore原本を基準に使用可
sandbox "$OUT/base" floor-base "$BASE" floor_v1 120 play core quiet
sandbox . floor-core "$SOURCE" floor_v1 120 play core quiet
d3a compare "$OUT/"{floor-base,floor-core}.jsonl
d3a verify "$OUT/"{floor-base,floor-core}.jsonl

# B-03: B-02の候補を対照に使う
sandbox . floor-off "$SOURCE" floor_v1 120 play off browse
d3a compare "$OUT/"{floor-core,floor-off}.jsonl
d3a verify "$OUT/floor-off.jsonl"

# B-04: 現行募集条件で保存済みの30日版off/browseを基準に使用可
contracts "$OUT/base" contract-base "$BASE" floor_v1 30 mixed off browse
contracts . contract-core "$SOURCE" floor_v1 30 mixed core quiet
d3b "$OUT/contract-core.jsonl" --compare "$OUT/contract-base.jsonl"
sha256sum "$OUT/"*.json "$OUT/"*.jsonl
wc -c "$OUT/"*.json "$OUT/"*.jsonl
~~~

B-02/B-03はdigest・行動に加え、以下でプレイヤーを含む試験の観測行を比較します。基準を再利用した場合は floor-base.jsonl の位置を読み替えます。

~~~bash
python3 - "$OUT/"{floor-base,floor-core,floor-off}.jsonl <<'PY'
import json
import sys

def read(path):
    with open(path, encoding="utf-8") as source:
        return [json.loads(line) for line in source]

base = read(sys.argv[1])
for path in sys.argv[2:]:
    candidate = read(path)
    for key in ("schema", "settings", "days", "seed", "run", "master_sha256",
                "geography_sha256", "position", "cap", "sizes", "funds", "mass"):
        assert base[0][key] == candidate[0][key], (path, key)
    assert [row["day"] for row in candidate[1:-1]] == list(range(120, 240)), path
    for a, b in zip(base[1:-1], candidate[1:-1], strict=True):
        for key in ("funds", "mass", "cargo", "position", "destination", "arrived", "cash"):
            assert a[key] == b[key], (path, a["day"], key)
        if base[0]["level"] == candidate[0]["level"] == "core":
            for key in ("flows", "deliveries"):
                assert a[key] == b[key], (path, a["day"], key)
    assert base[-1]["cost_basis"] == candidate[-1]["cost_basis"], path
    print(path, "header, daily raw state and final cost basis equal")
PY
~~~

契約B-04は両runのヘッダ・共通の日次状態/契約/行動・期末と次RNGを既存checkerで比較し、候補coreの消費・生産/総物量を独立検算します。観測offでは取得していない詳細を欠損として扱います。実行時間・最大RSSの計測にはGNU time、またはPythonのtime.monotonicとresource.getrusageを使えます。

B-04の日次原本を直接比較し、現行の都市間募集条件も走査できます。観測設定により異なる flows を比較から除外します。基準原本を再利用した場合は contract-base.jsonl の位置を読み替えます。

~~~bash
python3 - "$OUT/"{contract-core,contract-base}.jsonl <<'PY'
import json
import sys

def read(path):
    with open(path, encoding="utf-8") as source:
        return [json.loads(line) for line in source]

candidate, base = (read(path) for path in sys.argv[1:])
assert [row["day"] for row in candidate[1:-1]] == list(range(120, 150))
for a, b in zip(candidate[1:-1], base[1:-1], strict=True):
    assert {k: v for k, v in a.items() if k != "flows"} == {
        k: v for k, v in b.items() if k != "flows"
    }, a["day"]
    for event in a["contracts"]:
        if event["event"] in {"post", "accept", "deliver"}:
            contract = event["contract"]
            assert contract["board_city"] != contract["payload"]["dst"], contract["id"]
print("contract daily state, raw A/B and intercity constraints equal")
PY
~~~
