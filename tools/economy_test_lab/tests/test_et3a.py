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
from tools.economy_test_lab.audit.constants import (
    BALANCES_CSV_COLS,
    RESERVATIONS_CSV_COLS,
    SETTLEMENTS_CSV_COLS,
    TRANSACTIONS_CSV_COLS,
)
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


def _build_c02_only_plan(
    *,
    case_id: str,
    input_dir_rel: str,
    initial_day: int,
    updates: int,
    inp_dir: Path,
    slots: tuple[str, ...] = ("balances", "transactions", "reservations", "settlements"),
) -> dict[str, Any]:
    file_map = {
        "balances": "balances.csv",
        "transactions": "transactions.csv",
        "reservations": "reservations.csv",
        "settlements": "settlements.csv",
    }
    arts: dict[str, dict[str, str]] = {}
    for slot in slots:
        fname = file_map[slot]
        arts[slot] = {"path": fname, "sha256": _sha256(inp_dir / fname)}
    return {
        "schema": "et3-audit-v1",
        "data_class": "fixture",
        "case_id": case_id,
        "comparison_kind": "c02_only",
        "observation_version": "et3a-sim-obs-v1",
        "input_dir": input_dir_rel,
        "check_scopes": ["c02"],
        "roles": {
            "baseline": {
                "source_sha": SHA_NEW,
                "seed": 40401,
                "initial_day": initial_day,
                "updates": updates,
                "mode": "c02_fixture",
                "instrumentation": {"enabled": False, "detail": False},
                "artifacts": arts,
            },
        },
    }


def _make_basic_ab_c02_tables() -> tuple[list[tuple[Any, ...]], list[tuple[Any, ...]], list[tuple[Any, ...]], list[tuple[Any, ...]]]:
    """Basic artificial C02 scenario (Day 119 -> Day 120..121):
    Start: A cash=100, B cash=20, A stock(P1)=10, B stock(P1)=0.
    Day 120: A ships 3 P1 to B (SH1), B escrows 6G (ESC1), B reserves 3 P1 (RES1).
             Closing: A stock=7, in_transit=3, cash=100; B cash=14, escrow=6, stock=0, reserved=3.
    Day 121: Full arrival (DL1), escrow settles 6G to A, reservation released.
             Closing: A cash=106, escrow=0, stock=7, in_transit=0; B cash=14, escrow=0, stock=3, reserved=0.
    """
    balances = [
        # Day 120
        (120, "A", "cash", "G", 100, 100, "G"),
        (120, "A", "escrow", "G", 0, 0, "G"),
        (120, "A", "stock", "P1", 10, 7, "qty"),
        (120, "A", "in_transit", "P1", 0, 3, "qty"),
        (120, "A", "reserved", "P1", 0, 0, "qty"),
        (120, "B", "cash", "G", 20, 14, "G"),
        (120, "B", "escrow", "G", 0, 6, "G"),
        (120, "B", "stock", "P1", 0, 0, "qty"),
        (120, "B", "in_transit", "P1", 0, 0, "qty"),
        (120, "B", "reserved", "P1", 0, 3, "qty"),
        # Day 121
        (121, "A", "cash", "G", 100, 106, "G"),
        (121, "A", "escrow", "G", 0, 0, "G"),
        (121, "A", "stock", "P1", 7, 7, "qty"),
        (121, "A", "in_transit", "P1", 3, 0, "qty"),
        (121, "A", "reserved", "P1", 0, 0, "qty"),
        (121, "B", "cash", "G", 14, 14, "G"),
        (121, "B", "escrow", "G", 6, 0, "G"),
        (121, "B", "stock", "P1", 0, 3, "qty"),
        (121, "B", "in_transit", "P1", 0, 0, "qty"),
        (121, "B", "reserved", "P1", 3, 0, "qty"),
    ]
    transactions = [
        ("TX120_1", 120, "ship", "SH1", "", "P1", 3, "A", "B", "RT01", 0, "ship_3"),
        ("TX121_1", 121, "deliver", "SH1", "DL1", "P1", 3, "A", "B", "RT01", 0, "deliver_3"),
    ]
    reservations = [
        ("REV120_1", 120, "reserve", "RES1", "buyer_order", "B", "P1", 3, "SH1", ""),
        ("REV121_1", 121, "release", "RES1", "buyer_order", "B", "P1", 3, "SH1", "DL1"),
    ]
    settlements = [
        ("STL120_1", 120, "deposit", "ESC1", "SH1", "", "B", "A", 6),
        ("STL121_1", 121, "settle", "ESC1", "SH1", "DL1", "B", "A", 6),
    ]
    return balances, transactions, reservations, settlements


class TestU3C02IndependentReconciliation(unittest.TestCase):
    def test_basic_ab_and_split_relay_carryover_reservation_release_pass(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 1) Basic A/B scenario (Day 120..121)
            in_ab = tdir / "c02_ab_in"
            in_ab.mkdir()
            bal, txs, rsv, stl = _make_basic_ab_c02_tables()
            _write_csv(in_ab / "balances.csv", BALANCES_CSV_COLS, bal)
            _write_csv(in_ab / "transactions.csv", TRANSACTIONS_CSV_COLS, txs)
            _write_csv(in_ab / "reservations.csv", RESERVATIONS_CSV_COLS, rsv)
            _write_csv(in_ab / "settlements.csv", SETTLEMENTS_CSV_COLS, stl)

            p_ab = _write_plan(
                tdir / "plan_ab.json",
                _build_c02_only_plan(
                    case_id="u3_basic_ab",
                    input_dir_rel="c02_ab_in",
                    initial_day=119,
                    updates=2,
                    inp_dir=in_ab,
                ),
            )
            res_ab = execute_audit_command(p_ab, tdir / "out_ab", base_root=REPO)
            self.assertEqual(res_ab["exit_code"], 0, res_ab)
            self.assertEqual(res_ab["godot_runs"], 0)
            self.assertEqual(res_ab["new_updates"], 0)
            chk_ab = {
                c["check_id"]: c
                for c in json.loads((tdir / "out_ab" / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            for cid in (
                "c02_cash_escrow:baseline",
                "c02_stock_transit:baseline",
                "c02_reservations:baseline",
                "c02_settlement_uniqueness:baseline",
            ):
                self.assertEqual(chk_ab[cid]["status"], "OK", chk_ab[cid])

            # 2) Separate scenario: split delivery + multi-edge relay pass + seller reservation release + period-end carryover
            #    Day 120: A(cash=100, stock=10), B(cash=20, stock=0)
            #             A ships 5 P1 -> B (SH1), B deposits 10G (ESC1), B reserves 5 (RES1), A reserves 2 seller_stock (RES_S1)
            #             Closing D120: A cash=100, stock=5 (RES_S1=2 NOT added to physical!), in_transit=5, reserved=2
            #                           B cash=10, escrow=10, stock=0, in_transit=0, reserved=5
            #    Day 121: SH1 passes intermediate relay edge RT02 (relay_pass, qty=5) -> NO re-ship, NO delivery!
            #             Closing D121 unchanged from D120.
            #    Day 122: Split delivery DL1 delivers 2 of SH1 (settle 4G STL2, release 2 of RES1), A releases RES_S1 (2).
            #             Closing D122: A cash=104, stock=5, in_transit=3, reserved=0
            #                           B cash=10, escrow=6, stock=2, in_transit=0, reserved=3
            #    Day 123 (end): Split delivery DL2 delivers 1 of SH1 (settle 2G STL3, release 1 of RES1).
            #             2 units of SH1 remain in_transit at period end with 4G escrow and 2 reserved carried over!
            #             Closing D123: A cash=106, stock=5, in_transit=2, reserved=0
            #                           B cash=10, escrow=4, stock=3, in_transit=0, reserved=2
            in_adv = tdir / "c02_adv_in"
            in_adv.mkdir()
            adv_bal = [
                # Day 120
                (120, "A", "cash", "G", 100, 100, "G"),
                (120, "A", "escrow", "G", 0, 0, "G"),
                (120, "A", "stock", "P1", 10, 5, "qty"),
                (120, "A", "in_transit", "P1", 0, 5, "qty"),
                (120, "A", "reserved", "P1", 0, 2, "qty"),
                (120, "B", "cash", "G", 20, 10, "G"),
                (120, "B", "escrow", "G", 0, 10, "G"),
                (120, "B", "stock", "P1", 0, 0, "qty"),
                (120, "B", "in_transit", "P1", 0, 0, "qty"),
                (120, "B", "reserved", "P1", 0, 5, "qty"),
                # Day 121 (relay_pass only -> identical closing)
                (121, "A", "cash", "G", 100, 100, "G"),
                (121, "A", "escrow", "G", 0, 0, "G"),
                (121, "A", "stock", "P1", 5, 5, "qty"),
                (121, "A", "in_transit", "P1", 5, 5, "qty"),
                (121, "A", "reserved", "P1", 2, 2, "qty"),
                (121, "B", "cash", "G", 10, 10, "G"),
                (121, "B", "escrow", "G", 10, 10, "G"),
                (121, "B", "stock", "P1", 0, 0, "qty"),
                (121, "B", "in_transit", "P1", 0, 0, "qty"),
                (121, "B", "reserved", "P1", 5, 5, "qty"),
                # Day 122 (DL1 qty=2, settle 4G, release RES1 qty=2 + release RES_S1 qty=2)
                (122, "A", "cash", "G", 100, 104, "G"),
                (122, "A", "escrow", "G", 0, 0, "G"),
                (122, "A", "stock", "P1", 5, 5, "qty"),
                (122, "A", "in_transit", "P1", 5, 3, "qty"),
                (122, "A", "reserved", "P1", 2, 0, "qty"),
                (122, "B", "cash", "G", 10, 10, "G"),
                (122, "B", "escrow", "G", 10, 6, "G"),
                (122, "B", "stock", "P1", 0, 2, "qty"),
                (122, "B", "in_transit", "P1", 0, 0, "qty"),
                (122, "B", "reserved", "P1", 5, 3, "qty"),
                # Day 123 (DL2 qty=1, settle 2G, release RES1 qty=1; 2 remain in transit at period end)
                (123, "A", "cash", "G", 104, 106, "G"),
                (123, "A", "escrow", "G", 0, 0, "G"),
                (123, "A", "stock", "P1", 5, 5, "qty"),
                (123, "A", "in_transit", "P1", 3, 2, "qty"),
                (123, "A", "reserved", "P1", 0, 0, "qty"),
                (123, "B", "cash", "G", 10, 10, "G"),
                (123, "B", "escrow", "G", 6, 4, "G"),
                (123, "B", "stock", "P1", 2, 3, "qty"),
                (123, "B", "in_transit", "P1", 0, 0, "qty"),
                (123, "B", "reserved", "P1", 3, 2, "qty"),
            ]
            adv_txs = [
                ("TX120_1", 120, "ship", "SH1", "", "P1", 5, "A", "B", "RT01", 0, "ship_5"),
                ("TX121_1", 121, "relay_pass", "SH1", "", "P1", 5, "A", "B", "RT02", 0, "relay_hop"),
                ("TX122_1", 122, "deliver", "SH1", "DL1", "P1", 2, "A", "B", "RT02", 0, "split_1"),
                ("TX123_1", 123, "deliver", "SH1", "DL2", "P1", 1, "A", "B", "RT02", 0, "split_2_leave_2_in_transit"),
            ]
            adv_rsv = [
                ("REV120_1", 120, "reserve", "RES1", "buyer_order", "B", "P1", 5, "SH1", ""),
                ("REV120_2", 120, "reserve", "RES_S1", "seller_stock", "A", "P1", 2, "", ""),
                ("REV122_1", 122, "release", "RES1", "buyer_order", "B", "P1", 2, "SH1", "DL1"),
                ("REV122_2", 122, "release", "RES_S1", "seller_stock", "A", "P1", 2, "", ""),
                ("REV123_1", 123, "release", "RES1", "buyer_order", "B", "P1", 1, "SH1", "DL2"),
            ]
            adv_stl = [
                ("STL120_1", 120, "deposit", "ESC1", "SH1", "", "B", "A", 10),
                ("STL122_1", 122, "settle", "ESC1", "SH1", "DL1", "B", "A", 4),
                ("STL123_1", 123, "settle", "ESC1", "SH1", "DL2", "B", "A", 2),
            ]
            _write_csv(in_adv / "balances.csv", BALANCES_CSV_COLS, adv_bal)
            _write_csv(in_adv / "transactions.csv", TRANSACTIONS_CSV_COLS, adv_txs)
            _write_csv(in_adv / "reservations.csv", RESERVATIONS_CSV_COLS, adv_rsv)
            _write_csv(in_adv / "settlements.csv", SETTLEMENTS_CSV_COLS, adv_stl)

            p_adv = _write_plan(
                tdir / "plan_adv.json",
                _build_c02_only_plan(
                    case_id="u3_split_relay_carryover",
                    input_dir_rel="c02_adv_in",
                    initial_day=119,
                    updates=4,
                    inp_dir=in_adv,
                ),
            )
            res_adv = execute_audit_command(p_adv, tdir / "out_adv", base_root=REPO)
            self.assertEqual(res_adv["exit_code"], 0, res_adv)
            chk_adv = {
                c["check_id"]: c
                for c in json.loads((tdir / "out_adv" / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            for cid in (
                "c02_cash_escrow:baseline",
                "c02_stock_transit:baseline",
                "c02_reservations:baseline",
                "c02_settlement_uniqueness:baseline",
            ):
                self.assertEqual(chk_adv[cid]["status"], "OK", chk_adv[cid])

    def test_six_mutations_with_recomputed_hashes_detected_against_prefixed_expectations(self) -> None:
        # Pre-fixed expectation table: (case_name, expected_exit, expected_check_id, expected_day, expected_target_kv)
        prefixed_expectations = [
            ("missing_detail", 1, "c02_stock_transit:baseline", 121, ("owner", "A")),
            ("duplicate_settlement", 1, "c02_settlement_uniqueness:baseline", 121, ("delivery_id", "DL1")),
            ("cross_owner_cash_offset", 1, "c02_cash_escrow:baseline", 121, ("owner", "A")),
            ("cross_owner_stock_offset", 1, "c02_stock_transit:baseline", 121, ("owner", "A")),
            ("in_transit_disappearance", 1, "c02_stock_transit:baseline", 120, ("owner", "A")),
            ("lingering_reservation", 1, "c02_reservations:baseline", 121, ("reservation_id", "RES1")),
            ("missing_required_dataset", 3, "c02_settlement_uniqueness:baseline", None, None),
        ]

        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            for case_name, exp_exit, exp_check_id, exp_day, exp_target in prefixed_expectations:
                with self.subTest(mutation=case_name):
                    in_m = tdir / f"in_{case_name}"
                    in_m.mkdir()
                    bal, txs, rsv, stl = _make_basic_ab_c02_tables()
                    slots: tuple[str, ...] = ("balances", "transactions", "reservations", "settlements")

                    if case_name == "missing_detail":
                        # Drop Day 121 deliver transaction while leaving reported balances unchanged
                        txs = [t for t in txs if t[0] != "TX121_1"]
                    elif case_name == "duplicate_settlement":
                        # Add a second settlement_id paying the same delivery_id='DL1' (even updating cash to 112G)
                        stl.append(("STL121_DUP", 121, "settle", "ESC1", "SH1", "DL1", "B", "A", 6))
                    elif case_name == "cross_owner_cash_offset":
                        # Shift +5G to A (106->111) and -5G from B (14->9) on Day 121 -> total cash is STILL 120G!
                        bal = [
                            (d, o, k, a, op, 111 if (d == 121 and o == "A" and k == "cash") else (9 if (d == 121 and o == "B" and k == "cash") else cl), u)
                            for (d, o, k, a, op, cl, u) in bal
                        ]
                    elif case_name == "cross_owner_stock_offset":
                        # Shift +1 stock to A (7->8) and -1 stock from B (3->2) on Day 121 -> total stock is STILL 10!
                        bal = [
                            (d, o, k, a, op, 8 if (d == 121 and o == "A" and k == "stock") else (2 if (d == 121 and o == "B" and k == "stock") else cl), u)
                            for (d, o, k, a, op, cl, u) in bal
                        ]
                    elif case_name == "in_transit_disappearance":
                        # Mid-transit Day 120: A in_transit drops from 3 to 0
                        bal = [
                            (d, o, k, a, op, 0 if (d == 120 and o == "A" and k == "in_transit") else cl, u)
                            for (d, o, k, a, op, cl, u) in bal
                        ]
                    elif case_name == "lingering_reservation":
                        # Drop Day 121 release event AND keep B reserved=3 on Day 121 even after SH1 full delivery
                        rsv = [r for r in rsv if r[0] != "REV121_1"]
                        bal = [
                            (d, o, k, a, op, 3 if (d == 121 and o == "B" and k == "reserved") else cl, u)
                            for (d, o, k, a, op, cl, u) in bal
                        ]
                    elif case_name == "missing_required_dataset":
                        # Omit settlements dataset from plan entirely
                        slots = ("balances", "transactions", "reservations")

                    _write_csv(in_m / "balances.csv", BALANCES_CSV_COLS, bal)
                    _write_csv(in_m / "transactions.csv", TRANSACTIONS_CSV_COLS, txs)
                    _write_csv(in_m / "reservations.csv", RESERVATIONS_CSV_COLS, rsv)
                    if "settlements" in slots:
                        _write_csv(in_m / "settlements.csv", SETTLEMENTS_CSV_COLS, stl)

                    # Recompute plan SHA-256 AFTER mutation so file hash check passes and audit body detects it!
                    pf = _write_plan(
                        tdir / f"plan_{case_name}.json",
                        _build_c02_only_plan(
                            case_id=f"u3_{case_name}",
                            input_dir_rel=f"in_{case_name}",
                            initial_day=119,
                            updates=2,
                            inp_dir=in_m,
                            slots=slots,
                        ),
                    )
                    out_m = tdir / f"out_{case_name}"
                    res = execute_audit_command(pf, out_m, base_root=REPO)
                    self.assertEqual(res["exit_code"], exp_exit, f"{case_name}: {res}")

                    checks_doc = json.loads((out_m / "checks.json").read_text(encoding="utf-8"))
                    by_id = {c["check_id"]: c for c in checks_doc["checks"]}

                    # Confirm raw_artifact hashes ALL passed (mutation was NOT caught merely by hash mismatch!)
                    for cid, chk in by_id.items():
                        if cid.startswith("raw_artifact:"):
                            self.assertEqual(chk["status"], "OK", f"{case_name} raw_artifact {cid} failed")

                    target_chk = by_id[exp_check_id]
                    if exp_exit == 1:
                        self.assertEqual(target_chk["status"], "NG", target_chk)
                        fd = target_chk["first_diff"]
                        self.assertIsNotNone(fd)
                        self.assertEqual(fd["day"], exp_day, fd)
                        if exp_target is not None:
                            tk, tv = exp_target
                            self.assertEqual(fd.get(tk), tv, fd)
                        self.assertIn("source", fd)
                    else:
                        self.assertEqual(target_chk["status"], "未実施", target_chk)
                        self.assertEqual(by_id["c02_cash_escrow:baseline"]["status"], "未実施")


class TestU4DeterminismAndAuditHygiene(unittest.TestCase):
    def test_reanalysis_to_separate_out_dirs_matches_verdict_and_first_diff(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 1) OK case re-analyzed into two separate output directories
            p_ok, inp_ok, _ = _copy_minimal_bundle(tdir / "det_ok")
            inp_ok_snap = _snapshot_tree_strict(inp_ok)
            out_ok_1 = tdir / "out_ok_1"
            out_ok_2 = tdir / "out_ok_2"
            r1 = execute_audit_command(p_ok, out_ok_1, base_root=REPO)
            r2 = execute_audit_command(p_ok, out_ok_2, base_root=REPO)
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(r2["exit_code"], 0)
            c1 = json.loads((out_ok_1 / "checks.json").read_text(encoding="utf-8"))
            c2 = json.loads((out_ok_2 / "checks.json").read_text(encoding="utf-8"))
            self.assertEqual(c1, c2)
            self.assertEqual(_snapshot_tree_strict(inp_ok), inp_ok_snap)
            self.assertLessEqual(len((out_ok_1 / "summary.txt").read_text(encoding="utf-8").splitlines()), 80)

            # 2) NG case (Day 150 stock + Day 151 RNG reconvergence) re-analyzed into two separate output directories
            in_ng = tdir / "det_ng_in"
            in_ng.mkdir()
            b_sha = _write_jsonl_records(
                in_ng / "baseline_trace.jsonl",
                _make_c01_trace_records(source_sha=SHA_OLD, mode="legacy", updates=120),
            )
            c_sha = _write_jsonl_records(
                in_ng / "candidate_trace.jsonl",
                _make_c01_trace_records(
                    source_sha=SHA_NEW,
                    mode="disabled",
                    updates=120,
                    state_mutator=lambda d, st: st["stocks"]["RE0001"].update({"PR001": 0}) if d == 150 else None,
                    rng_mutator=lambda d, r: 777777151 if d == 151 else r,
                ),
            )
            p_ng = _write_plan(
                tdir / "plan_det_ng.json",
                _build_c01_only_plan(
                    case_id="u4_det_ng",
                    comparison_kind="legacy_vs_disabled_120d",
                    input_dir_rel="det_ng_in",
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
            in_ng_snap = _snapshot_tree_strict(in_ng)
            out_ng_1 = tdir / "out_ng_1"
            out_ng_2 = tdir / "out_ng_2"
            rn1 = execute_audit_command(p_ng, out_ng_1, base_root=REPO)
            rn2 = execute_audit_command(p_ng, out_ng_2, base_root=REPO)
            self.assertEqual(rn1["exit_code"], 1)
            self.assertEqual(rn2["exit_code"], 1)
            self.assertEqual(rn1["first_diff"], rn2["first_diff"])
            self.assertEqual(rn1["failed_checks"], rn2["failed_checks"])
            cn1 = json.loads((out_ng_1 / "checks.json").read_text(encoding="utf-8"))
            cn2 = json.loads((out_ng_2 / "checks.json").read_text(encoding="utf-8"))
            self.assertEqual(cn1, cn2)
            self.assertEqual(_snapshot_tree_strict(in_ng), in_ng_snap)
            self.assertLessEqual(len((out_ng_1 / "summary.txt").read_text(encoding="utf-8").splitlines()), 80)


class TestET3aR1Fixes(unittest.TestCase):
    def test_r1_1_buyer_order_and_seller_stock_owner_mismatch_via_public_cli(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 1a) Exact R1-1 reviewer repro on minimal bundle copy:
            #     Keep SH1 seller=A, buyer=B, but swap candidate buyer_order reserve/release owner B->A
            #     AND swap candidate balances reserved rows between A and B so ledger matches reported balances.
            plan_path, inp_dir, plan_doc = _copy_minimal_bundle(tdir / "r1_1_buyer_owner")
            res_csv = inp_dir / "candidate_reservations.csv"
            with res_csv.open("r", encoding="utf-8", newline="") as f:
                r_rows = list(csv.reader(f))
            for row in r_rows[1:]:
                if row[3] == "RES1":
                    row[5] = "A"  # owner B -> A while kind remains buyer_order on SH1 (seller=A, buyer=B)
            with res_csv.open("w", encoding="utf-8", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerows(r_rows)

            bal_csv = inp_dir / "candidate_balances.csv"
            with bal_csv.open("r", encoding="utf-8", newline="") as f:
                b_rows = list(csv.reader(f))
            for row in b_rows[1:]:
                if row[2] == "reserved":
                    row[1] = "B" if row[1] == "A" else "A"
            with bal_csv.open("w", encoding="utf-8", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerows(b_rows)

            _rehash_plan_artifacts(plan_doc, inp_dir)
            _write_plan(plan_path, plan_doc)
            inp_snap = _snapshot_tree_strict(inp_dir)
            out_dir = tdir / "out_r1_1"

            cp = _run_cli(["audit", "--plan", str(plan_path), "--out", str(out_dir), "--json"])
            self.assertEqual(cp.returncode, 1, cp.stdout + "\n" + cp.stderr)
            parsed = json.loads(cp.stdout)
            self.assertEqual(parsed["exit_code"], 1)
            self.assertEqual(parsed["godot_runs"], 0)
            self.assertEqual(parsed["new_updates"], 0)
            self.assertEqual(_snapshot_tree_strict(inp_dir), inp_snap)

            by_id = {
                c["check_id"]: c
                for c in json.loads((out_dir / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            for cid, chk in by_id.items():
                if cid.startswith("raw_artifact:"):
                    self.assertEqual(chk["status"], "OK", cid)
            self.assertEqual(by_id["c02_reservations:baseline"]["status"], "OK")
            cand_chk = by_id["c02_reservations:candidate"]
            self.assertEqual(cand_chk["status"], "NG", cand_chk)
            fd = cand_chk["first_diff"]
            self.assertEqual(fd["day"], 120)
            self.assertEqual(fd["reservation_id"], "RES1")
            self.assertEqual(fd["shipment_id"], "SH1")
            self.assertEqual(fd["kind"], "buyer_order")
            self.assertEqual(fd["owner"], "A")
            self.assertEqual(fd["expected_owner"], "B")
            self.assertEqual(fd["reason"], "reserve_shipment_owner_mismatch")
            self.assertEqual(fd["source"], {"file": "candidate_reservations.csv", "line": 2})

            # 1b) Symmetric seller_stock linked to SH1 but owned by buyer B instead of seller A -> exit 1 via public CLI
            in_ss = tdir / "r1_1_seller_stock"
            in_ss.mkdir()
            bal, txs, _rsv, stl = _make_basic_ab_c02_tables()
            rsv_bad_seller = [
                ("REV120_1", 120, "reserve", "RES1", "seller_stock", "B", "P1", 3, "SH1", ""),
                ("REV121_1", 121, "release", "RES1", "seller_stock", "B", "P1", 3, "SH1", "DL1"),
            ]
            _write_csv(in_ss / "balances.csv", BALANCES_CSV_COLS, bal)
            _write_csv(in_ss / "transactions.csv", TRANSACTIONS_CSV_COLS, txs)
            _write_csv(in_ss / "reservations.csv", RESERVATIONS_CSV_COLS, rsv_bad_seller)
            _write_csv(in_ss / "settlements.csv", SETTLEMENTS_CSV_COLS, stl)
            p_ss = _write_plan(
                tdir / "plan_r1_1_ss.json",
                _build_c02_only_plan(
                    case_id="r1_1_seller_stock_mismatch",
                    input_dir_rel="r1_1_seller_stock",
                    initial_day=119,
                    updates=2,
                    inp_dir=in_ss,
                ),
            )
            out_ss = tdir / "out_r1_1_ss"
            cp_ss = _run_cli(["audit", "--plan", str(p_ss), "--out", str(out_ss), "--json"])
            self.assertEqual(cp_ss.returncode, 1, cp_ss.stdout + "\n" + cp_ss.stderr)
            by_id_ss = {
                c["check_id"]: c
                for c in json.loads((out_ss / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            fd_ss = by_id_ss["c02_reservations:baseline"]["first_diff"]
            self.assertEqual(fd_ss["day"], 120)
            self.assertEqual(fd_ss["reservation_id"], "RES1")
            self.assertEqual(fd_ss["reason"], "reserve_shipment_owner_mismatch")
            self.assertEqual(fd_ss["owner"], "B")
            self.assertEqual(fd_ss["expected_owner"], "A")
            self.assertEqual(fd_ss["source"], {"file": "reservations.csv", "line": 2})

    def test_r1_2_release_shipment_id_unknown_different_and_empty_via_public_cli(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)

            # 2a) Exact R1-2 reviewer repro on minimal bundle copy:
            #     Mutate ONLY candidate_reservations.csv Day 121 release shipment_id SH1 -> SH999 (RES1, DL1 unchanged).
            plan_path, inp_dir, plan_doc = _copy_minimal_bundle(tdir / "r1_2_sh999")
            res_csv = inp_dir / "candidate_reservations.csv"
            with res_csv.open("r", encoding="utf-8", newline="") as f:
                r_rows = list(csv.reader(f))
            for row in r_rows[1:]:
                if row[1] == "121" and row[2] == "release":
                    row[8] = "SH999"
            with res_csv.open("w", encoding="utf-8", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerows(r_rows)

            _rehash_plan_artifacts(plan_doc, inp_dir)
            _write_plan(plan_path, plan_doc)
            inp_snap = _snapshot_tree_strict(inp_dir)
            out_dir = tdir / "out_r1_2_sh999"

            cp = _run_cli(["audit", "--plan", str(plan_path), "--out", str(out_dir), "--json"])
            self.assertEqual(cp.returncode, 1, cp.stdout + "\n" + cp.stderr)
            parsed = json.loads(cp.stdout)
            self.assertEqual(parsed["exit_code"], 1)
            self.assertEqual(parsed["godot_runs"], 0)
            self.assertEqual(parsed["new_updates"], 0)
            self.assertEqual(_snapshot_tree_strict(inp_dir), inp_snap)

            by_id = {
                c["check_id"]: c
                for c in json.loads((out_dir / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            for cid, chk in by_id.items():
                if cid.startswith("raw_artifact:"):
                    self.assertEqual(chk["status"], "OK", cid)
            self.assertEqual(by_id["c02_reservations:baseline"]["status"], "OK")
            cand_chk = by_id["c02_reservations:candidate"]
            self.assertEqual(cand_chk["status"], "NG", cand_chk)
            fd = cand_chk["first_diff"]
            self.assertEqual(fd["day"], 121)
            self.assertEqual(fd["reservation_id"], "RES1")
            self.assertEqual(fd["shipment_id"], "SH999")
            self.assertEqual(fd["expected_shipment_id"], "SH1")
            self.assertEqual(fd["reason"], "release_unknown_or_mismatched_shipment")
            self.assertEqual(fd["source"], {"file": "candidate_reservations.csv", "line": 3})

            # 2b) Existing DIFFERENT shipment_id (SH2 instead of SH1) on release -> exit 1 via public CLI
            in_diff = tdir / "r1_2_diff_sh"
            in_diff.mkdir()
            bal2 = [
                # Day 120: A ships SH1(3) + SH2(1) -> stock 10->6, in_transit 4; B cash 20->12, escrow 8, reserved 4
                (120, "A", "cash", "G", 100, 100, "G"),
                (120, "A", "escrow", "G", 0, 0, "G"),
                (120, "A", "stock", "P1", 10, 6, "qty"),
                (120, "A", "in_transit", "P1", 0, 4, "qty"),
                (120, "A", "reserved", "P1", 0, 0, "qty"),
                (120, "B", "cash", "G", 20, 12, "G"),
                (120, "B", "escrow", "G", 0, 8, "G"),
                (120, "B", "stock", "P1", 0, 0, "qty"),
                (120, "B", "in_transit", "P1", 0, 0, "qty"),
                (120, "B", "reserved", "P1", 0, 4, "qty"),
                # Day 121: SH1 arrives (DL1, qty=3, settle 6G); SH2 remains in transit (1)
                (121, "A", "cash", "G", 100, 106, "G"),
                (121, "A", "escrow", "G", 0, 0, "G"),
                (121, "A", "stock", "P1", 6, 6, "qty"),
                (121, "A", "in_transit", "P1", 4, 1, "qty"),
                (121, "A", "reserved", "P1", 0, 0, "qty"),
                (121, "B", "cash", "G", 12, 12, "G"),
                (121, "B", "escrow", "G", 8, 2, "G"),
                (121, "B", "stock", "P1", 0, 3, "qty"),
                (121, "B", "in_transit", "P1", 0, 0, "qty"),
                (121, "B", "reserved", "P1", 4, 1, "qty"),
            ]
            txs2 = [
                ("TX120_1", 120, "ship", "SH1", "", "P1", 3, "A", "B", "RT01", 0, "ship_sh1"),
                ("TX120_2", 120, "ship", "SH2", "", "P1", 1, "A", "B", "RT01", 0, "ship_sh2"),
                ("TX121_1", 121, "deliver", "SH1", "DL1", "P1", 3, "A", "B", "RT01", 0, "deliver_sh1"),
            ]
            rsv2 = [
                ("REV120_1", 120, "reserve", "RES1", "buyer_order", "B", "P1", 3, "SH1", ""),
                ("REV120_2", 120, "reserve", "RES2", "buyer_order", "B", "P1", 1, "SH2", ""),
                # Wrong existing shipment_id SH2 on release of RES1 (origin SH1, delivery DL1)!
                ("REV121_1", 121, "release", "RES1", "buyer_order", "B", "P1", 3, "SH2", "DL1"),
            ]
            stl2 = [
                ("STL120_1", 120, "deposit", "ESC1", "SH1", "", "B", "A", 6),
                ("STL120_2", 120, "deposit", "ESC2", "SH2", "", "B", "A", 2),
                ("STL121_1", 121, "settle", "ESC1", "SH1", "DL1", "B", "A", 6),
            ]
            _write_csv(in_diff / "balances.csv", BALANCES_CSV_COLS, bal2)
            _write_csv(in_diff / "transactions.csv", TRANSACTIONS_CSV_COLS, txs2)
            _write_csv(in_diff / "reservations.csv", RESERVATIONS_CSV_COLS, rsv2)
            _write_csv(in_diff / "settlements.csv", SETTLEMENTS_CSV_COLS, stl2)
            p_diff = _write_plan(
                tdir / "plan_r1_2_diff.json",
                _build_c02_only_plan(
                    case_id="r1_2_diff_existing_shipment",
                    input_dir_rel="r1_2_diff_sh",
                    initial_day=119,
                    updates=2,
                    inp_dir=in_diff,
                ),
            )
            out_diff = tdir / "out_r1_2_diff"
            cp_diff = _run_cli(["audit", "--plan", str(p_diff), "--out", str(out_diff), "--json"])
            self.assertEqual(cp_diff.returncode, 1, cp_diff.stdout + "\n" + cp_diff.stderr)
            by_id_diff = {
                c["check_id"]: c
                for c in json.loads((out_diff / "checks.json").read_text(encoding="utf-8"))["checks"]
            }
            fd_diff = by_id_diff["c02_reservations:baseline"]["first_diff"]
            self.assertEqual(fd_diff["day"], 121)
            self.assertEqual(fd_diff["reservation_id"], "RES1")
            self.assertEqual(fd_diff["shipment_id"], "SH2")
            self.assertEqual(fd_diff["expected_shipment_id"], "SH1")
            self.assertEqual(fd_diff["reason"], "release_shipment_mismatch")
            self.assertEqual(fd_diff["source"], {"file": "reservations.csv", "line": 4})

            # 2c) Optional shipment_id left empty on release MUST preserve existing valid behavior (exit 0 via public CLI)
            plan_opt, inp_opt, doc_opt = _copy_minimal_bundle(tdir / "r1_2_opt_empty")
            res_opt = inp_opt / "candidate_reservations.csv"
            with res_opt.open("r", encoding="utf-8", newline="") as f:
                o_rows = list(csv.reader(f))
            for row in o_rows[1:]:
                if row[1] == "121" and row[2] == "release":
                    row[8] = ""
            with res_opt.open("w", encoding="utf-8", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerows(o_rows)
            _rehash_plan_artifacts(doc_opt, inp_opt)
            _write_plan(plan_opt, doc_opt)
            out_opt = tdir / "out_r1_2_opt"
            cp_opt = _run_cli(["audit", "--plan", str(plan_opt), "--out", str(out_opt), "--json"])
            self.assertEqual(cp_opt.returncode, 0, cp_opt.stdout + "\n" + cp_opt.stderr)
            self.assertEqual(json.loads(cp_opt.stdout)["exit_code"], 0)


if __name__ == "__main__":
    unittest.main()
