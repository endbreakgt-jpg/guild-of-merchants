"""Strict JSON loader and Plan v1 validator for ET-1."""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import PLAN_SCHEMA_VERSION, repo_root
from .constants import (
    ALLOWED_CHECKS,
    ALLOWED_METRICS,
    ALL_MODES,
    DAY_MAX,
    DAY_MIN,
    EXPECTED_INITIAL_DAY,
    EXPECTED_MAX_RUNS,
    EXPECTED_MAX_UPDATES,
    EXPECTED_PROFILE,
    EXPECTED_PURPOSE,
    EXPECTED_SEED,
    EXPECTED_SOURCE_SHA,
    EXPECTED_UPDATES,
    FILE_PREFIX,
    MODE_DECLARED_SETTINGS,
    PLAN_KEYS,
    REQUIRED_CHECKS,
)


class PlanError(ValueError):
    """Raised when a plan JSON file is malformed or violates the v1 schema."""


@dataclass(frozen=True)
class ValidatedPlan:
    version: int
    profile: str
    purpose: str
    source_sha: str
    input_dir_raw: str
    input_dir: Path
    seed: int
    initial_day: int
    updates: int
    baseline: str
    candidates: tuple[str, ...]
    windows: tuple[tuple[int, int], ...]
    checks: tuple[str, ...]
    max_runs: int
    max_updates: int
    metrics: tuple[str, ...]
    example_limit: int
    fingerprint: str

    @property
    def selected_modes(self) -> tuple[str, ...]:
        return (self.baseline,) + self.candidates

    def required_input_files(self) -> dict[str, Path]:
        """Return logical role -> absolute Path map for selected modes only."""
        files: dict[str, Path] = {
            "economy.csv": self.input_dir / f"{FILE_PREFIX}economy.csv",
            "comparison.csv": self.input_dir / f"{FILE_PREFIX}comparison.csv",
        }
        for mode in self.selected_modes:
            key = f"{mode}_daily.csv"
            files[key] = self.input_dir / f"{FILE_PREFIX}{key}"
        return files

    def to_sanitized_dict(self, base_root: Path | None = None) -> dict[str, Any]:
        """Return JSON-serializable plan dict without leaking local absolute user paths."""
        root = base_root if base_root is not None else repo_root()
        display_input = _sanitize_dir_label(self.input_dir_raw, self.input_dir, root)
        return {
            "version": self.version,
            "profile": self.profile,
            "purpose": self.purpose,
            "source_sha": self.source_sha,
            "source_sha_note": "保存表取得元SHA（元実走SHAとは区別）",
            "input_dir": display_input,
            "seed": self.seed,
            "initial_day": self.initial_day,
            "updates": self.updates,
            "baseline": self.baseline,
            "candidates": list(self.candidates),
            "windows": [[lo, hi] for lo, hi in self.windows],
            "checks": list(self.checks),
            "max_runs": self.max_runs,
            "max_updates": self.max_updates,
            "metrics": list(self.metrics),
            "example_limit": self.example_limit,
            "declared_settings_source": "出典申告（元CSV外の設定情報）",
            "declared_modes": {m: MODE_DECLARED_SETTINGS[m] for m in self.selected_modes},
            "selected_input_files": [f"{FILE_PREFIX}{k}" for k in sorted(self.required_input_files().keys())],
            "plan_fingerprint": self.fingerprint,
        }


def _sanitize_dir_label(raw: str, resolved: Path, root: Path) -> str:
    if not Path(raw).is_absolute():
        return raw.replace("\\", "/")
    try:
        rel = resolved.resolve().relative_to(root.resolve())
        return rel.as_posix()
    except ValueError:
        return f"<external_input_dir>/{resolved.name}"


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for key, val in pairs:
        if key in obj:
            raise PlanError(f"JSON重複キーを検出: {key}")
        obj[key] = val
    return obj


def _reject_constant(token: str) -> Any:
    raise PlanError(f"非有限JSON値を検出: {token}")


def _require_strict_int(obj: dict[str, Any], key: str) -> int:
    val = obj[key]
    if isinstance(val, bool) or not isinstance(val, int):
        raise PlanError(f"キー '{key}' は真偽値ではない整数である必要があります: {val!r}")
    return val


def _require_nonempty_str(obj: dict[str, Any], key: str) -> str:
    val = obj[key]
    if not isinstance(val, str) or val.strip() == "":
        raise PlanError(f"キー '{key}' は空でない文字列である必要があります: {val!r}")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in val):
        raise PlanError(f"キー '{key}' に制御文字を含めることはできません")
    return val


def _require_str_list(obj: dict[str, Any], key: str) -> list[str]:
    val = obj[key]
    if not isinstance(val, list) or len(val) == 0:
        raise PlanError(f"キー '{key}' は空でない配列である必要があります")
    out: list[str] = []
    seen: set[str] = set()
    for i, item in enumerate(val):
        if not isinstance(item, str) or item == "":
            raise PlanError(f"キー '{key}[{i}]' は空でない文字列である必要があります: {item!r}")
        if item in seen:
            raise PlanError(f"キー '{key}' に重複値があります: {item}")
        seen.add(item)
        out.append(item)
    return out


def load_strict_json_file(path: Path) -> Any:
    """Load JSON strictly rejecting duplicate keys and NaN/Infinity."""
    try:
        text = path.read_text(encoding="utf-8-sig")
    except UnicodeDecodeError as exc:
        raise PlanError(f"計画JSONのUTF-8復号に失敗しました: {exc}") from exc
    try:
        return json.loads(
            text,
            object_pairs_hook=_strict_object_pairs_hook,
            parse_constant=_reject_constant,
        )
    except json.JSONDecodeError as exc:
        raise PlanError(f"計画JSONの構文エラー: line={exc.lineno} col={exc.colno}: {exc.msg}") from exc


def validate_plan_data(data: Any, base_root: Path | None = None) -> ValidatedPlan:
    """Validate decoded plan JSON object strictly against ET-1 Plan v1."""
    if not isinstance(data, dict):
        raise PlanError("計画JSONのルートはオブジェクトである必要があります")

    unknown = sorted(set(data.keys()) - PLAN_KEYS)
    if unknown:
        raise PlanError(f"未知の計画キーを検出: {', '.join(unknown)}")
    missing = sorted(PLAN_KEYS - set(data.keys()))
    if missing:
        raise PlanError(f"必須の計画キーが不足しています: {', '.join(missing)}")

    version = _require_strict_int(data, "version")
    if version != PLAN_SCHEMA_VERSION:
        raise PlanError(f"未対応の計画versionです: {version} (期待: {PLAN_SCHEMA_VERSION})")

    profile = _require_nonempty_str(data, "profile")
    if profile != EXPECTED_PROFILE:
        raise PlanError(f"未対応のprofileです: {profile} (期待: {EXPECTED_PROFILE})")

    purpose = _require_nonempty_str(data, "purpose")
    if purpose != EXPECTED_PURPOSE:
        raise PlanError(f"未対応のpurposeです: {purpose} (期待: {EXPECTED_PURPOSE})")

    source_sha = _require_nonempty_str(data, "source_sha")
    if source_sha != EXPECTED_SOURCE_SHA:
        raise PlanError(f"未対応のsource_shaです: {source_sha} (期待: {EXPECTED_SOURCE_SHA})")

    input_dir_raw = _require_nonempty_str(data, "input_dir")
    raw_path = Path(input_dir_raw)
    root = base_root if base_root is not None else repo_root()
    if raw_path.is_absolute():
        input_dir = raw_path
    else:
        input_dir = root / raw_path

    seed = _require_strict_int(data, "seed")
    if seed != EXPECTED_SEED:
        raise PlanError(f"未対応のseedです: {seed} (期待: {EXPECTED_SEED})")

    initial_day = _require_strict_int(data, "initial_day")
    if initial_day != EXPECTED_INITIAL_DAY:
        raise PlanError(f"未対応のinitial_dayです: {initial_day} (期待: {EXPECTED_INITIAL_DAY})")

    updates = _require_strict_int(data, "updates")
    if updates != EXPECTED_UPDATES:
        raise PlanError(f"未対応のupdatesです: {updates} (期待: {EXPECTED_UPDATES})")

    max_runs = _require_strict_int(data, "max_runs")
    if max_runs != EXPECTED_MAX_RUNS:
        raise PlanError(f"ET-1ではmax_runs=0のみ許可されています: {max_runs}")

    max_updates = _require_strict_int(data, "max_updates")
    if max_updates != EXPECTED_MAX_UPDATES:
        raise PlanError(f"ET-1ではmax_updates=0のみ許可されています: {max_updates}")

    baseline = _require_nonempty_str(data, "baseline")
    if baseline not in ALL_MODES:
        raise PlanError(f"不明なbaseline方式です: {baseline} (許可: {', '.join(ALL_MODES)})")

    candidates = _require_str_list(data, "candidates")
    if not (1 <= len(candidates) <= 3):
        raise PlanError(f"candidatesは1〜3件で指定してください: {len(candidates)}")
    for mode in candidates:
        if mode not in ALL_MODES:
            raise PlanError(f"不明なcandidate方式です: {mode} (許可: {', '.join(ALL_MODES)})")
        if mode == baseline:
            raise PlanError(f"candidatesにbaselineと同じ方式が含まれています: {mode}")

    raw_windows = data["windows"]
    if not isinstance(raw_windows, list) or len(raw_windows) == 0:
        raise PlanError("キー 'windows' は空でない配列である必要があります")
    parsed_windows: list[tuple[int, int]] = []
    for i, w in enumerate(raw_windows):
        if not isinstance(w, list) or len(w) != 2:
            raise PlanError(f"windows[{i}] は [lo, hi] の2要素配列である必要があります")
        lo, hi = w[0], w[1]
        if isinstance(lo, bool) or not isinstance(lo, int) or isinstance(hi, bool) or not isinstance(hi, int):
            raise PlanError(f"windows[{i}] の要素は真偽値ではない整数である必要があります: {w!r}")
        if lo < DAY_MIN or hi > DAY_MAX:
            raise PlanError(f"windows[{i}] が許容範囲 [{DAY_MIN}, {DAY_MAX}] 外です: [{lo}, {hi}]")
        if lo > hi:
            raise PlanError(f"windows[{i}] の日付が逆転しています: [{lo}, {hi}]")
        parsed_windows.append((lo, hi))
    sorted_wins = sorted(parsed_windows)
    for i in range(1, len(sorted_wins)):
        if sorted_wins[i][0] <= sorted_wins[i - 1][1]:
            raise PlanError(f"windowsに重複または重なりがあります: {sorted_wins[i - 1]} と {sorted_wins[i]}")

    checks = _require_str_list(data, "checks")
    for chk in checks:
        if chk not in ALLOWED_CHECKS:
            raise PlanError(f"不明なcheck種別です: {chk} (許可: {', '.join(ALLOWED_CHECKS)})")
    for req in REQUIRED_CHECKS:
        if req not in checks:
            raise PlanError(f"必須のcheckが不足しています: {req}")

    metrics = _require_str_list(data, "metrics")
    for m in metrics:
        if m not in ALLOWED_METRICS:
            raise PlanError(f"不明なmetricです: {m}")

    example_limit = _require_strict_int(data, "example_limit")
    if not (0 <= example_limit <= 100):
        raise PlanError(f"example_limitは0〜100の範囲で指定してください: {example_limit}")

    canonical = {
        "version": version,
        "profile": profile,
        "purpose": purpose,
        "source_sha": source_sha,
        "input_dir": str(input_dir),
        "seed": seed,
        "initial_day": initial_day,
        "updates": updates,
        "baseline": baseline,
        "candidates": candidates,
        "windows": [[lo, hi] for lo, hi in parsed_windows],
        "checks": checks,
        "max_runs": max_runs,
        "max_updates": max_updates,
        "metrics": metrics,
        "example_limit": example_limit,
    }
    fp = hashlib.sha256(
        json.dumps(canonical, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    ).hexdigest()

    return ValidatedPlan(
        version=version,
        profile=profile,
        purpose=purpose,
        source_sha=source_sha,
        input_dir_raw=input_dir_raw,
        input_dir=input_dir,
        seed=seed,
        initial_day=initial_day,
        updates=updates,
        baseline=baseline,
        candidates=tuple(candidates),
        windows=tuple(parsed_windows),
        checks=tuple(checks),
        max_runs=max_runs,
        max_updates=max_updates,
        metrics=tuple(metrics),
        example_limit=example_limit,
        fingerprint=fp,
    )


def load_and_validate_plan(plan_path: Path, base_root: Path | None = None) -> ValidatedPlan:
    if not plan_path.exists():
        raise PlanError(f"計画ファイルが存在しません: {plan_path}")
    if not plan_path.is_file():
        raise PlanError(f"計画パスが通常ファイルではありません: {plan_path}")
    raw = load_strict_json_file(plan_path)
    return validate_plan_data(raw, base_root=base_root)
