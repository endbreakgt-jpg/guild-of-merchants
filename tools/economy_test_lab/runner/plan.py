"""Strict JSON Plan v2 validator for ET-2 Godot execution management."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from ..plan import PlanError, load_strict_json_file
from .constants import (
    RUNNER_CONDITION_KEYS,
    RUNNER_MAX_OUTPUT_BYTES,
    RUNNER_MAX_RUNS_LIMIT,
    RUNNER_MAX_TIMEOUT_SECONDS,
    RUNNER_MAX_UPDATES_LIMIT,
    RUNNER_PLAN_KEYS,
    RUNNER_PLAN_SCHEMA_VERSION,
    RUNNER_PROFILE_S4,
    RUNNER_SOURCE_SHA,
    S4_EXPECTED_CONDITION,
)

SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$")


@dataclass(frozen=True)
class RunnerCondition:
    id: str
    mode: str
    seed: int
    initial_day: int
    updates: int

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "mode": self.mode,
            "seed": self.seed,
            "initial_day": self.initial_day,
            "updates": self.updates,
        }


@dataclass(frozen=True)
class ValidatedRunnerPlan:
    version: int
    profile: str
    source_sha: str
    conditions: tuple[RunnerCondition, ...]
    max_runs: int
    max_updates: int
    timeout_seconds: int
    max_output_bytes: int
    fingerprint: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "version": self.version,
            "profile": self.profile,
            "source_sha": self.source_sha,
            "conditions": [c.to_dict() for c in self.conditions],
            "max_runs": self.max_runs,
            "max_updates": self.max_updates,
            "timeout_seconds": self.timeout_seconds,
            "max_output_bytes": self.max_output_bytes,
            "plan_fingerprint": self.fingerprint,
        }


def _strict_int(obj: dict[str, Any], key: str) -> int:
    val = obj[key]
    if isinstance(val, bool) or not isinstance(val, int):
        raise PlanError(f"キー '{key}' は真偽値ではない整数である必要があります: {val!r}")
    return val


def _strict_str(obj: dict[str, Any], key: str) -> str:
    val = obj[key]
    if not isinstance(val, str) or val.strip() == "":
        raise PlanError(f"キー '{key}' は空でない文字列である必要があります: {val!r}")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in val):
        raise PlanError(f"キー '{key}' に制御文字を含めることはできません")
    return val


def validate_runner_plan_data(
    data: Any,
    *,
    allow_internal_conditions: bool = False,
    max_runs_limit: int | None = None,
    max_updates_limit: int | None = None,
) -> ValidatedRunnerPlan:
    """Validate ET-2 Plan v2 strictly. Arbitrary commands and out-of-budget plans are rejected."""
    if not isinstance(data, dict):
        raise PlanError("ET-2計画JSONのルートはオブジェクトである必要があります")

    unknown = sorted(set(data.keys()) - RUNNER_PLAN_KEYS)
    if unknown:
        raise PlanError(f"未知のET-2計画キーを検出: {', '.join(unknown)}")
    missing = sorted(RUNNER_PLAN_KEYS - set(data.keys()))
    if missing:
        raise PlanError(f"必須のET-2計画キーが不足しています: {', '.join(missing)}")

    version = _strict_int(data, "version")
    if version != RUNNER_PLAN_SCHEMA_VERSION:
        raise PlanError(f"未対応のET-2計画versionです: {version} (期待: {RUNNER_PLAN_SCHEMA_VERSION})")

    profile = _strict_str(data, "profile")
    if profile != RUNNER_PROFILE_S4:
        raise PlanError(f"未対応のprofileです: {profile} (期待: {RUNNER_PROFILE_S4})")

    source_sha = _strict_str(data, "source_sha")
    if source_sha != RUNNER_SOURCE_SHA:
        raise PlanError(f"未対応のsource_shaです: {source_sha} (期待: {RUNNER_SOURCE_SHA})")

    runs_cap = RUNNER_MAX_RUNS_LIMIT if not allow_internal_conditions or max_runs_limit is None else max_runs_limit
    upd_cap = RUNNER_MAX_UPDATES_LIMIT if not allow_internal_conditions or max_updates_limit is None else max_updates_limit

    max_runs = _strict_int(data, "max_runs")
    if not (0 <= max_runs <= runs_cap):
        raise PlanError(f"max_runs は 0〜{runs_cap} の範囲で指定してください: {max_runs}")

    max_updates = _strict_int(data, "max_updates")
    if not (0 <= max_updates <= upd_cap):
        raise PlanError(f"max_updates は 0〜{upd_cap} の範囲で指定してください: {max_updates}")

    timeout_seconds = _strict_int(data, "timeout_seconds")
    if not (1 <= timeout_seconds <= RUNNER_MAX_TIMEOUT_SECONDS):
        raise PlanError(f"timeout_seconds は 1〜{RUNNER_MAX_TIMEOUT_SECONDS} の範囲で指定してください: {timeout_seconds}")

    max_output_bytes = _strict_int(data, "max_output_bytes")
    if not (1 <= max_output_bytes <= RUNNER_MAX_OUTPUT_BYTES):
        raise PlanError(f"max_output_bytes は 1〜{RUNNER_MAX_OUTPUT_BYTES} の範囲で指定してください: {max_output_bytes}")

    raw_conds = data["conditions"]
    if not isinstance(raw_conds, list) or len(raw_conds) == 0:
        raise PlanError("conditions は空でない配列である必要があります")
    if not allow_internal_conditions and len(raw_conds) != 1:
        raise PlanError(f"ET-2公開計画ではconditionsは1件(s4)のみ許可されています: {len(raw_conds)}")

    conds: list[RunnerCondition] = []
    seen_ids: set[str] = set()
    for i, raw_c in enumerate(raw_conds):
        if not isinstance(raw_c, dict):
            raise PlanError(f"conditions[{i}] はオブジェクトである必要があります")
        c_unk = sorted(set(raw_c.keys()) - RUNNER_CONDITION_KEYS)
        if c_unk:
            raise PlanError(f"conditions[{i}] に未知キーがあります: {', '.join(c_unk)}")
        c_miss = sorted(RUNNER_CONDITION_KEYS - set(raw_c.keys()))
        if c_miss:
            raise PlanError(f"conditions[{i}] に必須キーが不足しています: {', '.join(c_miss)}")

        cid = _strict_str(raw_c, "id")
        if not SAFE_ID_RE.match(cid):
            raise PlanError(f"conditions[{i}].id が安全な識別子ではありません: {cid!r}")
        if cid in seen_ids:
            raise PlanError(f"conditions の id が重複しています: {cid}")
        seen_ids.add(cid)

        mode = _strict_str(raw_c, "mode")
        seed = _strict_int(raw_c, "seed")
        initial_day = _strict_int(raw_c, "initial_day")
        updates = _strict_int(raw_c, "updates")
        if updates <= 0:
            raise PlanError(f"conditions[{i}].updates は正整数である必要があります: {updates}")

        if not allow_internal_conditions:
            expected = S4_EXPECTED_CONDITION
            if (
                cid != expected["id"]
                or mode != expected["mode"]
                or seed != expected["seed"]
                or initial_day != expected["initial_day"]
                or updates != expected["updates"]
            ):
                raise PlanError(
                    f"ET-2公開計画では固定条件 {expected} のみ許可されています: "
                    f"{{'id': {cid!r}, 'mode': {mode!r}, 'seed': {seed}, 'initial_day': {initial_day}, 'updates': {updates}}}"
                )

        conds.append(RunnerCondition(id=cid, mode=mode, seed=seed, initial_day=initial_day, updates=updates))

    canonical = {
        "version": version,
        "profile": profile,
        "source_sha": source_sha,
        "conditions": [c.to_dict() for c in conds],
        "max_runs": max_runs,
        "max_updates": max_updates,
        "timeout_seconds": timeout_seconds,
        "max_output_bytes": max_output_bytes,
    }
    fp = hashlib.sha256(
        json.dumps(canonical, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    ).hexdigest()

    return ValidatedRunnerPlan(
        version=version,
        profile=profile,
        source_sha=source_sha,
        conditions=tuple(conds),
        max_runs=max_runs,
        max_updates=max_updates,
        timeout_seconds=timeout_seconds,
        max_output_bytes=max_output_bytes,
        fingerprint=fp,
    )


def load_and_validate_runner_plan(plan_path: Path) -> ValidatedRunnerPlan:
    if not plan_path.exists():
        raise PlanError(f"計画ファイルが存在しません: {plan_path}")
    if not plan_path.is_file():
        raise PlanError(f"計画パスが通常ファイルではありません: {plan_path}")
    raw = load_strict_json_file(plan_path)
    return validate_runner_plan_data(raw)


def peek_plan_version(plan_path: Path) -> int:
    """Read plan JSON strictly and return its integer version (raises PlanError on bad JSON/version)."""
    if not plan_path.exists():
        raise PlanError(f"計画ファイルが存在しません: {plan_path}")
    if not plan_path.is_file():
        raise PlanError(f"計画パスが通常ファイルではありません: {plan_path}")
    raw = load_strict_json_file(plan_path)
    if not isinstance(raw, dict):
        raise PlanError("計画JSONのルートはオブジェクトである必要があります")
    if "version" not in raw:
        raise PlanError("計画JSONに必須キー 'version' がありません")
    ver = raw["version"]
    if isinstance(ver, bool) or not isinstance(ver, int):
        raise PlanError(f"キー 'version' は真偽値ではない整数である必要があります: {ver!r}")
    return ver
