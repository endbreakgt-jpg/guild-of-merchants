"""ET-3a read-only audit orchestrator (`audit` subcommand): C01 full-day compare & C02 independent reconciliation."""

from __future__ import annotations

import json
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .. import TOOL_NAME, TOOL_VERSION, files_fingerprint, repo_root
from ..checks import make_check
from ..output import OutputSafetyError, acquire_output_lock
from ..plan import PlanError
from .c01_compare import run_c01_comparison
from .c02_reconcile import run_c02_reconciliation_for_role
from .constants import (
    AUDIT_ENGINE_VERSION,
    AUDIT_OUTPUT_SCHEMA_VERSION,
    AUDIT_PLAN_SCHEMA,
    C02_REQUIRED_SLOTS,
    CASH_ABS_TOL,
    QTY_ABS_TOL,
)
from .io_strict import (
    AuditEvidenceMissingError,
    AuditFormatError,
    parse_balances_csv,
    parse_daily_trace_jsonl,
    parse_reservations_csv,
    parse_settlements_csv,
    parse_transactions_csv,
    validate_audit_output_dir,
    verify_and_read_raw_artifact,
)
from .models import DailyTrace, RoleLedgerBundle
from .plan import ValidatedAuditPlan, load_and_validate_audit_plan

EXIT_PRIORITY = (2, 1, 3, 0)

AUDIT_SOURCE_FILES = [
    "audit/__init__.py",
    "audit/constants.py",
    "audit/models.py",
    "audit/plan.py",
    "audit/io_strict.py",
    "audit/c01_compare.py",
    "audit/c02_reconcile.py",
    "audit/engine.py",
]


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
        2: "FORMAT_OR_IO_ERROR",
        3: "INSUFFICIENT_EVIDENCE",
    }.get(exit_code, "UNKNOWN")


def _safe_out_label(out_dir: Path) -> str:
    return f"<audit_output>/{out_dir.name or 'out'}"


def _write_atomic_bytes(path: Path, data: bytes) -> int:
    if path.is_symlink():
        raise AuditFormatError("書込先がシンボリックリンクです")
    tmp = path.parent / f".tmp_{os.getpid()}_{path.name}"
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(str(tmp), flags, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
    except Exception:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise
    os.replace(tmp, path)
    return len(data)


def _write_atomic_strict_json(path: Path, obj: Any) -> int:
    payload = (json.dumps(obj, ensure_ascii=False, allow_nan=False, sort_keys=True, indent=2) + "\n").encode("utf-8")
    return _write_atomic_bytes(path, payload)


def _select_overall_first_diff(checks: list[dict[str, Any]]) -> dict[str, Any] | None:
    best_key: tuple[int, int] | None = None
    best_diff: dict[str, Any] | None = None
    for idx, chk in enumerate(checks):
        if chk.get("status") != "NG":
            continue
        fd = chk.get("first_diff")
        if not isinstance(fd, dict):
            continue
        raw_day = fd.get("day")
        day_rank = raw_day if isinstance(raw_day, int) and not isinstance(raw_day, bool) else 10**9
        cand_key = (day_rank, idx)
        if best_key is None or cand_key < best_key:
            best_key = cand_key
            best_diff = {
                "check_id": chk["check_id"],
                "scope": chk["scope"],
                **fd,
            }
    return best_diff


def _render_et3a_summary(
    *,
    exit_code: int,
    status_label: str,
    plan: ValidatedAuditPlan,
    check_counts: dict[str, int],
    checks: list[dict[str, Any]],
    first_diff: dict[str, Any] | None,
    unmet_checks: list[str],
    elapsed_ms: float,
    input_bytes: int,
    out_label: str,
    code_fp: str,
) -> str:
    lines: list[str] = []
    lines.append(f"ET-3a Economy Test Lab 監査要約 ({TOOL_VERSION} / {AUDIT_ENGINE_VERSION})")
    lines.append(f"コマンド: audit / 終了値: {exit_code} ({status_label}) / 案件: {plan.case_id}")
    lines.append(
        f"区分: {plan.data_class} (実案件保証=false) / 比較種別: {plan.comparison_kind} / 観測版: {plan.observation_version}"
    )
    lines.append(
        f"計画指紋: {plan.fingerprint[:16]} / 監査コード指紋: {code_fp[:16]} / 実走: Godot=0 更新=0"
    )
    lines.append(
        f"検査件数: 総数={check_counts['total']} OK={check_counts['OK']} "
        f"NG={check_counts['NG']} 未実施={check_counts['未実施']} 対象外={check_counts['対象外']}"
    )
    lines.append(
        f"処理負荷: {elapsed_ms:.2f} ms / 読取入力={input_bytes} B / 出力先={out_label}"
    )
    lines.append(
        f"事前登録除外パス({len(plan.excluded_paths)}): "
        + (", ".join(plan.excluded_paths) if plan.excluded_paths else "なし")
    )
    lines.append(
        f"照合単位・許容差: 金額=G (abs_tol={CASH_ABS_TOL}, 5a eq準拠) / 物量・予約=qty (abs_tol={QTY_ABS_TOL}, 丸めなし)"
    )
    if first_diff is not None:
        lines.append(
            f"最初の不一致: check={first_diff.get('check_id')} day={first_diff.get('day')} "
            f"path/reason={first_diff.get('path') or first_diff.get('reason')}"
        )
    lines.append("")
    lines.append("1. 検査ID別結果")
    for chk in checks:
        lines.append(
            f"- [{chk['status']}] {chk['check_id']} ({chk['scope']}): "
            f"count={chk['count']} ng={chk['ng_count']} actual={chk['actual']}"
        )
        if chk["status"] in ("NG", "未実施") and isinstance(chk.get("first_diff"), dict):
            fd = chk["first_diff"]
            src = fd.get("source") or fd.get("candidate_source") or fd.get("baseline_source") or {}
            src_txt = f"{src.get('file')}:{src.get('line')}" if isinstance(src, dict) and src.get("file") else "-"
            lines.append(
                f"    初差: day={fd.get('day')} key={fd.get('path') or fd.get('reason')} src={src_txt}"
            )
    lines.append("")
    lines.append("2. 保証範囲・未達・ET-3b引渡し注記")
    lines.append("- 本結果はET-3a模擬形式(fixture)の検証であり、実案件(#106)C01〜C03の実データ合格を含みません。")
    lines.append(f"- 未達/要確認検査: {', '.join(unmet_checks) if unmet_checks else 'なし（要求模擬検査は全件OK）'}")
    lines.append("- ET-3b接続条件: #106原本削除前に対象SHA・設定・終了記録・原本SHA-256・既存監査結果を保全すること。")
    lines.append("- 成果物: plan.json, checks.json, summary.txt, manifest.json（絶対パス・生ログ非収録）")
    if len(lines) > 80:
        lines = lines[:78] + [
            "...（80行上限により省略。全検査詳細は checks.json / manifest.json を参照）",
            lines[-1],
        ]
    return "\n".join(lines) + "\n"


def execute_audit_command(
    plan_path: Path,
    out_dir: Path,
    *,
    base_root: Path | None = None,
) -> dict[str, Any]:
    """Execute ET-3a `audit` subcommand with zero Godot launches and strict read-only inputs."""
    started = time.perf_counter()
    started_utc = _utc_now()
    root = base_root if base_root is not None else repo_root()
    code_fp = files_fingerprint(AUDIT_SOURCE_FILES)
    out_label = _safe_out_label(out_dir)

    exit_breakdown: dict[str, list[str]] = {"2": [], "1": [], "3": []}
    diagnostics: list[str] = []

    def _fail_early(code: int, msg: str, plan_fp: str | None = None) -> dict[str, Any]:
        exit_breakdown[str(code)].append(msg)
        diagnostics.append(msg)
        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "audit_engine_version": AUDIT_ENGINE_VERSION,
            "audit_code_fingerprint": code_fp,
            "output_schema_version": AUDIT_OUTPUT_SCHEMA_VERSION,
            "command": "audit",
            "exit_code": code,
            "status": _status_label(code),
            "exit_breakdown": exit_breakdown,
            "plan_schema": AUDIT_PLAN_SCHEMA,
            "plan_fingerprint": plan_fp,
            "data_class": None,
            "real_case_certified": False,
            "godot_runs": 0,
            "godot_version_probes": 0,
            "new_updates": 0,
            "check_counts": {"total": 0, "OK": 0, "NG": 0, "未実施": 0, "対象外": 0},
            "failed_checks": [],
            "unmet_checks": [],
            "first_diff": None,
            "output_label": out_label,
            "elapsed_ms": round((time.perf_counter() - started) * 1000.0, 2),
            "input_bytes_read": 0,
            "output_bytes_written": 0,
            "errors": exit_breakdown["2"] + exit_breakdown["1"],
            "diagnostics": diagnostics,
        }

    # 1. Strictly load and validate et3-audit-v1 plan (before any mkdir/lock)
    try:
        plan = load_and_validate_audit_plan(plan_path)
    except PlanError as exc:
        return _fail_early(2, str(exc))

    # 2. Validate isolated output directory BEFORE mkdir or lock acquisition
    try:
        validate_audit_output_dir(out_dir, plan.resolved_input_dir, plan_path, root)
    except AuditFormatError as exc:
        return _fail_early(2, str(exc), plan_fp=plan.fingerprint)

    # 3. Verify and parse all declared raw artifacts read-only (zero writes/locks on input_dir!)
    artifact_inventory: dict[str, dict[str, dict[str, Any]]] = {}
    evidence_checks: list[dict[str, Any]] = []
    traces_by_role: dict[str, DailyTrace | None] = {r: None for r in plan.roles}
    ledgers_by_role: dict[str, RoleLedgerBundle] = {}
    input_bytes_read = 0
    record_counts: dict[str, dict[str, int]] = {}

    for role_name in sorted(plan.roles.keys()):
        role_cfg = plan.roles[role_name]
        artifact_inventory[role_name] = {}
        record_counts[role_name] = {
            "daily_rows": 0,
            "balance_rows": 0,
            "transaction_rows": 0,
            "reservation_rows": 0,
            "settlement_rows": 0,
        }

        present_c02_slots: set[str] = set()
        balances = ()
        transactions = ()
        reservations = ()
        settlements = ()

        for slot_name in sorted(role_cfg.artifacts.keys()):
            ref = role_cfg.artifacts[slot_name]
            try:
                raw_bytes, actual_sha = verify_and_read_raw_artifact(
                    role=role_name,
                    input_dir=plan.resolved_input_dir,
                    ref=ref,
                )
            except AuditFormatError as exc:
                return _fail_early(2, str(exc), plan_fp=plan.fingerprint)
            except AuditEvidenceMissingError as exc:
                msg = str(exc)
                exit_breakdown["3"].append(msg)
                diagnostics.append(msg)
                artifact_inventory[role_name][slot_name] = {
                    "path": ref.rel_path,
                    "declared_sha256": ref.sha256,
                    "actual_sha256": None,
                    "bytes": 0,
                    "verified": False,
                    "reason": exc.reason_code,
                }
                evidence_checks.append(make_check(
                    f"raw_artifact:{role_name}:{slot_name}",
                    f"role:{role_name}",
                    "未実施",
                    expected=f"sha256={ref.sha256}",
                    actual=exc.reason_code,
                    count=1,
                    ng_count=0,
                    first_diff={"role": role_name, "slot": slot_name, "reason": exc.reason_code, "source": {"file": ref.rel_path, "line": 1}},
                    examples=[{"role": role_name, "slot": slot_name, "reason": exc.reason_code, "source": {"file": ref.rel_path, "line": 1}}],
                    notes=msg,
                ))
                continue

            input_bytes_read += len(raw_bytes)
            artifact_inventory[role_name][slot_name] = {
                "path": ref.rel_path,
                "declared_sha256": ref.sha256,
                "actual_sha256": actual_sha,
                "bytes": len(raw_bytes),
                "verified": True,
                "reason": "verified",
            }
            evidence_checks.append(make_check(
                f"raw_artifact:{role_name}:{slot_name}",
                f"role:{role_name}",
                "OK",
                expected=f"sha256={ref.sha256}",
                actual=f"matched ({len(raw_bytes)} bytes)",
                count=1,
                ng_count=0,
            ))

            try:
                if slot_name == "daily_trace":
                    tr = parse_daily_trace_jsonl(
                        role=role_name,
                        rel_path=ref.rel_path,
                        raw_bytes=raw_bytes,
                        sha256=actual_sha,
                    )
                    traces_by_role[role_name] = tr
                    record_counts[role_name]["daily_rows"] = len(tr.daily_records)
                elif slot_name == "balances":
                    balances = parse_balances_csv(ref.rel_path, raw_bytes)
                    present_c02_slots.add("balances")
                    record_counts[role_name]["balance_rows"] = len(balances)
                elif slot_name == "transactions":
                    transactions = parse_transactions_csv(ref.rel_path, raw_bytes)
                    present_c02_slots.add("transactions")
                    record_counts[role_name]["transaction_rows"] = len(transactions)
                elif slot_name == "reservations":
                    reservations = parse_reservations_csv(ref.rel_path, raw_bytes)
                    present_c02_slots.add("reservations")
                    record_counts[role_name]["reservation_rows"] = len(reservations)
                elif slot_name == "settlements":
                    settlements = parse_settlements_csv(ref.rel_path, raw_bytes)
                    present_c02_slots.add("settlements")
                    record_counts[role_name]["settlement_rows"] = len(settlements)
            except AuditFormatError as exc:
                return _fail_early(2, str(exc), plan_fp=plan.fingerprint)

        missing_c02 = tuple(s for s in C02_REQUIRED_SLOTS if s not in present_c02_slots)
        ledgers_by_role[role_name] = RoleLedgerBundle(
            role=role_name,
            present_slots=frozenset(present_c02_slots),
            missing_slots=missing_c02,
            balances=balances,
            transactions=transactions,
            reservations=reservations,
            settlements=settlements,
        )

    # If raw_artifact verification already detected missing/hash-mismatch files, stop with exit 3
    # without misreporting downstream checks as a false pass.
    all_checks: list[dict[str, Any]] = list(evidence_checks)
    c01_meta: dict[str, Any] = {
        "comparison_kind": plan.comparison_kind,
        "excluded_paths": list(plan.excluded_paths),
        "excluded_diff_count": 0,
        "compared_days": 0,
    }

    if not exit_breakdown["3"]:
        if "c01" in plan.check_scopes:
            c01_checks, c01_meta = run_c01_comparison(
                plan,
                traces_by_role.get("baseline"),
                traces_by_role.get("candidate"),
            )
            all_checks.extend(c01_checks)
        else:
            all_checks.append(make_check(
                "c01_scope",
                "plan",
                "対象外",
                expected="not requested in check_scopes",
                actual="skipped_by_plan_scope",
                count=0,
                ng_count=0,
                notes="計画 check_scopes に c01 が含まれないため対象外",
            ))

        if "c02" in plan.check_scopes:
            for role_name in sorted(plan.roles.keys()):
                role_checks = run_c02_reconciliation_for_role(
                    plan.roles[role_name],
                    ledgers_by_role[role_name],
                )
                all_checks.extend(role_checks)
        else:
            all_checks.append(make_check(
                "c02_scope",
                "plan",
                "対象外",
                expected="not requested in check_scopes",
                actual="skipped_by_plan_scope",
                count=0,
                ng_count=0,
                notes="計画 check_scopes に c02 が含まれないため対象外",
            ))

    check_counts = {"total": len(all_checks), "OK": 0, "NG": 0, "未実施": 0, "対象外": 0}
    domain_executed_count = 0
    for chk in all_checks:
        st = chk["status"]
        check_counts[st] = check_counts.get(st, 0) + 1
        if not str(chk["check_id"]).startswith("raw_artifact:") and st in ("OK", "NG", "未実施"):
            domain_executed_count += 1
        if st == "NG":
            exit_breakdown["1"].append(f"{chk['check_id']}: {chk['actual']}")
        elif st == "未実施":
            msg = f"{chk['check_id']}: {chk['actual']}"
            if msg not in exit_breakdown["3"]:
                exit_breakdown["3"].append(msg)

    if domain_executed_count == 0 and not exit_breakdown["3"] and not exit_breakdown["1"]:
        exit_breakdown["2"].append("有効な実質検査が0件のため成功(0)を禁止しました")

    exit_code = _resolve_exit_code(exit_breakdown)
    status_label = _status_label(exit_code)
    failed_checks = [chk["check_id"] for chk in all_checks if chk["status"] == "NG"]
    unmet_checks = [chk["check_id"] for chk in all_checks if chk["status"] in ("NG", "未実施")]
    first_diff = _select_overall_first_diff(all_checks)

    # 4. Write isolated output files atomically (manifest.json written LAST)
    try:
        lock_cm = acquire_output_lock(out_dir)
        lock_cm.__enter__()
    except OutputSafetyError as exc:
        return _fail_early(2, "出力先の排他ロック取得に失敗しました", plan_fp=plan.fingerprint)

    output_bytes_written = 0
    try:
        plan_out = {
            "output_schema_version": AUDIT_OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "audit_engine_version": AUDIT_ENGINE_VERSION,
            "audit_code_fingerprint": code_fp,
            "created_utc": started_utc,
            "godot_runs": 0,
            "new_updates": 0,
            "plan": plan.to_sanitized_dict(),
        }
        output_bytes_written += _write_atomic_strict_json(out_dir / "plan.json", plan_out)

        checks_out = {
            "output_schema_version": AUDIT_OUTPUT_SCHEMA_VERSION,
            "audit_engine_version": AUDIT_ENGINE_VERSION,
            "command": "audit",
            "case_id": plan.case_id,
            "data_class": plan.data_class,
            "real_case_certified": False,
            "comparison_kind": plan.comparison_kind,
            "observation_version": plan.observation_version,
            "plan_fingerprint": plan.fingerprint,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "check_counts": check_counts,
            "failed_checks": failed_checks,
            "unmet_checks": unmet_checks,
            "first_diff": first_diff,
            "checks": all_checks,
        }
        output_bytes_written += _write_atomic_strict_json(out_dir / "checks.json", checks_out)

        elapsed_ms = round((time.perf_counter() - started) * 1000.0, 2)
        summary_txt = _render_et3a_summary(
            exit_code=exit_code,
            status_label=status_label,
            plan=plan,
            check_counts=check_counts,
            checks=all_checks,
            first_diff=first_diff,
            unmet_checks=unmet_checks,
            elapsed_ms=elapsed_ms,
            input_bytes=input_bytes_read,
            out_label=out_label,
            code_fp=code_fp,
        )
        output_bytes_written += _write_atomic_bytes(out_dir / "summary.txt", summary_txt.encode("utf-8"))

        guarantee_scope = (
            "ET-3a模擬データ(fixture)に対する比較・独立検算ロジックの検証結果。"
            "実案件(#106 MR-5b-2e-1a-5d-2)のT2/C01〜C03実原本合格は含まない（ET-3bで別途実施）。"
        )
        manifest_base = {
            "output_schema_version": AUDIT_OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "audit_engine_version": AUDIT_ENGINE_VERSION,
            "audit_code_fingerprint": code_fp,
            "command": "audit",
            "case_id": plan.case_id,
            "plan_schema": plan.schema,
            "plan_fingerprint": plan.fingerprint,
            "plan_file_sha256": plan.plan_file_sha256,
            "data_class": plan.data_class,
            "real_case_certified": False,
            "guarantee_scope": guarantee_scope,
            "comparison_kind": plan.comparison_kind,
            "observation_version": plan.observation_version,
            "check_scopes": list(plan.check_scopes),
            "excluded_paths": list(plan.excluded_paths),
            "c01_meta": c01_meta,
            "reconciliation_tolerances": {
                "cash_escrow_unit": "G",
                "cash_escrow_abs_tol": CASH_ABS_TOL,
                "qty_reserved_unit": "qty",
                "qty_reserved_abs_tol": QTY_ABS_TOL,
                "intermediate_rounding": "none",
            },
            "godot_runs": 0,
            "godot_version_probes": 0,
            "new_updates": 0,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "check_counts": check_counts,
            "failed_checks": failed_checks,
            "unmet_checks": unmet_checks,
            "first_diff": first_diff,
            "record_counts": record_counts,
            "input_artifacts": artifact_inventory,
            "input_bytes_read": input_bytes_read,
            "output_bytes_prior_to_manifest": output_bytes_written,
            "output_files": ["plan.json", "checks.json", "summary.txt", "manifest.json"],
            "output_label": out_label,
            "input_dir_label": plan.input_dir_label,
            "started_utc": started_utc,
            "finished_utc": _utc_now(),
            "elapsed_ms": elapsed_ms,
            "et3b_handoff": {
                "real_raw_audit_status": "未実施（ET-3b対象）",
                "required_preserved_items": [
                    "source_sha",
                    "launch_settings",
                    "run_completion_record",
                    "raw_jsonl_and_log_sha256",
                    "legacy_audit_result_mapping",
                ],
            },
        }
        output_bytes_written += _write_atomic_strict_json(out_dir / "manifest.json", manifest_base)
    finally:
        lock_cm.__exit__(None, None, None)

    return {
        "tool": TOOL_NAME,
        "tool_version": TOOL_VERSION,
        "audit_engine_version": AUDIT_ENGINE_VERSION,
        "audit_code_fingerprint": code_fp,
        "output_schema_version": AUDIT_OUTPUT_SCHEMA_VERSION,
        "command": "audit",
        "case_id": plan.case_id,
        "plan_schema": plan.schema,
        "plan_fingerprint": plan.fingerprint,
        "data_class": plan.data_class,
        "real_case_certified": False,
        "guarantee_scope": guarantee_scope,
        "comparison_kind": plan.comparison_kind,
        "observation_version": plan.observation_version,
        "excluded_paths": list(plan.excluded_paths),
        "godot_runs": 0,
        "godot_version_probes": 0,
        "new_updates": 0,
        "exit_code": exit_code,
        "status": status_label,
        "exit_breakdown": exit_breakdown,
        "check_counts": check_counts,
        "failed_checks": failed_checks,
        "unmet_checks": unmet_checks,
        "first_diff": first_diff,
        "record_counts": record_counts,
        "input_bytes_read": input_bytes_read,
        "output_bytes_written": output_bytes_written,
        "output_label": out_label,
        "elapsed_ms": elapsed_ms,
        "errors": exit_breakdown["2"] + exit_breakdown["1"],
        "diagnostics": diagnostics,
    }
