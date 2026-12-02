"""R-3 checks and candidate/financial distributions from the complete trace."""
import argparse
import json
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

from gom_c01b3ar1_orders_check import write
from gom_c01b3ar2_purchase_check import analyze, compare, read_run, rows


def dual_diagnostics(run, out):
    folder = Path(run["trace"])
    candidates = list(rows(folder, "dual_candidates"))
    cities = list(rows(folder, "finance_private_daily"))
    products = list(rows(folder, "orders_daily"))
    windows = sorted({120, run["days"]} if run["days"] >= 120 else {run["days"]})
    comparisons = []
    by_day = defaultdict(Counter)
    direct = {}
    for row in candidates:
        buy, sale = (int(row[k]) for k in ("buy_qty", "sale_qty"))
        if buy and sale:
            assert row["chosen"] in ("purchase", "sale")
            if buy != sale:
                assert row["decision"] == "quantity"
                assert row["chosen"] == ("purchase" if buy > sale else "sale")
            else:
                assert row["decision"] in ("headroom", "purchase_tie")
                if row["decision"] == "purchase_tie":
                    assert row["chosen"] == "purchase"
        else:
            assert row["chosen"] == ("purchase" if buy else ("sale" if sale else ""))
        if row["stage"] == "commission":
            key = tuple(row[k] for k in ("day", "npc", "source", "destination", "pid"))
            direct[key] = (buy, sale, row["chosen"])
        group = by_day[int(row["day"]), row["stage"]]
        group["both" if buy and sale else ("buy_only" if buy else ("sale_only" if sale else "neither"))] += 1
        if buy and sale:
            group.update(qty_sale_larger=sale > buy, qty_buy_larger=buy > sale,
                         absolute_quantity_gap=abs(buy-sale))
        group["chosen_" + (row["chosen"] or "none")] += 1
        group[row["decision"]] += 1
        for reason in ("buy_total_limited", "buyer_goods_limited", "seller_reward_limited", "sale_margin_rejected"):
            group[reason] += int(row[reason])

    for job in rows(folder, "dual_jobs"):
        if not direct or job["event"] != "accepted":
            continue
        key = tuple(job[k] for k in ("day", "npc", "source", "destination", "pid"))
        buy, sale, origin = direct[key]
        assert job["origin"] == origin and int(job["quantity"]) <= (sale if origin == "sale" else buy)
        label = "accepted_" + ("both" if buy and sale else ("sale_only" if sale else "buy_only"))
        by_day[int(job["day"]), "commission"][label] += 1

    for days in windows:
        end = 120 + days
        for stage in sorted({stage for day, stage in by_day if day <= end}):
            total = Counter()
            for (day, kind), counts in by_day.items():
                if kind == stage and day <= end:
                    total.update(counts)
            comparisons.append(dict(days=days, stage=stage, **total))
        surplus = defaultdict(Counter)
        for row in products:
            if int(row["day"]) == end and row["event"] != "CANCELLED" and row["side"] == "sell":
                surplus[row["city"]]["morning_sell_qty"] += int(row["desired"])
        closing = {r["city_id"]:r["closing_position"] for r in cities if int(r["day"]) == end}
        write(out / f"balances_and_surplus_{days}.csv",
              [dict(city=city, closing_private=position, **surplus[city]) for city, position in sorted(closing.items())])
    if comparisons:
        write(out / "candidate_summary.csv", comparisons)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("days", type=int)
    parser.add_argument("run", type=Path)
    parser.add_argument("--equal", type=Path)
    parser.add_argument("--analysis", type=Path)
    parser.add_argument("--master", type=Path, default=Path("data"))
    args = parser.parse_args()
    run = read_run(args.run, args.days)
    if args.equal:
        compare(run, read_run(args.equal, args.days), True)
    if args.analysis:
        started = perf_counter()
        args.analysis.mkdir(parents=True, exist_ok=True)
        analyze(run, args.master, args.analysis)
        if run["order_mode"] in ("purchase_v1", "dual_v1"):
            dual_diagnostics(run, args.analysis)
        (args.analysis / "elapsed.txt").write_text(f"{perf_counter()-started:.3f}\n")
    print("OK")
