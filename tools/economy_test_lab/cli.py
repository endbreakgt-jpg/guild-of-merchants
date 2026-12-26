"""Command-line interface for Economy Test Lab (ET-1)."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from . import TOOL_NAME, TOOL_VERSION
from .audit.engine import execute_audit_command
from .engine import execute_command
from .infra_audit.engine import execute_infra_audit_command
from .plan import PlanError
from .runner.engine import execute_runner_command
from .runner.plan import peek_plan_version


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -B -m tools.economy_test_lab",
        description="Economy Test Lab (ET-1/ET-2/ET-3a/ET-3b): 既存CSV再分析・Godot隔離実行管理・全日比較/独立検算・実原本照合",
    )
    parser.add_argument("--version", action="version", version=f"{TOOL_NAME} {TOOL_VERSION}")
    sub = parser.add_subparsers(dest="command")

    for cmd, desc in (
        ("plan", "計画・指紋・比較可否・再利用候補を提示（Godot起動なし）"),
        ("analyze", "[v1] 独立集計と日別検算を実施"),
        ("compare", "[v1] 基準対候補の差と参照表照合を実施"),
        ("export", "[v1] 人間向け要約(<=80行)と証拠一式を出力"),
        ("run", "[v2] 確定計画に基づき隔離実行・検算・再利用を実施"),
        ("resume", "[v2] 台帳に基づき条件単位で再利用・再検算・継続を実施"),
        ("audit", "[et3-audit-v1] 全日状態/次乱数比較(C01)と独立残高/預託/予約/決済検算(C02)を実施"),
        ("infra-audit", "[et3b-infra-v1] 5d/5d2形式原本の逐次照合(C01/C02)と旧監査突合(C03)を実施"),
    ):
        sp = sub.add_parser(cmd, help=desc)
        sp.add_argument("--plan", required=True, help="計画JSONファイルパス")
        sp.add_argument("--out", required=True, help="出力先ディレクトリ（専用領域）")
        sp.add_argument("--json", action="store_true", help="処理結果を厳密JSONで標準出力に返す")
        if cmd in ("plan", "run", "resume"):
            sp.add_argument("--reuse-from", default=None, help="[v2] 既存出力先を読取専用で参照して再利用するディレクトリ")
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

    plan_path = Path(ns.plan)
    out_path = Path(ns.out)
    reuse_from_raw = getattr(ns, "reuse_from", None)
    reuse_from_path = Path(reuse_from_raw) if reuse_from_raw else None

    if ns.command == "audit":
        result = execute_audit_command(plan_path, out_path)
    elif ns.command == "infra-audit":
        result = execute_infra_audit_command(plan_path, out_path)
    else:
        try:
            version = peek_plan_version(plan_path)
        except PlanError as exc:
            msg = str(exc)
            result = {
                "tool": TOOL_NAME,
                "tool_version": TOOL_VERSION,
                "command": ns.command,
                "exit_code": 2,
                "status": "PLAN_OR_IO_ERROR",
                "exit_breakdown": {"2": [msg], "1": [], "3": []},
                "godot_runs": 0,
                "new_updates": 0,
                "errors": [msg],
                "diagnostics": [msg],
            }
        else:
            if version == 2:
                result = execute_runner_command(ns.command, plan_path, out_path, reuse_from=reuse_from_path)
            elif reuse_from_path is not None:
                msg = "--reuse-from は ET-2 v2 計画専用オプションです"
                result = {
                    "tool": TOOL_NAME,
                    "tool_version": TOOL_VERSION,
                    "command": ns.command,
                    "exit_code": 2,
                    "status": "PLAN_OR_IO_ERROR",
                    "exit_breakdown": {"2": [msg], "1": [], "3": []},
                    "godot_runs": 0,
                    "new_updates": 0,
                    "errors": [msg],
                    "diagnostics": [msg],
                }
            else:
                # v1 (and unknown versions) route to ET-1 validator to preserve exact exit=2 behavior
                result = execute_command(ns.command, plan_path, out_path)

    for diag in result.get("diagnostics", []):
        print(f"[ET] {diag}", file=sys.stderr)
    if result["exit_code"] != 0 and not result.get("diagnostics"):
        for err in result.get("errors", []):
            print(f"[ET] {err}", file=sys.stderr)

    if ns.json:
        print(json.dumps(result, ensure_ascii=False, allow_nan=False, indent=2))
    else:
        print(
            f"ET {result['command']}: status={result['status']} exit_code={result['exit_code']} "
            f"godot_runs={result.get('godot_runs', 0)} out={result.get('run_dir') or result.get('output_label') or '-'}"
        )
    return int(result["exit_code"])
