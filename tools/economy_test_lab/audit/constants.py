"""Pinned schemas, comparison contracts, tolerances, and column definitions for ET-3a."""

from __future__ import annotations

from . import (
    AUDIT_ENGINE_VERSION,
    AUDIT_OUTPUT_SCHEMA_VERSION,
    AUDIT_PLAN_SCHEMA,
    REGISTERED_OBSERVATION_VERSION,
)

# Matching existing 5a/5c/5d tolerances:
# - gom_c02c_mr5b2a_relay_foundation_check.py:eq -> abs(a - b) < 1e-7 (cash / escrow in G)
# - gom_c02c_mr5b2a_relay_foundation_check.py / 5d -> 1e-8 (physical stock / quantities)
CASH_ABS_TOL = 1e-7
QTY_ABS_TOL = 1e-8

ALLOWED_DATA_CLASSES = frozenset({"fixture"})
ALLOWED_CHECK_SCOPES = ("c01", "c02")
ALLOWED_ROLES = ("baseline", "candidate")

ALLOWED_ARTIFACT_SLOTS = frozenset({
    "daily_trace",
    "balances",
    "transactions",
    "reservations",
    "settlements",
})

C02_REQUIRED_SLOTS = (
    "balances",
    "transactions",
    "reservations",
    "settlements",
)

AUDIT_TOP_KEYS = frozenset({
    "schema",
    "data_class",
    "case_id",
    "comparison_kind",
    "observation_version",
    "input_dir",
    "check_scopes",
    "roles",
})

AUDIT_ROLE_KEYS = frozenset({
    "source_sha",
    "seed",
    "initial_day",
    "updates",
    "mode",
    "instrumentation",
    "artifacts",
})

AUDIT_INSTRUMENTATION_KEYS = frozenset({
    "enabled",
    "detail",
})

AUDIT_ARTIFACT_REF_KEYS = frozenset({
    "path",
    "sha256",
})

# Pre-registered C01 comparison kinds and code-locked comparison rules.
# Arbitrary excluded paths from user JSON are strictly forbidden.
COMPARISON_KIND_RULES: dict[str, dict[str, object]] = {
    "legacy_vs_disabled_120d": {
        "requires_candidate": True,
        "required_initial_day": 119,
        "required_updates": 120,
        "same_source_sha": False,  # role-specific fixed SHAs (old main vs new branch)
        "allow_mode_diff": True,
        "allowed_mode_pairs": frozenset({
            ("legacy", "disabled"),
            ("legacy", "off"),
            ("off", "disabled"),
            ("I5", "I5_disabled"),
        }),
        "allow_instrumentation_enabled_diff": False,
        "allow_instrumentation_detail_diff": False,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "detail.elapsed",
        ),
    },
    "instrumentation_on_off_8d": {
        "requires_candidate": True,
        "required_initial_day": None,
        "required_updates": 8,
        "same_source_sha": True,
        "allow_mode_diff": False,
        "allowed_mode_pairs": frozenset(),
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": False,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "timing.probe_us",
            "detail.elapsed",
        ),
    },
    "detail_off_8d": {
        "requires_candidate": True,
        "required_initial_day": None,
        "required_updates": 8,
        "same_source_sha": True,
        "allow_mode_diff": False,
        "allowed_mode_pairs": frozenset(),
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": True,
        "excluded_paths": (
            "timing.us",
            "timing.logistics_us",
            "timing.elapsed_us",
            "timing.wall_clock_utc",
            "timing.probe_us",
            "detail.elapsed",
            "detail.classes",
            "detail.industry",
            "detail.public",
        ),
    },
    "c02_only": {
        "requires_candidate": False,
        "required_initial_day": None,
        "required_updates": None,
        "same_source_sha": False,
        "allow_mode_diff": True,
        "allowed_mode_pairs": frozenset(),
        "allow_instrumentation_enabled_diff": True,
        "allow_instrumentation_detail_diff": True,
        "excluded_paths": (),
    },
}

# Strict JSONL envelope keys for C01 daily_trace
TRACE_HEADER_KEYS = frozenset({
    "record_type",
    "observation_version",
    "data_class",
    "source_sha",
    "mode",
    "seed",
    "initial_day",
    "updates",
    "instrumentation",
    "trace_granularity",
})

TRACE_DAILY_KEYS = frozenset({
    "record_type",
    "day",
    "next_rng",
    "state_digest",
    "state",
    "timing",
    "detail",
})

TRACE_FOOTER_KEYS = frozenset({
    "record_type",
    "complete",
    "final_day",
    "final_rng",
    "final_digest",
})

ALLOWED_TRACE_GRANULARITIES = frozenset({"full_daily", "terminal_only"})

# Strict CSV column schemas for C02 independent reconciliation (no unknown columns allowed)
BALANCES_CSV_COLS = (
    "day",
    "owner",
    "asset_kind",
    "asset_id",
    "opening",
    "closing",
    "unit",
)

TRANSACTIONS_CSV_COLS = (
    "tx_id",
    "day",
    "event_type",
    "shipment_id",
    "delivery_id",
    "product",
    "qty",
    "from_owner",
    "to_owner",
    "edge_id",
    "cash_amount",
    "notes",
)

RESERVATIONS_CSV_COLS = (
    "event_id",
    "day",
    "action",
    "reservation_id",
    "kind",
    "owner",
    "product",
    "qty",
    "shipment_id",
    "delivery_id",
)

SETTLEMENTS_CSV_COLS = (
    "settlement_id",
    "day",
    "action",
    "escrow_id",
    "shipment_id",
    "delivery_id",
    "payer",
    "payee",
    "amount",
)

ALLOWED_ASSET_KINDS = frozenset({"cash", "escrow", "stock", "in_transit", "reserved"})
ALLOWED_TX_EVENT_TYPES = frozenset({"ship", "relay_pass", "deliver", "produce", "consume", "cash_transfer"})
ALLOWED_RESERVATION_ACTIONS = frozenset({"reserve", "release"})
ALLOWED_RESERVATION_KINDS = frozenset({"buyer_order", "seller_stock"})
ALLOWED_SETTLEMENT_ACTIONS = frozenset({"deposit", "settle", "refund"})

__all__ = [
    "ALLOWED_ARTIFACT_SLOTS",
    "ALLOWED_ASSET_KINDS",
    "ALLOWED_CHECK_SCOPES",
    "ALLOWED_DATA_CLASSES",
    "ALLOWED_RESERVATION_ACTIONS",
    "ALLOWED_RESERVATION_KINDS",
    "ALLOWED_ROLES",
    "ALLOWED_SETTLEMENT_ACTIONS",
    "ALLOWED_TRACE_GRANULARITIES",
    "ALLOWED_TX_EVENT_TYPES",
    "AUDIT_ARTIFACT_REF_KEYS",
    "AUDIT_ENGINE_VERSION",
    "AUDIT_INSTRUMENTATION_KEYS",
    "AUDIT_OUTPUT_SCHEMA_VERSION",
    "AUDIT_PLAN_SCHEMA",
    "AUDIT_ROLE_KEYS",
    "AUDIT_TOP_KEYS",
    "BALANCES_CSV_COLS",
    "C02_REQUIRED_SLOTS",
    "CASH_ABS_TOL",
    "COMPARISON_KIND_RULES",
    "QTY_ABS_TOL",
    "REGISTERED_OBSERVATION_VERSION",
    "RESERVATIONS_CSV_COLS",
    "SETTLEMENTS_CSV_COLS",
    "TRACE_DAILY_KEYS",
    "TRACE_FOOTER_KEYS",
    "TRACE_HEADER_KEYS",
    "TRANSACTIONS_CSV_COLS",
]
