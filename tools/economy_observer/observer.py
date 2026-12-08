"""CLI entry point for the Guild of Merchants economy observer."""
import argparse
import re
import sqlite3
from pathlib import Path

from contract import dump, sha
from importer import build


def identifier(value):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,79}", value):
        raise argparse.ArgumentTypeError("英数字で始まる80文字以内の識別子が必要")
    return value


def commit_sha(value):
    try:
        return sha(value, (40,))
    except ValueError as error:
        raise argparse.ArgumentTypeError(str(error)) from error


def main():
    parser = argparse.ArgumentParser(description="Guild of Merchants D-1 / D-2a / D-2b・D-2c 経済観測")
    commands = parser.add_subparsers(dest="command", required=True)
    raw = commands.add_parser("import", help="D-1 / D-2a / land JSONL を変換")
    raw.add_argument("source", type=Path)
    raw.add_argument("--allow-partial", action="store_true")
    raw.add_argument("--opportunity", type=Path, help="商機分析の証跡付き JSON")
    raw.add_argument("--opportunity-details", type=Path, help="証跡に対応する商機明細 CSV")
    raw.add_argument("--source-note", help="実行時の未コミット補正等の由来を記録")
    aggregate = commands.add_parser("aggregate", help="D-1 / D-2a checker 集計を変換")
    aggregate.add_argument("folder", type=Path)
    aggregate.add_argument("--label", required=True, type=identifier)
    aggregate.add_argument("--period", required=True, type=int, choices=(120, 360))
    aggregate.add_argument("--format", choices=("d1", "d2a"), help="集計の入力種別。省略は従来の D-1 または header で識別")
    aggregate.add_argument("--header", type=Path, help="対応する D-1 / D-2a JSONL の header を登録状態の根拠に使用")
    for command in (raw, aggregate):
        command.add_argument("db", type=Path)
        command.add_argument("--run-id", type=identifier, required=True)
        command.add_argument("--base-sha", required=True, type=commit_sha)
        command.add_argument("--implementation-sha", required=True, type=commit_sha)
        command.add_argument("--replace", action="store_true")
        command.add_argument("--audit-report", type=Path, help="独立チェッカーの入力SHA付き報告")
    server = commands.add_parser("serve", help="ローカルの読み取り専用ビューアを起動")
    server.add_argument("db", type=Path, nargs="?")
    server.add_argument("--compare", type=Path, help="比較対象の別 run DB")
    server.add_argument("--port", type=int, default=8765, help="0 は空きポートを選択")
    server.add_argument("--open-browser", action="store_true", help="起動したURLを既定ブラウザで開く")
    args = parser.parse_args()
    try:
        if args.command == "serve":
            from viewer import serve
            serve(args.db, args.port, compare=args.compare, open_browser=args.open_browser)
        else:
            print(dump(build(args)))
    except (ValueError, OSError, sqlite3.Error, KeyError, TypeError, AttributeError) as error:
        parser.exit(1, f"エラー: {error}\n")


if __name__ == "__main__":
    main()
