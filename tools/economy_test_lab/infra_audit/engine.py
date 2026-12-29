"""ET-3b orchestrator (`infra-audit` subcommand): C01/C02/C03 streaming reconciliation."""

from __future__ import annotations

import csv
import hashlib
import io
import json
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .. import TOOL_NAME, TOOL_VERSION, files_fingerprint, repo_root
from ..audit.engine import _write_atomic_bytes, _write_atomic_strict_json
from ..output import OutputSafetyError, acquire_output_lock
from .c01 import run_c01
from .c02 import run_c02_for_role
from .c03 import run_c03_for_role
from .constants import (
    EXIT_PRIORITY,
    INFRA_AUDIT_ENGINE_VERSION,
    INFRA_AUDIT_OUTPUT_SCHEMA_VERSION,
    INFRA_CONVERTER_VERSION,
    make_infra_check as make_check,
)
from .io_stream import (
    InfraEvidenceError,
    InfraFormatError,
    load_strict_legacy_audit,
    resolve_and_verify_artifact,
    validate_infra_output_dir,
)
from .plan import InfraPlanError, ValidatedInfraPlan, load_and_validate_infra_plan

INFRA_SOURCE_FILES = [
    "infra_audit/__init__.py",
    "infra_audit/constants.py",
    "infra_audit/plan.py",
    "infra_audit/io_stream.py",
    "infra_audit/c01.py",
    "infra_audit/c02.py",
    "infra_audit/c03.py",
    "infra_audit/engine.py",
]

COMP_CSV_COLS = (
    "scope",
    "check_id",
    "role",
    "window",
    "metric",
    "baseline_value",
    "candidate_value",
    "abs_diff",
    "unit",
    "status",
    "note",
)


def _utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def _resolve_exit(breakdown: dict[str, list[str]]) -> int:
    for code in EXIT_PRIORITY:
        if breakdown.get(str(code)):
            return code
    return 0


def _status_label(code: int) -> str:
    return {
        0: "OK",
        1: "CHECK_NG",
        2: "FORMAT_OR_IO_ERROR",
        3: "INSUFFICIENT_EVIDENCE",
    }.get(code, "UNKNOWN")


def _select_first_diff(checks: list[dict[str, Any]]) -> dict[str, Any] | None:
    for chk in checks:
        if chk.get("status") == "NG" and isinstance(chk.get("first_diff"), dict):
            return {"check_id": chk["check_id"], "scope": chk["scope"], **chk["first_diff"]}
    return None


def _render_csv(rows: list[dict[str, Any]]) -> bytes:
    buf = io.StringIO()
    w = csv.DictWriter(buf, fieldnames=COMP_CSV_COLS, lineterminator="\n", restval="")
    w.writeheader()
    for r in rows:
        w.writerow({k: r.get(k, "") for k in COMP_CSV_COLS})
    return buf.getvalue().encode("utf-8")


def _render_summary(
    *,
    exit_code: int,
    status_label: str,
    plan: ValidatedInfraPlan,
    check_counts: dict[str, int],
    checks: list[dict[str, Any]],
    first_diff: dict[str, Any] | None,
    elapsed_ms: float,
    input_bytes: int,
    output_bytes: int,
    out_label: str,
    code_fp: str,
) -> str:
    lines: list[str] = [
        f"ET-3b Economy Test Lab 実原本照合要約 ({TOOL_VERSION} / {INFRA_AUDIT_ENGINE_VERSION})",
        f"コマンド: infra-audit / 終了値: {exit_code} ({status_label}) / 案件: {plan.case_id}",
        f"区分: {plan.data_class} / 形式: {plan.raw_format} / 比較種別: {plan.comparison_kind} / 変換版: {INFRA_CONVERTER_VERSION}",
        f"計画指紋: {plan.fingerprint[:16]} / コード指紋: {code_fp[:16]} / 要求範囲: {','.join(plan.check_scopes)}",
        f"実走数: Godot=0 更新=0 / 再利用数: 0 / 所要時間: {elapsed_ms:.2f} ms",
        f"容量: 読取入力={input_bytes} B / 書込出力={output_bytes} B / 出力先={out_label}",
        f"検査件数: 総数={check_counts['total']} OK={check_counts['OK']} NG={check_counts['NG']} 未実施={check_counts['未実施']} 対象外={check_counts['対象外']}",
        f"保証範囲: data_class={plan.data_class}（既存監査の合格範囲とは別掲。AI使用量削減率・回避走行数=未測定）",
    ]
    if first_diff is not None:
        lines.append(
            "初差: "
            + json.dumps(first_diff, ensure_ascii=False, sort_keys=True)[:220]
        )
    else:
        lines.append("初差: なし")
    lines.append("--- 検査一覧 ---")
    for chk in checks[:60]:
        lines.append(f"- {chk['check_id']} [{chk['status']}] n={chk['count']} ng={chk['ng_count']} : {str(chk['actual'])[:100]}")
    if len(checks) > 60:
        lines.append(f"... 他 {len(checks) - 60} 件 (checks.json 参照)")
    return "\n".join(lines[:80]) + "\n"


def _early_fail(code: int, message: str, *, plan_fp: str | None = None) -> dict[str, Any]:
    bd = {"2": [], "1": [], "3": []}
    bd[str(code)].append(message)
    return {
        "tool": TOOL_NAME,
        "tool_version": TOOL_VERSION,
        "engine_version": INFRA_AUDIT_ENGINE_VERSION,
        "command": "infra-audit",
        "exit_code": code,
        "status": _status_label(code),
        "plan_fingerprint": plan_fp,
        "exit_breakdown": bd,
        "godot_runs": 0,
        "new_updates": 0,
        "reuse_count": 0,
        "errors": [message],
        "diagnostics": [message],
    }


def execute_infra_audit_command(
    plan_path: Path,
    out_dir: Path,
    *,
    base_root: Path | None = None,
) -> dict[str, Any]:
    started = time.perf_counter()
    started_utc = _utc_now()
    r_root = base_root if base_root is not None else repo_root()
    out_label = f"<infra_audit_out>/{out_dir.name or 'out'}"

    try:
        plan = load_and_validate_infra_plan(plan_path)
    except InfraPlanError as exc:
        return _early_fail(2, str(exc))

    try:
        validate_infra_output_dir(out_dir, plan.resolved_input_dir, plan_path, r_root)
    except InfraFormatError as exc:
        return _early_fail(2, str(exc), plan_fp=plan.fingerprint)

    code_fp = files_fingerprint(INFRA_SOURCE_FILES)
    exit_breakdown: dict[str, list[str]] = {"2": [], "1": [], "3": []}
    all_checks: list[dict[str, Any]] = []
    comp_rows: list[dict[str, Any]] = []
    paths_by_role: dict[str, dict[str, Path]] = {}
    legacy_docs: dict[str, dict[str, Any] | None] = {}
    input_bytes_read = 0

    # 1. Verify all declared raw artifacts (size + streaming SHA-256)
    for role_name in sorted(plan.roles.keys()):
        role = plan.roles[role_name]
        paths_by_role[role_name] = {}
        legacy_docs[role_name] = None
        for slot_name in sorted(role.artifacts.keys()):
            ref = role.artifacts[slot_name]
            try:
                p, sz, _sha = resolve_and_verify_artifact(
                    role=role_name,
                    input_dir=plan.resolved_input_dir,
                    ref=ref,
                )
            except InfraFormatError as exc:
                return _early_fail(2, str(exc), plan_fp=plan.fingerprint)
            except InfraEvidenceError as exc:
                all_checks.append(make_check(
                    f"raw_artifact:{role_name}:{slot_name}",
                    "evidence",
                    "未実施",
                    expected={"size_bytes": ref.size_bytes, "sha256": ref.sha256[:16]},
                    actual=exc.reason_code,
                    count=1,
                    ng_count=1,
                    notes=str(exc),
                    evidence={"run_id": role.run_id, "slot": slot_name, "reason_code": exc.reason_code},
                ))
                exit_breakdown["3"].append(str(exc))
                continue

            paths_by_role[role_name][slot_name] = p
            input_bytes_read += sz
            all_checks.append(make_check(
                f"raw_artifact:{role_name}:{slot_name}",
                "evidence",
                "OK",
                expected={"size_bytes": ref.size_bytes, "sha256": ref.sha256[:16]},
                actual="verified",
                count=1,
                ng_count=0,
                evidence={"run_id": role.run_id, "slot": slot_name, "size_bytes": sz},
            ))
            if slot_name == "legacy_audit":
                try:
                    legacy_docs[role_name] = load_strict_legacy_audit(p, ref.rel_path)
                except InfraFormatError as exc:
                    return _early_fail(2, str(exc), plan_fp=plan.fingerprint)

    # 2. Run requested scopes if all required raw files verified
    c02_summaries: dict[str, dict[str, Any]] = {}
    if not exit_breakdown["3"]:
        try:
            if "c01" in plan.check_scopes:
                c01_checks, c01_rows = run_c01(plan, paths_by_role)
                all_checks.extend(c01_checks)
                comp_rows.extend(c01_rows)
            else:
                all_checks.append(make_check(
                    "c01_scope", "plan", "対象外",
                    expected="not requested", actual="skipped_by_plan_scope", count=0, ng_count=0,
                ))

            need_c02_stream = ("c02" in plan.check_scopes) or ("c03" in plan.check_scopes)
            if need_c02_stream:
                for role_name in sorted(plan.roles.keys()):
                    role = plan.roles[role_name]
                    r_checks, r_summary = run_c02_for_role(role, paths_by_role[role_name]["raw_jsonl"])
                    c02_summaries[role_name] = r_summary
                    if "c02" in plan.check_scopes:
                        all_checks.extend(r_checks)
            if "c02" not in plan.check_scopes:
                all_checks.append(make_check(
                    "c02_scope", "plan", "対象外",
                    expected="not requested", actual="skipped_by_plan_scope", count=0, ng_count=0,
                ))

            if "c03" in plan.check_scopes:
                for role_name in sorted(plan.roles.keys()):
                    role = plan.roles[role_name]
                    c03_checks, c03_rows = run_c03_for_role(role, legacy_docs.get(role_name), c02_summaries[role_name])
                    all_checks.extend(c03_checks)
                    comp_rows.extend(c03_rows)
            else:
                all_checks.append(make_check(
                    "c03_scope", "plan", "対象外",
                    expected="not requested", actual="skipped_by_plan_scope", count=0, ng_count=0,
                ))
        except InfraFormatError as exc:
            return _early_fail(2, str(exc), plan_fp=plan.fingerprint)

    # 3. Tally checks and resolve exit code (2 -> 1 -> 3 -> 0; 0 domain checks cannot succeed)
    check_counts = {"total": len(all_checks), "OK": 0, "NG": 0, "未実施": 0, "対象外": 0}
    domain_executed = 0
    for chk in all_checks:
        st = chk["status"]
        check_counts[st] = check_counts.get(st, 0) + 1
        if not str(chk["check_id"]).startswith("raw_artifact:") and st in ("OK", "NG", "未実施"):
            domain_executed += 1
        if st == "NG":
            exit_breakdown["1"].append(f"{chk['check_id']}: {chk['actual']}")
        elif st == "未実施":
            msg = f"{chk['check_id']}: {chk['actual']}"
            if msg not in exit_breakdown["3"]:
                exit_breakdown["3"].append(msg)

    if domain_executed == 0 and not exit_breakdown["3"] and not exit_breakdown["1"]:
        exit_breakdown["2"].append("有効な実質検査が0件のため成功(0)を禁止しました")

    exit_code = _resolve_exit(exit_breakdown)
    status_label = _status_label(exit_code)
    first_diff = _select_first_diff(all_checks)
    failed_checks = [c["check_id"] for c in all_checks if c["status"] == "NG"]
    unmet_checks = [c["check_id"] for c in all_checks if c["status"] in ("NG", "未実施")]

    # 4. Write outputs atomically (manifest.json written LAST)
    try:
        lock_cm = acquire_output_lock(out_dir)
        lock_cm.__enter__()
    except OutputSafetyError:
        return _early_fail(2, "出力先の排他ロック取得に失敗しました", plan_fp=plan.fingerprint)

    output_bytes = 0
    try:
        output_bytes += _write_atomic_strict_json(out_dir / "plan.json", {
            "output_schema_version": INFRA_AUDIT_OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "engine_version": INFRA_AUDIT_ENGINE_VERSION,
            "converter_version": INFRA_CONVERTER_VERSION,
            "code_fingerprint": code_fp,
            "created_utc": started_utc,
            "godot_runs": 0,
            "new_updates": 0,
            "reuse_count": 0,
            "plan": plan.to_sanitized_dict(),
        })
        output_bytes += _write_atomic_strict_json(out_dir / "checks.json", {
            "output_schema_version": INFRA_AUDIT_OUTPUT_SCHEMA_VERSION,
            "engine_version": INFRA_AUDIT_ENGINE_VERSION,
            "converter_version": INFRA_CONVERTER_VERSION,
            "command": "infra-audit",
            "case_id": plan.case_id,
            "data_class": plan.data_class,
            "raw_format": plan.raw_format,
            "comparison_kind": plan.comparison_kind,
            "plan_fingerprint": plan.fingerprint,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "check_counts": check_counts,
            "failed_checks": failed_checks,
            "unmet_checks": unmet_checks,
            "first_diff": first_diff,
            "checks": all_checks,
        })
        output_bytes += _write_atomic_bytes(out_dir / "comparison.csv", _render_csv(comp_rows))

        elapsed_ms = round((time.perf_counter() - started) * 1000.0, 2)
        summary_txt = _render_summary(
            exit_code=exit_code,
            status_label=status_label,
            plan=plan,
            check_counts=check_counts,
            checks=all_checks,
            first_diff=first_diff,
            elapsed_ms=elapsed_ms,
            input_bytes=input_bytes_read,
            output_bytes=output_bytes,
            out_label=out_label,
            code_fp=code_fp,
        )
        output_bytes += _write_atomic_bytes(out_dir / "summary.txt", summary_txt.encode("utf-8"))

        manifest_files = ["plan.json", "checks.json", "comparison.csv", "summary.txt"]
        manifest = {
            "output_schema_version": INFRA_AUDIT_OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "engine_version": INFRA_AUDIT_ENGINE_VERSION,
            "converter_version": INFRA_CONVERTER_VERSION,
            "code_fingerprint": code_fp,
            "command": "infra-audit",
            "case_id": plan.case_id,
            "data_class": plan.data_class,
            "raw_format": plan.raw_format,
            "comparison_kind": plan.comparison_kind,
            "plan_fingerprint": plan.fingerprint,
            "exit_code": exit_code,
            "status": status_label,
            "godot_runs": 0,
            "new_updates": 0,
            "reuse_count": 0,
            "elapsed_ms": elapsed_ms,
            "input_bytes": input_bytes_read,
            "output_bytes": output_bytes,
            "ai_reduction_pct": "未測定",
            "avoided_runs": "未測定",
            "guarantee_scope": (
                "ET-3b模擬接続検証(fixture)" if plan.data_class == "fixture"
                else "ET-3b実原本接続照合(real) — #106独立監査主判定とは別掲"
            ),
            "artifact_sha256": {
                name: hashlib.sha256((out_dir / name).read_bytes()).hexdigest() for name in manifest_files
            },
        }
        output_bytes += _write_atomic_strict_json(out_dir / "manifest.json", manifest)
    except (OSError, InfraFormatError) as exc:
        return _early_fail(2, f"出力書込失敗: {exc}", plan_fp=plan.fingerprint)
    finally:
        lock_cm.__exit__(None, None, None)

    return {
        "tool": TOOL_NAME,
        "tool_version": TOOL_VERSION,
        "engine_version": INFRA_AUDIT_ENGINE_VERSION,
        "converter_version": INFRA_CONVERTER_VERSION,
        "command": "infra-audit",
        "case_id": plan.case_id,
        "data_class": plan.data_class,
        "raw_format": plan.raw_format,
        "comparison_kind": plan.comparison_kind,
        "plan_fingerprint": plan.fingerprint,
        "exit_code": exit_code,
        "status": status_label,
        "exit_breakdown": exit_breakdown,
        "check_counts": check_counts,
        "failed_checks": failed_checks,
        "unmet_checks": unmet_checks,
        "first_diff": first_diff,
        "godot_runs": 0,
        "new_updates": 0,
        "reuse_count": 0,
        "elapsed_ms": elapsed_ms,
        "input_bytes": input_bytes_read,
        "output_bytes": output_bytes,
        "output_label": out_label,
        "diagnostics": exit_breakdown["2"] + exit_breakdown["1"] + exit_breakdown["3"],
    }
