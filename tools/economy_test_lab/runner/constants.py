"""Constants and pinned contracts for ET-2 Godot runner management."""

from __future__ import annotations

RUNNER_PLAN_SCHEMA_VERSION = 2
RUNNER_PROFILE_S4 = "infra_queue_s4_v1"
RUNNER_SOURCE_SHA = "7f06935e68c31c13466115318bce682b4ea9f788"
RUNNER_EXPECTED_GODOT_VERSION = "4.3.stable.official.77dcf97d8"

RUNNER_OUTPUT_SCHEMA_VERSION = "et2-output-v1"
RUNNER_AUDIT_DEF_VERSION = "et2-s4-audit-v1"
RUNNER_OBSERVATION_SCHEMA = "jsonl_5d_s4_v1"

RUNNER_MAX_RUNS_LIMIT = 1
RUNNER_MAX_UPDATES_LIMIT = 8
RUNNER_MAX_TIMEOUT_SECONDS = 300
RUNNER_MAX_OUTPUT_BYTES = 134217728  # 128 MiB

RUNNER_POLL_INTERVAL_SECONDS = 0.1
RUNNER_KILL_GRACE_SECONDS = 2.0

RUNNER_PLAN_KEYS = frozenset({
    "version",
    "profile",
    "source_sha",
    "conditions",
    "max_runs",
    "max_updates",
    "timeout_seconds",
    "max_output_bytes",
})

RUNNER_CONDITION_KEYS = frozenset({
    "id",
    "mode",
    "seed",
    "initial_day",
    "updates",
})

S4_EXPECTED_CONDITION = {
    "id": "s4",
    "mode": "I4",
    "seed": 40401,
    "initial_day": 119,
    "updates": 8,
}

S4_ESTIMATED_RAW_BYTES = 20_311_745  # From #104 work_progress s4 reference (~20MB)
S4_SCRIPT_REL = "others/tests/gom_c02c_mr5b2e1a5d_infra_queue_run.gd"
S4_AUDIT_MODULE = "gom_c02c_mr5b2e1a5d_infra_queue_audit"

S4_BASE_ARGS = (
    "--mr5b2a=relay_v1",
    "--mr5b2b=auto_v1",
    "--mr5b2c=guard_v1",
    "--mr5bb=background_v1",
    "--mr5bb-factor=0.025",
    "--mr5b2e1a2=reposition_v1",
    "--mr5b2e1a5=infra8",
)

S4_EXPECTED_QUEUE = {
    "mode": "i4",
    "factor": 1,
    "preserve": True,
    "threshold": 7,
}

S4_EXPECTED_MASTER_FP = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
S4_EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
S4_EXPECTED_FOOTER = {"complete": True, "day": 127, "rng": 197902706}
S4_EXPECTED_FINAL_DIGEST = "770ba3e74dedbd5b19678ab07ce234c88010bbe25eb5524d2144116b7cff4a09"
