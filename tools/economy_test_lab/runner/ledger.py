"""Persistent atomic ledger, execution/audit keys, and tamper-evident completion records for ET-2."""

from __future__ import annotations

import hashlib
import json
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .. import files_fingerprint
from .constants import RUNNER_AUDIT_DEF_VERSION
from .plan import RunnerCondition


class LedgerCorruptedError(ValueError):
    """Raised when an existing ledger.json cannot be parsed strictly (exit code 2)."""


def utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for k, v in pairs:
        if k in obj:
            raise ValueError(f"duplicate_key:{k}")
        obj[k] = v
    return obj


def _reject_constant(token: str) -> Any:
    raise ValueError(f"non_finite:{token}")


def read_strict_json_file(path: Path) -> Any:
    raw = path.read_bytes()
    text = raw.decode("utf-8")
    return json.loads(
        text,
        object_pairs_hook=_strict_object_pairs_hook,
        parse_constant=_reject_constant,
    )


def write_atomic_json(path: Path, obj: Any) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise OSError(f"書込先がシンボリックリンクです: {path}")
    data = (json.dumps(obj, ensure_ascii=False, allow_nan=False, sort_keys=True, indent=2) + "\n").encode("utf-8")
    tmp = path.parent / f".tmp_{os.getpid()}_{path.name}"
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(str(tmp), flags, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
    except Exception:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise
    os.replace(tmp, path)
    return len(data)


def canonical_sha256(obj: dict[str, Any]) -> str:
    raw = json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def compute_execution_key(
    *,
    profile: str,
    source_sha: str,
    condition: RunnerCondition,
    adapter_id: str,
    runner_script: str,
    argv_template: tuple[str, ...],
    observation_schema: str,
    engine_version: str,
    engine_binary_sha256: str,
    platform_system: str,
    platform_machine: str,
    class_cache_sha256: str | None = None,
) -> str:
    """Compute execution key strictly excluding budgets, timeouts, and formatting."""
    return canonical_sha256({
        "kind": "execution_key_v1",
        "profile": profile,
        "source_sha": source_sha,
        "condition": condition.to_dict(),
        "adapter_id": adapter_id,
        "runner_script": runner_script,
        "argv_template": list(argv_template),
        "observation_schema": observation_schema,
        "engine_version": engine_version,
        "engine_binary_sha256": engine_binary_sha256,
        "platform_system": platform_system,
        "platform_machine": platform_machine,
        "class_cache_sha256": class_cache_sha256 or "",
    })


def compute_audit_key(
    *,
    execution_key: str,
    jsonl_sha256: str,
    log_sha256: str,
    exec_exit_code: int | None,
    terminated_reason: str,
    audit_def_version: str | None = None,
    audit_code_fp: str | None = None,
) -> str:
    dv = audit_def_version if audit_def_version is not None else RUNNER_AUDIT_DEF_VERSION
    cf = audit_code_fp if audit_code_fp is not None else files_fingerprint(["runner/adapters/infra_queue_s4.py", "runner/constants.py"])
    return canonical_sha256({
        "kind": "audit_key_v1",
        "execution_key": execution_key,
        "jsonl_sha256": jsonl_sha256,
        "log_sha256": log_sha256,
        "exec_exit_code": exec_exit_code,
        "terminated_reason": terminated_reason,
        "audit_def_version": dv,
        "audit_code_fp": cf,
    })


def empty_ledger(plan_fingerprint: str, source_sha: str) -> dict[str, Any]:
    return {
        "schema": "et2-ledger-v1",
        "plan_fingerprint": plan_fingerprint,
        "source_sha": source_sha,
        "created_utc": utc_now(),
        "updated_utc": utc_now(),
        "budget": {
            "runs_reserved": 0,
            "runs_launched": 0,
            "updates_reserved": 0,
            "updates_actual": 0,
        },
        "attempts": [],
        "conditions": {},
    }


def load_ledger(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise FileNotFoundError(str(path))
    try:
        data = read_strict_json_file(path)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError) as exc:
        raise LedgerCorruptedError(f"台帳JSONの読込・検証に失敗しました: {exc}") from exc
    if not isinstance(data, dict) or data.get("schema") != "et2-ledger-v1":
        raise LedgerCorruptedError("台帳JSONの構造またはschemaが不正です")
    if not isinstance(data.get("budget"), dict) or not isinstance(data.get("attempts"), list) or not isinstance(data.get("conditions"), dict):
        raise LedgerCorruptedError("台帳JSONの必須フィールド型が不正です")
    return data


def save_ledger(path: Path, ledger: dict[str, Any]) -> None:
    ledger["updated_utc"] = utc_now()
    write_atomic_json(path, ledger)


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def verify_run_complete(attempt_dir: Path, expected_exec_key: str) -> tuple[dict[str, Any] | None, str]:
    """Verify run_complete.json and raw s4.jsonl / s4.log SHA-256 hashes strictly."""
    rc_path = attempt_dir / "run_complete.json"
    if not rc_path.is_file() or rc_path.is_symlink():
        return None, "missing_run_complete"
    try:
        rc = read_strict_json_file(rc_path)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
        return None, "corrupted_run_complete"
    if not isinstance(rc, dict):
        return None, "invalid_run_complete_type"
    if rc.get("execution_key") != expected_exec_key:
        return None, "execution_key_mismatch"
    if rc.get("terminated_reason") != "completed" or rc.get("exit_code") != 0:
        return None, "run_not_clean_completed"

    jsonl_name = rc.get("jsonl_file")
    log_name = rc.get("log_file")
    if not isinstance(jsonl_name, str) or not isinstance(log_name, str):
        return None, "invalid_raw_file_refs"
    jsonl_path = attempt_dir / jsonl_name
    log_path = attempt_dir / log_name
    if not jsonl_path.is_file() or jsonl_path.is_symlink() or not log_path.is_file() or log_path.is_symlink():
        return None, "missing_raw_files"
    if file_sha256(jsonl_path) != rc.get("jsonl_sha256"):
        return None, "jsonl_hash_mismatch"
    if file_sha256(log_path) != rc.get("log_sha256"):
        return None, "log_hash_mismatch"
    return rc, "verified_run"


def verify_audit_complete(attempt_dir: Path, expected_audit_key: str) -> tuple[dict[str, Any] | None, str]:
    """Verify audit_complete.json strictly against expected audit_key."""
    ac_path = attempt_dir / "audit_complete.json"
    if not ac_path.is_file() or ac_path.is_symlink():
        return None, "missing_audit_complete"
    try:
        ac = read_strict_json_file(ac_path)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
        return None, "corrupted_audit_complete"
    if not isinstance(ac, dict):
        return None, "invalid_audit_complete_type"
    if ac.get("audit_key") != expected_audit_key:
        return None, "audit_key_mismatch"
    status = ac.get("status")
    if status not in ("OK", "NG"):
        return None, "invalid_audit_status"
    return ac, "verified_audit"
