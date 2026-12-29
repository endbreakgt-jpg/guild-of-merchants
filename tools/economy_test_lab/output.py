"""Safe isolated output writer, file lock, and bounded <=80-line summary renderer for ET-1."""

from __future__ import annotations

import csv
import hashlib
import io
import json
import os
import re
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

from . import OUTPUT_SCHEMA_VERSION, TOOL_NAME, TOOL_VERSION, repo_root

METRICS_CSV_FIELDS = (
    "mode",
    "lo",
    "hi",
    "metric",
    "value",
    "unit",
    "count",
    "denominator",
    "missing_reason",
    "definition_version",
    "source",
    "kind",
    "granularity",
    "aggregation",
    "notes",
)

COMPARISON_CSV_FIELDS = (
    "baseline",
    "candidate",
    "lo",
    "hi",
    "metric",
    "unit",
    "delta_unit",
    "baseline_value",
    "candidate_value",
    "diff",
    "relative_pct",
    "reference_baseline",
    "reference_candidate",
    "comparable",
    "reason",
    "definition_version",
    "source_sha",
    "notes",
)


class OutputSafetyError(OSError):
    """Raised when output path validation or locking fails (exit code 2)."""


def _scan_dir_for_symlinks(root: Path) -> str | None:
    """Walk directory without following symlinks and return the first symlink path found."""
    stack = [root]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for entry in it:
                    if entry.is_symlink():
                        return entry.path
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(Path(entry.path))
        except OSError as exc:
            raise OutputSafetyError(f"出力先管理領域の検査に失敗しました: {cur}: {exc}") from exc
    return None


def _has_symlink_on_target(out_dir: Path) -> str | None:
    """Return offending path string if out_dir or any managed path/descendant is a symlink."""
    if out_dir.is_symlink():
        return str(out_dir)
    for name in ("cache", "runs", ".et1_lock"):
        sub = out_dir / name
        if sub.is_symlink():
            return str(sub)
    for stage_parent in (out_dir / "cache" / "validate", out_dir / "cache" / "metrics"):
        if stage_parent.is_symlink():
            return str(stage_parent)
    for managed in (out_dir / "cache", out_dir / "runs"):
        if managed.exists():
            if not managed.is_dir():
                raise OutputSafetyError(f"出力先管理パスがディレクトリではありません: {managed}")
            bad = _scan_dir_for_symlinks(managed)
            if bad is not None:
                return bad
    return None


def validate_output_root(out_dir: Path, input_dir: Path) -> None:
    """Refuse symlinks, overlapping input/output directories, and non-directory targets."""
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in str(out_dir)):
        raise OutputSafetyError("出力先パスに制御文字が含まれています")

    # Check intermediate path components for symlinks on both absolute and relative paths
    # before calling resolve() or creating any directory.
    if out_dir.is_absolute():
        cur = Path(out_dir.anchor)
        parts_to_check = out_dir.parts[1:]
    else:
        cur = Path.cwd()
        parts_to_check = out_dir.parts
    for part in parts_to_check:
        cur = cur / part
        if cur.is_symlink():
            raise OutputSafetyError(f"出力先経路にシンボリックリンクが含まれています: {cur}")

    bad_link = _has_symlink_on_target(out_dir)
    if bad_link is not None:
        raise OutputSafetyError(f"出力先または管理下に危険なシンボリックリンクが含まれています: {bad_link}")

    if out_dir.exists() and not out_dir.is_dir():
        raise OutputSafetyError("出力先がディレクトリではありません")

    resolved_out = out_dir.resolve()
    resolved_in = input_dir.resolve()
    if resolved_out == resolved_in:
        raise OutputSafetyError("入力ディレクトリと出力ディレクトリが同一です")
    try:
        resolved_out.relative_to(resolved_in)
        raise OutputSafetyError("入力ディレクトリ配下への出力は禁止されています")
    except ValueError:
        pass
    try:
        resolved_in.relative_to(resolved_out)
        raise OutputSafetyError("出力ディレクトリ配下に入力ディレクトリが含まれるため拒否しました")
    except ValueError:
        pass


@contextmanager
def acquire_output_lock(out_dir: Path) -> Iterator[None]:
    """Acquire an exclusive lock file inside out_dir to prevent concurrent writes."""
    try:
        out_dir.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise OutputSafetyError(f"出力ディレクトリの作成に失敗しました: {exc}") from exc

    lock_path = out_dir / ".et1_lock"
    if lock_path.is_symlink():
        raise OutputSafetyError("ロックファイルがシンボリックリンクのため拒否しました")

    try:
        fd = os.open(str(lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError as exc:
        detail = ""
        try:
            detail = lock_path.read_text(encoding="utf-8", errors="replace").strip()
        except OSError:
            pass
        raise OutputSafetyError(f"別のプロセスが出力先を使用中です（二重実行を防止）: {detail}") from exc
    except OSError as exc:
        raise OutputSafetyError(f"ロックファイル作成に失敗しました: {exc}") from exc

    try:
        meta = json.dumps({"pid": os.getpid(), "tool": TOOL_NAME, "created_utc": _utc_now()})
        os.write(fd, meta.encode("utf-8"))
        os.close(fd)
        fd = -1
        yield
    finally:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
        try:
            lock_path.unlink()
        except OSError:
            pass


def _utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def sanitize_output_label(out_dir: Path, base_root: Path | None = None) -> str:
    root = base_root if base_root is not None else repo_root()
    try:
        rel = out_dir.resolve().relative_to(root.resolve())
        return rel.as_posix()
    except ValueError:
        return f"<external_output>/{out_dir.name}"


def allocate_run_dir(out_dir: Path, plan_fingerprint: str) -> tuple[str, Path]:
    """Allocate a fresh unique run directory under <out>/runs/."""
    runs_root = out_dir / "runs"
    runs_root.mkdir(parents=True, exist_ok=True)
    if runs_root.is_symlink():
        raise OutputSafetyError("runsディレクトリがシンボリックリンクのため拒否しました")
    short_fp = re.sub(r"[^a-zA-Z0-9]", "", plan_fingerprint)[:8]
    seq = 1
    while True:
        run_id = f"run_{seq:04d}_{short_fp}"
        cand = runs_root / run_id
        try:
            cand.mkdir(exist_ok=False)
            return run_id, cand
        except FileExistsError:
            seq += 1
        except OSError as exc:
            raise OutputSafetyError(f"試行ディレクトリの作成に失敗しました: {exc}") from exc


def write_strict_json(path: Path, obj: Any) -> int:
    data = json.dumps(obj, ensure_ascii=False, allow_nan=False, sort_keys=True, indent=2) + "\n"
    raw = data.encode("utf-8")
    tmp = path.parent / f".tmp_{os.getpid()}_{path.name}"
    tmp.write_bytes(raw)
    os.replace(tmp, path)
    return len(raw)


def _format_csv_cell(val: Any) -> str:
    if val is None:
        return ""
    if isinstance(val, bool):
        return "true" if val else "false"
    return str(val)


def write_csv_rows(path: Path, fieldnames: tuple[str, ...], rows: list[dict[str, Any]]) -> int:
    buf = io.StringIO(newline="")
    writer = csv.DictWriter(buf, fieldnames=fieldnames, lineterminator="\n", extrasaction="ignore")
    writer.writeheader()
    for row in rows:
        writer.writerow({k: _format_csv_cell(row.get(k)) for k in fieldnames})
    raw = buf.getvalue().encode("utf-8")
    tmp = path.parent / f".tmp_{os.getpid()}_{path.name}"
    tmp.write_bytes(raw)
    os.replace(tmp, path)
    return len(raw)


def apply_example_limit(checks: list[dict[str, Any]], example_limit: int) -> list[dict[str, Any]]:
    capped: list[dict[str, Any]] = []
    for chk in checks:
        c = dict(chk)
        all_ex = list(chk.get("examples", []))
        total = int(chk.get("total_examples", len(all_ex)))
        c["examples"] = all_ex[:example_limit]
        c["total_examples"] = total
        c["example_limit_applied"] = example_limit
        capped.append(c)
    return capped


def _fmt_summary_val(metric: str, val: Any) -> str:
    if val is None:
        return "未定義"
    if metric == "fill":
        return f"{float(val):.2f}"
    if isinstance(val, float) and val.is_integer():
        return str(int(val))
    return str(val)


def _fmt_summary_diff(metric: str, val: Any) -> str:
    if val is None:
        return "比較不能"
    if metric == "fill":
        return f"{float(val):+.2f}pt"
    if isinstance(val, float) and val.is_integer():
        return f"{int(val):+d}"
    if isinstance(val, int):
        return f"{val:+d}"
    return f"{float(val):+.1f}"


def render_summary_text(
    *,
    run_id: str,
    command: str,
    exit_code: int,
    status_label: str,
    plan_dict: dict[str, Any],
    stage_status: dict[str, dict[str, str]],
    checks: list[dict[str, Any]],
    comparison_rows: list[dict[str, Any]],
    files_written: list[str],
    output_label: str,
    source_mode: str,
) -> str:
    """Render concise Japanese summary guaranteed to stay within 80 lines."""
    lines: list[str] = []
    lines.append(f"ET-1 Economy Test Lab 要約 ({TOOL_VERSION} / {OUTPUT_SCHEMA_VERSION})")
    lines.append(f"試行ID: {run_id} / コマンド: {command} / 終了値: {exit_code} ({status_label})")
    lines.append(
        f"出典SHA: {plan_dict['source_sha'][:12]}（保存表取得元） / seed={plan_dict['seed']} "
        f"/ 初期日={plan_dict['initial_day']} / 更新={plan_dict['updates']}日"
    )
    lines.append(
        f"比較: 基準={plan_dict['baseline']} 候補={','.join(plan_dict['candidates'])} "
        f"/ 窓={plan_dict['windows']} / Godot実走=0 / 新規更新=0"
    )
    lines.append("")
    lines.append("1. 取得状態・再利用段階")
    lines.append(f"- データ取得: {source_mode}（原本ログ・台帳の監査とは別）")
    for st in ("validate", "metrics", "render"):
        info = stage_status.get(st, {"status": "未実施", "reason": ""})
        lines.append(f"- {st}: {info['status']} ({info['reason']})")
    lines.append("")
    lines.append("2. 検査ID別判定（例外例は example_limit まで表示、全件は checks.json）")
    limit = int(plan_dict["example_limit"])
    ok_checks = [c for c in checks if c["status"] == "OK"]
    non_ok_checks = [c for c in checks if c["status"] != "OK"]
    ng_checks = sum(1 for c in checks if c["status"] == "NG")
    pending_checks = sum(1 for c in checks if c["status"] == "未実施")
    lines.append(f"集計: 全検査={len(checks)} / OK={len(ok_checks)} / NG={ng_checks} / 未実施={pending_checks}")
    if ok_checks:
        ok_note = ""
        src_ok = [c for c in ok_checks if c["check_id"] == "source_hash" and c.get("notes")]
        if src_ok:
            ok_note = f" [{src_ok[0]['notes']}]"
        lines.append(f"- OK ({len(ok_checks)}件): source_hash/csv_structure/values/order/continuity/reconcile/balance/reference{ok_note}")
    for chk in non_ok_checks:
        st = chk["status"]
        note_s = f" [{chk['notes']}]" if chk.get("notes") else ""
        lines.append(f"- {chk['check_id']}: {st} (対象={chk['count']} NG={chk['ng_count']}){note_s}")
        if st in ("NG", "未実施") and chk.get("examples"):
            shown = chk["examples"][:limit]
            total = chk.get("total_examples", len(chk["examples"]))
            for ex in shown:
                compact = json.dumps(ex, ensure_ascii=False, separators=(",", ":"))
                if len(compact) > 140:
                    compact = compact[:137] + "..."
                lines.append(f"  例: {compact}")
            if total > len(shown):
                lines.append(f"  ...他 {total - len(shown)} 件（全 {total} 件は checks.json 参照）")
    lines.append("")
    lines.append("3. 主要比較（候補−基準。自動採否・因果断定なし）")
    if comparison_rows:
        focus_metrics = ("sent", "arrived", "end_pending", "fill", "us_p50", "us_p95", "logistics_us_p95")
        seen_pairs: set[tuple[str, str, int, int]] = set()
        for r in comparison_rows:
            if r["metric"] not in focus_metrics:
                continue
            pk = (r["baseline"], r["candidate"], r["lo"], r["hi"])
            if pk not in seen_pairs:
                seen_pairs.add(pk)
                lines.append(f"- 窓 {r['lo']}..{r['hi']} ({r['candidate']} - {r['baseline']}):")
            b_s = _fmt_summary_val(r["metric"], r["baseline_value"])
            c_s = _fmt_summary_val(r["metric"], r["candidate_value"])
            d_s = _fmt_summary_diff(r["metric"], r["diff"])
            lines.append(f"  {r['metric']}: base={b_s} cand={c_s} diff={d_s}")
    else:
        lines.append("- 比較表なし（plan/analyze単独または比較不能）")
    lines.append("")
    lines.append("4. 制約・未実施・詳細参照先")
    lines.append("- 既存CSV再分析の成功は資金・現物・予約・決済の原本監査(T1-T4)の保証ではない。")
    lines.append("- 処理時間は過去実走の並行負荷が異なる参考値。Windows実機は未確認。")
    lines.append(f"- 出力先ラベル: {output_label} / 成果物: {', '.join(files_written)}")
    lines.append("- 再現: python -B -m tools.economy_test_lab export --plan tools/economy_test_lab/examples/infra_queue.json --out <専用先>")

    # Enforce hard 80-line ceiling safely
    if len(lines) > 80:
        trimmed = lines[:78]
        trimmed.append(f"...（要約上限80行により省略、残 {len(lines) - 78} 行。詳細は checks.json / comparison.csv 参照）")
        trimmed.append(lines[-1])
        lines = trimmed
    return "\n".join(lines) + "\n"


def file_sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build_artifact_inventory(run_dir: Path, names: list[str]) -> list[dict[str, Any]]:
    inv: list[dict[str, Any]] = []
    for name in sorted(names):
        p = run_dir / name
        if p.is_file():
            raw = p.read_bytes()
            inv.append({
                "name": name,
                "bytes": len(raw),
                "sha256": hashlib.sha256(raw).hexdigest(),
            })
    return inv
