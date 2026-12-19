"""Read-only CSV summaries for economy test artifacts (Python 3.9+)."""
import argparse
import csv
import json
import sys
from decimal import Decimal, InvalidOperation
from pathlib import Path

D = Decimal
EPS = D("0.000001")


def number(value):
    try:
        n = D(value)
    except InvalidOperation:
        raise ValueError(f"数値が不正: {value!r}") from None
    if not n.is_finite() or abs(n) > D("1e18"):
        raise ValueError(f"数値が範囲外: {value!r}")
    return n


def rows(path, required):
    with path.open(encoding="utf-8-sig", newline="") as f:
        reader = csv.reader(f, strict=True)
        header = next(reader, [])
        if not header or len(set(header)) != len(header) or not all(map(str.strip, header)):
            raise ValueError(f"{path}: 見出しが空または重複")
        missing = set(required).difference(header)
        if missing:
            raise ValueError(f"{path}: 列不足 {sorted(missing)}")
        count = 0
        for fields in reader:
            if len(fields) != len(header):
                raise ValueError(f"{path}:{reader.line_num}: 列数不一致")
            row = dict(zip(header, fields))
            if any(not row[k].strip() for k in required):
                raise ValueError(f"{path}:{reader.line_num}: 必須値が空")
            count += 1
            yield reader.line_num, row
        if not count:
            raise ValueError(f"{path}: データ行なし")


def summarize(path, group, metric, limit, relay=None, window=None):
    keys = [group, metric]
    if relay:
        parent, pay = ("parent", "paid") if relay == "contracts" else ("job", "reward")
        keys.extend([parent, pay, "actor", "leg", "spent"])
        if window:
            keys.append("release")
    result, seen = {}, {}
    for line, row in rows(path, keys):
        try:
            if window and not window[0] <= int(row["release"]) <= window[1]:
                continue
            value = number(row[metric])
            label = row[group]
            stats = result.setdefault(label, dict(count=0, total=D(0), minimum=value,
                                                  maximum=value, negatives=0, examples=[]))
            if relay:
                leg = row["leg"]
                if leg not in ("1", "2"):
                    raise ValueError("leg は1または2")
                legs = seen.setdefault((label, row[parent]), {})
                if leg in legs or row["actor"] in legs.values():
                    raise ValueError("担当区間または担当者が重複")
                legs[leg] = row["actor"]
                if abs(number(row[pay]) - number(row["spent"]) - value) > EPS:
                    raise ValueError("支払額 − 支出 と純損益が不一致")
            stats["count"] += 1
            stats["total"] += value
            stats["minimum"] = min(stats["minimum"], value)
            stats["maximum"] = max(stats["maximum"], value)
            if value < 0:
                stats["negatives"] += 1
                if len(stats["examples"]) < limit:
                    example = {"line": line, "value": value}
                    if relay:
                        example.update(parent=row[parent], actor=row["actor"], leg=leg)
                    stats["examples"].append(example)
        except ValueError as exc:
            raise ValueError(f"{path}:{line}: {exc}") from exc
    if not result:
        raise ValueError("選択範囲にデータなし")
    if relay:
        for stats in result.values():
            stats.update(complete_pairs=0, single_legs=0)
        for (label, _), legs in seen.items():
            key = "complete_pairs" if len(legs) == 2 else "single_legs"
            result[label][key] += 1
    return result


def compare(result, path, window):
    # Only compare full observation periods. A leg can cross subperiod boundaries.
    mapping = {"relay_done": "complete_pairs"}
    if window:
        mapping.update(legs="count", parent_net="total")
    else:
        mapping.update(relay_net="total", relay_min="minimum", relay_loss="negatives")
    keys = ["mode", *mapping]
    if window:
        keys.extend(["lo", "hi"])
    checked = set()
    for line, row in rows(path, keys):
        if window and [int(row["lo"]), int(row["hi"])] != list(window):
            continue
        label = row["mode"]
        if label in checked or label not in result:
            raise ValueError(f"{path}:{line}: 未対応または重複mode {label}")
        checked.add(label)
        stats = result[label]
        if stats["single_legs"]:
            raise ValueError(f"{label}: 片側区間あり。完結した全期間で照合してください")
        for column, name in mapping.items():
            tolerance = 0 if name in ("count", "complete_pairs", "negatives") else EPS
            if abs(number(row[column]) - stats[name]) > tolerance:
                raise ValueError(f"{path}:{line}: {label} {column} 表={row[column]} 集計={stats[name]}")
    if checked != set(result):
        raise ValueError("比較期間またはmode不足")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--metric")
    action.add_argument("--relay", choices=["contracts", "legs"])
    parser.add_argument("--group", default="mode")
    parser.add_argument("--limit", type=int, default=3)
    parser.add_argument("--window", type=int, nargs=2, metavar=("FIRST", "LAST"))
    parser.add_argument("--compare", type=Path)
    args = parser.parse_args()
    if not 0 <= args.limit <= 100:
        parser.error("--limit must be 0..100")
    if args.relay and args.group != "mode":
        parser.error("relay requires --group mode")
    if args.window and (args.relay != "legs" or args.window[0] > args.window[1]):
        parser.error("--window needs legs and FIRST <= LAST")
    if args.compare and (not args.relay or (args.relay == "legs" and not args.window)):
        parser.error("--compare needs contracts or legs with explicit --window")
    metric = args.metric or "net"
    try:
        result = summarize(args.source, args.group, metric, args.limit, args.relay, args.window)
        if args.compare:
            compare(result, args.compare, args.window)
    except (OSError, csv.Error, ValueError) as exc:
        print(exc, file=sys.stderr)
        return 1
    print(json.dumps(dict(source=str(args.source), metric=metric, group=args.group,
                          window=args.window, compared_with=args.compare, groups=result),
                     default=str, ensure_ascii=False, sort_keys=True, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
