"""C03 same-raw-hash cross-check between legacy audit summary and ET-3b streaming totals."""

from __future__ import annotations

import math
from typing import Any

from .constants import CASH_ABS_TOL, INFRA_CONVERTER_VERSION, WINDOW_SIZE, make_infra_check as make_check
from .plan import InfraRole

COUNT_KEYS = ("shipped", "final_arrived", "end_pending", "end_waiting")


def _compute_windows(days: list[dict[str, Any]], window_size: int = WINDOW_SIZE) -> list[dict[str, Any]]:
    windows: list[dict[str, Any]] = []
    if not days:
        return windows
    prev_end_pending = 0
    for start in range(0, len(days), window_size):
        chunk = days[start : start + window_size]
        lo = chunk[0]["day"]
        hi = chunk[-1]["day"]
        shipped = sum(d["shipped"] for d in chunk)
        arrived = sum(d["final_arrived"] for d in chunk)
        end_pending = chunk[-1]["end_pending"]
        end_waiting = chunk[-1]["end_waiting"]
        windows.append({
            "window": f"{lo}-{hi}",
            "lo": lo,
            "hi": hi,
            "carry_in_pending": prev_end_pending,
            "shipped": shipped,
            "final_arrived": arrived,
            "end_pending": end_pending,
            "end_waiting": end_waiting,
        })
        prev_end_pending = end_pending
    return windows


def run_c03_for_role(
    role: InfraRole,
    legacy_doc: dict[str, Any] | None,
    c02_summary: dict[str, Any],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Compare legacy audit output against ET-3b totals for the SAME raw JSONL SHA-256."""
    checks: list[dict[str, Any]] = []
    comp_rows: list[dict[str, Any]] = []
    prefix = f"c03:{role.role}"
    ev = {"run_id": role.run_id, "converter_version": INFRA_CONVERTER_VERSION}

    leg_ref = role.artifacts.get("legacy_audit")
    if leg_ref is None or legacy_doc is None:
        checks.append(make_check(
            f"{prefix}:provenance", "c03", "未実施",
            expected="legacy_audit linked to raw_jsonl SHA-256",
            actual="legacy_audit_not_provided",
            count=0, ng_count=0, evidence=ev,
        ))
        return checks, comp_rows

    raw_sha = role.artifacts["raw_jsonl"].sha256
    doc_target_sha = legacy_doc.get("target_raw_sha256")
    if leg_ref.target_raw_sha256 != raw_sha or doc_target_sha != raw_sha:
        checks.append(make_check(
            f"{prefix}:provenance", "c03", "未実施",
            expected=f"target_raw_sha256 == {raw_sha[:16]}...",
            actual=f"plan_ref={str(leg_ref.target_raw_sha256)[:16]}, doc={str(doc_target_sha)[:16]}",
            count=1, ng_count=1,
            notes="異なる原本hashの旧監査結果は照合不可（由来不一致）",
            evidence={**ev, "reason_code": "legacy_raw_hash_mismatch"},
        ))
        return checks, comp_rows

    checks.append(make_check(
        f"{prefix}:provenance", "c03", "OK",
        expected=f"target_raw_sha256 == {raw_sha[:16]}...",
        actual="matched",
        count=1, ng_count=0,
        evidence={**ev, "auditor_version": legacy_doc.get("auditor_version")},
    ))

    days = c02_summary.get("days", [])
    if not days:
        checks.append(make_check(
            f"{prefix}:full_period", "c03", "未実施",
            expected="daily records for C03 totals",
            actual="no_daily_records",
            count=0, ng_count=0, evidence=ev,
        ))
        return checks, comp_rows

    new_totals = {
        "shipped": sum(d["shipped"] for d in days),
        "final_arrived": sum(d["final_arrived"] for d in days),
        "end_pending": days[-1]["end_pending"],
        "end_waiting": days[-1]["end_waiting"],
    }
    full_label = f"{days[0]['day']}-{days[-1]['day']}"

    # Compare verdict + full-period counts + verdict/first_diff consistency
    fp_ng = 0
    fp_first: dict[str, Any] | None = None
    fp_count = 0

    raw_summary_only = legacy_doc.get("summary_only", False)
    if not isinstance(raw_summary_only, bool):
        fp_ng += 1
        fp_first = {
            "scope": "full_period",
            "window": full_label,
            "field": "summary_only",
            "expected_new": "bool",
            "legacy_reported": raw_summary_only,
            "run_id": role.run_id,
        }
        summary_only = False
    else:
        summary_only = raw_summary_only

    leg_verdict = legacy_doc.get("verdict")
    new_verdict = c02_summary.get("verdict")
    leg_fd = legacy_doc.get("first_diff")
    new_fd = c02_summary.get("first_diff")
    fp_count += 1
    if leg_verdict != new_verdict:
        fp_ng += 1
        if fp_first is None:
            fp_first = {
                "scope": "full_period",
                "window": full_label,
                "field": "verdict",
                "expected_new": new_verdict,
                "legacy_reported": leg_verdict,
                "run_id": role.run_id,
            }

    # Verdict vs first_diff internal consistency (reject OK + non-null first_diff even if summary_only)
    if leg_verdict == "OK" and leg_fd is not None:
        fp_count += 1
        fp_ng += 1
        if fp_first is None:
            fp_first = {
                "scope": "full_period",
                "window": full_label,
                "field": "legacy_verdict_first_diff_conflict",
                "expected_new": None,
                "legacy_reported": {"verdict": leg_verdict, "first_diff": leg_fd},
                "run_id": role.run_id,
            }

    leg_totals = legacy_doc.get("totals")
    if isinstance(leg_totals, dict):
        for k in COUNT_KEYS:
            if k not in leg_totals:
                continue
            fp_count += 1
            lv = leg_totals[k]
            nv = new_totals[k]
            diff = None if isinstance(lv, bool) or not isinstance(lv, (int, float)) else (float(lv) - float(nv))
            ok = not isinstance(lv, bool) and isinstance(lv, (int, float)) and lv == nv
            if not ok:
                fp_ng += 1
                if fp_first is None:
                    fp_first = {
                        "scope": "full_period",
                        "window": full_label,
                        "field": k,
                        "expected_new": nv,
                        "legacy_reported": lv,
                        "source_line": days[-1]["source_line"],
                        "run_id": role.run_id,
                    }
            comp_rows.append({
                "scope": "c03",
                "check_id": f"{prefix}:full_period",
                "role": role.role,
                "window": full_label,
                "metric": k,
                "baseline_value": nv,
                "candidate_value": lv,
                "abs_diff": abs(diff) if diff is not None else "",
                "unit": "count",
                "status": ("集計一致" if summary_only else "一致") if ok else "NG",
                "note": "legacy_summary_only" if summary_only else "",
            })
        if "total_cash" in leg_totals and days[-1].get("total_cash") is not None:
            fp_count += 1
            lv_raw = leg_totals["total_cash"]
            if isinstance(lv_raw, bool) or not isinstance(lv_raw, (int, float)) or not math.isfinite(float(lv_raw)):
                fp_ng += 1
                if fp_first is None:
                    fp_first = {
                        "scope": "full_period",
                        "window": full_label,
                        "field": "total_cash",
                        "expected_new": float(days[-1]["total_cash"]),
                        "legacy_reported": lv_raw,
                        "source_line": days[-1]["source_line"],
                        "run_id": role.run_id,
                    }
                comp_rows.append({
                    "scope": "c03",
                    "check_id": f"{prefix}:full_period",
                    "role": role.role,
                    "window": full_label,
                    "metric": "total_cash",
                    "baseline_value": float(days[-1]["total_cash"]),
                    "candidate_value": lv_raw,
                    "abs_diff": "",
                    "unit": "G",
                    "status": "NG",
                    "note": "invalid_cash_type",
                })
            else:
                lv = float(lv_raw)
                nv = float(days[-1]["total_cash"])
                ok = math.isclose(lv, nv, rel_tol=0.0, abs_tol=CASH_ABS_TOL)
                if not ok:
                    fp_ng += 1
                    if fp_first is None:
                        fp_first = {
                            "scope": "full_period",
                            "window": full_label,
                            "field": "total_cash",
                            "expected_new": nv,
                            "legacy_reported": lv,
                            "source_line": days[-1]["source_line"],
                            "run_id": role.run_id,
                        }
                comp_rows.append({
                    "scope": "c03",
                    "check_id": f"{prefix}:full_period",
                    "role": role.role,
                    "window": full_label,
                    "metric": "total_cash",
                    "baseline_value": nv,
                    "candidate_value": lv,
                    "abs_diff": abs(lv - nv),
                    "unit": "G",
                    "status": ("集計一致" if summary_only else "一致") if ok else "NG",
                    "note": "legacy_summary_only" if summary_only else "",
                })

    checks.append(make_check(
        f"{prefix}:full_period", "c03", "OK" if fp_ng == 0 else "NG",
        expected={"verdict": new_verdict, **new_totals},
        actual=(
            ("集計一致" if summary_only else "matched")
            if fp_ng == 0
            else f"ng={fp_ng}, first={fp_first.get('field') if fp_first else '?'}"
        ),
        count=fp_count, ng_count=fp_ng,
        first_diff=fp_first,
        notes="旧方式の集計のみの項目は集計一致に限定（初差・明細の一致は非保証）" if summary_only else "",
        evidence=ev,
    ))

    # Detailed-mode first_diff cross-check when both sides are NG
    if not summary_only and leg_verdict == "NG" and new_verdict == "NG":
        if not isinstance(leg_fd, dict):
            checks.append(make_check(
                f"{prefix}:first_diff", "c03", "NG",
                expected=new_fd,
                actual="legacy_ng_missing_first_diff",
                count=1, ng_count=1,
                first_diff={
                    "scope": "first_diff",
                    "field": "first_diff",
                    "expected_new": new_fd,
                    "legacy_reported": leg_fd,
                    "run_id": role.run_id,
                },
                evidence=ev,
            ))
        elif not isinstance(new_fd, dict):
            checks.append(make_check(
                f"{prefix}:first_diff", "c03", "未実施",
                expected="comparable first_diff on both sides",
                actual="new_first_diff_unavailable",
                count=0, ng_count=0,
                evidence=ev,
            ))
        else:
            comparable_keys = ("day", "source_line", "target_id", "reason", "field")
            overlap = [k for k in comparable_keys if k in leg_fd and k in new_fd]
            if not overlap:
                checks.append(make_check(
                    f"{prefix}:first_diff", "c03", "未実施",
                    expected=new_fd,
                    actual="no_comparable_first_diff_keys",
                    count=0, ng_count=0,
                    evidence={**ev, "legacy_keys": sorted(leg_fd.keys()), "new_keys": sorted(new_fd.keys())},
                ))
            else:
                fd_mismatches = [
                    {"key": k, "expected_new": new_fd[k], "legacy_reported": leg_fd[k]}
                    for k in overlap
                    if leg_fd[k] != new_fd[k]
                ]
                checks.append(make_check(
                    f"{prefix}:first_diff", "c03", "OK" if not fd_mismatches else "NG",
                    expected={k: new_fd[k] for k in overlap},
                    actual="matched" if not fd_mismatches else f"mismatch_keys={','.join(m['key'] for m in fd_mismatches)}",
                    count=len(overlap),
                    ng_count=len(fd_mismatches),
                    first_diff=None if not fd_mismatches else {
                        "scope": "first_diff",
                        "field": fd_mismatches[0]["key"],
                        "expected_new": fd_mismatches[0]["expected_new"],
                        "legacy_reported": fd_mismatches[0]["legacy_reported"],
                        "day": new_fd.get("day"),
                        "run_id": role.run_id,
                    },
                    evidence=ev,
                ))

    # 20-update windows comparison (carry over previous window's end_pending; reject duplicate/extra/missing windows)
    new_windows = _compute_windows(days, WINDOW_SIZE)
    leg_windows = legacy_doc.get("windows")
    if not isinstance(leg_windows, list) or not leg_windows:
        checks.append(make_check(
            f"{prefix}:windows", "c03", "未実施",
            expected=f"{len(new_windows)} windows (size={WINDOW_SIZE})",
            actual="legacy_windows_missing",
            count=0, ng_count=0, evidence=ev,
        ))
        return checks, comp_rows

    leg_by_w: dict[str, dict[str, Any]] = {}
    win_ng = 0
    win_count = 0
    win_first: dict[str, Any] | None = None
    expected_wkeys = {nw["window"] for nw in new_windows}

    for idx, w in enumerate(leg_windows):
        if not isinstance(w, dict):
            win_ng += 1
            if win_first is None:
                win_first = {"window": f"index:{idx}", "field": "window_entry_invalid", "expected_new": "dict", "legacy_reported": type(w).__name__, "run_id": role.run_id}
            continue
        wkey = w.get("window")
        if not isinstance(wkey, str) or wkey.strip() == "":
            win_ng += 1
            if win_first is None:
                win_first = {"window": f"index:{idx}", "field": "window_key_invalid", "expected_new": "non-empty str", "legacy_reported": wkey, "run_id": role.run_id}
            continue
        if wkey in leg_by_w:
            win_ng += 1
            if win_first is None:
                win_first = {
                    "window": wkey,
                    "field": "duplicate_window",
                    "expected_new": "unique window entry",
                    "legacy_reported": {"duplicate_index": idx, "entry": w},
                    "run_id": role.run_id,
                }
            continue
        leg_by_w[wkey] = w
        if wkey not in expected_wkeys:
            win_ng += 1
            if win_first is None:
                win_first = {
                    "window": wkey,
                    "field": "extra_window",
                    "expected_new": sorted(expected_wkeys),
                    "legacy_reported": wkey,
                    "run_id": role.run_id,
                }

    for nw in new_windows:
        wkey = nw["window"]
        lw = leg_by_w.get(wkey)
        if lw is None:
            win_ng += 1
            if win_first is None:
                win_first = {"window": wkey, "field": "missing_window", "expected_new": nw, "legacy_reported": "<MISSING>", "run_id": role.run_id}
            continue
        # Verify internal window carryover conservation
        if nw["carry_in_pending"] + nw["shipped"] - nw["final_arrived"] != nw["end_pending"]:
            win_ng += 1
            if win_first is None:
                win_first = {
                    "window": wkey,
                    "field": "carryover_conservation",
                    "expected_new": nw["carry_in_pending"] + nw["shipped"] - nw["final_arrived"],
                    "legacy_reported": nw["end_pending"],
                    "run_id": role.run_id,
                }
        for k in COUNT_KEYS:
            if k not in lw:
                continue
            win_count += 1
            ok = (not isinstance(lw[k], bool) and isinstance(lw[k], (int, float)) and lw[k] == nw[k])
            if not ok:
                win_ng += 1
                if win_first is None:
                    win_first = {
                        "window": wkey,
                        "field": k,
                        "expected_new": nw[k],
                        "legacy_reported": lw[k],
                        "run_id": role.run_id,
                    }
            comp_rows.append({
                "scope": "c03",
                "check_id": f"{prefix}:windows",
                "role": role.role,
                "window": wkey,
                "metric": k,
                "baseline_value": nw[k],
                "candidate_value": lw[k],
                "abs_diff": abs(float(lw[k]) - float(nw[k])) if isinstance(lw[k], (int, float)) and not isinstance(lw[k], bool) else "",
                "unit": "count",
                "status": ("集計一致" if summary_only else "一致") if ok else "NG",
                "note": f"carry_in_pending={nw['carry_in_pending']}",
            })

    checks.append(make_check(
        f"{prefix}:windows", "c03", "OK" if win_ng == 0 else "NG",
        expected=f"{len(new_windows)} unique windows matching (carryover preserved)",
        actual=f"checked={win_count}, ng={win_ng}" if win_ng == 0 else f"ng={win_ng}, first={win_first.get('field') if win_first else '?'}",
        count=win_count, ng_count=win_ng,
        first_diff=win_first,
        notes="旧方式の集計のみの項目は集計一致に限定" if summary_only else "",
        evidence=ev,
    ))
    return checks, comp_rows
