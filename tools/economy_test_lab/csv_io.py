"""Safe UTF-8(BOM) CSV reader, Git blob SHA-1/SHA-256 hashing, and strict scalar parsing."""

from __future__ import annotations

import csv
import hashlib
import io
import math
from dataclasses import dataclass, field
from pathlib import Path


class InputMissingError(FileNotFoundError):
    """Raised when a specified input CSV file is missing (exit code 3)."""


class InputIOError(OSError):
    """Raised on read permission or other IO errors (exit code 2)."""


class CsvFormatError(ValueError):
    """Raised on malformed CSV syntax, encoding, or empty content (exit code 1)."""


@dataclass
class LoadedCsv:
    role: str
    filename: str
    raw_size: int
    raw_sha256: str
    raw_blob_sha1: str
    normalized_blob_sha1: str
    expected_blob_sha1: str | None
    eol_style: str
    has_bom: bool
    raw_blob_match: bool | None
    crlf_normalized_match: bool | None
    header: list[str]
    rows: list[tuple[int, dict[str, str]]]
    duplicate_headers: list[str] = field(default_factory=list)
    missing_required_cols: list[str] = field(default_factory=list)
    col_count_errors: list[dict[str, object]] = field(default_factory=list)
    format_error: str | None = None

    def fingerprint_entry(self) -> dict[str, object]:
        return {
            "role": self.role,
            "filename": self.filename,
            "raw_size": self.raw_size,
            "raw_sha256": self.raw_sha256,
            "raw_blob_sha1": self.raw_blob_sha1,
            "normalized_blob_sha1": self.normalized_blob_sha1,
            "expected_blob_sha1": self.expected_blob_sha1,
            "eol_style": self.eol_style,
            "has_bom": self.has_bom,
            "raw_blob_match": self.raw_blob_match,
            "crlf_normalized_match": self.crlf_normalized_match,
        }


def git_blob_sha1(raw: bytes) -> str:
    header = f"blob {len(raw)}\0".encode("ascii")
    return hashlib.sha1(header + raw).hexdigest()


def detect_eol(raw: bytes) -> str:
    crlf = raw.count(b"\r\n")
    without_crlf = raw.replace(b"\r\n", b"")
    lf = without_crlf.count(b"\n")
    cr = without_crlf.count(b"\r")
    if crlf > 0 and lf == 0 and cr == 0:
        return "CRLF"
    if lf > 0 and crlf == 0 and cr == 0:
        return "LF"
    if crlf == 0 and lf == 0 and cr == 0:
        return "NONE"
    return "MIXED"


def read_csv_bytes_strict(
    role: str,
    filename: str,
    raw: bytes,
    required_cols: tuple[str, ...],
    expected_blob_sha1: str | None = None,
) -> LoadedCsv:
    """Parse raw CSV bytes with BOM/EOL tracking, header/column checks, and strict CSV quoting."""
    raw_sha256 = hashlib.sha256(raw).hexdigest()
    raw_blob = git_blob_sha1(raw)
    eol = detect_eol(raw)
    has_bom = raw.startswith(b"\xef\xbb\xbf")
    norm_bytes = raw.replace(b"\r\n", b"\n")
    norm_blob = git_blob_sha1(norm_bytes)

    raw_match: bool | None = None
    crlf_norm_match: bool | None = None
    if expected_blob_sha1 is not None:
        raw_match = raw_blob == expected_blob_sha1
        if not raw_match and eol == "CRLF" and norm_blob == expected_blob_sha1:
            crlf_norm_match = True
        else:
            crlf_norm_match = norm_blob == expected_blob_sha1 if eol == "CRLF" else None

    base = LoadedCsv(
        role=role,
        filename=filename,
        raw_size=len(raw),
        raw_sha256=raw_sha256,
        raw_blob_sha1=raw_blob,
        normalized_blob_sha1=norm_blob,
        expected_blob_sha1=expected_blob_sha1,
        eol_style=eol,
        has_bom=has_bom,
        raw_blob_match=raw_match,
        crlf_normalized_match=crlf_norm_match,
        header=[],
        rows=[],
    )

    if len(raw) == 0:
        base.format_error = "空ファイルです"
        return base

    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        base.format_error = f"UTF-8復号エラー: {exc}"
        return base

    stream = io.StringIO(text, newline="")
    reader = csv.reader(stream, strict=True)
    try:
        records: list[tuple[int, list[str]]] = []
        for row in reader:
            records.append((reader.line_num, row))
    except csv.Error as exc:
        base.format_error = f"CSV構文破損: line={reader.line_num}: {exc}"
        return base

    if not records:
        base.format_error = "見出し行が存在しません"
        return base

    header = records[0][1]
    base.header = header

    # Detect duplicate header columns
    seen_hdr: set[str] = set()
    dups: list[str] = []
    for col in header:
        if col in seen_hdr and col not in dups:
            dups.append(col)
        seen_hdr.add(col)
    base.duplicate_headers = dups

    # Detect missing required columns
    base.missing_required_cols = [c for c in required_cols if c not in seen_hdr]

    data_records = records[1:]
    if not data_records:
        base.format_error = "データ行が存在しません（見出しのみ）"
        return base

    expected_len = len(header)
    for line_no, cols in data_records:
        if len(cols) != expected_len:
            base.col_count_errors.append({
                "file": filename,
                "line": line_no,
                "expected_cols": expected_len,
                "actual_cols": len(cols),
            })
            continue
        if not dups:
            row_dict = {header[i]: cols[i] for i in range(expected_len)}
            base.rows.append((line_no, row_dict))

    return base


def load_csv_file(
    role: str,
    path: Path,
    required_cols: tuple[str, ...],
    expected_blob_sha1: str | None = None,
) -> LoadedCsv:
    if not path.exists():
        raise InputMissingError(f"指定された入力ファイルが見つかりません: {path.name}")
    if path.is_dir():
        raise InputIOError(f"入力パスがディレクトリです: {path.name}")
    try:
        raw = path.read_bytes()
    except PermissionError as exc:
        raise InputIOError(f"入力ファイルの読取権限がありません: {path.name}: {exc}") from exc
    except OSError as exc:
        raise InputIOError(f"入力ファイルの読取に失敗しました: {path.name}: {exc}") from exc
    return read_csv_bytes_strict(
        role=role,
        filename=path.name,
        raw=raw,
        required_cols=required_cols,
        expected_blob_sha1=expected_blob_sha1,
    )


def parse_strict_int(raw: str) -> tuple[int | None, str | None]:
    """Parse an exact integer string without accepting blanks, floats, or NaN/Inf."""
    s = raw.strip()
    if s == "":
        return None, "empty"
    if s.lower() in ("nan", "inf", "+inf", "-inf", "infinity", "+infinity", "-infinity"):
        return None, "non_finite"
    try:
        # Reject floats like "1.0" or "1.5" strictly
        val = int(s, 10)
    except ValueError:
        return None, f"not_int:{s}"
    return val, None


def parse_strict_finite_float(raw: str) -> tuple[float | None, str | None]:
    """Parse a finite float string without accepting blanks or NaN/Inf."""
    s = raw.strip()
    if s == "":
        return None, "empty"
    if s.lower() in ("nan", "inf", "+inf", "-inf", "infinity", "+infinity", "-infinity"):
        return None, "non_finite"
    try:
        val = float(s)
    except ValueError:
        return None, f"not_float:{s}"
    if not math.isfinite(val):
        return None, "non_finite"
    return val, None
