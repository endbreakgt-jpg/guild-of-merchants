"""Strict validator for ET-3b plan (`schema = 'et3b-infra-v1'`)."""

from __future__ import annotations

import hashlib
import json
import math
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from ..audit.io_strict import _reject_nonfinite, _strict_pairs_hook, check_no_symlinks_on_path
from .constants import (
    ALLOWED_CHECK_SCOPES,
    ALLOWED_DATA_CLASSES,
    ALLOWED_RAW_FORMATS,
    ALLOWED_ROLES,
    ARTIFACT_REF_KEYS,
    ARTIFACT_SLOT_KEYS,
    COMPARISON_KIND_RULES,
    INFRA_AUDIT_PLAN_SCHEMA,
    INSTRUMENTATION_KEYS,
    LEGACY_ARTIFACT_REF_KEYS,
    OPTIONAL_ROLE_KEYS,
    OPTIONAL_SETTINGS_KEYS,
    ROLE_KEYS,
    SETTINGS_KEYS,
    TOP_KEYS,
    expected_capacity_unit_for_mode,
)

HEX40_RE = re.compile(r"^[0-9a-f]{40}$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
SAFE_TOKEN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


class InfraPlanError(ValueError):
    """Plan schema, path, or unknown-format error (exit 2)."""


@dataclass(frozen=True)
class InfraArtifactRef:
    slot: str
    rel_path: str
    size_bytes: int
    sha256: str
    target_raw_sha256: str | None = None
    auditor_version: str | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "path": self.rel_path,
            "size_bytes": self.size_bytes,
            "sha256": self.sha256,
        }
        if self.target_raw_sha256 is not None:
            out["target_raw_sha256"] = self.target_raw_sha256
        if self.auditor_version is not None:
            out["auditor_version"] = self.auditor_version
        return out


@dataclass(frozen=True)
class InfraSettings:
    mode: str
    factor: int | float
    preserve: bool
    threshold: int
    instrumentation_enabled: bool
    instrumentation_detail: bool
    capacity_unit: str | None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "mode": self.mode,
            "factor": self.factor,
            "preserve": self.preserve,
            "threshold": self.threshold,
            "instrumentation": {
                "enabled": self.instrumentation_enabled,
                "detail": self.instrumentation_detail,
            },
        }
        if self.capacity_unit is not None:
            out["capacity_unit"] = self.capacity_unit
        return out


@dataclass(frozen=True)
class InfraRole:
    role: str
    run_id: str
    baseline_code_sha: str
    target_code_sha: str
    observer_code_sha: str
    godot_version: str
    godot_binary_sha256: str
    seed: int
    initial_day: int
    updates: int
    settings: InfraSettings
    master_fingerprint: str
    geo_fingerprint: str
    exit_code: int
    pass_day: int | None
    error_count: int
    final_digest: str
    final_rng: int | None
    trace_granularity: str
    recorded_wall_ms: float | None
    recorded_size_bytes: int | None
    artifacts: dict[str, InfraArtifactRef]

    def to_sanitized_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "run_id": self.run_id,
            "baseline_code_sha": self.baseline_code_sha,
            "target_code_sha": self.target_code_sha,
            "observer_code_sha": self.observer_code_sha,
            "godot_version": self.godot_version,
            "godot_binary_sha256": self.godot_binary_sha256,
            "seed": self.seed,
            "initial_day": self.initial_day,
            "updates": self.updates,
            "settings": self.settings.to_dict(),
            "master_fingerprint": self.master_fingerprint,
            "geo_fingerprint": self.geo_fingerprint,
            "exit_code": self.exit_code,
            "pass_day": self.pass_day,
            "error_count": self.error_count,
            "final_digest": self.final_digest,
            "final_rng": self.final_rng,
            "trace_granularity": self.trace_granularity,
            "artifacts": {k: self.artifacts[k].to_dict() for k in sorted(self.artifacts)},
        }
        if self.recorded_wall_ms is not None:
            out["recorded_wall_ms"] = self.recorded_wall_ms
        if self.recorded_size_bytes is not None:
            out["recorded_size_bytes"] = self.recorded_size_bytes
        return out


@dataclass(frozen=True)
class ValidatedInfraPlan:
    schema: str
    data_class: str
    case_id: str
    raw_format: str
    comparison_kind: str
    raw_input_dir: str
    resolved_input_dir: Path
    input_dir_label: str
    check_scopes: tuple[str, ...]
    roles: dict[str, InfraRole]
    excluded_paths: tuple[str, ...]
    fingerprint: str
    plan_file_sha256: str

    def to_sanitized_dict(self) -> dict[str, Any]:
        return {
            "schema": self.schema,
            "data_class": self.data_class,
            "case_id": self.case_id,
            "raw_format": self.raw_format,
            "comparison_kind": self.comparison_kind,
            "input_dir_label": self.input_dir_label,
            "check_scopes": list(self.check_scopes),
            "excluded_paths": list(self.excluded_paths),
            "roles": {k: self.roles[k].to_sanitized_dict() for k in sorted(self.roles)},
        }


def _load_strict_json_file(path: Path, label: str) -> tuple[Any, str]:
    try:
        check_no_symlinks_on_path(path, label)
    except ValueError as exc:
        raise InfraPlanError(str(exc)) from exc
    if not path.exists() or not path.is_file():
        raise InfraPlanError(f"{label}が存在しないか通常ファイルではありません")
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise InfraPlanError(f"{label}の読込に失敗しました") from exc
    if b"\x00" in raw:
        raise InfraPlanError(f"{label}にNULバイトが含まれています")
    if raw.startswith(b"\xef\xbb\xbf"):
        raise InfraPlanError(f"{label}はBOMなしUTF-8である必要があります")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise InfraPlanError(f"{label}のUTF-8デコードに失敗しました") from exc
    try:
        data = json.loads(
            text,
            object_pairs_hook=_strict_pairs_hook,
            parse_constant=_reject_nonfinite,
        )
    except ValueError as exc:
        raise InfraPlanError(f"{label}の厳密JSON解析に失敗しました: {exc}") from exc
    return data, hashlib.sha256(raw).hexdigest()


def _req_dict(val: Any, name: str) -> dict[str, Any]:
    if not isinstance(val, dict):
        raise InfraPlanError(f"'{name}' はJSONオブジェクトである必要があります")
    return val


def _req_str(val: Any, name: str) -> str:
    if not isinstance(val, str) or val.strip() == "":
        raise InfraPlanError(f"'{name}' は空でない文字列である必要があります")
    return val


def _req_token(val: Any, name: str) -> str:
    s = _req_str(val, name)
    if not SAFE_TOKEN_RE.match(s):
        raise InfraPlanError(f"'{name}' に使用できない文字が含まれています: {s}")
    return s


def _req_hex40(val: Any, name: str) -> str:
    s = _req_str(val, name)
    if not HEX40_RE.match(s):
        raise InfraPlanError(f"'{name}' は40桁小文字16進SHAである必要があります")
    return s


def _req_hex64(val: Any, name: str) -> str:
    s = _req_str(val, name)
    if not HEX64_RE.match(s):
        raise InfraPlanError(f"'{name}' は64桁小文字16進SHA-256である必要があります")
    return s


def _req_int(val: Any, name: str, *, min_val: int | None = None) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise InfraPlanError(f"'{name}' は真偽値ではない整数である必要があります")
    if min_val is not None and val < min_val:
        raise InfraPlanError(f"'{name}' は {min_val} 以上である必要があります")
    return val


def _req_bool(val: Any, name: str) -> bool:
    if not isinstance(val, bool):
        raise InfraPlanError(f"'{name}' は真偽値(bool)である必要があります")
    return val


def _req_num(val: Any, name: str, *, min_val: float | None = None) -> int | float:
    if isinstance(val, bool) or not isinstance(val, (int, float)):
        raise InfraPlanError(f"'{name}' は真偽値ではない数値である必要があります")
    if not math.isfinite(float(val)):
        raise InfraPlanError(f"'{name}' は有限値である必要があります")
    if min_val is not None and float(val) < min_val:
        raise InfraPlanError(f"'{name}' は {min_val} 以上である必要があります")
    return val


def _validate_rel_path(val: Any, name: str) -> str:
    s = _req_str(val, name)
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in s):
        raise InfraPlanError(f"'{name}' に制御文字が含まれています")
    if "\\" in s:
        raise InfraPlanError(f"'{name}' は '/' 区切りの相対パスである必要があります")
    if s.startswith("/") or re.match(r"^[A-Za-z]:", s):
        raise InfraPlanError(f"'{name}' に絶対パスは指定できません: {s}")
    parts = s.split("/")
    if not parts or any(p in ("", ".", "..") for p in parts):
        raise InfraPlanError(f"'{name}' の相対パスが不正です: {s}")
    return s


def _check_keys(obj: dict[str, Any], required: frozenset[str], optional: frozenset[str], name: str) -> None:
    allowed = required | optional
    unk = sorted(set(obj.keys()) - allowed)
    if unk:
        raise InfraPlanError(f"{name}に未知キーがあります: {', '.join(unk)}")
    miss = sorted(required - set(obj.keys()))
    if miss:
        raise InfraPlanError(f"{name}に必須キーが不足しています: {', '.join(miss)}")


def _parse_artifact_ref(role_name: str, slot: str, raw: Any) -> InfraArtifactRef:
    d = _req_dict(raw, f"roles.{role_name}.artifacts.{slot}")
    if slot == "legacy_audit":
        _check_keys(d, LEGACY_ARTIFACT_REF_KEYS, frozenset(), f"roles.{role_name}.artifacts.{slot}")
        return InfraArtifactRef(
            slot=slot,
            rel_path=_validate_rel_path(d["path"], f"roles.{role_name}.artifacts.{slot}.path"),
            size_bytes=_req_int(d["size_bytes"], f"roles.{role_name}.artifacts.{slot}.size_bytes", min_val=0),
            sha256=_req_hex64(d["sha256"], f"roles.{role_name}.artifacts.{slot}.sha256"),
            target_raw_sha256=_req_hex64(
                d["target_raw_sha256"], f"roles.{role_name}.artifacts.{slot}.target_raw_sha256"
            ),
            auditor_version=_req_str(d["auditor_version"], f"roles.{role_name}.artifacts.{slot}.auditor_version"),
        )
    _check_keys(d, ARTIFACT_REF_KEYS, frozenset(), f"roles.{role_name}.artifacts.{slot}")
    return InfraArtifactRef(
        slot=slot,
        rel_path=_validate_rel_path(d["path"], f"roles.{role_name}.artifacts.{slot}.path"),
        size_bytes=_req_int(d["size_bytes"], f"roles.{role_name}.artifacts.{slot}.size_bytes", min_val=0),
        sha256=_req_hex64(d["sha256"], f"roles.{role_name}.artifacts.{slot}.sha256"),
    )


def _parse_role(role_name: str, raw: Any) -> InfraRole:
    d = _req_dict(raw, f"roles.{role_name}")
    _check_keys(d, ROLE_KEYS, OPTIONAL_ROLE_KEYS, f"roles.{role_name}")

    s_raw = _req_dict(d["settings"], f"roles.{role_name}.settings")
    _check_keys(s_raw, SETTINGS_KEYS, OPTIONAL_SETTINGS_KEYS, f"roles.{role_name}.settings")
    inst_raw = _req_dict(s_raw["instrumentation"], f"roles.{role_name}.settings.instrumentation")
    _check_keys(inst_raw, INSTRUMENTATION_KEYS, frozenset(), f"roles.{role_name}.settings.instrumentation")

    mode = _req_token(s_raw["mode"], f"roles.{role_name}.settings.mode")
    cap_unit_raw = s_raw.get("capacity_unit")
    cap_unit: str | None = None
    if cap_unit_raw is not None:
        cap_unit = _req_str(cap_unit_raw, f"roles.{role_name}.settings.capacity_unit")
        if cap_unit not in ("8ticks", "16ticks", "none"):
            raise InfraPlanError(
                f"roles.{role_name}.settings.capacity_unit が不正です: {cap_unit} (8ticks|16ticks|none)"
            )
    expected_unit = expected_capacity_unit_for_mode(mode)
    if expected_unit is not None and cap_unit is not None and cap_unit != expected_unit:
        raise InfraPlanError(
            f"roles.{role_name}: mode={mode} と capacity_unit={cap_unit} が不整合です（期待={expected_unit}、混在禁止）"
        )

    settings = InfraSettings(
        mode=mode,
        factor=_req_num(s_raw["factor"], f"roles.{role_name}.settings.factor", min_val=0.0),
        preserve=_req_bool(s_raw["preserve"], f"roles.{role_name}.settings.preserve"),
        threshold=_req_int(s_raw["threshold"], f"roles.{role_name}.settings.threshold", min_val=0),
        instrumentation_enabled=_req_bool(inst_raw["enabled"], f"roles.{role_name}.settings.instrumentation.enabled"),
        instrumentation_detail=_req_bool(inst_raw["detail"], f"roles.{role_name}.settings.instrumentation.detail"),
        capacity_unit=cap_unit or expected_unit,
    )

    art_raw = _req_dict(d["artifacts"], f"roles.{role_name}.artifacts")
    unk_slots = sorted(set(art_raw.keys()) - ARTIFACT_SLOT_KEYS)
    if unk_slots:
        raise InfraPlanError(f"roles.{role_name}.artifacts に未知スロットがあります: {', '.join(unk_slots)}")
    if "raw_jsonl" not in art_raw or "run_log" not in art_raw:
        raise InfraPlanError(f"roles.{role_name}.artifacts には raw_jsonl と run_log が必須です")
    artifacts = {slot: _parse_artifact_ref(role_name, slot, val) for slot, val in art_raw.items()}

    pass_day_raw = d["pass_day"]
    pass_day = None if pass_day_raw is None else _req_int(pass_day_raw, f"roles.{role_name}.pass_day", min_val=0)
    final_rng_raw = d["final_rng"]
    final_rng = None if final_rng_raw is None else _req_int(final_rng_raw, f"roles.{role_name}.final_rng")

    tg = d.get("trace_granularity", "full_daily")
    if tg not in ("full_daily", "terminal_only"):
        raise InfraPlanError(f"roles.{role_name}.trace_granularity が不正です: {tg}")

    rec_wall_raw = d.get("recorded_wall_ms")
    rec_wall = None if rec_wall_raw is None else float(_req_num(rec_wall_raw, f"roles.{role_name}.recorded_wall_ms", min_val=0.0))
    rec_size_raw = d.get("recorded_size_bytes")
    rec_size = None if rec_size_raw is None else _req_int(rec_size_raw, f"roles.{role_name}.recorded_size_bytes", min_val=0)

    return InfraRole(
        role=role_name,
        run_id=_req_token(d["run_id"], f"roles.{role_name}.run_id"),
        baseline_code_sha=_req_hex40(d["baseline_code_sha"], f"roles.{role_name}.baseline_code_sha"),
        target_code_sha=_req_hex40(d["target_code_sha"], f"roles.{role_name}.target_code_sha"),
        observer_code_sha=_req_hex40(d["observer_code_sha"], f"roles.{role_name}.observer_code_sha"),
        godot_version=_req_str(d["godot_version"], f"roles.{role_name}.godot_version"),
        godot_binary_sha256=_req_hex64(d["godot_binary_sha256"], f"roles.{role_name}.godot_binary_sha256"),
        seed=_req_int(d["seed"], f"roles.{role_name}.seed"),
        initial_day=_req_int(d["initial_day"], f"roles.{role_name}.initial_day", min_val=0),
        updates=_req_int(d["updates"], f"roles.{role_name}.updates", min_val=1),
        settings=settings,
        master_fingerprint=_req_hex64(d["master_fingerprint"], f"roles.{role_name}.master_fingerprint"),
        geo_fingerprint=_req_hex64(d["geo_fingerprint"], f"roles.{role_name}.geo_fingerprint"),
        exit_code=_req_int(d["exit_code"], f"roles.{role_name}.exit_code"),
        pass_day=pass_day,
        error_count=_req_int(d["error_count"], f"roles.{role_name}.error_count", min_val=0),
        final_digest=_req_str(d["final_digest"], f"roles.{role_name}.final_digest"),
        final_rng=final_rng,
        trace_granularity=tg,
        recorded_wall_ms=rec_wall,
        recorded_size_bytes=rec_size,
        artifacts=artifacts,
    )


def load_and_validate_infra_plan(plan_path: Path) -> ValidatedInfraPlan:
    raw_obj, plan_sha = _load_strict_json_file(plan_path, "計画ファイル(--plan)")
    d = _req_dict(raw_obj, "plan")
    _check_keys(d, TOP_KEYS, frozenset(), "plan")

    schema = _req_str(d["schema"], "schema")
    if schema != INFRA_AUDIT_PLAN_SCHEMA:
        raise InfraPlanError(f"未対応のschemaです: {schema}（期待={INFRA_AUDIT_PLAN_SCHEMA}）")

    data_class = _req_str(d["data_class"], "data_class")
    if data_class not in ALLOWED_DATA_CLASSES:
        raise InfraPlanError(f"data_class が不正です: {data_class} (fixture|real)")

    case_id = _req_token(d["case_id"], "case_id")

    raw_format = _req_str(d["raw_format"], "raw_format")
    if raw_format not in ALLOWED_RAW_FORMATS:
        raise InfraPlanError(f"未知の原本形式です: {raw_format}")

    comparison_kind = _req_str(d["comparison_kind"], "comparison_kind")
    if comparison_kind not in COMPARISON_KIND_RULES:
        raise InfraPlanError(f"未登録の comparison_kind です: {comparison_kind}")
    rule = COMPARISON_KIND_RULES[comparison_kind]

    raw_input_dir = _req_str(d["input_dir"], "input_dir")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in raw_input_dir):
        raise InfraPlanError("input_dir に制御文字が含まれています")
    in_path = Path(raw_input_dir)
    if not in_path.is_absolute():
        in_path = plan_path.resolve().parent / in_path
    try:
        check_no_symlinks_on_path(in_path, "入力ディレクトリ(input_dir)")
    except ValueError as exc:
        raise InfraPlanError(str(exc)) from exc
    resolved_in = in_path.resolve()

    scopes_raw = d["check_scopes"]
    if not isinstance(scopes_raw, list) or not scopes_raw:
        raise InfraPlanError("check_scopes は1件以上の配列である必要があります")
    scopes: list[str] = []
    for item in scopes_raw:
        s = _req_str(item, "check_scopes[]")
        if s not in ALLOWED_CHECK_SCOPES:
            raise InfraPlanError(f"未知の check_scopes 値です: {s}")
        if s in scopes:
            raise InfraPlanError(f"check_scopes に重複があります: {s}")
        scopes.append(s)

    roles_raw = _req_dict(d["roles"], "roles")
    unk_roles = sorted(set(roles_raw.keys()) - set(ALLOWED_ROLES))
    if unk_roles:
        raise InfraPlanError(f"roles に未知役割があります: {', '.join(unk_roles)}")
    if "baseline" not in roles_raw:
        raise InfraPlanError("roles.baseline は必須です")
    roles = {name: _parse_role(name, val) for name, val in roles_raw.items()}

    if rule["requires_candidate"] and "c01" in scopes and "candidate" not in roles:
        raise InfraPlanError(f"comparison_kind={comparison_kind} で c01 を要求する場合は roles.candidate が必須です")

    excluded_paths = tuple(str(x) for x in rule["excluded_paths"])  # type: ignore[union-attr]
    fp_payload = {
        "schema": schema,
        "data_class": data_class,
        "case_id": case_id,
        "raw_format": raw_format,
        "comparison_kind": comparison_kind,
        "check_scopes": scopes,
        "roles": {k: roles[k].to_sanitized_dict() for k in sorted(roles)},
    }
    fp = hashlib.sha256(
        json.dumps(fp_payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    ).hexdigest()

    return ValidatedInfraPlan(
        schema=schema,
        data_class=data_class,
        case_id=case_id,
        raw_format=raw_format,
        comparison_kind=comparison_kind,
        raw_input_dir=raw_input_dir,
        resolved_input_dir=resolved_in,
        input_dir_label=f"<input>/{resolved_in.name or 'in'}",
        check_scopes=tuple(scopes),
        roles=roles,
        excluded_paths=excluded_paths,
        fingerprint=fp,
        plan_file_sha256=plan_sha,
    )
