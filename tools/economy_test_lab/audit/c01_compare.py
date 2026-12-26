"""ET-3a C01 full-day common state and next-RNG regression comparator."""

from __future__ import annotations

import copy
from typing import Any

from ..checks import make_check
from .models import DailyStateRecord, DailyTrace
from .plan import ValidatedAuditPlan, ValidatedAuditRole


def _delete_dot_path(obj: dict[str, Any], dot_path: str) -> tuple[bool, Any]:
    """Remove a concrete registered dot-path from obj in place; return (existed, removed_value)."""
    parts = dot_path.split(".")
    cur: Any = obj
    for part in parts[:-1]:
        if not isinstance(cur, dict) or part not in cur:
            return False, None
        cur = cur[part]
    leaf = parts[-1]
    if isinstance(cur, dict) and leaf in cur:
        return True, cur.pop(leaf)
    return False, None


def _strict_values_equal(a: Any, b: Any) -> bool:
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        if isinstance(a, int) and isinstance(b, int):
            return a == b
        return abs(float(a) - float(b)) <= 1e-12
    if type(a) is not type(b):
        return False
    if isinstance(a, dict):
        if a.keys() != b.keys():
            return False
        return all(_strict_values_equal(a[k], b[k]) for k in a)
    if isinstance(a, list):
        if len(a) != len(b):
            return False
        return all(_strict_values_equal(x, y) for x, y in zip(a, b))
    return a == b


def _summarize_value(val: Any) -> Any:
    if val is None or isinstance(val, (bool, int, float)):
        return val
    if isinstance(val, str):
        return val if len(val) <= 96 else val[:93] + "..."
    if isinstance(val, list):
        return f"<list len={len(val)}>" if len(val) > 6 else [_summarize_value(x) for x in val]
    if isinstance(val, dict):
        keys = sorted(val.keys())
        if len(keys) > 6:
            return f"<dict keys={keys[:6]}... total={len(keys)}>"
        return {k: _summarize_value(val[k]) for k in keys}
    return str(val)


def _find_state_diffs(
    a: Any,
    b: Any,
    path: str,
    out: list[tuple[str, Any, Any]],
    *,
    limit: int = 32,
) -> None:
    if len(out) >= limit:
        return
    if isinstance(a, bool) or isinstance(b, bool):
        if type(a) is not type(b) or a != b:
            out.append((path, _summarize_value(a), _summarize_value(b)))
        return
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        if isinstance(a, int) and isinstance(b, int):
            if a != b:
                out.append((path, a, b))
        elif abs(float(a) - float(b)) > 1e-12:
            out.append((path, a, b))
        return
    if isinstance(a, dict) and isinstance(b, dict):
        all_keys = sorted(set(a.keys()) | set(b.keys()))
        for k in all_keys:
            if len(out) >= limit:
                return
            sub_path = f"{path}.{k}" if path else str(k)
            if k not in a:
                out.append((sub_path, "<missing>", _summarize_value(b[k])))
            elif k not in b:
                out.append((sub_path, _summarize_value(a[k]), "<missing>"))
            else:
                _find_state_diffs(a[k], b[k], sub_path, out, limit=limit)
        return
    if isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            out.append((f"{path}.__len__", len(a), len(b)))
        for idx, (xa, xb) in enumerate(zip(a, b)):
            if len(out) >= limit:
                return
            _find_state_diffs(xa, xb, f"{path}[{idx}]", out, limit=limit)
        return
    if type(a) is not type(b) or a != b:
        out.append((path, _summarize_value(a), _summarize_value(b)))


def _check_role_header(role_cfg: ValidatedAuditRole, trace: DailyTrace) -> list[dict[str, Any]]:
    h = trace.header
    mismatches: list[dict[str, Any]] = []
    pairs = (
        ("source_sha", role_cfg.source_sha, h.source_sha),
        ("mode", role_cfg.mode, h.mode),
        ("seed", role_cfg.seed, h.seed),
        ("initial_day", role_cfg.initial_day, h.initial_day),
        ("updates", role_cfg.updates, h.updates),
        ("instrumentation.enabled", role_cfg.instrumentation.enabled, h.instrumentation_enabled),
        ("instrumentation.detail", role_cfg.instrumentation.detail, h.instrumentation_detail),
    )
    for field_name, exp, act in pairs:
        if exp != act:
            mismatches.append({
                "day": role_cfg.initial_day,
                "role": role_cfg.role,
                "path": f"header.{field_name}",
                "expected": exp,
                "actual": act,
                "source": h.loc.to_dict(),
            })
    return mismatches


def run_c01_comparison(
    plan: ValidatedAuditPlan,
    baseline_trace: DailyTrace | None,
    candidate_trace: DailyTrace | None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Run C01 comparability, daily sequence, daily common state, daily next_rng, and footer checks."""
    scope = f"baseline_vs_candidate:{plan.comparison_kind}"
    checks: list[dict[str, Any]] = []
    meta: dict[str, Any] = {
        "comparison_kind": plan.comparison_kind,
        "excluded_paths": list(plan.excluded_paths),
        "excluded_diff_count": 0,
        "compared_days": 0,
    }

    if baseline_trace is None or candidate_trace is None:
        missing_roles = [
            r for r, tr in (("baseline", baseline_trace), ("candidate", candidate_trace)) if tr is None
        ]
        msg = f"C01比較に必要な daily_trace 資料が未指定です: {', '.join(missing_roles)}"
        for cid in ("c01_comparability", "c01_daily_sequence", "c01_daily_state", "c01_daily_rng", "c01_footer"):
            checks.append(make_check(
                cid,
                scope,
                "未実施",
                expected="both baseline and candidate daily_trace provided",
                actual=f"missing:{','.join(missing_roles)}",
                count=0,
                ng_count=0,
                notes=msg,
            ))
        return checks, meta

    base_role = plan.roles["baseline"]
    cand_role = plan.roles["candidate"]
    initial_day = base_role.initial_day
    updates = base_role.updates
    expected_days = list(range(initial_day + 1, initial_day + updates + 1))

    # 1. Header & comparability check
    comp_issues: list[dict[str, Any]] = []
    comp_issues.extend(_check_role_header(base_role, baseline_trace))
    comp_issues.extend(_check_role_header(cand_role, candidate_trace))
    if baseline_trace.header.seed != candidate_trace.header.seed:
        comp_issues.append({
            "day": initial_day,
            "path": "header.seed",
            "baseline_value": baseline_trace.header.seed,
            "candidate_value": candidate_trace.header.seed,
            "baseline_source": baseline_trace.header.loc.to_dict(),
            "candidate_source": candidate_trace.header.loc.to_dict(),
        })
    if (
        baseline_trace.header.initial_day != candidate_trace.header.initial_day
        or baseline_trace.header.updates != candidate_trace.header.updates
    ):
        comp_issues.append({
            "day": initial_day,
            "path": "header.range",
            "baseline_value": [baseline_trace.header.initial_day, baseline_trace.header.updates],
            "candidate_value": [candidate_trace.header.initial_day, candidate_trace.header.updates],
            "baseline_source": baseline_trace.header.loc.to_dict(),
            "candidate_source": candidate_trace.header.loc.to_dict(),
        })

    if comp_issues:
        checks.append(make_check(
            "c01_comparability",
            scope,
            "NG",
            expected="header metadata matches plan roles and comparison_kind contract",
            actual=f"{len(comp_issues)} comparability mismatch(es)",
            count=2,
            ng_count=len(comp_issues),
            first_diff=comp_issues[0],
            examples=comp_issues[:10],
            notes="seed・期間・設定・対象SHAの不整合",
        ))
    else:
        checks.append(make_check(
            "c01_comparability",
            scope,
            "OK",
            expected=f"seed={base_role.seed}, days={expected_days[0]}..{expected_days[-1]}, kind={plan.comparison_kind}",
            actual="matched",
            count=2,
            ng_count=0,
        ))

    # 2. Footer check (runs for both full_daily and terminal_only)
    footer_issues: list[dict[str, Any]] = []
    for role_name, tr in (("baseline", baseline_trace), ("candidate", candidate_trace)):
        if tr.footer is None:
            footer_issues.append({
                "day": expected_days[-1],
                "role": role_name,
                "reason": "missing_footer",
                "source": {"file": tr.rel_path, "line": len(tr.daily_records) + 1},
            })
            continue
        if tr.extra_footers:
            footer_issues.append({
                "day": expected_days[-1],
                "role": role_name,
                "reason": "duplicate_footer",
                "source": tr.extra_footers[0].to_dict(),
            })
        if tr.records_after_footer:
            footer_issues.append({
                "day": expected_days[-1],
                "role": role_name,
                "reason": "trailing_record_after_footer",
                "source": tr.records_after_footer[0].to_dict(),
            })
        if tr.footer.complete is not True:
            footer_issues.append({
                "day": tr.footer.final_day,
                "role": role_name,
                "reason": "footer_not_complete",
                "actual": tr.footer.complete,
                "source": tr.footer.loc.to_dict(),
            })
        if tr.footer.final_day != expected_days[-1]:
            footer_issues.append({
                "day": tr.footer.final_day,
                "role": role_name,
                "reason": "footer_final_day_mismatch",
                "expected": expected_days[-1],
                "actual": tr.footer.final_day,
                "source": tr.footer.loc.to_dict(),
            })
        if tr.header.trace_granularity == "full_daily" and tr.daily_records:
            last_rec = tr.daily_records[-1]
            if last_rec.day == tr.footer.final_day:
                if tr.footer.final_rng != last_rec.next_rng:
                    footer_issues.append({
                        "day": tr.footer.final_day,
                        "role": role_name,
                        "reason": "footer_rng_vs_last_daily_mismatch",
                        "expected": last_rec.next_rng,
                        "actual": tr.footer.final_rng,
                        "source": tr.footer.loc.to_dict(),
                    })
                if tr.footer.final_digest != last_rec.state_digest:
                    footer_issues.append({
                        "day": tr.footer.final_day,
                        "role": role_name,
                        "reason": "footer_digest_vs_last_daily_mismatch",
                        "expected": last_rec.state_digest,
                        "actual": tr.footer.final_digest,
                        "source": tr.footer.loc.to_dict(),
                    })

    if baseline_trace.footer is not None and candidate_trace.footer is not None:
        if baseline_trace.footer.final_digest != candidate_trace.footer.final_digest:
            footer_issues.append({
                "day": expected_days[-1],
                "path": "footer.final_digest",
                "baseline_value": baseline_trace.footer.final_digest,
                "candidate_value": candidate_trace.footer.final_digest,
                "baseline_source": baseline_trace.footer.loc.to_dict(),
                "candidate_source": candidate_trace.footer.loc.to_dict(),
            })
        if baseline_trace.footer.final_rng != candidate_trace.footer.final_rng:
            footer_issues.append({
                "day": expected_days[-1],
                "path": "footer.final_rng",
                "baseline_value": baseline_trace.footer.final_rng,
                "candidate_value": candidate_trace.footer.final_rng,
                "baseline_source": baseline_trace.footer.loc.to_dict(),
                "candidate_source": candidate_trace.footer.loc.to_dict(),
            })

    # 3. Terminal-only traces CANNOT certify full-day comparison (exit 3 via 未実施)
    if (
        baseline_trace.header.trace_granularity == "terminal_only"
        or candidate_trace.header.trace_granularity == "terminal_only"
    ):
        term_roles = [
            r for r, tr in (("baseline", baseline_trace), ("candidate", candidate_trace))
            if tr.header.trace_granularity == "terminal_only"
        ]
        note = "終端digest/summaryのみのため全日状態・次乱数比較は証拠不足（全日保証不可）"
        for cid in ("c01_daily_sequence", "c01_daily_state", "c01_daily_rng"):
            checks.append(make_check(
                cid,
                scope,
                "未実施",
                expected=f"full_daily records for days {expected_days[0]}..{expected_days[-1]}",
                actual=f"terminal_only:{','.join(term_roles)}",
                count=0,
                ng_count=0,
                notes=note,
            ))
        checks.append(make_check(
            "c01_footer",
            scope,
            "NG" if footer_issues else "OK",
            expected=f"complete=true, final_day={expected_days[-1]}, terminal digest & rng match",
            actual=f"{len(footer_issues)} issue(s)" if footer_issues else "terminal footer matched (full-day unverified)",
            count=2,
            ng_count=len(footer_issues),
            first_diff=footer_issues[0] if footer_issues else None,
            examples=footer_issues[:10],
            notes="終端一致のみでは全日保証になりません",
        ))
        return checks, meta

    # 4. Daily sequence continuity, uniqueness, and ascending order check
    seq_issues: list[dict[str, Any]] = []
    expected_set = set(expected_days)
    indexed_by_role: dict[str, dict[int, DailyStateRecord]] = {"baseline": {}, "candidate": {}}

    for role_name, tr in (("baseline", baseline_trace), ("candidate", candidate_trace)):
        seen_days: dict[int, DailyStateRecord] = {}
        dup_days: set[int] = set()
        prev_day: int | None = None
        for rec in tr.daily_records:
            d = rec.day
            if d not in expected_set:
                seq_issues.append({
                    "day": d,
                    "role": role_name,
                    "reason": "unexpected_day_out_of_range",
                    "expected_range": [expected_days[0], expected_days[-1]],
                    "actual_day": d,
                    "source": rec.loc.to_dict(),
                })
            if d in seen_days:
                dup_days.add(d)
                seq_issues.append({
                    "day": d,
                    "role": role_name,
                    "reason": "duplicate_day",
                    "first_line": seen_days[d].loc.line,
                    "duplicate_line": rec.loc.line,
                    "source": rec.loc.to_dict(),
                })
            else:
                if prev_day is not None and d < prev_day:
                    seq_issues.append({
                        "day": d,
                        "role": role_name,
                        "reason": "reversed_day_order",
                        "previous_day": prev_day,
                        "actual_day": d,
                        "source": rec.loc.to_dict(),
                    })
                seen_days[d] = rec
            prev_day = d

        for d in expected_days:
            if d not in seen_days:
                seq_issues.append({
                    "day": d,
                    "role": role_name,
                    "reason": "missing_day",
                    "expected_day": d,
                    "source": {"file": tr.rel_path, "line": 1},
                })
        indexed_by_role[role_name] = {d: r for d, r in seen_days.items() if d not in dup_days}

    seq_issues.sort(key=lambda x: (int(x.get("day", 0)), str(x.get("role", "")), str(x.get("reason", ""))))
    if seq_issues:
        checks.append(make_check(
            "c01_daily_sequence",
            scope,
            "NG",
            expected=f"strict ascending unique days {expected_days[0]}..{expected_days[-1]} ({len(expected_days)} days)",
            actual=f"{len(seq_issues)} sequence anomaly/anomalies",
            count=len(expected_days),
            ng_count=len(seq_issues),
            first_diff=seq_issues[0],
            examples=seq_issues[:10],
        ))
    else:
        checks.append(make_check(
            "c01_daily_sequence",
            scope,
            "OK",
            expected=f"strict ascending unique days {expected_days[0]}..{expected_days[-1]} ({len(expected_days)} days)",
            actual=f"all {len(expected_days)} days contiguous and ordered in both roles",
            count=len(expected_days),
            ng_count=0,
        ))

    # 5. Separate full-day common state comparison and full-day next_rng comparison
    state_diffs: list[dict[str, Any]] = []
    rng_diffs: list[dict[str, Any]] = []
    excluded_diff_count = 0
    compared_days = 0

    for d in expected_days:
        b_rec = indexed_by_role["baseline"].get(d)
        c_rec = indexed_by_role["candidate"].get(d)
        if b_rec is None or c_rec is None:
            continue
        compared_days += 1

        b_payload = copy.deepcopy({
            "state": b_rec.state,
            "timing": b_rec.timing,
            "detail": b_rec.detail,
        })
        c_payload = copy.deepcopy({
            "state": c_rec.state,
            "timing": c_rec.timing,
            "detail": c_rec.detail,
        })

        for ex_path in plan.excluded_paths:
            b_ex, b_val = _delete_dot_path(b_payload, ex_path)
            c_ex, c_val = _delete_dot_path(c_payload, ex_path)
            if (b_ex != c_ex) or (b_ex and not _strict_values_equal(b_val, c_val)):
                excluded_diff_count += 1

        day_field_diffs: list[tuple[str, Any, Any]] = []
        _find_state_diffs(b_payload, c_payload, "", day_field_diffs, limit=16)
        if not day_field_diffs and b_rec.state_digest != c_rec.state_digest:
            day_field_diffs.append(("state_digest", b_rec.state_digest, c_rec.state_digest))

        for f_path, b_val, c_val in day_field_diffs:
            state_diffs.append({
                "day": d,
                "path": f_path,
                "baseline_value": b_val,
                "candidate_value": c_val,
                "baseline_source": b_rec.loc.to_dict(),
                "candidate_source": c_rec.loc.to_dict(),
            })

        if b_rec.next_rng != c_rec.next_rng:
            rng_diffs.append({
                "day": d,
                "path": "next_rng",
                "baseline_value": b_rec.next_rng,
                "candidate_value": c_rec.next_rng,
                "baseline_source": b_rec.loc.to_dict(),
                "candidate_source": c_rec.loc.to_dict(),
            })

    meta["excluded_diff_count"] = excluded_diff_count
    meta["compared_days"] = compared_days

    if state_diffs:
        checks.append(make_check(
            "c01_daily_state",
            scope,
            "NG",
            expected=f"identical non-excluded state across all {len(expected_days)} days",
            actual=f"{len(state_diffs)} state diff(s) detected (first on day {state_diffs[0]['day']})",
            count=compared_days,
            ng_count=len(state_diffs),
            first_diff=state_diffs[0],
            examples=state_diffs[:10],
            notes=f"事前登録除外パス数={len(plan.excluded_paths)}, 除外差分数={excluded_diff_count}",
        ))
    else:
        checks.append(make_check(
            "c01_daily_state",
            scope,
            "OK",
            expected=f"identical non-excluded state across all {len(expected_days)} days",
            actual=f"all {compared_days} compared days matched (excluded_diffs={excluded_diff_count})",
            count=compared_days,
            ng_count=0,
            notes=f"事前登録除外パス: {', '.join(plan.excluded_paths) if plan.excluded_paths else 'なし'}",
        ))

    if rng_diffs:
        checks.append(make_check(
            "c01_daily_rng",
            scope,
            "NG",
            expected=f"identical daily next_rng across all {len(expected_days)} days",
            actual=f"{len(rng_diffs)} next_rng diff(s) detected (first on day {rng_diffs[0]['day']})",
            count=compared_days,
            ng_count=len(rng_diffs),
            first_diff=rng_diffs[0],
            examples=rng_diffs[:10],
        ))
    else:
        checks.append(make_check(
            "c01_daily_rng",
            scope,
            "OK",
            expected=f"identical daily next_rng across all {len(expected_days)} days",
            actual=f"all {compared_days} compared days matched",
            count=compared_days,
            ng_count=0,
        ))

    checks.append(make_check(
        "c01_footer",
        scope,
        "NG" if footer_issues else "OK",
        expected=f"single complete=true footer at day {expected_days[-1]} matching last daily state & rng",
        actual=f"{len(footer_issues)} footer issue(s)" if footer_issues else "both footers complete and matched",
        count=2,
        ng_count=len(footer_issues),
        first_diff=footer_issues[0] if footer_issues else None,
        examples=footer_issues[:10],
    ))

    return checks, meta
