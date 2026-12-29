"""PR #121 Trade Value Diagnostic Analyzer (U0-U3).

Pure Python 3 standard library. Read-only over reused #117/#119 F1 & F2 originals.
Does NOT invoke Godot, modify game code, masters, prices, travel costs, Lab, or existing audits.

Usage (from repository root; python -O is rejected):
  python3 -B others/tests/gom_c02c_trade_value_check.py --self-test
  python3 -B others/tests/gom_c02c_trade_value_check.py --run <handoff_extracted_dir> <out_dir> [--products-119 <path>]
"""

from __future__ import annotations

import csv
import hashlib
import heapq
import json
import math
import sys
from collections import Counter, defaultdict, deque
from pathlib import Path

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

TESTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = TESTS_DIR.parent.parent

ABS_TOL = 1e-6

# Fixed handoff originals (#117 / #119)
FIXED_HANDOFF_FILES = {
    "F1": {
        "jsonl": ("F1/F1.jsonl", 157227500, "7fa08d7f231b0ec0d374236ffd423d8e10904fd3c21ca57d807896b30f056897"),
        "log": ("F1/F1.log", 1169, "b2f7fd7860c6fef91bbbb86f8577e2c47bb4c8c9b3d08291222d14321acb3539"),
        "target_code_sha": "08a7264cd7a4fb3d27e9bf8fe197c430b9f52778",
        "capacity_mode": None,
    },
    "F2": {
        "jsonl": ("F2/F2.jsonl", 160825964, "1ca6c4bfa33015b144a38b712ae110c3961ff2c1e709b91162b5f7f68b0dc5d0"),
        "log": ("F2/F2.log", 1169, "669ab5229268ab67dcf7c1c79dd6eb47f40dcb5a12fae3c789268f1bfaca7ee2"),
        "target_code_sha": "46a5e68b837b3c8a810c0a371c49ca6866974086",
        "capacity_mode": "product",
    },
}
EXPECTED_SEED = 40401
EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
EXPECTED_MASTER = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
EXPECTED_GOODS_SHA = "f5c877f0d32aaf670cefd294c5fed5c30a728b1b39ee1c0f1a5a1f97078ae1d9"
EXPECTED_ROAD_SHA = "ebdc2212f45b87a5801b4df5a85c4a01e6a8617e8b8e200e658596fc125c18e1"
EXPECTED_RNG = 197902706

# Exact MR-4 cost constants from scripts/regional_price_routes.gd
DEFAULT_COSTS = {
    "travel_per_day": 2.0,
    "tax_per_capacity": 0.05,
    "pay_toll": True,
    "sale_tax": 0.03,
    "rank_tax_k": 0.02,
    "rank_multipliers": [0.0, 0.85, 0.90, 0.95, 1.0, 1.05, 1.10, 1.15, 1.20, 1.25, 1.30],
}

# Player provisional benchmarks from PR #121 spec
START_CITY = "RE0001"
INIT_CASH = 500.0
CARGO_CAP = 40
TARGET_PROFIT_30D = 200.0
TARGET_DAILY = TARGET_PROFIT_30D / 30.0
PILTON_CITIES = frozenset(f"RE{i:04d}" for i in range(1, 8))

# #119 F2 120-179 stalled 17 goods (F:6 + B+F:11) + 3 controls (塩, ワイン, 丸太)
STALLED_17_PIDS = (
    "PR002", "PR004", "PR005", "PR018", "PR020", "PR021", "PR023", "PR028",
    "PR030", "PR031", "PR044", "PR046", "PR047", "PR060", "PR065", "PR071", "PR076",
)
CONTROL_3_PIDS = ("PR006", "PR015", "PR001")
TRACKED_20_PIDS = STALLED_17_PIDS + CONTROL_3_PIDS


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _r4(v: float | int | str | None) -> float | int | str:
    if v is None:
        return "NA"
    if isinstance(v, str):
        return v
    if isinstance(v, bool):
        return int(v)
    if isinstance(v, float):
        if not math.isfinite(v):
            return "NA"
        return round(v, 4)
    return v


def _save_csv(path: Path, rows: list[dict]) -> None:
    fieldnames = list(dict.fromkeys(k for row in rows for k in row))
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames, lineterminator="\n", restval="NA")
        w.writeheader()
        w.writerows(rows)


def _clamp(x: float, lo: float, hi: float) -> float:
    return max(lo, min(hi, x))


class TradeNetwork:
    """Exact MR-4 cost & shortest-days-then-cheapest-then-ID path calculator."""

    def __init__(self, cities: dict[str, dict], roads: list[dict], costs: dict | None = None):
        self.cities = cities
        self.costs = costs or DEFAULT_COSTS
        self.adj: dict[str, list[dict]] = defaultdict(list)
        for row in roads:
            rid = row["route_id"]
            u, v = row["from"], row["to"]
            days = int(row["days"])
            toll = float(row["toll"])
            _check(days > 0 and u != v and u in cities and v in cities, f"invalid road: {row}")
            self.adj[u].append({"route_id": rid, "dest": v, "days": days, "toll": toll})
            self.adj[v].append({"route_id": rid, "dest": u, "days": days, "toll": toll})
        for u in self.adj:
            self.adj[u].sort(key=lambda e: (e["route_id"], e["dest"]))
        self._path_cache: dict[tuple, dict | None] = {}

    def rank(self, city: str) -> int:
        return int(self.cities[city]["rank"])

    def rank_mult(self, city: str) -> float:
        return float(self.costs["rank_multipliers"][self.rank(city)])

    def sale_tax(self, city: str) -> float:
        r = self.rank(city)
        base = _clamp(float(self.costs["sale_tax"]), 0.0, 0.5)
        return _clamp(base * (1.0 + float(self.costs["rank_tax_k"]) * (r - 5)), 0.0, 0.5)

    def edge_cost(self, edge: dict, used: float, tax_factor: float = 1.0) -> dict:
        rm = self.rank_mult(edge["dest"])
        travel = float(self.costs["travel_per_day"]) * edge["days"] * rm
        tax = float(self.costs["tax_per_capacity"]) * used * rm * tax_factor
        toll = float(edge["toll"]) if self.costs["pay_toll"] else 0.0
        return {
            "days": edge["days"],
            "travel": travel,
            "tax": tax,
            "toll": toll,
            "total": travel + tax + toll,
        }

    def shortest_path(
        self,
        origin: str,
        dest: str,
        used: float,
        closed_edges: frozenset[str] = frozenset(),
        allowed_cities: frozenset[str] | None = None,
    ) -> dict | None:
        """Dijkstra minimizing (days, total_cost, stable_tie_key)."""
        if origin == dest:
            return {"days": 0, "travel": 0.0, "tax": 0.0, "toll": 0.0, "total": 0.0, "routes": (), "cities": (origin,), "hops": 0}
        if allowed_cities is not None and (origin not in allowed_cities or dest not in allowed_cities):
            return None
        ck = (origin, dest, round(float(used), 6), closed_edges, allowed_cities)
        if ck in self._path_cache:
            return self._path_cache[ck]

        # Priority queue key: (days, total_cost, tie_str)
        pq = [(0, 0.0, "", origin, 0.0, 0.0, 0.0, (), (origin,))]
        best: dict[str, tuple[int, float, str]] = {origin: (0, 0.0, "")}
        ans = None
        while pq:
            days, tot, tie, u, tr, tx, tl, rts, cts = heapq.heappop(pq)
            if (days, tot, tie) != best.get(u):
                continue
            if u == dest:
                ans = {
                    "days": days,
                    "travel": tr,
                    "tax": tx,
                    "toll": tl,
                    "total": tot,
                    "routes": rts,
                    "cities": cts,
                    "hops": len(rts),
                }
                break
            for e in self.adj[u]:
                if e["route_id"] in closed_edges:
                    continue
                v = e["dest"]
                if allowed_cities is not None and v not in allowed_cities:
                    continue
                ec = self.edge_cost(e, used, 1.0)
                nd = days + ec["days"]
                nt = tot + ec["total"]
                ntie = tie + "/" + e["route_id"] + "/" + v
                key = (nd, nt, ntie)
                prev = best.get(v)
                if prev is None or (nd < prev[0]) or (nd == prev[0] and nt + 1e-10 < prev[1]) or (nd == prev[0] and abs(nt - prev[1]) <= 1e-10 and ntie < prev[2]):
                    best[v] = key
                    heapq.heappush(pq, (nd, nt, ntie, v, tr + ec["travel"], tx + ec["tax"], tl + ec["toll"], rts + (e["route_id"],), cts + (v,)))
        self._path_cache[ck] = ans
        return ans


def load_masters(root: Path) -> tuple[dict[str, dict], TradeNetwork]:
    with (root / "data/economy_v1/products.csv").open(encoding="utf-8-sig") as f:
        prod_rows = list(csv.DictReader(f))
    _check(len(prod_rows) == 93, f"expected 93 products, got {len(prod_rows)}")
    products = {}
    for r in prod_rows:
        pid = r["product_id"]
        _check(pid not in products, f"dup pid: {pid}")
        products[pid] = {
            "pid": pid,
            "name": r["name"],
            "size": int(r["carry_size"]) if r["carry_size"].strip() else None,
            "initial_flow": r["initial_flow"],
            "logistics_class": r["logistics_class"],
            "base_price": float(r["base_price"]),
        }

    with (root / "data/economy_v1/cities.csv").open(encoding="utf-8-sig") as f:
        cities = {}
        for r in csv.DictReader(f):
            cities[r["city_id"]] = {
                "city_id": r["city_id"],
                "name": r["name"],
                "province": r["province"],
                "rank": int(r["legacy_rank"]),
            }
    _check(len(cities) == 24, f"expected 24 cities, got {len(cities)}")

    with (root / "data/routes.csv").open(encoding="utf-8-sig") as f:
        roads = list(csv.DictReader(f))
    net = TradeNetwork(cities, roads)
    return products, net


def verify_u0(handoff_dir: Path) -> dict[str, dict]:
    sums_path = handoff_dir / "SHA256SUMS"
    _check(sums_path.is_file(), f"missing SHA256SUMS in {handoff_dir}")
    sums = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        sha, rel = line.split()
        tp = handoff_dir / rel
        _check(tp.is_file() and not tp.is_symlink(), f"missing/invalid handoff file: {tp}")
        got = _sha256_file(tp)
        _check(got == sha, f"SHA256SUMS mismatch for {rel}: {got} != {sha}")
        sums[rel] = got

    out = {}
    for label, spec in FIXED_HANDOFF_FILES.items():
        jr, jsz, jsha = spec["jsonl"]
        lr, lsz, lsha = spec["log"]
        jp, lp = handoff_dir / jr, handoff_dir / lr
        _check(jp.stat().st_size == jsz and sums.get(jr) == jsha, f"{label} JSONL fixed check failed")
        _check(lp.stat().st_size == lsz and sums.get(lr) == lsha, f"{label} log fixed check failed")
        log_txt = lp.read_text(encoding="utf-8")
        _check("ERROR" not in log_txt and "SCRIPT ERROR" not in log_txt and "autonomy PASS 179" in log_txt, f"{label} log check failed")
        out[label] = {"jsonl": jp, "log": lp, "sha256": jsha, "bytes": jsz}
    return out


def wallet_group(purpose: str) -> str:
    return "public" if purpose == "public" else "private"


def parse_book(snapshot: dict, products: dict[str, dict]) -> tuple[dict, dict]:
    """Return (sells_by_city_pid, buys_by_city_pid).

    sells_by_city_pid[(city, pid)] = {"qty": int, "price": float, "key": str}
    buys_by_city_pid[(city, pid)]  = list of {"purpose": str, "qty": int, "price": float, "key": str} sorted by (-price, key)
    """
    book = snapshot.get("book") or {}
    stock = snapshot.get("stock") or {}
    sells: dict[tuple[str, str], dict] = {}
    buys: dict[tuple[str, str], list[dict]] = defaultdict(list)

    for key, val in book.items():
        city, purpose, pid, side = key.split("/")
        if pid not in products or products[pid]["size"] is None or not val:
            continue
        qty = int(val[1])
        price = float(val[2])
        if qty <= 0 or not math.isfinite(price) or price <= 0.0:
            continue
        if side == "sell" and purpose == "free":
            st = (stock.get(city) or {}).get(pid)
            if st is None:
                sellable = 0
            else:
                surplus = max(0.0, float(st[0]) - float(st[2]))
                sellable = min(qty, int(math.floor(surplus + 1e-9)))
            if sellable > 0:
                sells[(city, pid)] = {"qty": sellable, "order_qty": qty, "price": price, "key": key}
        elif side == "buy":
            buys[(city, pid)].append({"purpose": purpose, "qty": qty, "price": price, "key": key})

    for k in buys:
        buys[k].sort(key=lambda b: (-b["price"], b["key"]))
    return sells, buys


def get_wallets(snapshot: dict, dest: str, *, allow_missing: bool = False) -> dict[str, float]:
    funds = snapshot.get("funds")
    if not isinstance(funds, dict):
        if allow_missing:
            return {"private": math.nan, "public": math.nan}
        raise AssertionError(f"missing funds dict for dest={dest}")
    out = {}
    for wg in ("private", "public"):
        m = funds.get(wg)
        if not isinstance(m, dict) or dest not in m or m[dest] is None:
            if allow_missing:
                out[wg] = math.nan
                continue
            raise AssertionError(f"missing {wg} wallet balance for dest={dest}")
        val = float(m[dest])
        _check(math.isfinite(val) and val >= -1e-9, f"invalid {wg} wallet for {dest}: {val}")
        out[wg] = max(0.0, val)
    return out


def eval_sale_revenue(
    buy_orders: list[dict],
    qty: int,
    sale_tax_rate: float,
    wallets: dict[str, float],
    used_buy_qty: dict[str, int] | None = None,
    *,
    mutate_wallets: bool = False,
) -> tuple[int, float, float, float, list[tuple[str, int, float]]]:
    """Sell up to qty units against ordered buy_orders respecting shared buyer wallets (tax-included gross).

    Returns (filled_qty, gross, tax, net_rev, fills[(key, q, price)]).
    Missing/NaN wallet balances are rejected instead of being treated as unlimited.
    """
    rem = int(qty)
    gross = 0.0
    fills: list[tuple[str, int, float]] = []
    w_rem = wallets if mutate_wallets else {"private": wallets["private"], "public": wallets["public"]}
    for b in buy_orders:
        if rem <= 0:
            break
        already = (used_buy_qty or {}).get(b["key"], 0)
        avail = b["qty"] - already
        if avail <= 0:
            continue
        wg = wallet_group(b["purpose"])
        w_val = w_rem.get(wg)
        _check(w_val is not None and math.isfinite(w_val), f"unobserved/non-finite {wg} wallet balance")
        price = b["price"]
        max_by_wallet = int(math.floor((w_val + 1e-9) / price))
        take = min(rem, avail, max_by_wallet)
        if take <= 0:
            continue
        g = take * price
        gross += g
        w_rem[wg] = max(0.0, w_val - g)
        rem -= take
        fills.append((b["key"], take, price))
    filled = int(qty) - rem
    tax = gross * sale_tax_rate
    return filled, gross, tax, gross - tax, fills


def eval_single_item_trip(
    net: TradeNetwork,
    products: dict[str, dict],
    src: str,
    dest: str,
    pid: str,
    sell_info: dict,
    buy_orders: list[dict],
    wallets: dict[str, float],
    cash: float,
    cap: int,
    closed_edges: frozenset[str] = frozenset(),
    allowed_cities: frozenset[str] | None = None,
    used_buy_qty: dict[str, int] | None = None,
) -> dict:
    """Evaluate 1-unit, max-feasible, and profit-maximizing single-item one-way trip (and empty return)."""
    size = products[pid]["size"]
    ask = sell_info["price"]
    tax_rate = net.sale_tax(dest)
    max_by_cap = cap // size
    max_by_sell = sell_info["qty"]
    max_by_buy = sum(max(0, b["qty"] - (used_buy_qty or {}).get(b["key"], 0)) for b in buy_orders)
    upper = min(max_by_cap, max_by_sell, max_by_buy)

    empty_ret_path = net.shortest_path(dest, src, 0.0, closed_edges, allowed_cities)
    base_path = net.shortest_path(src, dest, float(size), closed_edges, allowed_cities)
    if base_path is None or upper <= 0:
        return {"feasible": False}

    def calc_q(q: int) -> dict | None:
        used = q * size
        p = net.shortest_path(src, dest, float(used), closed_edges, allowed_cities)
        if p is None:
            return None
        buy_total = q * ask
        cost = p["total"]
        if buy_total + cost > cash + 1e-9:
            return None
        filled, gross, stax, net_rev, fills = eval_sale_revenue(buy_orders, q, tax_rate, wallets, used_buy_qty)
        if filled < q:
            return None
        profit = net_rev - buy_total - cost
        rt_cost = empty_ret_path["total"] if empty_ret_path is not None else math.inf
        rt_days = p["days"] + (empty_ret_path["days"] if empty_ret_path is not None else 0)
        return {
            "qty": q,
            "used": used,
            "days": p["days"],
            "hops": p["hops"],
            "routes": p["routes"],
            "cities": p["cities"],
            "buy_total": buy_total,
            "travel_cost": cost,
            "travel_part": p["travel"],
            "cargo_tax_part": p["tax"],
            "toll_part": p["toll"],
            "gross_rev": gross,
            "avg_sell_price": gross / q,
            "sale_tax_rate": tax_rate,
            "sale_tax": stax,
            "net_rev": net_rev,
            "net_profit": profit,
            "profit_per_day": profit / p["days"],
            "rt_empty_cost": rt_cost,
            "rt_days": rt_days,
            "rt_profit": profit - rt_cost if math.isfinite(rt_cost) else None,
            "fills": fills,
        }

    q1 = calc_q(1)
    q_best = None
    q_max = None
    for q in range(1, upper + 1):
        res = calc_q(q)
        if res is None:
            break
        q_max = res
        if q_best is None or res["net_profit"] > q_best["net_profit"] + 1e-9:
            q_best = res

    if q_max is None:
        return {"feasible": False}

    # Binding constraint at q_max
    if q_max["qty"] == max_by_cap:
        bind = "capacity"
    elif q_max["qty"] == max_by_sell:
        bind = "sell_rem"
    elif q_max["qty"] == max_by_buy:
        bind = "buy_rem"
    else:
        nxt = q_max["qty"] + 1
        p_nxt = net.shortest_path(src, dest, float(nxt * size), closed_edges, allowed_cities)
        if p_nxt is not None and nxt * ask + p_nxt["total"] > cash + 1e-9:
            bind = "cash_500"
        else:
            bind = "buyer_wallet"

    # Reverse-calc required sell price (uniform unit price) for breakeven & 200G/30d target
    qb = q_best
    denom = qb["qty"] * (1.0 - tax_rate)
    breakeven_p = (qb["buy_total"] + qb["travel_cost"]) / denom
    target_p = (qb["buy_total"] + qb["travel_cost"] + TARGET_DAILY * qb["days"]) / denom

    return {
        "feasible": True,
        "q1": q1,
        "q_max": q_max,
        "q_best": qb,
        "bind_at_max": bind,
        "cap_unused_at_max": cap - q_max["used"],
        "breakeven_sell_price": breakeven_p,
        "target_sell_price": target_p,
        "target_price_gap": target_p - qb["avg_sell_price"],
        "target_daily_req": TARGET_DAILY * qb["days"],
    }


def eval_mixed_load_same_od(
    net: TradeNetwork,
    products: dict[str, dict],
    src: str,
    dest: str,
    sells: dict,
    buys: dict,
    wallets: dict[str, float],
    cash: float,
    cap: int,
    closed_edges: frozenset[str] = frozenset(),
    allowed_cities: frozenset[str] | None = None,
    candidate_pids: list[str] | None = None,
    existing_used: int = 0,
) -> dict | None:
    """Deterministic greedy mixed-cargo planner for a single (src, dest) charging fixed travel+toll ONCE.

    Accounts for existing carried cargo (`existing_used`) in total travel cost & cargo tax,
    and also evaluates every single-item option so it never does worse than the best single item.
    """
    _check(existing_used >= 0 and cap >= 0, f"invalid existing_used/cap: {existing_used}/{cap}")
    p_base = net.shortest_path(src, dest, float(existing_used), closed_edges, allowed_cities)
    if p_base is None:
        return None
    tax_rate = net.sale_tax(dest)
    pids = candidate_pids if candidate_pids is not None else sorted(p for p in products if products[p]["size"] is not None)

    w_rem = {"private": wallets["private"], "public": wallets["public"]}
    used_buy_qty: dict[str, int] = defaultdict(int)
    used_sell_qty: dict[str, int] = defaultdict(int)
    cargo: Counter = Counter()
    item_buy_cost: dict[str, float] = defaultdict(float)
    item_rev_after_tax: dict[str, float] = defaultdict(float)
    item_fills: list[tuple[str, str, int, float]] = []

    used_cap = 0
    total_buy = 0.0
    p_plus1 = net.shortest_path(src, dest, float(existing_used + 1), closed_edges, allowed_cities)
    unit_tax_per_cap = p_plus1["tax"] - p_base["tax"]

    while True:
        best_opt = None
        for pid in pids:
            si = sells.get((src, pid))
            bl = buys.get((dest, pid))
            if not si or not bl:
                continue
            sz = products[pid]["size"]
            if sz is None or used_cap + sz > cap:
                continue
            if used_sell_qty[pid] >= si["qty"]:
                continue
            ask = si["price"]
            new_total_used = existing_used + used_cap + sz
            p_cand = net.shortest_path(src, dest, float(new_total_used), closed_edges, allowed_cities)
            if p_cand is None:
                continue
            if total_buy + ask + p_cand["total"] > cash + 1e-9:
                continue
            chosen_b = None
            for b in bl:
                avail = b["qty"] - used_buy_qty[b["key"]]
                if avail <= 0:
                    continue
                wg = wallet_group(b["purpose"])
                w_val = w_rem.get(wg)
                _check(w_val is not None and math.isfinite(w_val), f"unobserved/non-finite {wg} wallet balance")
                if w_val + 1e-9 < b["price"]:
                    continue
                chosen_b = b
                break
            if chosen_b is None:
                continue
            net_rev_u = chosen_b["price"] * (1.0 - tax_rate)
            marg = net_rev_u - ask - sz * unit_tax_per_cap
            if marg <= 1e-9:
                continue
            score = (marg / sz, marg, pid)
            if best_opt is None or score > best_opt[0]:
                best_opt = (score, pid, sz, ask, chosen_b, net_rev_u)
        if best_opt is None:
            break
        _, pid, sz, ask, chosen_b, net_rev_u = best_opt
        wg = wallet_group(chosen_b["purpose"])
        w_rem[wg] = max(0.0, w_rem[wg] - chosen_b["price"])
        used_buy_qty[chosen_b["key"]] += 1
        used_sell_qty[pid] += 1
        cargo[pid] += 1
        used_cap += sz
        total_buy += ask
        item_buy_cost[pid] += ask
        item_rev_after_tax[pid] += net_rev_u
        item_fills.append((pid, chosen_b["key"], 1, chosen_b["price"]))

    best_res = None
    if cargo:
        p_actual = net.shortest_path(src, dest, float(existing_used + used_cap), closed_edges, allowed_cities)
        _check(p_actual is not None, "mixed actual path unexpectedly None")
        total_net_rev = sum(item_rev_after_tax.values())
        total_profit = total_net_rev - total_buy - p_actual["total"]
        if total_profit > 1e-9:
            per_item_contrib = {
                pid: item_rev_after_tax[pid] - item_buy_cost[pid] - cargo[pid] * products[pid]["size"] * unit_tax_per_cap
                for pid in cargo
            }
            best_res = {
                "src": src,
                "dest": dest,
                "days": p_actual["days"],
                "hops": p_actual["hops"],
                "routes": p_actual["routes"],
                "existing_used": existing_used,
                "used": used_cap,
                "total_used": existing_used + used_cap,
                "cargo": dict(cargo),
                "buy_total": total_buy,
                "travel_cost": p_actual["total"],
                "fixed_cost": p_actual["travel"] + p_actual["toll"],
                "cargo_tax": p_actual["tax"],
                "net_rev": total_net_rev,
                "net_profit": total_profit,
                "profit_per_day": total_profit / p_actual["days"],
                "per_item_contrib": per_item_contrib,
                "item_buy_cost": dict(item_buy_cost),
                "item_fills": item_fills,
                "buy_orders_used": dict(used_buy_qty),
                "is_single_fallback": False,
            }

    # Guarantee mixed result never underperforms best single-item option on the exact same (src, dest)
    for pid in pids:
        si = sells.get((src, pid))
        bl = buys.get((dest, pid))
        if not si or not bl or products[pid]["size"] is None:
            continue
        sz = products[pid]["size"]
        max_q = min(cap // sz, si["qty"], sum(b["qty"] for b in bl))
        if max_q <= 0:
            continue
        ask = si["price"]
        for q in range(1, max_q + 1):
            p_s = net.shortest_path(src, dest, float(existing_used + q * sz), closed_edges, allowed_cities)
            if p_s is None:
                break
            b_tot = q * ask
            if b_tot + p_s["total"] > cash + 1e-9:
                break
            filled, _gross, _stax, net_rev, fills = eval_sale_revenue(bl, q, tax_rate, wallets)
            if filled < q:
                break
            prof = net_rev - b_tot - p_s["total"]
            if prof > 1e-9 and (best_res is None or prof > best_res["net_profit"] + 1e-9):
                best_res = {
                    "src": src,
                    "dest": dest,
                    "days": p_s["days"],
                    "hops": p_s["hops"],
                    "routes": p_s["routes"],
                    "existing_used": existing_used,
                    "used": q * sz,
                    "total_used": existing_used + q * sz,
                    "cargo": {pid: q},
                    "buy_total": b_tot,
                    "travel_cost": p_s["total"],
                    "fixed_cost": p_s["travel"] + p_s["toll"],
                    "cargo_tax": p_s["tax"],
                    "net_rev": net_rev,
                    "net_profit": prof,
                    "profit_per_day": prof / p_s["days"],
                    "per_item_contrib": {pid: net_rev - b_tot - q * sz * unit_tax_per_cap},
                    "item_buy_cost": {pid: b_tot},
                    "item_fills": [(pid, fk, fq, fp) for fk, fq, fp in fills],
                    "buy_orders_used": {fk: fq for fk, fq, _ in fills},
                    "is_single_fallback": True,
                }
    return best_res


def run_pilton_itinerary(
    label: str,
    snapshots: dict[int, dict],
    products: dict[str, dict],
    net: TradeNetwork,
    start_day: int = 119,
    end_day: int = 149,
) -> tuple[list[dict], dict]:
    """Single deterministic merchant in Pilton sphere (RE0001..RE0007), start cash=500, cap=40.

    Optimistic fixed-market reference (knows full Pilton-sphere day-end book; non-reactive).
    """
    cur_city = START_CITY
    cash = INIT_CASH
    # FIFO lots per pid: deque of [qty, unit_cost]
    lots: dict[str, deque] = defaultdict(deque)
    total_realized_profit = 0.0
    total_travel_cost = 0.0
    total_sale_tax = 0.0
    log_rows: list[dict] = []
    min_cash = cash

    def used_cap() -> int:
        return sum(sum(q for q, _ in dq) * products[pid]["size"] for pid, dq in lots.items())

    def cargo_fifo_cost() -> float:
        return sum(q * c for dq in lots.values() for q, c in dq)

    def sell_carried_here(day: int, city: str, snap: dict, used_buy_qty: dict[str, int]) -> float:
        nonlocal cash, total_realized_profit, total_sale_tax
        _, buys = parse_book(snap, products)
        wallets = get_wallets(snap, city)
        tax_rate = net.sale_tax(city)
        day_profit = 0.0
        for pid in sorted(list(lots.keys())):
            dq = lots[pid]
            held = sum(q for q, _ in dq)
            if held <= 0:
                continue
            bl = buys.get((city, pid))
            if not bl:
                continue
            filled, gross, stax, net_rev, fills = eval_sale_revenue(
                bl, held, tax_rate, wallets, used_buy_qty, mutate_wallets=True,
            )
            if filled <= 0:
                continue
            for key, q, _p in fills:
                used_buy_qty[key] += q
            # Pop FIFO cost
            rem = filled
            sold_cost = 0.0
            while rem > 0:
                lq, lc = dq[0]
                take = min(rem, lq)
                sold_cost += take * lc
                if take == lq:
                    dq.popleft()
                else:
                    dq[0][0] -= take
                rem -= take
            if not dq:
                del lots[pid]
            cash += net_rev
            total_sale_tax += stax
            prof = net_rev - sold_cost
            total_realized_profit += prof
            day_profit += prof
            log_rows.append({
                "label": label, "day": day, "action": "sell",
                "from_city": city, "to_city": city, "days": 0,
                "cargo_summary": f"{pid}:{filled}",
                "buy_cost": _r4(sold_cost), "travel_cost": 0.0,
                "sale_rev_net": _r4(net_rev), "sale_tax": _r4(stax),
                "realized_profit": _r4(prof),
                "cash_end": _r4(cash),
                "cargo_fifo_cost_end": _r4(cargo_fifo_cost()),
                "used_cap_end": used_cap(),
            })
        return day_profit

    day = start_day
    while day <= end_day:
        snap = snapshots[day]
        closed = frozenset(snap.get("blocked_edges") or [])
        used_buy_qty: dict[str, int] = defaultdict(int)

        # 1) Sell any carried FIFO cargo at current city first
        sell_carried_here(day, cur_city, snap, used_buy_qty)
        if day >= end_day:
            break

        # 2) Choose best profitable loaded trip (direct from cur_city OR empty hop + loaded trip)
        sells, buys = parse_book(snap, products)
        cur_used = used_cap()
        rem_cap = CARGO_CAP - cur_used
        best_plan = None

        # 2a) Loaded departures directly from cur_city (charging travel/tax on existing + new cargo!)
        for dest in sorted(PILTON_CITIES):
            if dest == cur_city:
                continue
            wallets = get_wallets(snap, dest)
            mx = eval_mixed_load_same_od(
                net, products, cur_city, dest, sells, buys, wallets, cash, rem_cap,
                closed_edges=closed, allowed_cities=PILTON_CITIES,
                existing_used=cur_used,
            )
            if mx is None or day + mx["days"] > end_day:
                continue
            score = (mx["profit_per_day"], mx["net_profit"], cur_city, dest)
            if best_plan is None or score > best_plan[0]:
                best_plan = (score, "loaded", None, mx)

        # 2b) Only if no profitable direct departure, consider 1 empty reposition hop -> best loaded trip
        if best_plan is None and rem_cap == CARGO_CAP:
            for mid in sorted(PILTON_CITIES):
                if mid == cur_city:
                    continue
                ep = net.shortest_path(cur_city, mid, 0.0, closed, PILTON_CITIES)
                if ep is None or ep["total"] > cash + 1e-9 or day + ep["days"] >= end_day:
                    continue
                for dest in sorted(PILTON_CITIES):
                    if dest == mid:
                        continue
                    wallets = get_wallets(snap, dest)
                    mx = eval_mixed_load_same_od(
                        net, products, mid, dest, sells, buys, wallets, cash - ep["total"], CARGO_CAP,
                        closed_edges=closed, allowed_cities=PILTON_CITIES,
                    )
                    if mx is None or day + ep["days"] + mx["days"] > end_day:
                        continue
                    tot_prof = mx["net_profit"] - ep["total"]
                    if tot_prof <= 1e-9:
                        continue
                    tot_days = ep["days"] + mx["days"]
                    score = (tot_prof / tot_days, tot_prof, mid, dest)
                    if best_plan is None or score > best_plan[0]:
                        best_plan = (score, "empty_then_load", (mid, ep), mx)

        if best_plan is None:
            # Wait 1 day
            log_rows.append({
                "label": label, "day": day, "action": "wait",
                "from_city": cur_city, "to_city": cur_city, "days": 1,
                "cargo_summary": "none", "buy_cost": 0.0, "travel_cost": 0.0,
                "sale_rev_net": 0.0, "sale_tax": 0.0, "realized_profit": 0.0,
                "cash_end": _r4(cash),
                "cargo_fifo_cost_end": _r4(cargo_fifo_cost()),
                "used_cap_end": used_cap(),
            })
            day += 1
            continue

        _, mode, empty_info, mx = best_plan
        if mode == "empty_then_load":
            mid, ep = empty_info
            cash -= ep["total"]
            total_travel_cost += ep["total"]
            # Empty reposition travel cost is a realized period expense (no cargo)
            total_realized_profit -= ep["total"]
            min_cash = min(min_cash, cash)
            log_rows.append({
                "label": label, "day": day, "action": "move_empty",
                "from_city": cur_city, "to_city": mid, "days": ep["days"],
                "cargo_summary": "empty", "buy_cost": 0.0, "travel_cost": _r4(ep["total"]),
                "sale_rev_net": 0.0, "sale_tax": 0.0, "realized_profit": _r4(-ep["total"]),
                "cash_end": _r4(cash),
                "cargo_fifo_cost_end": _r4(cargo_fifo_cost()),
                "used_cap_end": used_cap(),
            })
            cur_city = mid
            day += ep["days"]
            # Refresh book at arrival day before purchasing at mid (no stale purchase!)
            continue

        # Execute purchase + loaded departure at current day
        buy_cost = mx["buy_total"]
        t_cost = mx["travel_cost"]
        _check(cash + 1e-9 >= buy_cost + t_cost, f"{label} day {day}: insufficient cash")
        cash -= (buy_cost + t_cost)
        total_travel_cost += t_cost
        # Loaded trip travel cost is charged as period expense (consistent with cash_diff + cargo_fifo == realized_profit)
        total_realized_profit -= t_cost
        min_cash = min(min_cash, cash)
        for pid, q in sorted(mx["cargo"].items()):
            unit_c = mx["item_buy_cost"][pid] / q
            lots[pid].append([q, unit_c])
        summary_s = "|".join(f"{pid}:{q}" for pid, q in sorted(mx["cargo"].items()))
        log_rows.append({
            "label": label, "day": day, "action": "buy_depart",
            "from_city": cur_city, "to_city": mx["dest"], "days": mx["days"],
            "cargo_summary": summary_s,
            "buy_cost": _r4(buy_cost), "travel_cost": _r4(t_cost),
            "sale_rev_net": 0.0, "sale_tax": 0.0, "realized_profit": _r4(-t_cost),
            "cash_end": _r4(cash),
            "cargo_fifo_cost_end": _r4(cargo_fifo_cost()),
            "used_cap_end": used_cap(),
        })
        cur_city = mx["dest"]
        day += mx["days"]

    end_fifo = cargo_fifo_cost()
    cash_diff = cash - INIT_CASH
    recon_res = abs((cash_diff + end_fifo) - total_realized_profit)
    _check(min_cash >= -1e-9, f"{label}: negative cash in itinerary: {min_cash}")
    _check(recon_res < ABS_TOL, f"{label}: itinerary reconciliation residual {recon_res}")

    meta = {
        "label": label,
        "start_day": start_day,
        "end_day": end_day,
        "end_city": cur_city,
        "end_cash": cash,
        "cash_diff": cash_diff,
        "end_cargo_fifo_cost": end_fifo,
        "total_realized_profit": total_realized_profit,
        "total_travel_cost": total_travel_cost,
        "total_sale_tax": total_sale_tax,
        "min_cash": min_cash,
        "recon_residual": recon_res,
        "gap_to_200g_target": TARGET_PROFIT_30D - total_realized_profit,
        "profit_after_1x50g_loss": total_realized_profit - 50.0,
        "profit_after_1x50g_loss_ge_100g": (total_realized_profit - 50.0) >= 100.0,
        "profit_after_2x50g_loss": total_realized_profit - 100.0,
        "profit_after_2x50g_loss_ge_100g": (total_realized_profit - 100.0) >= 100.0,
        "cash_diff_after_1x50g_loss": cash_diff - 50.0,
        "cash_diff_after_1x50g_loss_ge_100g": (cash_diff - 50.0) >= 100.0,
        "cash_diff_after_2x50g_loss": cash_diff - 100.0,
        "cash_diff_after_2x50g_loss_ge_100g": (cash_diff - 100.0) >= 100.0,
        "loss_sensitivity_note": "static post-period subtraction; mid-route behavior change not modeled",
        "steps": len(log_rows),
    }
    return log_rows, meta


def analyze_snapshots(
    label: str,
    snapshots: dict[int, dict],
    products: dict[str, dict],
    net: TradeNetwork,
    *,
    day_lo: int = 120,
    day_hi: int = 179,
    verify_119_anchors: bool = True,
) -> tuple[list[dict], list[dict], dict]:
    """Run Module A (same-day 17+3 items, pilton_7 & all_24) + Arrival Re-eval."""
    all_cities = frozenset(net.cities.keys())

    # #119 exact global raw-spread anchor verification on tracked 20 goods
    raw_pair_days_global: Counter = Counter()
    stats_17: dict[tuple[str, str], dict] = {}
    for scope in ("pilton_7", "all_24"):
        for pid in TRACKED_20_PIDS:
            stats_17[(scope, pid)] = {
                "raw_pos_pair_days": 0,
                "days_with_raw_pos": 0,
                "days_net_pos_oneway": 0,
                "days_net_pos_roundtrip": 0,
                "days_target_oneway": 0,
                "days_target_roundtrip": 0,
                "mixed_included_days": 0,
                "mixed_contrib_sum": 0.0,
                "best_oneway": None,
                "best_roundtrip": None,
            }

    for day in range(day_lo, day_hi + 1):
        snap = snapshots[day]
        closed = frozenset(snap.get("blocked_edges") or [])
        sells, buys = parse_book(snap, products)
        # Group raw book (unconstrained by surplus for exact #119 reproduction!)
        raw_book = snap.get("book") or {}
        raw_sells: dict[str, list[tuple[str, float]]] = defaultdict(list)
        raw_buys: dict[str, list[tuple[str, float]]] = defaultdict(list)
        for key, val in raw_book.items():
            c, purp, pid, side = key.split("/")
            if pid not in products or not val or int(val[1]) <= 0:
                continue
            if side == "sell" and purp == "free":
                raw_sells[pid].append((c, float(val[2])))
            elif side == "buy":
                raw_buys[pid].append((c, float(val[2])))
        for pid in TRACKED_20_PIDS:
            for sc, ask in raw_sells.get(pid, []):
                for bc, bid in raw_buys.get(pid, []):
                    if sc != bc and bid > ask:
                        raw_pair_days_global[pid] += 1

        # Exact trade evaluation for each tracked item and scope
        for scope, allowed in (("pilton_7", PILTON_CITIES), ("all_24", all_cities)):
            # Cache wallets per dest for this day
            wallets_map = {c: get_wallets(snap, c) for c in allowed}
            for pid in TRACKED_20_PIDS:
                st = stats_17[(scope, pid)]
                # Count raw positive pairs within scope (from raw book)
                rp_cnt = 0
                for sc, ask in raw_sells.get(pid, []):
                    if sc not in allowed:
                        continue
                    for bc, bid in raw_buys.get(pid, []):
                        if bc not in allowed or sc == bc:
                            continue
                        if bid > ask:
                            rp_cnt += 1
                st["raw_pos_pair_days"] += rp_cnt
                if rp_cnt > 0:
                    st["days_with_raw_pos"] += 1

                # Find best feasible single-item trip today AND check ALL candidates for target daily rate
                day_best_ow = None
                day_best_rt = None
                day_hit_target_ow = False
                day_hit_target_rt = False
                day_best_any_od = None
                for (sc, spid), sinfo in sells.items():
                    if spid != pid or sc not in allowed:
                        continue
                    for (bc, bpid), blist in buys.items():
                        if bpid != pid or bc not in allowed or bc == sc:
                            continue
                        ev = eval_single_item_trip(
                            net, products, sc, bc, pid, sinfo, blist, wallets_map[bc],
                            INIT_CASH, CARGO_CAP, closed_edges=closed, allowed_cities=allowed,
                        )
                        if not ev["feasible"]:
                            continue
                        qb = ev["q_best"]
                        cand = {"day": day, "src": sc, "dest": bc, "pid": pid, "scope": scope, "ev": ev}
                        if day_best_any_od is None or qb["net_profit"] > day_best_any_od["ev"]["q_best"]["net_profit"]:
                            day_best_any_od = cand
                        if qb["net_profit"] > 0:
                            if qb["net_profit"] >= TARGET_DAILY * qb["days"]:
                                day_hit_target_ow = True
                            if day_best_ow is None or qb["net_profit"] > day_best_ow["ev"]["q_best"]["net_profit"]:
                                day_best_ow = cand
                        if qb["rt_profit"] is not None and qb["rt_profit"] > 0:
                            if qb["rt_profit"] >= TARGET_DAILY * qb["rt_days"]:
                                day_hit_target_rt = True
                            if day_best_rt is None or qb["rt_profit"] > day_best_rt["ev"]["q_best"]["rt_profit"]:
                                day_best_rt = cand

                if day_best_ow is not None:
                    st["days_net_pos_oneway"] += 1
                    qb = day_best_ow["ev"]["q_best"]
                    if day_hit_target_ow:
                        st["days_target_oneway"] += 1
                    if st["best_oneway"] is None or qb["net_profit"] > st["best_oneway"]["ev"]["q_best"]["net_profit"]:
                        st["best_oneway"] = day_best_ow
                if day_best_rt is not None:
                    st["days_net_pos_roundtrip"] += 1
                    qb = day_best_rt["ev"]["q_best"]
                    if day_hit_target_rt:
                        st["days_target_roundtrip"] += 1
                    if st["best_roundtrip"] is None or qb["rt_profit"] > st["best_roundtrip"]["ev"]["q_best"]["rt_profit"]:
                        st["best_roundtrip"] = day_best_rt

                # Same-OD mixed load check for this product's best feasible OD today
                if day_best_any_od is not None:
                    sc_m, bc_m = day_best_any_od["src"], day_best_any_od["dest"]
                    mx = eval_mixed_load_same_od(
                        net, products, sc_m, bc_m, sells, buys, wallets_map[bc_m],
                        INIT_CASH, CARGO_CAP, closed_edges=closed, allowed_cities=allowed,
                    )
                    if mx is not None:
                        _check(mx["net_profit"] + 1e-9 >= day_best_any_od["ev"]["q_best"]["net_profit"],
                               f"{label} {scope} day {day} {pid}: mixed underperformed single")
                        if pid in mx["cargo"] and len(mx["cargo"]) >= 2:
                            st["mixed_included_days"] += 1
                            st["mixed_contrib_sum"] += mx["per_item_contrib"][pid]

    if verify_119_anchors and label == "F2":
        _check(raw_pair_days_global["PR028"] == 837, f"F2 PR028 raw_pos anchor mismatch: {raw_pair_days_global['PR028']} != 837")
        _check(raw_pair_days_global["PR018"] == 8, f"F2 PR018 raw_pos anchor mismatch: {raw_pair_days_global['PR018']} != 8")

    # Build 17items+3controls CSV rows and rep_trips CSV rows (with Arrival Re-evaluation!)
    item_rows: list[dict] = []
    rep_rows: list[dict] = []

    for scope in ("pilton_7", "all_24"):
        for pid in TRACKED_20_PIDS:
            pm = products[pid]
            st = stats_17[(scope, pid)]
            bo = st["best_oneway"]
            br = st["best_roundtrip"]
            row = {
                "label": label,
                "scope": scope,
                "group": "stalled_17" if pid in STALLED_17_PIDS else "control_3",
                "pid": pid,
                "name": pm["name"],
                "size": pm["size"],
                "base_price": pm["base_price"],
                "raw_pos_pair_days": st["raw_pos_pair_days"],
                "days_with_raw_pos": st["days_with_raw_pos"],
                "days_net_pos_oneway": st["days_net_pos_oneway"],
                "days_net_pos_roundtrip": st["days_net_pos_roundtrip"],
                "days_target_oneway": st["days_target_oneway"],
                "days_target_roundtrip": st["days_target_roundtrip"],
                "mixed_included_days": st["mixed_included_days"],
                "mixed_contrib_sum": _r4(st["mixed_contrib_sum"]),
            }
            if bo is not None:
                ev = bo["ev"]
                qb = ev["q_best"]
                qmax = ev["q_max"]
                q1 = ev["q1"]
                row.update({
                    "best_ow_day": bo["day"],
                    "best_ow_src": bo["src"],
                    "best_ow_dest": bo["dest"],
                    "best_ow_hops": "adj" if qb["hops"] == 1 else f"multi_{qb['hops']}",
                    "best_ow_days": qb["days"],
                    "best_ow_q1_profit": _r4(q1["net_profit"]) if q1 else "NA",
                    "best_ow_qmax_qty": qmax["qty"],
                    "best_ow_qmax_profit": _r4(qmax["net_profit"]),
                    "best_ow_qty": qb["qty"],
                    "best_ow_used_cap": qb["used"],
                    "best_ow_bind": ev["bind_at_max"],
                    "best_ow_profit": _r4(qb["net_profit"]),
                    "best_ow_profit_per_day": _r4(qb["profit_per_day"]),
                    "best_ow_rt_profit": _r4(qb["rt_profit"]),
                    "best_ow_req_sell_price": _r4(ev["target_sell_price"]),
                    "best_ow_req_price_gap": _r4(ev["target_price_gap"]),
                })
                # Arrival re-evaluation of the EXACT chosen cargo on day + travel_days
                arr_day = bo["day"] + qb["days"]
                if arr_day > day_hi:
                    arr_status = "out_of_range"
                    arr_filled = "NA"
                    arr_profit = "NA"
                    arr_avg_p = "NA"
                else:
                    asnap = snapshots[arr_day]
                    _, abuys = parse_book(asnap, products)
                    awallets = get_wallets(asnap, bo["dest"])
                    afilled, agross, _atax, anet_rev, _ = eval_sale_revenue(
                        abuys.get((bo["dest"], pid), []), qb["qty"], qb["sale_tax_rate"], awallets
                    )
                    arr_filled = afilled
                    if afilled == 0:
                        arr_status = "vanished"
                        arr_avg_p = "NA"
                        arr_profit = _r4(-qb["travel_cost"])
                    else:
                        arr_avg_p = _r4(agross / afilled)
                        sold_cost = qb["buy_total"] * (afilled / qb["qty"])
                        arr_profit = _r4(anet_rev - sold_cost - qb["travel_cost"])
                        if afilled < qb["qty"]:
                            arr_status = "partial"
                        elif agross + 1e-6 < qb["gross_rev"]:
                            arr_status = "price_drop"
                        else:
                            arr_status = "full_ok"
                rep_rows.append({
                    "label": label, "scope": scope, "pid": pid, "name": pm["name"],
                    "dep_day": bo["day"], "src": bo["src"], "dest": bo["dest"],
                    "hops": qb["hops"], "days": qb["days"], "qty": qb["qty"],
                    "buy_total": _r4(qb["buy_total"]), "travel_cost": _r4(qb["travel_cost"]),
                    "sale_tax": _r4(qb["sale_tax"]), "dep_avg_sell": _r4(qb["avg_sell_price"]),
                    "dep_net_profit": _r4(qb["net_profit"]), "rt_empty_cost": _r4(qb["rt_empty_cost"]),
                    "rt_profit": _r4(qb["rt_profit"]),
                    "breakeven_sell_price": _r4(ev["breakeven_sell_price"]),
                    "target_sell_price": _r4(ev["target_sell_price"]),
                    "target_price_gap": _r4(ev["target_price_gap"]),
                    "arr_day": arr_day, "arr_status": arr_status,
                    "arr_filled_qty": arr_filled, "arr_avg_sell": arr_avg_p,
                    "arr_realized_profit_excl_unsold": arr_profit,
                })
            else:
                row.update({
                    "best_ow_day": "NA", "best_ow_src": "NA", "best_ow_dest": "NA",
                    "best_ow_hops": "NA", "best_ow_days": "NA", "best_ow_q1_profit": "NA",
                    "best_ow_qmax_qty": "NA", "best_ow_qmax_profit": "NA",
                    "best_ow_qty": "NA", "best_ow_used_cap": "NA", "best_ow_bind": "NA",
                    "best_ow_profit": "NA", "best_ow_profit_per_day": "NA",
                    "best_ow_rt_profit": "NA", "best_ow_req_sell_price": "NA",
                    "best_ow_req_price_gap": "NA",
                })
            item_rows.append(row)

    anchors = {
        "label": label,
        "PR028_raw_pos_pair_days": raw_pair_days_global["PR028"],
        "PR018_raw_pos_pair_days": raw_pair_days_global["PR018"],
    }
    return item_rows, rep_rows, anchors


def load_snapshots(jp: Path, label: str) -> tuple[dict[int, dict], dict]:
    spec = FIXED_HANDOFF_FILES[label]
    snapshots: dict[int, dict] = {}
    with jp.open(encoding="utf-8") as f:
        header = json.loads(next(f))
        _check(header["seed"] == EXPECTED_SEED, f"{label}: seed mismatch")
        _check(header["geo"] == EXPECTED_GEO, f"{label}: geo mismatch")
        _check(header["master"]["fingerprint"] == EXPECTED_MASTER, f"{label}: master mismatch")
        init = header["initial"]
        _check(init["day"] == 119, f"{label}: init day != 119")
        q = (init.get("launch") or {}).get("queue") or {}
        _check(q.get("goods_csv_sha256") == EXPECTED_GOODS_SHA, f"{label}: goods sha mismatch")
        _check(q.get("road_levels_csv_sha256") == EXPECTED_ROAD_SHA, f"{label}: road sha mismatch")
        _check(q.get("capacity_mode") == spec["capacity_mode"], f"{label}: capacity_mode mismatch")
        snapshots[119] = init
        footer = None
        for line in f:
            r = json.loads(line)
            if "complete" in r:
                footer = r
                continue
            snapshots[int(r["day"])] = r
        _check(footer and footer.get("complete") is True and footer.get("day") == 179, f"{label}: bad footer")
        _check(footer.get("rng") == EXPECTED_RNG, f"{label}: rng mismatch")
    _check(sorted(snapshots.keys()) == list(range(119, 180)), f"{label}: missing day snapshots")
    return snapshots, {"seed": header["seed"], "final_rng": footer["rng"], "target_code_sha": spec["target_code_sha"]}


def run_self_test() -> None:
    _check(__debug__, "Assertions required")
    products, net = load_masters(REPO_ROOT)

    # 1. Exact RT04 Durton -> Pilton cost & sale tax anchor from verification ticket
    p_fwd = net.shortest_path("RE0001", "RE0003", 20.0)
    _check(p_fwd is not None and p_fwd["days"] == 1 and p_fwd["routes"] == ("RT04",), f"RT04 fwd wrong: {p_fwd}")
    _check(abs(p_fwd["travel"] - 2.30) < 1e-9, f"travel != 2.30: {p_fwd['travel']}")
    _check(abs(p_fwd["tax"] - 1.15) < 1e-9, f"tax != 1.15: {p_fwd['tax']}")
    _check(abs(p_fwd["toll"] - 1.00) < 1e-9, f"toll != 1.00: {p_fwd['toll']}")
    _check(abs(p_fwd["total"] - 4.45) < 1e-9, f"total != 4.45: {p_fwd['total']}")
    _check(abs(net.sale_tax("RE0003") - 0.0312) < 1e-9, f"sale_tax != 0.0312: {net.sale_tax('RE0003')}")

    p_rev = net.shortest_path("RE0003", "RE0001", 0.0)
    _check(p_rev is not None and abs(p_rev["total"] - 3.10) < 1e-9, f"RT04 rev empty != 3.10: {p_rev}")

    # 2. Single item: 1 unit loses money, multiple units profit; cash reserve rejects spending all cash on purchase
    fake_p = {"P1": {"pid": "P1", "name": "T1", "size": 1, "base_price": 10.0},
              "P2": {"pid": "P2", "name": "T2", "size": 1, "base_price": 10.0}}
    ev = eval_single_item_trip(
        net, fake_p, "RE0001", "RE0003", "P1",
        {"qty": 10, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 10, "price": 12.0, "key": "b"}],
        {"private": 1000.0, "public": 1000.0},
        cash=500.0, cap=40,
    )
    _check(ev["feasible"] and ev["q1"]["net_profit"] < 0 and ev["q_best"]["net_profit"] > 0, f"1-loss multi-gain failed: {ev}")

    # Spending all cash on purchase without leaving travel cost must be rejected
    ev_poor = eval_single_item_trip(
        net, fake_p, "RE0001", "RE0003", "P1",
        {"qty": 10, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 10, "price": 20.0, "key": "b"}],
        {"private": 1000.0, "public": 1000.0},
        cash=10.0, cap=40,
    )
    _check(not ev_poor["feasible"], "should reject spending all cash without travel reserve")

    # 3. Mixed load charges fixed cost ONCE
    mx = eval_mixed_load_same_od(
        net, fake_p, "RE0001", "RE0003",
        {("RE0001", "P1"): {"qty": 1, "price": 10.0, "key": "s1"},
         ("RE0001", "P2"): {"qty": 1, "price": 10.0, "key": "s2"}},
        {("RE0003", "P1"): [{"purpose": "household", "qty": 1, "price": 20.0, "key": "b1"}],
         ("RE0003", "P2"): [{"purpose": "household", "qty": 1, "price": 20.0, "key": "b2"}]},
        {"private": 1000.0, "public": 1000.0},
        cash=500.0, cap=40, candidate_pids=["P1", "P2"],
    )
    _check(mx is not None and abs(mx["fixed_cost"] - 3.30) < 1e-9, f"mixed fixed cost double-counted: {mx}")

    # 4. Shared wallet across 2 purposes
    filled, gross, _tax, _net_r, _fills = eval_sale_revenue(
        [{"purpose": "household", "qty": 5, "price": 10.0, "key": "b1"},
         {"purpose": "business", "qty": 5, "price": 9.0, "key": "b2"}],
        10, 0.0, {"private": 59.0, "public": 0.0},
    )
    _check(filled == 6 and abs(gross - 59.0) < 1e-9, f"shared wallet failed: {filled}, {gross}")

    # 5. Outside-Pilton routing blocked when allowed_cities=PILTON_CITIES
    _check(net.shortest_path("RE0001", "RE0008", 0.0, frozenset(), PILTON_CITIES) is None, "should block outside Pilton")

    # 6. Arrival vanished / partial / itinerary conservation check
    all_priv = {c: 500.0 for c in net.cities}
    all_pub = {c: 0.0 for c in net.cities}
    s119 = {
        "book": {"RE0001/free/P1/sell": [1, 5, 10.0, 119], "RE0003/household/P1/buy": [2, 5, 20.0, 119]},
        "stock": {"RE0001": {"P1": [5.0, 0.0, 0.0, 5.0]}},
        "funds": {"private": dict(all_priv), "public": dict(all_pub)},
        "blocked_edges": [],
    }
    s120_vanish = {
        "book": {},
        "stock": {},
        "funds": {"private": dict(all_priv), "public": dict(all_pub)},
        "blocked_edges": [],
    }
    rows_it, meta_it = run_pilton_itinerary("ART", {119: s119, 120: s120_vanish}, fake_p, net, start_day=119, end_day=120)
    _check(meta_it["end_cargo_fifo_cost"] > 0 and meta_it["recon_residual"] < 1e-9, f"itinerary vanish failed: {meta_it}")

    # 7. R1-1: loss tolerance must measure margin ABOVE initial 500G (profit & cash_diff separated)
    _check(not meta_it["profit_after_1x50g_loss_ge_100g"], "R1-1: small profit must NOT pass 500+100G margin")
    _check(not meta_it["cash_diff_after_1x50g_loss_ge_100g"], "R1-1: negative cash_diff must NOT pass 500+100G margin")

    # 8. R1-2a: missing wallet MUST be rejected (no silent unlimited funds)
    try:
        get_wallets({"funds": {"private": {}, "public": {}}}, "RE0003")
    except AssertionError:
        pass
    else:
        raise AssertionError("R1-2: missing wallet should raise AssertionError")
    try:
        eval_sale_revenue(
            [{"purpose": "household", "qty": 1, "price": 10.0, "key": "b"}],
            1, 0.0, {"private": math.nan, "public": 0.0},
        )
    except AssertionError:
        pass
    else:
        raise AssertionError("R1-2: NaN wallet should raise AssertionError")

    # 9. R1-2b: existing carried cargo tax charged on (existing_used + new_used)
    mx_no_ex = eval_mixed_load_same_od(
        net, fake_p, "RE0001", "RE0003",
        {("RE0001", "P1"): {"qty": 1, "price": 10.0, "key": "s1"}},
        {("RE0003", "P1"): [{"purpose": "household", "qty": 1, "price": 30.0, "key": "b1"}]},
        {"private": 1000.0, "public": 0.0},
        cash=500.0, cap=40, candidate_pids=["P1"], existing_used=0,
    )
    mx_with_ex = eval_mixed_load_same_od(
        net, fake_p, "RE0001", "RE0003",
        {("RE0001", "P1"): {"qty": 1, "price": 10.0, "key": "s1"}},
        {("RE0003", "P1"): [{"purpose": "household", "qty": 1, "price": 30.0, "key": "b1"}]},
        {"private": 1000.0, "public": 0.0},
        cash=500.0, cap=35, candidate_pids=["P1"], existing_used=5,
    )
    expected_extra_tax = 5 * 0.05 * 1.15  # rank 7 mult 1.15
    _check(mx_no_ex is not None and mx_with_ex is not None, "R1-2 existing cargo test failed")
    _check(abs((mx_with_ex["travel_cost"] - mx_no_ex["travel_cost"]) - expected_extra_tax) < 1e-9,
           f"R1-2 existing cargo tax mismatch: {mx_with_ex['travel_cost'] - mx_no_ex['travel_cost']} != {expected_extra_tax}")

    # 10. R1-2c: multi-product shared buyer wallet carryover in sell_carried_here
    s119_mp = {
        "book": {
            "RE0001/free/P1/sell": [1, 1, 10.0, 119],
            "RE0001/free/P2/sell": [2, 1, 10.0, 119],
            "RE0003/household/P1/buy": [3, 1, 20.0, 119],
            "RE0003/household/P2/buy": [4, 1, 20.0, 119],
        },
        "stock": {"RE0001": {"P1": [1.0, 0.0, 0.0, 1.0], "P2": [1.0, 0.0, 0.0, 1.0]}},
        "funds": {"private": dict(all_priv), "public": dict(all_pub)},
        "blocked_edges": [],
    }
    mp_priv = dict(all_priv)
    mp_priv["RE0003"] = 25.0  # Wallet only covers ONE of the two 20G purchases (25G < 40G)
    s120_mp = {
        "book": {
            "RE0003/household/P1/buy": [3, 1, 20.0, 120],
            "RE0003/household/P2/buy": [4, 1, 20.0, 120],
        },
        "stock": {},
        "funds": {"private": mp_priv, "public": dict(all_pub)},
        "blocked_edges": [],
    }
    rows_mp, meta_mp = run_pilton_itinerary("MP_WALLET", {119: s119_mp, 120: s120_mp}, fake_p, net, start_day=119, end_day=120)
    sells_mp = [r for r in rows_mp if r["action"] == "sell"]
    _check(len(sells_mp) == 1, f"R1-2 shared wallet across 2 products should only sell 1, got {len(sells_mp)}")
    _check(meta_mp["end_cargo_fifo_cost"] == 10.0 and meta_mp["recon_residual"] < 1e-9, "R1-2 shared wallet FIFO mismatch")

    # 11. R1-3: long-distance high total profit (< target/day) vs short-distance lower total profit (>= target/day)
    # Track PR002 in fake test: RE0001->RE0003 (1d) earns +10G (>= 6.67G/d), RE0001->RE0007 (2d) earns +11G (< 13.33G/d)
    rev_prod = {"PR002": {"pid": "PR002", "name": "Wool", "size": 1, "base_price": 10.0}}
    snap_rev = {
        120: {
            "book": {
                "RE0001/free/PR002/sell": [1, 1, 10.0, 120],
                "RE0003/household/PR002/buy": [2, 1, 25.0, 120],  # 1d, high profit/day
                "RE0007/household/PR002/buy": [3, 1, 30.0, 120],  # 2d, higher total profit, lower profit/day
            },
            "stock": {"RE0001": {"PR002": [5.0, 0.0, 0.0, 5.0]}},
            "funds": {"private": all_priv, "public": all_pub},
            "blocked_edges": [],
        },
        121: {"book": {}, "stock": {}, "funds": {"private": all_priv, "public": all_pub}, "blocked_edges": []},
        122: {"book": {}, "stock": {}, "funds": {"private": all_priv, "public": all_pub}, "blocked_edges": []},
    }
    # Monkeypatch minimal tracked list temporarily via local call
    old_t = list(TRACKED_20_PIDS)
    items_rev, _, _ = analyze_snapshots("REV", snap_rev, {**products, "PR002": rev_prod["PR002"]}, net, day_lo=120, day_hi=120, verify_119_anchors=False)
    row_p2 = next(r for r in items_rev if r["scope"] == "pilton_7" and r["pid"] == "PR002")
    _check(row_p2["best_ow_dest"] == "RE0007", f"expected higher total profit RE0007, got {row_p2['best_ow_dest']}")
    _check(row_p2["days_target_oneway"] == 1, f"R1-3 reversal failed: short-dist RE0003 hit target/day but got {row_p2['days_target_oneway']}")
    _check(len(old_t) == 20, "tracked list invariant")

    print("PR121 TRADE-VALUE CHECK SELF-TEST PASS (RT04-4.45/3.10/3.12%, 1-loss-multi-gain, cash-reserve, mixed-fixed-once, shared-wallet, pilton-boundary, vanish-itinerary-fifo, R1-1-loss-base500, R1-2-existing-cargo+wallet-carryover+missing-reject, R1-3-target-daily-reversal)")


def main() -> int:
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
        return 0
    if len(args) >= 3 and args[0] == "--run":
        handoff_dir = Path(args[1])
        out_dir = Path(args[2])
        out_dir.mkdir(parents=True, exist_ok=True)
        products, net = load_masters(REPO_ROOT)
        u0 = verify_u0(handoff_dir)
        all_items, all_reps, all_it, all_it_meta, all_anchors = [], [], [], {}, {}
        for label in ("F1", "F2"):
            snaps, meta = load_snapshots(u0[label]["jsonl"], label)
            items, reps, anc = analyze_snapshots(label, snaps, products, net, day_lo=120, day_hi=179, verify_119_anchors=True)
            it_rows, it_meta = run_pilton_itinerary(label, snaps, products, net, start_day=119, end_day=149)
            all_items.extend(items)
            all_reps.extend(reps)
            all_it.extend(it_rows)
            all_it_meta[label] = it_meta
            all_anchors[label] = {**meta, **anc}
        _save_csv(out_dir / "gom_c02c_trade_value_17items.csv", all_items)
        _save_csv(out_dir / "gom_c02c_trade_value_rep_trips.csv", all_reps)
        _save_csv(out_dir / "gom_c02c_trade_value_pilton_itinerary.csv", all_it)
        print(json.dumps({
            "anchors": all_anchors,
            "itinerary": all_it_meta,
            "counts": {"items_rows": len(all_items), "rep_rows": len(all_reps), "itinerary_rows": len(all_it)},
        }, ensure_ascii=False, indent=2))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
