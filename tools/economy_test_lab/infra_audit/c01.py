"""C01 streaming comparison for ET-3b (`5d-jsonl-v1`)."""

from __future__ import annotations

import math
from pathlib import Path
from typing import Any

from .constants import (
    CASH_ABS_TOL,
    COMPARISON_KIND_RULES,
    DEFAULT_OMIT_KEYS,
    DETAIL_OMIT_KEYS,
    INFRA_CONVERTER_VERSION,
    QTY_ABS_TOL,
    is_intentional_mode_diff,
    make_infra_check as make_check,
)
from .io_stream import iter_jsonl_records, parse_run_log
from .plan import InfraRole, ValidatedInfraPlan

# Float keys compared with cash or qty tolerance during state diff.
_CASH_KEYS = frozenset({"cash", "goods", "ask", "bid", "fee", "freight", "reserved_goods", "reserved_reward", "held_goods", "held_fee"})


def _strip_for_state(obj: Any, *, omit_keys: frozenset[str]) -> Any:
    if isinstance(obj, dict):
        return {k: _strip_for_state(v, omit_keys=omit_keys) for k, v in obj.items() if k not in omit_keys}
    if isinstance(obj, list):
        return [_strip_for_state(x, omit_keys=omit_keys) for x in obj]
    return obj


def _count_excluded_diffs(left: Any, right: Any, *, omit_keys: frozenset[str], path: str = "") -> int:
    count = 0
    if isinstance(left, dict) and isinstance(right, dict):
        all_keys = set(left.keys()) | set(right.keys())
        for k in all_keys:
            if k in omit_keys:
                if left.get(k) != right.get(k) or (k in left) != (k in right):
                    count += 1
            elif k in left and k in right:
                sub = f"{path}.{k}" if path else k
                count += _count_excluded_diffs(left[k], right[k], omit_keys=omit_keys, path=sub)
    elif isinstance(left, list) and isinstance(right, list):
        for i, (lv, rv) in enumerate(zip(left, right)):
            count += _count_excluded_diffs(lv, rv, omit_keys=omit_keys, path=f"{path}[{i}]")
    return count


def _find_first_diff(left: Any, right: Any, path: str = "") -> dict[str, Any] | None:
    if isinstance(left, bool) != isinstance(right, bool):
        return {"path": path or "<root>", "baseline": left, "candidate": right}
    if isinstance(left, (int, float)) and isinstance(right, (int, float)):
        leaf = path.rsplit(".", 1)[-1].split("[", 1)[0]
        if isinstance(left, float) or isinstance(right, float):
            tol = CASH_ABS_TOL if leaf in _CASH_KEYS else QTY_ABS_TOL
            if not math.isclose(float(left), float(right), rel_tol=0.0, abs_tol=tol):
                return {"path": path or "<root>", "baseline": left, "candidate": right, "abs_diff": abs(float(left) - float(right))}
            return None
        if left != right:
            return {"path": path or "<root>", "baseline": left, "candidate": right}
        return None
    if type(left) is not type(right):
        return {"path": path or "<root>", "baseline": left, "candidate": right}
    if isinstance(left, dict):
        l_keys = set(left.keys())
        r_keys = set(right.keys())
        for k in sorted(l_keys | r_keys):
            sub = f"{path}.{k}" if path else k
            if k not in l_keys:
                return {"path": sub, "baseline": "<MISSING>", "candidate": right[k]}
            if k not in r_keys:
                return {"path": sub, "baseline": left[k], "candidate": "<MISSING>"}
            d = _find_first_diff(left[k], right[k], sub)
            if d is not None:
                return d
        return None
    if isinstance(left, list):
        if len(left) != len(right):
            return {"path": f"{path}.<len>", "baseline": len(left), "candidate": len(right)}
        for i, (lv, rv) in enumerate(zip(left, right)):
            d = _find_first_diff(lv, rv, f"{path}[{i}]")
            if d is not None:
                return d
        return None
    if left != right:
        return {"path": path or "<root>", "baseline": left, "candidate": right}
    return None


def _is_footer(obj: dict[str, Any]) -> bool:
    return obj.get("record_type") == "footer" or ("complete" in obj and "day" in obj and "shipment" not in obj)


def _is_header(obj: dict[str, Any], line_no: int) -> bool:
    return obj.get("record_type") == "header" or (line_no == 1 and "initial" in obj)


def _extract_rng_obs(obj: dict[str, Any]) -> dict[str, Any] | None:
    has_state = "next_rng_state" in obj
    has_output = "next_rng_output" in obj
    has_legacy = "next_rng" in obj
    if not (has_state or has_output or has_legacy):
        return None
    consuming = obj.get("rng_consuming")
    stage = obj.get("rng_stage")
    gen = obj.get("rng_generator")
    if has_state:
        kind = "state"
        val = obj["next_rng_state"]
    elif has_output:
        kind = "output"
        val = obj["next_rng_output"]
    else:
        kind = "unspecified"
        val = obj["next_rng"]
    return {
        "kind": kind,
        "value": val,
        "stage": stage,
        "generator": gen,
        "consuming": consuming,
    }


def _check_header_provenance(role: InfraRole, header: dict[str, Any]) -> list[str]:
    issues: list[str] = []
    if "seed" in header and header["seed"] != role.seed:
        issues.append(f"{role.role}.seed: header={header['seed']} != plan={role.seed}")
    init = header.get("initial")
    if isinstance(init, dict) and "day" in init and init["day"] != role.initial_day:
        issues.append(f"{role.role}.initial.day: header={init['day']} != plan={role.initial_day}")
    master = header.get("master")
    if isinstance(master, dict) and "fingerprint" in master and master["fingerprint"] != role.master_fingerprint:
        issues.append(f"{role.role}.master.fingerprint mismatch")
    if "geo" in header and header["geo"] != role.geo_fingerprint:
        issues.append(f"{role.role}.geo mismatch")
    return issues


def run_c01(
    plan: ValidatedInfraPlan,
    paths_by_role: dict[str, dict[str, Path]],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Run streaming C01 comparison. Returns (checks, comparison_csv_rows)."""
    checks: list[dict[str, Any]] = []
    comp_rows: list[dict[str, Any]] = []
    rule = COMPARISON_KIND_RULES[plan.comparison_kind]

    base = plan.roles["baseline"]
    cand = plan.roles.get("candidate")
    base_raw = paths_by_role["baseline"]["raw_jsonl"]
    base_log = parse_run_log(paths_by_role["baseline"]["run_log"], base.artifacts["run_log"].rel_path)

    # Single-role C01 mode: only terminal + provenance check
    if cand is None:
        h_obj: dict[str, Any] | None = None
        f_obj: dict[str, Any] | None = None
        f_line = 0
        last_digest: str | None = None
        day_count = 0
        for ln, obj in iter_jsonl_records(base_raw, base.artifacts["raw_jsonl"].rel_path):
            if _is_header(obj, ln):
                h_obj = obj
            elif _is_footer(obj):
                f_obj = obj
                f_line = ln
            else:
                day_count += 1
                if isinstance(obj.get("digest"), str):
                    last_digest = obj["digest"]
        prov_issues = _check_header_provenance(base, h_obj) if h_obj else ["baseline header missing"]
        if prov_issues:
            checks.append(make_check(
                "c01:provenance", "c01", "未実施",
                expected="plan matches header provenance",
                actual="; ".join(prov_issues),
                count=1, ng_count=1,
                evidence={"run_id": base.run_id, "source_line": 1, "converter_version": INFRA_CONVERTER_VERSION},
            ))
        else:
            checks.append(make_check(
                "c01:provenance", "c01", "OK",
                expected="plan matches header provenance",
                actual="matched",
                count=1, ng_count=0,
                evidence={"run_id": base.run_id, "source_line": 1, "converter_version": INFRA_CONVERTER_VERSION},
            ))
        exp_final_day = base.initial_day + base.updates
        term_ok = (
            f_obj is not None
            and f_obj.get("complete") is True
            and f_obj.get("day") == exp_final_day
            and (base.final_rng is None or f_obj.get("rng") == base.final_rng)
            and base_log["error_count"] == 0
            and (exp_final_day in base_log["pass_days"])
            and (last_digest is None or last_digest == base.final_digest)
        )
        checks.append(make_check(
            "c01:terminal", "c01", "OK" if term_ok else "NG",
            expected={"complete": True, "day": exp_final_day, "rng": base.final_rng, "digest": base.final_digest, "error_count": 0},
            actual={
                "complete": f_obj.get("complete") if f_obj else None,
                "day": f_obj.get("day") if f_obj else None,
                "rng": f_obj.get("rng") if f_obj else None,
                "digest": last_digest,
                "error_count": base_log["error_count"],
                "pass_days": base_log["pass_days"][-3:],
            },
            count=1, ng_count=0 if term_ok else 1,
            first_diff=None if term_ok else {"day": exp_final_day, "source_line": f_line, "reason": "terminal_or_log_mismatch"},
            evidence={"run_id": base.run_id, "source_line": f_line, "converter_version": INFRA_CONVERTER_VERSION},
        ))
        if base.trace_granularity == "terminal_only" or day_count == 0:
            checks.append(make_check(
                "c01:daily_state", "c01", "未実施",
                expected=f"{base.updates} daily records",
                actual="terminal_only_no_daily_records",
                count=0, ng_count=0,
                evidence={"run_id": base.run_id, "converter_version": INFRA_CONVERTER_VERSION},
            ))
            checks.append(make_check(
                "c01:daily_rng", "c01", "未実施",
                expected="non-consuming daily RNG",
                actual="footer_rng_only",
                count=0, ng_count=0,
                evidence={"run_id": base.run_id, "converter_version": INFRA_CONVERTER_VERSION},
            ))
        return checks, comp_rows

    # Two-role comparison: baseline vs candidate
    cand_raw = paths_by_role["candidate"]["raw_jsonl"]
    cand_log = parse_run_log(paths_by_role["candidate"]["run_log"], cand.artifacts["run_log"].rel_path)

    allowed_pairs = rule["allowed_mode_pairs"]  # type: ignore[assignment]
    intentional_diff = is_intentional_mode_diff(base.settings.mode, cand.settings.mode, allowed_pairs)  # type: ignore[arg-type]

    omit_keys = DEFAULT_OMIT_KEYS | (DETAIL_OMIT_KEYS if rule["strip_detail_blocks"] else frozenset())

    # Validate rule-level settings differences (provenance)
    prov_ng: list[str] = []
    if rule["required_initial_day"] is not None:
        if base.initial_day != rule["required_initial_day"] or cand.initial_day != rule["required_initial_day"]:
            prov_ng.append(f"initial_day must be {rule['required_initial_day']}")
    if rule["required_updates"] is not None:
        if base.updates != rule["required_updates"] or cand.updates != rule["required_updates"]:
            prov_ng.append(f"updates must be {rule['required_updates']}")
    if base.seed != cand.seed:
        prov_ng.append(f"seed mismatch: {base.seed} vs {cand.seed}")
    if base.initial_day != cand.initial_day or base.updates != cand.updates:
        prov_ng.append("initial_day/updates mismatch between baseline and candidate")
    if rule["same_code_sha"] and base.target_code_sha != cand.target_code_sha:
        prov_ng.append("target_code_sha must match for this comparison_kind")
    if not rule["allow_instrumentation_enabled_diff"] and base.settings.instrumentation_enabled != cand.settings.instrumentation_enabled:
        prov_ng.append("instrumentation.enabled diff not permitted")
    if not rule["allow_instrumentation_detail_diff"] and base.settings.instrumentation_detail != cand.settings.instrumentation_detail:
        prov_ng.append("instrumentation.detail diff not permitted")
    if base.master_fingerprint != cand.master_fingerprint or base.geo_fingerprint != cand.geo_fingerprint:
        prov_ng.append("master/geo fingerprint mismatch between roles")

    # Stream both JSONL files simultaneously
    b_iter = iter_jsonl_records(base_raw, base.artifacts["raw_jsonl"].rel_path)
    c_iter = iter_jsonl_records(cand_raw, cand.artifacts["raw_jsonl"].rel_path)

    b_header: dict[str, Any] | None = None
    c_header: dict[str, Any] | None = None
    b_footer: dict[str, Any] | None = None
    c_footer: dict[str, Any] | None = None
    b_footer_line = 0
    c_footer_line = 0
    b_last_digest: str | None = None
    c_last_digest: str | None = None

    b_daily_count = 0
    c_daily_count = 0
    excluded_diff_total = 0

    day_cont_first_diff: dict[str, Any] | None = None
    day_cont_ng = 0

    state_first_diff: dict[str, Any] | None = None
    state_diverged_days: list[int] = []
    state_reconverged_day: int | None = None
    state_currently_diverged = False

    rng_comparable_days = 0
    rng_unavailable_reason: str | None = None
    rng_first_diff: dict[str, Any] | None = None
    rng_diverged_days: list[int] = []
    rng_reconverged_day: int | None = None
    rng_currently_diverged = False

    terminal_only = (base.trace_granularity == "terminal_only" or cand.trace_granularity == "terminal_only")
    exp_updates = base.updates

    # Separate headers, daily rows, footers streaming without storing all days
    b_eof = False
    c_eof = False
    step_idx = 0
    while True:
        b_item = next(b_iter, None) if not b_eof else None
        c_item = next(c_iter, None) if not c_eof else None
        if b_item is None:
            b_eof = True
        if c_item is None:
            c_eof = True
        if b_eof and c_eof:
            break

        b_ln, b_obj = b_item if b_item is not None else (0, None)
        c_ln, c_obj = c_item if c_item is not None else (0, None)

        if b_obj is not None and _is_header(b_obj, b_ln) and b_header is None:
            b_header = b_obj
            if c_obj is not None and _is_header(c_obj, c_ln) and c_header is None:
                c_header = c_obj
                continue
        if c_obj is not None and _is_header(c_obj, c_ln) and c_header is None:
            c_header = c_obj
            if b_obj is None:
                continue

        if b_obj is not None and _is_footer(b_obj):
            b_footer = b_obj
            b_footer_line = b_ln
            b_obj = None
        if c_obj is not None and _is_footer(c_obj):
            c_footer = c_obj
            c_footer_line = c_ln
            c_obj = None
        if b_obj is None and c_obj is None:
            continue

        step_idx += 1
        exp_day = base.initial_day + step_idx
        if b_obj is not None:
            b_daily_count += 1
            if isinstance(b_obj.get("digest"), str):
                b_last_digest = b_obj["digest"]
        if c_obj is not None:
            c_daily_count += 1
            if isinstance(c_obj.get("digest"), str):
                c_last_digest = c_obj["digest"]

        # Day continuity check
        b_day = b_obj.get("day") if b_obj is not None else None
        c_day = c_obj.get("day") if c_obj is not None else None
        if b_day != exp_day or c_day != exp_day:
            day_cont_ng += 1
            if day_cont_first_diff is None:
                day_cont_first_diff = {
                    "day": exp_day,
                    "baseline_day": b_day,
                    "candidate_day": c_day,
                    "baseline_line": b_ln,
                    "candidate_line": c_ln,
                    "reason": "missing_or_out_of_order_day",
                }
            # If one side is shorter, stop state/rng comparison for that mismatched pair
            if b_obj is None or c_obj is None:
                continue

        if intentional_diff:
            continue

        # Excluded diff count (timing/detail)
        excluded_diff_total += _count_excluded_diffs(b_obj, c_obj, omit_keys=omit_keys)

        # Daily state comparison (excluding pre-registered omit keys + RNG keys)
        b_clean = _strip_for_state(b_obj, omit_keys=omit_keys)
        c_clean = _strip_for_state(c_obj, omit_keys=omit_keys)
        s_diff = _find_first_diff(b_clean, c_clean)
        cur_day = b_day if isinstance(b_day, int) else exp_day
        if s_diff is not None:
            state_diverged_days.append(cur_day)
            state_currently_diverged = True
            state_reconverged_day = None
            if state_first_diff is None:
                state_first_diff = {
                    "day": cur_day,
                    "baseline_line": b_ln,
                    "candidate_line": c_ln,
                    "run_id": cand.run_id,
                    **s_diff,
                }
        else:
            if state_currently_diverged:
                state_reconverged_day = cur_day
                state_currently_diverged = False

        # Daily RNG observation check (strictly non-consuming, same kind, same stage, same generator)
        b_rng = _extract_rng_obs(b_obj)
        c_rng = _extract_rng_obs(c_obj)
        if b_rng is None or c_rng is None:
            if rng_unavailable_reason is None:
                rng_unavailable_reason = "missing_daily_rng_observation_on_one_or_both_sides"
        elif b_rng["consuming"] is not False or c_rng["consuming"] is not False:
            if rng_unavailable_reason is None:
                rng_unavailable_reason = "rng_observation_not_marked_non_consuming"
        elif b_rng["kind"] != c_rng["kind"] or b_rng["kind"] == "unspecified":
            if rng_unavailable_reason is None:
                rng_unavailable_reason = f"rng_kind_mismatch_or_unspecified({b_rng['kind']} vs {c_rng['kind']})"
        elif not b_rng["stage"] or b_rng["stage"] != c_rng["stage"]:
            if rng_unavailable_reason is None:
                rng_unavailable_reason = f"rng_stage_mismatch({b_rng['stage']} vs {c_rng['stage']})"
        elif not b_rng["generator"] or b_rng["generator"] != c_rng["generator"]:
            if rng_unavailable_reason is None:
                rng_unavailable_reason = f"rng_generator_mismatch({b_rng['generator']} vs {c_rng['generator']})"
        else:
            rng_comparable_days += 1
            if b_rng["value"] != c_rng["value"]:
                rng_diverged_days.append(cur_day)
                rng_currently_diverged = True
                rng_reconverged_day = None
                if rng_first_diff is None:
                    rng_first_diff = {
                        "day": cur_day,
                        "kind": b_rng["kind"],
                        "stage": b_rng["stage"],
                        "generator": b_rng["generator"],
                        "baseline": b_rng["value"],
                        "candidate": c_rng["value"],
                        "baseline_line": b_ln,
                        "candidate_line": c_ln,
                        "run_id": cand.run_id,
                    }
            else:
                if rng_currently_diverged:
                    rng_reconverged_day = cur_day
                    rng_currently_diverged = False

    # Validate header provenance against plan
    if b_header is None or c_header is None:
        prov_ng.append("missing JSONL header on baseline or candidate")
    else:
        prov_ng.extend(_check_header_provenance(base, b_header))
        prov_ng.extend(_check_header_provenance(cand, c_header))

    # Emit c01:provenance
    checks.append(make_check(
        "c01:provenance", "c01", "OK" if not prov_ng else "未実施",
        expected="provenance and allowed settings diff valid",
        actual="matched" if not prov_ng else "; ".join(prov_ng),
        count=2, ng_count=len(prov_ng),
        evidence={"baseline_run_id": base.run_id, "candidate_run_id": cand.run_id, "converter_version": INFRA_CONVERTER_VERSION},
    ))

    # Emit c01:terminal (works even for terminal_only!)
    exp_final_day = base.initial_day + exp_updates
    term_mismatches: list[str] = []
    if b_footer is None or c_footer is None:
        term_mismatches.append("missing_footer")
    else:
        if b_footer.get("complete") is not True or c_footer.get("complete") is not True:
            term_mismatches.append("footer_complete_false")
        if b_footer.get("day") != exp_final_day or c_footer.get("day") != exp_final_day:
            term_mismatches.append(f"footer_day_mismatch({b_footer.get('day')},{c_footer.get('day')},exp={exp_final_day})")
        if not intentional_diff and b_footer.get("rng") != c_footer.get("rng"):
            term_mismatches.append(f"footer_rng_mismatch({b_footer.get('rng')} vs {c_footer.get('rng')})")
        if not intentional_diff and b_last_digest is not None and c_last_digest is not None and b_last_digest != c_last_digest:
            term_mismatches.append("final_digest_mismatch")
    if base_log["error_count"] > 0 or cand_log["error_count"] > 0:
        term_mismatches.append(f"log_errors(base={base_log['error_count']},cand={cand_log['error_count']})")
    if exp_final_day not in base_log["pass_days"] or exp_final_day not in cand_log["pass_days"]:
        term_mismatches.append(f"log_missing_pass_day_{exp_final_day}")

    checks.append(make_check(
        "c01:terminal", "c01", "OK" if not term_mismatches else "NG",
        expected={"complete": True, "day": exp_final_day, "error_count": 0},
        actual="matched" if not term_mismatches else "; ".join(term_mismatches),
        count=1, ng_count=len(term_mismatches),
        first_diff=None if not term_mismatches else {
            "day": exp_final_day,
            "baseline_line": b_footer_line,
            "candidate_line": c_footer_line,
            "reason": "; ".join(term_mismatches),
        },
        evidence={"baseline_run_id": base.run_id, "candidate_run_id": cand.run_id, "converter_version": INFRA_CONVERTER_VERSION},
    ))

    # Intentional mode diff (e.g., I5 vs I7) -> never enforce state equality
    if intentional_diff:
        checks.append(make_check(
            "c01:daily_state", "c01", "対象外",
            expected="same-semantics mode pair",
            actual=f"intentional_mode_diff({base.settings.mode} vs {cand.settings.mode})",
            count=0, ng_count=0,
            notes="意図的な方式差（例: I5対I7）に状態一致を課さない",
            evidence={"baseline_mode": base.settings.mode, "candidate_mode": cand.settings.mode},
        ))
        checks.append(make_check(
            "c01:daily_rng", "c01", "対象外",
            expected="same-semantics mode pair",
            actual=f"intentional_mode_diff({base.settings.mode} vs {cand.settings.mode})",
            count=0, ng_count=0,
            evidence={"baseline_mode": base.settings.mode, "candidate_mode": cand.settings.mode},
        ))
        return checks, comp_rows

    if terminal_only or (b_daily_count == 0 and c_daily_count == 0):
        checks.append(make_check(
            "c01:daily_state", "c01", "未実施",
            expected=f"{exp_updates} daily records",
            actual="terminal_only_no_daily_records",
            count=0, ng_count=0,
            evidence={"converter_version": INFRA_CONVERTER_VERSION},
        ))
        checks.append(make_check(
            "c01:daily_rng", "c01", "未実施",
            expected="non-consuming daily RNG",
            actual="footer_rng_only",
            count=0, ng_count=0,
            evidence={"converter_version": INFRA_CONVERTER_VERSION},
        ))
        return checks, comp_rows

    # Day continuity
    if b_daily_count != exp_updates or c_daily_count != exp_updates:
        if day_cont_first_diff is None:
            day_cont_first_diff = {
                "day": base.initial_day + min(b_daily_count, c_daily_count) + 1,
                "baseline_days": b_daily_count,
                "candidate_days": c_daily_count,
                "expected_days": exp_updates,
                "reason": "day_count_mismatch",
            }
        day_cont_ng += 1

    checks.append(make_check(
        "c01:day_continuity", "c01", "OK" if day_cont_ng == 0 else "NG",
        expected=f"{exp_updates} consecutive days ({base.initial_day + 1}..{exp_final_day})",
        actual=f"base={b_daily_count}, cand={c_daily_count}, ng={day_cont_ng}",
        count=max(b_daily_count, c_daily_count, exp_updates),
        ng_count=day_cont_ng,
        first_diff=day_cont_first_diff,
        evidence={"baseline_run_id": base.run_id, "candidate_run_id": cand.run_id, "converter_version": INFRA_CONVERTER_VERSION},
    ))

    # Daily state check (with reconvergence tracking)
    checks.append(make_check(
        "c01:daily_state", "c01", "OK" if state_first_diff is None else "NG",
        expected=f"{exp_updates} days identical (excluding pre-registered timing/detail)",
        actual=(
            f"matched={b_daily_count}" if state_first_diff is None
            else f"diverged_days={len(state_diverged_days)}, first_day={state_first_diff['day']}, reconverged_day={state_reconverged_day}"
        ),
        count=min(b_daily_count, c_daily_count),
        ng_count=len(state_diverged_days),
        first_diff=state_first_diff,
        evidence={
            "baseline_run_id": base.run_id,
            "candidate_run_id": cand.run_id,
            "diverged_days": state_diverged_days[:10],
            "reconverged_day": state_reconverged_day,
            "converter_version": INFRA_CONVERTER_VERSION,
        },
    ))
    comp_rows.append({
        "scope": "c01",
        "check_id": "c01:daily_state",
        "role": "baseline_vs_candidate",
        "window": f"{base.initial_day + 1}-{exp_final_day}",
        "metric": "diverged_days",
        "baseline_value": 0,
        "candidate_value": len(state_diverged_days),
        "abs_diff": len(state_diverged_days),
        "unit": "days",
        "status": "OK" if state_first_diff is None else "NG",
        "note": f"reconverged_day={state_reconverged_day}" if state_reconverged_day is not None else "",
    })

    # Excluded timing/detail diff count
    checks.append(make_check(
        "c01:excluded_diff", "c01", "OK",
        expected="only pre-registered excluded paths may differ",
        actual=f"excluded_diff_count={excluded_diff_total}",
        count=excluded_diff_total, ng_count=0,
        evidence={"excluded_paths": list(plan.excluded_paths), "converter_version": INFRA_CONVERTER_VERSION},
    ))

    # Daily RNG check
    if rng_unavailable_reason is not None or rng_comparable_days < min(b_daily_count, c_daily_count):
        checks.append(make_check(
            "c01:daily_rng", "c01", "未実施",
            expected="non-consuming same-stage same-generator daily RNG on both sides",
            actual=rng_unavailable_reason or "incomplete_daily_rng_coverage",
            count=rng_comparable_days, ng_count=0,
            notes="footer.rngのみ・片側欠落・消費観測の場合は補完せず未実施",
            evidence={"comparable_days": rng_comparable_days, "converter_version": INFRA_CONVERTER_VERSION},
        ))
    else:
        checks.append(make_check(
            "c01:daily_rng", "c01", "OK" if rng_first_diff is None else "NG",
            expected=f"{rng_comparable_days} days identical RNG",
            actual=(
                f"matched={rng_comparable_days}" if rng_first_diff is None
                else f"diverged_days={len(rng_diverged_days)}, first_day={rng_first_diff['day']}, reconverged_day={rng_reconverged_day}"
            ),
            count=rng_comparable_days,
            ng_count=len(rng_diverged_days),
            first_diff=rng_first_diff,
            evidence={
                "diverged_days": rng_diverged_days[:10],
                "reconverged_day": rng_reconverged_day,
                "converter_version": INFRA_CONVERTER_VERSION,
            },
        ))
        comp_rows.append({
            "scope": "c01",
            "check_id": "c01:daily_rng",
            "role": "baseline_vs_candidate",
            "window": f"{base.initial_day + 1}-{exp_final_day}",
            "metric": "rng_diverged_days",
            "baseline_value": 0,
            "candidate_value": len(rng_diverged_days),
            "abs_diff": len(rng_diverged_days),
            "unit": "days",
            "status": "OK" if rng_first_diff is None else "NG",
            "note": f"reconverged_day={rng_reconverged_day}" if rng_reconverged_day is not None else "",
        })

    return checks, comp_rows
