"""Economy Test Lab (ET-1): read-only CSV re-analysis, comparison, and evidence export."""

from __future__ import annotations

import hashlib
from pathlib import Path

TOOL_NAME = "economy_test_lab"
TOOL_VERSION = "0.1.0-et1"
PLAN_SCHEMA_VERSION = 1
VALIDATION_DEF_VERSION = "et1-validate-v1"
METRICS_DEF_VERSION = "et1-metrics-v1"
OUTPUT_SCHEMA_VERSION = "et1-output-v1"


def repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def files_fingerprint(filenames: list[str]) -> str:
    """Compute a deterministic SHA-256 fingerprint across module source files."""
    base = Path(__file__).resolve().parent
    h = hashlib.sha256()
    for name in sorted(filenames):
        p = base / name
        h.update(name.encode("utf-8"))
        h.update(b"\0")
        if p.is_file():
            raw = p.read_bytes().replace(b"\r\n", b"\n")
            h.update(raw)
        h.update(b"\0")
    return h.hexdigest()
