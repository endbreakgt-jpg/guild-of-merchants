"""Strict UTF-8 JSONL/CSV loaders, output isolation checks, and hash verification for ET-3a."""

from __future__ import annotations

import csv
import hashlib
import io
import json
import math
import re
from pathlib import Path
from typing import Any

from .constants import (
    ALLOWED_ASSET_KINDS,
    ALLOWED_RESERVATION_ACTIONS,
    ALLOWED_RESERVATION_KINDS,
    ALLOWED_SETTLEMENT_ACTIONS,
    ALLOWED_TRACE_GRANULARITIES,
    ALLOWED_TX_EVENT_TYPES,
    AUDIT_INSTRUMENTATION_KEYS,
    BALANCES_CSV_COLS,
    REGISTERED_OBSERVATION_VERSION,
    RESERVATIONS_CSV_COLS,
    SETTLEMENTS_CSV_COLS,
    TRACE_DAILY_KEYS,
    TRACE_FOOTER_KEYS,
    TRACE_HEADER_KEYS,
    TRANSACTIONS_CSV_COLS,
)
from .models import (
    BalanceRecord,
    DailyStateRecord,
    DailyTrace,
    ReservationRecord,
    SettlementRecord,
    SourceLoc,
    TraceFooter,
    TraceHeader,
    TransactionRecord,
)
from .plan import ArtifactRef

INT_STR_RE = re.compile(r"^[+-]?[0-9]+$")


class AuditFormatError(ValueError):
    """Input/output format, schema, unknown column, path traversal, symlink, or overwrite error (exit 2)."""


class AuditEvidenceMissingError(RuntimeError):
    """Missing raw file or SHA-256 mismatch against plan declaration (exit 3)."""

    def __init__(self, message: str, *, reason_code: str, role: str, slot: str, rel_path: str) -> None:
        super().__init__(message)
        self.reason_code = reason_code
        self.role = role
        self.slot = slot
        self.rel_path = rel_path


def check_no_symlinks_on_path(target: Path, label: str) -> None:
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in str(target)):
        raise AuditFormatError(f"{label}のパスに制御文字が含まれています")
    if target.is_absolute():
        cur = Path(target.anchor)
        parts = target.parts[1:]
    else:
        cur = Path.cwd()
        parts = target.parts
    for part in parts:
        cur = cur / part
        if cur.is_symlink():
            raise AuditFormatError(f"{label}の経路にシンボリックリンクが含まれています")


def _is_subpath(child: Path, parent: Path) -> bool:
    try:
        child.relative_to(parent)
        return True
    except ValueError:
        return False


def validate_audit_output_dir(
    out_dir: Path,
    input_dir: Path,
    plan_path: Path,
    repo_root: Path,
) -> None:
    """Validate --out BEFORE mkdir or lock acquisition so rejected calls leave zero filesystem trace."""
    check_no_symlinks_on_path(out_dir, "出力先(--out)")
    check_no_symlinks_on_path(input_dir, "入力ディレクトリ(input_dir)")
    check_no_symlinks_on_path(plan_path, "計画ファイル(--plan)")

    if out_dir.exists():
        if not out_dir.is_dir():
            raise AuditFormatError("出力先(--out)がディレクトリではありません")
        try:
            has_entries = any(out_dir.iterdir())
        except OSError as exc:
            raise AuditFormatError("出力先(--out)の検査に失敗しました") from exc
        if has_entries:
            raise AuditFormatError("出力先(--out)に既存ファイルが存在します（既存結果の上書き禁止）")

    res_out = out_dir.resolve()
    res_repo = repo_root.resolve()
    if res_out == res_repo:
        raise AuditFormatError("リポジトリ直下への出力は禁止されています")
    if _is_subpath(res_out, res_repo):
        raise AuditFormatError("リポジトリ配下への出力は禁止されています（専用のリポジトリ外領域を指定）")
    if _is_subpath(res_repo, res_out):
        raise AuditFormatError("出力先配下にリポジトリが含まれるため拒否しました")

    res_in = input_dir.resolve()
    if res_out == res_in:
        raise AuditFormatError("入力ディレクトリと出力ディレクトリが同一です（同一・親子禁止）")
    if _is_subpath(res_out, res_in):
        raise AuditFormatError("入力ディレクトリ配下への出力は禁止されています（同一・親子禁止）")
    if _is_subpath(res_in, res_out):
        raise AuditFormatError("出力ディレクトリ配下に入力ディレクトリが含まれるため拒否しました（同一・親子禁止）")

    res_plan = plan_path.resolve()
    if res_out == res_plan:
        raise AuditFormatError("計画ファイルと出力先が同一です")
    if _is_subpath(res_plan, res_out):
        raise AuditFormatError("出力先配下に計画ファイルが含まれるため拒否しました")


def verify_and_read_raw_artifact(
    *,
    role: str,
    input_dir: Path,
    ref: ArtifactRef,
) -> tuple[bytes, str]:
    """Read raw file read-only after checking no symlinks, containment, existence, and SHA-256."""
    check_no_symlinks_on_path(input_dir, "入力ディレクトリ")
    if not input_dir.exists():
        raise AuditEvidenceMissingError(
            f"入力ディレクトリが存在しません（役割={role}, スロット={ref.slot}）",
            reason_code="missing_input_dir",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    if not input_dir.is_dir():
        raise AuditFormatError("入力パス(input_dir)がディレクトリではありません")

    parts = ref.rel_path.split("/")
    if not parts or any(p in ("", ".", "..") for p in parts):
        raise AuditFormatError(f"原本相対パスが不正です: {ref.rel_path}")

    cur = input_dir
    for part in parts:
        cur = cur / part
        if cur.is_symlink():
            raise AuditFormatError(f"原本経路にシンボリックリンクが含まれています: {ref.rel_path}")

    try:
        cur.resolve().relative_to(input_dir.resolve())
    except ValueError as exc:
        raise AuditFormatError(f"原本参照が input_dir 外へ逸脱しています: {ref.rel_path}") from exc

    if not cur.exists():
        raise AuditEvidenceMissingError(
            f"原本ファイルが存在しません: {ref.rel_path} (role={role}, slot={ref.slot})",
            reason_code="missing_raw_file",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    if not cur.is_file():
        raise AuditFormatError(f"原本参照が通常ファイルではありません: {ref.rel_path}")

    try:
        raw = cur.read_bytes()
    except OSError as exc:
        raise AuditFormatError(f"原本ファイルの読込に失敗しました: {ref.rel_path}") from exc

    actual_sha = hashlib.sha256(raw).hexdigest()
    if actual_sha != ref.sha256:
        raise AuditEvidenceMissingError(
            f"原本SHA-256が計画宣言値と一致しません: {ref.rel_path} (role={role}, slot={ref.slot})",
            reason_code="sha256_mismatch",
            role=role,
            slot=ref.slot,
            rel_path=ref.rel_path,
        )
    return raw, actual_sha


def _strict_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for k, v in pairs:
        if k in obj:
            raise AuditFormatError(f"JSONオブジェクトに重複キーがあります: {k}")
        obj[k] = v
    return obj


def _reject_nonfinite(token: str) -> Any:
    raise AuditFormatError(f"JSONに非有限数値が含まれています: {token}")


def _decode_strict_utf8(raw: bytes, rel_path: str) -> str:
    if b"\x00" in raw:
        raise AuditFormatError(f"NULバイトが含まれています: {rel_path}")
    if raw.startswith(b"\xef\xbb\xbf"):
        raise AuditFormatError(f"BOMなしUTF-8である必要があります: {rel_path}")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise AuditFormatError(f"UTF-8デコードに失敗しました: {rel_path}") from exc


def _require_int(obj: dict[str, Any], key: str, loc: SourceLoc) -> int:
    val = obj.get(key)
    if isinstance(val, bool) or not isinstance(val, int):
        raise AuditFormatError(f"{loc.file}:{loc.line}: '{key}' は真偽値ではない整数である必要があります")
    return val


def _require_bool(obj: dict[str, Any], key: str, loc: SourceLoc) -> bool:
    val = obj.get(key)
    if not isinstance(val, bool):
        raise AuditFormatError(f"{loc.file}:{loc.line}: '{key}' は真偽値(bool)である必要があります")
    return val


def _require_nonempty_str(obj: dict[str, Any], key: str, loc: SourceLoc) -> str:
    val = obj.get(key)
    if not isinstance(val, str) or val.strip() == "":
        raise AuditFormatError(f"{loc.file}:{loc.line}: '{key}' は空でない文字列である必要があります")
    return val


def _require_exact_keys(obj: dict[str, Any], expected: frozenset[str], loc: SourceLoc, label: str) -> None:
    unk = sorted(set(obj.keys()) - expected)
    if unk:
        raise AuditFormatError(f"{loc.file}:{loc.line}: {label}に未知キーがあります（未知列の黙殺禁止）: {', '.join(unk)}")
    miss = sorted(expected - set(obj.keys()))
    if miss:
        raise AuditFormatError(f"{loc.file}:{loc.line}: {label}に必須キーが不足しています: {', '.join(miss)}")


def parse_daily_trace_jsonl(
    *,
    role: str,
    rel_path: str,
    raw_bytes: bytes,
    sha256: str,
) -> DailyTrace:
    text = _decode_strict_utf8(raw_bytes, rel_path)
    lines = text.splitlines()
    if not lines:
        raise AuditFormatError(f"JSONLが空です: {rel_path}")

    header: TraceHeader | None = None
    daily_records: list[DailyStateRecord] = []
    footer: TraceFooter | None = None
    extra_footers: list[SourceLoc] = []
    records_after_footer: list[SourceLoc] = []

    for line_no, raw_line in enumerate(lines, start=1):
        if raw_line.strip() == "":
            raise AuditFormatError(f"{rel_path}:{line_no}: JSONL内に空行は許可されていません")
        loc = SourceLoc(file=rel_path, line=line_no)
        try:
            rec = json.loads(
                raw_line,
                object_pairs_hook=_strict_pairs_hook,
                parse_constant=_reject_nonfinite,
            )
        except AuditFormatError:
            raise
        except (json.JSONDecodeError, ValueError) as exc:
            raise AuditFormatError(f"{rel_path}:{line_no}: JSON構文エラー: {exc.args[0]}") from exc

        if not isinstance(rec, dict):
            raise AuditFormatError(f"{rel_path}:{line_no}: JSONLレコードはオブジェクトである必要があります")
        rtype = rec.get("record_type")
        if rtype not in ("header", "daily", "footer"):
            raise AuditFormatError(
                f"{rel_path}:{line_no}: 未知または欠落した record_type です（実データ無変換投入禁止）: {rtype!r}"
            )

        if rtype == "header":
            if line_no != 1 or header is not None:
                raise AuditFormatError(f"{rel_path}:{line_no}: header は先頭1行のみ許可されています")
            _require_exact_keys(rec, TRACE_HEADER_KEYS, loc, "trace header")
            dclass = _require_nonempty_str(rec, "data_class", loc)
            if dclass != "fixture":
                raise AuditFormatError(
                    f"{rel_path}:{line_no}: ET-3aでは実データをfixture扱いで認定できません (data_class={dclass!r})"
                )
            obs_v = _require_nonempty_str(rec, "observation_version", loc)
            if obs_v != REGISTERED_OBSERVATION_VERSION:
                raise AuditFormatError(f"{rel_path}:{line_no}: 未登録の observation_version です: {obs_v!r}")
            gran = _require_nonempty_str(rec, "trace_granularity", loc)
            if gran not in ALLOWED_TRACE_GRANULARITIES:
                raise AuditFormatError(f"{rel_path}:{line_no}: 未対応の trace_granularity です: {gran!r}")
            inst_obj = rec.get("instrumentation")
            if not isinstance(inst_obj, dict):
                raise AuditFormatError(f"{rel_path}:{line_no}: instrumentation はオブジェクトである必要があります")
            _require_exact_keys(inst_obj, AUDIT_INSTRUMENTATION_KEYS, loc, "header.instrumentation")
            header = TraceHeader(
                observation_version=obs_v,
                data_class=dclass,
                source_sha=_require_nonempty_str(rec, "source_sha", loc),
                mode=_require_nonempty_str(rec, "mode", loc),
                seed=_require_int(rec, "seed", loc),
                initial_day=_require_int(rec, "initial_day", loc),
                updates=_require_int(rec, "updates", loc),
                instrumentation_enabled=_require_bool(inst_obj, "enabled", loc),
                instrumentation_detail=_require_bool(inst_obj, "detail", loc),
                trace_granularity=gran,
                loc=loc,
            )
        elif rtype == "daily":
            if header is None:
                raise AuditFormatError(f"{rel_path}:{line_no}: header より前に daily レコードが存在します")
            if footer is not None:
                records_after_footer.append(loc)
            _require_exact_keys(rec, TRACE_DAILY_KEYS, loc, "trace daily")
            st = rec.get("state")
            tm = rec.get("timing")
            dt = rec.get("detail")
            if not isinstance(st, dict) or not isinstance(tm, dict) or not isinstance(dt, dict):
                raise AuditFormatError(f"{rel_path}:{line_no}: state/timing/detail はオブジェクトである必要があります")
            daily_records.append(DailyStateRecord(
                day=_require_int(rec, "day", loc),
                next_rng=_require_int(rec, "next_rng", loc),
                state_digest=_require_nonempty_str(rec, "state_digest", loc),
                state=st,
                timing=tm,
                detail=dt,
                loc=loc,
            ))
        else:  # footer
            if header is None:
                raise AuditFormatError(f"{rel_path}:{line_no}: header より前に footer レコードが存在します")
            _require_exact_keys(rec, TRACE_FOOTER_KEYS, loc, "trace footer")
            ft = TraceFooter(
                complete=_require_bool(rec, "complete", loc),
                final_day=_require_int(rec, "final_day", loc),
                final_rng=_require_int(rec, "final_rng", loc),
                final_digest=_require_nonempty_str(rec, "final_digest", loc),
                loc=loc,
            )
            if footer is None:
                footer = ft
            else:
                extra_footers.append(loc)

    if header is None:
        raise AuditFormatError(f"{rel_path}: header レコードが存在しません")

    return DailyTrace(
        role=role,
        rel_path=rel_path,
        sha256=sha256,
        byte_size=len(raw_bytes),
        header=header,
        daily_records=tuple(daily_records),
        footer=footer,
        extra_footers=tuple(extra_footers),
        records_after_footer=tuple(records_after_footer),
    )


def _parse_strict_csv_rows(
    rel_path: str,
    raw_bytes: bytes,
    expected_cols: tuple[str, ...],
) -> list[tuple[SourceLoc, dict[str, str]]]:
    text = _decode_strict_utf8(raw_bytes, rel_path)
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    if normalized.strip() == "":
        raise AuditFormatError(f"CSVが空です: {rel_path}")

    reader = csv.reader(io.StringIO(normalized))
    try:
        header = next(reader)
    except StopIteration as exc:
        raise AuditFormatError(f"CSV見出し行がありません: {rel_path}") from exc

    if not header or any(col.strip() == "" for col in header):
        raise AuditFormatError(f"{rel_path}:1: CSV見出しに空列名が含まれています")

    seen: set[str] = set()
    for col in header:
        if col in seen:
            raise AuditFormatError(f"{rel_path}:1: CSV見出しに重複列があります: {col}")
        seen.add(col)

    expected_set = set(expected_cols)
    unk = sorted(seen - expected_set)
    if unk:
        raise AuditFormatError(f"{rel_path}:1: CSVに未知列があります（未知列の黙殺禁止）: {', '.join(unk)}")
    miss = sorted(expected_set - seen)
    if miss:
        raise AuditFormatError(f"{rel_path}:1: CSVに必須列が不足しています: {', '.join(miss)}")

    out: list[tuple[SourceLoc, dict[str, str]]] = []
    for row in reader:
        line_no = reader.line_num
        if len(row) != len(header):
            raise AuditFormatError(
                f"{rel_path}:{line_no}: CSV列数が不一致です (期待={len(header)}, 実測={len(row)})"
            )
        loc = SourceLoc(file=rel_path, line=line_no)
        out.append((loc, dict(zip(header, row))))
    return out


def _csv_strict_int(raw_val: str, col: str, loc: SourceLoc) -> int:
    s = raw_val.strip()
    if s.lower() in ("true", "false") or not INT_STR_RE.match(s):
        raise AuditFormatError(f"{loc.file}:{loc.line}: 列 '{col}' は真偽値ではない整数である必要があります: {raw_val!r}")
    return int(s)


def _csv_strict_finite_float(raw_val: str, col: str, loc: SourceLoc) -> float:
    s = raw_val.strip()
    if s == "" or s.lower() in ("true", "false", "nan", "+nan", "-nan", "inf", "+inf", "-inf", "infinity", "+infinity", "-infinity"):
        raise AuditFormatError(f"{loc.file}:{loc.line}: 列 '{col}' に非有限値または真偽値は指定できません: {raw_val!r}")
    try:
        v = float(s)
    except ValueError as exc:
        raise AuditFormatError(f"{loc.file}:{loc.line}: 列 '{col}' の数値形式が不正です: {raw_val!r}") from exc
    if not math.isfinite(v):
        raise AuditFormatError(f"{loc.file}:{loc.line}: 列 '{col}' が有限数値ではありません: {raw_val!r}")
    return v


def _csv_nonempty_str(raw_val: str, col: str, loc: SourceLoc) -> str:
    s = raw_val.strip()
    if s == "" or any(ord(ch) < 32 or ord(ch) == 127 for ch in s):
        raise AuditFormatError(f"{loc.file}:{loc.line}: 列 '{col}' は空でない文字列である必要があります")
    return s


def _csv_opt_str(raw_val: str, col: str, loc: SourceLoc) -> str:
    s = raw_val.strip()
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in s):
        raise AuditFormatError(f"{loc.file}:{loc.line}: 列 '{col}' に制御文字が含まれています")
    return s


def parse_balances_csv(rel_path: str, raw_bytes: bytes) -> tuple[BalanceRecord, ...]:
    rows = _parse_strict_csv_rows(rel_path, raw_bytes, BALANCES_CSV_COLS)
    if not rows:
        raise AuditFormatError(f"{rel_path}: 残高データ行が0件です")
    records: list[BalanceRecord] = []
    for loc, r in rows:
        kind = _csv_nonempty_str(r["asset_kind"], "asset_kind", loc)
        if kind not in ALLOWED_ASSET_KINDS:
            raise AuditFormatError(f"{loc.file}:{loc.line}: 未対応の asset_kind です: {kind!r}")
        unit = _csv_nonempty_str(r["unit"], "unit", loc)
        expected_unit = "G" if kind in ("cash", "escrow") else "qty"
        if unit != expected_unit:
            raise AuditFormatError(
                f"{loc.file}:{loc.line}: asset_kind={kind!r} の単位は {expected_unit!r} である必要があります (実測={unit!r})"
            )
        asset_id = _csv_nonempty_str(r["asset_id"], "asset_id", loc)
        if kind in ("cash", "escrow") and asset_id != "G":
            raise AuditFormatError(f"{loc.file}:{loc.line}: {kind} の asset_id は 'G' 固定です (実測={asset_id!r})")
        records.append(BalanceRecord(
            day=_csv_strict_int(r["day"], "day", loc),
            owner=_csv_nonempty_str(r["owner"], "owner", loc),
            asset_kind=kind,
            asset_id=asset_id,
            opening=_csv_strict_finite_float(r["opening"], "opening", loc),
            closing=_csv_strict_finite_float(r["closing"], "closing", loc),
            unit=unit,
            loc=loc,
        ))
    return tuple(records)


def parse_transactions_csv(rel_path: str, raw_bytes: bytes) -> tuple[TransactionRecord, ...]:
    rows = _parse_strict_csv_rows(rel_path, raw_bytes, TRANSACTIONS_CSV_COLS)
    records: list[TransactionRecord] = []
    for loc, r in rows:
        etype = _csv_nonempty_str(r["event_type"], "event_type", loc)
        if etype not in ALLOWED_TX_EVENT_TYPES:
            raise AuditFormatError(f"{loc.file}:{loc.line}: 未対応の event_type です: {etype!r}")
        records.append(TransactionRecord(
            tx_id=_csv_nonempty_str(r["tx_id"], "tx_id", loc),
            day=_csv_strict_int(r["day"], "day", loc),
            event_type=etype,
            shipment_id=_csv_opt_str(r["shipment_id"], "shipment_id", loc),
            delivery_id=_csv_opt_str(r["delivery_id"], "delivery_id", loc),
            product=_csv_opt_str(r["product"], "product", loc),
            qty=_csv_strict_finite_float(r["qty"], "qty", loc),
            from_owner=_csv_opt_str(r["from_owner"], "from_owner", loc),
            to_owner=_csv_opt_str(r["to_owner"], "to_owner", loc),
            edge_id=_csv_opt_str(r["edge_id"], "edge_id", loc),
            cash_amount=_csv_strict_finite_float(r["cash_amount"], "cash_amount", loc),
            notes=_csv_opt_str(r["notes"], "notes", loc),
            loc=loc,
        ))
    return tuple(records)


def parse_reservations_csv(rel_path: str, raw_bytes: bytes) -> tuple[ReservationRecord, ...]:
    rows = _parse_strict_csv_rows(rel_path, raw_bytes, RESERVATIONS_CSV_COLS)
    records: list[ReservationRecord] = []
    for loc, r in rows:
        action = _csv_nonempty_str(r["action"], "action", loc)
        if action not in ALLOWED_RESERVATION_ACTIONS:
            raise AuditFormatError(f"{loc.file}:{loc.line}: 未対応の reservation action です: {action!r}")
        rkind = _csv_nonempty_str(r["kind"], "kind", loc)
        if rkind not in ALLOWED_RESERVATION_KINDS:
            raise AuditFormatError(f"{loc.file}:{loc.line}: 未対応の reservation kind です: {rkind!r}")
        records.append(ReservationRecord(
            event_id=_csv_nonempty_str(r["event_id"], "event_id", loc),
            day=_csv_strict_int(r["day"], "day", loc),
            action=action,
            reservation_id=_csv_nonempty_str(r["reservation_id"], "reservation_id", loc),
            kind=rkind,
            owner=_csv_nonempty_str(r["owner"], "owner", loc),
            product=_csv_nonempty_str(r["product"], "product", loc),
            qty=_csv_strict_finite_float(r["qty"], "qty", loc),
            shipment_id=_csv_opt_str(r["shipment_id"], "shipment_id", loc),
            delivery_id=_csv_opt_str(r["delivery_id"], "delivery_id", loc),
            loc=loc,
        ))
    return tuple(records)


def parse_settlements_csv(rel_path: str, raw_bytes: bytes) -> tuple[SettlementRecord, ...]:
    rows = _parse_strict_csv_rows(rel_path, raw_bytes, SETTLEMENTS_CSV_COLS)
    records: list[SettlementRecord] = []
    for loc, r in rows:
        action = _csv_nonempty_str(r["action"], "action", loc)
        if action not in ALLOWED_SETTLEMENT_ACTIONS:
            raise AuditFormatError(f"{loc.file}:{loc.line}: 未対応の settlement action です: {action!r}")
        records.append(SettlementRecord(
            settlement_id=_csv_nonempty_str(r["settlement_id"], "settlement_id", loc),
            day=_csv_strict_int(r["day"], "day", loc),
            action=action,
            escrow_id=_csv_nonempty_str(r["escrow_id"], "escrow_id", loc),
            shipment_id=_csv_opt_str(r["shipment_id"], "shipment_id", loc),
            delivery_id=_csv_opt_str(r["delivery_id"], "delivery_id", loc),
            payer=_csv_nonempty_str(r["payer"], "payer", loc),
            payee=_csv_nonempty_str(r["payee"], "payee", loc),
            amount=_csv_strict_finite_float(r["amount"], "amount", loc),
            loc=loc,
        ))
    return tuple(records)
