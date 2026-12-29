"""Generate or independently audit D-2a price records using the original Godot runner/checker."""
import argparse
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from contract import ROOT, digest, require
from reproduce import TESTS

RUNS = {"local": ("local_v1", "full"), "sensitive": ("local_sensitive_v1", "full"), "off": ("local_v1", "off")}


def generate(godot, output):
    for label in RUNS:
        require(not (output / f"{label}.jsonl").exists(), f"既存ログがあります: {label}")
    for label, (policy, detail) in RUNS.items():
        with tempfile.TemporaryDirectory(prefix="gom-d2a-user-") as user, (output / f"{label}.log").open("wb") as log:
            env = dict(os.environ, XDG_DATA_HOME=user, APPDATA=user)
            command = [str(godot), "--headless", "--path", str(ROOT), "--script",
                       "res://others/tests/gom_c02c_d2a_price_run.gd", "--", policy, detail, "continuous",
                       str(output / f"{label}.jsonl")]
            print(subprocess.list2cmdline(command), flush=True)
            subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)


def audit(output):
    sys.path.insert(0, str(TESTS))
    from gom_c02c_d2a_price_check import check_local, market, state_identity

    model = market.Definition()
    aggregate = output / "aggregate"
    aggregate.mkdir(exist_ok=True)
    hashes = {}
    sources = {}
    for label, (policy, detail) in RUNS.items():
        path = output / f"{label}.jsonl"
        before = digest(path)
        with path.open(encoding="utf-8") as stream:
            header = json.loads(next(stream))
        require((header["price_policy"], header["detail"], header["restore"]) == (policy, detail == "full", False),
                f"再現条件が不一致: {label}")
        hashes[label] = check_local(model, output, label, aggregate)
        require(digest(path) == before, "独立監査中に入力が変更されました")
        sources[label] = [{"file": path.name, "sha256": before}]
        if detail == "full":
            for period in (120, 360):
                for kind in ("markets", "groups", "substitutions", "equipment", "prices"):
                    table = aggregate / f"{label}-{period}-{kind}.csv"
                    sources[label].append({"file": table.name, "sha256": digest(table)})
    state_identity(hashes["local"], hashes["off"])
    require(hashes["local"][1]["rng"] == hashes["sensitive"][1]["rng"], "価格政策間の次乱数が不一致")
    report = dict(checker="gom_c02c_d2a_price_check.check_local", result="pass",
                  scope="local/sensitive full; local off state identity",
                  runs=[dict(policy="local_v1", full_source="local.jsonl", sources=sources["local"] + sources["off"]),
                        dict(policy="local_sensitive_v1", full_source="sensitive.jsonl", sources=sources["sensitive"])])
    (output / "audit.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--godot", type=Path, help="Godot 4.3 の実行ファイル。省略時は既存試験結果を監査")
    args = parser.parse_args()
    require(sys.flags.optimize == 0, "既存 checker は assert を使用します。Python -O を外してください")
    output = args.output.resolve()
    os.chdir(ROOT)
    if args.godot:
        output.mkdir(parents=True, exist_ok=True)
        generate(args.godot.resolve(), output)
    audit(output)


if __name__ == "__main__":
    main()
