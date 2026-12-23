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


REQUIRED_BUDGET_KEYS = (
    "runs_reserved",
    "runs_launched",
    "updates_reserved",
    "updates_actual",
)
VALID_CHECK_STATUSES = frozenset({"OK", "NG", "未実施", "対象外"})


def _is_strict_nonneg_int(val: Any) -> bool:
    return not isinstance(val, bool) and isinstance(val, int) and val >= 0


def has_existing_run_evidence(out_dir: Path) -> bool:
    """Return True if any attempt directory or completed report exists inside out_dir."""
    conds_dir = out_dir / "conditions"
    if conds_dir.is_dir():
        try:
            if any(conds_dir.iterdir()):
                return True
        except OSError:
            return True
    for name in ("manifest.json", "checks.json"):
        if (out_dir / name).exists():
            return True
    return False


def _is_safe_attempt_rel_dir(rel: str) -> bool:
    parts = rel.split("/")
    if len(parts) != 4 or parts[0] != "conditions" or parts[2] != "attempts":
        return False
    if any(not p or p in (".", "..") or "\\" in p for p in parts):
        return False
    return True


def find_untracked_attempts(out_dir: Path, ledger: dict[str, Any]) -> list[str]:
    """Return sorted relative paths of any attempt entries on disk missing from ledger.attempts."""
    conds_dir = out_dir / "conditions"
    if not conds_dir.exists():
        return []
    if not conds_dir.is_dir():
        return ["conditions"]

    tracked_rels: set[str] = set()
    for att in ledger.get("attempts", []):
        if isinstance(att, dict):
            rel = att.get("attempt_rel_dir")
            if isinstance(rel, str) and rel.strip():
                tracked_rels.add(rel.rstrip("/"))

    untracked: list[str] = []
    try:
        with os.scandir(conds_dir) as cond_it:
            for cond_entry in cond_it:
                if not cond_entry.is_dir(follow_symlinks=False):
                    untracked.append(f"conditions/{cond_entry.name}")
                    continue
                with os.scandir(cond_entry.path) as sub_it:
                    for sub_entry in sub_it:
                        if sub_entry.name != "attempts":
                            untracked.append(f"conditions/{cond_entry.name}/{sub_entry.name}")
                            continue
                        if not sub_entry.is_dir(follow_symlinks=False):
                            untracked.append(f"conditions/{cond_entry.name}/attempts")
                            continue
                        with os.scandir(sub_entry.path) as att_it:
                            for att_entry in att_it:
                                rel = f"conditions/{cond_entry.name}/attempts/{att_entry.name}"
                                if rel not in tracked_rels:
                                    untracked.append(rel)
    except OSError:
        return ["conditions_unreadable"]
    return sorted(untracked)


def has_unreconciled_evidence(out_dir: Path, ledger: dict[str, Any]) -> tuple[bool, str]:
    """Detect ledger rollback or untracked attempts/reports inconsistent with ledger contents."""
    untracked = find_untracked_attempts(out_dir, ledger)
    if untracked:
        return True, f"untracked_attempts:{','.join(untracked[:5])}"

    if len(ledger.get("attempts", [])) == 0:
        conds_dir = out_dir / "conditions"
        if conds_dir.is_dir():
            try:
                if any(conds_dir.iterdir()):
                    return True, "conditions_present_with_empty_attempts"
            except OSError:
                return True, "conditions_unreadable"
        if any((out_dir / name).exists() for name in ("manifest.json", "checks.json")):
            cond_map = ledger.get("conditions", {})
            if not isinstance(cond_map, dict) or len(cond_map) == 0:
                return True, "completed_reports_with_empty_attempts"

            all_external = all(
                isinstance(v, dict) and v.get("reused_from_external") is True
                for v in cond_map.values()
            )
            all_external_or_budget_hold = all(
                isinstance(v, dict) and (
                    v.get("reused_from_external") is True
                    or (
                        v.get("no_launch_hold") is True
                        and v.get("status") == "held_budget"
                        and v.get("latest_attempt_id") is None
                    )
                )
                for v in cond_map.values()
            )
            if not all_external_or_budget_hold:
                return True, "completed_reports_with_empty_attempts"
            if not all_external:
                mf_path = out_dir / "manifest.json"
                if mf_path.exists():
                    try:
                        mf = read_strict_json_file(mf_path)
                    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
                        return True, "manifest_unreadable_with_empty_attempts"
                    if not isinstance(mf, dict):
                        return True, "manifest_invalid_with_empty_attempts"
                    mf_attempts = mf.get("attempts")
                    mf_budget = mf.get("budget")
                    if (
                        not isinstance(mf_attempts, list)
                        or len(mf_attempts) != 0
                        or mf.get("godot_runs") != 0
                        or not isinstance(mf_budget, dict)
                        or mf_budget.get("runs_reserved") != 0
                        or mf_budget.get("updates_reserved") != 0
                    ):
                        return True, "manifest_contradicts_no_launch_hold"
    return False, "ok"


def load_ledger(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise FileNotFoundError(str(path))
    try:
        data = read_strict_json_file(path)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError) as exc:
        raise LedgerCorruptedError(f"台帳JSONの読込・検証に失敗しました: {exc}") from exc
    if not isinstance(data, dict) or data.get("schema") != "et2-ledger-v1":
        raise LedgerCorruptedError("台帳JSONの構造またはschemaが不正です")
    fp = data.get("plan_fingerprint")
    src = data.get("source_sha")
    if not isinstance(fp, str) or fp.strip() == "":
        raise LedgerCorruptedError("台帳JSONの plan_fingerprint が欠落または不正です")
    if not isinstance(src, str) or src.strip() == "":
        raise LedgerCorruptedError("台帳JSONの source_sha が欠落または不正です")

    budget = data.get("budget")
    attempts = data.get("attempts")
    conditions = data.get("conditions")
    if not isinstance(budget, dict) or not isinstance(attempts, list) or not isinstance(conditions, dict):
        raise LedgerCorruptedError("台帳JSONの必須フィールド型が不正です")

    for k in REQUIRED_BUDGET_KEYS:
        if k not in budget or not _is_strict_nonneg_int(budget[k]):
            raise LedgerCorruptedError(f"台帳 budget['{k}'] が欠落または非負整数ではありません")

    total_req_updates = 0
    seen_rel_dirs: set[str] = set()
    for idx, att in enumerate(attempts):
        if not isinstance(att, dict):
            raise LedgerCorruptedError(f"台帳 attempts[{idx}] がオブジェクトではありません")
        upd = att.get("updates_requested")
        if isinstance(upd, bool) or not isinstance(upd, int) or upd <= 0:
            raise LedgerCorruptedError(f"台帳 attempts[{idx}].updates_requested が正整数ではありません")
        if "attempt_rel_dir" in att:
            rel = att.get("attempt_rel_dir")
            if not isinstance(rel, str) or not _is_safe_attempt_rel_dir(rel.rstrip("/")):
                raise LedgerCorruptedError(f"台帳 attempts[{idx}].attempt_rel_dir が不正です: {rel!r}")
            norm_rel = rel.rstrip("/")
            if norm_rel in seen_rel_dirs:
                raise LedgerCorruptedError(f"台帳 attempts の attempt_rel_dir が重複しています: {norm_rel}")
            seen_rel_dirs.add(norm_rel)
        total_req_updates += upd

    if budget["runs_reserved"] < len(attempts):
        raise LedgerCorruptedError(
            f"台帳 budget.runs_reserved ({budget['runs_reserved']}) が試行件数 ({len(attempts)}) を下回っています"
        )
    if budget["runs_launched"] > budget["runs_reserved"]:
        raise LedgerCorruptedError(
            f"台帳 budget.runs_launched ({budget['runs_launched']}) が runs_reserved ({budget['runs_reserved']}) を超過しています"
        )
    if budget["updates_reserved"] < total_req_updates:
        raise LedgerCorruptedError(
            f"台帳 budget.updates_reserved ({budget['updates_reserved']}) が試行予約合計 ({total_req_updates}) を下回っています"
        )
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


def verify_audit_complete(
    attempt_dir: Path,
    expected_audit_key: str,
    *,
    expected_exec_key: str | None = None,
    expected_audit_def_version: str | None = None,
    expected_file_sha256: str | None = None,
    required_check_ids: tuple[str, ...] = (),
    require_external_audit_ok: bool = False,
) -> tuple[dict[str, Any] | None, str]:
    """Verify audit_complete.json strictly: hash, schema, keys, non-empty checks, and status consistency."""
    ac_path = attempt_dir / "audit_complete.json"
    if not ac_path.is_file() or ac_path.is_symlink():
        return None, "missing_audit_complete"

    if expected_file_sha256 is not None:
        if not isinstance(expected_file_sha256, str) or not expected_file_sha256:
            return None, "missing_audit_complete_ledger_hash"
        try:
            actual_file_sha = file_sha256(ac_path)
        except OSError:
            return None, "audit_complete_read_error"
        if actual_file_sha != expected_file_sha256:
            return None, "audit_complete_hash_mismatch"

    try:
        ac = read_strict_json_file(ac_path)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
        return None, "corrupted_audit_complete"
    if not isinstance(ac, dict):
        return None, "invalid_audit_complete_type"
    if ac.get("schema") != "et2-audit-complete-v1":
        return None, "invalid_audit_complete_schema"
    if ac.get("audit_key") != expected_audit_key:
        return None, "audit_key_mismatch"
    if expected_exec_key is not None and ac.get("execution_key") != expected_exec_key:
        return None, "audit_execution_key_mismatch"
    if expected_audit_def_version is not None and ac.get("audit_def_version") != expected_audit_def_version:
        return None, "audit_def_version_mismatch"
    if not isinstance(ac.get("observed"), dict):
        return None, "invalid_audit_observed_type"

    status = ac.get("status")
    if status not in ("OK", "NG"):
        return None, "invalid_audit_status"

    chks = ac.get("checks")
    if not isinstance(chks, list) or len(chks) == 0:
        return None, "missing_or_empty_audit_checks"

    seen_ids: dict[str, str] = {}
    for item in chks:
        if not isinstance(item, dict):
            return None, "invalid_audit_check_entry"
        cid = item.get("check_id")
        cst = item.get("status")
        if not isinstance(cid, str) or not cid.strip():
            return None, "invalid_audit_check_id"
        if cid in seen_ids:
            return None, "duplicate_audit_check_id"
        if cst not in VALID_CHECK_STATUSES:
            return None, "invalid_audit_check_status"
        seen_ids[cid] = cst

    ng_count = sum(1 for cst in seen_ids.values() if cst == "NG")
    if status == "OK":
        if ng_count > 0:
            return None, "audit_status_ok_with_ng_check"
        if required_check_ids:
            for req_id in required_check_ids:
                if req_id not in seen_ids:
                    return None, f"missing_required_check:{req_id}"
        if seen_ids.get("exec_status") != "OK":
            return None, "audit_status_ok_without_exec_ok"
        if require_external_audit_ok and seen_ids.get("external_5d_audit") != "OK":
            return None, "audit_status_ok_without_external_audit_ok"
    elif status == "NG":
        if ng_count == 0:
            return None, "audit_status_ng_without_ng_check"

    return ac, "verified_audit"
