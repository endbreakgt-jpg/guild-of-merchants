"""Reference table reconciliation and baseline-vs-candidate comparison for ET-1."""

from __future__ import annotations

from typing import Any

from .checks import make_check
from .constants import FILL_TOLERANCE_PT, METRIC_DEFS


def compare_metrics_vs_reference(
    selected_modes: tuple[str, ...],
    windows: tuple[tuple[int, int], ...],
    selected_metrics: tuple[str, ...],
    computed_index: dict[tuple[str, int, int, str], dict[str, Any]],
    ref_by_key: dict[tuple[str, int, int], dict[str, Any]],
    *,
    expected_def_version: str | None = None,
    actual_def_version: str | None = None,
) -> tuple[list[dict[str, Any]], list[tuple[str, int, int]]]:
    """Compare independently aggregated metrics against reference comparison.csv rows."""
    mismatches: list[dict[str, Any]] = []
    missing_windows: list[tuple[str, int, int]] = []
    compared_count = 0

    if expected_def_version is not None and actual_def_version is not None and expected_def_version != actual_def_version:
        return [make_check(
            "reference_compare",
            "all_windows",
            "NG",
            expected=expected_def_version,
            actual=actual_def_version,
            count=0,
            ng_count=1,
            first_diff={"reason": "definition_version_mismatch", "expected": expected_def_version, "actual": actual_def_version},
            examples=[{"reason": "definition_version_mismatch", "expected": expected_def_version, "actual": actual_def_version}],
        )], missing_windows

    for mode in selected_modes:
        for lo, hi in windows:
            ref_row = ref_by_key.get((mode, lo, hi))
            if ref_row is None:
                missing_windows.append((mode, lo, hi))
                continue
            for metric in selected_metrics:
                rec = computed_index.get((mode, lo, hi, metric))
                actual = None if rec is None else rec["value"]
                expected = ref_row[metric]
                compared_count += 1
                if actual is None:
                    mismatches.append({
                        "mode": mode,
                        "window": f"{lo}-{hi}",
                        "lo": lo,
                        "hi": hi,
                        "column": metric,
                        "ref_line": ref_row["line"],
                        "expected": expected,
                        "actual": None,
                        "diff": None,
                        "reason": "computed_missing",
                    })
                    continue
                diff = float(actual) - float(expected)
                tol = FILL_TOLERANCE_PT if metric == "fill" else 0.0
                if abs(diff) > tol:
                    mismatches.append({
                        "mode": mode,
                        "window": f"{lo}-{hi}",
                        "lo": lo,
                        "hi": hi,
                        "column": metric,
                        "ref_line": ref_row["line"],
                        "expected": expected,
                        "actual": actual,
                        "diff": diff,
                        "tolerance": tol,
                        "reason": "reference_value_mismatch",
                    })

    checks: list[dict[str, Any]] = []
    if mismatches:
        checks.append(make_check(
            "reference_compare",
            "selected_modes_and_windows",
            "NG",
            expected="exact match for counts/us; abs diff <= 1e-8 pt for fill",
            actual=f"{len(mismatches)} mismatch(es) across {compared_count} cells",
            count=compared_count,
            ng_count=len(mismatches),
            first_diff=mismatches[0],
            examples=mismatches,
        ))
    elif compared_count > 0:
        checks.append(make_check(
            "reference_compare",
            "selected_modes_and_windows",
            "OK",
            expected="exact match for counts/us; abs diff <= 1e-8 pt for fill",
            actual=f"matched {compared_count}/{compared_count} cells",
            count=compared_count,
            ng_count=0,
        ))

    if missing_windows:
        missing_ex = [{"mode": m, "lo": lo, "hi": hi, "reason": "reference_window_missing"} for m, lo, hi in missing_windows]
        checks.append(make_check(
            "reference_window_coverage",
            "selected_windows",
            "未実施",
            expected="reference comparison.csv contains (mode, lo, hi)",
            actual=f"{len(missing_windows)} window(s) missing in reference table (partial result)",
            count=len(selected_modes) * len(windows),
            ng_count=0,
            first_diff=missing_ex[0],
            examples=missing_ex,
            notes="日別から計算できた値は部分結果として出力。参照照合は証拠不足(3)。",
        ))

    return checks, missing_windows


def compare_candidate_to_baseline(
    baseline: str,
    candidates: tuple[str, ...],
    windows: tuple[tuple[int, int], ...],
    selected_metrics: tuple[str, ...],
    computed_index: dict[tuple[str, int, int, str], dict[str, Any]],
    ref_by_key: dict[tuple[str, int, int], dict[str, Any]],
    *,
    source_sha: str,
    definition_version: str,
    baseline_meta: dict[str, str] | None = None,
    candidate_metas: dict[str, dict[str, str]] | None = None,
) -> list[dict[str, Any]]:
    """Compute candidate - baseline deltas cleanly, never masking uncomparable values as 0."""
    rows: list[dict[str, Any]] = []
    for cand in candidates:
        meta_mismatch_reason = ""
        if baseline_meta is not None and candidate_metas is not None:
            cm = candidate_metas.get(cand)
            if cm is not None:
                for k in ("definition_version", "source_sha", "seed"):
                    if baseline_meta.get(k) != cm.get(k):
                        meta_mismatch_reason = f"metadata_mismatch:{k}"
                        break
        for lo, hi in windows:
            b_ref = ref_by_key.get((baseline, lo, hi))
            c_ref = ref_by_key.get((cand, lo, hi))
            for metric in selected_metrics:
                meta = METRIC_DEFS[metric]
                b_rec = computed_index.get((baseline, lo, hi, metric))
                c_rec = computed_index.get((cand, lo, hi, metric))
                b_val = None if b_rec is None else b_rec["value"]
                c_val = None if c_rec is None else c_rec["value"]
                ref_b = None if b_ref is None else b_ref.get(metric)
                ref_c = None if c_ref is None else c_ref.get(metric)

                if meta_mismatch_reason:
                    comparable = False
                    reason = meta_mismatch_reason
                    diff = None
                    rel = None
                elif b_val is None or c_val is None:
                    comparable = False
                    reason = "missing_baseline_or_candidate_value"
                    diff = None
                    rel = None
                else:
                    comparable = True
                    reason = ""
                    raw_diff = float(c_val) - float(b_val)
                    if metric in ("sent", "arrived", "end_pending"):
                        diff = int(c_val) - int(b_val)
                    elif raw_diff.is_integer() and metric != "fill":
                        diff = int(raw_diff)
                    else:
                        diff = raw_diff
                    if float(b_val) == 0.0:
                        rel = None
                        reason = "zero_baseline_relative_undefined"
                    else:
                        rel = (float(c_val) - float(b_val)) / float(b_val) * 100.0

                notes = "自動採否なし・因果断定なし"
                if metric.startswith("us_") or metric.startswith("logistics_us_"):
                    notes += "／性能は並行負荷が異なる参考値"
                rows.append({
                    "baseline": baseline,
                    "candidate": cand,
                    "lo": lo,
                    "hi": hi,
                    "metric": metric,
                    "unit": meta["unit"],
                    "delta_unit": meta["delta_unit"],
                    "baseline_value": b_val,
                    "candidate_value": c_val,
                    "diff": diff,
                    "relative_pct": rel,
                    "reference_baseline": ref_b,
                    "reference_candidate": ref_c,
                    "comparable": comparable,
                    "reason": reason,
                    "definition_version": definition_version,
                    "source_sha": source_sha,
                    "notes": notes,
                })
    return rows
