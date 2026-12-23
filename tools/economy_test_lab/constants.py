"""Constants, known #104 Git blob hashes, and metric definitions for ET-1."""

from __future__ import annotations

EXPECTED_PROFILE = "infra_queue_5d_v1"
EXPECTED_PURPOSE = "explore"
EXPECTED_SOURCE_SHA = "7f06935e68c31c13466115318bce682b4ea9f788"
EXPECTED_SEED = 40401
EXPECTED_INITIAL_DAY = 119
EXPECTED_UPDATES = 60
DAY_MIN = 120
DAY_MAX = 179
EXPECTED_MAX_RUNS = 0
EXPECTED_MAX_UPDATES = 0

FILE_PREFIX = "gom_c02c_mr5b2e1a5d_infra_queue_"

ALL_MODES = ("I2", "I3", "I4", "I5")

MODE_DECLARED_SETTINGS: dict[str, dict[str, object]] = {
    "I2": {"capacity_factor": 0.25, "preserve": False, "preserve_threshold_days": None},
    "I3": {"capacity_factor": 0.50, "preserve": False, "preserve_threshold_days": None},
    "I4": {"capacity_factor": 0.25, "preserve": True, "preserve_threshold_days": 7},
    "I5": {"capacity_factor": 0.50, "preserve": True, "preserve_threshold_days": 7},
}

KNOWN_BLOB_SHA1: dict[str, str] = {
    "economy.csv": "a609b709e3e550e801fd66a7444d8e0fb23cbe02",
    "comparison.csv": "52128781d84b0a1fe99119c1dc9541aaddad8318",
    "I2_daily.csv": "df938bec15061684c197fe4b0a79d47131161cfe",
    "I3_daily.csv": "13803ab25bd05550ede8b3529497c57acb16ecb7",
    "I4_daily.csv": "8187c4754548e9eeec95aa3a2a7291c0fd8ab20c",
    "I5_daily.csv": "982e73bae2b26d6d992a47aeb80561275a16dfb8",
}

ALLOWED_CHECKS = ("daily", "reference", "raw_audit")
REQUIRED_CHECKS = ("daily", "reference")

ALLOWED_METRICS = (
    "sent",
    "arrived",
    "end_pending",
    "fill",
    "us_p50",
    "us_p95",
    "us_max",
    "logistics_us_p50",
    "logistics_us_p95",
    "logistics_us_max",
)

PLAN_KEYS = frozenset({
    "version",
    "profile",
    "purpose",
    "source_sha",
    "input_dir",
    "seed",
    "initial_day",
    "updates",
    "baseline",
    "candidates",
    "windows",
    "checks",
    "max_runs",
    "max_updates",
    "metrics",
    "example_limit",
})

ECONOMY_REQUIRED_COLS = ("mode", "day", "wanted", "unmet", "sent", "arrived")
DAILY_REQUIRED_COLS = ("mode", "day", "sent", "arrived", "pending", "us", "logistics_us")
COMPARISON_REQUIRED_COLS = ("mode", "lo", "hi") + ALLOWED_METRICS

FILL_TOLERANCE_PT = 1e-8

METRIC_DEFS: dict[str, dict[str, object]] = {
    "sent": {
        "source": "daily.sent",
        "unit": "count",
        "delta_unit": "count",
        "kind": "flow_sum",
        "granularity": "mode x day",
        "aggregation": "sum(sent) in window",
        "denominator": "row_count",
        "zero_policy": "exact integer",
        "tolerance": 0,
    },
    "arrived": {
        "source": "daily.arrived",
        "unit": "count",
        "delta_unit": "count",
        "kind": "flow_sum",
        "granularity": "mode x day",
        "aggregation": "sum(arrived) in window",
        "denominator": "row_count",
        "zero_policy": "exact integer",
        "tolerance": 0,
    },
    "end_pending": {
        "source": "daily.pending",
        "unit": "count",
        "delta_unit": "count",
        "kind": "stock_end",
        "granularity": "mode x day (hi only)",
        "aggregation": "pending at day=hi (never summed across days/windows)",
        "denominator": "1",
        "zero_policy": "exact integer",
        "tolerance": 0,
    },
    "fill": {
        "source": "economy.wanted, economy.unmet",
        "unit": "%",
        "delta_unit": "pt",
        "kind": "ratio",
        "granularity": "mode x day",
        "aggregation": "100 * (1 - sum(unmet) / sum(wanted))",
        "denominator": "sum(wanted)",
        "zero_policy": "undefined when sum(wanted) == 0",
        "tolerance": FILL_TOLERANCE_PT,
    },
    "us_p50": {
        "source": "daily.us",
        "unit": "us",
        "delta_unit": "us",
        "kind": "latency_quantile",
        "granularity": "mode x day",
        "aggregation": "median(sorted(us))",
        "denominator": "row_count",
        "zero_policy": "reference only (concurrent load differs)",
        "tolerance": 0,
    },
    "us_p95": {
        "source": "daily.us",
        "unit": "us",
        "delta_unit": "us",
        "kind": "latency_quantile",
        "granularity": "mode x day",
        "aggregation": "sorted(us)[ceil(0.95*N)-1]",
        "denominator": "row_count",
        "zero_policy": "reference only (concurrent load differs)",
        "tolerance": 0,
    },
    "us_max": {
        "source": "daily.us",
        "unit": "us",
        "delta_unit": "us",
        "kind": "latency_max",
        "granularity": "mode x day",
        "aggregation": "max(us)",
        "denominator": "row_count",
        "zero_policy": "reference only (concurrent load differs)",
        "tolerance": 0,
    },
    "logistics_us_p50": {
        "source": "daily.logistics_us",
        "unit": "us",
        "delta_unit": "us",
        "kind": "latency_quantile",
        "granularity": "mode x day",
        "aggregation": "median(sorted(logistics_us))",
        "denominator": "row_count",
        "zero_policy": "reference only (concurrent load differs)",
        "tolerance": 0,
    },
    "logistics_us_p95": {
        "source": "daily.logistics_us",
        "unit": "us",
        "delta_unit": "us",
        "kind": "latency_quantile",
        "granularity": "mode x day",
        "aggregation": "sorted(logistics_us)[ceil(0.95*N)-1]",
        "denominator": "row_count",
        "zero_policy": "reference only (concurrent load differs)",
        "tolerance": 0,
    },
    "logistics_us_max": {
        "source": "daily.logistics_us",
        "unit": "us",
        "delta_unit": "us",
        "kind": "latency_max",
        "granularity": "mode x day",
        "aggregation": "max(logistics_us)",
        "denominator": "row_count",
        "zero_policy": "reference only (concurrent load differs)",
        "tolerance": 0,
    },
}

# Standard 20-day windows inside 120..179 used for A02 flow/stock reconciliation
SUB_WINDOWS_20D = ((120, 139), (140, 159), (160, 179))
