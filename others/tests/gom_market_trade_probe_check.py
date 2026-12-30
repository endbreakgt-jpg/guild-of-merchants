"""PR #124 Market Redesign M1: Static Trade Value Probe (U0-U3).

Pure Python 3 standard library. Read-only over reused #117/#119/#121/#122 F1 & F2 originals.
Reuses #121 R1 MR-4 route/cost/wallet helpers read-only.
Does NOT invoke Godot, modify game code, masters, Lab, existing audits, or sensitivity.csv.

Usage (from repository root; python -O is rejected):
  python3 -B others/tests/gom_market_trade_probe_check.py --self-test
  python3 -B others/tests/gom_market_trade_probe_check.py --run <handoff_extracted_dir> <out_dir>
"""

from __future__ import annotations

import csv
import hashlib
import heapq
import importlib.util
import json
import math
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
TESTS_DIR = Path(__file__).resolve().parent
REF121_PATH = TESTS_DIR / "gom_c02c_trade_value_check.py"
SENS_CSV_PATH = TESTS_DIR / "gom_market_trade_probe_sensitivity.csv"
REP122_CSV_PATH = TESTS_DIR / "gom_c02c_paper_pewter_rep_trips.csv"

FOCUS_PIDS = ("PR065", "PR021", "PR006", "PR057")
EPS = 1e-10

# Standard procure constants from scripts/regional_price_routes.gd
STD_CAPACITY = 30.0
STD_LOAD_FACTOR = 0.75
STD_USED = STD_CAPACITY * STD_LOAD_FACTOR  # 22.5
STD_SERVICE_PER_DAY = 0.5
STD_SERVICE_PER_PRODUCT = 0.02

# Provisional v1.1 §5.1 marginal procurement cap multipliers by purpose
# Note: household=3.0 (necessity default); PR021/PR065 sensitivity vs 1.8 is documented explicitly.
PURPOSE_L_MULT = {
    "h": 3.0,  # household
    "i": 2.5,  # industry input
    "b": 2.0,  # business / maintenance
    "p": 2.0,  # public / admin
}


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _r4(v: float | int | str | None) -> float | int | str:
    if v is None:
        return "NA"
    if isinstance(v, (str, int)):
        return v
    if isinstance(v, bool):
        return int(v)
    if not math.isfinite(v):
        return "NA"
    return round(float(v), 4)


def _save_csv(path: Path, rows: list[dict]) -> None:
    fieldnames = list(dict.fromkeys(k for row in rows for k in row))
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames, lineterminator="\n", restval="NA")
        w.writeheader()
        w.writerows(rows)


def load_ref121():
    _check(REF121_PATH.is_file(), f"missing #121 R1 script in repo: {REF121_PATH}")
    spec = importlib.util.spec_from_file_location("ref121_m1", REF121_PATH)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(mod)
    return mod


def _snapped(val: float, step: float = EPS) -> float:
    """Match GDScript snappedf(val, EPSILON) rounding to nearest multiple of step."""
    if step <= 0.0:
        return val
    return math.floor(val / step + 0.5) * step if val >= 0.0 else math.ceil(val / step - 0.5) * step


def validate_day_sequence(days: list[int], expected_start: int = 120, expected_end: int = 179) -> None:
    """Test E: reject missing, duplicate, or out-of-range snapshot days."""
    _check(len(days) == len(set(days)), f"duplicate days detected: {len(days)} vs {len(set(days))}")
    expected = list(range(expected_start, expected_end + 1))
    _check(sorted(days) == expected, f"day sequence mismatch: got {min(days) if days else None}..{max(days) if days else None} (n={len(days)})")


def calc_std_procure_offer_detail(net, origin: str, dest: str, base_price: float, size: float, closed: frozenset[str]) -> tuple[float, int] | None:
    """Exact procure (price, days) from scripts/regional_price_routes.gd using standard load 22.5."""
    if origin == dest:
        return base_price, 0
    if size > STD_USED + EPS:
        return None
    # Match regional_price_routes.gd _paths(used=22.5, service=0.5): minimize (raw_total + days*0.5, days, tie)
    pq = [(0.0, 0, "", origin, 0.0)]
    best: dict[str, tuple[float, int, str]] = {origin: (0.0, 0, "")}
    path_raw = None
    path_days = 0
    while pq:
        cost, days, tie, u, raw_tot = heapq.heappop(pq)
        if (cost, days, tie) != best.get(u):
            continue
        if u == dest:
            path_raw = raw_tot
            path_days = days
            break
        for e in net.adj[u]:
            if e["route_id"] in closed:
                continue
            v = e["dest"]
            ec = net.edge_cost(e, STD_USED, 1.0)
            nd = days + ec["days"]
            nraw = raw_tot + ec["total"]
            ncost = nraw + nd * STD_SERVICE_PER_DAY
            ntie = tie + "/" + e["route_id"] + "/" + v
            prev = best.get(v)
            if prev is None or (ncost + EPS < prev[0]) or (abs(ncost - prev[0]) <= EPS and nd < prev[1]) or (abs(ncost - prev[0]) <= EPS and nd == prev[1] and ntie < prev[2]):
                best[v] = (ncost, nd, ntie)
                heapq.heappush(pq, (ncost, nd, ntie, v, nraw))
    if path_raw is None:
        return None
    ratio = size / STD_USED
    freight = path_raw * ratio
    handling = STD_SERVICE_PER_DAY * path_days * ratio + STD_SERVICE_PER_PRODUCT * base_price
    rate = net.sale_tax(dest)
    return (base_price + freight + handling) / (1.0 - rate), path_days


def calc_std_procure_offer(net, origin: str, dest: str, base_price: float, size: float, closed: frozenset[str]) -> float | None:
    res = calc_std_procure_offer_detail(net, origin, dest, base_price, size, closed)
    return None if res is None else res[0]


def calc_target_stock_v11(monthly_consumption: float) -> int:
    """Design v1.1 §3: T = ceil(monthly_consumption) * 2."""
    _check(math.isfinite(monthly_consumption) and monthly_consumption >= -EPS, f"invalid monthly consumption: {monthly_consumption}")
    mc = max(0.0, monthly_consumption)
    if mc <= EPS:
        return 0
    return int(math.ceil(mc - EPS)) * 2


def calc_origin_price_ratio(months_of_supply: float) -> float:
    """Design v1.1 §5.3 piecewise linear origin ask/B ratio."""
    if months_of_supply <= 0.5:
        return 1.00
    if months_of_supply <= 1.0:
        return 1.00 - 0.10 * ((months_of_supply - 0.5) / 0.5)
    if months_of_supply <= 1.5:
        return 0.90 - 0.10 * ((months_of_supply - 1.0) / 0.5)
    if months_of_supply <= 2.0:
        return 0.80 - 0.10 * ((months_of_supply - 1.5) / 0.5)
    return 0.70


def calc_origin_price_v11(base_price: float, s_daily: float, d_daily: float, surplus_stock: float) -> float | None:
    m_exp = 30.0 * (s_daily - d_daily)
    if m_exp <= EPS or surplus_stock <= EPS:
        return None
    mos = surplus_stock / m_exp
    return base_price * calc_origin_price_ratio(mos)


def calc_normal_buyback(
    R: float,
    T: int,
    S: float,
    qty: int,
    wallet_rem: float,
    sale_tax_rate: float,
) -> tuple[int, float, float, float, list[float]]:
    """Design v1.1 §5.2 normal buyback curve: unit k gets R * (1 - 0.30 * (S + k) / T), stopping at T or wallet_rem.

    Returns (filled_qty, gross, tax, net_rev, unit_prices).
    """
    _check(math.isfinite(wallet_rem) and wallet_rem >= -EPS, f"invalid wallet_rem: {wallet_rem}")
    _check(T >= 0, f"negative T: {T}")
    if T == 0 or R <= 0.0 or qty <= 0:
        return 0, 0.0, 0.0, 0.0, []
    w = max(0.0, wallet_rem)
    gross = 0.0
    prices: list[float] = []
    for k in range(int(qty)):
        idx_s = S + k
        # R1-1: Reject any unit whose post-purchase stock would exceed T
        if idx_s + 1.0 > T + EPS:
            break
        fill_ratio = max(0.0, min(1.0, idx_s / T))
        p_u = R * (1.0 - 0.30 * fill_ratio)
        if p_u > w + EPS:
            break
        w -= p_u
        gross += p_u
        prices.append(p_u)
    tax = gross * sale_tax_rate
    return len(prices), gross, tax, gross - tax, prices


def calc_instant_fill(R: float, urgency: float, slot_cap: int, normal_cap: int, wallet_rem: float) -> tuple[int, float, float]:
    """Design v1.1 §5.2 instant delivery price R * (1 + 0.10 * urgency), bounded by slot/wallet."""
    _check(slot_cap >= 0 and normal_cap >= 0 and wallet_rem >= -EPS, "invalid instant args")
    unit_p = R * (1.0 + 0.10 * urgency)
    if unit_p <= EPS:
        return 0, 0.0, 0.0
    q = min(slot_cap, int(math.floor((wallet_rem + EPS) / unit_p)))
    return q, unit_p, q * unit_p


def calc_combined_instant_and_normal(
    R: float,
    T: int,
    S: float,
    urgency: float,
    instant_slot: int,
    qty_offered: int,
    wallet_rem: float,
    sale_tax_rate: float,
) -> dict:
    """Fill instant delivery first, then normal buyback, sharing T-S cap and wallet (no double-counting)."""
    _check(instant_slot >= 0 and qty_offered >= 0 and T >= 0 and wallet_rem >= -EPS, "invalid combined args")
    total_room = max(0, int(math.floor(T - S + EPS)))
    eff_inst_slot = min(instant_slot, total_room)
    inst_q, inst_p, inst_gross = calc_instant_fill(R, urgency, min(eff_inst_slot, qty_offered), max(0, total_room - eff_inst_slot), wallet_rem)
    rem_w = max(0.0, wallet_rem - inst_gross)
    rem_qty = max(0, qty_offered - inst_q)
    norm_q, norm_gross, _ntax, _nnet, norm_prices = calc_normal_buyback(
        R, T, S + inst_q, rem_qty, rem_w, sale_tax_rate
    )
    _check(inst_q + norm_q <= total_room, "combined instant+normal exceeded T-S")
    gross = inst_gross + norm_gross
    tax = gross * sale_tax_rate
    return {
        "total_room": total_room,
        "inst_qty": inst_q,
        "inst_unit_price": inst_p,
        "norm_qty": norm_q,
        "norm_prices": norm_prices,
        "total_qty": inst_q + norm_q,
        "gross": gross,
        "sale_tax": tax,
        "net_rev": gross - tax,
        "wallet_end": max(0.0, rem_w - norm_gross),
    }


def calc_regional_price_allocation_v11(
    base_price: float,
    city_needs: dict[str, float],
    city_supplies: dict[str, float],
    city_L: dict[str, float],
    offer_matrix: dict[tuple[str, str], float | None],
) -> dict[str, dict]:
    """Core v1.1 §5.1 competitive allocation with pre-filter offer <= L and shortfall valued at L.

    Routes with offer > L are excluded BEFORE allocation so they never steal supply from other cities.
    """
    rem_sup = {c: max(0.0, float(v)) for c, v in city_supplies.items()}
    rem_need = {c: max(0.0, float(v)) for c, v in city_needs.items()}
    alloc_val: dict[str, float] = defaultdict(float)
    alloc_qty: dict[str, float] = defaultdict(float)

    cands = []
    for dest, n in rem_need.items():
        if n <= EPS:
            continue
        L = city_L[dest]
        for orig, s in rem_sup.items():
            if s <= EPS or orig == dest:
                continue
            off = offer_matrix.get((orig, dest))
            if off is None or off > L + EPS:
                continue
            cands.append((off, orig, dest))
    cands.sort(key=lambda x: (x[0], x[1], x[2]))

    for off, orig, dest in cands:
        q = min(rem_sup[orig], rem_need[dest])
        if q <= EPS:
            continue
        rem_sup[orig] -= q
        rem_need[dest] -= q
        alloc_qty[dest] += q
        alloc_val[dest] += q * off

    out = {}
    for c in sorted(set(city_needs) | set(city_supplies)):
        N = max(0.0, float(city_needs.get(c, 0.0)))
        L = city_L.get(c, base_price)
        if N <= EPS:
            out[c] = {"N": 0.0, "L": L, "allocated": 0.0, "coverage": None, "R": base_price if city_supplies.get(c, 0.0) > EPS else None, "reason": "local_or_inactive"}
        else:
            aq = alloc_qty[c]
            unmet = max(0.0, N - aq)
            R = (alloc_val[c] + unmet * L) / N
            out[c] = {"N": N, "L": L, "allocated": aq, "coverage": aq / N, "R": R, "reason": "allocated" if aq > EPS else "shortfall_only"}
    return out


def allocate_old_regional_candidates(
    base_price: float,
    city_needs: dict[str, float],
    city_supplies: dict[str, float],
    candidates: list[tuple[float, int, str, str]],
) -> dict[str, float]:
    """Allocate old regional price candidates using exact scripts/regional_price.gd::_cheaper order.

    Sort key: (snappedf(offer.price, EPS), offer.days, origin, dest).
    """
    rem_sup = {c: max(0.0, float(v)) for c, v in city_supplies.items()}
    rem_need = {c: max(0.0, float(v)) for c, v in city_needs.items()}
    ordered = sorted(candidates, key=lambda x: (_snapped(x[0], EPS), int(x[1]), x[2], x[3]))
    aq: dict[str, float] = defaultdict(float)
    av: dict[str, float] = defaultdict(float)
    for off, _days, orig, dest in ordered:
        q = min(rem_sup.get(orig, 0.0), rem_need.get(dest, 0.0))
        if q <= EPS:
            continue
        rem_sup[orig] -= q
        rem_need[dest] -= q
        aq[dest] += q
        av[dest] += q * off
    all_cities = set(city_needs) | set(city_supplies)
    return {c: (av[c] / aq[c] if aq[c] > EPS else base_price) for c in all_cities}


def compute_old_regional_table(net, products: dict, nominal: dict, pid: str) -> dict[str, float]:
    """Exact scripts/regional_price.gd reference price (weighted avg of allocated offers, fallback B)."""
    bp = products[pid]["base_price"]
    sz = products[pid]["size"]
    city_sup = {}
    city_need = {}
    for c in sorted(net.cities):
        nr = nominal[c][pid]
        s = float(nr["s"])
        d = sum(float(nr[k]) for k in ("h", "i", "b", "p"))
        city_sup[c] = max(0.0, s - d)
        city_need[c] = max(0.0, d - s)
    cands: list[tuple[float, int, str, str]] = []
    for dest, n in city_need.items():
        if n <= EPS:
            continue
        for orig, s in city_sup.items():
            if s <= EPS or orig == dest:
                continue
            detail = calc_std_procure_offer_detail(net, orig, dest, bp, float(sz), frozenset())
            if detail is not None:
                off, days = detail
                cands.append((off, days, orig, dest))
    return allocate_old_regional_candidates(bp, city_need, city_sup, cands)


def compute_v11_regional_table(
    net,
    products: dict,
    nominal: dict,
    pid: str,
    l_mult_override: float | None = None,
    h_mult: float | None = None,
) -> dict[str, dict]:
    bp = products[pid]["base_price"]
    sz = products[pid]["size"]
    mults = dict(PURPOSE_L_MULT)
    if h_mult is not None:
        mults["h"] = float(h_mult)
    city_needs = {}
    city_supplies = {}
    city_L = {}
    for c in sorted(net.cities):
        nr = nominal[c][pid]
        s = float(nr["s"])
        d_parts = {k: float(nr[k]) for k in ("h", "i", "b", "p")}
        d = sum(d_parts.values())
        city_supplies[c] = max(0.0, s - d)
        city_needs[c] = max(0.0, d - s)
        if l_mult_override is not None:
            city_L[c] = bp * l_mult_override
        elif d > EPS:
            w_mult = sum(d_parts[k] * mults[k] for k in d_parts) / d
            city_L[c] = bp * w_mult
        else:
            city_L[c] = bp
    offer_matrix = {}
    for orig in city_supplies:
        if city_supplies[orig] <= EPS:
            continue
        for dest in city_needs:
            if city_needs[dest] <= EPS or orig == dest:
                continue
            offer_matrix[(orig, dest)] = calc_std_procure_offer(net, orig, dest, bp, float(sz), frozenset())
    res = calc_regional_price_allocation_v11(bp, city_needs, city_supplies, city_L, offer_matrix)
    for c in res:
        nr = nominal[c][pid]
        res[c]["s_daily"] = float(nr["s"])
        res[c]["d_daily"] = sum(float(nr[k]) for k in ("h", "i", "b", "p"))
        res[c]["T_priv"] = calc_target_stock_v11(30.0 * (float(nr["h"]) + float(nr["i"]) + float(nr["b"])))
        res[c]["T_pub"] = calc_target_stock_v11(30.0 * float(nr["p"]))
    return res


def verify_sensitivity_csv_test_d() -> list[dict]:
    """Reproduce all 8 rows of existing gom_market_trade_probe_sensitivity.csv (Test D)."""
    with REP122_CSV_PATH.open(encoding="utf-8") as f:
        reps = {(r["label"], r["scope"], r["scenario"], r["pid"]): r for r in csv.DictReader(f)}
    with SENS_CSV_PATH.open(encoding="utf-8") as f:
        expected = list(csv.DictReader(f))
    _check(len(expected) == 8, f"expected 8 rows in sensitivity.csv, got {len(expected)}")
    base_map = {"PR065": 24.0, "PR021": 75.0}
    out = []
    for er in expected:
        pid = er["pid"]
        rr = reps[("F2", "all_24", "base", pid)]
        buy_t = float(rr["buy_total"])
        trv_t = float(rr["travel_cost_total"])
        rt_e = float(rr["rt_empty_cost"])
        stax_r = float(rr["sale_tax_rate"])
        qty = int(er["qty"])
        T = int(er["T_assumed"])
        S = int(er["stock_assumed"])
        ratio = float(er["regional_over_base"])
        R = base_map[pid] * ratio
        m = 1.0 - 0.3 * (S + (qty - 1) / 2.0) / T
        avg_bid = R * m
        net_ow = avg_bid * qty * (1.0 - stax_r) - buy_t - trv_t
        net_rt = net_ow - rt_e
        be_R = (buy_t + trv_t) / (qty * m * (1.0 - stax_r))
        # Verify exact match to 4 decimals
        diffs = {
            "avg_bid": abs(round(avg_bid, 4) - float(er["avg_bid"])),
            "net_one_way": abs(round(net_ow, 4) - float(er["net_one_way"])),
            "net_roundtrip": abs(round(net_rt, 4) - float(er["net_roundtrip"])),
            "breakeven_regional": abs(round(be_R, 4) - float(er["breakeven_regional"])),
        }
        _check(all(v <= 1e-4 for v in diffs.values()), f"Test D mismatch on {er}: {diffs}")
        out.append({
            "pid": pid, "day": er["day"], "qty": qty, "T_assumed": T, "stock_assumed": S,
            "regional_over_base": ratio,
            "calc_avg_bid": _r4(avg_bid), "exp_avg_bid": er["avg_bid"],
            "calc_net_ow": _r4(net_ow), "exp_net_ow": er["net_one_way"],
            "calc_net_rt": _r4(net_rt), "exp_net_rt": er["net_roundtrip"],
            "calc_be_R": _r4(be_R), "exp_be_R": er["breakeven_regional"],
            "max_abs_diff": _r4(max(diffs.values())),
        })
    return out


def eval_stage_trip(
    ref,
    net,
    products: dict,
    reg_tbl: dict[str, dict],
    snap: dict,
    src: str,
    dest: str,
    pid: str,
    stage: str,
    qty_override: int | None = None,
    *,
    old_reg_tbl: dict[str, float] | None = None,
    parsed_sells: dict | None = None,
    parsed_buys: dict | None = None,
    wallets_override: dict[str, float] | None = None,
    closed_override: frozenset[str] | None = None,
) -> dict:
    """Evaluate a single (src, dest, pid, stage) trip with exact S0..S3 semantics."""
    if parsed_sells is None or parsed_buys is None:
        sells, buys = ref.parse_book(snap, products)
    else:
        sells, buys = parsed_sells, parsed_buys
    wallets = wallets_override if wallets_override is not None else ref.get_wallets(snap, dest)
    closed = closed_override if closed_override is not None else frozenset(snap.get("blocked_edges") or [])
    sz = products[pid]["size"]
    tax_rate = net.sale_tax(dest)
    si = sells.get((src, pid))
    bl = buys.get((dest, pid)) or []
    src_st = (snap.get("stock") or {}).get(src, {}).get(pid)
    dest_st = (snap.get("stock") or {}).get(dest, {}).get(pid)
    surplus_src = max(0.0, float(src_st[0]) - float(src_st[2])) if src_st else 0.0
    dest_phys = float(dest_st[3]) if dest_st else 0.0

    # Determine ask & sell_cap
    if stage in ("S0_old", "S1_reg_only", "S2_reg_curve"):
        if not si:
            return {"feasible": False, "reason": "no_sell_book"}
        ask = si["price"]
        sell_cap = si["qty"]
    else:  # S3_full_v11
        ask_v11 = calc_origin_price_v11(products[pid]["base_price"], reg_tbl[src]["s_daily"], reg_tbl[src]["d_daily"], surplus_src)
        if ask_v11 is None:
            return {"feasible": False, "reason": "no_origin_surplus"}
        ask = ask_v11
        sell_cap = int(math.floor(surplus_src + EPS))
        if sell_cap <= 0:
            return {"feasible": False, "reason": "no_origin_surplus"}

    # Determine destination pricing parameters
    R = reg_tbl[dest]["R"]
    T_priv = reg_tbl[dest]["T_priv"]
    # For normal buyback upper-bound試算, use private T (budget-unapplied upper bound; public not mixed!)
    # Exception: for S0/S1 keep exact book buy orders (S1 preserves urgency markup).
    bl_s1 = None
    if stage in ("S0_old", "S1_reg_only"):
        if not bl:
            return {"feasible": False, "reason": "no_buy_book"}
        if stage == "S1_reg_only":
            if R is None:
                return {"feasible": False, "reason": "no_R"}
            R_old = old_reg_tbl.get(dest) if old_reg_tbl is not None else None
            if R_old is None or R_old <= EPS:
                return {"feasible": False, "reason": "s1_urgency_unreconstructible"}
            bl_s1 = []
            for b in bl:
                urg_mult = b["price"] / R_old
                if not (1.0 - 1e-6 <= urg_mult <= 1.10 + 1e-6):
                    return {"feasible": False, "reason": "s1_urgency_unreconstructible"}
                bl_s1.append({**b, "price": R * urg_mult})
        buy_cap = sum(b["qty"] for b in bl)
    else:
        if R is None or T_priv <= 0:
            return {"feasible": False, "reason": "no_normal_buy_T0"}
        # R1-1: integer acceptance cap from T and physical stock S = max(0, floor(T - S + EPS))
        buy_cap = max(0, int(math.floor(float(T_priv) - dest_phys + EPS)))
        if buy_cap <= 0:
            return {"feasible": False, "reason": "T_full"}

    max_cap = ref.CARGO_CAP // sz
    upper = min(max_cap, sell_cap, buy_cap)
    if upper <= 0:
        return {"feasible": False, "reason": "no_qty"}

    q_list = [qty_override] if qty_override is not None else list(range(1, upper + 1))
    empty_ret = net.shortest_path(dest, src, 0.0, closed)
    best = None
    best_ppd = None
    fail_reason = "unknown"
    for q in q_list:
        if q > upper:
            fail_reason = "qty_over_cap"
            continue
        p = net.shortest_path(src, dest, float(q * sz), closed)
        if p is None:
            fail_reason = "no_path"
            continue
        buy_t = q * ask
        if buy_t + p["total"] > ref.INIT_CASH + EPS:
            fail_reason = "cash_lt_buy_plus_travel"
            continue
        if stage == "S0_old":
            filled, gross, stax, net_rev, _ = ref.eval_sale_revenue(bl, q, tax_rate, wallets)
        elif stage == "S1_reg_only":
            filled, gross, stax, net_rev, _ = ref.eval_sale_revenue(bl_s1, q, tax_rate, wallets)
        else:  # S2_reg_curve or S3_full_v11
            filled, gross, stax, net_rev, _ = calc_normal_buyback(R, T_priv, dest_phys, q, wallets["private"], tax_rate)
        if filled < q:
            fail_reason = "wallet_insufficient"
            continue
        prof = net_rev - buy_t - p["total"]
        rt_e = empty_ret["total"] if empty_ret is not None else math.inf
        rec = {
            "qty": q, "days": p["days"], "ask": ask, "avg_bid": gross / q,
            "buy_total": buy_t, "travel_cost": p["total"], "sale_tax": stax,
            "net_rev": net_rev, "net_profit": prof, "ppd": prof / p["days"],
            "rt_empty_cost": rt_e, "rt_profit": prof - rt_e if math.isfinite(rt_e) else math.nan,
        }
        if best is None or prof > best["net_profit"] + EPS:
            best = rec
        if best_ppd is None or rec["ppd"] > best_ppd["ppd"] + EPS:
            best_ppd = rec

    if best is None:
        return {"feasible": False, "reason": fail_reason}
    return {"feasible": True, "best": best, "best_ppd": best_ppd}


def eval_arrival_stage(
    ref,
    net,
    products: dict,
    reg_tbl: dict[str, dict],
    old_reg_tbl: dict[str, float] | None,
    snaps: dict[int, dict],
    dep_day: int,
    dep_best: dict,
    dest: str,
    pid: str,
    stage: str,
    max_day: int = 179,
    *,
    preparsed: dict[int, tuple] | None = None,
) -> dict:
    """Re-evaluate sale at actual arrival day (dep_day + travel_days), distinguishing partial/vanished/price_drop/out_of_range/NA."""
    arr_day = dep_day + int(dep_best["days"])
    qty = int(dep_best["qty"])
    ask = float(dep_best["ask"])
    buy_t = float(dep_best["buy_total"])
    trv_t = float(dep_best["travel_cost"])
    dep_rev = float(dep_best["net_rev"])
    if arr_day > max_day or arr_day not in snaps:
        return {
            "arr_day": arr_day, "arr_status": "out_of_range", "arr_filled_qty": "NA",
            "arr_net_rev": "NA", "arr_cash_diff": "NA", "arr_unsold_cost": "NA",
        }
    snap = snaps[arr_day]
    if preparsed is not None and arr_day in preparsed:
        _sells, buys, _closed, pw_map = preparsed[arr_day]
        wallets = pw_map[dest]
    else:
        _sells, buys = ref.parse_book(snap, products)
        wallets = ref.get_wallets(snap, dest)
    tax_rate = net.sale_tax(dest)
    bl = buys.get((dest, pid)) or []
    dest_st = (snap.get("stock") or {}).get(dest, {}).get(pid)
    dest_phys = float(dest_st[3]) if dest_st else 0.0
    R = reg_tbl[dest]["R"]
    T_priv = reg_tbl[dest]["T_priv"]

    if stage == "S0_old":
        if not bl:
            filled, _gross, _stax, net_rev = 0, 0.0, 0.0, 0.0
        else:
            filled, _gross, _stax, net_rev, _ = ref.eval_sale_revenue(bl, qty, tax_rate, wallets)
    elif stage == "S1_reg_only":
        if not bl:
            filled, _gross, _stax, net_rev = 0, 0.0, 0.0, 0.0
        else:
            R_old = old_reg_tbl.get(dest) if old_reg_tbl is not None else None
            if R is None or R_old is None or R_old <= EPS:
                return {
                    "arr_day": arr_day, "arr_status": "s1_urgency_unreconstructible", "arr_filled_qty": "NA",
                    "arr_net_rev": "NA", "arr_cash_diff": "NA", "arr_unsold_cost": "NA",
                }
            bl_s1 = []
            for b in bl:
                urg_mult = b["price"] / R_old
                if not (1.0 - 1e-6 <= urg_mult <= 1.10 + 1e-6):
                    return {
                        "arr_day": arr_day, "arr_status": "s1_urgency_unreconstructible", "arr_filled_qty": "NA",
                        "arr_net_rev": "NA", "arr_cash_diff": "NA", "arr_unsold_cost": "NA",
                    }
                bl_s1.append({**b, "price": R * urg_mult})
            filled, _gross, _stax, net_rev, _ = ref.eval_sale_revenue(bl_s1, qty, tax_rate, wallets)
    else:  # S2_reg_curve or S3_full_v11
        if R is None or T_priv <= 0:
            filled, _gross, _stax, net_rev = 0, 0.0, 0.0, 0.0
        else:
            filled, _gross, _stax, net_rev, _ = calc_normal_buyback(R, T_priv, dest_phys, qty, wallets["private"], tax_rate)

    if filled == 0:
        status = "vanished"
    elif filled < qty:
        status = "partial"
    elif net_rev + EPS < dep_rev:
        status = "price_drop"
    else:
        status = "full_ok"
    return {
        "arr_day": arr_day,
        "arr_status": status,
        "arr_filled_qty": filled,
        "arr_net_rev": _r4(net_rev),
        "arr_cash_diff": _r4(net_rev - buy_t - trv_t),
        "arr_unsold_cost": _r4((qty - filled) * ask),
    }


def run_self_test(ref) -> None:
    _check(__debug__, "Assertions required")

    # Test B: B=20, N=10, L=60 (route=70 excluded & doesn't steal supply; route=60 allowed; h=6,i=4 -> L=56)
    res_b1 = calc_regional_price_allocation_v11(
        20.0, {"D1": 10.0}, {"S1": 3.0, "S2": 7.0}, {"D1": 60.0},
        {("S1", "D1"): 25.0, ("S2", "D1"): 40.0},
    )
    _check(abs(res_b1["D1"]["R"] - 35.5) < 1e-9, f"Test B 35.5 failed: {res_b1['D1']}")
    res_b2 = calc_regional_price_allocation_v11(
        20.0, {"D1": 10.0}, {"S1": 3.0}, {"D1": 60.0},
        {("S1", "D1"): 25.0},
    )
    _check(abs(res_b2["D1"]["R"] - 49.5) < 1e-9, f"Test B 49.5 failed: {res_b2['D1']}")
    res_b3 = calc_regional_price_allocation_v11(
        20.0, {"D1": 10.0}, {"S1": 3.0}, {"D1": 60.0},
        {("S1", "D1"): 70.0},  # > L=60 -> excluded!
    )
    _check(abs(res_b3["D1"]["R"] - 60.0) < 1e-9 and res_b3["D1"]["allocated"] == 0.0, f"Test B >L exclusion failed: {res_b3['D1']}")
    # Supply at 70 to D1 must NOT steal supply from D2 (offer 50 <= 60)
    res_b4 = calc_regional_price_allocation_v11(
        20.0, {"D1": 10.0, "D2": 3.0}, {"S1": 3.0}, {"D1": 60.0, "D2": 60.0},
        {("S1", "D1"): 70.0, ("S1", "D2"): 50.0},
    )
    _check(abs(res_b4["D2"]["allocated"] - 3.0) < 1e-9 and res_b4["D1"]["allocated"] == 0.0, "Test B >L stole supply!")
    res_b5 = calc_regional_price_allocation_v11(
        20.0, {"D1": 10.0}, {"S1": 10.0}, {"D1": 60.0},
        {("S1", "D1"): 60.0},  # == L=60 -> allowed!
    )
    _check(abs(res_b5["D1"]["allocated"] - 10.0) < 1e-9, "Test B ==L should be allowed")
    L_mix = 20.0 * (6 * PURPOSE_L_MULT["h"] + 4 * PURPOSE_L_MULT["i"]) / 10.0
    _check(abs(L_mix - 56.0) < 1e-9, f"Test B mixed L != 56: {L_mix}")

    # Test C: T=ceil(monthly)*2, buyback curve R=40, T=20, S=0, q=20 -> 686G (last 28.6G), next unbuyable
    _check(calc_target_stock_v11(10 * 0.1) == 2, "Test C 10x0.1 workshops T != 2")
    _check(calc_target_stock_v11(0.0) == 0, "Test C zero demand T != 0")
    f0, g0, _t0, _n0, p0 = calc_normal_buyback(40.0, 0, 0, 1, 1000.0, 0.0)
    _check(f0 == 0 and g0 == 0.0, "Test C T=0 unbuyable failed")
    f20, g20, _t20, _n20, p20 = calc_normal_buyback(40.0, 20, 0, 25, 10000.0, 0.0)
    _check(f20 == 20 and abs(g20 - 686.0) < 1e-9 and abs(p20[-1] - 28.6) < 1e-9,
           f"Test C buyback 686/28.6 failed: f={f20}, g={g20}, last={p20[-1]}")
    iq, ip, _ig = calc_instant_fill(30.0, 1.0, 3, 2, 70.0)
    _check(iq == 2 and abs(ip - 33.0) < 1e-9, f"Test C instant R=30,urg=1,b=70 failed: {iq}, {ip}")
    # Origin price curve anchors
    _check(abs(calc_origin_price_ratio(0.5) - 1.0) < 1e-9, "origin 0.5")
    _check(abs(calc_origin_price_ratio(1.0) - 0.9) < 1e-9, "origin 1.0")
    _check(abs(calc_origin_price_ratio(1.5) - 0.8) < 1e-9, "origin 1.5")
    _check(abs(calc_origin_price_ratio(2.0) - 0.7) < 1e-9, "origin 2.0")

    # Test D: exact 8/8 reproduction of existing sensitivity.csv
    d_rows = verify_sensitivity_csv_test_d()
    _check(len(d_rows) == 8, "Test D failed")

    # Test E: missing wallet rejection
    try:
        calc_normal_buyback(40.0, 20, 0, 1, math.nan, 0.0)
    except AssertionError:
        pass
    else:
        raise AssertionError("Test E: NaN wallet should raise")

    # R1-1: fractional stock, boundary values, multi-unit purchase, post-purchase overflow guard
    _check(max(0, int(math.floor(4.0 - 1.5 + EPS))) == 2, "R1-1 floor(4-1.5)")
    _check(max(0, int(math.floor(4.0 - 3.0 + EPS))) == 1, "R1-1 floor(4-3.0)")
    _check(max(0, int(math.floor(4.0 - 3.1 + EPS))) == 0, "R1-1 floor(4-3.1)")
    _check(max(0, int(math.floor(4.0 - 4.0 + EPS))) == 0, "R1-1 floor(4-4.0)")
    _check(max(0, int(math.floor(4.0 - 4.5 + EPS))) == 0, "R1-1 floor(4-4.5)")
    f_fr, _g_fr, _t_fr, _n_fr, p_fr = calc_normal_buyback(40.0, 4, 1.5, 5, 10000.0, 0.0)
    _check(f_fr == 2 and len(p_fr) == 2, f"R1-1 T=4 S=1.5 q=5 expected 2, got {f_fr}")
    f_b30, *_ = calc_normal_buyback(40.0, 4, 3.0, 5, 10000.0, 0.0)
    _check(f_b30 == 1, f"R1-1 T=4 S=3.0 expected 1, got {f_b30}")
    f_b31, *_ = calc_normal_buyback(40.0, 4, 3.1, 5, 10000.0, 0.0)
    _check(f_b31 == 0, f"R1-1 T=4 S=3.1 expected 0, got {f_b31}")
    f_b40, *_ = calc_normal_buyback(40.0, 4, 4.0, 5, 10000.0, 0.0)
    _check(f_b40 == 0, f"R1-1 T=4 S=4.0 expected 0, got {f_b40}")
    f_m5, *_ = calc_normal_buyback(40.0, 5, 1.5, 5, 10000.0, 0.0)
    _check(f_m5 == 3, f"R1-1 T=5 S=1.5 q=5 expected 3 (1.5+3=4.5<=5), got {f_m5}")

    # R1-2: S1 urgency markup preservation and NA rejection on unreconstructible ratio
    class _DummyNet:
        cities = ("A", "B")
        @staticmethod
        def sale_tax(_c):
            return 0.0
        @staticmethod
        def shortest_path(_a, _b, _w, _closed):
            return {"days": 2, "total": 5.0}

    _dprods = {"PX": {"base_price": 20.0, "size": 1}}
    _dreg = {"A": {"R": 20.0, "T_priv": 10, "s_daily": 2.0, "d_daily": 0.0},
             "B": {"R": 30.0, "T_priv": 10, "s_daily": 0.0, "d_daily": 1.0}}
    _dsnap = {
        "stock": {"A": {"PX": [5.0, 0.0, 0.0, 5.0]}, "B": {"PX": [0.0, 0.0, 0.0, 0.0]}},
        "blocked_edges": [],
    }
    _dsells = {("A", "PX"): {"price": 20.0, "qty": 2}}
    _dbuys_ok = {("B", "PX"): [{"key": ("B", "PX", "household"), "pool": "private", "price": 22.0, "qty": 2, "owner": "private", "purpose": "household"}]}
    _ev_s1_ok = eval_stage_trip(
        ref, _DummyNet(), _dprods, _dreg, _dsnap, "A", "B", "PX", "S1_reg_only",
        old_reg_tbl={"B": 20.0}, parsed_sells=_dsells, parsed_buys=_dbuys_ok,
        wallets_override={"private": 1000.0, "public": 0.0}, closed_override=frozenset(),
    )
    _check(_ev_s1_ok["feasible"] and abs(_ev_s1_ok["best"]["avg_bid"] - 33.0) < 1e-9,
           f"R1-2 S1 urgency preserve failed: {_ev_s1_ok}")
    _dbuys_bad = {("B", "PX"): [{"key": ("B", "PX", "household"), "pool": "private", "price": 25.0, "qty": 2, "owner": "private", "purpose": "household"}]}
    _ev_s1_bad = eval_stage_trip(
        ref, _DummyNet(), _dprods, _dreg, _dsnap, "A", "B", "PX", "S1_reg_only",
        old_reg_tbl={"B": 20.0}, parsed_sells=_dsells, parsed_buys=_dbuys_bad,
        wallets_override={"private": 1000.0, "public": 0.0}, closed_override=frozenset(),
    )
    _check((not _ev_s1_bad["feasible"]) and _ev_s1_bad["reason"] == "s1_urgency_unreconstructible",
           f"R1-2 S1 bad ratio should be rejected: {_ev_s1_bad}")
    _ev_s1_missing = eval_stage_trip(
        ref, _DummyNet(), _dprods, _dreg, _dsnap, "A", "B", "PX", "S1_reg_only",
        old_reg_tbl=None, parsed_sells=_dsells, parsed_buys=_dbuys_ok,
        wallets_override={"private": 1000.0, "public": 0.0}, closed_override=frozenset(),
    )
    _check((not _ev_s1_missing["feasible"]) and _ev_s1_missing["reason"] == "s1_urgency_unreconstructible",
           f"R1-2 S1 missing old_reg_tbl should be rejected: {_ev_s1_missing}")

    # R1-4: combined instant + normal slot non-duplication and shared wallet carryover
    _comb = calc_combined_instant_and_normal(
        R=30.0, T=4, S=1.0, urgency=1.0, instant_slot=2,
        qty_offered=7, wallet_rem=1000.0, sale_tax_rate=0.0,
    )
    _check(_comb["inst_qty"] == 2 and _comb["norm_qty"] == 1 and _comb["total_qty"] == 3,
           f"R1-4 slot non-duplication failed: {_comb}")
    _comb_w = calc_combined_instant_and_normal(
        R=30.0, T=4, S=0.0, urgency=1.0, instant_slot=2,
        qty_offered=4, wallet_rem=70.0, sale_tax_rate=0.0,
    )
    _check(_comb_w["inst_qty"] == 2 and _comb_w["norm_qty"] == 0,
           f"R1-4 shared wallet carryover failed: {_comb_w}")

    # R1-4: arrival classification (out_of_range / vanished / partial / full_ok)
    _arr_oor = eval_arrival_stage(
        ref, _DummyNet(), _dprods, _dreg, {"B": 20.0}, {}, 178,
        {"days": 2, "qty": 1, "ask": 20.0, "buy_total": 20.0, "travel_cost": 5.0, "net_rev": 30.0},
        "B", "PX", "S2_reg_curve", max_day=179,
    )
    _check(_arr_oor["arr_status"] == "out_of_range", f"R1-4 out_of_range failed: {_arr_oor}")
    _arr_part = eval_arrival_stage(
        ref, _DummyNet(), _dprods, {"B": {"R": 30.0, "T_priv": 4}}, {"B": 20.0},
        {122: {"stock": {"B": {"PX": [0.0, 0.0, 0.0, 2.5]}}, "funds": {"private": {"B": 1000.0}, "public": {"B": 0.0}}, "book": {}}},
        120,
        {"days": 2, "qty": 2, "ask": 20.0, "buy_total": 40.0, "travel_cost": 5.0, "net_rev": 50.0},
        "B", "PX", "S2_reg_curve", max_day=179,
    )
    _check(_arr_part["arr_status"] == "partial" and _arr_part["arr_filled_qty"] == 1,
           f"R1-4 partial arrival failed: {_arr_part}")
    _arr_van = eval_arrival_stage(
        ref, _DummyNet(), _dprods, {"B": {"R": 30.0, "T_priv": 4}}, {"B": 20.0},
        {122: {"stock": {"B": {"PX": [0.0, 0.0, 0.0, 4.0]}}, "funds": {"private": {"B": 1000.0}, "public": {"B": 0.0}}, "book": {}}},
        120,
        {"days": 2, "qty": 1, "ask": 20.0, "buy_total": 20.0, "travel_cost": 5.0, "net_rev": 25.0},
        "B", "PX", "S2_reg_curve", max_day=179,
    )
    _check(_arr_van["arr_status"] == "vanished" and _arr_van["arr_filled_qty"] == 0,
           f"R1-4 vanished arrival failed: {_arr_van}")

    # R1-4: independent best_ppd when profit-max qty differs from ppd-max qty
    _ev_ppd = eval_stage_trip(
        ref, _DummyNet(), _dprods, _dreg, _dsnap, "A", "B", "PX", "S2_reg_curve",
        parsed_sells={("A", "PX"): {"price": 20.0, "qty": 2}},
        parsed_buys={},
        wallets_override={"private": 1000.0, "public": 0.0},
        closed_override=frozenset(),
    )
    _check(_ev_ppd["feasible"] and "best_ppd" in _ev_ppd and _ev_ppd["best_ppd"]["ppd"] > 0.0,
           f"R1-4 best_ppd missing: {_ev_ppd}")

    # R2-1: allocate_old_regional_candidates exact _cheaper order (snapped price, days, origin, dest)
    # Equal price 25.0, different travel days: dest D1 (days=5, sorts earlier!) vs D2 (days=2, MUST win!)
    _r21_res = allocate_old_regional_candidates(
        20.0,
        {"D1": 5.0, "D2": 5.0},
        {"S1": 5.0},
        [(25.0, 5, "S1", "D1"), (25.0, 2, "S1", "D2")],
    )
    _check(abs(_r21_res["D2"] - 25.0) < EPS and abs(_r21_res["D1"] - 20.0) < EPS,
           f"R2-1 _cheaper days tie-break failed: {_r21_res}")
    # Snapped price within EPSILON (1e-10): 25.0 + 1e-11 vs 25.0 -> equal after snappedf, days=2 MUST win!
    _r21_snap = allocate_old_regional_candidates(
        20.0,
        {"D1": 5.0, "D2": 5.0},
        {"S1": 5.0},
        [(25.0, 5, "S1", "D1"), (25.0 + 1e-11, 2, "S1", "D2")],
    )
    _check(abs(_r21_snap["D2"] - (25.0 + 1e-11)) < 1e-12 and abs(_r21_snap["D1"] - 20.0) < EPS,
           f"R2-1 _cheaper snapped EPS tie-break failed: {_r21_snap}")

    # R2-1: S1 arrival with missing R_old & existing buy order -> NA (s1_urgency_unreconstructible), NOT vanished!
    _arr_s1_na = eval_arrival_stage(
        ref, _DummyNet(), _dprods, {"B": {"R": 30.0, "T_priv": 4}}, None,
        {122: {
            "stock": {"B": {"PX": [0.0, 0.0, 0.0, 0.0]}},
            "funds": {"private": {"B": 1000.0}, "public": {"B": 0.0}},
            "book": {"B/household/PX/buy": [0, 2, 22.0]},
        }},
        120,
        {"days": 2, "qty": 1, "ask": 20.0, "buy_total": 20.0, "travel_cost": 5.0, "net_rev": 25.0},
        "B", "PX", "S1_reg_only", max_day=179,
    )
    _check(_arr_s1_na["arr_status"] == "s1_urgency_unreconstructible" and _arr_s1_na["arr_filled_qty"] == "NA",
           f"R2-1 S1 arrival missing R_old must be NA, not vanished: {_arr_s1_na}")
    _arr_s1_van = eval_arrival_stage(
        ref, _DummyNet(), _dprods, {"B": {"R": 30.0, "T_priv": 4}}, None,
        {122: {
            "stock": {"B": {"PX": [0.0, 0.0, 0.0, 0.0]}},
            "funds": {"private": {"B": 1000.0}, "public": {"B": 0.0}},
            "book": {},
        }},
        120,
        {"days": 2, "qty": 1, "ask": 20.0, "buy_total": 20.0, "travel_cost": 5.0, "net_rev": 25.0},
        "B", "PX", "S1_reg_only", max_day=179,
    )
    _check(_arr_s1_van["arr_status"] == "vanished" and _arr_s1_van["arr_filled_qty"] == 0,
           f"R2-1 S1 arrival empty book must be vanished: {_arr_s1_van}")

    # Test E missing fault tests: day missing/duplicate, negative wallet, qty_over_cap, single freight deduction, S0 vanished
    validate_day_sequence(list(range(120, 180)), 120, 179)
    for _bad_days, _msg in [
        ([d for d in range(120, 180) if d != 150], "missing day"),
        (list(range(120, 180)) + [150], "duplicate day"),
        (list(range(120, 175)), "shortened range"),
    ]:
        try:
            validate_day_sequence(_bad_days, 120, 179)
        except AssertionError:
            pass
        else:
            raise AssertionError(f"Test E should reject {_msg}")
    try:
        calc_normal_buyback(40.0, 20, 0, 1, -1.0, 0.0)
    except AssertionError:
        pass
    else:
        raise AssertionError("Test E: negative wallet should raise")
    _ev_over = eval_stage_trip(
        ref, _DummyNet(), _dprods, _dreg, _dsnap, "A", "B", "PX", "S2_reg_curve",
        qty_override=999, parsed_sells=_dsells, parsed_buys={},
        wallets_override={"private": 1000.0, "public": 0.0}, closed_override=frozenset(),
    )
    _check((not _ev_over["feasible"]) and _ev_over["reason"] == "qty_over_cap",
           f"Test E qty_over_cap failed: {_ev_over}")
    _b_fr = _ev_ppd["best"]
    _check(abs(_b_fr["net_profit"] - (_b_fr["net_rev"] - _b_fr["buy_total"] - _b_fr["travel_cost"])) < EPS,
           f"Test E freight double deduction detected: {_b_fr}")
    _arr_s0_van = eval_arrival_stage(
        ref, _DummyNet(), _dprods, {"B": {"R": 30.0, "T_priv": 4}}, {"B": 20.0},
        {122: {"stock": {"B": {"PX": [0.0, 0.0, 0.0, 0.0]}}, "funds": {"private": {"B": 1000.0}, "public": {"B": 0.0}}, "book": {}}},
        120,
        {"days": 2, "qty": 2, "ask": 20.0, "buy_total": 40.0, "travel_cost": 5.0, "net_rev": 50.0},
        "B", "PX", "S0_old", max_day=179,
    )
    _check(_arr_s0_van["arr_status"] == "vanished" and abs(float(_arr_s0_van["arr_unsold_cost"]) - 40.0) < EPS,
           f"Test E S0 arrival vanished cost failed: {_arr_s0_van}")

    print("PR124 M1 PROBE R2 SELF-TEST PASS (Test-B/C/D-8/8/E-complete, R1-1..R1-4, R2-1-cheaper/snapped/S1-arr-NA)")


def _scan_stage_60d(
    ref,
    net,
    products: dict,
    rtbl: dict[str, dict],
    old_rtbl: dict[str, float],
    snaps: dict[int, dict],
    preparsed: dict[int, tuple],
    pid: str,
    st: str,
    label: str,
    extra_cols: dict | None = None,
    *,
    collect_arrival: bool = False,
) -> tuple[dict, dict | None]:
    d_feas = 0
    d_ow_pos = 0
    d_rt_pos = 0
    best_prof = None
    best_info = None
    best_ppd_val = None
    best_ppd_info = None
    daily_bests = []
    arr_counts: Counter = Counter()
    arr_days_pos = 0
    arr_cash_diffs = []
    arr_unsold_qty_sum = 0
    arr_unsold_cost_sum = 0.0
    arr_unsold_cost_max = 0.0
    for day in range(120, 180):
        snap = snaps[day]
        p_sells, p_buys, p_closed, p_wallets = preparsed[day]
        day_best = None
        day_rt = False
        for sc in sorted(net.cities):
            if st == "S3_full_v11":
                if rtbl[sc]["s_daily"] <= rtbl[sc]["d_daily"] + EPS:
                    continue
            elif (sc, pid) not in p_sells:
                continue
            for bc in sorted(net.cities):
                if bc == sc:
                    continue
                if st in ("S0_old", "S1_reg_only") and (bc, pid) not in p_buys:
                    continue
                ev = eval_stage_trip(
                    ref, net, products, rtbl, snap, sc, bc, pid, st,
                    old_reg_tbl=old_rtbl,
                    parsed_sells=p_sells, parsed_buys=p_buys,
                    wallets_override=p_wallets[bc], closed_override=p_closed,
                )
                if not ev["feasible"]:
                    continue
                b = ev["best"]
                bp = ev["best_ppd"]
                if day_best is None or b["net_profit"] > day_best["net_profit"] + EPS:
                    day_best = {**b, "day": day, "src": sc, "dest": bc}
                if math.isfinite(b["rt_profit"]) and b["rt_profit"] > EPS:
                    day_rt = True
                if best_ppd_val is None or bp["ppd"] > best_ppd_val + EPS:
                    best_ppd_val = bp["ppd"]
                    best_ppd_info = {**bp, "day": day, "src": sc, "dest": bc}
        if day_best is not None:
            d_feas += 1
            daily_bests.append(day_best["net_profit"])
            if day_best["net_profit"] > EPS:
                d_ow_pos += 1
            if best_prof is None or day_best["net_profit"] > best_prof + EPS:
                best_prof = day_best["net_profit"]
                best_info = day_best
            if collect_arrival:
                arr = eval_arrival_stage(
                    ref, net, products, rtbl, old_rtbl, snaps,
                    day, day_best, day_best["dest"], pid, st, max_day=179, preparsed=preparsed,
                )
                ast = arr["arr_status"]
                arr_counts[ast] += 1
                if ast in ("full_ok", "partial", "vanished", "price_drop"):
                    cd = float(arr["arr_cash_diff"])
                    arr_cash_diffs.append(cd)
                    if cd > EPS:
                        arr_days_pos += 1
                    uq = int(day_best["qty"]) - int(arr["arr_filled_qty"])
                    uc = float(arr["arr_unsold_cost"])
                    arr_unsold_qty_sum += uq
                    arr_unsold_cost_sum += uc
                    if uc > arr_unsold_cost_max:
                        arr_unsold_cost_max = uc
        if day_rt:
            d_rt_pos += 1
    row = {
        "label": label, "pid": pid, "name": products[pid]["name"], "stage": st,
        "days_feasible": d_feas, "days_ow_pos": d_ow_pos, "days_rt_pos": d_rt_pos,
        "median_daily_best": _r4(statistics.median(daily_bests)) if daily_bests else "NA",
        "best_profit": _r4(best_prof) if best_prof is not None else "NA",
        "best_ppd": _r4(best_ppd_val) if best_ppd_val is not None else "NA",
        "best_day": best_info["day"] if best_info else "NA",
        "best_od": f"{best_info['src']}->{best_info['dest']}" if best_info else "NA",
        "best_qty": best_info["qty"] if best_info else "NA",
        "best_ppd_day": best_ppd_info["day"] if best_ppd_info else "NA",
        "best_ppd_od": f"{best_ppd_info['src']}->{best_ppd_info['dest']}" if best_ppd_info else "NA",
        "best_ppd_qty": best_ppd_info["qty"] if best_ppd_info else "NA",
        "best_ppd_profit": _r4(best_ppd_info["net_profit"]) if best_ppd_info else "NA",
        "note": "budget_unapplied_upper_bound" if st in ("S2_reg_curve", "S3_full_v11") else "exact_book_urgency_preserved",
    }
    if extra_cols:
        row = {**extra_cols, **row}
    arr_agg = None
    if collect_arrival:
        arr_eval = sum(arr_counts[k] for k in ("full_ok", "partial", "vanished", "price_drop"))
        arr_agg = {
            "label": label, "pid": pid, "name": products[pid]["name"], "stage": st,
            "dep_days_feasible": d_feas,
            "dep_days_ow_pos": d_ow_pos,
            "arr_days_eval": arr_eval,
            "arr_days_pos": arr_days_pos,
            "arr_full_ok": arr_counts["full_ok"],
            "arr_partial": arr_counts["partial"],
            "arr_vanished": arr_counts["vanished"],
            "arr_price_drop": arr_counts["price_drop"],
            "arr_out_of_range": arr_counts["out_of_range"],
            "arr_cash_diff_median": _r4(statistics.median(arr_cash_diffs)) if arr_cash_diffs else "NA",
            "arr_unsold_qty_sum": arr_unsold_qty_sum,
            "arr_unsold_cost_sum": _r4(arr_unsold_cost_sum),
            "arr_unsold_cost_max": _r4(arr_unsold_cost_max),
        }
    return row, arr_agg


def main() -> int:
    args = sys.argv[1:]
    ref = load_ref121()
    if args == ["--self-test"]:
        run_self_test(ref)
        return 0
    if len(args) == 3 and args[0] == "--run":
        handoff_dir = Path(args[1])
        out_dir = Path(args[2])
        out_dir.mkdir(parents=True, exist_ok=True)
        products, net = ref.load_masters(REPO_ROOT)
        u0 = ref.verify_u0(handoff_dir)
        d_rows = verify_sensitivity_csv_test_d()

        all_summary = []
        arr_summary = []
        rep_staged = []
        reg_rows = []
        l_sens_rows = []
        stages = ("S0_old", "S1_reg_only", "S2_reg_curve", "S3_full_v11")

        # Load #122 representative trips for staged comparison
        with REP122_CSV_PATH.open(encoding="utf-8") as f:
            rep122 = {(r["label"], r["scope"], r["scenario"], r["pid"]): r for r in csv.DictReader(f)}

        for label in ("F1", "F2"):
            with u0[label]["jsonl"].open(encoding="utf-8") as f:
                header = json.loads(next(f))
            nominal = (header["initial"].get("launch") or {}).get("nominal") or {}
            snaps, _meta = ref.load_snapshots(u0[label]["jsonl"], label)
            validate_day_sequence([d for d in sorted(snaps) if d >= 120], 120, 179)
            preparsed = {}
            for day in range(120, 180):
                snap = snaps[day]
                ps, pb = ref.parse_book(snap, products)
                pc = frozenset(snap.get("blocked_edges") or [])
                pw = {c: ref.get_wallets(snap, c) for c in net.cities}
                preparsed[day] = (ps, pb, pc, pw)

            old_reg_tables = {pid: compute_old_regional_table(net, products, nominal, pid) for pid in FOCUS_PIDS}
            reg_tables = {pid: compute_v11_regional_table(net, products, nominal, pid) for pid in FOCUS_PIDS}
            if label == "F2":
                for pid in FOCUS_PIDS:
                    for c, info in sorted(reg_tables[pid].items()):
                        reg_rows.append({
                            "pid": pid, "name": products[pid]["name"], "city": c,
                            "s_daily": _r4(info["s_daily"]), "d_daily": _r4(info["d_daily"]),
                            "N": _r4(info["N"]), "L": _r4(info["L"]),
                            "allocated": _r4(info["allocated"]),
                            "coverage": _r4(info["coverage"]) if info["coverage"] is not None else "NA",
                            "R_old": _r4(old_reg_tables[pid][c]),
                            "R": _r4(info["R"]) if info["R"] is not None else "NA",
                            "T_priv": info["T_priv"], "T_pub": info["T_pub"],
                            "reason": info["reason"],
                        })

            # U1: Staged comparison + arrival re-evaluation on #122 representative trips (PR065, PR021)
            for pid in ("PR065", "PR021"):
                r122 = rep122[(label, "all_24", "base", pid)]
                day = int(r122["day"])
                sc, bc, qty = r122["src"], r122["dest"], int(r122["qty"])
                for st in stages:
                    ev = eval_stage_trip(
                        ref, net, products, reg_tables[pid], snaps[day], sc, bc, pid, st,
                        qty_override=qty, old_reg_tbl=old_reg_tables[pid],
                    )
                    if ev["feasible"]:
                        b = ev["best"]
                        arr = eval_arrival_stage(
                            ref, net, products, reg_tables[pid], old_reg_tables[pid],
                            snaps, day, b, bc, pid, st, max_day=179, preparsed=preparsed,
                        )
                        rep_staged.append({
                            "label": label, "pid": pid, "name": products[pid]["name"],
                            "day": day, "src": sc, "dest": bc, "qty": qty, "stage": st,
                            "status": "feasible", "ask": _r4(b["ask"]), "avg_bid": _r4(b["avg_bid"]),
                            "buy_total": _r4(b["buy_total"]), "travel_cost": _r4(b["travel_cost"]),
                            "sale_tax": _r4(b["sale_tax"]), "net_profit": _r4(b["net_profit"]),
                            "rt_profit": _r4(b["rt_profit"]),
                            "R_old_dest": _r4(old_reg_tables[pid][bc]),
                            "R_dest": _r4(reg_tables[pid][bc]["R"]),
                            "T_priv_dest": reg_tables[pid][bc]["T_priv"],
                            **arr,
                        })
                    else:
                        rep_staged.append({
                            "label": label, "pid": pid, "name": products[pid]["name"],
                            "day": day, "src": sc, "dest": bc, "qty": qty, "stage": st,
                            "status": ev["reason"], "ask": "NA", "avg_bid": "NA",
                            "buy_total": "NA", "travel_cost": "NA", "sale_tax": "NA",
                            "net_profit": "NA", "rt_profit": "NA",
                            "R_old_dest": _r4(old_reg_tables[pid][bc]),
                            "R_dest": _r4(reg_tables[pid][bc]["R"]),
                            "T_priv_dest": reg_tables[pid][bc]["T_priv"],
                            "arr_day": "NA", "arr_status": "NA", "arr_filled_qty": "NA",
                            "arr_net_rev": "NA", "arr_cash_diff": "NA", "arr_unsold_cost": "NA",
                        })

            # U2: Full 60-day scan across all 24 cities for all 4 focus goods x 4 stages
            # R2-2: Collect arrival re-evaluation for S2/S3 across all 4 focus goods
            for pid in FOCUS_PIDS:
                for st in stages:
                    s_row, a_row = _scan_stage_60d(
                        ref, net, products, reg_tables[pid], old_reg_tables[pid],
                        snaps, preparsed, pid, st, label,
                        collect_arrival=(st in ("S2_reg_curve", "S3_full_v11")),
                    )
                    all_summary.append(s_row)
                    if a_row is not None:
                        arr_summary.append(a_row)

            # R1-3: Household L multiplier sensitivity (180% / 250% / 300%) on F2
            if label == "F2":
                for h_mult in (1.8, 2.5, 3.0):
                    for pid in FOCUS_PIDS:
                        rtbl_h = compute_v11_regional_table(net, products, nominal, pid, h_mult=h_mult)
                        for st in ("S1_reg_only", "S2_reg_curve", "S3_full_v11"):
                            l_row, _ = _scan_stage_60d(
                                ref, net, products, rtbl_h, old_reg_tables[pid],
                                snaps, preparsed, pid, st, label,
                                extra_cols={"h_mult": h_mult},
                            )
                            l_sens_rows.append(l_row)

        obs_rows = [
            {"item": "nominal_purpose_demand (s,h,i,b,p)", "status": "OBSERVED", "source": "header.initial.launch.nominal", "note": "全24都市・全93品で存在"},
            {"item": "city_stock_free_protected_phys", "status": "OBSERVED", "source": "row.stock", "note": "日末在庫（到着後）。予約/確定入荷は未減算のためT受入枠は過大評価側"},
            {"item": "city_wallet_private_public", "status": "OBSERVED", "source": "row.funds.{private,public}", "note": "民間・公的の共通財布残高"},
            {"item": "monthly_purpose_budgets", "status": "NOT_OBSERVED", "source": "NA", "note": "v1.1 §8.1月初編成予算は非介入原本に未収録。S2/S3は財布上限のみの上限試算"},
            {"item": "confirmed_arrivals_for_T_cap", "status": "PARTIAL", "source": "row.bg/contracts", "note": "本M1では当日在庫physをSに使用、予約/確定入荷は未反映（過大評価可能性あり）"},
            {"item": "instant_delivery_slot_separation", "status": "NOT_OBSERVED", "source": "design §4/§5.2", "note": "既存非介入原本にはv1.1即納枠/通常枠の分離記録なし。実データ重複控除検証は未実施（人工経路calc_combined_instant_and_normalでのみ検証）"},
            {"item": "origin_monthly_export_history", "status": "NOT_OBSERVED", "source": "NA", "note": "当日surplusとnominal(s-d)で在庫月数を静的算出（休止履歴なし）"},
            {"item": "household_L_mult_classification", "status": "PARTIAL", "source": "data/economy_v1/household/demand_groups.csv", "note": "PR006=season, PR021=home, PR065=lux, PR057=非民生。180/250/300%感度比較を実施"},
        ]

        _save_csv(out_dir / "gom_market_trade_probe_sensitivity_check.csv", d_rows)
        _save_csv(out_dir / "gom_market_trade_probe_rep_staged.csv", rep_staged)
        _save_csv(out_dir / "gom_market_trade_probe_summary_all.csv", all_summary)
        _save_csv(out_dir / "gom_market_trade_probe_arrival_summary.csv", arr_summary)
        _save_csv(out_dir / "gom_market_trade_probe_regional_prices.csv", reg_rows)
        _save_csv(out_dir / "gom_market_trade_probe_observability.csv", obs_rows)
        _save_csv(out_dir / "gom_market_trade_probe_l_sensitivity.csv", l_sens_rows)
        print(json.dumps({
            "counts": {
                "sensitivity_check": len(d_rows),
                "rep_staged": len(rep_staged),
                "summary_all": len(all_summary),
                "arrival_summary": len(arr_summary),
                "regional_prices": len(reg_rows),
                "observability": len(obs_rows),
                "l_sensitivity": len(l_sens_rows),
            }
        }, ensure_ascii=False, indent=2))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
