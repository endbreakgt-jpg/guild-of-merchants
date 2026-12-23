"""Pipeline orchestrator for ET-1 commands: plan, analyze, compare, export."""

from __future__ import annotations

import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from . import (
    METRICS_DEF_VERSION,
    OUTPUT_SCHEMA_VERSION,
    TOOL_NAME,
    TOOL_VERSION,
    VALIDATION_DEF_VERSION,
    repo_root,
)
from .cache import StageCache, build_metrics_key, build_validate_key
from .checks import (
    check_daily_balance_and_reconcile,
    check_source_fingerprints,
    make_check,
    parse_and_check_comparison,
    parse_and_check_daily,
    parse_and_check_economy,
)
from .compare import compare_candidate_to_baseline, compare_metrics_vs_reference
from .constants import (
    COMPARISON_REQUIRED_COLS,
    DAILY_REQUIRED_COLS,
    ECONOMY_REQUIRED_COLS,
    KNOWN_BLOB_SHA1,
)
from .csv_io import InputIOError, InputMissingError, LoadedCsv, load_csv_file
from .metrics import aggregate_window_metrics
from .output import (
    COMPARISON_CSV_FIELDS,
    METRICS_CSV_FIELDS,
    OutputSafetyError,
    acquire_output_lock,
    allocate_run_dir,
    apply_example_limit,
    build_artifact_inventory,
    render_summary_text,
    sanitize_output_label,
    validate_output_root,
    write_csv_rows,
    write_strict_json,
)
from .plan import PlanError, ValidatedPlan, load_and_validate_plan

EXIT_PRIORITY = (2, 1, 3, 0)


def _utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def _resolve_exit_code(breakdown: dict[str, list[str]]) -> int:
    for code in EXIT_PRIORITY:
        if breakdown.get(str(code)):
            return code
    return 0


def _status_label(exit_code: int) -> str:
    return {
        0: "OK",
        1: "CHECK_NG",
        2: "PLAN_OR_IO_ERROR",
        3: "INSUFFICIENT_EVIDENCE",
    }.get(exit_code, "UNKNOWN")


def _compute_validation_stage(
    plan: ValidatedPlan,
    loaded_csvs: dict[str, LoadedCsv],
) -> dict[str, Any]:
    """Run all input-level checks and return serializable stage payload."""
    checks: list[dict[str, Any]] = []
    checks.append(check_source_fingerprints(loaded_csvs))

    eco_parsed, eco_checks = parse_and_check_economy(loaded_csvs["economy.csv"], plan.selected_modes)
    checks.extend(eco_checks)

    daily_parsed: dict[str, dict[int, dict[str, Any]]] = {}
    for mode in plan.selected_modes:
        role = f"{mode}_daily.csv"
        d_rows, d_checks = parse_and_check_daily(mode, loaded_csvs[role])
        daily_parsed[mode] = d_rows
        checks.extend(d_checks)
        checks.extend(check_daily_balance_and_reconcile(mode, eco_parsed[mode], d_rows))

    ref_parsed, ref_checks = parse_and_check_comparison(loaded_csvs["comparison.csv"])
    checks.extend(ref_checks)

    # Serialize integer keys as strings for strict JSON
    eco_json = {m: {str(d): row for d, row in days.items()} for m, days in eco_parsed.items()}
    daily_json = {m: {str(d): row for d, row in days.items()} for m, days in daily_parsed.items()}
    ref_json = {f"{m}|{lo}|{hi}": row for (m, lo, hi), row in ref_parsed.items()}
    has_ng = any(c["status"] == "NG" for c in checks)

    return {
        "checks": checks,
        "eco": eco_json,
        "daily": daily_json,
        "ref": ref_json,
        "has_ng": has_ng,
    }


def _restore_validation_payload(payload: dict[str, Any]) -> tuple[
    list[dict[str, Any]],
    dict[str, dict[int, dict[str, Any]]],
    dict[str, dict[int, dict[str, Any]]],
    dict[tuple[str, int, int], dict[str, Any]],
]:
    eco = {m: {int(d): row for d, row in days.items()} for m, days in payload["eco"].items()}
    daily = {m: {int(d): row for d, row in days.items()} for m, days in payload["daily"].items()}
    ref: dict[tuple[str, int, int], dict[str, Any]] = {}
    for k, row in payload["ref"].items():
        m, lo_s, hi_s = k.split("|")
        ref[(m, int(lo_s), int(hi_s))] = row
    return list(payload["checks"]), eco, daily, ref


def _compute_metrics_stage(
    plan: ValidatedPlan,
    eco_parsed: dict[str, dict[int, dict[str, Any]]],
    daily_parsed: dict[str, dict[int, dict[str, Any]]],
    ref_parsed: dict[tuple[str, int, int], dict[str, Any]],
) -> dict[str, Any]:
    """Run pure metric aggregation, reference reconciliation, and candidate deltas."""
    metric_rows: list[dict[str, Any]] = []
    computed_index: dict[tuple[str, int, int, str], dict[str, Any]] = {}
    for mode in plan.selected_modes:
        for lo, hi in plan.windows:
            recs = aggregate_window_metrics(
                mode, lo, hi, eco_parsed[mode], daily_parsed[mode], plan.metrics
            )
            for rec in recs:
                metric_rows.append(rec)
                computed_index[(mode, lo, hi, rec["metric"])] = rec

    ref_checks, missing_windows = compare_metrics_vs_reference(
        plan.selected_modes,
        plan.windows,
        plan.metrics,
        computed_index,
        ref_parsed,
    )
    comparison_rows = compare_candidate_to_baseline(
        plan.baseline,
        plan.candidates,
        plan.windows,
        plan.metrics,
        computed_index,
        ref_parsed,
        source_sha=plan.source_sha,
        definition_version=METRICS_DEF_VERSION,
    )
    has_ng = any(c["status"] == "NG" for c in ref_checks)
    return {
        "metric_rows": metric_rows,
        "comparison_rows": comparison_rows,
        "ref_checks": ref_checks,
        "missing_windows": [[m, lo, hi] for m, lo, hi in missing_windows],
        "has_ng": has_ng,
    }


def _reorder_validation_checks_to_plan(
    plan: ValidatedPlan,
    checks: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Order per-mode validation checks to match plan.selected_modes deterministically."""
    mode_rank = {m: i for i, m in enumerate(plan.selected_modes)}
    per_mode_prefixes = (
        "csv_structure:",
        "daily_values:",
        "daily_order:",
        "daily_continuity:",
        "reconcile_sent_arrived:",
        "daily_balance:",
        "window_balance_20d:",
    )
    prefix_rank = {p: i for i, p in enumerate(per_mode_prefixes)}

    head: list[dict[str, Any]] = []
    mode_bucket: list[tuple[int, int, dict[str, Any]]] = []
    tail: list[dict[str, Any]] = []

    for chk in checks:
        cid = str(chk.get("check_id", ""))
        matched_mode: str | None = None
        matched_prefix: str | None = None
        for p in per_mode_prefixes:
            if cid.startswith(p):
                suffix = cid[len(p):]
                if suffix in mode_rank:
                    matched_mode = suffix
                    matched_prefix = p
                    break
                if p == "csv_structure:" and suffix.endswith("_daily.csv"):
                    m_name = suffix[: -len("_daily.csv")]
                    if m_name in mode_rank:
                        matched_mode = m_name
                        matched_prefix = p
                        break
        if matched_mode is not None and matched_prefix is not None:
            mode_bucket.append((mode_rank[matched_mode], prefix_rank[matched_prefix], chk))
        elif cid.startswith("csv_structure:comparison.csv") or cid.startswith("comparison_"):
            tail.append(chk)
        elif cid == "economy_continuity":
            norm_chk = dict(chk)
            norm_chk["scope"] = ",".join(plan.selected_modes)
            ex = [dict(e) for e in norm_chk.get("examples", [])]
            if ex:
                ex.sort(key=lambda e: (mode_rank.get(str(e.get("mode", "")), len(mode_rank)), int(e.get("day", 0))))
                norm_chk["examples"] = ex
                norm_chk["first_diff"] = ex[0]
            head.append(norm_chk)
        else:
            head.append(chk)

    mode_bucket.sort(key=lambda item: (item[0], item[1]))
    return head + [item[2] for item in mode_bucket] + tail


def _reorder_metrics_stage_to_plan(
    plan: ValidatedPlan,
    m_payload: dict[str, Any],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    """Reorder cached or freshly computed metrics, comparison rows, and ref checks to plan order."""
    mode_rank = {m: i for i, m in enumerate(plan.selected_modes)}
    cand_rank = {m: i for i, m in enumerate(plan.candidates)}
    win_rank = {(lo, hi): i for i, (lo, hi) in enumerate(plan.windows)}
    metric_rank = {m: i for i, m in enumerate(plan.metrics)}

    metric_rows = sorted(
        (dict(r) for r in m_payload["metric_rows"]),
        key=lambda r: (
            mode_rank.get(str(r["mode"]), len(mode_rank)),
            win_rank.get((int(r["lo"]), int(r["hi"])), len(win_rank)),
            metric_rank.get(str(r["metric"]), len(metric_rank)),
        ),
    )
    comparison_rows = sorted(
        (dict(r) for r in m_payload["comparison_rows"]),
        key=lambda r: (
            cand_rank.get(str(r["candidate"]), len(cand_rank)),
            win_rank.get((int(r["lo"]), int(r["hi"])), len(win_rank)),
            metric_rank.get(str(r["metric"]), len(metric_rank)),
        ),
    )

    ref_checks: list[dict[str, Any]] = []
    for raw_chk in m_payload["ref_checks"]:
        chk = dict(raw_chk)
        ex = [dict(e) for e in chk.get("examples", [])]
        if chk.get("check_id") == "reference_compare" and ex:
            ex.sort(
                key=lambda e: (
                    mode_rank.get(str(e.get("mode", "")), len(mode_rank)),
                    win_rank.get((int(e.get("lo", 0)), int(e.get("hi", 0))), len(win_rank)),
                    metric_rank.get(str(e.get("column", "")), len(metric_rank)),
                )
            )
            chk["examples"] = ex
            chk["first_diff"] = ex[0]
        elif chk.get("check_id") == "reference_window_coverage" and ex:
            ex.sort(
                key=lambda e: (
                    mode_rank.get(str(e.get("mode", "")), len(mode_rank)),
                    win_rank.get((int(e.get("lo", 0)), int(e.get("hi", 0))), len(win_rank)),
                )
            )
            chk["examples"] = ex
            chk["first_diff"] = ex[0]
        ref_checks.append(chk)

    return metric_rows, comparison_rows, ref_checks


def _check_input_fingerprints_only(plan: ValidatedPlan) -> tuple[dict[str, LoadedCsv], list[str], list[str]]:
    """Read selected CSV files cleanly, reporting missing (3) or IO errors (2)."""
    loaded: dict[str, LoadedCsv] = {}
    missing_msgs: list[str] = []
    io_msgs: list[str] = []
    req_map = plan.required_input_files()
    for role in sorted(req_map.keys()):
        path = req_map[role]
        if role == "economy.csv":
            req_cols = ECONOMY_REQUIRED_COLS
        elif role == "comparison.csv":
            req_cols = COMPARISON_REQUIRED_COLS
        else:
            req_cols = DAILY_REQUIRED_COLS
        try:
            loaded[role] = load_csv_file(
                role=role,
                path=path,
                required_cols=req_cols,
                expected_blob_sha1=KNOWN_BLOB_SHA1.get(role),
            )
        except InputMissingError as exc:
            missing_msgs.append(str(exc))
        except InputIOError as exc:
            io_msgs.append(str(exc))
    return loaded, missing_msgs, io_msgs


def execute_command(
    command: str,
    plan_path: Path,
    out_dir: Path,
    *,
    base_root: Path | None = None,
    validate_def_version: str | None = None,
    metrics_def_version: str | None = None,
    validate_code_fp: str | None = None,
    metrics_code_fp: str | None = None,
) -> dict[str, Any]:
    """Execute one ET-1 pipeline command with strict isolation and staged cache reuse."""
    started = time.perf_counter()
    started_utc = _utc_now()
    root = base_root if base_root is not None else repo_root()
    v_def = validate_def_version if validate_def_version is not None else VALIDATION_DEF_VERSION
    m_def = metrics_def_version if metrics_def_version is not None else METRICS_DEF_VERSION

    stage_status: dict[str, dict[str, str]] = {
        "validate": {"status": "未実施", "reason": "not_requested"},
        "metrics": {"status": "未実施", "reason": "not_requested"},
        "render": {"status": "未実施", "reason": "not_requested"},
    }
    stage_executions = {"validate": 0, "metrics": 0, "render": 0}
    exit_breakdown: dict[str, list[str]] = {"2": [], "1": [], "3": []}
    diagnostics: list[str] = []

    if command in ("run", "resume"):
        msg = f"コマンド '{command}' はET-1では未対応です（ET-2で隔離Godot実行管理として実装予定）"
        exit_breakdown["2"].append(msg)
        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "exit_code": 2,
            "status": _status_label(2),
            "exit_breakdown": exit_breakdown,
            "godot_runs": 0,
            "new_updates": 0,
            "stage_status": stage_status,
            "stage_executions": stage_executions,
            "errors": [msg],
            "diagnostics": [msg],
            "files": [],
            "run_dir": None,
        }

    # 1. Load & validate plan
    try:
        plan = load_and_validate_plan(plan_path, base_root=root)
    except PlanError as exc:
        msg = str(exc)
        exit_breakdown["2"].append(msg)
        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "exit_code": 2,
            "status": _status_label(2),
            "exit_breakdown": exit_breakdown,
            "godot_runs": 0,
            "new_updates": 0,
            "stage_status": stage_status,
            "stage_executions": stage_executions,
            "errors": [msg],
            "diagnostics": [msg],
            "files": [],
            "run_dir": None,
        }

    # 2. Validate output root safety and acquire exclusive lock
    try:
        validate_output_root(out_dir, plan.input_dir)
    except OutputSafetyError as exc:
        msg = str(exc)
        exit_breakdown["2"].append(msg)
        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "exit_code": 2,
            "status": _status_label(2),
            "exit_breakdown": exit_breakdown,
            "godot_runs": 0,
            "new_updates": 0,
            "stage_status": stage_status,
            "stage_executions": stage_executions,
            "errors": [msg],
            "diagnostics": [msg],
            "files": [],
            "run_dir": None,
        }

    try:
        lock_cm = acquire_output_lock(out_dir)
        lock_cm.__enter__()
    except OutputSafetyError as exc:
        msg = str(exc)
        exit_breakdown["2"].append(msg)
        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "exit_code": 2,
            "status": _status_label(2),
            "exit_breakdown": exit_breakdown,
            "godot_runs": 0,
            "new_updates": 0,
            "stage_status": stage_status,
            "stage_executions": stage_executions,
            "errors": [msg],
            "diagnostics": [msg],
            "files": [],
            "run_dir": None,
        }

    try:
        run_id, run_dir = allocate_run_dir(out_dir, plan.fingerprint)
        cache = StageCache(out_dir)
        plan_dict = plan.to_sanitized_dict(base_root=root)
        output_label = sanitize_output_label(out_dir, base_root=root)

        # Read input files (plan checks metadata/fingerprints without daily aggregation)
        loaded_csvs, missing_msgs, io_msgs = _check_input_fingerprints_only(plan)
        for m in io_msgs:
            exit_breakdown["2"].append(m)
            diagnostics.append(m)
        for m in missing_msgs:
            exit_breakdown["3"].append(m)
            diagnostics.append(m)

        file_fps = [loaded_csvs[k].fingerprint_entry() for k in sorted(loaded_csvs.keys())]
        checks_all: list[dict[str, Any]] = []
        metric_rows: list[dict[str, Any]] = []
        comparison_rows: list[dict[str, Any]] = []
        files_written: list[str] = []

        # raw_audit requested explicitly -> always exit 3 in ET-1 (no raw ledger available)
        if "raw_audit" in plan.checks:
            msg = "raw_audit はET-1では原本ログ・台帳が利用できないため未実施(3)"
            exit_breakdown["3"].append(msg)
            diagnostics.append(msg)
            checks_all.append(make_check(
                "raw_audit",
                "raw_ledger",
                "未実施",
                expected="raw ledger / JSONL audit artifacts",
                actual="unavailable in ET-1 (CSV only)",
                count=0,
                ng_count=0,
                notes="CSV集計値と資金・現物・予約・決済の原本監査を混同しない",
            ))

        if io_msgs or missing_msgs:
            # Record missing/IO checks safely and save partial evidence
            if missing_msgs:
                checks_all.append(make_check(
                    "input_files_present",
                    "selected_inputs",
                    "未実施",
                    expected="all selected CSV files exist",
                    actual=f"{len(missing_msgs)} missing",
                    count=len(plan.required_input_files()),
                    ng_count=0,
                    first_diff={"reason": "input_missing", "message": missing_msgs[0]},
                    examples=[{"reason": "input_missing", "message": m} for m in missing_msgs],
                ))
            if io_msgs:
                checks_all.append(make_check(
                    "input_files_readable",
                    "selected_inputs",
                    "NG",
                    expected="all selected CSV files readable",
                    actual=f"{len(io_msgs)} IO error(s)",
                    count=len(plan.required_input_files()),
                    ng_count=len(io_msgs),
                    first_diff={"reason": "io_error", "message": io_msgs[0]},
                    examples=[{"reason": "io_error", "message": m} for m in io_msgs],
                ))
        else:
            data_checks = [c for c in plan.checks if c != "raw_audit"]
            v_key = build_validate_key(
                file_fingerprints=file_fps,
                source_sha=plan.source_sha,
                seed=plan.seed,
                initial_day=plan.initial_day,
                updates=plan.updates,
                selected_modes=plan.selected_modes,
                data_checks=data_checks,
                def_version=v_def,
                code_fp=validate_code_fp,
            )

            try:
                if command == "plan":
                    # plan checks metadata, fingerprints, comparability, and reuse potential without daily aggregation
                    fp_chk = check_source_fingerprints(loaded_csvs)
                    checks_all.append(fp_chk)
                    if fp_chk["status"] == "NG":
                        exit_breakdown["1"].append("source_hash mismatch")
                    cached_v, v_reason = cache.try_load("validate", v_key, v_def)
                    if cached_v is not None:
                        stage_status["validate"] = {"status": "reused_available", "reason": v_reason}
                    else:
                        stage_status["validate"] = {"status": "未実施", "reason": f"plan_only ({v_reason})"}
                    stage_status["metrics"] = {"status": "未実施", "reason": "plan_only"}
                else:
                    # Stage 1: validate
                    cached_v, v_reason = cache.try_load("validate", v_key, v_def)
                    if cached_v is not None:
                        stage_status["validate"] = {"status": "reused", "reason": v_reason}
                        v_checks, eco_parsed, daily_parsed, ref_parsed = _restore_validation_payload(cached_v)
                    else:
                        stage_executions["validate"] += 1
                        stage_status["validate"] = {"status": "computed", "reason": v_reason}
                        v_payload = _compute_validation_stage(plan, loaded_csvs)
                        if not v_payload["has_ng"]:
                            cache.save("validate", v_key, v_payload, v_def)
                        v_checks, eco_parsed, daily_parsed, ref_parsed = _restore_validation_payload(v_payload)

                    v_checks = _reorder_validation_checks_to_plan(plan, v_checks)
                    checks_all.extend(v_checks)
                    for chk in v_checks:
                        if chk["status"] == "NG":
                            exit_breakdown["1"].append(f"{chk['check_id']}: {chk['actual']}")

                    # Stage 2: metrics & reference reconciliation (needed for analyze/compare/export)
                    m_key = build_metrics_key(
                        validate_key=v_key,
                        selected_metrics=plan.metrics,
                        windows=plan.windows,
                        baseline=plan.baseline,
                        candidates=plan.candidates,
                        def_version=m_def,
                        code_fp=metrics_code_fp,
                    )
                    cached_m, m_reason = cache.try_load("metrics", m_key, m_def)
                    if cached_m is not None:
                        stage_status["metrics"] = {"status": "reused", "reason": m_reason}
                        m_payload = cached_m
                    else:
                        stage_executions["metrics"] += 1
                        stage_status["metrics"] = {"status": "computed", "reason": m_reason}
                        m_payload = _compute_metrics_stage(plan, eco_parsed, daily_parsed, ref_parsed)
                        if not m_payload["has_ng"] and not any(c["status"] == "NG" for c in v_checks):
                            cache.save("metrics", m_key, m_payload, m_def)

                    metric_rows, comparison_rows, ref_checks = _reorder_metrics_stage_to_plan(plan, m_payload)
                    checks_all.extend(ref_checks)
                    for chk in ref_checks:
                        if chk["status"] == "NG":
                            exit_breakdown["1"].append(f"{chk['check_id']}: {chk['actual']}")
                    if m_payload["missing_windows"]:
                        exit_breakdown["3"].append(
                            f"reference_window_missing: {len(m_payload['missing_windows'])} window(s)"
                        )
            except OutputSafetyError as exc:
                msg = str(exc)
                exit_breakdown["2"].append(msg)
                diagnostics.append(msg)
                return {
                    "tool": TOOL_NAME,
                    "tool_version": TOOL_VERSION,
                    "command": command,
                    "exit_code": 2,
                    "status": _status_label(2),
                    "exit_breakdown": exit_breakdown,
                    "godot_runs": 0,
                    "new_updates": 0,
                    "stage_status": stage_status,
                    "stage_executions": stage_executions,
                    "errors": [msg],
                    "diagnostics": diagnostics,
                    "files": [],
                    "run_dir": None,
                }

        # Write artifacts for the requested command (and safe partial evidence on failure)
        plan_out = {
            "output_schema_version": OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "plan": plan_dict,
            "input_fingerprints": file_fps,
            "execution_budget": {"max_runs": plan.max_runs, "max_updates": plan.max_updates, "godot_runs": 0},
            "stage_plan": {k: v["status"] for k, v in stage_status.items()},
        }
        write_strict_json(run_dir / "plan.json", plan_out)
        files_written.append("plan.json")

        capped_checks = apply_example_limit(checks_all, plan.example_limit)
        exit_code = _resolve_exit_code(exit_breakdown)
        status_label = _status_label(exit_code)

        checks_doc = {
            "output_schema_version": OUTPUT_SCHEMA_VERSION,
            "command": command,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "source_sha": plan.source_sha,
            "plan_fingerprint": plan.fingerprint,
            "checks": capped_checks,
        }
        write_strict_json(run_dir / "checks.json", checks_doc)
        files_written.append("checks.json")

        if command in ("analyze", "compare", "export") and metric_rows:
            write_csv_rows(run_dir / "metrics.csv", METRICS_CSV_FIELDS, metric_rows)
            files_written.append("metrics.csv")

        if command in ("compare", "export") and comparison_rows:
            write_csv_rows(run_dir / "comparison.csv", COMPARISON_CSV_FIELDS, comparison_rows)
            files_written.append("comparison.csv")

        if command == "export":
            stage_executions["render"] += 1
            stage_status["render"] = {"status": "computed", "reason": "rendered_summary_for_run"}
            summary_text = render_summary_text(
                run_id=run_id,
                command=command,
                exit_code=exit_code,
                status_label=status_label,
                plan_dict=plan_dict,
                stage_status=stage_status,
                checks=capped_checks,
                comparison_rows=comparison_rows if comparison_rows else [],
                files_written=files_written + ["summary.txt", "manifest.json"],
                output_label=output_label,
                source_mode="既存保存表(#104 5d CSV)",
            )
            tmp_sum = run_dir / f".tmp_{run_id}_summary.txt"
            tmp_sum.write_bytes(summary_text.encode("utf-8"))
            os.replace(tmp_sum, run_dir / "summary.txt")
            files_written.append("summary.txt")
        else:
            stage_status["render"] = {"status": "未実施", "reason": "not_requested_for_command"}

        elapsed_ms = round((time.perf_counter() - started) * 1000.0, 2)
        inventory = build_artifact_inventory(run_dir, files_written)
        total_bytes = sum(item["bytes"] for item in inventory)

        # Write manifest.json LAST to atomically commit run completion
        manifest = {
            "output_schema_version": OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "validation_def_version": v_def,
            "metrics_def_version": m_def,
            "run_id": run_id,
            "command": command,
            "source_mode": "既存保存表(#104 5d CSV)",
            "source_sha": plan.source_sha,
            "plan_fingerprint": plan.fingerprint,
            "seed": plan.seed,
            "initial_day": plan.initial_day,
            "updates": plan.updates,
            "godot_runs": 0,
            "new_updates": 0,
            "started_utc": started_utc,
            "finished_utc": _utc_now(),
            "elapsed_ms": elapsed_ms,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "stage_status": stage_status,
            "stage_executions": stage_executions,
            "input_fingerprints": file_fps,
            "output_label": output_label,
            "total_artifact_bytes": total_bytes,
            "artifacts": inventory,
        }
        write_strict_json(run_dir / "manifest.json", manifest)
        files_written.append("manifest.json")

        checks_summary = {
            "total": len(capped_checks),
            "ok": sum(1 for c in capped_checks if c["status"] == "OK"),
            "ng": sum(1 for c in capped_checks if c["status"] == "NG"),
            "not_run": sum(1 for c in capped_checks if c["status"] == "未実施"),
        }

        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "run_id": run_id,
            "output_dir": str(out_dir),
            "run_dir": str(run_dir),
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "godot_runs": 0,
            "new_updates": 0,
            "elapsed_ms": elapsed_ms,
            "stage_status": stage_status,
            "stage_executions": stage_executions,
            "checks_summary": checks_summary,
            "files": sorted(files_written),
            "diagnostics": diagnostics,
            "errors": exit_breakdown["2"] + exit_breakdown["1"],
        }
    finally:
        lock_cm.__exit__(None, None, None)
