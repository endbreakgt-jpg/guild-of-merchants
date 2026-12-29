"""Comprehensive unittest suite covering ET-1 A01-A08 using real #104 CSVs and temp copies."""

from __future__ import annotations

import csv
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from tools.economy_test_lab import checks, compare, csv_io, engine, metrics, output, plan, repo_root
from tools.economy_test_lab.constants import (
    COMPARISON_REQUIRED_COLS,
    DAILY_REQUIRED_COLS,
    ECONOMY_REQUIRED_COLS,
    FILE_PREFIX,
    KNOWN_BLOB_SHA1,
)

REPO = repo_root()
EXAMPLE_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "infra_queue.json"
REAL_INPUT_DIR = REPO / "others" / "tests"


def _load_example_dict() -> dict:
    return json.loads(EXAMPLE_PLAN.read_text(encoding="utf-8"))


def _write_json(path: Path, obj: object) -> Path:
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2), encoding="utf-8")
    return path


def _copy_104_inputs(dest: Path, modes: tuple[str, ...] = ("I2", "I3", "I4", "I5")) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    names = ["economy.csv", "comparison.csv"] + [f"{m}_daily.csv" for m in modes]
    for name in names:
        shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}{name}", dest / f"{FILE_PREFIX}{name}")


def _run_cli(args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-B", "-m", "tools.economy_test_lab", *args],
        cwd=str(REPO),
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )


def _read_csv_dicts(path: Path) -> list[dict[str, str]]:
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def _write_csv_rows(path: Path, fieldnames: list[str], rows: list[dict[str, str]], lineterminator: str = "\n") -> None:
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames, lineterminator=lineterminator)
        w.writeheader()
        w.writerows(rows)


def _mutate_csv(path: Path, mutator) -> None:
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        fields = list(reader.fieldnames or [])
        rows = list(reader)
    fields, rows = mutator(fields, rows)
    _write_csv_rows(path, fields, rows)


class TestA01Plan(unittest.TestCase):
    def test_example_plan_valid(self) -> None:
        p = plan.load_and_validate_plan(EXAMPLE_PLAN, base_root=REPO)
        self.assertEqual(p.baseline, "I2")
        self.assertEqual(p.candidates, ("I3", "I4", "I5"))
        self.assertEqual(p.windows, ((120, 179),))
        self.assertEqual(p.max_runs, 0)
        self.assertEqual(p.max_updates, 0)
        self.assertEqual(p.seed, 40401)
        self.assertEqual(p.initial_day, 119)
        self.assertEqual(p.updates, 60)

    def test_i4_baseline_i2_only_does_not_require_i3_i5(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            inp = tdir / "inputs"
            out = tdir / "out"
            _copy_104_inputs(inp, modes=("I2", "I4"))
            cfg = _load_example_dict()
            cfg["input_dir"] = str(inp)
            cfg["baseline"] = "I4"
            cfg["candidates"] = ["I2"]
            pfile = _write_json(tdir / "plan.json", cfg)
            res = engine.execute_command("export", pfile, out, base_root=REPO)
            self.assertEqual(res["exit_code"], 0, res)
            self.assertEqual(res["godot_runs"], 0)
            self.assertEqual(res["new_updates"], 0)
            run_dir = Path(res["run_dir"])
            comp = _read_csv_dicts(run_dir / "comparison.csv")
            self.assertTrue(comp)
            self.assertTrue(all(r["baseline"] == "I4" and r["candidate"] == "I2" for r in comp))

    def test_reject_invalid_plans_exit_2(self) -> None:
        base = _load_example_dict()
        cases: list[tuple[str, dict]] = []

        for label, mutate in [
            ("unknown_key", lambda d: d.update({"unknown": 1})),
            ("bool_updates", lambda d: d.update({"updates": True})),
            ("bool_seed", lambda d: d.update({"seed": False})),
            ("bool_example_limit", lambda d: d.update({"example_limit": True})),
            ("reversed_window", lambda d: d.update({"windows": [[150, 140]]})),
            ("out_of_range_window", lambda d: d.update({"windows": [[119, 179]]})),
            ("overlapping_windows", lambda d: d.update({"windows": [[120, 140], [140, 159]]})),
            ("duplicate_windows", lambda d: d.update({"windows": [[120, 139], [120, 139]]})),
            ("empty_candidates", lambda d: d.update({"candidates": []})),
            ("baseline_in_candidates", lambda d: d.update({"candidates": ["I2", "I3"]})),
            ("dup_candidates", lambda d: d.update({"candidates": ["I3", "I3"]})),
            ("unknown_mode", lambda d: d.update({"candidates": ["I9"]})),
            ("unknown_metric", lambda d: d.update({"metrics": ["bad_metric"]})),
            ("wrong_seed", lambda d: d.update({"seed": 99999})),
            ("max_runs_1", lambda d: d.update({"max_runs": 1})),
            ("max_updates_1", lambda d: d.update({"max_updates": 1})),
            ("unknown_version", lambda d: d.update({"version": 2})),
            ("missing_required_check", lambda d: d.update({"checks": ["daily"]})),
            ("example_limit_over", lambda d: d.update({"example_limit": 101})),
            ("unsupported_factor_key", lambda d: d.update({"capacity_factor": 1.0})),
            ("wrong_source_sha", lambda d: d.update({"source_sha": "0" * 40})),
            ("empty_windows", lambda d: d.update({"windows": []})),
        ]:
            d = json.loads(json.dumps(base))
            mutate(d)
            cases.append((label, d))

        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            for label, d in cases:
                with self.subTest(label=label):
                    pf = _write_json(tdir / f"{label}.json", d)
                    res = engine.execute_command("plan", pf, tdir / f"out_{label}", base_root=REPO)
                    self.assertEqual(res["exit_code"], 2, f"{label}: {res}")

            # Duplicate JSON key
            dup_file = tdir / "dup_key.json"
            dup_text = EXAMPLE_PLAN.read_text(encoding="utf-8").replace(
                '"version": 1,', '"version": 1, "version": 1,', 1
            )
            dup_file.write_text(dup_text, encoding="utf-8")
            res_dup = engine.execute_command("plan", dup_file, tdir / "out_dup", base_root=REPO)
            self.assertEqual(res_dup["exit_code"], 2)

            # run and resume commands explicitly rejected with 2
            for cmd in ("run", "resume"):
                res_cmd = engine.execute_command(cmd, EXAMPLE_PLAN, tdir / f"out_{cmd}", base_root=REPO)
                self.assertEqual(res_cmd["exit_code"], 2)

    def test_no_args_help_and_json_stdout(self) -> None:
        cp_help = _run_cli([])
        self.assertEqual(cp_help.returncode, 0)
        self.assertIn("Economy Test Lab", cp_help.stdout)

        with tempfile.TemporaryDirectory() as td:
            for cmd in ("plan", "analyze", "compare", "export"):
                out = Path(td) / f"cli_{cmd}"
                cp = _run_cli([cmd, "--plan", str(EXAMPLE_PLAN), "--out", str(out), "--json"])
                self.assertEqual(cp.returncode, 0, cp.stderr)
                parsed = json.loads(cp.stdout)
                self.assertEqual(parsed["exit_code"], 0)
                self.assertEqual(parsed["command"], cmd)
                self.assertEqual(parsed["godot_runs"], 0)
                self.assertEqual(parsed["new_updates"], 0)

    def test_forbidden_imports_absent(self) -> None:
        # Ensure ET-1 never imports subprocess/urllib/http/socket inside runtime modules
        pkg = REPO / "tools" / "economy_test_lab"
        for py in pkg.glob("*.py"):
            txt = py.read_text(encoding="utf-8")
            for bad in ("import subprocess", "import urllib", "import http", "import socket", "godot"):
                if bad == "godot":
                    # Only descriptive strings mention godot
                    continue
                self.assertNotIn(bad, txt, f"{py.name} contains {bad}")


class TestA02DailyReconciliation(unittest.TestCase):
    def test_real_104_daily_and_20d_windows(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "out"
            res = engine.execute_command("export", EXAMPLE_PLAN, out, base_root=REPO)
            self.assertEqual(res["exit_code"], 0, res)
            run_dir = Path(res["run_dir"])
            chk_doc = json.loads((run_dir / "checks.json").read_text(encoding="utf-8"))
            by_id = {c["check_id"]: c for c in chk_doc["checks"]}
            for m in ("I2", "I3", "I4", "I5"):
                self.assertEqual(by_id[f"reconcile_sent_arrived:{m}"]["status"], "OK")
                self.assertEqual(by_id[f"daily_balance:{m}"]["status"], "OK")
                self.assertEqual(by_id[f"window_balance_20d:{m}"]["status"], "OK")
                self.assertEqual(by_id[f"daily_continuity:{m}"]["status"], "OK")

    def test_injected_daily_anomalies_detected_directly(self) -> None:
        def load_real(role: str, req: tuple[str, ...]) -> csv_io.LoadedCsv:
            return csv_io.load_csv_file(role, REAL_INPUT_DIR / f"{FILE_PREFIX}{role}", req, None)

        eco_base, _ = checks.parse_and_check_economy(load_real("economy.csv", ECONOMY_REQUIRED_COLS), ("I2",))

        # 1. Missing day
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "I2_daily.csv"
            shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv", p)
            _mutate_csv(p, lambda f, rs: (f, [r for r in rs if r["day"] != "135"]))
            d_rows, d_chks = checks.parse_and_check_daily("I2", csv_io.load_csv_file("I2_daily.csv", p, DAILY_REQUIRED_COLS))
            cont = [c for c in d_chks if c["check_id"] == "daily_continuity:I2"][0]
            self.assertEqual(cont["status"], "NG")
            self.assertEqual(cont["first_diff"]["day"], 135)
            self.assertEqual(cont["first_diff"]["mode"], "I2")

            # 2. Swapped order
            shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv", p)
            def swap(f, rs):
                rs[5], rs[6] = rs[6], rs[5]
                return f, rs
            _mutate_csv(p, swap)
            _, d_chks = checks.parse_and_check_daily("I2", csv_io.load_csv_file("I2_daily.csv", p, DAILY_REQUIRED_COLS))
            order = [c for c in d_chks if c["check_id"] == "daily_order:I2"][0]
            self.assertEqual(order["status"], "NG")
            self.assertEqual(order["first_diff"]["reason"], "out_of_order_day")

            # 3. Duplicate day
            shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv", p)
            _mutate_csv(p, lambda f, rs: (f, rs + [dict(rs[10])]))
            _, d_chks = checks.parse_and_check_daily("I2", csv_io.load_csv_file("I2_daily.csv", p, DAILY_REQUIRED_COLS))
            vals = [c for c in d_chks if c["check_id"] == "daily_values:I2"][0]
            self.assertEqual(vals["status"], "NG")
            self.assertEqual(vals["first_diff"]["reason"], "duplicate_key")

            # 4. Mode mismatch
            shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv", p)
            def bad_mode(f, rs):
                rs[3]["mode"] = "I3"
                return f, rs
            _mutate_csv(p, bad_mode)
            _, d_chks = checks.parse_and_check_daily("I2", csv_io.load_csv_file("I2_daily.csv", p, DAILY_REQUIRED_COLS))
            vals = [c for c in d_chks if c["check_id"] == "daily_values:I2"][0]
            self.assertEqual(vals["status"], "NG")
            self.assertEqual(vals["first_diff"]["column"], "mode")

            # 5. Single-table arrival tamper
            shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv", p)
            def bad_arr(f, rs):
                rs[15]["arrived"] = str(int(rs[15]["arrived"]) + 1)
                return f, rs
            _mutate_csv(p, bad_arr)
            d_rows, _ = checks.parse_and_check_daily("I2", csv_io.load_csv_file("I2_daily.csv", p, DAILY_REQUIRED_COLS))
            rec_chks = checks.check_daily_balance_and_reconcile("I2", eco_base["I2"], d_rows)
            rec = [c for c in rec_chks if c["check_id"] == "reconcile_sent_arrived:I2"][0]
            self.assertEqual(rec["status"], "NG")
            self.assertEqual(rec["first_diff"]["column"], "arrived")
            self.assertEqual(rec["first_diff"]["day"], 135)

            # 6. Pending balance tamper
            shutil.copy2(REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv", p)
            def bad_pend(f, rs):
                rs[20]["pending"] = str(int(rs[20]["pending"]) + 2)
                return f, rs
            _mutate_csv(p, bad_pend)
            d_rows, _ = checks.parse_and_check_daily("I2", csv_io.load_csv_file("I2_daily.csv", p, DAILY_REQUIRED_COLS))
            bal_chks = checks.check_daily_balance_and_reconcile("I2", eco_base["I2"], d_rows)
            bal = [c for c in bal_chks if c["check_id"] == "daily_balance:I2"][0]
            self.assertEqual(bal["status"], "NG")
            self.assertEqual(bal["first_diff"]["column"], "pending")
            self.assertEqual(bal["first_diff"]["day"], 140)


class TestA03Metrics(unittest.TestCase):
    def test_real_104_expected_metrics(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            res = engine.execute_command("export", EXAMPLE_PLAN, Path(td) / "out", base_root=REPO)
            self.assertEqual(res["exit_code"], 0, res)
            rows = _read_csv_dicts(Path(res["run_dir"]) / "metrics.csv")
            idx = {(r["mode"], r["metric"]): r["value"] for r in rows}

            expected = {
                "I2": ("135", "92", "43", 56.61, 3435973.0, 4144386.0, 434902.0),
                "I3": ("277", "204", "73", 59.34, 4501229.5, 6932278.0, 942704.0),
                "I4": ("139", "95", "44", 56.30, 4527851.5, 5766596.0, 689526.0),
                "I5": ("284", "203", "81", 59.56, 4367186.5, 5298176.0, 830007.0),
            }
            for mode, (sent, arr, end_p, fill_r, us50, us95, log95) in expected.items():
                self.assertEqual(idx[(mode, "sent")], sent)
                self.assertEqual(idx[(mode, "arrived")], arr)
                self.assertEqual(idx[(mode, "end_pending")], end_p)
                self.assertEqual(round(float(idx[(mode, "fill")]), 2), fill_r)
                self.assertEqual(float(idx[(mode, "us_p50")]), us50)
                self.assertEqual(float(idx[(mode, "us_p95")]), us95)
                self.assertEqual(float(idx[(mode, "logistics_us_p95")]), log95)

    def test_synthetic_fill_and_latency_edge_cases(self) -> None:
        val, sw, su, reason = metrics.compute_fill([1.0, 9.0], [1.0, 0.0])
        self.assertAlmostEqual(val, 90.0, places=12)
        self.assertEqual(reason, "")
        self.assertEqual((sw, su), (10.0, 1.0))

        zval, _, _, zreason = metrics.compute_fill([0.0, 0.0], [0.0, 0.0])
        self.assertIsNone(zval)
        self.assertEqual(zreason, "zero_denominator")

        p50, p95, mx, n, r = metrics.compute_latency_stats([float(i) for i in range(20, 0, -1)])
        self.assertEqual((p50, p95, mx, n, r), (10.5, 19.0, 20.0, 20, ""))

        sp50, sp95, smx, sn, sr = metrics.compute_latency_stats([42.0])
        self.assertEqual((sp50, sp95, smx, sn, sr), (42.0, 42.0, 42.0, 1, ""))


class TestA04Comparison(unittest.TestCase):
    def test_i5_minus_i2_and_tampered_reference(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            res = engine.execute_command("export", EXAMPLE_PLAN, tdir / "out", base_root=REPO)
            self.assertEqual(res["exit_code"], 0, res)
            comp = _read_csv_dicts(Path(res["run_dir"]) / "comparison.csv")
            i5 = {r["metric"]: r for r in comp if r["candidate"] == "I5" and r["lo"] == "120" and r["hi"] == "179"}
            self.assertEqual(i5["sent"]["diff"], "149")
            self.assertEqual(i5["arrived"]["diff"], "111")
            self.assertEqual(i5["end_pending"]["diff"], "38")
            self.assertEqual(round(float(i5["fill"]["diff"]), 2), 2.95)

            # Tamper comparison.csv only -> independent metrics unchanged, check NG
            inp = tdir / "tampered"
            _copy_104_inputs(inp)
            _mutate_csv(
                inp / f"{FILE_PREFIX}comparison.csv",
                lambda f, rs: (
                    f,
                    [
                        {**r, "arrived": str(int(r["arrived"]) + 1)} if (r["mode"] == "I5" and r["lo"] == "120" and r["hi"] == "179") else r
                        for r in rs
                    ],
                ),
            )
            cfg = _load_example_dict()
            cfg["input_dir"] = str(inp)
            pf = _write_json(tdir / "p.json", cfg)
            res2 = engine.execute_command("export", pf, tdir / "out2", base_root=REPO)
            self.assertEqual(res2["exit_code"], 1)
            chk_doc = json.loads((Path(res2["run_dir"]) / "checks.json").read_text(encoding="utf-8"))
            ref_chk = [c for c in chk_doc["checks"] if c["check_id"] == "reference_compare"][0]
            self.assertEqual(ref_chk["status"], "NG")
            self.assertEqual(ref_chk["first_diff"]["mode"], "I5")
            self.assertEqual(ref_chk["first_diff"]["column"], "arrived")
            metrics_2 = _read_csv_dicts(Path(res2["run_dir"]) / "metrics.csv")
            i5_arr = [r["value"] for r in metrics_2 if r["mode"] == "I5" and r["metric"] == "arrived"][0]
            self.assertEqual(i5_arr, "203")

            # Duplicate comparison row -> NG
            inp_dup = tdir / "dup_comp"
            _copy_104_inputs(inp_dup)
            _mutate_csv(inp_dup / f"{FILE_PREFIX}comparison.csv", lambda f, rs: (f, rs + [dict(rs[-1])]))
            cfg["input_dir"] = str(inp_dup)
            pf_dup = _write_json(tdir / "p_dup.json", cfg)
            res_dup = engine.execute_command("compare", pf_dup, tdir / "out_dup", base_root=REPO)
            self.assertEqual(res_dup["exit_code"], 1)
            cd_dup = json.loads((Path(res_dup["run_dir"]) / "checks.json").read_text(encoding="utf-8"))
            cv = [c for c in cd_dup["checks"] if c["check_id"] == "comparison_values"][0]
            self.assertEqual(cv["status"], "NG")
            self.assertEqual(cv["first_diff"]["reason"], "duplicate_key")

            # Window 120..129 missing in reference -> exit 3 partial result
            cfg_w = _load_example_dict()
            cfg_w["windows"] = [[120, 129]]
            pf_w = _write_json(tdir / "p_w.json", cfg_w)
            res_w = engine.execute_command("export", pf_w, tdir / "out_w", base_root=REPO)
            self.assertEqual(res_w["exit_code"], 3)
            self.assertTrue((Path(res_w["run_dir"]) / "metrics.csv").is_file())

    def test_zero_baseline_and_metadata_mismatch(self) -> None:
        idx = {
            ("I2", 120, 179, "sent"): {"value": 0},
            ("I3", 120, 179, "sent"): {"value": 5},
        }
        rows = compare.compare_candidate_to_baseline(
            "I2", ("I3",), ((120, 179),), ("sent",), idx, {},
            source_sha="abc", definition_version="v1",
        )
        self.assertIsNone(rows[0]["relative_pct"])
        self.assertEqual(rows[0]["reason"], "zero_baseline_relative_undefined")

        rows_mm = compare.compare_candidate_to_baseline(
            "I2", ("I3",), ((120, 179),), ("sent",), idx, {},
            source_sha="abc", definition_version="v1",
            baseline_meta={"definition_version": "v1", "source_sha": "abc", "seed": "40401"},
            candidate_metas={"I3": {"definition_version": "v2", "source_sha": "abc", "seed": "40401"}},
        )
        self.assertFalse(rows_mm[0]["comparable"])
        self.assertEqual(rows_mm[0]["reason"], "metadata_mismatch:definition_version")
        self.assertIsNone(rows_mm[0]["diff"])

        ref_chks, _ = compare.compare_metrics_vs_reference(
            ("I2",), ((120, 179),), ("sent",), idx, {},
            expected_def_version="v1", actual_def_version="v2",
        )
        self.assertEqual(ref_chks[0]["status"], "NG")


class TestA05InputQuality(unittest.TestCase):
    def test_direct_csv_quality_checks(self) -> None:
        # Duplicate header
        lc = csv_io.read_csv_bytes_strict("t", "t.csv", b"mode,mode,day\nI2,I2,120\n", ("mode", "day"))
        self.assertEqual(checks.check_csv_structure(lc)["status"], "NG")

        # Missing required col
        lc = csv_io.read_csv_bytes_strict("t", "t.csv", b"mode,day\nI2,120\n", DAILY_REQUIRED_COLS)
        self.assertEqual(checks.check_csv_structure(lc)["status"], "NG")

        # Empty file & header-only
        lc = csv_io.read_csv_bytes_strict("t", "t.csv", b"", DAILY_REQUIRED_COLS)
        self.assertEqual(checks.check_csv_structure(lc)["status"], "NG")
        lc = csv_io.read_csv_bytes_strict("t", "t.csv", b"mode,day,sent,arrived,pending,us,logistics_us\n", DAILY_REQUIRED_COLS)
        self.assertEqual(checks.check_csv_structure(lc)["status"], "NG")

        # Broken CSV quote
        lc = csv_io.read_csv_bytes_strict("t", "t.csv", b'mode,day\n"I2,120\n', ("mode", "day"))
        self.assertEqual(checks.check_csv_structure(lc)["status"], "NG")

        # Column shift
        lc = csv_io.read_csv_bytes_strict("t", "t.csv", b"mode,day,sent,arrived,pending,us,logistics_us\nI2,120,0,0,0,1\n", DAILY_REQUIRED_COLS)
        self.assertEqual(checks.check_csv_structure(lc)["status"], "NG")

        # Blank required, NaN, Inf, negative time, negative pending, float count
        bad_rows = [
            "I2,120,,0,0,10,5",
            "I2,120,0,0,0,NaN,5",
            "I2,120,0,0,0,Inf,5",
            "I2,120,0,0,0,-1,5",
            "I2,120,0,0,-1,10,5",
            "I2,120,1.5,0,0,10,5",
        ]
        for br in bad_rows:
            with self.subTest(row=br):
                raw = f"mode,day,sent,arrived,pending,us,logistics_us,bid_id\n{br},\n".encode("utf-8")
                lc = csv_io.read_csv_bytes_strict("I2_daily.csv", "I2_daily.csv", raw, DAILY_REQUIRED_COLS)
                _, d_chks = checks.parse_and_check_daily("I2", lc)
                val_chk = [c for c in d_chks if c["check_id"] == "daily_values:I2"][0]
                self.assertEqual(val_chk["status"], "NG")

        # Optional column blank must NOT trigger error
        opt_raw = b"mode,day,sent,arrived,pending,us,logistics_us,bid_id\nI2,120,0,0,0,10,5,\n"
        lc_opt = csv_io.read_csv_bytes_strict("I2_daily.csv", "I2_daily.csv", opt_raw, DAILY_REQUIRED_COLS)
        _, opt_chks = checks.parse_and_check_daily("I2", lc_opt)
        self.assertEqual([c for c in opt_chks if c["check_id"] == "daily_values:I2"][0]["status"], "OK")

    def test_crlf_normalization_and_missing_and_io_error(self) -> None:
        raw_lf = (REAL_INPUT_DIR / f"{FILE_PREFIX}I2_daily.csv").read_bytes()
        raw_crlf = raw_lf.replace(b"\n", b"\r\n")
        lc = csv_io.read_csv_bytes_strict(
            "I2_daily.csv", f"{FILE_PREFIX}I2_daily.csv", raw_crlf, DAILY_REQUIRED_COLS, KNOWN_BLOB_SHA1["I2_daily.csv"]
        )
        self.assertFalse(lc.raw_blob_match)
        self.assertTrue(lc.crlf_normalized_match)
        fp_chk = checks.check_source_fingerprints({"I2_daily.csv": lc})
        self.assertEqual(fp_chk["status"], "OK")
        self.assertIn("CRLF", fp_chk["notes"])

        # Missing selected file -> exit 3
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            inp = tdir / "missing"
            _copy_104_inputs(inp, modes=("I2", "I4"))  # I3/I5 missing
            cfg = _load_example_dict()
            cfg["input_dir"] = str(inp)
            pf = _write_json(tdir / "p.json", cfg)
            res = engine.execute_command("export", pf, tdir / "out", base_root=REPO)
            self.assertEqual(res["exit_code"], 3)

            # Permission/IO error -> exit 2
            with mock.patch("tools.economy_test_lab.engine.load_csv_file", side_effect=csv_io.InputIOError("perm denied")):
                res_io = engine.execute_command("export", EXAMPLE_PLAN, tdir / "out_io", base_root=REPO)
                self.assertEqual(res_io["exit_code"], 2)


class TestA06EvidenceAndA07Reuse(unittest.TestCase):
    def test_raw_audit_returns_3_with_partial_csv_results(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            cfg = _load_example_dict()
            cfg["checks"] = ["daily", "reference", "raw_audit"]
            pf = _write_json(tdir / "p.json", cfg)
            res = engine.execute_command("export", pf, tdir / "out", base_root=REPO)
            self.assertEqual(res["exit_code"], 3)
            run_dir = Path(res["run_dir"])
            chk_doc = json.loads((run_dir / "checks.json").read_text(encoding="utf-8"))
            ra = [c for c in chk_doc["checks"] if c["check_id"] == "raw_audit"][0]
            self.assertEqual(ra["status"], "未実施")
            self.assertTrue((run_dir / "metrics.csv").is_file())
            # No personal absolute paths inside manifest/summary
            manifest_txt = (run_dir / "manifest.json").read_text(encoding="utf-8")
            self.assertNotIn(str(Path(td)), manifest_txt)

    def test_staged_reuse_and_invalidation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "out"
            inp = tdir / "inp"
            _copy_104_inputs(inp)
            cfg = _load_example_dict()
            cfg["input_dir"] = str(inp)
            pf = _write_json(tdir / "p.json", cfg)

            # First run: compute all
            r1 = engine.execute_command("export", pf, out, base_root=REPO)
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(r1["stage_executions"], {"validate": 1, "metrics": 1, "render": 1})

            # Second identical run: validate & metrics reused!
            r2 = engine.execute_command("export", pf, out, base_root=REPO)
            self.assertEqual(r2["exit_code"], 0)
            self.assertEqual(r2["stage_executions"], {"validate": 0, "metrics": 0, "render": 1})
            self.assertEqual(r2["stage_status"]["validate"]["status"], "reused")
            self.assertEqual(r2["stage_status"]["metrics"]["status"], "reused")

            # Parity check: fresh out dir vs reused out dir metrics/comparison identical
            fresh_out = tdir / "fresh"
            rf = engine.execute_command("export", pf, fresh_out, base_root=REPO)
            self.assertEqual(
                (Path(r2["run_dir"]) / "metrics.csv").read_bytes(),
                (Path(rf["run_dir"]) / "metrics.csv").read_bytes(),
            )
            self.assertEqual(
                (Path(r2["run_dir"]) / "comparison.csv").read_bytes(),
                (Path(rf["run_dir"]) / "comparison.csv").read_bytes(),
            )

            # Change example_limit only -> render only!
            cfg_lim = dict(cfg)
            cfg_lim["example_limit"] = 1
            pf_lim = _write_json(tdir / "p_lim.json", cfg_lim)
            r_lim = engine.execute_command("export", pf_lim, out, base_root=REPO)
            self.assertEqual(r_lim["stage_executions"], {"validate": 0, "metrics": 0, "render": 1})

            # Change metrics selection -> validate reused, metrics recomputed!
            cfg_m = dict(cfg)
            cfg_m["metrics"] = ["sent", "arrived", "end_pending", "fill"]
            pf_m = _write_json(tdir / "p_m.json", cfg_m)
            r_m = engine.execute_command("export", pf_m, out, base_root=REPO)
            self.assertEqual(r_m["stage_executions"], {"validate": 0, "metrics": 1, "render": 1})
            self.assertEqual(r_m["stage_status"]["validate"]["status"], "reused")

            # Version bump -> invalidate validate + metrics!
            r_ver = engine.execute_command(
                "export", pf, out, base_root=REPO, validate_def_version="et1-validate-v2"
            )
            self.assertEqual(r_ver["stage_executions"], {"validate": 1, "metrics": 1, "render": 1})

            # Delete completion marker -> invalidate!
            v_dirs = list((out / "cache" / "validate").iterdir())
            self.assertTrue(v_dirs)
            for vd in v_dirs:
                mk = vd / "_COMPLETE.json"
                if mk.exists():
                    mk.unlink()
            r_mk = engine.execute_command("export", pf, out, base_root=REPO)
            self.assertEqual(r_mk["stage_executions"]["validate"], 1)

            # Corrupt payload -> invalidate!
            for vd in (out / "cache" / "validate").iterdir():
                pl = vd / "payload.json"
                if pl.exists():
                    pl.write_text('{"corrupted": true}', encoding="utf-8")
            r_cor = engine.execute_command("export", pf, out, base_root=REPO)
            self.assertEqual(r_cor["stage_executions"]["validate"], 1)

            # Modified input file -> invalidate & return NG (1), never reuse old OK!
            _mutate_csv(
                inp / f"{FILE_PREFIX}I2_daily.csv",
                lambda f, rs: (f, [{**r, "pending": str(int(r["pending"]) + 5)} if r["day"] == "179" else r for r in rs]),
            )
            r_ng = engine.execute_command("export", pf, out, base_root=REPO)
            self.assertEqual(r_ng["exit_code"], 1)
            self.assertEqual(r_ng["stage_executions"]["validate"], 1)


class TestA08Isolation(unittest.TestCase):
    def test_unicode_space_path_and_existing_file_preserved(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "ET 出力 例"
            out.mkdir(parents=True)
            keep = out / "keep_me.txt"
            keep.write_text("important", encoding="utf-8")

            cp = _run_cli(["export", "--plan", str(EXAMPLE_PLAN), "--out", str(out), "--json"])
            self.assertEqual(cp.returncode, 0, cp.stderr)
            self.assertEqual(keep.read_text(encoding="utf-8"), "important")
            parsed = json.loads(cp.stdout)
            sum_lines = (Path(parsed["run_dir"]) / "summary.txt").read_text(encoding="utf-8").splitlines()
            self.assertLessEqual(len(sum_lines), 80)

    def test_symlink_out_inside_input_and_concurrent_lock(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            inp = tdir / "inp"
            _copy_104_inputs(inp)
            cfg = _load_example_dict()
            cfg["input_dir"] = str(inp)
            pf = _write_json(tdir / "p.json", cfg)

            # Symlink output rejected with 2
            real_out = tdir / "real_out"
            real_out.mkdir()
            link_out = tdir / "link_out"
            link_out.symlink_to(real_out)
            res_sym = engine.execute_command("export", pf, link_out, base_root=REPO)
            self.assertEqual(res_sym["exit_code"], 2)

            # Output inside input_dir rejected with 2
            res_in = engine.execute_command("export", pf, inp / "sub_out", base_root=REPO)
            self.assertEqual(res_in["exit_code"], 2)

            # Concurrent lock contention rejected with 2
            locked_out = tdir / "locked_out"
            locked_out.mkdir()
            (locked_out / ".et1_lock").write_text('{"pid": 999999}', encoding="utf-8")
            res_lk = engine.execute_command("export", pf, locked_out, base_root=REPO)
            self.assertEqual(res_lk["exit_code"], 2)
            self.assertTrue((locked_out / ".et1_lock").exists())

            # Partial interrupted run dir without manifest.json does not break next run
            partial = real_out / "runs" / "run_0001_partial"
            partial.mkdir(parents=True)
            (partial / "plan.json").write_text("{}", encoding="utf-8")
            res_ok = engine.execute_command("export", pf, real_out, base_root=REPO)
            self.assertEqual(res_ok["exit_code"], 0)
            self.assertTrue((Path(res_ok["run_dir"]) / "manifest.json").is_file())


class TestR1ReviewFixes(unittest.TestCase):
    def test_r1_cache_symlinks_rejected_exit_2_abs_and_rel(self) -> None:
        from tools.economy_test_lab.cache import COMPLETE_MARKER, PAYLOAD_FILE, StageCache

        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            inp = tdir / "inp"
            _copy_104_inputs(inp)
            cfg = _load_example_dict()
            cfg["input_dir"] = str(inp)
            pf = _write_json(tdir / "plan.json", cfg)

            # 1) Direct symlink at cache/validate and cache/metrics (abs & rel --out)
            for stage in ("validate", "metrics"):
                for use_rel in (False, True):
                    with self.subTest(stage=stage, rel=use_rel):
                        out = tdir / f"sym_{stage}_{'rel' if use_rel else 'abs'}"
                        target = tdir / f"target_{stage}_{'rel' if use_rel else 'abs'}"
                        target.mkdir(parents=True)
                        (out / "cache").mkdir(parents=True)
                        (out / "cache" / stage).symlink_to(target)

                        out_arg = str(out)
                        cwd = str(REPO)
                        env = dict(os.environ)
                        if use_rel:
                            cwd = str(tdir)
                            out_arg = out.name
                            env["PYTHONPATH"] = str(REPO)
                        cp = subprocess.run(
                            [sys.executable, "-B", "-m", "tools.economy_test_lab", "export", "--plan", str(pf), "--out", out_arg, "--json"],
                            cwd=cwd,
                            env=env,
                            capture_output=True,
                            text=True,
                            encoding="utf-8",
                            check=False,
                        )
                        self.assertEqual(cp.returncode, 2, f"stderr={cp.stderr} stdout={cp.stdout}")
                        parsed = json.loads(cp.stdout)
                        self.assertEqual(parsed["exit_code"], 2)
                        self.assertEqual(list(target.iterdir()), [], "symlink target must remain untouched")

            # 2) Key-dir and file-level symlinks after a valid run (both validate & metrics)
            for stage in ("validate", "metrics"):
                for kind in ("key_dir", "payload", "marker"):
                    with self.subTest(stage=stage, kind=kind):
                        out = tdir / f"deep_{stage}_{kind}"
                        ext_dir = tdir / f"ext_{stage}_{kind}"
                        ext_dir.mkdir(parents=True)
                        ext_file = ext_dir / "untouched.json"
                        ext_file.write_text('{"keep": true}', encoding="utf-8")

                        res0 = engine.execute_command("export", pf, out, base_root=REPO)
                        self.assertEqual(res0["exit_code"], 0)
                        key_dir = next((out / "cache" / stage).iterdir())

                        if kind == "key_dir":
                            shutil.rmtree(key_dir)
                            key_dir.symlink_to(ext_dir)
                        elif kind == "payload":
                            (key_dir / PAYLOAD_FILE).unlink()
                            (key_dir / PAYLOAD_FILE).symlink_to(ext_file)
                        else:
                            (key_dir / COMPLETE_MARKER).unlink()
                            (key_dir / COMPLETE_MARKER).symlink_to(ext_file)

                        # Direct StageCache calls must fail closed (never cache miss / overwrite)
                        sc = StageCache(out)
                        with self.assertRaises(output.OutputSafetyError):
                            sc.try_load(stage, key_dir.name, "et1-validate-v1" if stage == "validate" else "et1-metrics-v1")
                        with self.assertRaises(output.OutputSafetyError):
                            sc.save(stage, key_dir.name, {"x": 1}, "et1-validate-v1" if stage == "validate" else "et1-metrics-v1")

                        # Full CLI must return exit 2 with strict JSON stdout and untouched target
                        cp = _run_cli(["export", "--plan", str(pf), "--out", str(out), "--json"])
                        self.assertEqual(cp.returncode, 2, f"stderr={cp.stderr} stdout={cp.stdout}")
                        self.assertEqual(json.loads(cp.stdout)["exit_code"], 2)
                        self.assertEqual(ext_file.read_text(encoding="utf-8"), '{"keep": true}')
                        if kind == "key_dir":
                            self.assertEqual(sorted(p.name for p in ext_dir.iterdir()), ["untouched.json"])

    def test_r1_cache_invalid_utf8_marker_and_payload_recover_json(self) -> None:
        from tools.economy_test_lab.cache import COMPLETE_MARKER, PAYLOAD_FILE

        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "out"
            cp0 = _run_cli(["export", "--plan", str(EXAMPLE_PLAN), "--out", str(out), "--json"])
            self.assertEqual(cp0.returncode, 0, cp0.stderr)
            baseline_run = Path(json.loads(cp0.stdout)["run_dir"])
            base_metrics = (baseline_run / "metrics.csv").read_bytes()
            base_comp = (baseline_run / "comparison.csv").read_bytes()

            cases = [
                ("validate", COMPLETE_MARKER, b"\xff\xfe\x80invalid"),
                ("validate", PAYLOAD_FILE, b"\xff\xfe\x80invalid"),
                ("metrics", COMPLETE_MARKER, b"\xff\xfe\x80invalid"),
                ("metrics", PAYLOAD_FILE, b"\xff\xfe\x80invalid"),
                ("validate", COMPLETE_MARKER, b'{"stage":"validate","payload_sha256":NaN}'),
            ]
            for stage, filename, bad_bytes in cases:
                with self.subTest(stage=stage, file=filename, bad=bad_bytes):
                    entry = next((out / "cache" / stage).iterdir())
                    (entry / filename).write_bytes(bad_bytes)
                    cp = _run_cli(["export", "--plan", str(EXAMPLE_PLAN), "--out", str(out), "--json"])
                    self.assertEqual(cp.returncode, 0, f"stderr={cp.stderr} stdout={cp.stdout}")
                    parsed = json.loads(cp.stdout)
                    self.assertEqual(parsed["exit_code"], 0)
                    self.assertEqual(parsed["stage_executions"][stage], 1)
                    run_dir = Path(parsed["run_dir"])
                    self.assertEqual((run_dir / "metrics.csv").read_bytes(), base_metrics)
                    self.assertEqual((run_dir / "comparison.csv").read_bytes(), base_comp)

    def test_r1_reordered_candidates_metrics_windows_cold_warm_identical(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            warm_out = tdir / "warm"
            base_cfg = _load_example_dict()

            # 1) Default order -> reversed candidates & reversed metrics
            p_default = _write_json(tdir / "p_default.json", base_cfg)
            r0 = engine.execute_command("export", p_default, warm_out, base_root=REPO)
            self.assertEqual(r0["exit_code"], 0)

            rev_cfg = json.loads(json.dumps(base_cfg))
            rev_cfg["candidates"] = list(reversed(base_cfg["candidates"]))
            rev_cfg["metrics"] = list(reversed(base_cfg["metrics"]))
            p_rev = _write_json(tdir / "p_rev.json", rev_cfg)

            r_warm = engine.execute_command("export", p_rev, warm_out, base_root=REPO)
            r_cold = engine.execute_command("export", p_rev, tdir / "cold_rev", base_root=REPO)
            self.assertEqual(r_warm["exit_code"], 0)
            self.assertEqual(r_cold["exit_code"], 0)
            self.assertEqual(r_warm["stage_executions"], {"validate": 0, "metrics": 0, "render": 1})
            for fname in ("metrics.csv", "comparison.csv", "checks.json"):
                self.assertEqual(
                    (Path(r_warm["run_dir"]) / fname).read_bytes(),
                    (Path(r_cold["run_dir"]) / fname).read_bytes(),
                    f"mismatch in {fname} for reversed candidates/metrics",
                )

            # Verify first comparison row matches reversed candidate & reversed metric
            comp_rows = _read_csv_dicts(Path(r_warm["run_dir"]) / "comparison.csv")
            self.assertEqual(comp_rows[0]["candidate"], "I5")
            self.assertEqual(comp_rows[0]["metric"], "logistics_us_max")

            # 2) Multi-window order: [[120,139],[140,159]] -> [[140,159],[120,139]]
            win_out = tdir / "win_warm"
            w_cfg = json.loads(json.dumps(base_cfg))
            w_cfg["windows"] = [[120, 139], [140, 159]]
            pw1 = _write_json(tdir / "pw1.json", w_cfg)
            rw0 = engine.execute_command("export", pw1, win_out, base_root=REPO)
            self.assertEqual(rw0["exit_code"], 0)

            w_rev = json.loads(json.dumps(w_cfg))
            w_rev["windows"] = [[140, 159], [120, 139]]
            pw2 = _write_json(tdir / "pw2.json", w_rev)
            rw_warm = engine.execute_command("export", pw2, win_out, base_root=REPO)
            rw_cold = engine.execute_command("export", pw2, tdir / "win_cold", base_root=REPO)
            self.assertEqual(rw_warm["exit_code"], 0)
            self.assertEqual(rw_cold["exit_code"], 0)
            self.assertEqual(rw_warm["stage_executions"], {"validate": 0, "metrics": 0, "render": 1})
            for fname in ("metrics.csv", "comparison.csv", "checks.json"):
                self.assertEqual(
                    (Path(rw_warm["run_dir"]) / fname).read_bytes(),
                    (Path(rw_cold["run_dir"]) / fname).read_bytes(),
                    f"mismatch in {fname} for reversed windows",
                )
            m_rows = _read_csv_dicts(Path(rw_warm["run_dir"]) / "metrics.csv")
            self.assertEqual((m_rows[0]["lo"], m_rows[0]["hi"]), ("140", "159"))

    def test_r2_parent_symlink_with_nonexistent_child_abs_and_rel(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            dest = tdir / "dest"
            dest.mkdir()
            alias = tdir / "alias"
            alias.symlink_to(dest)

            # Both absolute and relative alias/subdir (subdir does NOT exist yet) must fail closed with exit 2
            for use_rel in (False, True):
                with self.subTest(rel=use_rel):
                    if use_rel:
                        out_arg = str(Path("alias") / "subdir_rel")
                        cwd = str(tdir)
                        env = {**os.environ, "PYTHONPATH": str(REPO)}
                    else:
                        out_arg = str(alias / "subdir_abs")
                        cwd = str(REPO)
                        env = dict(os.environ)

                    cp = subprocess.run(
                        [sys.executable, "-B", "-m", "tools.economy_test_lab", "export", "--plan", str(EXAMPLE_PLAN), "--out", out_arg, "--json"],
                        cwd=cwd,
                        env=env,
                        capture_output=True,
                        text=True,
                        encoding="utf-8",
                        check=False,
                    )
                    self.assertEqual(cp.returncode, 2, f"stderr={cp.stderr} stdout={cp.stdout}")
                    parsed = json.loads(cp.stdout)
                    self.assertEqual(parsed["exit_code"], 2)
                    self.assertIsNone(parsed["run_dir"])
                    self.assertEqual(list(dest.iterdir()), [], "symlink target dest must remain completely empty")

            # Also check deeper symlinked ancestor with multiple nonexistent children (abs)
            deep_out = str(alias / "nested" / "deep_child")
            cp_deep = _run_cli(["export", "--plan", str(EXAMPLE_PLAN), "--out", deep_out, "--json"])
            self.assertEqual(cp_deep.returncode, 2, f"stderr={cp_deep.stderr} stdout={cp_deep.stdout}")
            self.assertEqual(json.loads(cp_deep.stdout)["exit_code"], 2)
            self.assertEqual(list(dest.iterdir()), [])

            # Normal real directory + nonexistent child MUST continue to succeed (exit 0)
            normal_out = dest / "normal_subdir"
            cp_ok = _run_cli(["export", "--plan", str(EXAMPLE_PLAN), "--out", str(normal_out), "--json"])
            self.assertEqual(cp_ok.returncode, 0, f"stderr={cp_ok.stderr} stdout={cp_ok.stdout}")
            parsed_ok = json.loads(cp_ok.stdout)
            self.assertEqual(parsed_ok["exit_code"], 0)
            self.assertTrue((Path(parsed_ok["run_dir"]) / "manifest.json").is_file())


if __name__ == "__main__":
    unittest.main()
