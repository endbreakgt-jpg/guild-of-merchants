"""ET-2 unit and mock-subprocess tests covering B01, B04a-d, and B03 reuse (ZERO Godot runs)."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Callable

from tools.economy_test_lab import repo_root
from tools.economy_test_lab.runner.adapters import get_adapter
from tools.economy_test_lab.runner.executor import ExecutionRequest, ExecutionResult, SubprocessExecutor
from tools.economy_test_lab.runner.godot_probe import GodotInfo, GodotProbeError, check_supported_runtime_platform
from tools.economy_test_lab.runner.ledger import (
    compute_execution_key,
    empty_ledger,
    file_sha256,
    load_ledger,
    save_ledger,
    write_atomic_json,
)
from tools.economy_test_lab.runner.constants import (
    RUNNER_EXPECTED_GODOT_VERSION,
    RUNNER_SOURCE_SHA,
    S4_EXPECTED_FINAL_DIGEST,
    S4_EXPECTED_FOOTER,
    S4_EXPECTED_GEO,
    S4_EXPECTED_MASTER_FP,
    S4_EXPECTED_QUEUE,
)
from tools.economy_test_lab.runner.engine import execute_runner_command
from tools.economy_test_lab.runner.plan import (
    RunnerCondition,
    load_and_validate_runner_plan,
    validate_runner_plan_data,
)

REPO = repo_root()
S4_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "infra_s4.json"
ET1_PLAN = REPO / "tools" / "economy_test_lab" / "examples" / "infra_queue.json"


def _load_s4_dict() -> dict:
    return json.loads(S4_PLAN.read_text(encoding="utf-8"))


def _write_json(path: Path, obj: object) -> Path:
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2), encoding="utf-8")
    return path


def _make_valid_s4_jsonl_lines(
    *,
    seed: int = 40401,
    initial_day: int = 119,
    updates: int = 8,
    queue: dict | None = None,
    master_fp: str = S4_EXPECTED_MASTER_FP,
    geo: str = S4_EXPECTED_GEO,
    footer: dict | None = None,
    final_digest: str = S4_EXPECTED_FINAL_DIGEST,
) -> list[str]:
    q = S4_EXPECTED_QUEUE if queue is None else queue
    ft = S4_EXPECTED_FOOTER if footer is None else footer
    header = {
        "seed": seed,
        "scale": "infra8",
        "initial": {"day": initial_day, "bg": {}, "launch": {"queue": q}},
        "master": {"fingerprint": master_fp},
        "geo": geo,
    }
    lines = [json.dumps(header, ensure_ascii=False)]
    for d in range(initial_day + 1, initial_day + updates + 1):
        row = {"day": d, "digest": final_digest if d == initial_day + updates else f"d_{d}"}
        lines.append(json.dumps(row, ensure_ascii=False))
    lines.append(json.dumps(ft, ensure_ascii=False))
    return lines


def _make_valid_s4_log(end_day: int = 127, version: str = RUNNER_EXPECTED_GODOT_VERSION) -> str:
    return f"Godot Engine v{version} - https://godotengine.org\nautonomy PASS {end_day}\n"


def _fake_godot_info(tmp_dir: Path) -> GodotInfo:
    fake_bin = tmp_dir / "fake_godot"
    if not fake_bin.exists():
        fake_bin.write_bytes(b"FAKE_GODOT_BINARY_FOR_MOCK_TEST")
    return GodotInfo(
        path=str(fake_bin.resolve()),
        version=RUNNER_EXPECTED_GODOT_VERSION,
        binary_sha256=file_sha256(fake_bin),
        platform_system="Linux",
        platform_machine="x86_64",
    )


class FakeExecutor:
    def __init__(self, handler: Callable[[ExecutionRequest], ExecutionResult]) -> None:
        self._handler = handler
        self.calls: list[ExecutionRequest] = []

    def run(self, req: ExecutionRequest, on_start: Callable[[int], None] | None = None) -> ExecutionResult:
        self.calls.append(req)
        if on_start is not None:
            on_start(12345)
        return self._handler(req)


def _ok_export(_root: Path, _sha: str, target: Path) -> dict:
    target.mkdir(parents=True, exist_ok=False)
    return {"commit_sha": _sha, "exported_files": 0}


def _ok_cache(_root: Path, _project: Path) -> dict:
    return {"status": "mock", "source": "mock", "sha256": None}


def _run_cli(args: list[str], extra_flags: list[str] | None = None) -> subprocess.CompletedProcess[str]:
    cmd = [sys.executable, "-B"] + (extra_flags or []) + ["-m", "tools.economy_test_lab", *args]
    return subprocess.run(cmd, cwd=str(REPO), capture_output=True, text=True, encoding="utf-8", check=False)


class TestB01PlanAndIsolation(unittest.TestCase):
    def test_sample_plan_valid_and_plan_does_not_launch_godot(self) -> None:
        p = load_and_validate_runner_plan(S4_PLAN)
        self.assertEqual(p.profile, "infra_queue_s4_v1")
        self.assertEqual(p.max_runs, 1)
        self.assertEqual(p.max_updates, 8)

        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "ET 例"
            cp = _run_cli(["plan", "--plan", str(S4_PLAN), "--out", str(out), "--json"])
            self.assertEqual(cp.returncode, 0, cp.stderr)
            parsed = json.loads(cp.stdout)
            self.assertEqual(parsed["exit_code"], 0)
            self.assertEqual(parsed["godot_runs"], 0)
            self.assertEqual(parsed["godot_version_probes"], 0)
            self.assertEqual(parsed["max_additional_runs"], 1)
            self.assertEqual(parsed["max_additional_updates"], 8)
            self.assertTrue((out / "plan.json").is_file())

            # Different plan in same out dir must NOT overwrite existing plan.json (exit 2)
            cfg2 = _load_s4_dict()
            cfg2["max_runs"] = 0
            cfg2["max_updates"] = 0
            p2 = _write_json(Path(td) / "p2.json", cfg2)
            res2 = execute_runner_command("plan", p2, out, base_root=REPO)
            self.assertEqual(res2["exit_code"], 2)

    def test_reject_invalid_v2_plans_and_cross_version_ops(self) -> None:
        base = _load_s4_dict()
        mutations = [
            ("unknown_key", lambda d: d.update({"cmd": "rm -rf /"})),
            ("bool_max_runs", lambda d: d.update({"max_runs": True})),
            ("bool_updates", lambda d: d["conditions"][0].update({"updates": True})),
            ("over_max_runs", lambda d: d.update({"max_runs": 2})),
            ("over_max_updates", lambda d: d.update({"max_updates": 9})),
            ("over_timeout", lambda d: d.update({"timeout_seconds": 301})),
            ("zero_timeout", lambda d: d.update({"timeout_seconds": 0})),
            ("over_output_bytes", lambda d: d.update({"max_output_bytes": 134217729})),
            ("wrong_source_sha", lambda d: d.update({"source_sha": "0" * 40})),
            ("wrong_mode", lambda d: d["conditions"][0].update({"mode": "I2"})),
            ("wrong_seed", lambda d: d["conditions"][0].update({"seed": 12345})),
            ("wrong_updates", lambda d: d["conditions"][0].update({"updates": 60})),
            ("two_conditions_public", lambda d: d["conditions"].append({"id": "s5", "mode": "I5", "seed": 40401, "initial_day": 119, "updates": 8})),
            ("unsafe_cond_id", lambda d: d["conditions"][0].update({"id": "../s4"})),
        ]
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            for label, mut in mutations:
                with self.subTest(label=label):
                    d = json.loads(json.dumps(base))
                    mut(d)
                    pf = _write_json(tdir / f"{label}.json", d)
                    res = execute_runner_command("plan", pf, tdir / f"out_{label}", base_root=REPO)
                    self.assertEqual(res["exit_code"], 2, f"{label}: {res}")

            # Duplicate JSON key rejected with 2
            dup = tdir / "dup.json"
            dup.write_text(S4_PLAN.read_text(encoding="utf-8").replace('"max_runs": 1,', '"max_runs": 1, "max_runs": 1,', 1), encoding="utf-8")
            self.assertEqual(execute_runner_command("plan", dup, tdir / "out_dup", base_root=REPO)["exit_code"], 2)

            # ET-1 operations rejected on v2 plan (exit 2)
            for op in ("analyze", "compare", "export"):
                cp = _run_cli([op, "--plan", str(S4_PLAN), "--out", str(tdir / f"cross_{op}"), "--json"])
                self.assertEqual(cp.returncode, 2)
                self.assertEqual(json.loads(cp.stdout)["exit_code"], 2)

            # ET-1 v1 plan still rejects run/resume (exit 2)
            for op in ("run", "resume"):
                cp = _run_cli([op, "--plan", str(ET1_PLAN), "--out", str(tdir / f"v1_{op}"), "--json"])
                self.assertEqual(cp.returncode, 2)

            # Python -O (assert disabled) rejected with 2 on run/resume
            cp_o = _run_cli(["run", "--plan", str(S4_PLAN), "--out", str(tdir / "opt_out"), "--json"], extra_flags=["-O"])
            self.assertEqual(cp_o.returncode, 2)
            self.assertEqual(json.loads(cp_o.stdout)["exit_code"], 2)

            # Unplanned run (missing plan.json) -> exit 3
            res_unp = execute_runner_command("run", S4_PLAN, tdir / "unplanned", base_root=REPO)
            self.assertEqual(res_unp["exit_code"], 3)

            # Unsupported OS rejected before launch (exit 2)
            with self.assertRaises(GodotProbeError):
                check_supported_runtime_platform(system_override="Windows", machine_override="AMD64")

    def test_isolation_rejects_repo_output_symlinks_lock_and_checks_argv(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            # Output inside repo rejected with 2
            res_in = execute_runner_command("plan", S4_PLAN, REPO / "others" / "tests" / "_forbidden_et2", base_root=REPO)
            self.assertEqual(res_in["exit_code"], 2)

            # Parent symlink alias/subdir (abs & rel) rejected with 2
            dest = tdir / "dest"
            dest.mkdir()
            alias = tdir / "alias"
            alias.symlink_to(dest)
            res_sym = execute_runner_command("plan", S4_PLAN, alias / "sub", base_root=REPO)
            self.assertEqual(res_sym["exit_code"], 2)
            self.assertEqual(list(dest.iterdir()), [])

            # Lock contention rejected with 2
            locked = tdir / "locked"
            locked.mkdir()
            (locked / ".et1_lock").write_text('{"pid": 999999}', encoding="utf-8")
            self.assertEqual(execute_runner_command("plan", S4_PLAN, locked, base_root=REPO)["exit_code"], 2)

            # Verify exact argv matches 5d run.sh s4 invocation
            adapter = get_adapter("infra_queue_s4_v1")
            cond = RunnerCondition(id="s4", mode="I4", seed=40401, initial_day=119, updates=8)
            argv = adapter.build_argv("/bin/godot43", Path("/tmp/a/s4.jsonl"), cond)
            self.assertEqual(
                argv,
                (
                    "/bin/godot43",
                    "--headless",
                    "--script",
                    "others/tests/gom_c02c_mr5b2e1a5d_infra_queue_run.gd",
                    "--",
                    "/tmp/a/s4.jsonl",
                    "8",
                    "--mr5b2a=relay_v1",
                    "--mr5b2b=auto_v1",
                    "--mr5b2c=guard_v1",
                    "--mr5bb=background_v1",
                    "--mr5bb-factor=0.025",
                    "--mr5b2e1a2=reposition_v1",
                    "--mr5b2e1a5=infra8",
                    "--mr5b2e1a5d=i4",
                ),
            )


class TestB04FaultInjectionAndMockRecovery(unittest.TestCase):
    def test_04a_s4_audit_faults_detected(self) -> None:
        adapter = get_adapter("infra_queue_s4_v1")
        cond = RunnerCondition(id="s4", mode="I4", seed=40401, initial_day=119, updates=8)
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            jp = d / "s4.jsonl"
            lp = d / "s4.log"

            def run_case(log_txt: bytes | str, jsonl_txt: bytes | str, exit_code: int = 0, reason: str = "completed") -> dict:
                lp.write_bytes(log_txt if isinstance(log_txt, bytes) else log_txt.encode("utf-8"))
                jp.write_bytes(jsonl_txt if isinstance(jsonl_txt, bytes) else jsonl_txt.encode("utf-8"))
                return adapter.audit_attempt(
                    attempt_dir=d, condition=cond, jsonl_path=jp, log_path=lp,
                    exec_exit_code=exit_code, terminated_reason=reason, run_external_5d_audit=False,
                )

            ok_log = _make_valid_s4_log()
            ok_lines = _make_valid_s4_jsonl_lines()
            ok_jsonl = "\n".join(ok_lines) + "\n"

            base_res = run_case(ok_log, ok_jsonl)
            self.assertFalse(base_res["has_ng"], base_res["checks"])

            fault_cases = [
                ("wrong_pass_day", _make_valid_s4_log(end_day=126), ok_jsonl, 0, "completed", "log_pass_line"),
                ("dup_pass_line", ok_log + "autonomy PASS 127\n", ok_jsonl, 0, "completed", "log_pass_line"),
                ("error_in_log", ok_log + "ERROR: boom\n", ok_jsonl, 0, "completed", "log_no_error"),
                ("nonzero_exit", ok_log, ok_jsonl, 1, "nonzero_exit", "exec_status"),
                ("header_queue_mismatch", ok_log, "\n".join(_make_valid_s4_jsonl_lines(queue={"mode": "i2", "factor": 1, "preserve": False, "threshold": 7})) + "\n", 0, "completed", "header_contract"),
                ("truncated_jsonl", ok_log, "\n".join(ok_lines[:5]) + "\n", 0, "completed", "jsonl_record_structure"),
                ("dup_day", ok_log, "\n".join(ok_lines[:-1] + [ok_lines[3]] + [ok_lines[-1]]) + "\n", 0, "completed", "daily_sequence"),
                ("missing_day", ok_log, "\n".join(ok_lines[:3] + ok_lines[4:]) + "\n", 0, "completed", "daily_sequence"),
                ("missing_footer", ok_log, "\n".join(ok_lines[:-1]) + "\n", 0, "completed", "footer_contract"),
                ("dup_footer", ok_log, "\n".join(ok_lines + [ok_lines[-1]]) + "\n", 0, "completed", "jsonl_record_structure"),
                ("trailing_after_footer", ok_log, "\n".join(ok_lines + ['{"extra":1}']) + "\n", 0, "completed", "jsonl_record_structure"),
                ("footer_day_mismatch", ok_log, "\n".join(_make_valid_s4_jsonl_lines(footer={"complete": True, "day": 126, "rng": 197902706})) + "\n", 0, "completed", "footer_contract"),
                ("footer_rng_mismatch", ok_log, "\n".join(_make_valid_s4_jsonl_lines(footer={"complete": True, "day": 127, "rng": 999})) + "\n", 0, "completed", "footer_contract"),
                ("final_digest_mismatch", ok_log, "\n".join(_make_valid_s4_jsonl_lines(final_digest="bad_digest")) + "\n", 0, "completed", "final_digest"),
                ("nan_in_jsonl", ok_log, ok_jsonl + '{"day":NaN}\n', 0, "completed", "jsonl_integrity"),
                ("invalid_utf8_jsonl", ok_log, b"\xff\xfe\x80", 0, "completed", "jsonl_integrity"),
                ("invalid_utf8_log", b"\xff\xfe\x80", ok_jsonl, 0, "completed", "log_integrity"),
            ]
            for label, l_txt, j_txt, rc, rsn, expected_ng in fault_cases:
                with self.subTest(fault=label):
                    res = run_case(l_txt, j_txt, rc, rsn)
                    self.assertTrue(res["has_ng"], f"{label} was not flagged NG")
                    by_id = {c["check_id"]: c for c in res["checks"]}
                    self.assertEqual(by_id[expected_ng]["status"], "NG", f"{label}: {by_id[expected_ng]}")

    def test_04b_timeout_output_limit_and_launch_error(self) -> None:
        exe = SubprocessExecutor()
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            # 1) Timeout kills subprocess group cleanly (including child sleep)
            log_t = d / "timeout.log"
            pid_file = d / "child.pid"
            req_t = ExecutionRequest(
                argv=(sys.executable, "-c", f"import subprocess, time, pathlib; p=subprocess.Popen(['sleep','30']); pathlib.Path({str(pid_file)!r}).write_text(str(p.pid)); time.sleep(30)"),
                cwd=d, env=dict(os.environ), log_path=log_t, monitored_files=(log_t,),
                timeout_seconds=0.4, max_output_bytes=1024 * 1024, poll_interval_seconds=0.05, kill_grace_seconds=0.5,
            )
            res_t = exe.run(req_t)
            self.assertEqual(res_t.terminated_reason, "timeout")
            self.assertGreaterEqual(res_t.elapsed_seconds, 0.35)
            if pid_file.exists():
                child_pid = int(pid_file.read_text())
                time.sleep(0.1)
                with self.assertRaises(ProcessLookupError):
                    os.kill(child_pid, 0)

            # 2) Output byte limit stops runaway writer cleanly
            log_o = d / "out_lim.log"
            jsonl_o = d / "out_lim.jsonl"
            req_o = ExecutionRequest(
                argv=(sys.executable, "-c", f"import time; f=open({str(jsonl_o)!r},'ab');\nfor _ in range(200): f.write(b'x'*4096); f.flush(); time.sleep(0.02)"),
                cwd=d, env=dict(os.environ), log_path=log_o, monitored_files=(jsonl_o, log_o),
                timeout_seconds=10.0, max_output_bytes=16384, poll_interval_seconds=0.05, kill_grace_seconds=0.5,
            )
            res_o = exe.run(req_o)
            self.assertEqual(res_o.terminated_reason, "output_limit")
            self.assertGreater(res_o.output_bytes, 16384)

            # 3) Launch error returns launch_error
            req_l = ExecutionRequest(
                argv=(str(d / "no_such_binary_xyz"),),
                cwd=d, env=dict(os.environ), log_path=d / "launch.log", monitored_files=(d / "launch.log",),
                timeout_seconds=5.0, max_output_bytes=1024,
            )
            res_l = exe.run(req_l)
            self.assertEqual(res_l.terminated_reason, "launch_error")

    def test_04c_two_condition_partial_failure_resume_no_rerun_and_budget_hold(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "two_cond"
            fake_g = _fake_godot_info(tdir)
            plan_data = {
                "version": 2, "profile": "infra_queue_s4_v1", "source_sha": RUNNER_SOURCE_SHA,
                "conditions": [
                    {"id": "c1", "mode": "I4", "seed": 40401, "initial_day": 119, "updates": 8},
                    {"id": "c2", "mode": "I4", "seed": 40401, "initial_day": 119, "updates": 8},
                ],
                "max_runs": 2, "max_updates": 16, "timeout_seconds": 30, "max_output_bytes": 1024 * 1024,
            }
            p_v2 = validate_runner_plan_data(plan_data, allow_internal_conditions=True, max_runs_limit=2, max_updates_limit=16)

            def _handler_first(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                if "c1" in str(jsonl):
                    jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                    req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                    return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)
                req.log_path.write_text("partial", encoding="utf-8")
                return ExecutionResult(exit_code=-15, terminated_reason="timeout", elapsed_seconds=0.5, output_bytes=7)

            exe1 = FakeExecutor(_handler_first)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out, base_root=REPO, plan_override=p_v2)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, plan_override=p_v2, executor=exe1,
                godot_probe_fn=lambda: fake_g, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 3)
            self.assertEqual(r1["godot_runs"], 2)
            self.assertEqual(r1["budget"]["runs_reserved"], 2)
            self.assertEqual(r1["budget"]["updates_reserved"], 16)

            # Resume with SAME exhausted budget -> c1 reused (0 runs), c2 held_budget (3)
            exe2 = FakeExecutor(_handler_first)
            r_hold = execute_runner_command(
                "resume", S4_PLAN, out, base_root=REPO, plan_override=p_v2, executor=exe2,
                godot_probe_fn=lambda: fake_g, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r_hold["exit_code"], 3)
            self.assertEqual(r_hold["godot_runs"], 0)
            self.assertEqual(r_hold["reused_conditions"], 1)
            self.assertEqual(len(exe2.calls), 0)

            # Simulate explicit new budget permit (max_runs=3, max_updates=24) -> c1 reused (0), c2 runs as attempt_0002!
            p_v2_more = validate_runner_plan_data(
                {**plan_data, "max_runs": 3, "max_updates": 24},
                allow_internal_conditions=True, max_runs_limit=3, max_updates_limit=24,
            )
            write_atomic_json(out / "plan.json", {"plan_fingerprint": p_v2_more.fingerprint, "plan": p_v2_more.to_dict()})
            lg = load_ledger(out / "ledger.json")
            lg["plan_fingerprint"] = p_v2_more.fingerprint
            save_ledger(out / "ledger.json", lg)

            def _handler_ok(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe3 = FakeExecutor(_handler_ok)
            r_ok = execute_runner_command(
                "resume", S4_PLAN, out, base_root=REPO, plan_override=p_v2_more, executor=exe3,
                godot_probe_fn=lambda: fake_g, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r_ok["exit_code"], 0, r_ok)
            self.assertEqual(r_ok["godot_runs"], 1)
            self.assertEqual(r_ok["reused_conditions"], 1)
            self.assertEqual(r_ok["conditions"][1]["attempt_id"], "attempt_0002")

    def test_04d_and_b03_reuse_reaudit_and_corruption_without_godot_probe(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "reuse"
            fake_g = _fake_godot_info(tdir)
            probe_calls = [0]

            def _probe() -> GodotInfo:
                probe_calls[0] += 1
                return fake_g

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.2, output_bytes=200)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(r1["godot_runs"], 1)
            self.assertEqual(probe_calls[0], 1)

            # Reuse: 0 Godot runs AND 0 version probes!
            r2 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r2["exit_code"], 0)
            self.assertEqual(r2["godot_runs"], 0)
            self.assertEqual(r2["godot_version_probes"], 0)
            self.assertEqual(r2["reused_conditions"], 1)
            self.assertEqual(probe_calls[0], 1)

            # Audit version change -> re-audit ONLY (0 Godot runs, 0 probes!)
            r3 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                audit_def_version="et2-s4-audit-v2", run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r3["exit_code"], 0)
            self.assertEqual(r3["godot_runs"], 0)
            self.assertEqual(r3["godot_version_probes"], 0)
            self.assertEqual(r3["reaudited_conditions"], 1)

            # Corrupt audit_complete.json with invalid UTF-8 -> re-audit ONLY (0 Godot runs!)
            att_dir = out / r1["conditions"][0]["attempt_rel_dir"]
            (att_dir / "audit_complete.json").write_bytes(b"\xff\xfe\x80bad")
            r4 = execute_runner_command(
                "resume", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r4["exit_code"], 0)
            self.assertEqual(r4["godot_runs"], 0)
            self.assertEqual(r4["reaudited_conditions"], 1)

            # Corrupt raw JSONL -> does NOT reuse old OK, budget exhausted -> held (exit 3)
            (att_dir / "s4.jsonl").write_bytes(b"\xff\xfe\x80corrupt")
            r5 = execute_runner_command(
                "resume", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r5["exit_code"], 3)
            self.assertEqual(r5["godot_runs"], 0)

            # Corrupted ledger.json -> exit 2
            (out / "ledger.json").write_bytes(b"\xff\xfe\x80corrupt")
            r6 = execute_runner_command(
                "resume", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r6["exit_code"], 2)


class TestET2R1Fixes(unittest.TestCase):
    def test_r1_missing_ledger_and_budget_tamper_never_resurrect_budget(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "r1_budget"
            fake_g = _fake_godot_info(tdir)
            probe_calls = [0]

            def _probe() -> GodotInfo:
                probe_calls[0] += 1
                return fake_g

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)

            # Backup valid ledger for later scenarios
            orig_ledger_bytes = (out / "ledger.json").read_bytes()
            att_dir = out / r1["conditions"][0]["attempt_rel_dir"]
            orig_jsonl_bytes = (att_dir / "s4.jsonl").read_bytes()

            # Scenario A: delete ledger.json while raw evidence remains -> plan/run/resume ALL exit 3, 0 runs/probes
            (out / "ledger.json").unlink()
            for cmd in ("plan", "run", "resume"):
                res = execute_runner_command(
                    cmd, S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )
                self.assertEqual(res["exit_code"], 3, f"{cmd}: {res}")
                self.assertEqual(res["godot_runs"], 0)
                self.assertEqual(res["godot_version_probes"], 0)
            self.assertFalse((out / "ledger.json").exists())
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)

            # Scenario B: budget={} AND raw s4.jsonl missing -> run/resume exit 2, 0 runs/probes
            (att_dir / "s4.jsonl").unlink()
            lg_empty_b = json.loads(orig_ledger_bytes.decode("utf-8"))
            lg_empty_b["budget"] = {}
            write_atomic_json(out / "ledger.json", lg_empty_b)
            for cmd in ("run", "resume"):
                res = execute_runner_command(
                    cmd, S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )
                self.assertEqual(res["exit_code"], 2, f"{cmd}: {res}")
                self.assertEqual(res["godot_runs"], 0)
                self.assertEqual(res["godot_version_probes"], 0)
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)

            # Scenario C: invalid/inconsistent budgets -> all exit 2, 0 runs/probes
            (att_dir / "s4.jsonl").write_bytes(orig_jsonl_bytes)
            bad_budgets = [
                {"runs_reserved": False, "runs_launched": 1, "updates_reserved": 8, "updates_actual": 8},
                {"runs_reserved": 1, "runs_launched": 1, "updates_reserved": -1, "updates_actual": 8},
                {"runs_reserved": 0, "runs_launched": 0, "updates_reserved": 8, "updates_actual": 8},
                {"runs_reserved": 1, "runs_launched": 2, "updates_reserved": 8, "updates_actual": 8},
                {"runs_reserved": 1, "runs_launched": 1, "updates_reserved": 4, "updates_actual": 4},
            ]
            for idx, bb in enumerate(bad_budgets):
                with self.subTest(bad_budget=idx):
                    lg_bad = json.loads(orig_ledger_bytes.decode("utf-8"))
                    lg_bad["budget"] = bb
                    write_atomic_json(out / "ledger.json", lg_bad)
                    res = execute_runner_command(
                        "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                        run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                    )
                    self.assertEqual(res["exit_code"], 2, res)
                    self.assertEqual(res["godot_runs"], 0)
                    self.assertEqual(res["godot_version_probes"], 0)

            # Scenario D: ledger plan_fingerprint mismatch on run -> exit 3, 0 runs/probes
            lg_fp = json.loads(orig_ledger_bytes.decode("utf-8"))
            lg_fp["plan_fingerprint"] = "0" * 64
            write_atomic_json(out / "ledger.json", lg_fp)
            res_fp = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(res_fp["exit_code"], 3)
            self.assertEqual(res_fp["godot_runs"], 0)
            self.assertEqual(res_fp["godot_version_probes"], 0)

            # Scenario E: legitimate budget-0 reuse plan via read-only reuse_from (no ledger editing!)
            cfg_zero = _load_s4_dict()
            cfg_zero["max_runs"] = 0
            cfg_zero["max_updates"] = 0
            p0_file = _write_json(tdir / "p0.json", cfg_zero)
            write_atomic_json(out / "ledger.json", json.loads(orig_ledger_bytes.decode("utf-8")))
            out_zero = tdir / "r1_zero_reuse"
            self.assertEqual(
                execute_runner_command("plan", p0_file, out_zero, base_root=REPO, reuse_from=out)["exit_code"],
                0,
            )
            res_zero = execute_runner_command(
                "run", p0_file, out_zero, base_root=REPO, reuse_from=out, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(res_zero["exit_code"], 0, res_zero)
            self.assertEqual(res_zero["godot_runs"], 0)
            self.assertEqual(res_zero["godot_version_probes"], 0)
            self.assertEqual(res_zero["reused_conditions"], 1)

    def test_r1_audit_complete_missing_checks_hash_and_contradiction_detected(self) -> None:
        from tools.economy_test_lab.runner.ledger import verify_audit_complete

        adapter = get_adapter("infra_queue_s4_v1")
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "r1_audit"
            fake_g = _fake_godot_info(tdir)

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=lambda: fake_g,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)
            att_dir = out / r1["conditions"][0]["attempt_rel_dir"]
            ac_path = att_dir / "audit_complete.json"
            orig_ac = json.loads(ac_path.read_text(encoding="utf-8"))

            # Direct verification checks for empty checks, missing required check, and status contradictions
            tmp_ac_dir = tdir / "direct_ac"
            tmp_ac_dir.mkdir()
            def _direct_check(doc: dict) -> tuple[dict | None, str]:
                write_atomic_json(tmp_ac_dir / "audit_complete.json", doc)
                return verify_audit_complete(
                    tmp_ac_dir,
                    doc["audit_key"],
                    expected_exec_key=doc["execution_key"],
                    expected_audit_def_version=doc["audit_def_version"],
                    expected_file_sha256=file_sha256(tmp_ac_dir / "audit_complete.json"),
                    required_check_ids=adapter.required_check_ids,
                )

            d_empty = json.loads(json.dumps(orig_ac))
            d_empty["checks"] = []
            self.assertEqual(_direct_check(d_empty), (None, "missing_or_empty_audit_checks"))

            d_miss = json.loads(json.dumps(orig_ac))
            d_miss["checks"] = [c for c in d_miss["checks"] if c["check_id"] != "final_digest"]
            self.assertEqual(_direct_check(d_miss), (None, "missing_required_check:final_digest"))

            d_ok_ng = json.loads(json.dumps(orig_ac))
            d_ok_ng["status"] = "OK"
            d_ok_ng["checks"][0]["status"] = "NG"
            self.assertEqual(_direct_check(d_ok_ng), (None, "audit_status_ok_with_ng_check"))

            d_ng_ok = json.loads(json.dumps(orig_ac))
            d_ng_ok["status"] = "NG"
            self.assertEqual(_direct_check(d_ng_ok), (None, "audit_status_ng_without_ng_check"))

            # End-to-end: tamper audit_complete.json checks=[] -> must NOT reuse empty OK; re-audit restores 12 checks with 0 Godot runs!
            ac_path.write_text(json.dumps(d_empty, ensure_ascii=False), encoding="utf-8")
            r2 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=lambda: fake_g,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r2["exit_code"], 0)
            self.assertEqual(r2["godot_runs"], 0)
            self.assertEqual(r2["godot_version_probes"], 0)
            self.assertEqual(r2["reused_conditions"], 0)
            self.assertEqual(r2["reaudited_conditions"], 1)
            restored_checks = json.loads((out / "checks.json").read_text(encoding="utf-8"))["checks"]
            self.assertEqual(len(restored_checks), len(adapter.required_check_ids))

            # Legitimate NG attempt preserved on reuse, and fake-OK tamper restored back to NG on re-audit!
            out_ng = tdir / "r1_ng"
            def _ng_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines(final_digest="WRONG_DIGEST")) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe_ng = FakeExecutor(_ng_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out_ng, base_root=REPO)["exit_code"], 0)
            rn1 = execute_runner_command(
                "run", S4_PLAN, out_ng, base_root=REPO, executor=exe_ng, godot_probe_fn=lambda: fake_g,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rn1["exit_code"], 1)
            rn2 = execute_runner_command(
                "run", S4_PLAN, out_ng, base_root=REPO, executor=exe_ng, godot_probe_fn=lambda: fake_g,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rn2["exit_code"], 1)
            self.assertEqual(rn2["godot_runs"], 0)
            self.assertEqual(rn2["reused_conditions"], 1)

            # Tamper NG audit_complete.json into fake OK -> re-audit restores true NG (exit=1, 0 Godot runs)
            ng_att_dir = out_ng / rn1["conditions"][0]["attempt_rel_dir"]
            ng_ac = json.loads((ng_att_dir / "audit_complete.json").read_text(encoding="utf-8"))
            ng_ac["status"] = "OK"
            write_atomic_json(ng_att_dir / "audit_complete.json", ng_ac)
            rn3 = execute_runner_command(
                "run", S4_PLAN, out_ng, base_root=REPO, executor=exe_ng, godot_probe_fn=lambda: fake_g,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rn3["exit_code"], 1)
            self.assertEqual(rn3["godot_runs"], 0)
            self.assertEqual(rn3["reaudited_conditions"], 1)


def _snapshot_tree(root: Path) -> dict[str, tuple[str, int, int]]:
    snap: dict[str, tuple[str, int, int]] = {}
    for p in sorted(root.rglob("*")):
        if p.is_file():
            st = p.stat()
            snap[p.relative_to(root).as_posix()] = (file_sha256(p), st.st_size, st.st_mtime_ns)
    return snap


class TestET2R2Fixes(unittest.TestCase):
    def test_r2_b03a_budget_zero_reuse_via_readonly_source_and_public_cli(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out_orig = tdir / "orig"
            out_zero = tdir / "zero"
            out_zero_cli = tdir / "zero_cli"
            fake_g = _fake_godot_info(tdir)
            probe_calls = [0]

            def _probe() -> GodotInfo:
                probe_calls[0] += 1
                return fake_g

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out_orig, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out_orig, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)

            cfg_zero = _load_s4_dict()
            cfg_zero["max_runs"] = 0
            cfg_zero["max_updates"] = 0
            p0_file = _write_json(tdir / "p0.json", cfg_zero)

            # Same out_orig rejects different budget-0 plan (plan->2, run->3), even when plan.json alone is removed!
            self.assertEqual(execute_runner_command("plan", p0_file, out_orig, base_root=REPO)["exit_code"], 2)
            r_same = execute_runner_command(
                "run", p0_file, out_orig, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r_same["exit_code"], 3)
            self.assertEqual(r_same["godot_runs"], 0)
            self.assertEqual(r_same["godot_version_probes"], 0)

            orig_plan_bytes = (out_orig / "plan.json").read_bytes()
            (out_orig / "plan.json").unlink()
            res_replan_no_pf = execute_runner_command("plan", p0_file, out_orig, base_root=REPO)
            self.assertEqual(res_replan_no_pf["exit_code"], 2)
            self.assertFalse((out_orig / "plan.json").exists())
            (out_orig / "plan.json").write_bytes(orig_plan_bytes)

            # Snapshot original output dir to verify ZERO writes / locks / mtime changes
            orig_snap = _snapshot_tree(out_orig)

            # Separate output dir with --reuse-from: plan -> run -> resume (no manual ledger/plan edits!)
            rp = execute_runner_command("plan", p0_file, out_zero, base_root=REPO, reuse_from=out_orig)
            self.assertEqual(rp["exit_code"], 0, rp)
            self.assertEqual(rp["godot_runs"], 0)
            self.assertEqual(rp["godot_version_probes"], 0)
            self.assertEqual(rp["max_additional_runs"], 0)
            self.assertEqual(rp["max_additional_updates"], 0)
            self.assertTrue(rp["conditions"][0]["existing_candidate"].startswith("reusable_external"))

            rr = execute_runner_command(
                "run", p0_file, out_zero, base_root=REPO, reuse_from=out_orig,
                executor=exe, godot_probe_fn=_probe, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rr["exit_code"], 0, rr)
            self.assertEqual(rr["godot_runs"], 0)
            self.assertEqual(rr["godot_version_probes"], 0)
            self.assertEqual(rr["reused_conditions"], 1)
            self.assertEqual(rr["budget"], {"runs_reserved": 0, "runs_launched": 0, "updates_reserved": 0, "updates_actual": 0})

            rr2 = execute_runner_command(
                "resume", p0_file, out_zero, base_root=REPO, reuse_from=out_orig,
                executor=exe, godot_probe_fn=_probe, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rr2["exit_code"], 0, rr2)
            self.assertEqual(rr2["godot_runs"], 0)
            self.assertEqual(rr2["godot_version_probes"], 0)
            self.assertEqual(rr2["reused_conditions"], 1)
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)
            self.assertFalse((out_zero / "conditions").exists())
            self.assertEqual(load_ledger(out_zero / "ledger.json")["attempts"], [])
            self.assertTrue(load_ledger(out_zero / "ledger.json")["conditions"]["s4"]["reused_from_external"])
            self.assertEqual(_snapshot_tree(out_orig), orig_snap)

            # Read-only re-audit when audit_def_version differs MUST NOT write to out_orig
            out_zero_reaud = tdir / "zero_reaud"
            self.assertEqual(execute_runner_command("plan", p0_file, out_zero_reaud, base_root=REPO, reuse_from=out_orig)["exit_code"], 0)
            rra = execute_runner_command(
                "run", p0_file, out_zero_reaud, base_root=REPO, reuse_from=out_orig,
                audit_def_version="et2-s4-audit-v2",
                executor=exe, godot_probe_fn=_probe, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rra["exit_code"], 0, rra)
            self.assertEqual(rra["godot_runs"], 0)
            self.assertEqual(rra["godot_version_probes"], 0)
            self.assertEqual(rra["reaudited_conditions"], 1)
            self.assertEqual(_snapshot_tree(out_orig), orig_snap)

            # Tampered out_zero ledger (rolled back to empty while manifest.json exists) MUST hold with exit 3
            write_atomic_json(out_zero / "ledger.json", empty_ledger(rr["plan_fingerprint"], r1["source_sha"]))
            rz_bad = execute_runner_command(
                "run", p0_file, out_zero, base_root=REPO, reuse_from=out_orig,
                executor=exe, godot_probe_fn=_probe, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rz_bad["exit_code"], 3)
            self.assertEqual(rz_bad["godot_runs"], 0)

            # Public CLI subprocess end-to-end: plan + run + resume with --reuse-from (external_5d_audit=OK fixture)
            out_orig_ext = tdir / "orig_ext_ok"
            shutil.copytree(out_orig, out_orig_ext)
            ext_att_dir = out_orig_ext / r1["conditions"][0]["attempt_rel_dir"]
            ext_ac_path = ext_att_dir / "audit_complete.json"
            ext_ac = json.loads(ext_ac_path.read_text(encoding="utf-8"))
            for c in ext_ac["checks"]:
                if c["check_id"] == "external_5d_audit":
                    c["status"] = "OK"
                    c["actual"] = "EXTERNAL_5D_AUDIT_OK"
            write_atomic_json(ext_ac_path, ext_ac)
            ext_lg = load_ledger(out_orig_ext / "ledger.json")
            new_ac_sha = file_sha256(ext_ac_path)
            ext_lg["attempts"][0]["audit_complete_sha256"] = new_ac_sha
            ext_lg["conditions"]["s4"]["audit_complete_sha256"] = new_ac_sha
            save_ledger(out_orig_ext / "ledger.json", ext_lg)
            ext_snap = _snapshot_tree(out_orig_ext)

            cp_plan = _run_cli(["plan", "--plan", str(p0_file), "--out", str(out_zero_cli), "--reuse-from", str(out_orig_ext), "--json"])
            self.assertEqual(cp_plan.returncode, 0, cp_plan.stderr)
            j_plan = json.loads(cp_plan.stdout)
            self.assertEqual(j_plan["max_additional_runs"], 0)
            self.assertEqual(j_plan["godot_runs"], 0)
            self.assertEqual(j_plan["godot_version_probes"], 0)

            cp_run = _run_cli(["run", "--plan", str(p0_file), "--out", str(out_zero_cli), "--reuse-from", str(out_orig_ext), "--json"])
            self.assertEqual(cp_run.returncode, 0, cp_run.stderr)
            j_run = json.loads(cp_run.stdout)
            self.assertEqual(j_run["exit_code"], 0)
            self.assertEqual(j_run["reused_conditions"], 1)
            self.assertEqual(j_run["godot_runs"], 0)
            self.assertEqual(j_run["godot_version_probes"], 0)
            self.assertEqual(j_run["budget"]["runs_reserved"], 0)

            cp_res = _run_cli(["resume", "--plan", str(p0_file), "--out", str(out_zero_cli), "--reuse-from", str(out_orig_ext), "--json"])
            self.assertEqual(cp_res.returncode, 0, cp_res.stderr)
            j_res = json.loads(cp_res.stdout)
            self.assertEqual(j_res["exit_code"], 0)
            self.assertEqual(j_res["reused_conditions"], 1)
            self.assertEqual(j_res["godot_runs"], 0)
            self.assertEqual(j_res["godot_version_probes"], 0)
            self.assertEqual(_snapshot_tree(out_orig_ext), ext_snap)

            # Invalid --reuse-from checks via CLI (same dir=2, missing=3, symlink=2, v1 plan=2)
            self.assertEqual(_run_cli(["plan", "--plan", str(p0_file), "--out", str(out_orig_ext), "--reuse-from", str(out_orig_ext), "--json"]).returncode, 2)
            self.assertEqual(_run_cli(["plan", "--plan", str(p0_file), "--out", str(tdir / "miss_out"), "--reuse-from", str(tdir / "no_such_dir"), "--json"]).returncode, 3)
            sym_src = tdir / "sym_src"
            sym_src.symlink_to(out_orig_ext)
            self.assertEqual(_run_cli(["plan", "--plan", str(p0_file), "--out", str(tdir / "sym_out"), "--reuse-from", str(sym_src), "--json"]).returncode, 2)
            self.assertEqual(_run_cli(["plan", "--plan", str(ET1_PLAN), "--out", str(tdir / "v1_rf"), "--reuse-from", str(out_orig_ext), "--json"]).returncode, 2)

            # External NG evidence preserved (exit=1, reused=1, 0 runs/probes)
            out_ng = tdir / "orig_ng"
            def _ng_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines(final_digest="WRONG_DIGEST")) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe_ng = FakeExecutor(_ng_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out_ng, base_root=REPO)["exit_code"], 0)
            self.assertEqual(
                execute_runner_command(
                    "run", S4_PLAN, out_ng, base_root=REPO, executor=exe_ng, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )["exit_code"],
                1,
            )
            out_ng_zero = tdir / "ng_zero"
            self.assertEqual(execute_runner_command("plan", p0_file, out_ng_zero, base_root=REPO, reuse_from=out_ng)["exit_code"], 0)
            rng_z = execute_runner_command(
                "run", p0_file, out_ng_zero, base_root=REPO, reuse_from=out_ng,
                executor=exe, godot_probe_fn=_probe, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(rng_z["exit_code"], 1)
            self.assertEqual(rng_z["reused_conditions"], 1)
            self.assertEqual(rng_z["godot_runs"], 0)
            self.assertEqual(rng_z["godot_version_probes"], 0)

    def test_r2_b04b_rolled_back_ledger_holds_without_budget_resurrection(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out = tdir / "rollback"
            fake_g = _fake_godot_info(tdir)
            probe_calls = [0]

            def _probe() -> GodotInfo:
                probe_calls[0] += 1
                return fake_g

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)

            # Roll back ledger.json ONLY to empty_ledger with SAME plan_fingerprint and SAME source_sha
            orig_ledger = load_ledger(out / "ledger.json")
            rolled_back = empty_ledger(orig_ledger["plan_fingerprint"], orig_ledger["source_sha"])
            write_atomic_json(out / "ledger.json", rolled_back)
            snap_before = _snapshot_tree(out)

            for cmd in ("plan", "run", "resume"):
                res = execute_runner_command(
                    cmd, S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )
                self.assertEqual(res["exit_code"], 3, f"{cmd}: {res}")
                self.assertEqual(res["godot_runs"], 0)
                self.assertEqual(res["godot_version_probes"], 0)

            # Evidence preserved, zero additional runs/probes
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)
            self.assertEqual(_snapshot_tree(out), snap_before)

            # Also test empty_ledger when conditions/ is deleted but manifest.json/checks.json remain -> exit 3
            shutil.rmtree(out / "conditions")
            for cmd in ("plan", "run", "resume"):
                res = execute_runner_command(
                    cmd, S4_PLAN, out, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )
                self.assertEqual(res["exit_code"], 3, f"reports_only_{cmd}: {res}")
                self.assertEqual(res["godot_runs"], 0)
                self.assertEqual(res["godot_version_probes"], 0)

            # Partial rollback (2-condition plan: c1 & c2 on disk, ledger only has c1) -> exit 3, 0 runs/probes
            out2 = tdir / "partial_rollback"
            plan_data = {
                "version": 2, "profile": "infra_queue_s4_v1", "source_sha": RUNNER_SOURCE_SHA,
                "conditions": [
                    {"id": "c1", "mode": "I4", "seed": 40401, "initial_day": 119, "updates": 8},
                    {"id": "c2", "mode": "I4", "seed": 40401, "initial_day": 119, "updates": 8},
                ],
                "max_runs": 2, "max_updates": 16, "timeout_seconds": 30, "max_output_bytes": 1024 * 1024,
            }
            p2 = validate_runner_plan_data(plan_data, allow_internal_conditions=True, max_runs_limit=2, max_updates_limit=16)
            exe2 = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out2, base_root=REPO, plan_override=p2)["exit_code"], 0)
            self.assertEqual(
                execute_runner_command(
                    "run", S4_PLAN, out2, base_root=REPO, plan_override=p2, executor=exe2, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )["exit_code"],
                0,
            )
            self.assertEqual(len(exe2.calls), 2)
            p_before = probe_calls[0]
            lg2 = load_ledger(out2 / "ledger.json")
            lg2["attempts"] = [a for a in lg2["attempts"] if a["condition_id"] == "c1"]
            lg2["conditions"] = {"c1": lg2["conditions"]["c1"]}
            lg2["budget"] = {"runs_reserved": 1, "runs_launched": 1, "updates_reserved": 8, "updates_actual": 8}
            write_atomic_json(out2 / "ledger.json", lg2)
            snap2 = _snapshot_tree(out2)
            for cmd in ("plan", "run", "resume"):
                res2 = execute_runner_command(
                    cmd, S4_PLAN, out2, base_root=REPO, plan_override=p2, executor=exe2, godot_probe_fn=_probe,
                    run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
                )
                self.assertEqual(res2["exit_code"], 3, f"partial_{cmd}: {res2}")
                self.assertEqual(res2["godot_runs"], 0)
                self.assertEqual(res2["godot_version_probes"], 0)
            self.assertEqual(len(exe2.calls), 2)
            self.assertEqual(probe_calls[0], p_before)
            self.assertEqual(_snapshot_tree(out2), snap2)

            # Invalid attempt_rel_dir traversal rejected by load_ledger (exit 2)
            lg_bad_rel = load_ledger(out2 / "ledger.json")
            lg_bad_rel["attempts"][0]["attempt_rel_dir"] = "conditions/c1/attempts/../../evil"
            write_atomic_json(out2 / "ledger.json", lg_bad_rel)
            res_bad = execute_runner_command(
                "run", S4_PLAN, out2, base_root=REPO, plan_override=p2, executor=exe2, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(res_bad["exit_code"], 2)


def _snapshot_entries_with_dirs(root: Path) -> dict[str, tuple[str, str, int, int]]:
    """Capture both files and directories (including empty dirs) to detect any stray mkdir or lock touch."""
    snap: dict[str, tuple[str, str, int, int]] = {}
    root_st = root.stat()
    snap["."] = ("dir", "", 0, root_st.st_mtime_ns)
    for p in sorted(root.rglob("*")):
        rel = p.relative_to(root).as_posix()
        st = p.stat()
        if p.is_dir():
            snap[rel] = ("dir", "", 0, st.st_mtime_ns)
        elif p.is_file():
            snap[rel] = ("file", file_sha256(p), st.st_size, st.st_mtime_ns)
    return snap


class TestET2R3Fixes(unittest.TestCase):
    def test_r3_overlap_reuse_from_rejected_before_mkdir_or_lock(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out_orig = tdir / "orig"
            fake_g = _fake_godot_info(tdir)

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out_orig, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out_orig, base_root=REPO, executor=exe, godot_probe_fn=lambda: fake_g,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)

            cfg_zero = _load_s4_dict()
            cfg_zero["max_runs"] = 0
            cfg_zero["max_updates"] = 0
            p0_file = _write_json(tdir / "p0.json", cfg_zero)

            snap_before = _snapshot_entries_with_dirs(out_orig)
            nested_out = out_orig / "new"

            # Nested child --out <src>/new --reuse-from <src> -> exit 2, NO mkdir, tree completely unchanged!
            for cmd in ("plan", "run", "resume"):
                res = execute_runner_command(cmd, p0_file, nested_out, base_root=REPO, reuse_from=out_orig)
                self.assertEqual(res["exit_code"], 2, f"nested_{cmd}: {res}")
                self.assertFalse(nested_out.exists(), f"stray dir created for nested {cmd}")
            self.assertEqual(_snapshot_entries_with_dirs(out_orig), snap_before)

            # Same path --out <src> --reuse-from <src> -> exit 2, NO lock ops, tree completely unchanged!
            for cmd in ("plan", "run", "resume"):
                res = execute_runner_command(cmd, p0_file, out_orig, base_root=REPO, reuse_from=out_orig)
                self.assertEqual(res["exit_code"], 2, f"same_{cmd}: {res}")
            self.assertEqual(_snapshot_entries_with_dirs(out_orig), snap_before)

            # CLI subprocess check for nested path rejection
            cp = _run_cli(["plan", "--plan", str(p0_file), "--out", str(nested_out), "--reuse-from", str(out_orig), "--json"])
            self.assertEqual(cp.returncode, 2)
            self.assertFalse(nested_out.exists())
            self.assertEqual(_snapshot_entries_with_dirs(out_orig), snap_before)

    def test_r3_held_budget_then_resume_with_reuse_from_recovers(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            out_orig = tdir / "orig"
            out_zero = tdir / "zero"
            out_zero_cli = tdir / "zero_cli"
            fake_g = _fake_godot_info(tdir)
            probe_calls = [0]

            def _probe() -> GodotInfo:
                probe_calls[0] += 1
                return fake_g

            def _ok_exec(req: ExecutionRequest) -> ExecutionResult:
                jsonl = req.monitored_files[0]
                jsonl.write_text("\n".join(_make_valid_s4_jsonl_lines()) + "\n", encoding="utf-8")
                req.log_path.write_text(_make_valid_s4_log(), encoding="utf-8")
                return ExecutionResult(exit_code=0, terminated_reason="completed", elapsed_seconds=0.1, output_bytes=100)

            exe = FakeExecutor(_ok_exec)
            self.assertEqual(execute_runner_command("plan", S4_PLAN, out_orig, base_root=REPO)["exit_code"], 0)
            r1 = execute_runner_command(
                "run", S4_PLAN, out_orig, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r1["exit_code"], 0)
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)

            cfg_zero = _load_s4_dict()
            cfg_zero["max_runs"] = 0
            cfg_zero["max_updates"] = 0
            p0_file = _write_json(tdir / "p0.json", cfg_zero)

            orig_snap = _snapshot_entries_with_dirs(out_orig)

            # 1) plan -> run WITHOUT --reuse-from -> exit 3 (held_budget, 0 runs/probes)
            self.assertEqual(execute_runner_command("plan", p0_file, out_zero, base_root=REPO)["exit_code"], 0)
            r_hold = execute_runner_command(
                "run", p0_file, out_zero, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r_hold["exit_code"], 3, r_hold)
            self.assertEqual(r_hold["godot_runs"], 0)
            self.assertEqual(r_hold["godot_version_probes"], 0)
            self.assertEqual(r_hold["conditions"][0]["action"], "held_budget")
            lg_hold = load_ledger(out_zero / "ledger.json")
            self.assertEqual(lg_hold["attempts"], [])
            self.assertTrue(lg_hold["conditions"]["s4"]["no_launch_hold"])
            self.assertEqual(lg_hold["conditions"]["s4"]["status"], "held_budget")

            # 2) resume on SAME out_zero WITH valid --reuse-from -> exit 0, reused=1, 0 runs/probes, orig untouched!
            r_rec = execute_runner_command(
                "resume", p0_file, out_zero, base_root=REPO, reuse_from=out_orig,
                executor=exe, godot_probe_fn=_probe, run_external_5d_audit=False,
                export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r_rec["exit_code"], 0, r_rec)
            self.assertEqual(r_rec["reused_conditions"], 1)
            self.assertEqual(r_rec["godot_runs"], 0)
            self.assertEqual(r_rec["godot_version_probes"], 0)
            self.assertEqual(r_rec["budget"], {"runs_reserved": 0, "runs_launched": 0, "updates_reserved": 0, "updates_actual": 0})
            self.assertEqual(len(exe.calls), 1)
            self.assertEqual(probe_calls[0], 1)
            self.assertEqual(_snapshot_entries_with_dirs(out_orig), orig_snap)

            # 3) Public CLI subprocess flow: plan -> run (no --reuse-from, exit 3) -> resume (with --reuse-from, exit 0)
            out_orig_ext = tdir / "orig_ext_ok"
            shutil.copytree(out_orig, out_orig_ext)
            ext_ac_path = out_orig_ext / r1["conditions"][0]["attempt_rel_dir"] / "audit_complete.json"
            ext_ac = json.loads(ext_ac_path.read_text(encoding="utf-8"))
            for c in ext_ac["checks"]:
                if c["check_id"] == "external_5d_audit":
                    c["status"] = "OK"
                    c["actual"] = "EXTERNAL_5D_AUDIT_OK"
            write_atomic_json(ext_ac_path, ext_ac)
            ext_lg = load_ledger(out_orig_ext / "ledger.json")
            new_ac_sha = file_sha256(ext_ac_path)
            ext_lg["attempts"][0]["audit_complete_sha256"] = new_ac_sha
            ext_lg["conditions"]["s4"]["audit_complete_sha256"] = new_ac_sha
            save_ledger(out_orig_ext / "ledger.json", ext_lg)
            ext_snap = _snapshot_entries_with_dirs(out_orig_ext)

            self.assertEqual(_run_cli(["plan", "--plan", str(p0_file), "--out", str(out_zero_cli), "--json"]).returncode, 0)
            cp_hold = _run_cli(["run", "--plan", str(p0_file), "--out", str(out_zero_cli), "--json"])
            self.assertEqual(cp_hold.returncode, 3, cp_hold.stderr)
            j_hold = json.loads(cp_hold.stdout)
            self.assertEqual(j_hold["godot_runs"], 0)
            self.assertEqual(j_hold["godot_version_probes"], 0)

            cp_rec = _run_cli(["resume", "--plan", str(p0_file), "--out", str(out_zero_cli), "--reuse-from", str(out_orig_ext), "--json"])
            self.assertEqual(cp_rec.returncode, 0, cp_rec.stderr)
            j_rec = json.loads(cp_rec.stdout)
            self.assertEqual(j_rec["exit_code"], 0)
            self.assertEqual(j_rec["reused_conditions"], 1)
            self.assertEqual(j_rec["godot_runs"], 0)
            self.assertEqual(j_rec["godot_version_probes"], 0)
            self.assertEqual(_snapshot_entries_with_dirs(out_orig_ext), ext_snap)

            # 4) Forged no_launch_hold ledger over a real manifest.json (godot_runs=1) MUST still be rejected with exit 3!
            out_forge = tdir / "forge"
            shutil.copytree(out_orig, out_forge)
            shutil.rmtree(out_forge / "conditions")
            forged = empty_ledger(r1["plan_fingerprint"], r1["source_sha"])
            forged["conditions"]["s4"] = {
                "latest_attempt_id": None,
                "status": "held_budget",
                "execution_key": None,
                "audit_key": None,
                "audit_complete_sha256": None,
                "no_launch_hold": True,
            }
            write_atomic_json(out_forge / "ledger.json", forged)
            r_forge = execute_runner_command(
                "resume", S4_PLAN, out_forge, base_root=REPO, executor=exe, godot_probe_fn=_probe,
                run_external_5d_audit=False, export_commit_fn=_ok_export, class_cache_fn=_ok_cache,
            )
            self.assertEqual(r_forge["exit_code"], 3)
            self.assertEqual(r_forge["godot_runs"], 0)
            self.assertEqual(r_forge["godot_version_probes"], 0)


if __name__ == "__main__":
    unittest.main()
