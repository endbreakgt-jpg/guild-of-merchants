"""Generate and independently audit standard D-1 full/off results with the existing tools."""
import argparse
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from contract import ROOT, digest, require

TESTS = ROOT / "others/tests"


def audit(output):
    sys.path.insert(0, str(TESTS))
    from gom_c02c_d1_market_check import Definition, audit as check

    aggregate = output / "aggregate"
    aggregate.mkdir(exist_ok=True)
    paths = [output / "standard.jsonl", output / "detail-off.jsonl"]
    before = {p: digest(p) for p in paths}
    for expected_detail, path in zip((True, False), paths, strict=True):
        with path.open(encoding="utf-8") as stream:
            header = json.loads(stream.readline())
        settings = header["initial"]
        require((settings["reserve"], settings["schedule"], header["restore"], header["detail"])
                == ("standard", "phased_v1", False, expected_detail), f"標準連続走行の条件不一致: {path.name}")
        log = path.with_suffix(".log")
        if log.exists():
            require("SCRIPT ERROR:" not in log.read_text(encoding="utf-8"), f"Godot エラー: {log.name}")
    model = Definition()
    full, full_hashes, full_end = check(model, paths[0], aggregate)
    off, off_hashes, off_end = check(model, paths[1], aggregate)
    require(full["checkpoints"].keys() == {120, 360} and not off["checkpoints"], "full/off の入力種別不一致")
    require(full_hashes == off_hashes and full_end["final"] == off_end["final"] and full_end["rng"] == off_end["rng"],
            "full/off の状態 digest、期末、次乱数の不一致")
    require(all(digest(p) == before[p] for p in paths), "監査中に入力が変更されました")
    sources = [{"file": p.name, "sha256": digest(p)} for p in [*paths, *sorted(aggregate.glob("standard-*.csv"))]]
    report = dict(checker="gom_c02c_d1_market_check.audit", result="pass", full_source=paths[0].name,
                  sources=sources, summaries=[full, off], rng=full_end["rng"])
    (output / "audit.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False))


def generate(godot, output):
    for mode, label in (("full", "standard"), ("off", "detail-off")):
        require(not (output / f"{label}.jsonl").exists(), f"既存ログがあります: {label}")
    script = "res://others/tests/gom_c02c_d1_market_run.gd"
    for mode, label in (("full", "standard"), ("off", "detail-off")):
        with tempfile.TemporaryDirectory(prefix="gom-d1-user-") as user, (output / f"{label}.log").open("wb") as log:
            env = dict(os.environ, XDG_DATA_HOME=user, APPDATA=user)
            command = [str(godot), "--headless", "--path", str(ROOT), "--script", script, "--",
                       "standard", "phased_v1", mode, "continuous", str(output / f"{label}.jsonl")]
            print(f"{label}: {subprocess.list2cmdline(command)}", flush=True)
            subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=600)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--godot", type=Path, help="Godot 4.3 の実行ファイル。省略時は既存2本を監査")
    args = parser.parse_args()
    output = args.output.resolve()
    require(sys.flags.optimize == 0, "既存 checker は assert を使用します。Python -O を外してください")
    os.chdir(ROOT)
    if args.godot:
        output.mkdir(parents=True, exist_ok=True)
        generate(args.godot.resolve(), output)
    audit(output)


if __name__ == "__main__":
    main()
