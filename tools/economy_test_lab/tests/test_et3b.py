"""ET-3b U1/U2 tests for `infra-audit` CLI (`schema=et3b-infra-v1`). ZERO Godot runs."""

from __future__ import annotations

import copy
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parents[3]
FIXTURE_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "et3b_infra_minimal.json"
FIXTURE_DIR = REPO / "tools" / "economy_test_lab" / "examples" / "fixtures" / "et3b_minimal"

MASTER_FP = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
GEO_FP = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
CODE_SHA = "1111111111111111111111111111111111111111"
OBS_SHA = "2222222222222222222222222222222222222222"
GODOT_BIN_SHA = "3" * 64


def _run_cli(args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-B", "-m", "tools.economy_test_lab", *args],
        cwd=str(REPO),
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )


def _tree_snapshot(root: Path) -> dict[str, tuple[int, str]]:
    snap: dict[str, tuple[int, str]] = {}
    for p in sorted(root.rglob("*")):
        if p.is_file():
            b = p.read_bytes()
            snap[str(p.relative_to(root))] = (len(b), hashlib.sha256(b).hexdigest())
    return snap


def _file_meta(path: Path) -> tuple[int, str]:
    b = path.read_bytes()
    return len(b), hashlib.sha256(b).hexdigest()


def _write_jsonl(path: Path, records: list[dict[str, Any]]) -> tuple[int, str]:
    payload = "".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) + "\n" for r in records).encode("utf-8")
    path.write_bytes(payload)
    return len(payload), hashlib.sha256(payload).hexdigest()


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def _copy_fixture(dest: Path) -> tuple[Path, Path, dict[str, Any]]:
    in_dir = dest / "in"
    shutil.copytree(FIXTURE_DIR, in_dir)
    plan = json.loads(FIXTURE_PLAN.read_text(encoding="utf-8"))
    plan["input_dir"] = str(in_dir)
    plan_path = dest / "plan.json"
    plan_path.write_text(json.dumps(plan, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return plan_path, in_dir, plan


def _refresh_role_artifact(in_dir: Path, plan: dict[str, Any], role: str, slot: str) -> None:
    ref = plan["roles"][role]["artifacts"][slot]
    sz, sha = _file_meta(in_dir / ref["path"])
    ref["size_bytes"] = sz
    ref["sha256"] = sha
    if slot == "raw_jsonl":
        leg = plan["roles"][role]["artifacts"].get("legacy_audit")
        if leg is not None:
            leg_path = in_dir / leg["path"]
            leg_doc = json.loads(leg_path.read_text(encoding="utf-8"))
            leg_doc["target_raw_sha256"] = sha
            lb = (json.dumps(leg_doc, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
            leg_path.write_bytes(lb)
            leg["size_bytes"] = len(lb)
            leg["sha256"] = hashlib.sha256(lb).hexdigest()
            leg["target_raw_sha256"] = sha


def _save_plan(plan_path: Path, plan: dict[str, Any]) -> None:
    plan_path.write_text(json.dumps(plan, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _make_simple_role(
    run_id: str,
    jpath: str,
    jsz: int,
    jsha: str,
    lpath: str,
    lsz: int,
    lsha: str,
    *,
    mode: str = "legacy",
    initial_day: int = 119,
    updates: int = 8,
    final_digest: str = "",
    final_rng: int | None = 197902706,
    trace_granularity: str = "full_daily",
    capacity_unit: str | None = None,
) -> dict[str, Any]:
    settings: dict[str, Any] = {
        "mode": mode,
        "factor": 1,
        "preserve": mode in ("I4", "I5", "I6", "I7", "I8"),
        "threshold": 7,
        "instrumentation": {"enabled": True, "detail": True},
    }
    if capacity_unit is not None:
        settings["capacity_unit"] = capacity_unit
    return {
        "run_id": run_id,
        "baseline_code_sha": CODE_SHA,
        "target_code_sha": CODE_SHA,
        "observer_code_sha": OBS_SHA,
        "godot_version": "4.3.stable.official.77dcf97d8",
        "godot_binary_sha256": GODOT_BIN_SHA,
        "seed": 40401,
        "initial_day": initial_day,
        "updates": updates,
        "settings": settings,
        "master_fingerprint": MASTER_FP,
        "geo_fingerprint": GEO_FP,
        "exit_code": 0,
        "pass_day": initial_day + updates,
        "error_count": 0,
        "final_digest": final_digest or ("a" * 64),
        "final_rng": final_rng,
        "trace_granularity": trace_granularity,
        "artifacts": {
            "raw_jsonl": {"path": jpath, "size_bytes": jsz, "sha256": jsha},
            "run_log": {"path": lpath, "size_bytes": lsz, "sha256": lsha},
        },
    }


class TestET3bU1Core(unittest.TestCase):
    def test_u1_minimal_fixture_determinism_and_immutability(self) -> None:
        before = _tree_snapshot(FIXTURE_DIR)
        with tempfile.TemporaryDirectory() as td:
            out1 = Path(td) / "out1"
            out2 = Path(td) / "out2"
            cp1 = _run_cli(["infra-audit", "--plan", str(FIXTURE_PLAN), "--out", str(out1), "--json"])
            cp2 = _run_cli(["infra-audit", "--plan", str(FIXTURE_PLAN), "--out", str(out2), "--json"])
            self.assertEqual(cp1.returncode, 0, cp1.stderr + cp1.stdout)
            self.assertEqual(cp2.returncode, 0, cp2.stderr + cp2.stdout)
            r1 = json.loads(cp1.stdout)
            r2 = json.loads(cp2.stdout)
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(r1["godot_runs"], 0)
            self.assertEqual(r1["new_updates"], 0)
            self.assertEqual(r1["check_counts"], r2["check_counts"])
            self.assertEqual(r1["first_diff"], r2["first_diff"])
            self.assertEqual(r1["plan_fingerprint"], r2["plan_fingerprint"])

            c1 = json.loads((out1 / "checks.json").read_text(encoding="utf-8"))
            c2 = json.loads((out2 / "checks.json").read_text(encoding="utf-8"))
            self.assertEqual(c1["checks"], c2["checks"])

            summary_lines = (out1 / "summary.txt").read_text(encoding="utf-8").splitlines()
            self.assertLessEqual(len(summary_lines), 80)

            # Verify manifest artifact SHA-256 matches written files & no absolute paths leaked
            manifest = json.loads((out1 / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["godot_runs"], 0)
            self.assertEqual(manifest["ai_reduction_pct"], "未測定")
            for name, exp_sha in manifest["artifact_sha256"].items():
                _, act_sha = _file_meta(out1 / name)
                self.assertEqual(act_sha, exp_sha)
                text = (out1 / name).read_text(encoding="utf-8")
                self.assertNotIn(str(REPO), text)
                self.assertNotIn("https://godotengine.org", text)  # raw log never dumped

        self.assertEqual(_tree_snapshot(FIXTURE_DIR), before)

    def test_u1_isolation_and_format_errors_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            plan_path, in_dir, plan = _copy_fixture(root)

            # 1) Same as input_dir
            cp_same = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(in_dir), "--json"])
            self.assertEqual(cp_same.returncode, 2)

            # 2) Child of input_dir
            cp_child = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(in_dir / "sub_out"), "--json"])
            self.assertEqual(cp_child.returncode, 2)
            self.assertFalse((in_dir / "sub_out").exists())

            # 3) Parent of input_dir
            cp_parent = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(root), "--json"])
            self.assertEqual(cp_parent.returncode, 2)

            # 4) Symlink on --out
            real_target = root / "real_target"
            real_target.mkdir()
            sym_out = root / "sym_out"
            os.symlink(real_target, sym_out)
            cp_sym = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(sym_out), "--json"])
            self.assertEqual(cp_sym.returncode, 2)

            # 5) Existing non-empty --out
            existing = root / "existing_out"
            existing.mkdir()
            (existing / "keep.txt").write_text("keep", encoding="utf-8")
            cp_exist = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(existing), "--json"])
            self.assertEqual(cp_exist.returncode, 2)
            self.assertEqual((existing / "keep.txt").read_text(encoding="utf-8"), "keep")

            # 6) Unknown raw_format
            bad_fmt = copy.deepcopy(plan)
            bad_fmt["raw_format"] = "unknown-v99"
            bad_fmt_path = root / "bad_fmt.json"
            _save_plan(bad_fmt_path, bad_fmt)
            cp_fmt = _run_cli(["infra-audit", "--plan", str(bad_fmt_path), "--out", str(root / "o_fmt"), "--json"])
            self.assertEqual(cp_fmt.returncode, 2)

            # 7) Mixed 8ticks unit declared on I6 mode
            bad_unit = copy.deepcopy(plan)
            bad_unit["roles"]["baseline"]["settings"]["capacity_unit"] = "8ticks"
            bad_unit_path = root / "bad_unit.json"
            _save_plan(bad_unit_path, bad_unit)
            cp_unit = _run_cli(["infra-audit", "--plan", str(bad_unit_path), "--out", str(root / "o_unit"), "--json"])
            self.assertEqual(cp_unit.returncode, 2)

    def test_u1_evidence_errors_exit_3(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)

            # 1) Missing raw_jsonl
            p1, in1, _ = _copy_fixture(root / "miss")
            (in1 / "baseline.jsonl").unlink()
            cp1 = _run_cli(["infra-audit", "--plan", str(p1), "--out", str(root / "o1"), "--json"])
            self.assertEqual(cp1.returncode, 3, cp1.stdout)
            self.assertEqual(json.loads(cp1.stdout)["exit_code"], 3)

            # 2) Legacy audit referencing different raw SHA-256
            p2, in2, plan2 = _copy_fixture(root / "leghash")
            leg_path = in2 / "baseline_legacy.json"
            leg_doc = json.loads(leg_path.read_text(encoding="utf-8"))
            leg_doc["target_raw_sha256"] = "0" * 64
            lb = (json.dumps(leg_doc, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
            leg_path.write_bytes(lb)
            plan2["roles"]["baseline"]["artifacts"]["legacy_audit"]["size_bytes"] = len(lb)
            plan2["roles"]["baseline"]["artifacts"]["legacy_audit"]["sha256"] = hashlib.sha256(lb).hexdigest()
            plan2["roles"]["baseline"]["artifacts"]["legacy_audit"]["target_raw_sha256"] = "0" * 64
            _save_plan(p2, plan2)
            cp2 = _run_cli(["infra-audit", "--plan", str(p2), "--out", str(root / "o2"), "--json"])
            self.assertEqual(cp2.returncode, 3, cp2.stdout)
            chk2 = json.loads((root / "o2" / "checks.json").read_text(encoding="utf-8"))
            prov2 = next(c for c in chk2["checks"] if c["check_id"] == "c03:baseline:provenance")
            self.assertEqual(prov2["status"], "未実施")

            # 3) Missing daily RNG (footer.rng only) -> c01:daily_rng is 未実施 (exit 3), terminal still OK
            p3, in3, plan3 = _copy_fixture(root / "norng")
            for role in ("baseline", "candidate"):
                recs = _read_jsonl(in3 / f"{role}.jsonl")
                for r in recs:
                    r.pop("next_rng_state", None)
                    r.pop("rng_stage", None)
                    r.pop("rng_generator", None)
                    r.pop("rng_consuming", None)
                _write_jsonl(in3 / f"{role}.jsonl", recs)
                _refresh_role_artifact(in3, plan3, role, "raw_jsonl")
            plan3["check_scopes"] = ["c01"]
            _save_plan(p3, plan3)
            cp3 = _run_cli(["infra-audit", "--plan", str(p3), "--out", str(root / "o3"), "--json"])
            self.assertEqual(cp3.returncode, 3, cp3.stdout)
            chk3 = {c["check_id"]: c for c in json.loads((root / "o3" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk3["c01:terminal"]["status"], "OK")
            self.assertEqual(chk3["c01:daily_state"]["status"], "OK")
            self.assertEqual(chk3["c01:daily_rng"]["status"], "未実施")

    def test_u1_terminal_only_and_rng_separation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            in_dir = root / "in"
            in_dir.mkdir()
            log_text = "Godot Engine v4.3.stable.official.77dcf97d8\nautonomy PASS 127\n"
            (in_dir / "run.log").write_text(log_text, encoding="utf-8")
            lsz, lsha = _file_meta(in_dir / "run.log")

            header = {
                "record_type": "header", "seed": 40401, "master": {"fingerprint": MASTER_FP},
                "geo": GEO_FP, "initial": {"day": 119, "bg": {}},
            }
            footer = {"record_type": "footer", "complete": True, "day": 127, "rng": 197902706}
            jsz, jsha = _write_jsonl(in_dir / "term.jsonl", [header, footer])
            plan = {
                "schema": "et3b-infra-v1",
                "data_class": "fixture",
                "case_id": "term_only",
                "raw_format": "5d-jsonl-v1",
                "comparison_kind": "single_run_audit",
                "input_dir": str(in_dir),
                "check_scopes": ["c01"],
                "roles": {
                    "baseline": _make_simple_role(
                        "term_run", "term.jsonl", jsz, jsha, "run.log", lsz, lsha,
                        trace_granularity="terminal_only",
                    )
                },
            }
            plan_path = root / "term_plan.json"
            _save_plan(plan_path, plan)
            cp = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(root / "o_term"), "--json"])
            self.assertEqual(cp.returncode, 3, cp.stdout)
            chk = {c["check_id"]: c for c in json.loads((root / "o_term" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk["c01:terminal"]["status"], "OK")
            self.assertEqual(chk["c01:daily_state"]["status"], "未実施")
            self.assertEqual(chk["c01:daily_rng"]["status"], "未実施")

            # Mixing next_rng_state vs next_rng_output -> daily_rng MUST be 未実施 (never compare state with output!)
            p_mix, in_mix, plan_mix = _copy_fixture(root / "rngmix")
            c_recs = _read_jsonl(in_mix / "candidate.jsonl")
            for r in c_recs:
                if "next_rng_state" in r:
                    r["next_rng_output"] = r.pop("next_rng_state")
            _write_jsonl(in_mix / "candidate.jsonl", c_recs)
            _refresh_role_artifact(in_mix, plan_mix, "candidate", "raw_jsonl")
            plan_mix["check_scopes"] = ["c01"]
            _save_plan(p_mix, plan_mix)
            cp_mix = _run_cli(["infra-audit", "--plan", str(p_mix), "--out", str(root / "o_mix"), "--json"])
            self.assertEqual(cp_mix.returncode, 3, cp_mix.stdout)
            chk_mix = {c["check_id"]: c for c in json.loads((root / "o_mix" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk_mix["c01:daily_rng"]["status"], "未実施")

    def test_u1_intentional_mode_diff_i5_vs_i7(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p, in_dir, plan = _copy_fixture(root)
            plan["roles"]["baseline"]["settings"]["mode"] = "I5"
            plan["roles"]["baseline"]["settings"]["capacity_unit"] = "8ticks"
            plan["roles"]["candidate"]["settings"]["mode"] = "I7"
            plan["roles"]["candidate"]["settings"]["capacity_unit"] = "16ticks"
            plan["check_scopes"] = ["c01"]
            _save_plan(p, plan)
            cp = _run_cli(["infra-audit", "--plan", str(p), "--out", str(root / "o_i5_i7"), "--json"])
            self.assertEqual(cp.returncode, 0, cp.stdout)
            chk = {c["check_id"]: c for c in json.loads((root / "o_i5_i7" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk["c01:daily_state"]["status"], "対象外")
            self.assertEqual(chk["c01:daily_rng"]["status"], "対象外")


class TestET3bU2Mutations(unittest.TestCase):
    def test_u2_120d_mid_run_state_and_rng_divergence_and_reconvergence(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            in_dir = root / "in"
            in_dir.mkdir()
            log_text = "Godot Engine v4.3.stable.official.77dcf97d8\nautonomy PASS 239\n"
            (in_dir / "run.log").write_text(log_text, encoding="utf-8")
            lsz, lsha = _file_meta(in_dir / "run.log")

            header = {
                "record_type": "header", "seed": 40401, "master": {"fingerprint": MASTER_FP},
                "geo": GEO_FP, "initial": {"day": 119, "bg": {}},
            }
            footer = {"record_type": "footer", "complete": True, "day": 239, "rng": 197902706}
            b_recs = [header]
            c_recs = [header]
            for day in range(120, 240):
                d_hash = hashlib.sha256(f"d120:{day}".encode()).hexdigest()
                base_row = {
                    "day": day, "shipment": {"day": day - 1, "jobs": [], "resumed": []},
                    "received": {"day": day, "jobs": [], "edges": []},
                    "bg": {}, "receipts": {}, "value": 100,
                    "timing": {"us": 500 + day},
                    "next_rng_state": 500000 + day,
                    "rng_stage": "post_daily", "rng_generator": "godot_pcg32", "rng_consuming": False,
                    "digest": d_hash,
                }
                cand_row = copy.deepcopy(base_row)
                cand_row["timing"]["us"] = 800 + day  # permitted timing diff
                # Diverge ONLY on Days 150 and 151, reconverge on Day 152
                if day in (150, 151):
                    cand_row["value"] = 999
                    cand_row["next_rng_state"] = 999000 + day
                b_recs.append(base_row)
                c_recs.append(cand_row)
            b_recs.append(footer)
            c_recs.append(footer)

            b_sz, b_sha = _write_jsonl(in_dir / "base.jsonl", b_recs)
            c_sz, c_sha = _write_jsonl(in_dir / "cand.jsonl", c_recs)
            plan = {
                "schema": "et3b-infra-v1",
                "data_class": "fixture",
                "case_id": "u2_120d_reconverge",
                "raw_format": "5d-jsonl-v1",
                "comparison_kind": "legacy_vs_disabled_120d",
                "input_dir": str(in_dir),
                "check_scopes": ["c01"],
                "roles": {
                    "baseline": _make_simple_role("base120", "base.jsonl", b_sz, b_sha, "run.log", lsz, lsha, mode="legacy", initial_day=119, updates=120, final_digest=b_recs[-2]["digest"]),
                    "candidate": _make_simple_role("cand120", "cand.jsonl", c_sz, c_sha, "run.log", lsz, lsha, mode="disabled", initial_day=119, updates=120, final_digest=c_recs[-2]["digest"]),
                },
            }
            plan_path = root / "plan120.json"
            _save_plan(plan_path, plan)
            cp = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(root / "o120"), "--json"])
            self.assertEqual(cp.returncode, 1, cp.stdout)
            checks = {c["check_id"]: c for c in json.loads((root / "o120" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(checks["c01:terminal"]["status"], "OK")
            self.assertEqual(checks["c01:daily_state"]["status"], "NG")
            self.assertEqual(checks["c01:daily_state"]["first_diff"]["day"], 150)
            self.assertEqual(checks["c01:daily_state"]["first_diff"]["candidate_line"], 32)  # header=1, day120=2 -> day150=32
            self.assertEqual(checks["c01:daily_state"]["evidence"]["reconverged_day"], 152)
            self.assertEqual(checks["c01:daily_rng"]["status"], "NG")
            self.assertEqual(checks["c01:daily_rng"]["first_diff"]["day"], 150)
            self.assertEqual(checks["c01:daily_rng"]["evidence"]["reconverged_day"], 152)

    def test_u2_8d_unknown_diff_and_missing_day(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)

            # Unknown diff on Day 124 (line 6)
            p1, in1, plan1 = _copy_fixture(root / "unkdiff")
            c_recs = _read_jsonl(in1 / "candidate.jsonl")
            c_recs[5]["unexpected_field"] = 42  # Day 124
            _write_jsonl(in1 / "candidate.jsonl", c_recs)
            _refresh_role_artifact(in1, plan1, "candidate", "raw_jsonl")
            plan1["check_scopes"] = ["c01"]
            _save_plan(p1, plan1)
            cp1 = _run_cli(["infra-audit", "--plan", str(p1), "--out", str(root / "o1"), "--json"])
            self.assertEqual(cp1.returncode, 1, cp1.stdout)
            chk1 = {c["check_id"]: c for c in json.loads((root / "o1" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk1["c01:daily_state"]["first_diff"]["day"], 124)
            self.assertEqual(chk1["c01:daily_state"]["first_diff"]["candidate_line"], 6)

            # Missing Day 125
            p2, in2, plan2 = _copy_fixture(root / "missday")
            c_recs2 = [r for r in _read_jsonl(in2 / "candidate.jsonl") if r.get("day") != 125 or r.get("record_type") == "footer"]
            _write_jsonl(in2 / "candidate.jsonl", c_recs2)
            _refresh_role_artifact(in2, plan2, "candidate", "raw_jsonl")
            plan2["check_scopes"] = ["c01", "c02"]
            _save_plan(p2, plan2)
            cp2 = _run_cli(["infra-audit", "--plan", str(p2), "--out", str(root / "o2"), "--json"])
            self.assertEqual(cp2.returncode, 1, cp2.stdout)
            chk2 = {c["check_id"]: c for c in json.loads((root / "o2" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk2["c01:day_continuity"]["status"], "NG")
            self.assertEqual(chk2["c01:day_continuity"]["first_diff"]["day"], 125)
            self.assertEqual(chk2["c02:candidate:day_continuity"]["status"], "NG")

    def test_u2_relay_waiting_next_window_carryover(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            in_dir = root / "in"
            in_dir.mkdir()
            log_text = "Godot Engine v4.3.stable.official.77dcf97d8\nautonomy PASS 144\n"
            (in_dir / "run.log").write_text(log_text, encoding="utf-8")
            lsz, lsha = _file_meta(in_dir / "run.log")

            header = {
                "record_type": "header", "seed": 40401, "master": {"fingerprint": MASTER_FP},
                "geo": GEO_FP, "initial": {"day": 119, "bg": {}},
            }
            j = {
                "job_id": 10, "src": "RE0001", "dest": "RE0003", "pid": "PR001",
                "quantity": 1, "size": 1, "ask": 10.0, "goods": 10.0, "fee": 1.0,
                "freight": 1.0, "reserved_goods": 10.0, "payer": ["city_private", "RE0003"],
                "purpose": "private", "departure_day": 137, "eta": 141,
                "path": {"edges": ["RT01", "RT02"], "cities": ["RE0001", "RE0002", "RE0003"], "lengths": [1, 1], "days": 2},
                "index": 0, "state": "transit",
            }
            recs = [header]
            for day in range(120, 145):
                ship_j, resumed, recv_j, recv_e, bg, rcpt = [], [], [], [], {}, {}
                oticks: dict[str, Any] = {}
                if day == 138:
                    ship_j = [dict(j)]
                    bg = {"10": dict(j, state="transit", index=0)}
                    rcpt = {"10": {"remaining": 1, "eta": 141, "city": "RE0003", "pid": "PR001", "owner": "city_private:RE0003"}}
                    oticks["RT01|RE0001"] = {"prev": 0, "added": 20, "overflow": 0, "used": 16, "closing": 4}
                elif day == 139:
                    recv_e = [{"job_id": 10, "edge_id": "RT01", "src": "RE0001"}]
                    bg = {"10": dict(j, state="waiting", index=1, wait_since=139)}
                    rcpt = {"10": {"remaining": 1, "eta": 141, "city": "RE0003", "pid": "PR001", "owner": "city_private:RE0003"}}
                    oticks["RT01|RE0001"] = {"prev": 4, "added": 20, "overflow": 0, "used": 0, "closing": 24}
                elif day == 140:
                    resumed = [10]
                    bg = {"10": dict(j, state="transit", index=1)}
                    rcpt = {"10": {"remaining": 1, "eta": 141, "city": "RE0003", "pid": "PR001", "owner": "city_private:RE0003"}}
                    oticks["RT01|RE0001"] = {"prev": 24, "added": 20, "overflow": 0, "used": 0, "closing": 44}
                    oticks["RT02|RE0001"] = {"prev": 0, "added": 20, "overflow": 0, "used": 16, "closing": 4}
                elif day == 141:
                    recv_e = [{"job_id": 10, "edge_id": "RT02", "src": "RE0001"}]
                    recv_j = [dict(j, state="delivered", reserved_goods=0.0)]
                    oticks["RT01|RE0001"] = {"prev": 44, "added": 20, "overflow": 0, "used": 0, "closing": 64}
                    oticks["RT02|RE0001"] = {"prev": 4, "added": 20, "overflow": 0, "used": 0, "closing": 24}
                elif day > 141:
                    prev1 = 64 + (day - 142) * 20
                    prev2 = 24 + (day - 142) * 20
                    oticks["RT01|RE0001"] = {"prev": prev1, "added": 20, "overflow": 0, "used": 0, "closing": prev1 + 20}
                    oticks["RT02|RE0001"] = {"prev": prev2, "added": 20, "overflow": 0, "used": 0, "closing": prev2 + 20}
                recs.append({
                    "day": day, "capacity_unit": "16ticks",
                    "shipment": {"day": day - 1, "jobs": ship_j, "resumed": resumed},
                    "received": {"day": day, "jobs": recv_j, "edges": recv_e},
                    "bg": bg, "receipts": rcpt, "protected": {},
                    "origin_ticks": oticks, "blocked_edges": [],
                    "digest": hashlib.sha256(f"w:{day}".encode()).hexdigest(),
                })
            recs.append({"record_type": "footer", "complete": True, "day": 144, "rng": 197902706})
            jsz, jsha = _write_jsonl(in_dir / "win.jsonl", recs)
            leg = {
                "auditor_version": "5d-legacy-win-v1",
                "target_raw_sha256": jsha,
                "verdict": "OK",
                "totals": {"shipped": 1, "final_arrived": 1, "end_pending": 0, "end_waiting": 0},
                "windows": [
                    {"window": "120-139", "shipped": 1, "final_arrived": 0, "end_pending": 1, "end_waiting": 1},
                    {"window": "140-144", "shipped": 0, "final_arrived": 1, "end_pending": 0, "end_waiting": 0},
                ],
            }
            lb = (json.dumps(leg, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
            (in_dir / "win_legacy.json").write_bytes(lb)
            role = _make_simple_role(
                "win25", "win.jsonl", jsz, jsha, "run.log", lsz, lsha,
                mode="I6", capacity_unit="16ticks", initial_day=119, updates=25, final_digest=recs[-2]["digest"],
            )
            role["artifacts"]["legacy_audit"] = {
                "path": "win_legacy.json", "size_bytes": len(lb), "sha256": hashlib.sha256(lb).hexdigest(),
                "target_raw_sha256": jsha, "auditor_version": "5d-legacy-win-v1",
            }
            plan = {
                "schema": "et3b-infra-v1", "data_class": "fixture", "case_id": "u2_window_carryover",
                "raw_format": "5d-jsonl-v1", "comparison_kind": "single_run_audit",
                "input_dir": str(in_dir), "check_scopes": ["c02", "c03"], "roles": {"baseline": role},
            }
            pp = root / "win_plan.json"
            _save_plan(pp, plan)
            cp = _run_cli(["infra-audit", "--plan", str(pp), "--out", str(root / "o_win"), "--json"])
            self.assertEqual(cp.returncode, 0, cp.stdout)

    def test_u2_c02_and_c03_individual_mutations(self) -> None:
        cases = [
            ("blockade", 1, "c02:baseline:capacity_ledger", "blockade_freeze_violation", 5),
            ("owner_swap", 1, "c02:baseline:reservations", "reservation_owner_swap", 2),
            ("dup_settle", 1, "c02:baseline:escrow_and_settlement", "duplicate_settlement", 6),
            ("origin_change", 1, "c02:baseline:origin_immutability", "origin_changed_on_relay", 3),
            ("neg_balance", 1, "c02:baseline:capacity_ledger", "negative_capacity_balance", 2),
            ("missing_key", 1, "c02:baseline:capacity_ledger", "missing_previously_materialized_origin_key", 4),
            ("missing_oticks", 3, "c02:baseline:capacity_ledger", "origin_ticks_ledger_missing", None),
            ("missing_receipts", 3, "c02:baseline:reservations", "receipts_detail_missing", None),
            ("legacy_off_by_1", 1, "c03:baseline:full_period", None, 9),
        ]
        for kind, exp_code, exp_check, exp_reason, exp_line in cases:
            with self.subTest(case=kind):
                with tempfile.TemporaryDirectory() as td:
                    root = Path(td)
                    p, in_dir, plan = _copy_fixture(root)
                    recs = _read_jsonl(in_dir / "baseline.jsonl")
                    if kind == "blockade":
                        recs[4]["origin_ticks"]["RT01|RE0001"]["added"] = 10  # Day 123 (line 5)
                        recs[4]["origin_ticks"]["RT01|RE0001"]["closing"] = 54
                    elif kind == "owner_swap":
                        recs[1]["receipts"]["1"]["owner"] = "city_private:RE0002"  # Day 120 (line 2)
                    elif kind == "dup_settle":
                        dup = copy.deepcopy(recs[3]["received"]["jobs"][0])  # job 2 delivered on Day 122
                        recs[5]["received"]["jobs"].append(dup)  # duplicated on Day 124 (line 6)
                    elif kind == "origin_change":
                        recs[2]["received"]["edges"][0]["src"] = "RE0002"  # Day 121 (line 3)
                    elif kind == "neg_balance":
                        recs[1]["origin_ticks"]["RT01|RE0001"]["prev"] = 4
                        recs[1]["origin_ticks"]["RT01|RE0001"]["added"] = 0
                        recs[1]["origin_ticks"]["RT01|RE0001"]["closing"] = -12  # Day 120 (line 2)
                    elif kind == "missing_key":
                        del recs[3]["origin_ticks"]["RT01|RE0004"]  # Day 122 (line 4)
                    elif kind == "missing_oticks":
                        for r in recs:
                            r.pop("origin_ticks", None)
                    elif kind == "missing_receipts":
                        for r in recs:
                            r.pop("receipts", None)

                    _write_jsonl(in_dir / "baseline.jsonl", recs)
                    _refresh_role_artifact(in_dir, plan, "baseline", "raw_jsonl")

                    if kind == "legacy_off_by_1":
                        leg_path = in_dir / "baseline_legacy.json"
                        leg_doc = json.loads(leg_path.read_text(encoding="utf-8"))
                        leg_doc["totals"]["shipped"] = 3  # raw has 2
                        lb = (json.dumps(leg_doc, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
                        leg_path.write_bytes(lb)
                        plan["roles"]["baseline"]["artifacts"]["legacy_audit"]["size_bytes"] = len(lb)
                        plan["roles"]["baseline"]["artifacts"]["legacy_audit"]["sha256"] = hashlib.sha256(lb).hexdigest()

                    plan["check_scopes"] = ["c03"] if kind == "legacy_off_by_1" else ["c02"]
                    plan["roles"].pop("candidate", None)
                    _save_plan(p, plan)

                    cp = _run_cli(["infra-audit", "--plan", str(p), "--out", str(root / "out"), "--json"])
                    self.assertEqual(cp.returncode, exp_code, f"{kind}: {cp.stdout}")
                    chk_map = {c["check_id"]: c for c in json.loads((root / "out" / "checks.json").read_text(encoding="utf-8"))["checks"]}
                    target = chk_map[exp_check]
                    self.assertEqual(target["status"], "NG" if exp_code == 1 else "未実施")
                    if exp_reason is not None and exp_code == 1:
                        self.assertEqual(target["first_diff"]["reason"], exp_reason)
                    elif exp_reason is not None and exp_code == 3:
                        self.assertEqual(target["actual"], exp_reason)
                    if exp_line is not None:
                        self.assertEqual(target["first_diff"]["source_line"], exp_line)

    def test_u2_crosscheck_with_existing_5c_escrow(self) -> None:
        # Run existing read-only 5c Escrow directly on the SAME synthetic baseline.jsonl fixture.
        tests_dir = str(REPO / "others" / "tests")
        if tests_dir not in sys.path:
            sys.path.insert(0, tests_dir)
        from gom_c02c_mr5b2e1a5c_infra_evaluation_audit import Escrow  # noqa: PLC0415

        def run_5c_escrow(recs: list[dict[str, Any]]) -> None:
            esc = Escrow()
            for r in recs[1:-1]:
                esc.step(r["day"], r["shipment"]["jobs"], r["received"]["jobs"], r["bg"], r["receipts"])

        base_recs = _read_jsonl(FIXTURE_DIR / "baseline.jsonl")
        # 1) Normal case: 5c Escrow passes
        run_5c_escrow(base_recs)

        # 2) Duplicate settlement: 5c Escrow rejects (same as ET-3b)
        dup_recs = copy.deepcopy(base_recs)
        dup_recs[5]["received"]["jobs"].append(copy.deepcopy(dup_recs[3]["received"]["jobs"][0]))
        with self.assertRaises(AssertionError):
            run_5c_escrow(dup_recs)

        # 3) Missing reservation ticket: 5c Escrow rejects (same as ET-3b)
        miss_rcpt = copy.deepcopy(base_recs)
        del miss_rcpt[1]["receipts"]["1"]
        with self.assertRaises(KeyError):
            run_5c_escrow(miss_rcpt)

        # 4) Reservation owner swap: 5c Escrow does NOT check ticket['owner'] (known gap covered by ET-3b)
        swap_recs = copy.deepcopy(base_recs)
        swap_recs[1]["receipts"]["1"]["owner"] = "city_private:RE0002"
        run_5c_escrow(swap_recs)  # passes silently in 5c; ET-3b detects it above!


class TestET3bR1Fixes(unittest.TestCase):
    def test_r1_1_origin_tick_carryover_mismatch_and_lazy_first_materialization(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p, in_dir, plan = _copy_fixture(root / "carryover")
            recs = _read_jsonl(in_dir / "candidate.jsonl")
            # Day 121 (index 2, line 3): single-day equation 14+20-0-0==34 holds, but Day 120 closing was 4!
            recs[2]["origin_ticks"]["RT01|RE0001"]["prev"] = 14
            recs[2]["origin_ticks"]["RT01|RE0001"]["closing"] = 34
            _write_jsonl(in_dir / "candidate.jsonl", recs)
            _refresh_role_artifact(in_dir, plan, "candidate", "raw_jsonl")
            plan["check_scopes"] = ["c02", "c03"]
            _save_plan(p, plan)

            cp = _run_cli(["infra-audit", "--plan", str(p), "--out", str(root / "o_carry"), "--json"])
            self.assertEqual(cp.returncode, 1, cp.stdout)
            chk = {c["check_id"]: c for c in json.loads((root / "o_carry" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            cap = chk["c02:candidate:capacity_ledger"]
            self.assertEqual(cap["status"], "NG")
            self.assertEqual(cap["first_diff"]["reason"], "origin_tick_carryover_mismatch")
            self.assertEqual(cap["first_diff"]["day"], 121)
            self.assertEqual(cap["first_diff"]["source_line"], 3)
            self.assertEqual(cap["first_diff"]["target_id"], "RT01|RE0001")
            self.assertEqual(cap["first_diff"]["expected_prev"], 4.0)
            self.assertEqual(cap["first_diff"]["actual_prev"], 14)

            # First materialization with prev > 0 (lazy addition per #106) MUST remain valid (exit 0)
            p_lazy, in_lazy, plan_lazy = _copy_fixture(root / "lazy")
            lrecs = _read_jsonl(in_lazy / "candidate.jsonl")
            # RT02|RE0001 first materializes on Day 122 (index 3) with prev=40 (not 0), closing=44
            lrecs[3]["origin_ticks"]["RT02|RE0001"] = {"prev": 40, "added": 20, "overflow": 0, "used": 16, "closing": 44}
            for idx in range(4, 9):
                if idx == 4:
                    lrecs[idx]["origin_ticks"]["RT02|RE0001"] = {"prev": 44, "added": 20, "overflow": 0, "used": 0, "closing": 64}
                else:
                    pv = 64 + (idx - 5) * 20
                    lrecs[idx]["origin_ticks"]["RT02|RE0001"] = {"prev": pv, "added": 20, "overflow": 0, "used": 0, "closing": pv + 20}
            _write_jsonl(in_lazy / "candidate.jsonl", lrecs)
            _refresh_role_artifact(in_lazy, plan_lazy, "candidate", "raw_jsonl")
            plan_lazy["check_scopes"] = ["c02", "c03"]
            _save_plan(p_lazy, plan_lazy)
            cp_lazy = _run_cli(["infra-audit", "--plan", str(p_lazy), "--out", str(root / "o_lazy"), "--json"])
            self.assertEqual(cp_lazy.returncode, 0, cp_lazy.stdout)

    def test_r1_2_daily_ledger_required_fields_and_blocked_edges_types(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)

            # 2a) Day 121 origin_ticks removed: c02 alone -> exit 3 (欠測)
            p1, in1, plan1 = _copy_fixture(root / "drop_ot")
            r1 = _read_jsonl(in1 / "candidate.jsonl")
            del r1[2]["origin_ticks"]
            _write_jsonl(in1 / "candidate.jsonl", r1)
            _refresh_role_artifact(in1, plan1, "candidate", "raw_jsonl")
            plan1["check_scopes"] = ["c02"]
            _save_plan(p1, plan1)
            cp1 = _run_cli(["infra-audit", "--plan", str(p1), "--out", str(root / "o1"), "--json"])
            self.assertEqual(cp1.returncode, 3, cp1.stdout)
            chk1 = {c["check_id"]: c for c in json.loads((root / "o1" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk1["c02:candidate:capacity_ledger"]["status"], "未実施")
            self.assertEqual(chk1["c02:candidate:capacity_ledger"]["first_diff"]["reason"], "origin_ticks_missing_on_day")
            self.assertEqual(chk1["c02:candidate:capacity_ledger"]["first_diff"]["day"], 121)

            # 2b) Same missing Day 121 origin_ticks with legacy verdict=OK in c02+c03 -> exit 1 (完備宣言との矛盾)
            plan1["check_scopes"] = ["c02", "c03"]
            _save_plan(p1, plan1)
            cp1b = _run_cli(["infra-audit", "--plan", str(p1), "--out", str(root / "o1b"), "--json"])
            self.assertEqual(cp1b.returncode, 1, cp1b.stdout)

            # 2c) Day 121 RT01|RE0001 overflow column removed -> exit 3 (no silent 0 fill)
            p2, in2, plan2 = _copy_fixture(root / "drop_ov")
            r2 = _read_jsonl(in2 / "candidate.jsonl")
            del r2[2]["origin_ticks"]["RT01|RE0001"]["overflow"]
            _write_jsonl(in2 / "candidate.jsonl", r2)
            _refresh_role_artifact(in2, plan2, "candidate", "raw_jsonl")
            plan2["check_scopes"] = ["c02"]
            _save_plan(p2, plan2)
            cp2 = _run_cli(["infra-audit", "--plan", str(p2), "--out", str(root / "o2"), "--json"])
            self.assertEqual(cp2.returncode, 3, cp2.stdout)
            chk2 = {c["check_id"]: c for c in json.loads((root / "o2" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk2["c02:candidate:capacity_ledger"]["status"], "未実施")
            self.assertEqual(chk2["c02:candidate:capacity_ledger"]["first_diff"]["reason"], "missing_origin_tick_fields")
            self.assertEqual(chk2["c02:candidate:capacity_ledger"]["first_diff"]["missing_fields"], ["overflow"])
            self.assertEqual(chk2["c02:candidate:capacity_ledger"]["first_diff"]["day"], 121)

            # 2d) Day 121 blocked_edges key removed -> exit 3
            p3, in3, plan3 = _copy_fixture(root / "drop_be")
            r3 = _read_jsonl(in3 / "candidate.jsonl")
            del r3[2]["blocked_edges"]
            _write_jsonl(in3 / "candidate.jsonl", r3)
            _refresh_role_artifact(in3, plan3, "candidate", "raw_jsonl")
            plan3["check_scopes"] = ["c02"]
            _save_plan(p3, plan3)
            cp3 = _run_cli(["infra-audit", "--plan", str(p3), "--out", str(root / "o3"), "--json"])
            self.assertEqual(cp3.returncode, 3, cp3.stdout)
            chk3 = {c["check_id"]: c for c in json.loads((root / "o3" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk3["c02:candidate:capacity_ledger"]["first_diff"]["reason"], "blocked_edges_missing_on_day")

            # 2e) Type errors -> exit 2 (blocked_edges non-list, overflow non-number)
            for tag, mutator in (
                ("bad_be", lambda rr: rr[2].__setitem__("blocked_edges", "RT01")),
                ("bad_ov", lambda rr: rr[2]["origin_ticks"]["RT01|RE0001"].__setitem__("overflow", "0")),
                ("bad_ot", lambda rr: rr[2].__setitem__("origin_ticks", [])),
            ):
                pt, intd, plant = _copy_fixture(root / tag)
                rt = _read_jsonl(intd / "candidate.jsonl")
                mutator(rt)
                _write_jsonl(intd / "candidate.jsonl", rt)
                _refresh_role_artifact(intd, plant, "candidate", "raw_jsonl")
                plant["check_scopes"] = ["c02"]
                _save_plan(pt, plant)
                cpt = _run_cli(["infra-audit", "--plan", str(pt), "--out", str(root / f"o_{tag}"), "--json"])
                self.assertEqual(cpt.returncode, 2, f"{tag}: {cpt.stdout}")

    def test_r1_3_c03_duplicate_extra_missing_windows_and_verdict_first_diff(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)

            def write_leg(in_dir: Path, plan: dict[str, Any], leg_doc: dict[str, Any]) -> None:
                lp = in_dir / "candidate_legacy.json"
                lb = (json.dumps(leg_doc, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
                lp.write_bytes(lb)
                plan["roles"]["candidate"]["artifacts"]["legacy_audit"]["size_bytes"] = len(lb)
                plan["roles"]["candidate"]["artifacts"]["legacy_audit"]["sha256"] = hashlib.sha256(lb).hexdigest()

            # 3a) Duplicate window prepended with shipped=999 (must NOT be overwritten by later valid entry)
            p1, in1, plan1 = _copy_fixture(root / "dup_win")
            leg1 = json.loads((in1 / "candidate_legacy.json").read_text(encoding="utf-8"))
            leg1["windows"].insert(0, {"window": "120-127", "shipped": 999, "final_arrived": 2, "end_pending": 0, "end_waiting": 0})
            write_leg(in1, plan1, leg1)
            plan1["check_scopes"] = ["c02", "c03"]
            _save_plan(p1, plan1)
            cp1 = _run_cli(["infra-audit", "--plan", str(p1), "--out", str(root / "o1"), "--json"])
            self.assertEqual(cp1.returncode, 1, cp1.stdout)
            chk1 = {c["check_id"]: c for c in json.loads((root / "o1" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk1["c03:candidate:windows"]["status"], "NG")
            self.assertEqual(chk1["c03:candidate:windows"]["first_diff"]["field"], "duplicate_window")

            # 3b) Extra window appended
            p2, in2, plan2 = _copy_fixture(root / "extra_win")
            leg2 = json.loads((in2 / "candidate_legacy.json").read_text(encoding="utf-8"))
            leg2["windows"].append({"window": "128-135", "shipped": 0, "final_arrived": 0, "end_pending": 0, "end_waiting": 0})
            write_leg(in2, plan2, leg2)
            plan2["check_scopes"] = ["c02", "c03"]
            _save_plan(p2, plan2)
            cp2 = _run_cli(["infra-audit", "--plan", str(p2), "--out", str(root / "o2"), "--json"])
            self.assertEqual(cp2.returncode, 1, cp2.stdout)
            chk2 = {c["check_id"]: c for c in json.loads((root / "o2" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk2["c03:candidate:windows"]["first_diff"]["field"], "extra_window")

            # 3c) summary_only=false, verdict=OK with non-null first_diff -> NG (exit 1)
            p3, in3, plan3 = _copy_fixture(root / "ok_fd")
            leg3 = json.loads((in3 / "candidate_legacy.json").read_text(encoding="utf-8"))
            leg3["summary_only"] = False
            leg3["verdict"] = "OK"
            leg3["first_diff"] = {"day": 121, "reason": "mismatch"}
            write_leg(in3, plan3, leg3)
            plan3["check_scopes"] = ["c02", "c03"]
            _save_plan(p3, plan3)
            cp3 = _run_cli(["infra-audit", "--plan", str(p3), "--out", str(root / "o3"), "--json"])
            self.assertEqual(cp3.returncode, 1, cp3.stdout)
            chk3 = {c["check_id"]: c for c in json.loads((root / "o3" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk3["c03:candidate:full_period"]["status"], "NG")
            self.assertEqual(chk3["c03:candidate:full_period"]["first_diff"]["field"], "legacy_verdict_first_diff_conflict")

            # 3d) Both NG in detailed mode: matching vs mismatching vs missing vs non-overlapping first_diff
            for tag, fd_val, exp_status in (
                ("ng_match", {"day": 121, "source_line": 3, "target_id": "RT01|RE0001", "reason": "origin_tick_carryover_mismatch"}, "OK"),
                ("ng_diff", {"day": 125, "source_line": 3, "target_id": "RT01|RE0001", "reason": "origin_tick_carryover_mismatch"}, "NG"),
                ("ng_miss", None, "NG"),
                ("ng_nook", {"custom_note": "unmapped"}, "未実施"),
            ):
                pd, ind, pland = _copy_fixture(root / tag)
                rd = _read_jsonl(ind / "candidate.jsonl")
                rd[2]["origin_ticks"]["RT01|RE0001"]["prev"] = 14
                rd[2]["origin_ticks"]["RT01|RE0001"]["closing"] = 34
                _write_jsonl(ind / "candidate.jsonl", rd)
                _refresh_role_artifact(ind, pland, "candidate", "raw_jsonl")
                legd = json.loads((ind / "candidate_legacy.json").read_text(encoding="utf-8"))
                legd["summary_only"] = False
                legd["verdict"] = "NG"
                if fd_val is not None:
                    legd["first_diff"] = fd_val
                else:
                    legd.pop("first_diff", None)
                write_leg(ind, pland, legd)
                pland["check_scopes"] = ["c02", "c03"]
                _save_plan(pd, pland)
                cpd = _run_cli(["infra-audit", "--plan", str(pd), "--out", str(root / f"o_{tag}"), "--json"])
                self.assertEqual(cpd.returncode, 1, f"{tag}: {cpd.stdout}")
                chkd = {c["check_id"]: c for c in json.loads((root / f"o_{tag}" / "checks.json").read_text(encoding="utf-8"))["checks"]}
                self.assertEqual(chkd["c03:candidate:first_diff"]["status"], exp_status, tag)

    def _build_mixed_union_case(self, case_dir: Path) -> tuple[Path, Path, dict[str, Any], list[dict[str, Any]]]:
        plan_path, in_dir, plan = _copy_fixture(case_dir)
        recs = _read_jsonl(in_dir / "candidate.jsonl")
        # Normalize bg jobs to carry real-format buy/buy_id fields on every day
        for rec in recs[1:]:
            for bjid, bj in rec.get("bg", {}).items():
                bj.setdefault("buy", f"{bj['dest']}/{bj['purpose']}/{bj['pid']}/buy")
                bj.setdefault("buy_id", 100 + int(bj["job_id"]))
                rec["receipts"][bjid] = {
                    "id": bj["job_id"],
                    "city": bj["dest"],
                    "key": bj["buy"],
                    "buy_id": bj["buy_id"],
                    "purpose": bj["purpose"],
                    "pid": bj["pid"],
                    "eta": bj["eta"],
                    "remaining": bj["quantity"],
                    "state": "reserved",
                }
        # Day 120 (recs[1]) adds carrier_job (fleet id=90, player id=91),
        # active contract (id=92), and delivered contract (id=93, must NOT require receipt).
        cj_fleet = {
            "job_id": 90, "dest": "RE0003", "buy": "RE0003/household/PR059/buy",
            "buy_id": 301, "purpose": "household", "pid": "PR059", "eta": 122, "quantity": 1,
        }
        cj_player = {
            "job_id": 91, "dest": "RE0004", "buy": "RE0004/household/PR016/buy",
            "buy_id": 302, "purpose": "household", "pid": "PR016", "eta": 123, "quantity": 2,
        }
        ct_active = {
            "job_id": 92, "state": "moving", "dest": "RE0005",
            "buy": "RE0005/industry:RE0005:MILL/PR010/buy", "buy_id": 303,
            "purpose": "industry:RE0005:MILL", "pid": "PR010", "eta": 125, "quantity": 3,
        }
        ct_done = {
            "job_id": 93, "state": "delivered", "dest": "RE0006",
            "buy": "RE0006/household/PR010/buy", "buy_id": 304,
            "purpose": "household", "pid": "PR010", "eta": 120, "quantity": 1,
        }
        for idx, rec in enumerate(recs[1:], start=1):
            if idx == 1:
                rec["fleet"] = [{"id": "NPC08", "carrier_job": {"jobs": [cj_fleet]}}]
                rec["player"] = {"id": "PLAYER", "carrier_job": {"jobs": [cj_player]}}
                rec["contracts"] = {"92": ct_active, "93": ct_done}
                for item in (cj_fleet, cj_player, ct_active):
                    rec["receipts"][str(item["job_id"])] = {
                        "id": item["job_id"], "city": item["dest"], "key": item["buy"],
                        "buy_id": item["buy_id"], "purpose": item["purpose"],
                        "pid": item["pid"], "eta": item["eta"],
                        "remaining": item["quantity"], "state": "reserved",
                    }
            else:
                rec["fleet"] = [{"id": "NPC08"}]
                rec["player"] = {"id": "PLAYER"}
                rec["contracts"] = {"93": ct_done}
        plan["check_scopes"] = ["c02"]
        return plan_path, in_dir, plan, recs

    def test_u3_reservation_union_normal_mixed_ok(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            plan_path, in_dir, plan, recs = self._build_mixed_union_case(root / "ok")
            _write_jsonl(in_dir / "candidate.jsonl", recs)
            _refresh_role_artifact(in_dir, plan, "candidate", "raw_jsonl")
            _save_plan(plan_path, plan)
            cp = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(root / "out"), "--json"])
            self.assertEqual(cp.returncode, 0, cp.stdout + cp.stderr)
            chk = {c["check_id"]: c for c in json.loads((root / "out" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            rc = chk["c02:candidate:reservations"]
            self.assertEqual(rc["status"], "OK")
            self.assertEqual(rc["evidence"]["reservation_scope"], "union_bg_carrier_contract")
            self.assertFalse(rc["evidence"]["derived_owner_used"])
            self.assertEqual(rc["evidence"]["source_counts"]["carrier_job"], 2)
            self.assertEqual(rc["evidence"]["source_counts"]["contract"], 1)
            # BG escrow must remain strictly isolated and OK
            self.assertEqual(chk["c02:candidate:escrow_and_settlement"]["status"], "OK")

    def test_u3_reservation_union_abnormal_cases(self) -> None:
        cases = (
            ("duplicate_id", "c02:candidate:reservations", "duplicate_reservation_job_id"),
            ("orphan_extra", "c02:candidate:reservations", "receipts_keys_mismatch_union"),
            ("missing_carrier", "c02:candidate:reservations", "receipts_keys_mismatch_union"),
            ("mismatch_contract", "c02:candidate:reservations", "reservation_ticket_mismatch"),
            ("mix_into_bg_escrow", "c02:candidate:jobs_and_flow", "pending_flow_mismatch"),
            ("mix_value_into_bg_escrow", "c02:candidate:escrow_and_settlement", "escrow_balance_mismatch_by_origin"),
        )
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            for tag, target_cid, exp_reason in cases:
                plan_path, in_dir, plan, recs = self._build_mixed_union_case(root / tag)
                d120 = recs[1]
                if tag == "duplicate_id":
                    dup = copy.deepcopy(d120["fleet"][0]["carrier_job"]["jobs"][0])
                    dup["job_id"] = 1  # collides with bg job_id 1
                    d120["fleet"][0]["carrier_job"]["jobs"].append(dup)
                elif tag == "orphan_extra":
                    d120["receipts"]["999"] = {
                        "id": 999, "city": "RE0009", "key": "RE0009/household/PR053/buy",
                        "buy_id": 999, "purpose": "household", "pid": "PR053",
                        "eta": 130, "remaining": 1, "state": "reserved",
                    }
                elif tag == "missing_carrier":
                    del d120["receipts"]["90"]
                elif tag == "mismatch_contract":
                    d120["receipts"]["92"]["eta"] = 129  # tampered ETA
                elif tag == "mix_into_bg_escrow":
                    # Injecting non-bg carrier_job into bg breaks flow & duplicate reservation id
                    fake_bg = copy.deepcopy(d120["bg"]["1"])
                    fake_bg["job_id"] = 90
                    fake_bg["reserved_goods"] = 50.0
                    d120["bg"]["90"] = fake_bg
                elif tag == "mix_value_into_bg_escrow":
                    # Mixing non-bg amount into bg job reserved_goods breaks bg origin escrow
                    d120["bg"]["1"]["reserved_goods"] = float(d120["bg"]["1"]["reserved_goods"]) + 50.0
                _write_jsonl(in_dir / "candidate.jsonl", recs)
                _refresh_role_artifact(in_dir, plan, "candidate", "raw_jsonl")
                _save_plan(plan_path, plan)
                cp = _run_cli(["infra-audit", "--plan", str(plan_path), "--out", str(root / f"o_{tag}"), "--json"])
                self.assertEqual(cp.returncode, 1, f"{tag}: {cp.stdout}")
                chk = {c["check_id"]: c for c in json.loads((root / f"o_{tag}" / "checks.json").read_text(encoding="utf-8"))["checks"]}
                self.assertEqual(chk[target_cid]["status"], "NG", tag)
                self.assertEqual(chk[target_cid]["first_diff"]["reason"], exp_reason, tag)
                if tag == "mix_into_bg_escrow":
                    self.assertEqual(chk["c02:candidate:reservations"]["status"], "NG")
                    self.assertEqual(chk["c02:candidate:reservations"]["first_diff"]["reason"], "duplicate_reservation_job_id")

    def test_u3_reservation_union_missing_evidence_unmet(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            # 1) Missing fleet collection while player/contracts present -> 未実施 (exit 3)
            p1, in1, plan1, recs1 = self._build_mixed_union_case(root / "miss_col")
            del recs1[1]["fleet"]
            _write_jsonl(in1 / "candidate.jsonl", recs1)
            _refresh_role_artifact(in1, plan1, "candidate", "raw_jsonl")
            _save_plan(p1, plan1)
            cp1 = _run_cli(["infra-audit", "--plan", str(p1), "--out", str(root / "o1"), "--json"])
            self.assertEqual(cp1.returncode, 3, cp1.stdout)
            chk1 = {c["check_id"]: c for c in json.loads((root / "o1" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk1["c02:candidate:reservations"]["status"], "未実施")
            self.assertEqual(chk1["c02:candidate:reservations"]["actual"], "reservation_source_collections_missing")

            # 2) Missing required ticket field (buy_id) on carrier_job -> 未実施 (exit 3)
            p2, in2, plan2, recs2 = self._build_mixed_union_case(root / "miss_field")
            del recs2[1]["fleet"][0]["carrier_job"]["jobs"][0]["buy_id"]
            _write_jsonl(in2 / "candidate.jsonl", recs2)
            _refresh_role_artifact(in2, plan2, "candidate", "raw_jsonl")
            _save_plan(p2, plan2)
            cp2 = _run_cli(["infra-audit", "--plan", str(p2), "--out", str(root / "o2"), "--json"])
            self.assertEqual(cp2.returncode, 3, cp2.stdout)
            chk2 = {c["check_id"]: c for c in json.loads((root / "o2" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk2["c02:candidate:reservations"]["status"], "未実施")
            self.assertEqual(chk2["c02:candidate:reservations"]["actual"], "reservation_source_fields_missing")

    def test_r2_receipts_null_and_non_dict_rejected_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            # Reviewer repro: receipts["90"] = None / non-dict -> exit 2 (never silently skipped!)
            for tag, bad_val in (("null", None), ("str", "bad"), ("list", []), ("int", 123)):
                p, ind, plan, recs = self._build_mixed_union_case(root / f"bad_{tag}")
                recs[1]["receipts"]["90"] = bad_val
                _write_jsonl(ind / "candidate.jsonl", recs)
                _refresh_role_artifact(ind, plan, "candidate", "raw_jsonl")
                _save_plan(p, plan)
                cp = _run_cli(["infra-audit", "--plan", str(p), "--out", str(root / f"o_{tag}"), "--json"])
                self.assertEqual(cp.returncode, 2, f"{tag}: {cp.stdout} {cp.stderr}")

            # Non-dict value on an extra orphan key must also return exit 2
            p_ex, in_ex, plan_ex, recs_ex = self._build_mixed_union_case(root / "bad_extra_null")
            recs_ex[1]["receipts"]["999"] = None
            _write_jsonl(in_ex / "candidate.jsonl", recs_ex)
            _refresh_role_artifact(in_ex, plan_ex, "candidate", "raw_jsonl")
            _save_plan(p_ex, plan_ex)
            cp_ex = _run_cli(["infra-audit", "--plan", str(p_ex), "--out", str(root / "o_ex"), "--json"])
            self.assertEqual(cp_ex.returncode, 2, cp_ex.stdout + cp_ex.stderr)

            # Missing key stays NG (exit 1)
            p_m, in_m, plan_m, recs_m = self._build_mixed_union_case(root / "miss_key")
            del recs_m[1]["receipts"]["90"]
            _write_jsonl(in_m / "candidate.jsonl", recs_m)
            _refresh_role_artifact(in_m, plan_m, "candidate", "raw_jsonl")
            _save_plan(p_m, plan_m)
            cp_m = _run_cli(["infra-audit", "--plan", str(p_m), "--out", str(root / "o_m"), "--json"])
            self.assertEqual(cp_m.returncode, 1, cp_m.stdout)
            chk_m = {c["check_id"]: c for c in json.loads((root / "o_m" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk_m["c02:candidate:reservations"]["status"], "NG")
            self.assertEqual(chk_m["c02:candidate:reservations"]["first_diff"]["reason"], "receipts_keys_mismatch_union")

            # Missing entire receipts dict stays 未実施 (exit 3)
            p_r, in_r, plan_r, recs_r = self._build_mixed_union_case(root / "miss_rcpt")
            recs_r[1].pop("receipts", None)
            _write_jsonl(in_r / "candidate.jsonl", recs_r)
            _refresh_role_artifact(in_r, plan_r, "candidate", "raw_jsonl")
            _save_plan(p_r, plan_r)
            cp_r = _run_cli(["infra-audit", "--plan", str(p_r), "--out", str(root / "o_r"), "--json"])
            self.assertEqual(cp_r.returncode, 3, cp_r.stdout)
            chk_r = {c["check_id"]: c for c in json.loads((root / "o_r" / "checks.json").read_text(encoding="utf-8"))["checks"]}
            self.assertEqual(chk_r["c02:candidate:reservations"]["status"], "未実施")
            self.assertEqual(chk_r["c02:candidate:reservations"]["actual"], "receipts_detail_missing")


if __name__ == "__main__":
    unittest.main()
