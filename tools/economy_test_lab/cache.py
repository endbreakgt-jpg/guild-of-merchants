"""Staged cache with completion markers and SHA-256 verification for ET-1."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from typing import Any

from . import METRICS_DEF_VERSION, TOOL_VERSION, VALIDATION_DEF_VERSION, files_fingerprint
from .output import OutputSafetyError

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


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for k, v in pairs:
        if k in obj:
            raise ValueError(f"duplicate_key:{k}")
        obj[k] = v
    return obj


def _reject_constant(token: str) -> Any:
    raise ValueError(f"non_finite:{token}")


def _loads_strict_utf8_json(raw: bytes) -> Any:
    text = raw.decode("utf-8")
    return json.loads(
        text,
        object_pairs_hook=_strict_object_pairs_hook,
        parse_constant=_reject_constant,
    )


def _write_bytes_nofollow(path: Path, data: bytes) -> None:
    if path.is_symlink():
        raise OutputSafetyError(f"キャッシュ書込先がシンボリックリンクです: {path}")
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        fd = os.open(str(path), flags, 0o600)
    except OSError as exc:
        raise OutputSafetyError(f"キャッシュ書込先のオープンに失敗しました: {path}: {exc}") from exc
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
    except Exception:
        try:
            path.unlink()
        except OSError:
            pass
        raise


class StageCache:
    """Manages verified, tamper-evident stage cache entries under <out>/cache."""

    def __init__(self, out_root: Path) -> None:
        self.out_root = out_root
        self.cache_root = out_root / "cache"

    def _entry_dir(self, stage: str, key: str) -> Path:
        return self.cache_root / stage / key

    def _assert_safe_cache_paths(self, stage: str, key: str) -> Path:
        """Fail closed (OutputSafetyError -> exit 2) on any symlink or escape outside out_root."""
        if self.out_root.is_symlink():
            raise OutputSafetyError(f"出力ルートがシンボリックリンクです: {self.out_root}")
        resolved_root = self.out_root.resolve()
        stage_dir = self.cache_root / stage
        entry = stage_dir / key
        pid = os.getpid()
        check_paths = (
            self.cache_root,
            stage_dir,
            entry,
            entry / COMPLETE_MARKER,
            entry / PAYLOAD_FILE,
            entry / f".tmp_{pid}_{PAYLOAD_FILE}",
            entry / f".tmp_{pid}_{COMPLETE_MARKER}",
        )
        for p in check_paths:
            if p.is_symlink():
                raise OutputSafetyError(f"キャッシュ経路に危険なシンボリックリンクが含まれています: {p}")
            if p.exists():
                try:
                    p.resolve().relative_to(resolved_root)
                except ValueError as exc:
                    raise OutputSafetyError(f"キャッシュ経路が出力ルート外を参照しています: {p}") from exc
        return entry

    def _ensure_safe_entry_dir(self, stage: str, key: str) -> Path:
        entry = self._assert_safe_cache_paths(stage, key)
        resolved_root = self.out_root.resolve()
        for d in (self.cache_root, self.cache_root / stage, entry):
            if d.is_symlink():
                raise OutputSafetyError(f"キャッシュ経路に危険なシンボリックリンクが含まれています: {d}")
            if not d.exists():
                d.mkdir(parents=False, exist_ok=True)
            elif not d.is_dir():
                raise OutputSafetyError(f"キャッシュ経路がディレクトリではありません: {d}")
            try:
                d.resolve().relative_to(resolved_root)
            except ValueError as exc:
                raise OutputSafetyError(f"キャッシュ経路が出力ルート外を参照しています: {d}") from exc
        return entry

    def try_load(self, stage: str, key: str, expected_def_version: str) -> tuple[dict[str, Any] | None, str]:
        entry = self._assert_safe_cache_paths(stage, key)
        if not entry.exists():
            return None, "cache_miss"
        if not entry.is_dir():
            return None, "invalid_cache_dir"

        marker_path = entry / COMPLETE_MARKER
        payload_path = entry / PAYLOAD_FILE
        if not marker_path.exists():
            return None, "missing_complete_marker"
        if not marker_path.is_file():
            return None, "invalid_complete_marker_file"
        if not payload_path.exists():
            return None, "missing_payload"
        if not payload_path.is_file():
            return None, "invalid_payload_file"

        try:
            raw_marker = marker_path.read_bytes()
            marker = _loads_strict_utf8_json(raw_marker)
        except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
            return None, "corrupted_complete_marker"

        if not isinstance(marker, dict):
            return None, "invalid_complete_marker_type"
        if marker.get("stage") != stage or marker.get("key") != key:
            return None, "complete_marker_key_mismatch"
        if marker.get("def_version") != expected_def_version:
            return None, "def_version_changed"
        expected_sha = marker.get("payload_sha256")
        if not isinstance(expected_sha, str) or not expected_sha:
            return None, "invalid_complete_marker_hash"

        try:
            raw_payload = payload_path.read_bytes()
        except OSError:
            return None, "payload_read_error"

        actual_sha = hashlib.sha256(raw_payload).hexdigest()
        if expected_sha != actual_sha:
            return None, "payload_hash_mismatch"

        try:
            data = _loads_strict_utf8_json(raw_payload)
        except (UnicodeDecodeError, json.JSONDecodeError, ValueError):
            return None, "corrupted_payload_json"

        if not isinstance(data, dict):
            return None, "invalid_payload_type"
        return data, "verified_hit"

    def save(self, stage: str, key: str, payload: dict[str, Any], def_version: str) -> None:
        entry = self._ensure_safe_entry_dir(stage, key)
        payload_bytes = json.dumps(
            payload,
            ensure_ascii=False,
            allow_nan=False,
            sort_keys=True,
            indent=2,
        ).encode("utf-8")
        payload_sha = hashlib.sha256(payload_bytes).hexdigest()

        tmp_payload = entry / f".tmp_{os.getpid()}_{PAYLOAD_FILE}"
        _write_bytes_nofollow(tmp_payload, payload_bytes)
        payload_target = entry / PAYLOAD_FILE
        if payload_target.is_symlink():
            raise OutputSafetyError(f"キャッシュ書込先がシンボリックリンクです: {payload_target}")
        os.replace(tmp_payload, payload_target)

        marker = {
            "stage": stage,
            "key": key,
            "tool_version": TOOL_VERSION,
            "def_version": def_version,
            "payload_sha256": payload_sha,
        }
        marker_bytes = json.dumps(marker, ensure_ascii=False, allow_nan=False, indent=2).encode("utf-8")
        tmp_marker = entry / f".tmp_{os.getpid()}_{COMPLETE_MARKER}"
        _write_bytes_nofollow(tmp_marker, marker_bytes)
        marker_target = entry / COMPLETE_MARKER
        if marker_target.is_symlink():
            raise OutputSafetyError(f"キャッシュ書込先がシンボリックリンクです: {marker_target}")
        os.replace(tmp_marker, marker_target)
