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


if __name__ == "__main__":
    unittest.main()
