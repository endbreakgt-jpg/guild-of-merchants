"""Pure metric aggregation functions for ET-1 (unrounded exact values)."""

from __future__ import annotations

import math
from statistics import median
from typing import Any

from . import METRICS_DEF_VERSION
from .constants import METRIC_DEFS


def compute_fill(wanted_values: list[float], unmet_values: list[float]) -> tuple[float | None, float, float, str]:
    """Compute fill rate = 100 * (1 - sum(unmet) / sum(wanted)). Zero denominator -> None."""
    if not wanted_values or len(wanted_values) != len(unmet_values):
        return None, 0.0, 0.0, "empty_or_mismatched_rows"
    sum_wanted = sum(wanted_values)
    sum_unmet = sum(unmet_values)
    if sum_wanted == 0.0:
        return None, 0.0, sum_unmet, "zero_denominator"
    return 100.0 * (1.0 - sum_unmet / sum_wanted), sum_wanted, sum_unmet, ""


def compute_latency_stats(values: list[float]) -> tuple[float | None, float | None, float | None, int, str]:
    """Compute exact (median, ceil(0.95*N)-th, max) from sorted values."""
    if not values:
        return None, None, None, 0, "empty_window"
    sorted_vals = sorted(values)
    n = len(sorted_vals)
    p50 = float(median(sorted_vals))
    p95_idx = math.ceil(0.95 * n) - 1
    p95 = float(sorted_vals[p95_idx])
    maximum = float(sorted_vals[-1])
    return p50, p95, maximum, n, ""


def _clean_number(val: int | float | None) -> int | float | None:
    if val is None:
        return None
    if isinstance(val, int):
        return val
    if val.is_integer():
        return int(val)
    return val


def aggregate_window_metrics(
    mode: str,
    lo: int,
    hi: int,
    eco_by_day: dict[int, dict[str, Any]],
    daily_by_day: dict[int, dict[str, Any]],
    selected_metrics: tuple[str, ...],
) -> list[dict[str, Any]]:
    """Aggregate requested metrics strictly from economy and daily rows within [lo, hi]."""
    days = list(range(lo, hi + 1))
    d_rows = [daily_by_day[d] for d in days if d in daily_by_day]
    e_rows = [eco_by_day[d] for d in days if d in eco_by_day]
    expected_n = len(days)

    full_daily = len(d_rows) == expected_n
    full_eco = len(e_rows) == expected_n

    # Precompute raw unrounded values
    raw: dict[str, tuple[int | float | None, int, int | float | None, str]] = {}

    if full_daily:
        sent_sum = sum(r["sent"] for r in d_rows)
        arr_sum = sum(r["arrived"] for r in d_rows)
        end_p = daily_by_day[hi]["pending"]
        us_p50, us_p95, us_max, us_n, us_reason = compute_latency_stats([r["us"] for r in d_rows])
        log_p50, log_p95, log_max, log_n, log_reason = compute_latency_stats([r["logistics_us"] for r in d_rows])
        raw["sent"] = (sent_sum, expected_n, expected_n, "")
        raw["arrived"] = (arr_sum, expected_n, expected_n, "")
        raw["end_pending"] = (end_p, 1, 1, "")
        raw["us_p50"] = (us_p50, us_n, us_n, us_reason)
        raw["us_p95"] = (us_p95, us_n, us_n, us_reason)
        raw["us_max"] = (us_max, us_n, us_n, us_reason)
        raw["logistics_us_p50"] = (log_p50, log_n, log_n, log_reason)
        raw["logistics_us_p95"] = (log_p95, log_n, log_n, log_reason)
        raw["logistics_us_max"] = (log_max, log_n, log_n, log_reason)
    else:
        for k in ("sent", "arrived", "end_pending", "us_p50", "us_p95", "us_max", "logistics_us_p50", "logistics_us_p95", "logistics_us_max"):
            raw[k] = (None, len(d_rows), expected_n, "missing_daily_rows")

    if full_eco:
        fill_val, sum_w, _sum_u, fill_reason = compute_fill(
            [r["wanted"] for r in e_rows],
            [r["unmet"] for r in e_rows],
        )
        raw["fill"] = (fill_val, expected_n, sum_w, fill_reason)
    else:
        raw["fill"] = (None, len(e_rows), None, "missing_economy_rows")

    out: list[dict[str, Any]] = []
    for metric in selected_metrics:
        meta = METRIC_DEFS[metric]
        val, count, denom, reason = raw[metric]
        if metric in ("us_p50", "us_p95", "us_max", "logistics_us_p50", "logistics_us_p95", "logistics_us_max"):
            val = _clean_number(val)
        notes = ""
        if metric.startswith("us_") or metric.startswith("logistics_us_"):
            notes = "参考値（過去実走の並行負荷が異なる）"
        out.append({
            "mode": mode,
            "lo": lo,
            "hi": hi,
            "metric": metric,
            "value": val,
            "unit": meta["unit"],
            "count": count,
            "denominator": denom,
            "missing_reason": reason,
            "definition_version": METRICS_DEF_VERSION,
            "source": meta["source"],
            "kind": meta["kind"],
            "granularity": meta["granularity"],
            "aggregation": meta["aggregation"],
            "notes": notes,
        })
    return out
