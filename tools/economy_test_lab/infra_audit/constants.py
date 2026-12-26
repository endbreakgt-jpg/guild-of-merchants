"""Pinned schemas, comparison contracts, tolerances, and unit rules for ET-3b."""

from __future__ import annotations

from . import (
    INFRA_AUDIT_ENGINE_VERSION,
    INFRA_AUDIT_OUTPUT_SCHEMA_VERSION,
    INFRA_AUDIT_PLAN_SCHEMA,
    INFRA_CONVERTER_VERSION,
    REGISTERED_RAW_FORMATS,
)

# Exact tolerances matching 5a/5c/5d and ET-3b spec:
# - cash / escrow: 1e-7 G
# - continuous physical quantities: 1e-8
CASH_ABS_TOL = 1e-7
QTY_ABS_TOL = 1e-8

# Exit code priority: 2 (format/IO/isolation) -> 1 (mismatch/missing in complete range) -> 3 (insufficient/provenance) -> 0
EXIT_PRIORITY = (2, 1, 3, 0)

ALLOWED_DATA_CLASSES = frozenset({"fixture", "real"})
ALLOWED_CHECK_SCOPES = ("c01", "c02", "c03")
ALLOWED_ROLES = ("baseline", "candidate")
ALLOWED_RAW_FORMATS = frozenset(REGISTERED_RAW_FORMATS)

# Mode -> expected ticks per cargo size (NEVER mix 8-tick and 16-tick systems)
ORIGIN_KEYED_MODES = frozenset({"I6", "I7", "I8", "i6", "i7", "i8"})
SHARED_ROAD_MODES = frozenset({"I2", "I3", "I4", "I5", "i2", "i3", "i4", "i5"})

# Pre-registered metadata/timing keys omitted during C01 state equality comparison.
# RNG observation keys are stripped from state equality ONLY because they are
# validated separately in c01:daily_rng (never silently ignored).
DEFAULT_OMIT_KEYS = frozenset({
    "session",
    "us",
    "usec",
    "usec_search",
    "usec_quote",
    "match_usec",
    "elapsed",
    "wall_clock_utc",
    "logistics_us",
    "elapsed_us",
    "probe_us",
    "next_rng_state",
    "next_rng_output",
    "next_rng",
    "rng_stage",
    "rng_generator",
    "rng_consuming",
})

DETAIL_OMIT_KEYS = frozenset({
    "detail",
    "npc",
    "arrivals",
    "flows",
    "decisions",
    "morning",
    "projection",
})

TIMING_DICT_KEYS = frozenset({
    "us",
    "usec",
    "elapsed",
    "elapsed_us",
    "logistics_us",
    "probe_us",
    "wall_clock_utc",
    "timing",
})

RNG_OBSERVATION_KEYS = frozenset({
    "next_rng_state",
    "next_rng_output",
    "next_rng",
    "rng_stage",
    "rng_generator",
    "rng_consuming",
})

WINDOW_SIZE = 20

TOP_KEYS = frozenset({
    "schema",
    "data_class",
    "case_id",
    "raw_format",
    "comparison_kind",
    "input_dir",
    "check_scopes",
    "roles",
})

ROLE_KEYS = frozenset({
    "run_id",
    "baseline_code_sha",
    "target_code_sha",
    "observer_code_sha",
    "godot_version",
    "godot_binary_sha256",
    "seed",
    "initial_day",
    "updates",
    "settings",
    "master_fingerprint",
    "geo_fingerprint",
    "exit_code",
    "pass_day",
    "error_count",
    "final_digest",
    "final_rng",
    "artifacts",
})

OPTIONAL_ROLE_KEYS = frozenset({
    "recorded_wall_ms",
    "recorded_size_bytes",
    "trace_granularity",
})

SETTINGS_KEYS = frozenset({
    "mode",
    "factor",
    "preserve",
    "threshold",
    "instrumentation",
})

OPTIONAL_SETTINGS_KEYS = frozenset({
    "capacity_unit",
})

INSTRUMENTATION_KEYS = frozenset({
    "enabled",
    "detail",
})

ARTIFACT_SLOT_KEYS = frozenset({
    "raw_jsonl",
    "run_log",
    "aux_observations",
    "legacy_audit",
})

ARTIFACT_REF_KEYS = frozenset({
    "path",
    "size_bytes",
    "sha256",
})

LEGACY_ARTIFACT_REF_KEYS = frozenset({
    "path",
    "size_bytes",
    "sha256",
    "target_raw_sha256",
    "auditor_version",
})

# Pre-registered comparison rules for C01 / C02 / C03
COMPARISON_KIND_RULES: dict[str, dict[str, object]] = {
    "legacy_vs_disabled_120d": {
        "requires_candidate": True,
        "required_initial_day": 119,
        "required_updates": 120,
        "allow_mode_diff": True,
        "allowed_mode_pairs": frozenset({
            ("legacy", "disabled"),
            ("legacy", "off"),
            ("off", "disabled"),
            ("I5", "I5_disabled"),
        }),
        "same_code_sha": False,
        "allow_instrumentation_enabled_diff": False,
        "allow_instrumentation_detail_diff": False,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "us",
            "usec",
            "elapsed",
            "detail.elapsed",
        ),
        "strip_detail_blocks": False,
    },
    "short_regression_8d": {
        "requires_candidate": True,
        "required_initial_day": 119,
        "required_updates": 8,
        "allow_mode_diff": False,
        "allowed_mode_pairs": frozenset(),
        "same_code_sha": False,
        "allow_instrumentation_enabled_diff": False,
        "allow_instrumentation_detail_diff": False,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "us",
            "usec",
            "elapsed",
            "detail.elapsed",
        ),
        "strip_detail_blocks": False,
    },
    "instrumentation_on_off_8d": {
        "requires_candidate": True,
        "required_initial_day": None,
        "required_updates": 8,
        "allow_mode_diff": False,
        "allowed_mode_pairs": frozenset(),
        "same_code_sha": True,
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": False,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "timing.probe_us",
            "us",
            "usec",
            "elapsed",
            "detail.elapsed",
        ),
        "strip_detail_blocks": False,
    },
    "detail_off_8d": {
        "requires_candidate": True,
        "required_initial_day": None,
        "required_updates": 8,
        "allow_mode_diff": False,
        "allowed_mode_pairs": frozenset(),
        "same_code_sha": True,
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": True,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "timing.probe_us",
            "us",
            "usec",
            "elapsed",
            "detail.elapsed",
            "detail",
            "npc",
            "arrivals",
            "flows",
            "decisions",
            "morning",
            "projection",
        ),
        "strip_detail_blocks": True,
    },
    "single_run_audit": {
        "requires_candidate": False,
        "required_initial_day": None,
        "required_updates": None,
        "allow_mode_diff": True,
        "allowed_mode_pairs": frozenset(),
        "same_code_sha": False,
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": True,
        "excluded_paths": (),
        "strip_detail_blocks": False,
    },
    "c03_reconcile": {
        "requires_candidate": False,
        "required_initial_day": None,
        "required_updates": None,
        "allow_mode_diff": True,
        "allowed_mode_pairs": frozenset(),
        "same_code_sha": False,
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": True,
        "excluded_paths": (),
        "strip_detail_blocks": False,
    },
}

# Known intentional mode-comparison pairs where state equality must NOT be enforced.
def is_intentional_mode_diff(mode_a: str, mode_b: str, allowed_pairs: frozenset[tuple[str, str]]) -> bool:
    if mode_a == mode_b:
        return False
    if (mode_a, mode_b) in allowed_pairs or (mode_b, mode_a) in allowed_pairs:
        return False
    return True


def expected_capacity_unit_for_mode(mode: str) -> str | None:
    if mode in ORIGIN_KEYED_MODES:
        return "16ticks"
    if mode in SHARED_ROAD_MODES:
        return "8ticks"
    return None


def make_infra_check(
    check_id: str,
    scope: str,
    status: str,
    *,
    expected: object = None,
    actual: object = None,
    count: int = 0,
    ng_count: int = 0,
    first_diff: dict[str, object] | None = None,
    examples: list[dict[str, object]] | None = None,
    notes: str = "",
    evidence: dict[str, object] | None = None,
) -> dict[str, object]:
    from ..checks import make_check

    rec = make_check(
        check_id,
        scope,
        status,
        expected=expected,
        actual=actual,
        count=count,
        ng_count=ng_count,
        first_diff=first_diff,
        examples=examples,
        notes=notes,
    )
    if evidence is not None:
        rec["evidence"] = evidence
    return rec


__all__ = [
    "ALLOWED_CHECK_SCOPES",
    "ALLOWED_DATA_CLASSES",
    "ALLOWED_RAW_FORMATS",
    "ALLOWED_ROLES",
    "ARTIFACT_REF_KEYS",
    "ARTIFACT_SLOT_KEYS",
    "CASH_ABS_TOL",
    "COMPARISON_KIND_RULES",
    "DEFAULT_OMIT_KEYS",
    "DETAIL_OMIT_KEYS",
    "EXIT_PRIORITY",
    "INFRA_AUDIT_ENGINE_VERSION",
    "INFRA_AUDIT_OUTPUT_SCHEMA_VERSION",
    "INFRA_AUDIT_PLAN_SCHEMA",
    "INFRA_CONVERTER_VERSION",
    "INSTRUMENTATION_KEYS",
    "LEGACY_ARTIFACT_REF_KEYS",
    "OPTIONAL_ROLE_KEYS",
    "OPTIONAL_SETTINGS_KEYS",
    "ORIGIN_KEYED_MODES",
    "QTY_ABS_TOL",
    "REGISTERED_RAW_FORMATS",
    "RNG_OBSERVATION_KEYS",
    "ROLE_KEYS",
    "SETTINGS_KEYS",
    "SHARED_ROAD_MODES",
    "TIMING_DICT_KEYS",
    "TOP_KEYS",
    "WINDOW_SIZE",
    "expected_capacity_unit_for_mode",
    "is_intentional_mode_diff",
    "make_infra_check",
]
