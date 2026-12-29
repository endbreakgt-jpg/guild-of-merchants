"""PR #122 Paper (PR065) & Pewterware (PR021) Trade Value Diagnostic (U0-U3).

Pure Python 3 standard library. Read-only over reused #117/#119/#121 F1 & F2 originals.
Imports MR-4 cost/path/wallet/book helpers read-only from #121 R1 (9e91f948c27458783f82460563c8acd43b02542a).
Does NOT invoke Godot, modify game code, masters, Lab, or existing audits.

Usage (from repository root; python -O is rejected):
  python3 -B others/tests/gom_c02c_paper_pewter_check.py --self-test --ref121 <path_to_121_tests_dir>
  python3 -B others/tests/gom_c02c_paper_pewter_check.py --run <handoff_extracted_dir> <out_dir> --ref121 <path_to_121_tests_dir>
"""

from __future__ import annotations

import csv
import hashlib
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
DEFAULT_REF121 = Path("/tmp/gom_pr121_work/others/tests")
REF121_SHA = "9e91f948c27458783f82460563c8acd43b02542a"

FOCUS_PIDS = ("PR065", "PR021")
EXPECTED_121_ANCHORS = {
    ("F1", "pilton_7", "PR065"): (0, 0, 0, 0, 0),
    ("F1", "pilton_7", "PR021"): (0, 0, 0, 0, 0),
    ("F1", "all_24", "PR065"): (168, 42, 0, 0, 0),
    ("F1", "all_24", "PR021"): (60, 60, 0, 0, 0),
    ("F2", "pilton_7", "PR065"): (0, 0, 0, 0, 0),
    ("F2", "pilton_7", "PR021"): (0, 0, 0, 0, 0),
    ("F2", "all_24", "PR065"): (168, 42, 0, 0, 0),
    ("F2", "all_24", "PR021"): (60, 60, 0, 0, 0),
}

SCENARIOS_BY_PID = {
    "PR065": [
        ("base", "base", 1.0, 1.0, 2),
        ("base_price_30", "both_scale", 30.0 / 24.0, 30.0 / 24.0, 2),
        ("base_price_36", "both_scale", 36.0 / 24.0, 36.0 / 24.0, 2),
        ("base_price_40", "both_scale", 40.0 / 24.0, 40.0 / 24.0, 2),
        ("size_1", "size", 1.0, 1.0, 1),
        ("bid_plus_10", "bid_only", 1.0, 1.10, 2),
        ("bid_plus_25", "bid_only", 1.0, 1.25, 2),
        ("bid_plus_50", "bid_only", 1.0, 1.50, 2),
    ],
    "PR021": [
        ("base", "base", 1.0, 1.0, 2),
        ("base_price_90", "both_scale", 90.0 / 75.0, 90.0 / 75.0, 2),
        ("size_1", "size", 1.0, 1.0, 1),
        ("bid_plus_10", "bid_only", 1.0, 1.10, 2),
        ("bid_plus_25", "bid_only", 1.0, 1.25, 2),
        ("bid_plus_50", "bid_only", 1.0, 1.50, 2),
    ],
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


def load_ref121(ref_dir: Path):
    mod_path = ref_dir / "gom_c02c_trade_value_check.py"
    _check(mod_path.is_file(), f"missing #121 reference script: {mod_path}")
    spec = importlib.util.spec_from_file_location("ref121_trade_value", mod_path)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(mod)
    return mod


def calc_breakeven_price(buy_total: float, travel_cost: float, qty: int, sale_tax_rate: float) -> float:
    _check(qty > 0 and 0.0 <= sale_tax_rate < 1.0, f"invalid breakeven args: {qty}, {sale_tax_rate}")
    return (buy_total + travel_cost) / qty / (1.0 - sale_tax_rate)


def scale_orders(sells: dict, buys: dict, pid: str, ask_mult: float, bid_mult: float) -> tuple[dict, dict]:
    if ask_mult == 1.0 and bid_mult == 1.0:
        return sells, buys
    ns = dict(sells)
    nb = dict(buys)
    for k, v in sells.items():
        if k[1] == pid:
            nv = dict(v)
            nv["price"] = v["price"] * ask_mult
            ns[k] = nv
    for k, bl in buys.items():
        if k[1] == pid:
            nb[k] = [{**b, "price": b["price"] * bid_mult} for b in bl]
    return ns, nb


def eval_all_quantities_od(
    ref,
    net,
    products: dict,
    src: str,
    dest: str,
    pid: str,
    sell_info: dict,
    buy_orders: list[dict],
    wallets: dict[str, float],
    cash: float,
    cap: int,
    closed_edges: frozenset[str],
    allowed_cities: frozenset[str] | None,
) -> dict:
    """Evaluate q=1..max_feasible, keeping loss-making and zero-profit trips too."""
    size = products[pid]["size"]
    ask = sell_info["price"]
    tax_rate = net.sale_tax(dest)
    empty_ret = net.shortest_path(dest, src, 0.0, closed_edges, allowed_cities)
    p1 = net.shortest_path(src, dest, float(size), closed_edges, allowed_cities)
    if p1 is None:
        return {"feasible": False, "has_path": False, "reason": "no_path"}
    max_by_cap = cap // size
    if max_by_cap <= 0:
        return {"feasible": False, "has_path": True, "reason": "cap_lt_size"}
    max_by_sell = sell_info["qty"]
    max_by_buy = sum(b["qty"] for b in buy_orders)
    upper = min(max_by_cap, max_by_sell, max_by_buy)
    if upper <= 0:
        return {"feasible": False, "has_path": True, "reason": "no_qty"}

    best = None
    best_ppd = None
    q_max = None
    q1 = None
    min_q_breakeven = None
    fail_reason = "unknown"

    for q in range(1, upper + 1):
        used = q * size
        p = net.shortest_path(src, dest, float(used), closed_edges, allowed_cities)
        if p is None:
            fail_reason = "no_path"
            break
        buy_total = q * ask
        t_cost = p["total"]
        if buy_total + t_cost > cash + 1e-9:
            fail_reason = "cash_lt_buy_plus_travel"
            break
        filled, gross, stax, net_rev, fills = ref.eval_sale_revenue(buy_orders, q, tax_rate, wallets)
        if filled < q:
            fail_reason = "wallet_insufficient"
            break
        profit = net_rev - buy_total - t_cost
        ppd = profit / p["days"]
        rt_cost = empty_ret["total"] if empty_ret is not None else math.inf
        rt_days = p["days"] + (empty_ret["days"] if empty_ret is not None else 0)
        rec = {
            "qty": q,
            "used": used,
            "days": p["days"],
            "hops": p["hops"],
            "routes": p["routes"],
            "cities": p["cities"],
            "buy_total": buy_total,
            "travel_part": p["travel"],
            "cargo_tax_part": p["tax"],
            "toll_part": p["toll"],
            "travel_cost": t_cost,
            "gross_rev": gross,
            "avg_sell_price": gross / q,
            "sale_tax_rate": tax_rate,
            "sale_tax": stax,
            "net_rev": net_rev,
            "net_profit": profit,
            "profit_per_day": ppd,
            "rt_empty_cost": rt_cost,
            "rt_days": rt_days,
            "rt_profit": profit - rt_cost if math.isfinite(rt_cost) else math.nan,
            "fills": fills,
            "sell_rem": max_by_sell,
            "buy_rem": max_by_buy,
            "priv_wallet": wallets["private"],
            "pub_wallet": wallets["public"],
        }
        if q == 1:
            q1 = rec
        q_max = rec
        if min_q_breakeven is None and profit >= -1e-9:
            min_q_breakeven = q
        if best is None or profit > best["net_profit"] + 1e-9:
            best = rec
        if best_ppd is None or ppd > best_ppd["profit_per_day"] + 1e-9:
            best_ppd = rec

    if best is None:
        return {"feasible": False, "has_path": (fail_reason != "no_path"), "reason": fail_reason}

    # Binding constraint at q_max
    if q_max["qty"] == max_by_cap:
        bind = "capacity"
    elif q_max["qty"] == max_by_sell:
        bind = "sell_rem"
    elif q_max["qty"] == max_by_buy:
        bind = "buy_rem"
    else:
        bind = fail_reason

    # Determine wallet-group spend share from actual best fills (NEVER sum private + public!)
    key_to_wg = {b["key"]: ref.wallet_group(b["purpose"]) for b in buy_orders}
    wg_gross = {"private": 0.0, "public": 0.0}
    for fk, fq, fp in best["fills"]:
        wg_gross[key_to_wg[fk]] += fq * fp
    tot_gross = wg_gross["private"] + wg_gross["public"]
    priv_share = (wg_gross["private"] / tot_gross) if tot_gross > 0 else 1.0
    pub_share = (wg_gross["public"] / tot_gross) if tot_gross > 0 else 0.0

    # Unconstrained breakeven quantity (fixed avg unit sell price from q_best, re-calc cost up to cap 40)
    uncon_be_q = None
    uncon_short = []
    avg_p = best["avg_sell_price"]
    for q in range(1, max_by_cap + 1):
        p = net.shortest_path(src, dest, float(q * size), closed_edges, allowed_cities)
        if p is None:
            break
        rev_net = q * avg_p * (1.0 - tax_rate)
        prof_u = rev_net - q * ask - p["total"]
        if prof_u >= -1e-9:
            uncon_be_q = q
            if q > max_by_sell:
                uncon_short.append(f"sell_rem({max_by_sell}<{q})")
            if q > max_by_buy:
                uncon_short.append(f"buy_rem({max_by_buy}<{q})")
            if q * ask + p["total"] > cash + 1e-9:
                uncon_short.append(f"cash_500({cash:.2f}<{q*ask+p['total']:.2f})")
            priv_req = q * avg_p * priv_share
            pub_req = q * avg_p * pub_share
            if priv_req > wallets["private"] + 1e-9:
                uncon_short.append(f"wallet_private({wallets['private']:.2f}<{priv_req:.2f})")
            if pub_req > wallets["public"] + 1e-9:
                uncon_short.append(f"wallet_public({wallets['public']:.2f}<{pub_req:.2f})")
            break

    be_price = calc_breakeven_price(best["buy_total"], best["travel_cost"], best["qty"], tax_rate)
    return {
        "feasible": True,
        "has_path": True,
        "q1": q1,
        "q_max": q_max,
        "q_best": best,
        "q_best_ppd": best_ppd,
        "bind_at_max": bind,
        "min_q_breakeven_in_book": min_q_breakeven,
        "breakeven_sell_price": be_price,
        "breakeven_gap": be_price - best["avg_sell_price"],
        "breakeven_gap_pct": (be_price / best["avg_sell_price"] - 1.0) * 100.0,
        "uncon_breakeven_q": uncon_be_q,
        "uncon_shortfalls": "|".join(uncon_short) if uncon_short else "none",
    }


def evaluate_product_window(
    ref,
    label: str,
    scope: str,
    allowed_cities: frozenset[str],
    pid: str,
    scenario_name: str,
    scenario_axis: str,
    ask_mult: float,
    bid_mult: float,
    size_override: int,
    snapshots: dict[int, dict],
    products_base: dict,
    net,
    *,
    day_lo: int = 120,
    day_hi: int = 179,
    check_mixed: bool = True,
) -> tuple[dict, dict | None]:
    """Run full loss-inclusive evaluation for one (label, scope, pid, scenario)."""
    products = dict(products_base)
    products[pid] = {**products_base[pid], "size": size_override}

    raw_pos_pairs = 0
    days_with_raw_pos = 0
    days_with_path = 0
    days_feasible_q1 = 0
    days_profit_ge0 = 0
    days_profit_gt0 = 0
    days_rt_gt0 = 0
    mixed_included_days = 0
    mixed_contrib_sum = 0.0
    reject_reasons: Counter = Counter()
    daily_best_profits: list[float] = []

    best_ow = None
    best_ppd = None

    for day in range(day_lo, day_hi + 1):
        snap = snapshots[day]
        closed = frozenset(snap.get("blocked_edges") or [])
        sells_raw, buys_raw = ref.parse_book(snap, products)
        sells, buys = scale_orders(sells_raw, buys_raw, pid, ask_mult, bid_mult)
        wallets_map = {c: ref.get_wallets(snap, c) for c in allowed_cities}

        # Raw positive pairs (unconstrained by surplus, matching #119/#121 exact anchor)
        raw_book = snap.get("book") or {}
        rs = [(c, float(v[2]) * ask_mult) for k, v in raw_book.items()
              for c, purp, p, side in [k.split("/")]
              if p == pid and side == "sell" and purp == "free" and c in allowed_cities and v and int(v[1]) > 0]
        rb = [(c, float(v[2]) * bid_mult) for k, v in raw_book.items()
              for c, purp, p, side in [k.split("/")]
              if p == pid and side == "buy" and c in allowed_cities and v and int(v[1]) > 0]
        rp = sum(1 for sc, a in rs for bc, b in rb if sc != bc and b > a)
        raw_pos_pairs += rp
        if rp > 0:
            days_with_raw_pos += 1

        day_best = None
        day_has_path = False
        day_ge0 = False
        day_gt0 = False
        day_rt_pos = False

        for sc in sorted(allowed_cities):
            si = sells.get((sc, pid))
            if not si:
                continue
            for bc in sorted(allowed_cities):
                if bc == sc:
                    continue
                bl = buys.get((bc, pid))
                if not bl:
                    continue
                ev = eval_all_quantities_od(
                    ref, net, products, sc, bc, pid, si, bl, wallets_map[bc],
                    ref.INIT_CASH, ref.CARGO_CAP, closed, allowed_cities,
                )
                if ev.get("has_path"):
                    day_has_path = True
                if not ev["feasible"]:
                    reject_reasons[ev["reason"]] += 1
                    continue
                qb = ev["q_best"]
                qp = ev["q_best_ppd"]
                key_tie = (day, sc, bc, qb["qty"])
                if day_best is None or (qb["net_profit"] > day_best["ev"]["q_best"]["net_profit"] + 1e-9) or (
                    abs(qb["net_profit"] - day_best["ev"]["q_best"]["net_profit"]) <= 1e-9 and key_tie < day_best["tie"]
                ):
                    day_best = {"day": day, "src": sc, "dest": bc, "tie": key_tie, "ev": ev}
                if best_ow is None or (qb["net_profit"] > best_ow["ev"]["q_best"]["net_profit"] + 1e-9) or (
                    abs(qb["net_profit"] - best_ow["ev"]["q_best"]["net_profit"]) <= 1e-9 and key_tie < best_ow["tie"]
                ):
                    best_ow = {"day": day, "src": sc, "dest": bc, "tie": key_tie, "ev": ev}
                ppd_tie = (day, sc, bc, qp["qty"])
                if best_ppd is None or (qp["profit_per_day"] > best_ppd["ev"]["q_best_ppd"]["profit_per_day"] + 1e-9) or (
                    abs(qp["profit_per_day"] - best_ppd["ev"]["q_best_ppd"]["profit_per_day"]) <= 1e-9 and ppd_tie < best_ppd["tie"]
                ):
                    best_ppd = {"day": day, "src": sc, "dest": bc, "tie": ppd_tie, "ev": ev}
                if qb["net_profit"] >= -1e-9:
                    day_ge0 = True
                if qb["net_profit"] > 1e-9:
                    day_gt0 = True
                if math.isfinite(qb["rt_profit"]) and qb["rt_profit"] > 1e-9:
                    day_rt_pos = True

        if day_has_path:
            days_with_path += 1
        if day_best is not None:
            days_feasible_q1 += 1
            daily_best_profits.append(day_best["ev"]["q_best"]["net_profit"])
            if check_mixed:
                mx = ref.eval_mixed_load_same_od(
                    net, products, day_best["src"], day_best["dest"], sells, buys,
                    wallets_map[day_best["dest"]], ref.INIT_CASH, ref.CARGO_CAP,
                    closed_edges=closed, allowed_cities=allowed_cities,
                )
                if mx is not None and pid in mx["cargo"] and len(mx["cargo"]) >= 2:
                    mixed_included_days += 1
                    mixed_contrib_sum += mx["per_item_contrib"][pid]
        if day_ge0:
            days_profit_ge0 += 1
        if day_gt0:
            days_profit_gt0 += 1
        if day_rt_pos:
            days_rt_gt0 += 1

    # Arrival re-evaluation of best_ow representative trip
    rep_row = None
    if best_ow is not None:
        ev = best_ow["ev"]
        qb = ev["q_best"]
        arr_day = best_ow["day"] + qb["days"]
        if arr_day > day_hi:
            arr_status = "out_of_range"
            arr_filled = "NA"
            arr_avg_p = "NA"
            arr_cash_diff = "NA"
            arr_unsold_cost = "NA"
        else:
            asnap = snapshots[arr_day]
            _, abuys_raw = ref.parse_book(asnap, products)
            _, abuys = scale_orders({}, abuys_raw, pid, ask_mult, bid_mult)
            awallets = ref.get_wallets(asnap, best_ow["dest"])
            afilled, agross, _atax, anet_rev, _ = ref.eval_sale_revenue(
                abuys.get((best_ow["dest"], pid), []), qb["qty"], qb["sale_tax_rate"], awallets
            )
            arr_filled = afilled
            sold_cost = qb["buy_total"] * (afilled / qb["qty"])
            arr_unsold_cost = _r4(qb["buy_total"] - sold_cost)
            arr_cash_diff = _r4(anet_rev - qb["buy_total"] - qb["travel_cost"])
            if afilled == 0:
                arr_status = "vanished"
                arr_avg_p = "NA"
            else:
                arr_avg_p = _r4(agross / afilled)
                if afilled < qb["qty"]:
                    arr_status = "partial"
                elif agross + 1e-6 < qb["gross_rev"]:
                    arr_status = "price_drop"
                else:
                    arr_status = "full_ok"
        rep_row = {
            "label": label, "scope": scope, "pid": pid, "name": products_base[pid]["name"],
            "scenario": scenario_name, "axis": scenario_axis,
            "ask_mult": _r4(ask_mult), "bid_mult": _r4(bid_mult), "size": size_override,
            "day": best_ow["day"], "src": best_ow["src"], "dest": best_ow["dest"],
            "routes": "/".join(qb["routes"]), "days": qb["days"], "hops": qb["hops"],
            "sell_rem": qb["sell_rem"], "buy_rem": qb["buy_rem"],
            "dest_priv_wallet": _r4(qb["priv_wallet"]), "dest_pub_wallet": _r4(qb["pub_wallet"]),
            "qty": qb["qty"], "used_cap": qb["used"], "bind": ev["bind_at_max"],
            "buy_unit_price": _r4(qb["buy_total"] / qb["qty"]),
            "avg_sell_price": _r4(qb["avg_sell_price"]),
            "buy_total": _r4(qb["buy_total"]),
            "travel_part": _r4(qb["travel_part"]),
            "cargo_tax_part": _r4(qb["cargo_tax_part"]),
            "toll_part": _r4(qb["toll_part"]),
            "travel_cost_total": _r4(qb["travel_cost"]),
            "sale_tax_rate": _r4(qb["sale_tax_rate"]),
            "sale_tax": _r4(qb["sale_tax"]),
            "net_rev": _r4(qb["net_rev"]),
            "net_profit": _r4(qb["net_profit"]),
            "profit_per_day": _r4(qb["profit_per_day"]),
            "rt_empty_cost": _r4(qb["rt_empty_cost"]),
            "rt_profit": _r4(qb["rt_profit"]),
            "min_q_breakeven_in_book": ev["min_q_breakeven_in_book"] if ev["min_q_breakeven_in_book"] is not None else "NA",
            "breakeven_sell_price": _r4(ev["breakeven_sell_price"]),
            "breakeven_gap": _r4(ev["breakeven_gap"]),
            "breakeven_gap_pct": _r4(ev["breakeven_gap_pct"]),
            "uncon_breakeven_q": ev["uncon_breakeven_q"] if ev["uncon_breakeven_q"] is not None else "NA",
            "uncon_shortfalls": ev["uncon_shortfalls"],
            "arr_day": arr_day, "arr_status": arr_status,
            "arr_filled_qty": arr_filled, "arr_avg_sell": arr_avg_p,
            "arr_cash_diff": arr_cash_diff, "arr_unsold_cost": arr_unsold_cost,
        }

    summary_row = {
        "label": label, "scope": scope, "pid": pid, "name": products_base[pid]["name"],
        "scenario": scenario_name, "axis": scenario_axis,
        "ask_mult": _r4(ask_mult), "bid_mult": _r4(bid_mult), "size": size_override,
        "raw_pos_pair_days": raw_pos_pairs,
        "days_with_raw_pos": days_with_raw_pos,
        "days_with_path": days_with_path,
        "days_feasible_q1": days_feasible_q1,
        "days_profit_ge0": days_profit_ge0,
        "days_profit_gt0": days_profit_gt0,
        "days_rt_gt0": days_rt_gt0,
        "mixed_included_days": mixed_included_days,
        "mixed_contrib_sum": _r4(mixed_contrib_sum),
        "median_daily_best_profit": _r4(statistics.median(daily_best_profits)) if daily_best_profits else "NA",
        "best_ow_profit": _r4(best_ow["ev"]["q_best"]["net_profit"]) if best_ow else "NA",
        "best_ow_ppd": _r4(best_ow["ev"]["q_best"]["profit_per_day"]) if best_ow else "NA",
        "best_ppd_profit": _r4(best_ppd["ev"]["q_best_ppd"]["net_profit"]) if best_ppd else "NA",
        "best_ppd_value": _r4(best_ppd["ev"]["q_best_ppd"]["profit_per_day"]) if best_ppd else "NA",
        "best_ow_day": best_ow["day"] if best_ow else "NA",
        "best_ow_od": f"{best_ow['src']}->{best_ow['dest']}" if best_ow else "NA",
        "best_ow_qty": best_ow["ev"]["q_best"]["qty"] if best_ow else "NA",
        "breakeven_sell_price": _r4(best_ow["ev"]["breakeven_sell_price"]) if best_ow else "NA",
        "breakeven_gap": _r4(best_ow["ev"]["breakeven_gap"]) if best_ow else "NA",
        "reject_counts": "|".join(f"{k}:{v}" for k, v in sorted(reject_reasons.items())) or "none",
    }
    return summary_row, rep_row


def build_chain_margins(root: Path) -> list[dict]:
    """Compute exact recipe input-cost-to-base-price spreads for Section D."""
    base_dir = root / "data/economy_v1"
    with (base_dir / "products.csv").open(encoding="utf-8-sig") as f:
        prods = {r["product_id"]: r for r in csv.DictReader(f)}
    with (base_dir / "recipes.csv").open(encoding="utf-8-sig") as f:
        recs = {(r["type_id"], r["recipe_no"]): r for r in csv.DictReader(f)}
    in_map: dict[tuple[str, str], list[tuple[str, float]]] = defaultdict(list)
    with (base_dir / "recipe_inputs.csv").open(encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            in_map[(r["type_id"], r["recipe_no"])].append((r["product_id"], float(r["qty_per_output"])))

    def row(rk, case_label, overrides):
        op = recs[rk]["output_pid"]
        out_bp = float(overrides.get(op, prods[op]["base_price"]))
        in_cost = 0.0
        parts = []
        for ip, q in in_map[rk]:
            ip_bp = float(overrides.get(ip, prods[ip]["base_price"]))
            in_cost += q * ip_bp
            parts.append(f"{ip}({prods[ip]['name']}):{q}x{ip_bp:g}")
        return {
            "recipe": f"{rk[0]}:{rk[1]}",
            "output_pid": op,
            "output_name": prods[op]["name"],
            "case": case_label,
            "output_base_price": _r4(out_bp),
            "inputs_detail": "|".join(parts),
            "input_cost_sum": _r4(in_cost),
            "raw_margin": _r4(out_bp - in_cost),
        }

    rows = [
        row(("PAPER", "1"), "paper_24_base", {"PR065": 24}),
        row(("PAPER", "1"), "paper_30", {"PR065": 30}),
        row(("PAPER", "1"), "paper_36", {"PR065": 36}),
        row(("PAPER", "1"), "paper_40", {"PR065": 40}),
        row(("BOOK", "1"), "book_paper_24_base", {"PR065": 24}),
        row(("BOOK", "1"), "book_paper_30", {"PR065": 30}),
        row(("BOOK", "1"), "book_paper_36", {"PR065": 36}),
        row(("BOOK", "1"), "book_paper_40", {"PR065": 40}),
        row(("TIN", "1"), "tin_base", {}),
        row(("PEWTER", "1"), "pewter_75_base", {"PR021": 75}),
        row(("PEWTER", "1"), "pewter_90", {"PR021": 90}),
        row(("COPPERWARE", "1"), "copperware_68_sibling", {}),
    ]
    # Exact ticket anchor checks
    bm = {r["case"]: r["raw_margin"] for r in rows}
    _check(abs(bm["book_paper_24_base"] - 24.0) < 1e-9, f"book 24 margin != 24: {bm['book_paper_24_base']}")
    _check(abs(bm["book_paper_36"] - 6.0) < 1e-9, f"book 36 margin != 6: {bm['book_paper_36']}")
    _check(abs(bm["book_paper_40"] - 0.0) < 1e-9, f"book 40 margin != 0: {bm['book_paper_40']}")
    _check(abs(bm["pewter_75_base"] - 27.0) < 1e-9, f"pewter 75 margin != 27: {bm['pewter_75_base']}")
    return rows


def run_self_test(ref) -> None:
    _check(__debug__, "Assertions required")
    products, net = ref.load_masters(REPO_ROOT)

    # 1. Exact verification ticket numerical example:
    #    buy=10, sell=15, sale_tax=10%, fixed_travel=7, cargo_tax=0 -> q=1: -3.5, q=2: 0.0, q=3: +3.5; breakeven@2 = 15.0
    class _FixedNet:
        def sale_tax(self, _c): return 0.10
        def shortest_path(self, _s, _d, _used, _cl=None, _al=None):
            return {"days": 1, "travel": 7.0, "tax": 0.0, "toll": 0.0, "total": 7.0, "routes": ("R1",), "cities": ("A", "B"), "hops": 1}

    fn = _FixedNet()
    fp = {"P": {"pid": "P", "name": "Test", "size": 1, "base_price": 10.0}}
    ev_ex = eval_all_quantities_od(
        ref, fn, fp, "A", "B", "P",
        {"qty": 3, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 3, "price": 15.0, "key": "b"}],
        {"private": 100.0, "public": 0.0},
        cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
    )
    _check(ev_ex["feasible"], "ticket example should be feasible")
    _check(abs(ev_ex["q1"]["net_profit"] - (-3.5)) < 1e-9, f"q=1 != -3.5: {ev_ex['q1']['net_profit']}")
    _check(ev_ex["min_q_breakeven_in_book"] == 2, f"min_q_be != 2: {ev_ex['min_q_breakeven_in_book']}")
    _check(abs(ev_ex["q_best"]["net_profit"] - 3.5) < 1e-9, f"q=3 != 3.5: {ev_ex['q_best']['net_profit']}")
    _check(abs(calc_breakeven_price(20.0, 7.0, 2, 0.10) - 15.0) < 1e-9, "breakeven@q=2 != 15.0")

    # 2. Loss-only trip preserved (never dropped!) & profit=0 vs infeasible distinguished
    ev_loss = eval_all_quantities_od(
        ref, fn, fp, "A", "B", "P",
        {"qty": 1, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 1, "price": 15.0, "key": "b"}],
        {"private": 100.0, "public": 0.0},
        cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
    )
    _check(ev_loss["feasible"] and abs(ev_loss["q_best"]["net_profit"] - (-3.5)) < 1e-9, "loss-only best trip lost")
    _check(ev_loss["min_q_breakeven_in_book"] is None, "loss-only should have no in-book breakeven")

    ev_infeas = eval_all_quantities_od(
        ref, fn, fp, "A", "B", "P",
        {"qty": 1, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 1, "price": 15.0, "key": "b"}],
        {"private": 100.0, "public": 0.0},
        cash=16.0, cap=40, closed_edges=frozenset(), allowed_cities=None,  # 10+7 > 16
    )
    _check(not ev_infeas["feasible"] and ev_infeas["has_path"] is True and ev_infeas["reason"] == "cash_lt_buy_plus_travel", "cash reserve check failed")

    # 3. Missing wallet rejected, shared wallet respected across multiple orders
    try:
        eval_all_quantities_od(
            ref, fn, fp, "A", "B", "P",
            {"qty": 1, "price": 10.0, "key": "s"},
            [{"purpose": "household", "qty": 1, "price": 15.0, "key": "b"}],
            {"private": math.nan, "public": 0.0},
            cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
        )
    except AssertionError:
        pass
    else:
        raise AssertionError("missing wallet should raise AssertionError")

    ev_shared_w = eval_all_quantities_od(
        ref, fn, fp, "A", "B", "P",
        {"qty": 5, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 3, "price": 15.0, "key": "b1"},
         {"purpose": "business", "qty": 3, "price": 14.0, "key": "b2"}],
        {"private": 59.0, "public": 999.0},  # private only covers 3*15 + 1*14 = 59 (q_max=4), public must NOT be mixed!
        cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
    )
    _check(ev_shared_w["feasible"] and ev_shared_w["q_max"]["qty"] == 4, f"shared wallet multi-order failed: {ev_shared_w.get('q_max')}")

    # 4. q_max != q_best (second order bid below cost+tax reduces total profit)
    ev_diff_q = eval_all_quantities_od(
        ref, fn, fp, "A", "B", "P",
        {"qty": 4, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 2, "price": 20.0, "key": "b1"},
         {"purpose": "business", "qty": 2, "price": 5.0, "key": "b2"}],
        {"private": 500.0, "public": 0.0},
        cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
    )
    _check(ev_diff_q["feasible"] and ev_diff_q["q_max"]["qty"] == 4 and ev_diff_q["q_best"]["qty"] == 2,
           f"q_max != q_best failed: q_max={ev_diff_q['q_max']['qty']} q_best={ev_diff_q['q_best']['qty']}")

    # 5. Full capacity binding, closed route, empty return cost, and per-wallet unconstrained breakeven
    ev_cap = eval_all_quantities_od(
        ref, net, {"P": {"pid": "P", "name": "T", "size": 10, "base_price": 10.0}},
        "RE0001", "RE0003", "P",
        {"qty": 10, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 10, "price": 20.0, "key": "b"}],
        {"private": 1000.0, "public": 0.0},
        cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
    )
    _check(ev_cap["feasible"] and ev_cap["q_max"]["qty"] == 4 and ev_cap["bind_at_max"] == "capacity", "capacity binding failed")
    _check(abs(ev_cap["q_best"]["rt_empty_cost"] - 3.10) < 1e-9, "empty return cost mismatch")
    ev_closed = eval_all_quantities_od(
        ref, net, {"P": {"pid": "P", "name": "T", "size": 2, "base_price": 10.0}},
        "RE0001", "RE0003", "P",
        {"qty": 1, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 1, "price": 20.0, "key": "b"}],
        {"private": 1000.0, "public": 0.0},
        cash=500.0, cap=40, closed_edges=frozenset({"RT04"}), allowed_cities=frozenset({"RE0001", "RE0003"}),
    )
    _check(not ev_closed["feasible"] and ev_closed["has_path"] is False and ev_closed["reason"] == "no_path", "closed edge check failed")

    # Unconstrained breakeven MUST separate private vs public wallet (private=20, public=1000, household order)
    ev_wsep = eval_all_quantities_od(
        ref, fn, fp, "A", "B", "P",
        {"qty": 1, "price": 10.0, "key": "s"},
        [{"purpose": "household", "qty": 1, "price": 15.0, "key": "b"}],
        {"private": 20.0, "public": 1000.0},
        cash=500.0, cap=40, closed_edges=frozenset(), allowed_cities=None,
    )
    _check(ev_wsep["uncon_breakeven_q"] == 2 and "wallet_private(" in ev_wsep["uncon_shortfalls"] and "wallet_public" not in ev_wsep["uncon_shortfalls"],
           f"R1-2 wallet separation in uncon_breakeven failed: {ev_wsep['uncon_shortfalls']}")

    # 6. R1-1 & arrival re-eval (partial / vanished / out_of_range) via evaluate_product_window()
    all_priv = {c: 500.0 for c in net.cities}
    all_pub = {c: 0.0 for c in net.cities}
    old_cash = ref.INIT_CASH
    try:
        ref.INIT_CASH = 1.0  # force cash_lt_buy_plus_travel even though RT04 exists
        sr_np, _ = evaluate_product_window(
            ref, "ART", "pilton_7", frozenset({"RE0001", "RE0003"}), "PR065", "base", "base", 1.0, 1.0, 2,
            {120: {"book": {"RE0001/free/PR065/sell": [1, 2, 24.0, 120], "RE0003/household/PR065/buy": [2, 2, 30.0, 120]},
                   "stock": {"RE0001": {"PR065": [5.0, 0.0, 0.0, 5.0]}}, "funds": {"private": all_priv, "public": all_pub}, "blocked_edges": []}},
            products, net, day_lo=120, day_hi=120, check_mixed=False,
        )
        _check(sr_np["days_with_path"] == 1 and sr_np["days_feasible_q1"] == 0, f"R1-1 days_with_path wrong: {sr_np}")
    finally:
        ref.INIT_CASH = old_cash

    # Arrival: partial (2 -> 1), vanished (2 -> 0), out_of_range (day_hi == dep_day)
    base_d = {"book": {"RE0001/free/PR065/sell": [1, 2, 24.0, 120], "RE0003/household/PR065/buy": [2, 2, 30.0, 120]},
              "stock": {"RE0001": {"PR065": [5.0, 0.0, 0.0, 5.0]}}, "funds": {"private": all_priv, "public": all_pub}, "blocked_edges": []}
    _, rr_part = evaluate_product_window(
        ref, "ART", "pilton_7", frozenset({"RE0001", "RE0003"}), "PR065", "base", "base", 1.0, 1.0, 2,
        {120: base_d, 121: {"book": {"RE0003/household/PR065/buy": [2, 1, 30.0, 121]}, "stock": {}, "funds": {"private": all_priv, "public": all_pub}, "blocked_edges": []}},
        products, net, day_lo=120, day_hi=121, check_mixed=False,
    )
    _check(rr_part is not None and rr_part["arr_status"] == "partial" and rr_part["arr_filled_qty"] == 1, f"arrival partial wrong: {rr_part}")
    _, rr_van = evaluate_product_window(
        ref, "ART", "pilton_7", frozenset({"RE0001", "RE0003"}), "PR065", "base", "base", 1.0, 1.0, 2,
        {120: base_d, 121: {"book": {}, "stock": {}, "funds": {"private": all_priv, "public": all_pub}, "blocked_edges": []}},
        products, net, day_lo=120, day_hi=121, check_mixed=False,
    )
    _check(rr_van is not None and rr_van["arr_status"] == "vanished" and rr_van["arr_filled_qty"] == 0, f"arrival vanished wrong: {rr_van}")
    _, rr_oor = evaluate_product_window(
        ref, "ART", "pilton_7", frozenset({"RE0001", "RE0003"}), "PR065", "base", "base", 1.0, 1.0, 2,
        {120: base_d}, products, net, day_lo=120, day_hi=120, check_mixed=False,
    )
    _check(rr_oor is not None and rr_oor["arr_status"] == "out_of_range", f"arrival out_of_range wrong: {rr_oor}")

    # 7. Both-side scale vs bid-only scale vs size 2->1 cargo tax
    s_in = {("A", "PR065"): {"qty": 1, "price": 24.0, "key": "s"}}
    b_in = {("B", "PR065"): [{"purpose": "household", "qty": 1, "price": 28.0, "key": "b"}]}
    s_both, b_both = scale_orders(s_in, b_in, "PR065", 1.5, 1.5)
    s_bid, b_bid = scale_orders(s_in, b_in, "PR065", 1.0, 1.5)
    _check(abs(s_both[("A", "PR065")]["price"] - 36.0) < 1e-9 and abs(b_both[("B", "PR065")][0]["price"] - 42.0) < 1e-9, "both_scale wrong")
    _check(abs(s_bid[("A", "PR065")]["price"] - 24.0) < 1e-9 and abs(b_bid[("B", "PR065")][0]["price"] - 42.0) < 1e-9, "bid_only wrong")
    p_sz2 = net.shortest_path("RE0001", "RE0003", 2.0)
    p_sz1 = net.shortest_path("RE0001", "RE0003", 1.0)
    _check(p_sz1["tax"] < p_sz2["tax"], "size 2->1 should reduce cargo tax")

    # 8. Chain margins exact anchor check (book 24/6/0, pewter 27)
    _ = build_chain_margins(REPO_ROOT)

    print("PR122 PAPER-PEWTER CHECK SELF-TEST PASS (ticket-ex, loss-only, R1-1-has_path, q_max!=q_best, shared-wallet, cap/closed/empty-ret, wallet-sep-uncon, arr-partial/vanish/oor, both-vs-bid-scale, size-tax, chain-24/6/0/27)")


def main() -> int:
    args = sys.argv[1:]
    ref_dir = DEFAULT_REF121
    if "--ref121" in args:
        i = args.index("--ref121")
        ref_dir = Path(args[i + 1])
        args = args[:i] + args[i + 2:]
    ref = load_ref121(ref_dir)

    if args == ["--self-test"]:
        run_self_test(ref)
        return 0
    if len(args) == 3 and args[0] == "--run":
        handoff_dir = Path(args[1])
        out_dir = Path(args[2])
        out_dir.mkdir(parents=True, exist_ok=True)
        products, net = ref.load_masters(REPO_ROOT)
        u0 = ref.verify_u0(handoff_dir)
        all_cities = frozenset(net.cities.keys())

        sum_rows = []
        rep_rows = []
        anchor_check = {}
        for label in ("F1", "F2"):
            snaps, _meta = ref.load_snapshots(u0[label]["jsonl"], label)
            for scope, allowed in (("pilton_7", ref.PILTON_CITIES), ("all_24", all_cities)):
                for pid in FOCUS_PIDS:
                    for sc_name, sc_axis, am, bm, sz in SCENARIOS_BY_PID[pid]:
                        sr, rr = evaluate_product_window(
                            ref, label, scope, allowed, pid,
                            sc_name, sc_axis, am, bm, sz,
                            snaps, products, net,
                            day_lo=120, day_hi=179, check_mixed=True,
                        )
                        sum_rows.append(sr)
                        if rr is not None:
                            rep_rows.append(rr)
                        if sc_name == "base":
                            got = (sr["raw_pos_pair_days"], sr["days_with_raw_pos"], sr["days_profit_gt0"], sr["days_rt_gt0"], sr["mixed_included_days"])
                            exp = EXPECTED_121_ANCHORS[(label, scope, pid)]
                            _check(got == exp, f"#121 anchor mismatch {(label, scope, pid)}: got {got} != exp {exp}")
                            anchor_check[f"{label}/{scope}/{pid}"] = {"got": got, "expected": exp, "match": True}
        chain_rows = build_chain_margins(REPO_ROOT)

        _save_csv(out_dir / "gom_c02c_paper_pewter_scenarios.csv", sum_rows)
        _save_csv(out_dir / "gom_c02c_paper_pewter_rep_trips.csv", rep_rows)
        _save_csv(out_dir / "gom_c02c_paper_pewter_chain.csv", chain_rows)
        print(json.dumps({
            "ref121_sha": REF121_SHA,
            "anchors_121": anchor_check,
            "counts": {"scenarios": len(sum_rows), "rep_trips": len(rep_rows), "chain": len(chain_rows)},
        }, ensure_ascii=False, indent=2))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
