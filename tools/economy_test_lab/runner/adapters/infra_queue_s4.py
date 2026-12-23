"""Adapter for #104 MR-5b-2e-1a-5d short I4 run (s4: Day 119 -> 127, 8 updates)."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

from ...checks import make_check
from ..constants import (
    RUNNER_AUDIT_DEF_VERSION,
    RUNNER_EXPECTED_GODOT_VERSION,
    RUNNER_OBSERVATION_SCHEMA,
    S4_AUDIT_MODULE,
    S4_BASE_ARGS,
    S4_EXPECTED_FINAL_DIGEST,
    S4_EXPECTED_FOOTER,
    S4_EXPECTED_GEO,
    S4_EXPECTED_MASTER_FP,
    S4_EXPECTED_QUEUE,
    S4_SCRIPT_REL,
)
from ..plan import RunnerCondition


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for k, v in pairs:
        if k in obj:
            raise ValueError(f"duplicate_key:{k}")
        obj[k] = v
    return obj


def _reject_constant(token: str) -> Any:
    raise ValueError(f"non_finite:{token}")


def _loads_strict_json(line: str) -> Any:
    return json.loads(
        line,
        object_pairs_hook=_strict_object_pairs_hook,
        parse_constant=_reject_constant,
    )


class InfraQueueS4Adapter:
    """Isolated 5d s4 adapter matching gom_c02c_mr5b2e1a5d_infra_queue_run.sh verbatim."""

    adapter_id = "infra_queue_s4_v1"
    runner_script = S4_SCRIPT_REL
    observation_schema = RUNNER_OBSERVATION_SCHEMA
    audit_def_version = RUNNER_AUDIT_DEF_VERSION
    required_check_ids = (
        "exec_status",
        "log_integrity",
        "log_godot_version",
        "log_pass_line",
        "log_no_error",
        "jsonl_integrity",
        "jsonl_record_structure",
        "header_contract",
        "daily_sequence",
        "footer_contract",
        "final_digest",
        "external_5d_audit",
    )

    def argv_template(self, condition: RunnerCondition) -> tuple[str, ...]:
        mode_flag = f"--mr5b2e1a5d={condition.mode.lower()}"
        return (
            "--headless",
            "--script",
            self.runner_script,
            "--",
            "<JSONL_PATH>",
            str(condition.updates),
            *S4_BASE_ARGS,
            mode_flag,
        )

    def build_argv(self, godot_bin: str, jsonl_path: Path, condition: RunnerCondition) -> tuple[str, ...]:
        mode_flag = f"--mr5b2e1a5d={condition.mode.lower()}"
        return (
            godot_bin,
            "--headless",
            "--script",
            self.runner_script,
            "--",
            str(jsonl_path),
            str(condition.updates),
            *S4_BASE_ARGS,
            mode_flag,
        )

    def audit_attempt(
        self,
        *,
        attempt_dir: Path,
        condition: RunnerCondition,
        jsonl_path: Path,
        log_path: Path,
        exec_exit_code: int | None,
        terminated_reason: str,
        expected_godot_version: str = RUNNER_EXPECTED_GODOT_VERSION,
        project_dir: Path | None = None,
        run_external_5d_audit: bool = False,
    ) -> dict[str, Any]:
        """Run full B02b/B04a checks strictly without mutating raw files."""
        checks: list[dict[str, Any]] = []
        observed: dict[str, Any] = {
            "final_day": None,
            "final_rng": None,
            "final_digest": None,
            "observed_queue": None,
            "master_fingerprint": None,
            "geo": None,
            "record_count": 0,
            "days_present": [],
            "updates_actual": None,
            "pass_line_count": 0,
            "error_line_count": 0,
            "godot_version_found": False,
        }

        end_day = condition.initial_day + condition.updates
        expected_pass = f"autonomy PASS {end_day}"
        expected_days = list(range(condition.initial_day + 1, end_day + 1))
        expected_record_count = condition.updates + 2  # header + daily rows + footer

        # 1. Execution status
        if terminated_reason == "completed" and exec_exit_code == 0:
            checks.append(make_check(
                "exec_status", condition.id, "OK",
                expected="exit_code=0, terminated_reason=completed",
                actual=f"exit_code={exec_exit_code}, terminated_reason={terminated_reason}",
                count=1, ng_count=0,
            ))
        elif terminated_reason in ("timeout", "output_limit", "interrupted"):
            checks.append(make_check(
                "exec_status", condition.id, "未実施",
                expected="exit_code=0, terminated_reason=completed",
                actual=f"exit_code={exec_exit_code}, terminated_reason={terminated_reason}",
                count=1, ng_count=0,
                first_diff={"reason": terminated_reason},
                examples=[{"reason": terminated_reason}],
                notes="実行打切り／中断のため未完扱い（終了値3）",
            ))
        else:
            checks.append(make_check(
                "exec_status", condition.id, "NG",
                expected="exit_code=0, terminated_reason=completed",
                actual=f"exit_code={exec_exit_code}, terminated_reason={terminated_reason}",
                count=1, ng_count=1,
                first_diff={"exit_code": exec_exit_code, "terminated_reason": terminated_reason},
                examples=[{"exit_code": exec_exit_code, "terminated_reason": terminated_reason}],
            ))

        # 2. Log checks
        if not log_path.is_file():
            checks.append(make_check(
                "log_integrity", condition.id, "NG",
                expected="readable UTF-8 log file", actual="missing", count=1, ng_count=1,
                first_diff={"file": log_path.name, "reason": "missing"},
                examples=[{"file": log_path.name, "reason": "missing"}],
            ))
        else:
            try:
                log_text = log_path.read_bytes().decode("utf-8")
            except (OSError, UnicodeDecodeError) as exc:
                checks.append(make_check(
                    "log_integrity", condition.id, "NG",
                    expected="readable UTF-8 log file", actual=f"decode_error:{exc}", count=1, ng_count=1,
                    first_diff={"file": log_path.name, "reason": "utf8_decode_error"},
                    examples=[{"file": log_path.name, "reason": "utf8_decode_error"}],
                ))
            else:
                checks.append(make_check(
                    "log_integrity", condition.id, "OK",
                    expected="readable UTF-8 log file", actual=f"bytes={len(log_text.encode('utf-8'))}",
                    count=1, ng_count=0,
                ))
                log_lines = log_text.splitlines()
                ver_ok = expected_godot_version in log_text
                observed["godot_version_found"] = ver_ok
                checks.append(make_check(
                    "log_godot_version", condition.id, "OK" if ver_ok else "NG",
                    expected=expected_godot_version,
                    actual="found" if ver_ok else "missing",
                    count=1, ng_count=0 if ver_ok else 1,
                    first_diff=None if ver_ok else {"file": log_path.name, "reason": "missing_godot_version"},
                    examples=[] if ver_ok else [{"file": log_path.name, "reason": "missing_godot_version"}],
                ))

                pass_lines = [
                    (i + 1, ln) for i, ln in enumerate(log_lines) if expected_pass in ln
                ]
                wrong_pass_lines = [
                    (i + 1, ln) for i, ln in enumerate(log_lines)
                    if "autonomy PASS " in ln and expected_pass not in ln
                ]
                observed["pass_line_count"] = len(pass_lines)
                if len(pass_lines) == 1 and not wrong_pass_lines:
                    checks.append(make_check(
                        "log_pass_line", condition.id, "OK",
                        expected=f"exact 1 line matching '{expected_pass}'",
                        actual=f"count=1 (line {pass_lines[0][0]})",
                        count=1, ng_count=0,
                    ))
                else:
                    ex: list[dict[str, Any]] = []
                    if len(pass_lines) == 0:
                        ex.append({"file": log_path.name, "reason": "missing_pass_line", "expected": expected_pass})
                    elif len(pass_lines) > 1:
                        ex.append({"file": log_path.name, "reason": "duplicate_pass_line", "count": len(pass_lines), "lines": [p[0] for p in pass_lines]})
                    for ln_no, ln_txt in wrong_pass_lines[:3]:
                        ex.append({"file": log_path.name, "line": ln_no, "reason": "wrong_pass_day", "text": ln_txt[:120]})
                    checks.append(make_check(
                        "log_pass_line", condition.id, "NG",
                        expected=f"exact 1 line matching '{expected_pass}'",
                        actual=f"match_count={len(pass_lines)}, wrong_day_count={len(wrong_pass_lines)}",
                        count=1, ng_count=len(ex),
                        first_diff=ex[0], examples=ex,
                    ))

                err_lines = [(i + 1, ln) for i, ln in enumerate(log_lines) if "ERROR" in ln]
                observed["error_line_count"] = len(err_lines)
                if not err_lines:
                    checks.append(make_check(
                        "log_no_error", condition.id, "OK",
                        expected="0 ERROR lines", actual="0 ERROR lines",
                        count=len(log_lines), ng_count=0,
                    ))
                else:
                    ex_err = [{"file": log_path.name, "line": ln_no, "text": ln_txt[:140]} for ln_no, ln_txt in err_lines]
                    checks.append(make_check(
                        "log_no_error", condition.id, "NG",
                        expected="0 ERROR lines", actual=f"{len(err_lines)} ERROR line(s)",
                        count=len(log_lines), ng_count=len(err_lines),
                        first_diff=ex_err[0], examples=ex_err,
                    ))

        # 3. JSONL parsing & structural checks
        records: list[tuple[int, dict[str, Any]]] = []
        jsonl_ok = False
        if not jsonl_path.is_file():
            checks.append(make_check(
                "jsonl_integrity", condition.id, "NG",
                expected="readable strict UTF-8 JSONL", actual="missing", count=1, ng_count=1,
                first_diff={"file": jsonl_path.name, "reason": "missing"},
                examples=[{"file": jsonl_path.name, "reason": "missing"}],
            ))
        else:
            try:
                raw_text = jsonl_path.read_bytes().decode("utf-8")
            except (OSError, UnicodeDecodeError) as exc:
                checks.append(make_check(
                    "jsonl_integrity", condition.id, "NG",
                    expected="readable strict UTF-8 JSONL", actual=f"utf8_decode_error:{exc}", count=1, ng_count=1,
                    first_diff={"file": jsonl_path.name, "reason": "utf8_decode_error"},
                    examples=[{"file": jsonl_path.name, "reason": "utf8_decode_error"}],
                ))
            else:
                parse_errs: list[dict[str, Any]] = []
                raw_lines = raw_text.splitlines()
                if not raw_lines:
                    parse_errs.append({"file": jsonl_path.name, "reason": "empty_jsonl"})
                for idx, ln in enumerate(raw_lines, start=1):
                    if ln.strip() == "":
                        parse_errs.append({"file": jsonl_path.name, "line": idx, "reason": "blank_line"})
                        continue
                    try:
                        obj = _loads_strict_json(ln)
                    except (json.JSONDecodeError, ValueError) as exc:
                        parse_errs.append({"file": jsonl_path.name, "line": idx, "reason": f"invalid_json:{exc}"})
                        continue
                    if not isinstance(obj, dict):
                        parse_errs.append({"file": jsonl_path.name, "line": idx, "reason": "record_not_object"})
                        continue
                    records.append((idx, obj))
                observed["record_count"] = len(records)
                if parse_errs:
                    checks.append(make_check(
                        "jsonl_integrity", condition.id, "NG",
                        expected="strict finite JSON object per line (no blank/dup keys/NaN)",
                        actual=f"{len(parse_errs)} error(s)",
                        count=len(raw_lines), ng_count=len(parse_errs),
                        first_diff=parse_errs[0], examples=parse_errs,
                    ))
                else:
                    jsonl_ok = True
                    checks.append(make_check(
                        "jsonl_integrity", condition.id, "OK",
                        expected="strict finite JSON object per line",
                        actual=f"records={len(records)}", count=len(records), ng_count=0,
                    ))

        if jsonl_ok and records:
            header = records[0][1]
            footer_candidates = [(ln, obj) for ln, obj in records if "complete" in obj]
            rec_errs: list[dict[str, Any]] = []

            if len(footer_candidates) == 0:
                rec_errs.append({"file": jsonl_path.name, "reason": "missing_footer"})
            elif len(footer_candidates) > 1:
                rec_errs.append({
                    "file": jsonl_path.name,
                    "reason": "duplicate_footer",
                    "lines": [ln for ln, _ in footer_candidates],
                })
            else:
                f_line, _ = footer_candidates[0]
                if f_line != records[-1][0]:
                    rec_errs.append({
                        "file": jsonl_path.name,
                        "line": f_line,
                        "reason": "trailing_data_after_footer",
                        "last_line": records[-1][0],
                    })

            if len(records) != expected_record_count:
                rec_errs.append({
                    "file": jsonl_path.name,
                    "reason": "record_count_mismatch",
                    "expected": expected_record_count,
                    "actual": len(records),
                })

            if rec_errs:
                checks.append(make_check(
                    "jsonl_record_structure", condition.id, "NG",
                    expected=f"{expected_record_count} records: header + {condition.updates} days + single trailing footer",
                    actual=f"{len(rec_errs)} issue(s) (records={len(records)})",
                    count=len(records), ng_count=len(rec_errs),
                    first_diff=rec_errs[0], examples=rec_errs,
                ))
            else:
                checks.append(make_check(
                    "jsonl_record_structure", condition.id, "OK",
                    expected=f"{expected_record_count} records: header + {condition.updates} days + single trailing footer",
                    actual=f"records={len(records)}", count=len(records), ng_count=0,
                ))

            # Header contract check
            hdr_errs: list[dict[str, Any]] = []
            initial = header.get("initial")
            if header.get("seed") != condition.seed:
                hdr_errs.append({"field": "seed", "expected": condition.seed, "actual": header.get("seed")})
            if header.get("scale") != "infra8":
                hdr_errs.append({"field": "scale", "expected": "infra8", "actual": header.get("scale")})
            if not isinstance(initial, dict):
                hdr_errs.append({"field": "initial", "expected": "dict", "actual": type(initial).__name__})
            else:
                if initial.get("day") != condition.initial_day:
                    hdr_errs.append({"field": "initial.day", "expected": condition.initial_day, "actual": initial.get("day")})
                if initial.get("bg"):
                    hdr_errs.append({"field": "initial.bg", "expected": "empty", "actual": f"len={len(initial.get('bg'))}"})
                launch = initial.get("launch")
                queue = launch.get("queue") if isinstance(launch, dict) else None
                observed["observed_queue"] = queue
                if queue != S4_EXPECTED_QUEUE:
                    hdr_errs.append({"field": "initial.launch.queue", "expected": S4_EXPECTED_QUEUE, "actual": queue})

            master = header.get("master")
            m_fp = master.get("fingerprint") if isinstance(master, dict) else None
            observed["master_fingerprint"] = m_fp
            if m_fp != S4_EXPECTED_MASTER_FP:
                hdr_errs.append({"field": "master.fingerprint", "expected": S4_EXPECTED_MASTER_FP, "actual": m_fp})

            geo = header.get("geo")
            observed["geo"] = geo
            if geo != S4_EXPECTED_GEO:
                hdr_errs.append({"field": "geo", "expected": S4_EXPECTED_GEO, "actual": geo})

            if hdr_errs:
                checks.append(make_check(
                    "header_contract", condition.id, "NG",
                    expected="seed/scale/initial/queue/master.fingerprint/geo match #104 s4",
                    actual=f"{len(hdr_errs)} mismatch(es)",
                    count=1, ng_count=len(hdr_errs),
                    first_diff=hdr_errs[0], examples=hdr_errs,
                ))
            else:
                checks.append(make_check(
                    "header_contract", condition.id, "OK",
                    expected="seed/scale/initial/queue/master.fingerprint/geo match #104 s4",
                    actual="matched", count=1, ng_count=0,
                ))

            # Daily sequence (exclude header and any footer lines)
            daily_records = [(ln, obj) for ln, obj in records[1:] if "complete" not in obj]
            days_present = [obj.get("day") for _, obj in daily_records]
            observed["days_present"] = days_present
            observed["updates_actual"] = len(daily_records)
            day_errs: list[dict[str, Any]] = []
            seen_days: set[int] = set()
            for ln, obj in daily_records:
                d = obj.get("day")
                if isinstance(d, bool) or not isinstance(d, int):
                    day_errs.append({"line": ln, "reason": "invalid_day_type", "value": d})
                    continue
                if d in seen_days:
                    day_errs.append({"line": ln, "day": d, "reason": "duplicate_day"})
                seen_days.add(d)
            if days_present != expected_days:
                missing_d = [d for d in expected_days if d not in seen_days]
                extra_d = [d for d in days_present if d not in expected_days]
                if missing_d:
                    day_errs.append({"reason": "missing_days", "days": missing_d})
                if extra_d:
                    day_errs.append({"reason": "unexpected_days", "days": extra_d})
                if not missing_d and not extra_d:
                    day_errs.append({"reason": "out_of_order_days", "actual": days_present})

            if day_errs:
                checks.append(make_check(
                    "daily_sequence", condition.id, "NG",
                    expected=f"days {expected_days[0]}..{expected_days[-1]} strictly once in order",
                    actual=f"{len(day_errs)} issue(s)",
                    count=len(expected_days), ng_count=len(day_errs),
                    first_diff=day_errs[0], examples=day_errs,
                ))
            else:
                checks.append(make_check(
                    "daily_sequence", condition.id, "OK",
                    expected=f"days {expected_days[0]}..{expected_days[-1]} strictly once in order",
                    actual=f"count={len(days_present)}", count=len(expected_days), ng_count=0,
                ))

            # Footer contract
            if len(footer_candidates) == 1:
                footer = footer_candidates[0][1]
                observed["final_day"] = footer.get("day")
                observed["final_rng"] = footer.get("rng")
                if footer == S4_EXPECTED_FOOTER:
                    checks.append(make_check(
                        "footer_contract", condition.id, "OK",
                        expected=S4_EXPECTED_FOOTER, actual=footer, count=1, ng_count=0,
                    ))
                else:
                    checks.append(make_check(
                        "footer_contract", condition.id, "NG",
                        expected=S4_EXPECTED_FOOTER, actual=footer, count=1, ng_count=1,
                        first_diff={"expected": S4_EXPECTED_FOOTER, "actual": footer},
                        examples=[{"expected": S4_EXPECTED_FOOTER, "actual": footer}],
                    ))
            else:
                checks.append(make_check(
                    "footer_contract", condition.id, "NG",
                    expected=S4_EXPECTED_FOOTER, actual=f"footer_count={len(footer_candidates)}",
                    count=1, ng_count=1,
                    first_diff={"reason": "invalid_footer_count", "count": len(footer_candidates)},
                    examples=[{"reason": "invalid_footer_count", "count": len(footer_candidates)}],
                ))

            # Final day digest check
            if daily_records:
                last_daily = daily_records[-1][1]
                actual_digest = last_daily.get("digest")
                observed["final_digest"] = actual_digest
                if actual_digest == S4_EXPECTED_FINAL_DIGEST:
                    checks.append(make_check(
                        "final_digest", condition.id, "OK",
                        expected=S4_EXPECTED_FINAL_DIGEST, actual=actual_digest, count=1, ng_count=0,
                    ))
                else:
                    checks.append(make_check(
                        "final_digest", condition.id, "NG",
                        expected=S4_EXPECTED_FINAL_DIGEST, actual=actual_digest, count=1, ng_count=1,
                        first_diff={"day": last_daily.get("day"), "expected": S4_EXPECTED_FINAL_DIGEST, "actual": actual_digest},
                        examples=[{"day": last_daily.get("day"), "expected": S4_EXPECTED_FINAL_DIGEST, "actual": actual_digest}],
                    ))
            else:
                checks.append(make_check(
                    "final_digest", condition.id, "NG",
                    expected=S4_EXPECTED_FINAL_DIGEST, actual="no_daily_records", count=1, ng_count=1,
                    first_diff={"reason": "no_daily_records"}, examples=[{"reason": "no_daily_records"}],
                ))

        # 4. External isolated 5d audit.read() check (assert-enabled subprocess, unmodified #104 script)
        if run_external_5d_audit:
            if project_dir is None or not (project_dir / "others" / "tests" / f"{S4_AUDIT_MODULE}.py").is_file():
                checks.append(make_check(
                    "external_5d_audit", condition.id, "未実施",
                    expected="5d audit.read(attempt_dir, 's4', 8) PASS",
                    actual="exported_audit_module_unavailable",
                    count=1, ng_count=0,
                    notes="隔離展開ツリーが不在のため外部audit.read未実施",
                ))
            else:
                ext_code = (
                    "import sys; from pathlib import Path; "
                    f"assert __debug__, 'assert disabled'; "
                    f"sys.path.insert(0, {str(project_dir / 'others' / 'tests')!r}); "
                    f"import {S4_AUDIT_MODULE} as a; "
                    f"a.read(Path({str(attempt_dir)!r}), {condition.id!r}, {condition.updates}); "
                    "print('EXTERNAL_5D_AUDIT_OK')"
                )
                try:
                    cp = subprocess.run(
                        [sys.executable, "-B", "-c", ext_code],
                        capture_output=True,
                        text=True,
                        encoding="utf-8",
                        timeout=60,
                        check=False,
                    )
                except (OSError, subprocess.SubprocessError) as exc:
                    checks.append(make_check(
                        "external_5d_audit", condition.id, "NG",
                        expected="5d audit.read PASS", actual=f"subprocess_error:{exc}",
                        count=1, ng_count=1,
                        first_diff={"reason": "external_audit_error", "detail": str(exc)},
                        examples=[{"reason": "external_audit_error", "detail": str(exc)}],
                    ))
                else:
                    if cp.returncode == 0 and "EXTERNAL_5D_AUDIT_OK" in cp.stdout:
                        checks.append(make_check(
                            "external_5d_audit", condition.id, "OK",
                            expected="5d audit.read(attempt_dir, 's4', 8) PASS (assert enabled)",
                            actual=(cp.stdout or "").strip().splitlines()[0],
                            count=1, ng_count=0,
                        ))
                    else:
                        detail = ((cp.stderr or cp.stdout or "").strip().splitlines() or ["failed"])[-1]
                        checks.append(make_check(
                            "external_5d_audit", condition.id, "NG",
                            expected="5d audit.read PASS (assert enabled)",
                            actual=f"exit={cp.returncode}: {detail[:140]}",
                            count=1, ng_count=1,
                            first_diff={"exit_code": cp.returncode, "detail": detail[:200]},
                            examples=[{"exit_code": cp.returncode, "detail": detail[:200]}],
                        ))
        else:
            checks.append(make_check(
                "external_5d_audit", condition.id, "未実施",
                expected="5d audit.read(attempt_dir, 's4', 8) PASS",
                actual="not_run_in_mode", count=1, ng_count=0,
                notes="模擬実行または外部audit未要求",
            ))

        has_ng = any(c["status"] == "NG" for c in checks)
        has_incomplete = any(c["status"] == "未実施" and c["check_id"] == "exec_status" for c in checks)
        return {
            "checks": checks,
            "observed": observed,
            "has_ng": has_ng,
            "has_incomplete": has_incomplete,
            "audit_def_version": self.audit_def_version,
        }
