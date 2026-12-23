"""ET-3a unit and CLI tests (U1-U4): synthetic data only, ZERO Godot launches, ZERO new updates."""

from __future__ import annotations

import csv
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

from tools.economy_test_lab import repo_root
from tools.economy_test_lab.audit.engine import execute_audit_command

REPO = repo_root()
MINIMAL_AUDIT_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "et3a_audit_minimal.json"
MINIMAL_FIXTURE_DIR = REPO / "tools" / "economy_test_lab" / "examples" / "fixtures" / "et3a_minimal"
ET1_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "infra_queue.json"
ET2_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "infra_s4.json"

SHA_OLD = "1111111111111111111111111111111111111111"
SHA_NEW = "2222222222222222222222222222222222222222"


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _digest_obj(obj: dict[str, Any]) -> str:
    raw = json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _snapshot_tree_strict(root: Path) -> dict[str, tuple[str, str, int, int]]:
    """Capture files, directories (including empty dirs), sizes, hashes, and mtime_ns."""
    snap: dict[str, tuple[str, str, int, int]] = {}
    if not root.exists():
        return snap
    st_root = root.lstat()
    snap["."] = ("dir", "", 0, st_root.st_mtime_ns)
    for p in sorted(root.rglob("*")):
        rel = p.relative_to(root).as_posix()
        st = p.lstat()
        if p.is_symlink():
            snap[rel] = ("symlink", os.readlink(p), 0, st.st_mtime_ns)
        elif p.is_dir():
            snap[rel] = ("dir", "", 0, st.st_mtime_ns)
        elif p.is_file():
            snap[rel] = ("file", _sha256(p), st.st_size, st.st_mtime_ns)
    return snap


def _run_cli(
    args: list[str],
    *,
    cwd: Path | None = None,
) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ)
    existing_pp = env.get("PYTHONPATH", "")
    env["PYTHONPATH"] = f"{REPO}{os.pathsep}{existing_pp}" if existing_pp else str(REPO)
    return subprocess.run(
        [sys.executable, "-B", "-m", "tools.economy_test_lab", *args],
        cwd=str(cwd if cwd is not None else REPO),
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )


def _copy_minimal_bundle(dest_root: Path, input_subdir: str = "inputs") -> tuple[Path, Path, dict[str, Any]]:
    """Copy minimal fixture into dest_root/<input_subdir> and return (plan_path, input_dir, plan_dict)."""
    dest_root.mkdir(parents=True, exist_ok=True)
    inp_dir = dest_root / input_subdir
    shutil.copytree(MINIMAL_FIXTURE_DIR, inp_dir)
    plan_doc = json.loads(MINIMAL_AUDIT_PLAN.read_text(encoding="utf-8"))
    plan_doc["input_dir"] = input_subdir
    plan_path = dest_root / "plan.json"
    plan_path.write_text(json.dumps(plan_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return plan_path, inp_dir, plan_doc


def _rehash_plan_artifacts(plan_doc: dict[str, Any], inp_dir: Path) -> None:
    for role_obj in plan_doc["roles"].values():
        for art in role_obj["artifacts"].values():
            p = inp_dir / art["path"]
            if p.is_file():
                art["sha256"] = _sha256(p)


def _write_plan(plan_path: Path, plan_doc: dict[str, Any]) -> Path:
    plan_path.write_text(json.dumps(plan_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return plan_path


def _write_csv(path: Path, cols: tuple[str, ...], rows: list[tuple[Any, ...]]) -> None:
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(cols)
        w.writerows(rows)


class TestU1CliAndIsolation(unittest.TestCase):
    def test_public_cli_unicode_space_relative_paths_and_strict_json_stdout(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            work_dir = tdir / "作業 フォルダ"
            work_dir.mkdir(parents=True)
            bundle_dir = tdir / "監査 ケース"
            plan_path, inp_dir, _ = _copy_minimal_bundle(bundle_dir, input_subdir="原本 データ")
            out_dir = tdir / "結果 出力" / "日本語 空白"

            inp_snap = _snapshot_tree_strict(inp_dir)
            rel_plan = os.path.relpath(plan_path, work_dir)
            rel_out = os.path.relpath(out_dir, work_dir)

            cp = _run_cli(["audit", "--plan", rel_plan, "--out", rel_out, "--json"], cwd=work_dir)
            self.assertEqual(cp.returncode, 0, cp.stderr)

            # stdout must be a SINGLE strict UTF-8 JSON object
            parsed = json.loads(cp.stdout)
            self.assertEqual(parsed["exit_code"], 0)
            self.assertEqual(parsed["command"], "audit")
            self.assertEqual(parsed["godot_runs"], 0)
            self.assertEqual(parsed["godot_version_probes"], 0)
            self.assertEqual(parsed["new_updates"], 0)
            self.assertFalse(parsed["real_case_certified"])
            self.assertGreater(parsed["check_counts"]["OK"], 0)
            self.assertEqual(parsed["check_counts"]["NG"], 0)
            self.assertEqual(parsed["check_counts"]["未実施"], 0)

            # Input tree completely untouched
            self.assertEqual(_snapshot_tree_strict(inp_dir), inp_snap)

            # Required output artifacts exist, summary <= 80 lines, no absolute paths leaked
            for fname in ("plan.json", "checks.json", "summary.txt", "manifest.json"):
                fp = out_dir / fname
                self.assertTrue(fp.is_file(), fname)
                content = fp.read_text(encoding="utf-8")
                self.assertNotIn(str(tdir), content, f"absolute temp path leaked in {fname}")
                self.assertNotIn(str(REPO), content, f"absolute repo path leaked in {fname}")
            self.assertNotIn(str(tdir), cp.stdout)
            self.assertLessEqual(len((out_dir / "summary.txt").read_text(encoding="utf-8").splitlines()), 80)

            # Also verify bundled minimal example plan directly from REPO cwd
            out_bundled = tdir / "同梱 最小例 出力"
            cp_b = _run_cli(["audit", "--plan", "tools/economy_test_lab/examples/et3a_audit_minimal.json", "--out", str(out_bundled), "--json"])
            self.assertEqual(cp_b.returncode, 0, cp_b.stderr)
            self.assertEqual(json.loads(cp_b.stdout)["exit_code"], 0)

            # Overwrite prohibition: running again to the SAME populated out_dir -> exit 2, out_dir untouched!
            out_snap = _snapshot_tree_strict(out_dir)
            cp_ow = _run_cli(["audit", "--plan", rel_plan, "--out", rel_out, "--json"], cwd=work_dir)
            self.assertEqual(cp_ow.returncode, 2)
            self.assertEqual(json.loads(cp_ow.stdout)["exit_code"], 2)
            self.assertEqual(_snapshot_tree_strict(out_dir), out_snap)

    def test_reject_duplicate_keys_bool_days_nan_and_unknown_columns_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 1) Plan-level errors: duplicate key, bool days, NaN, unknown key, real_data in 3a, empty scopes
            base_plan_path, base_inp, base_doc = _copy_minimal_bundle(tdir / "base")
            base_inp_snap = _snapshot_tree_strict(base_inp)

            dup_plan = tdir / "dup_plan.json"
            dup_plan.write_text(
                base_plan_path.read_text(encoding="utf-8").replace(
                    '"schema": "et3-audit-v1",', '"schema": "et3-audit-v1", "schema": "et3-audit-v1",', 1
                ),
                encoding="utf-8",
            )
            cp_dup = _run_cli(["audit", "--plan", str(dup_plan), "--out", str(tdir / "o_dup"), "--json"])
            self.assertEqual(cp_dup.returncode, 2)
            self.assertEqual(json.loads(cp_dup.stdout)["exit_code"], 2)
            self.assertFalse((tdir / "o_dup").exists())

            nan_plan = tdir / "nan_plan.json"
            nan_plan.write_text(
                base_plan_path.read_text(encoding="utf-8").replace('"seed": 40401', '"seed": NaN', 1),
                encoding="utf-8",
            )
            cp_nan = _run_cli(["audit", "--plan", str(nan_plan), "--out", str(tdir / "o_nan"), "--json"])
            self.assertEqual(cp_nan.returncode, 2)
            self.assertEqual(json.loads(cp_nan.stdout)["exit_code"], 2)

            plan_mutations = [
                ("bool_initial_day", lambda d: d["roles"]["baseline"].update({"initial_day": True})),
                ("bool_updates", lambda d: d["roles"]["baseline"].update({"updates": True})),
                ("bool_seed", lambda d: d["roles"]["baseline"].update({"seed": True})),
                ("unknown_top_key", lambda d: d.update({"exclude_paths": ["state.stocks"]})),
                ("unknown_role_key", lambda d: d["roles"]["baseline"].update({"extra": 1})),
                ("unknown_artifact_slot", lambda d: d["roles"]["baseline"]["artifacts"].update({"unknown_slot": {"path": "a.csv", "sha256": "0" * 64}})),
                ("real_data_rejected_in_3a", lambda d: d.update({"data_class": "real_data"})),
                ("empty_check_scopes", lambda d: d.update({"check_scopes": []})),
            ]
            for label, mut in plan_mutations:
                with self.subTest(plan_mutation=label):
                    doc = json.loads(json.dumps(base_doc))
                    doc["input_dir"] = str(base_inp)
                    mut(doc)
                    pf = _write_plan(tdir / f"pm_{label}.json", doc)
                    out_cand = tdir / f"out_{label}"
                    res = execute_audit_command(pf, out_cand, base_root=REPO)
                    self.assertEqual(res["exit_code"], 2, f"{label}: {res}")
                    self.assertFalse(out_cand.exists())

            self.assertEqual(_snapshot_tree_strict(base_inp), base_inp_snap)

            # 2) Raw file format errors (with plan SHA-256 recomputed so parser itself is tested!):
            #    duplicate JSONL key, bool day in JSONL, NaN in JSONL, unknown JSONL key,
            #    real_data header in JSONL, duplicate CSV header, unknown CSV column, bool day in CSV, NaN in CSV
            raw_cases = [
                "jsonl_dup_key",
                "jsonl_bool_day",
                "jsonl_nan_state",
                "jsonl_unknown_key",
                "jsonl_real_data_disguised",
                "csv_dup_header",
                "csv_unknown_column",
                "csv_bool_day",
                "csv_nan_amount",
            ]
            for rcase in raw_cases:
                with self.subTest(raw_case=rcase):
                    c_plan, c_inp, c_doc = _copy_minimal_bundle(tdir / f"raw_{rcase}")
                    tr_path = c_inp / "candidate_trace.jsonl"
                    bal_path = c_inp / "baseline_balances.csv"
                    lines = tr_path.read_text(encoding="utf-8").splitlines()
                    if rcase == "jsonl_dup_key":
                        lines[1] = lines[1].replace('"day": 120,', '"day": 120, "day": 120,', 1)
                        tr_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
                    elif rcase == "jsonl_bool_day":
                        d1 = json.loads(lines[1])
                        d1["day"] = True
                        lines[1] = json.dumps(d1, ensure_ascii=False)
                        tr_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
                    elif rcase == "jsonl_nan_state":
                        lines[1] = lines[1].replace('"cash": 100.0', '"cash": NaN', 1)
                        tr_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
                    elif rcase == "jsonl_unknown_key":
                        d1 = json.loads(lines[1])
                        d1["unexpected_col"] = 123
                        lines[1] = json.dumps(d1, ensure_ascii=False)
                        tr_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
                    elif rcase == "jsonl_real_data_disguised":
                        h0 = json.loads(lines[0])
                        h0["data_class"] = "real_data"
                        lines[0] = json.dumps(h0, ensure_ascii=False)
                        tr_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
                    elif rcase == "csv_dup_header":
                        b_lines = bal_path.read_text(encoding="utf-8").splitlines()
                        b_lines[0] = b_lines[0] + ",unit"
                        b_lines[1] = b_lines[1] + ",G"
                        bal_path.write_text("\n".join(b_lines) + "\n", encoding="utf-8")
                    elif rcase == "csv_unknown_column":
                        b_lines = bal_path.read_text(encoding="utf-8").splitlines()
                        b_lines[0] = b_lines[0] + ",extra_untracked_col"
                        for idx in range(1, len(b_lines)):
                            b_lines[idx] = b_lines[idx] + ",0"
                        bal_path.write_text("\n".join(b_lines) + "\n", encoding="utf-8")
                    elif rcase == "csv_bool_day":
                        b_lines = bal_path.read_text(encoding="utf-8").splitlines()
                        b_lines[1] = "True" + b_lines[1][b_lines[1].index(","):]
                        bal_path.write_text("\n".join(b_lines) + "\n", encoding="utf-8")
                    elif rcase == "csv_nan_amount":
                        b_lines = bal_path.read_text(encoding="utf-8").splitlines()
                        parts = b_lines[1].split(",")
                        parts[5] = "NaN"
                        b_lines[1] = ",".join(parts)
                        bal_path.write_text("\n".join(b_lines) + "\n", encoding="utf-8")

                    _rehash_plan_artifacts(c_doc, c_inp)
                    _write_plan(c_plan, c_doc)
                    snap_before = _snapshot_tree_strict(c_inp)
                    out_rc = tdir / f"out_raw_{rcase}"
                    cp_rc = _run_cli(["audit", "--plan", str(c_plan), "--out", str(out_rc), "--json"])
                    self.assertEqual(cp_rc.returncode, 2, f"{rcase}: {cp_rc.stdout} / {cp_rc.stderr}")
                    self.assertEqual(json.loads(cp_rc.stdout)["exit_code"], 2)
                    self.assertFalse(out_rc.exists())
                    self.assertEqual(_snapshot_tree_strict(c_inp), snap_before)

            # 3) Cross-schema CLI routing rejection (exit 2)
            self.assertEqual(_run_cli(["audit", "--plan", str(ET1_PLAN), "--out", str(tdir / "x1"), "--json"]).returncode, 2)
            self.assertEqual(_run_cli(["audit", "--plan", str(ET2_PLAN), "--out", str(tdir / "x2"), "--json"]).returncode, 2)
            for other_cmd in ("plan", "analyze", "compare", "export", "run", "resume"):
                cp_x = _run_cli([other_cmd, "--plan", str(MINIMAL_AUDIT_PLAN), "--out", str(tdir / f"x_{other_cmd}"), "--json"])
                self.assertEqual(cp_x.returncode, 2, other_cmd)

    def test_path_escape_overlap_symlinks_and_missing_or_hash_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            plan_path, inp_dir, plan_doc = _copy_minimal_bundle(tdir / "iso", input_subdir="inputs")
            inp_snap = _snapshot_tree_strict(inp_dir)

            # 1) Path traversal / escape in plan -> exit 2
            for bad_label, mut in [
                ("parent_input_dir", lambda d: d.update({"input_dir": "../outside"})),
                ("parent_artifact_path", lambda d: d["roles"]["baseline"]["artifacts"]["daily_trace"].update({"path": "../outside.jsonl"})),
                ("abs_artifact_path", lambda d: d["roles"]["baseline"]["artifacts"]["daily_trace"].update({"path": "/etc/passwd"})),
                ("backslash_artifact_path", lambda d: d["roles"]["baseline"]["artifacts"]["daily_trace"].update({"path": "sub\\trace.jsonl"})),
            ]:
                with self.subTest(escape=bad_label):
                    d = json.loads(json.dumps(plan_doc))
                    mut(d)
                    pf = _write_plan(tdir / f"esc_{bad_label}.json", d)
                    out_e = tdir / f"out_esc_{bad_label}"
                    cp_e = _run_cli(["audit", "--plan", str(pf), "--out", str(out_e), "--json"])
                    self.assertEqual(cp_e.returncode, 2)
                    self.assertEqual(json.loads(cp_e.stdout)["exit_code"], 2)
                    self.assertFalse(out_e.exists())

            # 2) Output same as input, inside input, parent of input, or inside repo -> exit 2 BEFORE mkdir/lock!
            for bad_out in (inp_dir, inp_dir / "nested_out", tdir / "iso", REPO / "others" / "tests" / "_forbidden_et3a"):
                cp_o = _run_cli(["audit", "--plan", str(plan_path), "--out", str(bad_out), "--json"])
                self.assertEqual(cp_o.returncode, 2, str(bad_out))
                self.assertEqual(json.loads(cp_o.stdout)["exit_code"], 2)
            self.assertFalse((inp_dir / "nested_out").exists())
            self.assertFalse((REPO / "others" / "tests" / "_forbidden_et3a").exists())
            self.assertEqual(_snapshot_tree_strict(inp_dir), inp_snap)

            # 3) Symlinks on --out (direct & parent intermediate), --plan, input_dir, and raw file -> exit 2!
            real_target = tdir / "real_target"
            real_target.mkdir()
            sym_parent = tdir / "sym_parent"
            sym_parent.symlink_to(real_target)
            cp_sym_out = _run_cli(["audit", "--plan", str(plan_path), "--out", str(sym_parent / "child"), "--json"])
            self.assertEqual(cp_sym_out.returncode, 2)
            self.assertEqual(list(real_target.iterdir()), [])

            sym_plan = tdir / "sym_plan.json"
            sym_plan.symlink_to(plan_path)
            self.assertEqual(_run_cli(["audit", "--plan", str(sym_plan), "--out", str(tdir / "o_sp"), "--json"]).returncode, 2)

            sym_inp_case = tdir / "sym_inp_case"
            sym_inp_case.mkdir()
            (sym_inp_case / "link_in").symlink_to(inp_dir)
            d_si = json.loads(json.dumps(plan_doc))
            d_si["input_dir"] = "link_in"
            pf_si = _write_plan(sym_inp_case / "plan.json", d_si)
            self.assertEqual(_run_cli(["audit", "--plan", str(pf_si), "--out", str(tdir / "o_si"), "--json"]).returncode, 2)

            # Raw file replaced by symlink -> exit 2
            rf_plan, rf_inp, _ = _copy_minimal_bundle(tdir / "sym_raw")
            outside_file = tdir / "outside_trace.jsonl"
            shutil.move(str(rf_inp / "candidate_trace.jsonl"), str(outside_file))
            (rf_inp / "candidate_trace.jsonl").symlink_to(outside_file)
            self.assertEqual(_run_cli(["audit", "--plan", str(rf_plan), "--out", str(tdir / "o_sr"), "--json"]).returncode, 2)

            # 4) Missing raw file -> exit 3, single strict JSON stdout, source tree unchanged
            miss_plan, miss_inp, _ = _copy_minimal_bundle(tdir / "miss_case")
            (miss_inp / "candidate_trace.jsonl").unlink()
            miss_snap = _snapshot_tree_strict(miss_inp)
            cp_miss = _run_cli(["audit", "--plan", str(miss_plan), "--out", str(tdir / "out_miss"), "--json"])
            self.assertEqual(cp_miss.returncode, 3, cp_miss.stderr)
            j_miss = json.loads(cp_miss.stdout)
            self.assertEqual(j_miss["exit_code"], 3)
            self.assertEqual(_snapshot_tree_strict(miss_inp), miss_snap)

            # 5) Hash mismatch -> exit 3, single strict JSON stdout, source tree unchanged
            hm_plan, hm_inp, _ = _copy_minimal_bundle(tdir / "hm_case")
            (hm_inp / "baseline_transactions.csv").write_text(
                (hm_inp / "baseline_transactions.csv").read_text(encoding="utf-8").replace("A_ships_3_to_B", "tampered_note"),
                encoding="utf-8",
            )
            hm_snap = _snapshot_tree_strict(hm_inp)
            cp_hm = _run_cli(["audit", "--plan", str(hm_plan), "--out", str(tdir / "out_hm"), "--json"])
            self.assertEqual(cp_hm.returncode, 3, cp_hm.stderr)
            j_hm = json.loads(cp_hm.stdout)
            self.assertEqual(j_hm["exit_code"], 3)
            self.assertEqual(_snapshot_tree_strict(hm_inp), hm_snap)


def _make_c01_trace_records(
    *,
    source_sha: str,
    mode: str,
    seed: int = 40401,
    initial_day: int = 119,
    updates: int = 120,
    inst_enabled: bool = True,
    inst_detail: bool = True,
    granularity: str = "full_daily",
    base_us: int = 2000,
    state_mutator: Any = None,
    rng_mutator: Any = None,
    daily_list_mutator: Any = None,
) -> list[dict[str, Any]]:
    header = {
        "record_type": "header",
        "observation_version": "et3a-sim-obs-v1",
        "data_class": "fixture",
        "source_sha": source_sha,
        "mode": mode,
        "seed": seed,
        "initial_day": initial_day,
        "updates": updates,
        "instrumentation": {"enabled": inst_enabled, "detail": inst_detail},
        "trace_granularity": granularity,
    }
    daily_rows: list[dict[str, Any]] = []
    last_dg = ""
    last_rng = 0
    for offset in range(1, updates + 1):
        d = initial_day + offset
        st: dict[str, Any] = {
            "funds": {
                "RE0001": {"private": 5000.0 + offset, "public": 1000.0},
                "RE0002": {"private": 3000.0 - offset, "public": 800.0},
            },
            "stocks": {
                "RE0001": {"PR001": 10 + (offset % 5), "PR003": 25},
                "RE0002": {"PR001": 4, "PR003": 18 + (offset % 3)},
            },
            "in_transit": {"jobs_open": offset % 4},
        }
        if state_mutator is not None:
            state_mutator(d, st)
        dg = _digest_obj(st)
        rng_val = 197902700 + offset
        if rng_mutator is not None:
            rng_val = rng_mutator(d, rng_val)
        last_dg = dg
        last_rng = rng_val
        detail_obj = (
            {
                "elapsed": base_us + offset * 7,
                "classes": {"worker": 12, "merchant": 3},
                "industry": {"iron_active": offset % 2},
                "public": {"quotes": 4},
            }
            if inst_detail
            else {}
        )
        daily_rows.append({
            "record_type": "daily",
            "day": d,
            "next_rng": rng_val,
            "state_digest": dg,
            "state": st,
            "timing": {
                "us": base_us + offset * 11,
                "logistics_us": (base_us // 2) + offset * 3,
                "wall_clock_utc": f"2026-12-23T02:{offset % 60:02d}:00Z",
            },
            "detail": detail_obj,
        })

    if daily_list_mutator is not None:
        daily_rows = daily_list_mutator(daily_rows)
        if daily_rows:
            last_dg = daily_rows[-1]["state_digest"]
            last_rng = daily_rows[-1]["next_rng"]

    footer = {
        "record_type": "footer",
        "complete": True,
        "final_day": initial_day + updates,
        "final_rng": last_rng,
        "final_digest": last_dg,
    }
    if granularity == "terminal_only":
        return [header, footer]
    return [header, *daily_rows, footer]


def _write_jsonl_records(path: Path, records: list[dict[str, Any]]) -> str:
    payload = ("\n".join(json.dumps(r, ensure_ascii=False, sort_keys=True) for r in records) + "\n").encode("utf-8")
    path.write_bytes(payload)
    return hashlib.sha256(payload).hexdigest()


def _build_c01_only_plan(
    *,
    case_id: str,
    comparison_kind: str,
    input_dir_rel: str,
    base_sha: str,
    cand_sha: str,
    base_mode: str,
    cand_mode: str,
    base_seed: int,
    cand_seed: int,
    initial_day: int,
    updates: int,
    base_inst: tuple[bool, bool],
    cand_inst: tuple[bool, bool],
    base_trace_sha: str,
    cand_trace_sha: str,
) -> dict[str, Any]:
    return {
        "schema": "et3-audit-v1",
        "data_class": "fixture",
        "case_id": case_id,
        "comparison_kind": comparison_kind,
        "observation_version": "et3a-sim-obs-v1",
        "input_dir": input_dir_rel,
        "check_scopes": ["c01"],
        "roles": {
            "baseline": {
                "source_sha": base_sha,
                "seed": base_seed,
                "initial_day": initial_day,
                "updates": updates,
                "mode": base_mode,
                "instrumentation": {"enabled": base_inst[0], "detail": base_inst[1]},
                "artifacts": {"daily_trace": {"path": "baseline_trace.jsonl", "sha256": base_trace_sha}},
            },
            "candidate": {
                "source_sha": cand_sha,
                "seed": cand_seed,
                "initial_day": initial_day,
                "updates": updates,
                "mode": cand_mode,
                "instrumentation": {"enabled": cand_inst[0], "detail": cand_inst[1]},
                "artifacts": {"daily_trace": {"path": "candidate_trace.jsonl", "sha256": cand_trace_sha}},
            },
        },
    }


class TestU2C01FullDayComparison(unittest.TestCase):
    def test_120d_legacy_vs_disabled_and_8d_instrumentation_and_detail_off_separately(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 1) 120-update (Day 119 -> 120..239) legacy vs disabled with allowed timing diffs ONLY -> exit 0
            in_120 = tdir / "c01_120_in"
            in_120.mkdir()
            b120 = _write_jsonl_records(
                in_120 / "baseline_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_OLD, mode="legacy", updates=120, base_us=3500),
            )
            c120 = _write_jsonl_records(
                in_120 / "candidate_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="disabled", updates=120, base_us=4100),
            )
            p120 = _write_plan(
                tdir / "plan_120.json",
                _build_c01_only_plan(
                    case_id="u2_120d_ok",
                    comparison_kind="legacy_vs_disabled_120d",
                    input_dir_rel="c01_120_in",
                    base_sha=SHA_OLD,
                    cand_sha=SHA_NEW,
                    base_mode="legacy",
                    cand_mode="disabled",
                    base_seed=40401,
                    cand_seed=40401,
                    initial_day=119,
                    updates=120,
                    base_inst=(True, True),
                    cand_inst=(True, True),
                    base_trace_sha=b120,
                    cand_trace_sha=c120,
                ),
            )
            res_120 = execute_audit_command(p120, tdir / "out_120", base_root=REPO)
            self.assertEqual(res_120["exit_code"], 0, res_120)
            self.assertEqual(res_120["godot_runs"], 0)
            chk_120 = json.loads((tdir / "out_120" / "checks.json").read_text(encoding="utf-8"))
            by_id_120 = {c["check_id"]: c for c in chk_120["checks"]}
            self.assertEqual(by_id_120["c01_daily_sequence"]["status"], "OK")
            self.assertEqual(by_id_120["c01_daily_sequence"]["count"], 120)
            self.assertEqual(by_id_120["c01_daily_state"]["status"], "OK")
            self.assertEqual(by_id_120["c01_daily_rng"]["status"], "OK")

            # 2) Separate 8-update instrumentation ON vs OFF -> exit 0
            in_8i = tdir / "c01_8i_in"
            in_8i.mkdir()
            b8i = _write_jsonl_records(
                in_8i / "baseline_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="I6_mock", updates=8, inst_enabled=True, base_us=2200),
            )
            c8i = _write_jsonl_records(
                in_8i / "candidate_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="I6_mock", updates=8, inst_enabled=False, base_us=1500),
            )
            p8i = _write_plan(
                tdir / "plan_8i.json",
                _build_c01_only_plan(
                    case_id="u2_8d_inst_on_off",
                    comparison_kind="instrumentation_on_off_8d",
                    input_dir_rel="c01_8i_in",
                    base_sha=SHA_NEW,
                    cand_sha=SHA_NEW,
                    base_mode="I6_mock",
                    cand_mode="I6_mock",
                    base_seed=40401,
                    cand_seed=40401,
                    initial_day=119,
                    updates=8,
                    base_inst=(True, True),
                    cand_inst=(False, True),
                    base_trace_sha=b8i,
                    cand_trace_sha=c8i,
                ),
            )
            res_8i = execute_audit_command(p8i, tdir / "out_8i", base_root=REPO)
            self.assertEqual(res_8i["exit_code"], 0, res_8i)

            # 3) Separate 8-update detail ON vs detail OFF -> exit 0
            in_8d = tdir / "c01_8d_in"
            in_8d.mkdir()
            b8d = _write_jsonl_records(
                in_8d / "baseline_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="I6_mock", updates=8, inst_enabled=True, inst_detail=True, base_us=2200),
            )
            c8d = _write_jsonl_records(
                in_8d / "candidate_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="I6_mock", updates=8, inst_enabled=True, inst_detail=False, base_us=1300),
            )
            p8d = _write_plan(
                tdir / "plan_8d.json",
                _build_c01_only_plan(
                    case_id="u2_8d_detail_off",
                    comparison_kind="detail_off_8d",
                    input_dir_rel="c01_8d_in",
                    base_sha=SHA_NEW,
                    cand_sha=SHA_NEW,
                    base_mode="I6_mock",
                    cand_mode="I6_mock",
                    base_seed=40401,
                    cand_seed=40401,
                    initial_day=119,
                    updates=8,
                    base_inst=(True, True),
                    cand_inst=(True, False),
                    base_trace_sha=b8d,
                    cand_trace_sha=c8d,
                ),
            )
            res_8d = execute_audit_command(p8d, tdir / "out_8d", base_root=REPO)
            self.assertEqual(res_8d["exit_code"], 0, res_8d)

    def test_day150_stock_reconverge_day151_rng_reconverge_and_individual_c01_anomalies(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 1) Day 150 stock diff ONLY (reconverges Day 151) + Day 151 next_rng diff ONLY (reconverges Day 152),
            #    terminal Day 239 digest & rng match -> exit 1, first_diff=Day 150, BOTH c01_daily_state & c01_daily_rng NG!
            in_rec = tdir / "reconverge_in"
            in_rec.mkdir()
            b_sha = _write_jsonl_records(
                in_rec / "baseline_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_OLD, mode="legacy", updates=120),
            )

            def _mut_day150_stock(day: int, st: dict[str, Any]) -> None:
                if day == 150:
                    st["stocks"]["RE0001"]["PR001"] = st["stocks"]["RE0001"]["PR001"] - 1

            def _mut_day151_rng(day: int, rng_val: int) -> int:
                return 999999151 if day == 151 else rng_val

            c_sha = _write_jsonl_records(
                in_rec / "candidate_trace.jsonl",
                _make_c01_trace_records(
                    source_sha=SHA_NEW,
                    mode="disabled",
                    updates=120,
                    state_mutator=_mut_day150_stock,
                    rng_mutator=_mut_day151_rng,
                ),
            )
            p_rec = _write_plan(
                tdir / "plan_rec.json",
                _build_c01_only_plan(
                    case_id="u2_reconverge_150_151",
                    comparison_kind="legacy_vs_disabled_120d",
                    input_dir_rel="reconverge_in",
                    base_sha=SHA_OLD,
                    cand_sha=SHA_NEW,
                    base_mode="legacy",
                    cand_mode="disabled",
                    base_seed=40401,
                    cand_seed=40401,
                    initial_day=119,
                    updates=120,
                    base_inst=(True, True),
                    cand_inst=(True, True),
                    base_trace_sha=b_sha,
                    cand_trace_sha=c_sha,
                ),
            )
            res_rec = execute_audit_command(p_rec, tdir / "out_rec", base_root=REPO)
            self.assertEqual(res_rec["exit_code"], 1, res_rec)
            self.assertEqual(res_rec["failed_checks"], ["c01_daily_state", "c01_daily_rng"])
            self.assertIsNotNone(res_rec["first_diff"])
            self.assertEqual(res_rec["first_diff"]["day"], 150)
            self.assertEqual(res_rec["first_diff"]["check_id"], "c01_daily_state")
            self.assertEqual(res_rec["first_diff"]["path"], "state.stocks.RE0001.PR001")

            chk_rec = {
                c["check_id"]: c
                for c in json.loads((tdir / "out_rec" / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            self.assertEqual(chk_rec["c01_footer"]["status"], "OK")  # Terminal state & RNG DID match!
            self.assertEqual(chk_rec["c01_daily_state"]["status"], "NG")
            self.assertEqual(chk_rec["c01_daily_state"]["first_diff"]["day"], 150)
            self.assertEqual(chk_rec["c01_daily_state"]["first_diff"]["candidate_source"], {"file": "candidate_trace.jsonl", "line": 32})
            self.assertEqual(chk_rec["c01_daily_rng"]["status"], "NG")
            self.assertEqual(chk_rec["c01_daily_rng"]["first_diff"]["day"], 151)
            self.assertEqual(chk_rec["c01_daily_rng"]["first_diff"]["candidate_source"], {"file": "candidate_trace.jsonl", "line": 33})

            # 2) Individual anomaly checks: RNG-only, missing day, duplicate day, reversed order, unknown state diff
            individual_cases = [
                (
                    "rng_only_diff",
                    None,
                    lambda d, r: 888888160 if d == 160 else r,
                    None,
                    ["c01_daily_rng"],
                    160,
                ),
                (
                    "missing_day_140",
                    None,
                    None,
                    lambda rows: [r for r in rows if r["day"] != 140],
                    ["c01_daily_sequence"],
                    140,
                ),
                (
                    "duplicate_day_145",
                    None,
                    None,
                    lambda rows: rows[:26] + [rows[25]] + rows[26:],  # index 25 is day 145 (120 + 25)
                    ["c01_daily_sequence"],
                    145,
                ),
                (
                    "reversed_order_148_149",
                    None,
                    None,
                    lambda rows: rows[:28] + [rows[29], rows[28]] + rows[30:],  # 149 then 148
                    ["c01_daily_sequence"],
                    148,
                ),
                (
                    "unknown_state_field_diff",
                    lambda d, st: st.update({"untracked_new_subsystem": {"hidden_flag": 1}}) if d == 135 else None,
                    None,
                    None,
                    ["c01_daily_state"],
                    135,
                ),
            ]
            for label, s_mut, r_mut, l_mut, exp_failed, exp_day in individual_cases:
                with self.subTest(c01_anomaly=label):
                    in_c = tdir / f"in_{label}"
                    in_c.mkdir()
                    shutil.copy2(in_rec / "baseline_trace.jsonl", in_c / "baseline_trace.jsonl")
                    c_anom_sha = _write_jsonl_records(
                        in_c / "candidate_trace.jsonl",
                        _make_c01_trace_records(
                            source_sha=SHA_NEW,
                            mode="disabled",
                            updates=120,
                            state_mutator=s_mut,
                            rng_mutator=r_mut,
                            daily_list_mutator=l_mut,
                        ),
                    )
                    pf = _write_plan(
                        tdir / f"plan_{label}.json",
                        _build_c01_only_plan(
                            case_id=f"u2_{label}",
                            comparison_kind="legacy_vs_disabled_120d",
                            input_dir_rel=f"in_{label}",
                            base_sha=SHA_OLD,
                            cand_sha=SHA_NEW,
                            base_mode="legacy",
                            cand_mode="disabled",
                            base_seed=40401,
                            cand_seed=40401,
                            initial_day=119,
                            updates=120,
                            base_inst=(True, True),
                            cand_inst=(True, True),
                            base_trace_sha=b_sha,
                            cand_trace_sha=c_anom_sha,
                        ),
                    )
                    res_c = execute_audit_command(pf, tdir / f"out_{label}", base_root=REPO)
                    self.assertEqual(res_c["exit_code"], 1, f"{label}: {res_c}")
                    self.assertEqual(res_c["failed_checks"], exp_failed, f"{label}: {res_c}")
                    self.assertEqual(res_c["first_diff"]["day"], exp_day, f"{label}: {res_c}")

            # 3) Seed mismatch & terminal-only data MUST NEVER pass full-day comparison!
            # 3a) Plan-level seed mismatch -> exit 2
            p_seed_plan = _write_plan(
                tdir / "plan_seed_mismatch.json",
                _build_c01_only_plan(
                    case_id="u2_seed_plan_diff",
                    comparison_kind="legacy_vs_disabled_120d",
                    input_dir_rel="reconverge_in",
                    base_sha=SHA_OLD,
                    cand_sha=SHA_NEW,
                    base_mode="legacy",
                    cand_mode="disabled",
                    base_seed=40401,
                    cand_seed=40402,
                    initial_day=119,
                    updates=120,
                    base_inst=(True, True),
                    cand_inst=(True, True),
                    base_trace_sha=b_sha,
                    cand_trace_sha=c_sha,
                ),
            )
            res_sp = execute_audit_command(p_seed_plan, tdir / "out_seed_plan", base_root=REPO)
            self.assertEqual(res_sp["exit_code"], 2)

            # 3b) Raw header seed mismatch (plan claims 40401, raw candidate header has 40402) -> exit 1 (NG)
            in_sr = tdir / "in_seed_raw"
            in_sr.mkdir()
            shutil.copy2(in_rec / "baseline_trace.jsonl", in_sr / "baseline_trace.jsonl")
            c_sr_sha = _write_jsonl_records(
                in_sr / "candidate_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="disabled", seed=40402, updates=120),
            )
            p_sr = _write_plan(
                tdir / "plan_seed_raw.json",
                _build_c01_only_plan(
                    case_id="u2_seed_raw_diff",
                    comparison_kind="legacy_vs_disabled_120d",
                    input_dir_rel="in_seed_raw",
                    base_sha=SHA_OLD,
                    cand_sha=SHA_NEW,
                    base_mode="legacy",
                    cand_mode="disabled",
                    base_seed=40401,
                    cand_seed=40401,
                    initial_day=119,
                    updates=120,
                    base_inst=(True, True),
                    cand_inst=(True, True),
                    base_trace_sha=b_sha,
                    cand_trace_sha=c_sr_sha,
                ),
            )
            res_sr = execute_audit_command(p_sr, tdir / "out_seed_raw", base_root=REPO)
            self.assertEqual(res_sr["exit_code"], 1)
            self.assertIn("c01_comparability", res_sr["failed_checks"])

            # 3c) Terminal-only data (identical terminal digest & rng, but daily state/rng absent) -> exit 3 (未実施, != 0!)
            in_term = tdir / "in_term"
            in_term.mkdir()
            b_term_sha = _write_jsonl_records(
                in_term / "baseline_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_OLD, mode="legacy", updates=120, granularity="terminal_only"),
            )
            c_term_sha = _write_jsonl_records(
                in_term / "candidate_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_NEW, mode="disabled", updates=120, granularity="terminal_only"),
            )
            p_term = _write_plan(
                tdir / "plan_term.json",
                _build_c01_only_plan(
                    case_id="u2_terminal_only",
                    comparison_kind="legacy_vs_disabled_120d",
                    input_dir_rel="in_term",
                    base_sha=SHA_OLD,
                    cand_sha=SHA_NEW,
                    base_mode="legacy",
                    cand_mode="disabled",
                    base_seed=40401,
                    cand_seed=40401,
                    initial_day=119,
                    updates=120,
                    base_inst=(True, True),
                    cand_inst=(True, True),
                    base_trace_sha=b_term_sha,
                    cand_trace_sha=c_term_sha,
                ),
            )
            res_term = execute_audit_command(p_term, tdir / "out_term", base_root=REPO)
            self.assertEqual(res_term["exit_code"], 3, res_term)
            self.assertIn("c01_daily_state", res_term["unmet_checks"])
            self.assertIn("c01_daily_rng", res_term["unmet_checks"])


if __name__ == "__main__":
    unittest.main()
