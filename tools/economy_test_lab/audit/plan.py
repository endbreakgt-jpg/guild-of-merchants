"""Strict validator for ET-3a Audit Plan (schema = 'et3-audit-v1')."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from ..plan import PlanError
from .constants import (
    ALLOWED_ARTIFACT_SLOTS,
    ALLOWED_CHECK_SCOPES,
    ALLOWED_DATA_CLASSES,
    ALLOWED_ROLES,
    AUDIT_ARTIFACT_REF_KEYS,
    AUDIT_INSTRUMENTATION_KEYS,
    AUDIT_PLAN_SCHEMA,
    AUDIT_ROLE_KEYS,
    AUDIT_TOP_KEYS,
    COMPARISON_KIND_RULES,
    REGISTERED_OBSERVATION_VERSION,
)

HEX40_RE = re.compile(r"^[0-9a-f]{40}$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
SAFE_TOKEN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


@dataclass(frozen=True)
class ArtifactRef:
    slot: str
    rel_path: str
    sha256: str

    def to_dict(self) -> dict[str, str]:
        return {"path": self.rel_path, "sha256": self.sha256}


@dataclass(frozen=True)
class InstrumentationConfig:
    enabled: bool
    detail: bool

    def to_dict(self) -> dict[str, bool]:
        return {"enabled": self.enabled, "detail": self.detail}


@dataclass(frozen=True)
class ValidatedAuditRole:
    role: str
    source_sha: str
    seed: int
    initial_day: int
    updates: int
    mode: str
    instrumentation: InstrumentationConfig
    artifacts: dict[str, ArtifactRef]

    def to_dict(self) -> dict[str, Any]:
        return {
            "source_sha": self.source_sha,
            "seed": self.seed,
            "initial_day": self.initial_day,
            "updates": self.updates,
            "mode": self.mode,
            "instrumentation": self.instrumentation.to_dict(),
            "artifacts": {k: self.artifacts[k].to_dict() for k in sorted(self.artifacts)},
        }


@dataclass(frozen=True)
class ValidatedAuditPlan:
    schema: str
    data_class: str
    case_id: str
    comparison_kind: str
    observation_version: str
    raw_input_dir: str
    resolved_input_dir: Path
    input_dir_label: str
    check_scopes: tuple[str, ...]
    roles: dict[str, ValidatedAuditRole]
    excluded_paths: tuple[str, ...]
    fingerprint: str
    plan_file_sha256: str

    def to_sanitized_dict(self) -> dict[str, Any]:
        return {
            "schema": self.schema,
            "data_class": self.data_class,
            "case_id": self.case_id,
            "comparison_kind": self.comparison_kind,
            "observation_version": self.observation_version,
            "input_dir_label": self.input_dir_label,
            "check_scopes": list(self.check_scopes),
            "excluded_paths": list(self.excluded_paths),
            "roles": {k: self.roles[k].to_dict() for k in sorted(self.roles)},
            "plan_fingerprint": self.fingerprint,
            "plan_file_sha256": self.plan_file_sha256,
        }


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for k, v in pairs:
        if k in obj:
            raise PlanError(f"JSON内に重複キーが存在します: {k}")
        obj[k] = v
    return obj


def _reject_nonfinite(token: str) -> Any:
    raise PlanError(f"JSON内に非有限数値が存在します: {token}")


def load_strict_audit_json(path: Path) -> tuple[Any, str]:
    """Read UTF-8 JSON strictly, rejecting symlinks, BOM/decode errors, duplicate keys, and NaN/Inf."""
    _check_no_symlink_components(path, "計画ファイル")
    if not path.exists():
        raise PlanError("指定された計画ファイルが存在しません")
    if not path.is_file():
        raise PlanError("指定された計画パスが通常ファイルではありません")
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise PlanError("計画ファイルの読込に失敗しました") from exc
    if raw.startswith(b"\xef\xbb\xbf"):
        raise PlanError("計画JSONはBOMなしUTF-8である必要があります")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise PlanError("計画JSONのUTF-8デコードに失敗しました") from exc
    try:
        parsed = json.loads(
            text,
            object_pairs_hook=_strict_object_pairs_hook,
            parse_constant=_reject_nonfinite,
        )
    except PlanError:
        raise
    except (json.JSONDecodeError, ValueError) as exc:
        raise PlanError(f"計画JSONの構文が不正です: {exc.args[0]}") from exc
    return parsed, hashlib.sha256(raw).hexdigest()


def _check_no_symlink_components(target: Path, label: str) -> None:
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in str(target)):
        raise PlanError(f"{label}のパスに制御文字が含まれています")
    if target.is_absolute():
        cur = Path(target.anchor)
        parts = target.parts[1:]
    else:
        cur = Path.cwd()
        parts = target.parts
    for part in parts:
        cur = cur / part
        if cur.is_symlink():
            raise PlanError(f"{label}の経路にシンボリックリンクが含まれています")


def _strict_str(obj: dict[str, Any], key: str, ctx: str) -> str:
    val = obj.get(key)
    if not isinstance(val, str) or val.strip() == "":
        raise PlanError(f"{ctx}.{key} は空でない文字列である必要があります")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in val):
        raise PlanError(f"{ctx}.{key} に制御文字を含めることはできません")
    return val


def _strict_int(obj: dict[str, Any], key: str, ctx: str) -> int:
    val = obj.get(key)
    if isinstance(val, bool) or not isinstance(val, int):
        raise PlanError(f"{ctx}.{key} は真偽値ではない整数である必要があります")
    return val


def _strict_bool(obj: dict[str, Any], key: str, ctx: str) -> bool:
    val = obj.get(key)
    if not isinstance(val, bool):
        raise PlanError(f"{ctx}.{key} は真偽値(bool)である必要があります")
    return val


def _validate_strict_relative_artifact_path(rel_str: str, ctx: str) -> str:
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in rel_str):
        raise PlanError(f"{ctx} に制御文字が含まれています")
    if "\\" in rel_str:
        raise PlanError(f"{ctx} にバックスラッシュは使用できません（相対POSIXパスを指定）")
    if rel_str.startswith("/") or (len(rel_str) >= 2 and rel_str[1] == ":"):
        raise PlanError(f"{ctx} に絶対パスまたはドライブ指定は使用できません（参照逸脱拒否）")
    parts = rel_str.split("/")
    if not parts or any(p in ("", ".", "..") for p in parts):
        raise PlanError(f"{ctx} に不正な相対パス要素（空・'.'・'..'）が含まれています（参照逸脱拒否）")
    return "/".join(parts)


def _resolve_input_dir(raw_input_dir: str, plan_parent: Path) -> Path:
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in raw_input_dir):
        raise PlanError("input_dir に制御文字が含まれています")
    p = Path(raw_input_dir)
    if ".." in p.parts or "\\" in raw_input_dir and ".." in raw_input_dir.split("\\"):
        raise PlanError("input_dir に親ディレクトリ参照('..')は使用できません（参照逸脱拒否）")
    if p.is_absolute():
        _check_no_symlink_components(p, "input_dir")
        return p
    _check_no_symlink_components(plan_parent, "計画親ディレクトリ")
    candidate = plan_parent / p
    _check_no_symlink_components(candidate, "input_dir")
    try:
        candidate.resolve().relative_to(plan_parent.resolve())
    except ValueError as exc:
        raise PlanError("相対 input_dir が計画ディレクトリ外へ逸脱しています") from exc
    return candidate


def _validate_role(role_name: str, raw_role: Any) -> ValidatedAuditRole:
    ctx = f"roles.{role_name}"
    if not isinstance(raw_role, dict):
        raise PlanError(f"{ctx} はオブジェクトである必要があります")
    unk = sorted(set(raw_role.keys()) - AUDIT_ROLE_KEYS)
    if unk:
        raise PlanError(f"{ctx} に未知キーがあります: {', '.join(unk)}")
    miss = sorted(AUDIT_ROLE_KEYS - set(raw_role.keys()))
    if miss:
        raise PlanError(f"{ctx} に必須キーが不足しています: {', '.join(miss)}")

    source_sha = _strict_str(raw_role, "source_sha", ctx)
    if not HEX40_RE.match(source_sha):
        raise PlanError(f"{ctx}.source_sha は40桁小文字16進SHAである必要があります")

    seed = _strict_int(raw_role, "seed", ctx)
    if seed <= 0:
        raise PlanError(f"{ctx}.seed は正整数である必要があります")

    initial_day = _strict_int(raw_role, "initial_day", ctx)
    if initial_day < 0:
        raise PlanError(f"{ctx}.initial_day は0以上の整数である必要があります")

    updates = _strict_int(raw_role, "updates", ctx)
    if updates <= 0 or updates > 5000:
        raise PlanError(f"{ctx}.updates は1〜5000の正整数である必要があります")

    mode = _strict_str(raw_role, "mode", ctx)
    if not SAFE_TOKEN_RE.match(mode):
        raise PlanError(f"{ctx}.mode の識別子形式が不正です")

    raw_inst = raw_role.get("instrumentation")
    if not isinstance(raw_inst, dict):
        raise PlanError(f"{ctx}.instrumentation はオブジェクトである必要があります")
    inst_unk = sorted(set(raw_inst.keys()) - AUDIT_INSTRUMENTATION_KEYS)
    if inst_unk:
        raise PlanError(f"{ctx}.instrumentation に未知キーがあります: {', '.join(inst_unk)}")
    inst_miss = sorted(AUDIT_INSTRUMENTATION_KEYS - set(raw_inst.keys()))
    if inst_miss:
        raise PlanError(f"{ctx}.instrumentation に必須キーが不足しています: {', '.join(inst_miss)}")
    inst = InstrumentationConfig(
        enabled=_strict_bool(raw_inst, "enabled", f"{ctx}.instrumentation"),
        detail=_strict_bool(raw_inst, "detail", f"{ctx}.instrumentation"),
    )

    raw_arts = raw_role.get("artifacts")
    if not isinstance(raw_arts, dict) or len(raw_arts) == 0:
        raise PlanError(f"{ctx}.artifacts は空でないオブジェクトである必要があります")
    art_unk = sorted(set(raw_arts.keys()) - ALLOWED_ARTIFACT_SLOTS)
    if art_unk:
        raise PlanError(f"{ctx}.artifacts に未知スロットがあります: {', '.join(art_unk)}")

    artifacts: dict[str, ArtifactRef] = {}
    for slot, ref_obj in sorted(raw_arts.items()):
        actx = f"{ctx}.artifacts.{slot}"
        if not isinstance(ref_obj, dict):
            raise PlanError(f"{actx} はオブジェクトである必要があります")
        r_unk = sorted(set(ref_obj.keys()) - AUDIT_ARTIFACT_REF_KEYS)
        if r_unk:
            raise PlanError(f"{actx} に未知キーがあります: {', '.join(r_unk)}")
        r_miss = sorted(AUDIT_ARTIFACT_REF_KEYS - set(ref_obj.keys()))
        if r_miss:
            raise PlanError(f"{actx} に必須キーが不足しています: {', '.join(r_miss)}")
        rel_path = _validate_strict_relative_artifact_path(_strict_str(ref_obj, "path", actx), f"{actx}.path")
        sha256 = _strict_str(ref_obj, "sha256", actx)
        if not HEX64_RE.match(sha256):
            raise PlanError(f"{actx}.sha256 は64桁小文字16進SHA-256である必要があります")
        artifacts[slot] = ArtifactRef(slot=slot, rel_path=rel_path, sha256=sha256)

    return ValidatedAuditRole(
        role=role_name,
        source_sha=source_sha,
        seed=seed,
        initial_day=initial_day,
        updates=updates,
        mode=mode,
        instrumentation=inst,
        artifacts=artifacts,
    )


def validate_audit_plan_data(
    data: Any,
    *,
    plan_parent: Path,
    plan_file_sha256: str = "",
) -> ValidatedAuditPlan:
    if not isinstance(data, dict):
        raise PlanError("ET-3a監査計画JSONのルートはオブジェクトである必要があります")
    if data.get("schema") != AUDIT_PLAN_SCHEMA:
        raise PlanError(f"未対応の監査計画schemaです: {data.get('schema')!r} (期待: {AUDIT_PLAN_SCHEMA})")

    unk = sorted(set(data.keys()) - AUDIT_TOP_KEYS)
    if unk:
        raise PlanError(f"監査計画JSONに未知キーがあります: {', '.join(unk)}")
    miss = sorted(AUDIT_TOP_KEYS - set(data.keys()))
    if miss:
        raise PlanError(f"監査計画JSONに必須キーが不足しています: {', '.join(miss)}")

    data_class = _strict_str(data, "data_class", "plan")
    if data_class not in ALLOWED_DATA_CLASSES:
        raise PlanError(
            f"ET-3aでは登録済み模擬形式(data_class='fixture')のみ対応です（指定: {data_class!r}。実データ接続はET-3b対象）"
        )

    case_id = _strict_str(data, "case_id", "plan")
    if not SAFE_TOKEN_RE.match(case_id):
        raise PlanError("plan.case_id の識別子形式が不正です")

    comparison_kind = _strict_str(data, "comparison_kind", "plan")
    if comparison_kind not in COMPARISON_KIND_RULES:
        raise PlanError(f"未対応の comparison_kind です: {comparison_kind!r}")
    rule = COMPARISON_KIND_RULES[comparison_kind]

    obs_ver = _strict_str(data, "observation_version", "plan")
    if obs_ver != REGISTERED_OBSERVATION_VERSION:
        raise PlanError(
            f"未登録の observation_version です: {obs_ver!r} (ET-3a登録版: {REGISTERED_OBSERVATION_VERSION})"
        )

    raw_input_dir = _strict_str(data, "input_dir", "plan")
    resolved_input_dir = _resolve_input_dir(raw_input_dir, plan_parent)
    input_dir_label = f"<input_root>/{resolved_input_dir.name or 'root'}"

    raw_scopes = data.get("check_scopes")
    if not isinstance(raw_scopes, list) or len(raw_scopes) == 0:
        raise PlanError("plan.check_scopes は空でない配列である必要があります（検査0件禁止）")
    scopes: list[str] = []
    for idx, sc in enumerate(raw_scopes):
        if not isinstance(sc, str) or sc not in ALLOWED_CHECK_SCOPES:
            raise PlanError(f"plan.check_scopes[{idx}] が不正です: {sc!r}")
        if sc in scopes:
            raise PlanError(f"plan.check_scopes に重複があります: {sc}")
        scopes.append(sc)

    if "c01" in scopes and comparison_kind == "c02_only":
        raise PlanError("comparison_kind='c02_only' では c01 比較を実行できません")

    raw_roles = data.get("roles")
    if not isinstance(raw_roles, dict) or len(raw_roles) == 0:
        raise PlanError("plan.roles は空でないオブジェクトである必要があります")
    r_unk = sorted(set(raw_roles.keys()) - set(ALLOWED_ROLES))
    if r_unk:
        raise PlanError(f"plan.roles に未知の役割があります: {', '.join(r_unk)}")
    if "baseline" not in raw_roles:
        raise PlanError("plan.roles に必須の 'baseline' がありません")
    if bool(rule["requires_candidate"]) and "candidate" not in raw_roles:
        raise PlanError(f"comparison_kind={comparison_kind!r} では 'candidate' 役割が必須です")

    roles: dict[str, ValidatedAuditRole] = {}
    for rname in sorted(raw_roles.keys()):
        roles[rname] = _validate_role(rname, raw_roles[rname])

    base_role = roles["baseline"]
    req_init = rule["required_initial_day"]
    req_upd = rule["required_updates"]
    if isinstance(req_init, int) and base_role.initial_day != req_init:
        raise PlanError(f"{comparison_kind} の initial_day は {req_init} 固定です（指定: {base_role.initial_day}）")
    if isinstance(req_upd, int) and base_role.updates != req_upd:
        raise PlanError(f"{comparison_kind} の updates は {req_upd} 固定です（指定: {base_role.updates}）")

    if "candidate" in roles and comparison_kind != "c02_only":
        cand_role = roles["candidate"]
        if base_role.seed != cand_role.seed:
            raise PlanError(f"比較不能: baseline.seed({base_role.seed}) と candidate.seed({cand_role.seed}) が一致しません")
        if base_role.initial_day != cand_role.initial_day or base_role.updates != cand_role.updates:
            raise PlanError("比較不能: baseline と candidate の期間(initial_day/updates)が一致しません")
        if bool(rule["same_source_sha"]) and base_role.source_sha != cand_role.source_sha:
            raise PlanError(f"比較不能: {comparison_kind} では baseline と candidate の source_sha が同一である必要があります")
        if not bool(rule["allow_mode_diff"]):
            if base_role.mode != cand_role.mode:
                raise PlanError(f"比較不能: {comparison_kind} では mode 差異は許可されていません")
        else:
            allowed_pairs = rule["allowed_mode_pairs"]
            if isinstance(allowed_pairs, frozenset) and allowed_pairs and (base_role.mode, cand_role.mode) not in allowed_pairs:
                raise PlanError(
                    f"比較不能: {comparison_kind} で未許可の mode 組です: {(base_role.mode, cand_role.mode)!r}"
                )

        if not bool(rule["allow_instrumentation_enabled_diff"]):
            if base_role.instrumentation.enabled != cand_role.instrumentation.enabled:
                raise PlanError(f"比較不能: {comparison_kind} では instrumentation.enabled 差異は許可されていません")
        else:
            if comparison_kind == "instrumentation_on_off_8d":
                if not (base_role.instrumentation.enabled is True and cand_role.instrumentation.enabled is False):
                    raise PlanError("instrumentation_on_off_8d では baseline.enabled=true, candidate.enabled=false が必須です")

        if not bool(rule["allow_instrumentation_detail_diff"]):
            if base_role.instrumentation.detail != cand_role.instrumentation.detail:
                raise PlanError(f"比較不能: {comparison_kind} では instrumentation.detail 差異は許可されていません")
        else:
            if comparison_kind == "detail_off_8d":
                if not (base_role.instrumentation.detail is True and cand_role.instrumentation.detail is False):
                    raise PlanError("detail_off_8d では baseline.detail=true, candidate.detail=false が必須です")

    excluded_paths = tuple(rule["excluded_paths"])  # type: ignore[arg-type]
    canonical = {
        "schema": AUDIT_PLAN_SCHEMA,
        "data_class": data_class,
        "case_id": case_id,
        "comparison_kind": comparison_kind,
        "observation_version": obs_ver,
        "check_scopes": scopes,
        "excluded_paths": list(excluded_paths),
        "roles": {k: roles[k].to_dict() for k in sorted(roles)},
    }
    fp = hashlib.sha256(
        json.dumps(canonical, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    ).hexdigest()

    return ValidatedAuditPlan(
        schema=AUDIT_PLAN_SCHEMA,
        data_class=data_class,
        case_id=case_id,
        comparison_kind=comparison_kind,
        observation_version=obs_ver,
        raw_input_dir=raw_input_dir,
        resolved_input_dir=resolved_input_dir,
        input_dir_label=input_dir_label,
        check_scopes=tuple(scopes),
        roles=roles,
        excluded_paths=excluded_paths,
        fingerprint=fp,
        plan_file_sha256=plan_file_sha256,
    )


def load_and_validate_audit_plan(plan_path: Path) -> ValidatedAuditPlan:
    raw, file_sha = load_strict_audit_json(plan_path)
    return validate_audit_plan_data(raw, plan_parent=plan_path.parent, plan_file_sha256=file_sha)
