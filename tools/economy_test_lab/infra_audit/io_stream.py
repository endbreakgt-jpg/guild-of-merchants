"""Streaming UTF-8 JSONL, log, and legacy-audit readers with hash/size verification for ET-3b."""

from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any, Iterator

from ..audit.io_strict import (
    _is_subpath,
    _reject_nonfinite,
    _strict_pairs_hook,
    check_no_symlinks_on_path,
)
from .plan import InfraArtifactRef

CHUNK_SIZE = 65536
PASS_RE = re.compile(r"autonomy PASS (\d+)")


class InfraFormatError(ValueError):
    """Input/output format, symlink, traversal, overwrite, or IO error (exit 2)."""


class InfraEvidenceError(RuntimeError):
    """Missing raw artifact, size/hash mismatch, or provenance mismatch (exit 3)."""

    def __init__(self, message: str, *, reason_code: str, role: str, slot: str, rel_path: str) -> None:
        super().__init__(message)
        self.reason_code = reason_code
        self.role = role
        self.slot = slot
        self.rel_path = rel_path


def validate_infra_output_dir(
    out_dir: Path,
    input_dir: Path,
    plan_path: Path,
    repo_root: Path,
) -> None:
    """Reject unsafe output dirs BEFORE creating directories or acquiring locks."""
    try:
        check_no_symlinks_on_path(out_dir, "出力先(--out)")
        check_no_symlinks_on_path(input_dir, "入力ディレクトリ(input_dir)")
        check_no_symlinks_on_path(plan_path, "計画ファイル(--plan)")
    except ValueError as exc:
        raise InfraFormatError(str(exc)) from exc

    if out_dir.exists():
        if not out_dir.is_dir():
            raise InfraFormatError("出力先(--out)がディレクトリではありません")
        try:
            has_entries = any(out_dir.iterdir())
        except OSError as exc:
            raise InfraFormatError("出力先(--out)の検査に失敗しました") from exc
        if has_entries:
            raise InfraFormatError("出力先(--out)に既存ファイルが存在します（上書き禁止）")

    res_out = out_dir.resolve()
    res_repo = repo_root.resolve()
    if res_out == res_repo:
        raise InfraFormatError("リポジトリ直下への出力は禁止されています")
    if _is_subpath(res_out, res_repo):
        raise InfraFormatError("リポジトリ配下への出力は禁止されています")
    if _is_subpath(res_repo, res_out):
        raise InfraFormatError("出力先配下にリポジトリが含まれるため拒否しました")

    res_in = input_dir.resolve()
    if res_out == res_in or _is_subpath(res_out, res_in) or _is_subpath(res_in, res_out):
        raise InfraFormatError("入力ディレクトリと出力ディレクトリが同一または親子関係です")

    res_plan = plan_path.resolve()
    if res_out == res_plan or _is_subpath(res_plan, res_out):
        raise InfraFormatError("出力先が計画ファイルと同一または親ディレクトリです")


def resolve_and_verify_artifact(
    *,
    role: str,
    input_dir: Path,
    ref: InfraArtifactRef,
) -> tuple[Path, int, str]:
    """Verify containment, no symlinks, existence, byte size, and streaming SHA-256."""
    try:
        check_no_symlinks_on_path(input_dir, "入力ディレクトリ")
    except ValueError as exc:
        raise InfraFormatError(str(exc)) from exc

    if not input_dir.exists():
        raise InfraEvidenceError(
            f"入力ディレクトリが存在しません（role={role}, slot={ref.slot}）",
            reason_code="missing_input_dir",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    if not input_dir.is_dir():
        raise InfraFormatError("入力パス(input_dir)がディレクトリではありません")

    parts = ref.rel_path.split("/")
    if not parts or any(p in ("", ".", "..") for p in parts):
        raise InfraFormatError(f"原本相対パスが不正です: {ref.rel_path}")

    cur = input_dir
    for part in parts:
        cur = cur / part
        if cur.is_symlink():
            raise InfraFormatError(f"原本経路にシンボリックリンクが含まれています: {ref.rel_path}")

    if not _is_subpath(cur.resolve(), input_dir.resolve()):
        raise InfraFormatError(f"原本参照が input_dir 外へ逸脱しています: {ref.rel_path}")

    if not cur.exists():
        raise InfraEvidenceError(
            f"原本ファイルが存在しません: {ref.rel_path} (role={role}, slot={ref.slot})",
            reason_code="missing_raw_file",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    if not cur.is_file():
        raise InfraFormatError(f"原本参照が通常ファイルではありません: {ref.rel_path}")

    h = hashlib.sha256()
    total = 0
    try:
        with cur.open("rb") as f:
            while True:
                chunk = f.read(CHUNK_SIZE)
                if not chunk:
                    break
                h.update(chunk)
                total += len(chunk)
    except OSError as exc:
        raise InfraFormatError(f"原本ファイルの読込に失敗しました: {ref.rel_path}") from exc

    actual_sha = h.hexdigest()
    if total != ref.size_bytes:
        raise InfraEvidenceError(
            f"原本サイズが計画宣言値と一致しません: {ref.rel_path} (expected={ref.size_bytes}, actual={total})",
            reason_code="size_mismatch",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    if actual_sha != ref.sha256:
        raise InfraEvidenceError(
            f"原本SHA-256が計画宣言値と一致しません: {ref.rel_path} (role={role}, slot={ref.slot})",
            reason_code="sha256_mismatch",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    return cur, total, actual_sha


def iter_jsonl_records(path: Path, rel_label: str) -> Iterator[tuple[int, dict[str, Any]]]:
    """Stream strict UTF-8 JSONL lines without loading the entire file into memory."""
    try:
        with path.open("rb") as f:
            for line_no, raw_line in enumerate(f, start=1):
                if b"\x00" in raw_line:
                    raise InfraFormatError(f"{rel_label}:{line_no}: NULバイトが含まれています")
                if line_no == 1 and raw_line.startswith(b"\xef\xbb\xbf"):
                    raise InfraFormatError(f"{rel_label}: BOMなしUTF-8である必要があります")
                try:
                    line = raw_line.decode("utf-8")
                except UnicodeDecodeError as exc:
                    raise InfraFormatError(f"{rel_label}:{line_no}: UTF-8デコードに失敗しました") from exc
                stripped = line.strip()
                if stripped == "":
                    raise InfraFormatError(f"{rel_label}:{line_no}: 空行は許可されません")
                try:
                    obj = json.loads(
                        stripped,
                        object_pairs_hook=_strict_pairs_hook,
                        parse_constant=_reject_nonfinite,
                    )
                except ValueError as exc:
                    raise InfraFormatError(f"{rel_label}:{line_no}: 厳密JSON解析失敗: {exc}") from exc
                if not isinstance(obj, dict):
                    raise InfraFormatError(f"{rel_label}:{line_no}: JSONL各行はオブジェクトである必要があります")
                yield line_no, obj
    except OSError as exc:
        raise InfraFormatError(f"{rel_label}: ファイル読込に失敗しました") from exc


def parse_run_log(path: Path, rel_label: str) -> dict[str, Any]:
    """Stream run log to extract PASS days, ERROR count, and Godot version line (never dumps raw log)."""
    pass_days: list[int] = []
    error_lines: list[int] = []
    godot_versions_found: list[str] = []
    try:
        with path.open("rb") as f:
            for line_no, raw_line in enumerate(f, start=1):
                if b"\x00" in raw_line:
                    raise InfraFormatError(f"{rel_label}:{line_no}: ログにNULバイトが含まれています")
                try:
                    text = raw_line.decode("utf-8")
                except UnicodeDecodeError:
                    text = raw_line.decode("utf-8", errors="replace")
                m = PASS_RE.search(text)
                if m:
                    pass_days.append(int(m.group(1)))
                if "ERROR" in text:
                    error_lines.append(line_no)
                if "Godot Engine v" in text or "4.3.stable" in text:
                    godot_versions_found.append(text.strip()[:120])
    except OSError as exc:
        raise InfraFormatError(f"{rel_label}: ログ読込に失敗しました") from exc

    return {
        "pass_days": pass_days,
        "error_count": len(error_lines),
        "first_error_line": error_lines[0] if error_lines else None,
        "godot_version_seen": godot_versions_found[0] if godot_versions_found else None,
    }


def load_strict_legacy_audit(path: Path, rel_label: str) -> dict[str, Any]:
    """Read legacy audit summary JSON strictly."""
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise InfraFormatError(f"{rel_label}: 旧監査JSON読込に失敗しました") from exc
    if b"\x00" in raw or raw.startswith(b"\xef\xbb\xbf"):
        raise InfraFormatError(f"{rel_label}: BOMなしUTF-8(NULなし)である必要があります")
    try:
        obj = json.loads(
            raw.decode("utf-8"),
            object_pairs_hook=_strict_pairs_hook,
            parse_constant=_reject_nonfinite,
        )
    except (UnicodeDecodeError, ValueError) as exc:
        raise InfraFormatError(f"{rel_label}: 旧監査JSON解析に失敗しました: {exc}") from exc
    if not isinstance(obj, dict):
        raise InfraFormatError(f"{rel_label}: 旧監査JSONはオブジェクトである必要があります")
    for req in ("auditor_version", "target_raw_sha256", "verdict"):
        if req not in obj:
            raise InfraFormatError(f"{rel_label}: 旧監査JSONに必須キー '{req}' がありません")
    return obj
