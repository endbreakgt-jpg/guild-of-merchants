"""Command-line interface for Economy Test Lab (ET-1)."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from . import TOOL_NAME, TOOL_VERSION
from .engine import execute_command


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -B -m tools.economy_test_lab",
        description="Economy Test Lab (ET-1): 既存CSVの再分析・比較・証拠出力（Godot実行なし）",
    )
    parser.add_argument("--version", action="version", version=f"{TOOL_NAME} {TOOL_VERSION}")
    sub = parser.add_subparsers(dest="command")

    for cmd, desc in (
        ("plan", "計画・入力指紋・比較可否・再利用候補を提示（日次集計なし）"),
        ("analyze", "独立集計と日別検算を実施"),
        ("compare", "基準対候補の差と参照表照合を実施"),
        ("export", "人間向け要約(<=80行)と証拠一式を出力"),
        ("run", "【ET-1未対応】ET-2で隔離Godot実行管理として実装予定"),
        ("resume", "【ET-1未対応】ET-2で条件別再開として実装予定"),
    ):
        sp = sub.add_parser(cmd, help=desc)
        sp.add_argument("--plan", required=True, help="計画JSONファイルパス")
        sp.add_argument("--out", required=True, help="出力先ディレクトリ（新規試行を隔離保存）")
        sp.add_argument("--json", action="store_true", help="処理結果を厳密JSONで標準出力に返す")
    return parser


def main(argv: list[str] | None = None) -> int:
    args_list = sys.argv[1:] if argv is None else list(argv)
    parser = build_parser()
    if len(args_list) == 0:
        parser.print_help()
        return 0

    try:
        ns = parser.parse_args(args_list)
    except SystemExit as exc:
        code = exc.code if isinstance(exc.code, int) else 2
        return 0 if code == 0 else 2

    if not ns.command:
        parser.print_help()
        return 0

    result = execute_command(ns.command, Path(ns.plan), Path(ns.out))

    for diag in result.get("diagnostics", []):
        print(f"[ET-1] {diag}", file=sys.stderr)
    if result["exit_code"] != 0 and not result.get("diagnostics"):
        for err in result.get("errors", []):
            print(f"[ET-1] {err}", file=sys.stderr)

    if ns.json:
        print(json.dumps(result, ensure_ascii=False, allow_nan=False, indent=2))
    else:
        print(
            f"ET-1 {result['command']}: status={result['status']} exit_code={result['exit_code']} "
            f"godot_runs=0 new_updates=0 run_dir={result.get('run_dir') or '-'}"
        )
    return int(result["exit_code"])
