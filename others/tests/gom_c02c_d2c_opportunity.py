"""Non-intervention, one-road trade estimates using recorded after-land states."""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

FINANCE_TOLERANCE = 1e-10


@dataclass(frozen=True)
class Road:
    src: str
    dst: str
    days: int
    fixed: float
    per_capacity: float
    sale_tax: float
    pilton: bool

    def cost(self, quantity, size):
        return self.fixed + self.per_capacity * quantity * size


def roads(header):
    cities = header["cities"]
    quotes = header.get("quotes")
    execution = header.get("execution")
    result = []
    for route in header["routes"]:
        for src, dst in ((route["from"], route["to"]), (route["to"], route["from"])):
            pilton = cities[src]["province"] == cities[dst]["province"] == "Pilton"
            days = route["days"]
            if quotes:
                row = quotes["roads"][src + "/" + dst]
                assert days == row["days"]
                assert math.isclose(row["travel_G"], quotes["travel_per_day"] * days * row["rank_multiplier"])
                tax = quotes["travel_tax_per_capacity"] * row["rank_multiplier"] * row["tax_multiplier"]
                fixed = row["travel_G"] + row["toll_G"]
                assert math.isclose(fixed + 30 * tax, row["cap30_G"])
                if "toll_on_depart" in quotes:
                    assert row["toll_G"] == (route["toll"] if quotes["toll_on_depart"] else 0)
                rank = min(10, max(1, cities[dst]["rank"]))
                if "rank_multipliers" in quotes:
                    assert row["rank_multiplier"] == quotes["rank_multipliers"][rank]
                sale = quotes["sale_tax"][dst]
                expected = min(.5, max(0, quotes["trade_tax"] * (1 + quotes["rank_tax_k"] * (cities[dst]["rank"] - 5))))
                assert math.isclose(sale, expected)
            else:
                rank = min(10, max(1, cities[dst]["rank"]))
                mult = execution["travel_rank_multiplier"][rank]
                fixed = execution["travel_G_per_day"] * days * mult + (route["toll"] if execution["route_toll_on_depart"] else 0)
                tax = execution["travel_tax_G_per_capacity"] * mult
                sale = min(.5, max(0, execution["trade_tax_rate"] * (1 + execution["trade_tax_rank_k"] * (cities[dst]["rank"] - 5))))
            result.append(Road(src, dst, days, fixed, tax, sale, pilton))
    return result


def snapshot(row):
    arriving = Counter()
    for item in row["arrivals"]:
        arriving[item["dst"], item["product"]] += item["qty"]
    acceptance = row.get("acceptance")
    if acceptance is None:
        acceptance = {c: {p: row["forecast"][c][p]["acceptance_target"] for p in items}
                      for c, items in row["market_final"].items()}
    permits = {}
    for city, markets in row["market_final"].items():
        cash = row["funds"][f"city_private/{city}/"]
        for pid, market in markets.items():
            limit = math.floor(max(0, acceptance[city][pid] - market["qty"] - arriving[city, pid]))
            permits[city, pid] = (market, limit, cash)
    actors = row.get("profit_actors")
    if actors is None:
        actors = [r for r in row["actors"] if r["role"] == "profit"]
    return permits, actors


def choose(ask, bid, stock, intake, balance, size, budget, road, threshold=0):
    if (bid - ask) / max(1, ask) < threshold or bid <= ask:
        return None, "price_or_margin"
    cap = 30 // size
    if cap == 0:
        return None, "capacity"
    offered = int(stock)
    if offered < 1:
        return None, "stock"
    if intake < 1:
        return None, "acceptance"
    affordable = math.floor((balance + FINANCE_TOLERANCE) / bid)
    if affordable < 1:
        return None, "city_funds"
    choices = [(q * (bid * (1 - road.sale_tax) - ask) - road.cost(q, size), q)
               for q in range(1, min(cap, offered, intake, affordable) + 1)
               if q * ask + road.cost(q, size) <= budget]
    if not choices:
        return None, "budget"
    profit, qty = max(choices)
    if profit <= 0:
        return None, "cost"
    return (qty, profit), "positive"


def realized(ask, expense, bought, arrival, tax):
    if arrival is None:
        return 0, bought, bought * ask, -bought * ask - expense, None
    market, intake, cash = arrival
    sold = min(bought, intake, math.floor((cash + FINANCE_TOLERANCE) / market["bid"]))
    cash_result = sold * market["bid"] * (1 - tax) - bought * ask - expense
    return sold, bought - sold, (bought - sold) * ask, cash_result, cash_result if sold == bought else None


def fixture():
    road = Road("a", "b", 1, 25, 0, .05, True)
    estimate, _ = choose(10, 15, 8, 8, 200, 1, 500, road)
    assert estimate == (8, 9)
    assert choose(10, 11, 8, 8, 200, 1, 500, road)[1] == "cost"
    assert choose(10, 15, 8, 8, 200, 31, 500, road)[1] == "capacity"
    assert choose(10, 15, 8, 0, 200, 1, 500, road)[1] == "acceptance"
    assert choose(10, 15, 8, 8, 4, 1, 500, road)[1] == "city_funds"
    assert choose(10, 15, 8, 8, 200, 1, 10, road)[1] == "budget"
    assert realized(10, 25, 8, ({"bid": 15}, 8, 200), .05) == (8, 0, 0, 9, 9)
    assert realized(10, 25, 8, ({"bid": 10}, 4, 50), .05) == (4, 4, 40, -67, None)
    assert realized(10, 25, 8, None, .05) == (0, 8, 80, -105, None)


FIELDS = ("day region comparison src dst product arrival_day qty ask departure_bid cost"
          " expected_G expected_G_per_day arrival_status sold unsold unsold_cost_G cash_G complete_G").split()


class Analysis:
    def __init__(self, header, writer, days):
        assert header["source_kind"] == "land_trial" and header["level"] != "off"
        self.roads = roads(header)
        self.products = tuple((pid, row["size"]) for pid, row in header["products"].items())
        self.cities = header["cities"]
        self.lookback = max(road.days for road in self.roads)
        self.end = header["settings"]["start_day"] + days
        self.states = {}
        self.pending = defaultdict(list)
        self.summary = defaultdict(Counter)
        self.last_positive = {}
        self.can_repeat = Counter()
        self.positive_days = defaultdict(set)
        self.writer = writer

    def arrivals(self, day, markets):
        for group, item, road in self.pending.pop(day, []):
            target = markets.get((road.dst, item["product"]))
            sold, unsold, basis, cash, complete = realized(item["ask"], item["cost"], item["qty"], target, road.sale_tax)
            item.update(arrival_status="market" if target else "unregistered", sold=sold, unsold=unsold,
                        unsold_cost_G=basis, cash_G=cash, complete_G=complete)
            counts = self.summary[group]
            counts["arrival_observed"] += 1
            counts["arrival_unregistered"] += target is None
            counts["complete"] += unsold == 0
            counts["unsold_candidates"] += unsold > 0
            counts["positive_cash"] += cash > 0
            counts["best_cash_G_per_day"] = max(counts["best_cash_G_per_day"], cash / road.days)
            if self.writer:
                self.writer.writerow(item)

    def record(self, day, road, pid, size, kind, current, target, bid, budget, threshold=0):
        ask = current[0]["ask"]
        estimate, reason = choose(ask, bid, current[0]["qty"], target[1], target[2], size, budget, road, threshold)
        groups = ("national", "Pilton") if road.pilton else ("national",)
        for region in groups:
            group = region + "/" + kind
            counts = self.summary[group]
            counts[reason] += 1
            if estimate is None:
                continue
            qty, profit = estimate
            key = group, road.src, road.dst, pid
            last_day, streak = self.last_positive.get(key, (None, 0))
            streak = streak + 1 if last_day == day - 1 else 1
            self.last_positive[key] = day, streak
            self.can_repeat[key] += 1
            counts["max_streak_days"] = max(counts["max_streak_days"], streak)
            counts["best_expected_G_per_day"] = max(counts["best_expected_G_per_day"], profit / road.days)
            self.positive_days[group].add(day)
            arrival_day = day + road.days
            item = dict(day=day, region=region, comparison=kind, src=road.src, dst=road.dst, product=pid,
                        arrival_day=arrival_day, qty=qty, ask=ask, departure_bid=bid,
                        cost=road.cost(qty, size), expected_G=profit, expected_G_per_day=profit / road.days)
            if arrival_day <= self.end:
                self.pending[arrival_day].append((group, item, road))
            else:
                counts["arrival_outside_trace"] += 1
                if self.writer:
                    self.writer.writerow(dict(item, arrival_status="unobserved"))

    def day(self, row):
        date = row["day"]
        markets, actors = snapshot(row)
        self.arrivals(date, markets)
        self.states[date] = markets
        self.states.pop(date - self.lookback - 1, None)
        for road in self.roads:
            past = self.states.get(date - road.days, {})
            here = [actor for actor in actors if not actor["enroute"] and actor["city"] == road.src]
            eligible = [actor for actor in here if not actor["province_lock"]
                        or actor["home_province"] == self.cities[road.dst]["province"]]
            regions = ("national", "Pilton") if road.pilton else ("national",)
            for pid, size in self.products:
                current, target = markets.get((road.src, pid)), markets.get((road.dst, pid))
                remembered = past.get((road.dst, pid))
                for region in regions:
                    for kind in ("current_500", "delayed_500", "npc_200"):
                        self.summary[region + "/" + kind]["pair_days"] += 1
                    if not current or not target:
                        for kind in ("current_500", "delayed_500", "npc_200"):
                            self.summary[region + "/" + kind]["unregistered"] += 1
                    elif not remembered:
                        self.summary[region + "/delayed_500"]["unknown_price"] += 1
                    if current and target and not eligible:
                        self.summary[region + "/npc_200"]["region" if here else "no_stationary_actor"] += 1
                if not current or not target:
                    continue
                self.record(date, road, pid, size, "current_500", current, target, target[0]["bid"], 500)
                if remembered:
                    self.record(date, road, pid, size, "delayed_500", current, target, remembered[0]["bid"], 500)
                if eligible:
                    threshold = min(.02 + .08 * actor["greedy"] for actor in eligible)
                    self.record(date, road, pid, size, "npc_200", current, target, target[0]["bid"], 200, threshold)

    def result(self):
        assert not self.pending
        for group, counts in self.summary.items():
            frequencies = [n for key, n in self.can_repeat.items() if key[0] == group]
            counts["positive_calendar_days"] = len(self.positive_days[group])
            counts["repeated_routes_products"] = sum(n > 1 for n in frequencies)
            counts["max_positive_days_same_pair"] = max(frequencies, default=0)
        return dict(self.summary)


def analyze(path, details=None, days=None):
    with path.open(encoding="utf-8") as stream:
        header = json.loads(next(stream))
        writer = csv.DictWriter(details, fieldnames=FIELDS) if details else None
        if writer:
            writer.writeheader()
        recorded_days = header["days"]
        days = recorded_days if days is None else days
        if not 1 <= days <= recorded_days:
            raise ValueError("analysis window is outside the source trace")
        analysis = Analysis(header, writer, days)
        for day in range(header["settings"]["start_day"] + 1, analysis.end + 1):
            row = json.loads(next(stream))
            assert row["phase"] == "after_land_commit" and row["day"] == day
            analysis.day(row)
        if days == recorded_days:
            assert "final" in json.loads(next(stream))
            assert next(stream, None) is None
    return analysis.result()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, nargs="?")
    parser.add_argument("--details", type=Path)
    parser.add_argument("--days", type=int, help="limit analysis and arrival visibility to this prefix")
    args = parser.parse_args()
    fixture()
    if args.source:
        if args.details:
            if args.details.resolve() == args.source.resolve() or (
                    args.details.exists() and args.details.samefile(args.source)):
                parser.error("--details must differ from the source trace")
            with args.details.open("x", newline="", encoding="utf-8") as output:
                result = analyze(args.source, output, args.days)
        else:
            result = analyze(args.source, days=args.days)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print("Opportunity fixtures OK")


if __name__ == "__main__":
    main()
