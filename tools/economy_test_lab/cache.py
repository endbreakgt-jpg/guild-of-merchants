"""Staged cache with completion markers and SHA-256 verification for ET-1."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from typing import Any

from . import METRICS_DEF_VERSION, TOOL_VERSION, VALIDATION_DEF_VERSION, files_fingerprint

COMPLETE_MARKER = "_COMPLETE.json"
PAYLOAD_FILE = "payload.json"


def _canonical_hash(obj: dict[str, Any]) -> str:
    raw = json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def build_validate_key(
    *,
    file_fingerprints: list[dict[str, Any]],
    source_sha: str,
    seed: int,
    initial_day: int,
    updates: int,
    selected_modes: tuple[str, ...],
    data_checks: list[str],
    def_version: str | None = None,
    code_fp: str | None = None,
) -> str:
    dv = def_version if def_version is not None else VALIDATION_DEF_VERSION
    cf = code_fp if code_fp is not None else files_fingerprint(["constants.py", "csv_io.py", "checks.py"])
    payload = {
        "stage": "validate",
        "def_version": dv,
        "code_fp": cf,
        "source_sha": source_sha,
        "seed": seed,
        "initial_day": initial_day,
        "updates": updates,
        "selected_modes": sorted(selected_modes),
        "data_checks": sorted(data_checks),
        "files": sorted(
            [
                {
                    "role": f["role"],
                    "filename": f["filename"],
                    "raw_sha256": f["raw_sha256"],
                    "normalized_blob_sha1": f["normalized_blob_sha1"],
                    "eol_style": f["eol_style"],
                }
                for f in file_fingerprints
            ],
            key=lambda x: x["role"],
        ),
    }
    return _canonical_hash(payload)


def build_metrics_key(
    *,
    validate_key: str,
    selected_metrics: tuple[str, ...],
    windows: tuple[tuple[int, int], ...],
    baseline: str,
    candidates: tuple[str, ...],
    def_version: str | None = None,
    code_fp: str | None = None,
) -> str:
    dv = def_version if def_version is not None else METRICS_DEF_VERSION
    cf = code_fp if code_fp is not None else files_fingerprint(["constants.py", "metrics.py", "compare.py"])
    payload = {
        "stage": "metrics",
        "validate_key": validate_key,
        "def_version": dv,
        "code_fp": cf,
        "metrics": sorted(selected_metrics),
        "windows": [[lo, hi] for lo, hi in sorted(windows)],
        "baseline": baseline,
        "candidates": sorted(candidates),
    }
    return _canonical_hash(payload)


class StageCache:
    """Manages verified, tamper-evident stage cache entries under <out>/cache."""

    def __init__(self, out_root: Path) -> None:
        self.cache_root = out_root / "cache"

    def _entry_dir(self, stage: str, key: str) -> Path:
        return self.cache_root / stage / key

    def try_load(self, stage: str, key: str, expected_def_version: str) -> tuple[dict[str, Any] | None, str]:
        entry = self._entry_dir(stage, key)
        if not entry.exists():
            return None, "cache_miss"
        if entry.is_symlink() or not entry.is_dir():
            return None, "invalid_cache_dir"

        marker_path = entry / COMPLETE_MARKER
        payload_path = entry / PAYLOAD_FILE
        if marker_path.is_symlink() or payload_path.is_symlink():
            return None, "unsafe_symlink_in_cache"
        if not marker_path.exists():
            return None, "missing_complete_marker"
        if not payload_path.exists():
            return None, "missing_payload"

        try:
            marker = json.loads(marker_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return None, "corrupted_complete_marker"

        if not isinstance(marker, dict):
            return None, "invalid_complete_marker_type"
        if marker.get("stage") != stage or marker.get("key") != key:
            return None, "complete_marker_key_mismatch"
        if marker.get("def_version") != expected_def_version:
            return None, "def_version_changed"

        try:
            raw_payload = payload_path.read_bytes()
        except OSError:
            return None, "payload_read_error"

        actual_sha = hashlib.sha256(raw_payload).hexdigest()
        if marker.get("payload_sha256") != actual_sha:
            return None, "payload_hash_mismatch"

        try:
            data = json.loads(raw_payload.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return None, "corrupted_payload_json"

        if not isinstance(data, dict):
            return None, "invalid_payload_type"
        return data, "verified_hit"

    def save(self, stage: str, key: str, payload: dict[str, Any], def_version: str) -> None:
        entry = self._entry_dir(stage, key)
        entry.mkdir(parents=True, exist_ok=True)
        payload_bytes = json.dumps(
            payload,
            ensure_ascii=False,
            allow_nan=False,
            sort_keys=True,
            indent=2,
        ).encode("utf-8")
        payload_sha = hashlib.sha256(payload_bytes).hexdigest()

        tmp_payload = entry / f".tmp_{os.getpid()}_{PAYLOAD_FILE}"
        tmp_payload.write_bytes(payload_bytes)
        os.replace(tmp_payload, entry / PAYLOAD_FILE)

        marker = {
            "stage": stage,
            "key": key,
            "tool_version": TOOL_VERSION,
            "def_version": def_version,
            "payload_sha256": payload_sha,
        }
        marker_bytes = json.dumps(marker, ensure_ascii=False, allow_nan=False, indent=2).encode("utf-8")
        tmp_marker = entry / f".tmp_{os.getpid()}_{COMPLETE_MARKER}"
        tmp_marker.write_bytes(marker_bytes)
        os.replace(tmp_marker, entry / COMPLETE_MARKER)
