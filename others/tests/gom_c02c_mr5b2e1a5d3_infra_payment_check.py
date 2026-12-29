"""5d-3 independent full-account ledger, physical stock, escrow separation & comparison auditor.

Run from repository root with python3 -B (assertions enabled; python -O is rejected):
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py <trace.jsonl> <arrival|dispatch>
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py --audit-full <run.jsonl> <run.log> <arrival|dispatch> <label>
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py --compare <A_jsonl> <A_log> <B_jsonl> <B_log> <out_prefix>
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py --parity <B_jsonl> <B_quiet_jsonl> <B_light_jsonl> <n>
"""

from __future__ import annotations

import csv
import hashlib
import json
import math
import subprocess
import sys
from collections import Counter, defaultdict
from math import ceil
from pathlib import Path
from statistics import mean, median

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

TESTS_DIR = Path(__file__).resolve().parent
if str(TESTS_DIR) not in sys.path:
    sys.path.insert(0, str(TESTS_DIR))

ABS_TOL = 1e-7
EXPECTED_MASTER = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
EXPECTED_SEED = 40401
EXPECTED_RNG = 197902706
EXPECTED_TOTAL_CASH = 94700.0
EXPECTED_60D_UPDATES = 60
OMIT_WALL = {"us", "usec", "elapsed", "match_usec", "session", "usec_quote", "usec_search"}
LIGHT_DROP = {"detail", "npc", "arrivals", "flows", "decisions", "morning", "projection"}


def _require_asserts() -> None:
    if not __debug__:
        raise RuntimeError("Assertions required: do not run with python -O")


def _close(a: float, b: float, msg: str, tol: float = ABS_TOL) -> None:
    if abs(a - b) > tol:
        raise AssertionError(f"{msg}: expected={b:.10f}, actual={a:.10f}, diff={abs(a - b):.10e}")


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _stats(xs: list[float]) -> dict:
    vals = sorted(x for x in xs if x is not None)
    if not vals:
        return {"p50": "NA", "p90": "NA", "p95": "NA", "max": "NA", "mean": "NA"}
    return {
        "p50": median(vals),
        "p90": vals[ceil(0.90 * len(vals)) - 1],
        "p95": vals[ceil(0.95 * len(vals)) - 1],
        "max": max(vals),
        "mean": round(mean(vals), 4),
    }


def _row_accounts(row: dict) -> Counter:
    f = row["funds"]
    _check(not f.get("treasury"), "non-empty treasury")
    out: Counter = Counter({("player", "YOU"): float(f["player"])})
    for k in ("private", "public"):
        for city, val in f[k].items():
            out[("city_" + k, city)] = float(val)
    fleet = row.get("fleet") if "fleet" in row else f.get("fleet", [])
    for a in fleet:
        out[("npc", a["id"])] = float(a["cash"])
    _check(all(v >= -ABS_TOL for v in out.values()), f"negative account balance: {[(k, v) for k, v in out.items() if v < -ABS_TOL]}")
    return out


def _apply_transfer(money: Counter, source, target, amount: float) -> None:
    money[tuple(source[:2])] -= float(amount)
    money[tuple(target[:2])] += float(amount)


def _apply_travel(money: Counter, actor: str, r: dict) -> None:
    _apply_transfer(money, ("npc", actor), ("city_private", r["dest"]), r["travel"])
    _apply_transfer(money, ("npc", actor), ("city_public", r["dest"]), r["tax"] + r["toll"])


def _apply_non_infra_activity(row: dict, money: Counter) -> None:
    for e in row.get("arrivals", []):
        for j in e["trip"]["jobs"]:
            money[("city_private", j["src"])] += float(j["goods"])
            money[("npc", e["actor"])] += float(j["reward"])
    for e in row.get("npc", []):
        a = e["actor"]
        if "trip" in e:
            _apply_travel(money, a, e["trip"]["fare"])
            for j in e["trip"]["jobs"]:
                money[tuple(j["payer"][:2])] -= float(j["goods"])
                money[tuple(j["reward_payer"][:2])] -= float(j["reward"])
        elif "edge" in e:
            _apply_travel(money, a, e)
        elif "side" in e:
            if e["side"] == "sell":
                _apply_transfer(money, ("npc", a), ("city_private", e["city"]), e["gross"])
            else:
                _apply_transfer(money, e["payer"], ("npc", a), e["gross"])
                _apply_transfer(money, ("npc", a), ("city_public", e["city"]), e["tax"])


def _apply_relay_events(
    prev: dict,
    row: dict,
    money: Counter,
    ledgers: dict[str, Counter],
) -> None:
    prev_ev_len = len(prev.get("events", []))
    events = row.get("events", [])
    for e in events[prev_ev_len:]:
        _check(e["day"] == row["day"], f"relay event day mismatch: {e}")
        pid = str(e["id"])
        p = row["contracts"][pid]
        pockets = ledgers.setdefault(pid, Counter())
        for a, b, n, _kind in e["legs"]:
            _check(n >= 0, f"negative relay leg: {e}")
            for sign, ref in [(-1, a), (1, b)]:
                if ref[0] == "escrow":
                    _check(ref[1] == f"mr5b2a:{pid}" and ref[2] in p["cash"], f"bad relay escrow: {ref}")
                    pockets[ref[2]] += sign * float(n)
                else:
                    money[tuple(ref[:2])] += sign * float(n)
            _check(min(pockets.values(), default=0.0) >= -ABS_TOL, f"negative relay pocket: {pockets}")
        for key, val in e["cash"].items():
            _close(float(val), float(pockets[key]), f"day {row['day']} relay {pid} pocket {key}")


def audit_trace(rows: list[dict], expected_mode: str, check_full_stock: bool = False) -> dict:
    """Reconstructs per-account balances, separate goods/freight escrow, and per-job payment ledger.

    Works on both compact T1/synthetic traces and full 60d JSONL traces.
    Detects wrong recipient, double settlement, and phantom refund even when total cash is conserved.
    """
    _require_asserts()
    _check(expected_mode in ("arrival", "dispatch"), f"bad expected_mode: {expected_mode}")
    init = rows[0]
    _check(init.get("initial") is True, "first row must have initial=True")
    _check(init.get("payment_mode") == expected_mode, f"init mode mismatch: {init.get('payment_mode')} != {expected_mode}")

    money = _row_accounts(init)
    init_total = sum(money.values())
    has_stock = check_full_stock and ("stock" in init and "player" in init and "book" in init)

    # Physical stock tracking when full trace columns exist
    stock_totals: Counter = Counter()
    created_keys: tuple[str, ...] = ()
    consumed_keys: tuple[str, ...] = ()
    if has_stock:
        from gom_c02c_mr3_regional_price_check import CONSUMED, CREATED
        created_keys, consumed_keys = CREATED, CONSUMED
        for items in init["stock"].values():
            for product, (_free, _asg, _prot, qty) in items.items():
                stock_totals[product] += float(qty)
        for a in init.get("fleet", []) + [init["player"]]:
            for product, q in (a.get("cargo") or {}).items():
                stock_totals[product] += float(q)
        for j in (init.get("bg") or {}).values():
            stock_totals[j["pid"]] += float(j["quantity"])
        for p in (init.get("contracts") or {}).values():
            if p["state"] != "delivered":
                stock_totals[p["pid"]] += float(p["quantity"])

    jobs: dict[str, dict] = {}
    paid_goods: dict[str, dict] = {}
    freight_escrow_job: dict[str, float] = {}
    goods_escrow_job: dict[str, float] = {}
    relay_ledgers: dict[str, Counter] = {}
    prev = init
    prev_bg = dict(init.get("bg") or {})

    total_shipped = 0
    total_delivered = 0
    total_goods_paid_ship = 0.0
    total_goods_paid_delivery = 0.0
    daily_escrow: list[dict] = []

    for line_no, r in enumerate(rows[1:], start=2):
        day = r["day"]
        s = r.get("shipment") or {}
        t = r.get("received") or {}

        # Non-infra flows & relay events (per-account)
        _apply_non_infra_activity(r, money)
        _apply_relay_events(prev, r, money, relay_ledgers)

        # Verify shipment mode marker
        if expected_mode == "dispatch":
            _check(s.get("payment_mode") == "dispatch", f"line {line_no} day {day}: missing dispatch marker")
        else:
            _check("payment_mode" not in s, f"line {line_no} day {day}: unexpected payment_mode in arrival")

        day_goods_ship = 0.0
        day_goods_del = 0.0

        # 1) Shipment events
        for j in s.get("jobs", []):
            jid = str(j["job_id"])
            _check(jid not in jobs, f"line {line_no} day {day}: duplicate shipment job_id={jid}")
            goods = float(j["goods"])
            fee = float(j["fee"])
            _close(goods, float(j["ask"]), f"line {line_no} job {jid} goods!=ask")
            payer = tuple(j["payer"][:2])
            seller = ("city_private", j["src"])
            money[payer] -= goods + fee
            if expected_mode == "dispatch":
                _check(j.get("payment_mode") == "dispatch", f"line {line_no} job {jid}: wrong payment_mode")
                _close(float(j["reserved_goods"]), 0.0, f"line {line_no} job {jid}: B goods escrow leak")
                _check(jid not in paid_goods, f"line {line_no} job {jid}: double goods payment")
                money[seller] += goods
                paid_goods[jid] = {"day": s["day"], "to": j["src"], "amount": goods, "stage": "ship", "payer": list(payer)}
                total_goods_paid_ship += goods
                day_goods_ship += goods
                goods_escrow_job[jid] = 0.0
            else:
                _check(j.get("payment_mode", "arrival") == "arrival", f"line {line_no} job {jid}: mode leak")
                _close(float(j["reserved_goods"]), goods, f"line {line_no} job {jid}: A reserved_goods!=goods")
                goods_escrow_job[jid] = goods
            freight_escrow_job[jid] = fee
            jobs[jid] = {
                "src": j["src"], "dest": j["dest"], "pid": j["pid"],
                "goods": goods, "fee": fee, "ship_day": s["day"],
                "eta": j["eta"], "state": "open", "payer": list(payer),
                "purpose": j.get("purpose", ""), "wait_since": None,
            }
            total_shipped += 1

        # 2) Intermediate/final edge freight settlements
        for edge_ev in t.get("edges", []):
            jid_i, _eid, ca, cb, h1, h2 = edge_ev
            jid = str(jid_i)
            _check(jid in freight_escrow_job, f"line {line_no} day {day}: freight for unknown job {jid}")
            h1f = float(h1)
            h2f = float(h2)
            freight_escrow_job[jid] -= h1f + h2f
            money[("city_private", ca)] += h1f
            money[("city_private", cb)] += h2f
            _check(freight_escrow_job[jid] >= -ABS_TOL, f"line {line_no} job {jid}: negative freight escrow")

        # 3) Final arrivals
        for j in t.get("jobs", []):
            jid = str(j["job_id"])
            _check(jid in jobs and jobs[jid]["state"] == "open", f"line {line_no} day {day}: duplicate/unknown delivery {jid}")
            goods = float(j["goods"])
            _close(goods, jobs[jid]["goods"], f"line {line_no} job {jid}: goods mutated on delivery")
            _check(j["src"] == jobs[jid]["src"], f"line {line_no} job {jid}: src mutated on delivery")
            _close(float(j["reserved_goods"]), 0.0, f"line {line_no} job {jid}: non-zero reserved_goods on delivery")
            _close(freight_escrow_job[jid], 0.0, f"line {line_no} job {jid}: leftover freight escrow on delivery")
            if expected_mode == "dispatch":
                _check(j.get("payment_mode") == "dispatch", f"line {line_no} job {jid}: mode mismatch on delivery")
                _check(jid in paid_goods and paid_goods[jid]["stage"] == "ship", f"line {line_no} job {jid}: unpaid at ship")
                _check(not j.get("paid_on_delivery"), f"line {line_no} job {jid}: double pay flag at delivery")
                _check(not j.get("refunded"), f"line {line_no} job {jid}: phantom refund flag at delivery")
            else:
                _check(jid not in paid_goods, f"line {line_no} job {jid}: double goods payment")
                money[("city_private", j["src"])] += goods
                paid_goods[jid] = {"day": day, "to": j["src"], "amount": goods, "stage": "delivery", "payer": jobs[jid]["payer"]}
                total_goods_paid_delivery += goods
                day_goods_del += goods
                goods_escrow_job[jid] = 0.0
            jobs[jid]["state"] = "delivered"
            jobs[jid]["delivered_day"] = day
            total_delivered += 1

        # 4) Verify live bg escrow separation (goods vs freight) and receipts
        bg = r["bg"]
        rcpts = r["receipts"]
        open_ids = {jid for jid, meta in jobs.items() if meta["state"] == "open"}
        _check(set(bg.keys()) == open_ids, f"line {line_no} day {day}: bg keys mismatch open_ids")
        bg_goods_sum = 0.0
        bg_freight_sum = 0.0
        for jid, j in bg.items():
            _check(jid in rcpts, f"line {line_no} day {day}: missing receipt for bg {jid}")
            _check(j["src"] == jobs[jid]["src"], f"line {line_no} day {day}: origin mutated for {jid}")
            rg = float(j["reserved_goods"])
            fr = float(j["freight"])
            _close(rg, goods_escrow_job[jid], f"line {line_no} day {day} job {jid} goods_escrow")
            _close(fr, freight_escrow_job[jid], f"line {line_no} day {day} job {jid} freight_escrow")
            if expected_mode == "dispatch":
                _check(j.get("payment_mode") == "dispatch", f"line {line_no} day {day} job {jid}: bg mode mismatch")
                _close(rg, 0.0, f"line {line_no} day {day} job {jid} B goods_escrow must be 0")
            else:
                _check(j.get("payment_mode", "arrival") == "arrival", f"line {line_no} day {day} job {jid}: bg mode leak")
            bg_goods_sum += rg
            bg_freight_sum += fr

        # 5) STRICT PER-ACCOUNT RECONCILIATION (catches wrong recipient, double pay, phantom refund even when total cash matches!)
        actual_accounts = _row_accounts(r)
        all_accts = set(actual_accounts.keys()) | set(money.keys())
        for acct in sorted(all_accts):
            _close(actual_accounts[acct], money[acct], f"line {line_no} day {day} account {acct}")

        # 6) Total cash including separate bg escrows + active carrier_job/contract escrows
        cur_fleet = r.get("fleet") if "fleet" in r else r["funds"].get("fleet", [])
        carrier_escrow = 0.0
        for a in cur_fleet:
            cj = a.get("carrier_job") or {}
            for item in cj.get("jobs", []):
                carrier_escrow += float(item.get("reserved_goods", 0.0)) + float(item.get("reserved_reward", 0.0))
        relay_escrow = sum(
            sum(float(v) for v in (ct.get("cash") or {}).values())
            for ct in (r.get("contracts") or {}).values()
        )
        cur_total = sum(actual_accounts.values()) + bg_goods_sum + bg_freight_sum + carrier_escrow + relay_escrow
        _close(cur_total, init_total, f"line {line_no} day {day} total cash conservation")

        # 7) Full physical stock + exact receipts check when stock columns exist
        if has_stock:
            for items in (r.get("flows") or {}).values():
                for product, fv in items.items():
                    stock_totals[product] += sum(float(fv[k]) for k in created_keys) - sum(float(fv[k]) for k in consumed_keys)
            actual_stock: Counter = Counter()
            claims: dict[str, dict] = {}
            for items in r["stock"].values():
                for product, (free, assigned, protected, qty) in items.items():
                    _close(float(free) + sum(float(v) for v in assigned.values()), float(qty), f"day {day} stock {product}")
                    _check(float(free) >= -1e-8 and float(protected) <= float(free) + 1e-8, f"day {day} stock bounds {product}")
                    actual_stock[product] += float(qty)
            for k, (_oid, n, _p, _d) in r["book"].items():
                city_b, _role_b, product_b, side_b = k.split("/")
                if side_b == "sell":
                    free_b, _asg_b, prot_b, _qty_b = r["stock"][city_b][product_b]
                    _check(float(n) <= float(free_b) - float(prot_b) + 1e-8, f"day {day} book sell exceeds free-prot: {k}")
            all_jobs = list(bg.values())
            for a in cur_fleet + [r["player"]]:
                for product, q in (a.get("cargo") or {}).items():
                    actual_stock[product] += float(q)
                all_jobs.extend((a.get("carrier_job") or {}).get("jobs", []))
            for j in all_jobs:
                actual_stock[j["pid"]] += float(j["quantity"])
            for p in (r.get("contracts") or {}).values():
                if p["state"] != "delivered":
                    actual_stock[p["pid"]] += float(p["quantity"])
                    all_jobs.append(p)
            for j in all_jobs:
                jk = str(j["job_id"])
                _check(jk not in claims, f"day {day} duplicate claim {jk}")
                claims[jk] = {
                    "id": j["job_id"], "city": j["dest"], "key": j["buy"],
                    "buy_id": j["buy_id"], "purpose": j["purpose"], "pid": j["pid"],
                    "eta": j["eta"], "remaining": j["quantity"], "state": "reserved",
                }
            _check(rcpts == claims, f"day {day} receipts mismatch exact claims")
            for prod in set(actual_stock.keys()) | set(stock_totals.keys()):
                _close(actual_stock[prod], stock_totals[prod], f"day {day} physical stock {prod}")

        daily_escrow.append({
            "day": day,
            "goods_escrow": round(bg_goods_sum, 6),
            "freight_escrow": round(bg_freight_sum, 6),
            "goods_paid_ship": round(day_goods_ship, 6),
            "goods_paid_delivery": round(day_goods_del, 6),
            "total_cash": round(cur_total, 6),
            "open_jobs": len(bg),
        })
        prev = r
        prev_bg = bg

    if expected_mode == "dispatch":
        _check(len(paid_goods) == total_shipped, "dispatch: len(paid_goods) != total_shipped")
        _close(total_goods_paid_delivery, 0.0, "dispatch must not pay goods on delivery")
    else:
        _check(len(paid_goods) == total_delivered, "arrival: len(paid_goods) != total_delivered")
        _close(total_goods_paid_ship, 0.0, "arrival must not pay goods on ship")

    return {
        "mode": expected_mode,
        "shipped": total_shipped,
        "delivered": total_delivered,
        "open_end": len(prev_bg),
        "goods_paid_ship": round(total_goods_paid_ship, 6),
        "goods_paid_delivery": round(total_goods_paid_delivery, 6),
        "goods_escrow_end": round(sum(goods_escrow_job.values()), 6),
        "freight_escrow_end": round(sum(freight_escrow_job.values()), 6),
        "daily_escrow": daily_escrow,
        "jobs": jobs,
        "paid_goods": paid_goods,
    }


def count_coal_14_16(jobs: list[dict], coal_pid: str, iron_purpose: str) -> tuple[int, int]:
    """Counts RE0014->RE0016 charcoal jobs: (all_purposes, exact_iron_purpose_only)."""
    total_coal = 0
    iron_coal = 0
    for j in jobs:
        if j["src"] == "RE0014" and j["dest"] == "RE0016" and j["pid"] == coal_pid:
            total_coal += 1
            if j["purpose"] == iron_purpose:
                iron_coal += 1
    return total_coal, iron_coal


def validate_day_sequence(
    rows: list[dict],
    initial_day: int,
    expected_updates: int,
    footer: dict,
    expected_rng: int = EXPECTED_RNG,
) -> None:
    """Enforces exact row count, contiguous daily sequence, and terminal footer day."""
    _check(expected_updates > 0, f"expected_updates must be positive: {expected_updates}")
    expected_days = list(range(initial_day + 1, initial_day + 1 + expected_updates))
    actual_days = [r.get("day") for r in rows]
    _check(len(rows) == expected_updates, f"Expected {expected_updates} updates, got {len(rows)}")
    if actual_days != expected_days:
        seen: set[int] = set()
        dups: list[int] = []
        for d in actual_days:
            if d in seen:
                dups.append(d)
            seen.add(d)
        missing = [d for d in expected_days if d not in seen]
        extra = [d for d in actual_days if d not in expected_days]
        raise AssertionError(
            f"Day sequence mismatch: expected {expected_days[0]}..{expected_days[-1]} ({expected_updates}d), "
            f"got {len(actual_days)} rows, missing={missing[:5]}, dups={dups[:5]}, extra={extra[:5]}"
        )
    expected_footer = {"complete": True, "day": initial_day + expected_updates, "rng": expected_rng}
    _check(footer == expected_footer, f"bad footer: expected={expected_footer}, actual={footer}")


def load_full_run(jsonl_path: Path, log_path: Path, expected_mode: str, n: int | None = None) -> tuple[dict, list[dict], dict, str]:
    _require_asserts()
    log_text = log_path.read_text(encoding="utf-8")
    _check("ERROR" not in log_text, f"ERROR in log: {log_path}")
    _check("4.3.stable.official.77dcf97d8" in log_text, f"Wrong Godot version in log: {log_path}")
    with jsonl_path.open("rb") as f:
        sha = hashlib.file_digest(f, "sha256").hexdigest()
    with jsonl_path.open(encoding="utf-8") as f:
        h, *rows, ft = map(json.loads, f)
    expected_n = len(rows) if n is None else n
    validate_day_sequence(rows, 119, expected_n, ft, EXPECTED_RNG)
    _check(f"autonomy PASS {119 + expected_n}" in log_text, f"Missing autonomy PASS {119 + expected_n} in {log_path}")
    _check(h["master"]["fingerprint"] == EXPECTED_MASTER, "master fingerprint mismatch")
    _check(h["geo"] == EXPECTED_GEO, "geo fingerprint mismatch")
    _check(h["seed"] == EXPECTED_SEED, f"seed mismatch: {h['seed']}")
    _check(h["scale"] == "infra8", f"scale mismatch: {h['scale']}")
    _check(h["initial"]["day"] == 119 and not h["initial"]["bg"], "bad initial state")
    q = h["initial"]["launch"]["queue"]
    for k, v in [("mode", "i7"), ("factor", 4), ("preserve", True), ("threshold", 7), ("capacity_unit", "16ticks"), ("origin_mode", True)]:
        _check(q.get(k) == v, f"queue setting mismatch {k}: {q.get(k)} != {v}")
    if expected_mode == "dispatch":
        _check(q.get("payment_mode") == "dispatch", f"missing dispatch queue payment_mode: {q}")
    else:
        _check(q.get("payment_mode", "arrival") == "arrival", f"unexpected arrival queue payment_mode: {q}")
    return h, rows, ft, sha


def audit_full_file(
    jsonl_path: Path,
    log_path: Path,
    expected_mode: str,
    label: str,
    expected_updates: int | None = None,
) -> dict:
    """Strict full-period audit: day continuity + 58 accounts + physical stock + receipts + separate escrow + origin_ticks + per-job payment."""
    h, rows, ft, sha = load_full_run(jsonl_path, log_path, expected_mode, n=expected_updates)
    # Build synthetic initial wrapper compatible with audit_trace
    init_row = dict(h["initial"])
    init_row["initial"] = True
    init_row["payment_mode"] = expected_mode
    res = audit_trace([init_row] + rows, expected_mode, check_full_stock=True)

    # Extra 60d origin-keyed 16-tick capacity & fee/route/price invariants
    from gom_c02c_mr5b2e1a5a_infra_audit import route as calc_route, sizes as item_sizes
    prev_ot: dict[str, int] = {}
    for r in rows:
        day = r["day"]
        s = r["shipment"]
        _check(r.get("capacity_unit") == "16ticks", f"day {day}: capacity_unit != 16ticks")
        ot = r.get("origin_ticks") or {}
        for okey, rec in ot.items():
            prev_v = int(rec["prev"])
            added = int(rec["added"])
            ovf = int(rec["overflow"])
            used = int(rec["used"])
            closing = int(rec["closing"])
            _check(closing >= 0, f"day {day} {okey}: negative closing ticks")
            _check(prev_v + added - ovf - used == closing, f"day {day} {okey}: tick conservation mismatch")
            if okey in prev_ot:
                _check(prev_v == prev_ot[okey], f"day {day} {okey}: prev_bal != prior closing")
            prev_ot[okey] = closing
        for j in s["jobs"]:
            p = calc_route(j["src"], j["dest"])
            _check(all(j["path"][k] == v for k, v in p.items()), f"day {day} job {j['job_id']}: route mismatch")
            _check(j["size"] == item_sizes[j["pid"]], f"day {day} job {j['job_id']}: size mismatch")
            expected_fee = 0.05 * j["size"] * math.sqrt(p["days"])
            _close(float(j["fee"]), expected_fee, f"day {day} job {j['job_id']} fee formula")
            _check(float(j["ask"]) + float(j["fee"]) <= float(j["bid"]) + 1e-8, f"day {day} job {j['job_id']}: ask+fee>bid")
            payer = tuple(j["payer"][:2])
            expected_payer = ("city_public" if j["purpose"] == "public" else "city_private", j["dest"])
            _check(payer == expected_payer, f"day {day} job {j['job_id']}: payer mismatch {payer}!={expected_payer}")
            if expected_mode == "dispatch":
                _check(r.get("payment_mode") == "dispatch", f"day {day}: missing row payment_mode")
            else:
                _check("payment_mode" not in r, f"day {day}: unexpected row payment_mode in arrival")
        for j in r["bg"].values():
            p = j["path"]
            total_d = p["days"]
            expected_fr = float(j["fee"]) * (total_d - j["elapsed"]) / total_d
            _close(float(j["freight"]), expected_fr, f"day {day} job {j['job_id']} remaining freight", tol=1e-7)

    # Confirm total cash == 94,700.0G every single day
    for de in res["daily_escrow"]:
        _close(de["total_cash"], EXPECTED_TOTAL_CASH, f"{label} day {de['day']} cash != 94700", tol=1e-6)

    summary = {
        "label": label,
        "mode": expected_mode,
        "sha256": sha,
        "bytes": jsonl_path.stat().st_size,
        "updates": len(rows),
        "final_day": ft["day"],
        "final_digest": rows[-1]["digest"],
        "final_rng": ft["rng"],
        "shipped": res["shipped"],
        "delivered": res["delivered"],
        "open_end": res["open_end"],
        "goods_paid_ship": res["goods_paid_ship"],
        "goods_paid_delivery": res["goods_paid_delivery"],
        "goods_escrow_end": res["goods_escrow_end"],
        "freight_escrow_end": res["freight_escrow_end"],
        "goods_escrow_max": max(d["goods_escrow"] for d in res["daily_escrow"]),
        "freight_escrow_max": max(d["freight_escrow"] for d in res["daily_escrow"]),
        "accounts_checked": 58,
        "physical_stock_checked": True,
        "receipts_exact": True,
    }
    print(f"5d3 FULL AUDIT PASS {label} mode={expected_mode} shipped={summary['shipped']} delivered={summary['delivered']} open={summary['open_end']} g_ship={summary['goods_paid_ship']} g_del={summary['goods_paid_delivery']} g_esc_end={summary['goods_escrow_end']} f_esc_end={summary['freight_escrow_end']} sha={sha[:16]}")
    return {"summary": summary, "header": h, "rows": rows, "footer": ft, "res": res}


def _save_csv(path: Path, rows: list[dict]) -> None:
    if not rows:
        return
    fields = list(dict.fromkeys(k for row in rows for k in row))
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, lineterminator="\n", restval="")
        w.writeheader()
        w.writerows(rows)


def compare_ab(a_jsonl: Path, a_log: Path, b_jsonl: Path, b_log: Path, out_prefix: Path) -> None:
    """Audits reused A (I7) and new B (I7 + dispatch) and emits full 60d + 20d-window comparison CSVs."""
    _require_asserts()
    aud_a = audit_full_file(a_jsonl, a_log, "arrival", "A_I7_reused", expected_updates=EXPECTED_60D_UPDATES)
    aud_b = audit_full_file(b_jsonl, b_log, "dispatch", "B_I7_dispatch", expected_updates=EXPECTED_60D_UPDATES)

    from gom_c02c_mr5b2e1a5a_infra_report import daily as base_daily
    from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
        C, COAL, IRON, P, WINDOWS, actors, daily as macro_daily, fill,
        industry, opportunities, ratios, streak, total,
    )
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import NPC_ROLES, _purpose_bucket, _purpose_group

    # Find first day where A and B diverge (confirming T1/natural isolation until shipment happens)
    first_diff = None
    for ra, rb in zip(aud_a["rows"], aud_b["rows"]):
        if ra["digest"] != rb["digest"]:
            first_diff = {
                "day": ra["day"],
                "a_digest": ra["digest"],
                "b_digest": rb["digest"],
                "a_sent": len(ra["shipment"]["jobs"]),
                "b_sent": len(rb["shipment"]["jobs"]),
            }
            break

    comp_rows: list[dict] = []
    daily_rows: list[dict] = []
    city_rows: list[dict] = []
    settle_rows: list[dict] = []
    npc_rows: list[dict] = []
    purpose_rows: list[dict] = []
    wait_rows: list[dict] = []
    seller_collect_rows: list[dict] = []
    perf_rows: list[dict] = []

    for label, aud in [("A_I7_arrival", aud_a), ("B_I7_dispatch", aud_b)]:
        h = aud["header"]
        rows = aud["rows"]
        mode = aud["summary"]["mode"]
        de_list = aud["res"]["daily_escrow"]
        jobs = aud["res"]["jobs"]
        paid_goods = aud["res"]["paid_goods"]
        prev = h["initial"]

        days_agg: list[dict] = []
        cities_agg: dict[str, list] = defaultdict(list)
        people_agg: dict[str, list] = defaultdict(list)
        known_list: list[list] = []
        purpose_days: list[dict] = []
        cash_days: dict[str, list[dict]] = defaultdict(list)
        job_waits: dict[str, int] = defaultdict(int)
        prev_bg_wait: dict[str, int] = {}

        # Compute per-job waiting days from bg snapshots
        for r in rows:
            for jid, j in r["bg"].items():
                if j["state"] == "waiting":
                    job_waits[jid] += 1
                    prev_bg_wait[jid] = r["day"] - int(j.get("wait_since", r["day"]))

        for r, macro, de in zip(rows, macro_daily(h, rows), de_list, strict=True):
            d = r["day"]
            for a_id, t_rec in actors(prev, r):
                people_agg[a_id].append(t_rec)

            # City cash & infra goods collected / shipped
            infra_ship_city: Counter = Counter()
            infra_paid_city: Counter = Counter()
            for j in r["shipment"]["jobs"]:
                infra_ship_city[j["src"]] += float(j["goods"])
                if mode == "dispatch":
                    infra_paid_city[j["src"]] += float(j["goods"])
            if mode == "arrival":
                for j in r["received"]["jobs"]:
                    infra_paid_city[j["src"]] += float(j["goods"])
            for c in C:
                cash_days[c].append({
                    "day": d,
                    "cash": float(r["funds"]["private"][c]),
                    "infra_shipped_value": infra_ship_city[c],
                    "infra_paid_value": infra_paid_city[c],
                    "goods_escrow_seller": sum(
                        float(j["reserved_goods"]) for j in r["bg"].values() if j["src"] == c
                    ),
                })

            pd_row: Counter = Counter()
            for j in r["shipment"]["jobs"]:
                pg = _purpose_bucket(j["purpose"])
                pgrp = _purpose_group(j["purpose"])
                pd_row[f"bg_sent_{pg}"] += j["quantity"]
                if pgrp != pg:
                    pd_row[f"bg_sent_{pgrp}"] += j["quantity"]
            for j in r["received"]["jobs"]:
                pg = _purpose_bucket(j["purpose"])
                pgrp = _purpose_group(j["purpose"])
                pd_row[f"bg_arr_{pg}"] += j["quantity"]
                if pgrp != pg:
                    pd_row[f"bg_arr_{pgrp}"] += j["quantity"]
            purpose_days.append(pd_row)

            day_rec = industry(r)
            below50_day = 0
            for c in C:
                tiers = r["detail"]["classes"][c + ":DG01"]
                w_val = sum(t_["current"]["wanted"] for t_ in tiers.values())
                u_val = sum(t_["current"]["unmet"] for t_ in tiers.values())
                if w_val > 0 and u_val > 0.5 * w_val:
                    below50_day += 1
                city = Counter(wanted=w_val, unmet=u_val, net=macro["net"][c])
                cities_agg[c].append(city)
                day_rec.update(city)
            known_list.append(macro["known"])
            day_rec.update(positive=len(known_list[-1]), zero_days=int(not known_list[-1]))
            t_d = base_daily(mode, r)
            sk = r["shipment"].get("skipped") or {}
            waiting_now = sum(1 for j in r["bg"].values() if j["state"] == "waiting")
            oldest_wait = max(
                (d - int(j.get("wait_since", d)) for j in r["bg"].values() if j["state"] == "waiting"),
                default=0,
            )
            pending20 = sum(1 for j in r["bg"].values() if d - int(j["departure_day"]) >= 20)
            ovf_day = sum(int(v["overflow"]) for v in (r.get("origin_ticks") or {}).values())
            day_rec.update({
                "sent": len(r["shipment"]["jobs"]),
                "arrived": len(r["received"]["jobs"]),
                "pending": len(r["bg"]),
                "waiting": waiting_now,
                "delayed": len(r["shipment"].get("delayed") or {}),
                "resumed": len(r["shipment"].get("resumed") or []),
                "oldest_wait": oldest_wait,
                "pending20": pending20,
                "skipped_funds": int(sk.get("funds", 0)),
                "skipped_capacity": int(sk.get("capacity", 0)),
                "skipped_price": int(sk.get("price", 0)),
                "skipped_protection": int(sk.get("protection", 0)),
                "skipped_route": int(sk.get("route", 0)),
                "skipped_supply": int(sk.get("supply", 0)),
                "materialized_keys": int(r["shipment"].get("materialized_keys", 0)),
                "overflow_ticks": ovf_day,
                "us": int(r.get("us", 0)),
                "log_us": int(t_d.get("logistics_us", 0)),
                "goods_escrow": de["goods_escrow"],
                "freight_escrow": de["freight_escrow"],
                "goods_paid_ship": de["goods_paid_ship"],
                "goods_paid_delivery": de["goods_paid_delivery"],
                "below50_cities": below50_day,
            })
            # Check RE0014->RE0016 charcoal flow (exact purpose == IRON matching #106 5d-2)
            c_sent, c_iron_sent = count_coal_14_16(r["shipment"]["jobs"], COAL, IRON)
            c_arr, c_iron_arr = count_coal_14_16(r["received"]["jobs"], COAL, IRON)
            day_rec["coal_14_16_sent"] = c_sent
            day_rec["coal_14_16_arr"] = c_arr
            day_rec["coal_14_16_iron_sent"] = c_iron_sent
            day_rec["coal_14_16_iron_arr"] = c_iron_arr
            days_agg.append(day_rec)

            wanted_tot = sum(cities_agg[c][-1]["wanted"] for c in C)
            unmet_tot = sum(cities_agg[c][-1]["unmet"] for c in C)
            daily_rows.append({
                "label": label, "mode": mode, "day": d,
                "goods_escrow": de["goods_escrow"],
                "freight_escrow": de["freight_escrow"],
                "total_escrow": round(de["goods_escrow"] + de["freight_escrow"], 6),
                "goods_paid_ship": de["goods_paid_ship"],
                "goods_paid_delivery": de["goods_paid_delivery"],
                "sent": day_rec["sent"],
                "arrived": day_rec["arrived"],
                "pending": day_rec["pending"],
                "waiting": day_rec["waiting"],
                "skipped_funds": day_rec["skipped_funds"],
                "skipped_capacity": day_rec["skipped_capacity"],
                "fill_pct": round(fill(wanted_tot, unmet_tot), 4),
                "below50_cities": below50_day,
                "seller_cash_total": round(sum(float(r["funds"]["private"][c]) for c in C), 4),
            })
            prev = r

        for lo, hi in WINDOWS:
            sl = slice(lo - 120, hi - 119)
            w_days = days_agg[sl]
            data = total(w_days)
            data.update({k: v for k, v in opportunities(known_list[sl]).items() if k not in data})
            rat = ratios(data)
            us_s = _stats([x["us"] for x in w_days])
            log_s = _stats([x["log_us"] for x in w_days])
            npc_chg = sum(sum(t_["cash_change"] for t_ in seq[sl]) for seq in people_agg.values())
            below50_cd = sum(
                1 for c in C for x in cities_agg[c][sl] if x["wanted"] > 0 and x["unmet"] > 0.5 * x["wanted"]
            )
            below70_c = sum(
                1 for c in C if fill(sum(x["wanted"] for x in cities_agg[c][sl]), sum(x["unmet"] for x in cities_agg[c][sl])) < 70
            )
            g_escs = [x["goods_escrow"] for x in w_days]
            f_escs = [x["freight_escrow"] for x in w_days]
            g_ship_sum = sum(x["goods_paid_ship"] for x in w_days)
            g_del_sum = sum(x["goods_paid_delivery"] for x in w_days)
            end_d = w_days[-1]
            comp_rows.append({
                "label": label, "mode": mode, "lo": lo, "hi": hi,
                "goods_escrow_end": round(end_d["goods_escrow"], 4),
                "goods_escrow_mean": round(mean(g_escs), 4),
                "goods_escrow_max": round(max(g_escs), 4),
                "freight_escrow_end": round(end_d["freight_escrow"], 4),
                "freight_escrow_mean": round(mean(f_escs), 4),
                "freight_escrow_max": round(max(f_escs), 4),
                "goods_paid_ship": round(g_ship_sum, 4),
                "goods_paid_delivery": round(g_del_sum, 4),
                "goods_paid_total": round(g_ship_sum + g_del_sum, 4),
                "seller_cash_total_end": round(sum(cash_days[c][sl][-1]["cash"] for c in C), 4),
                "seller_cash_min_city": round(min(min(t_["cash"] for t_ in cash_days[c][sl]) for c in C), 4),
                "skipped_funds": sum(x["skipped_funds"] for x in w_days),
                "skipped_capacity": sum(x["skipped_capacity"] for x in w_days),
                "skipped_price": sum(x["skipped_price"] for x in w_days),
                "skipped_protection": sum(x["skipped_protection"] for x in w_days),
                "skipped_route": sum(x["skipped_route"] for x in w_days),
                "skipped_supply": sum(x["skipped_supply"] for x in w_days),
                "sent": sum(x["sent"] for x in w_days),
                "arrived": sum(x["arrived"] for x in w_days),
                "end_pending": end_d["pending"],
                "end_waiting": end_d["waiting"],
                "end_transit": end_d["pending"] - end_d["waiting"],
                "waiting_days": sum(x["waiting"] for x in w_days),
                "delayed": sum(x["delayed"] for x in w_days),
                "resumed": sum(x["resumed"] for x in w_days),
                "oldest_wait": end_d["oldest_wait"],
                "pending20": end_d["pending20"],
                "fill_pct": round(rat["fill"], 4),
                "net_prod_pct": round(rat["net_pct"], 4),
                "below70_cities": below70_c,
                "below50_city_days": below50_cd,
                "coal_only_days": data.get("coal_only", 0),
                "coal_14_16_sent": sum(x["coal_14_16_sent"] for x in w_days),
                "coal_14_16_iron_sent": sum(x["coal_14_16_iron_sent"] for x in w_days),
                "coal_14_16_arr": sum(x["coal_14_16_arr"] for x in w_days),
                "coal_14_16_iron_arr": sum(x["coal_14_16_iron_arr"] for x in w_days),
                "positive_opp_days": data.get("positive", 0),
                "zero_opp_days": data.get("zero_days", 0),
                "npc_cash_change": round(npc_chg, 4),
                "materialized_keys_end": end_d["materialized_keys"],
                "overflow_ticks": sum(x["overflow_ticks"] for x in w_days),
                "us_p50": us_s["p50"], "us_p95": us_s["p95"], "us_max": us_s["max"],
                "log_us_p50": log_s["p50"], "log_us_p95": log_s["p95"], "log_us_max": log_s["max"],
            })
            perf_rows.append({
                "label": label, "mode": mode, "lo": lo, "hi": hi,
                "daily_us_p50": us_s["p50"], "daily_us_p95": us_s["p95"], "daily_us_max": us_s["max"],
                "infra_us_p50": log_s["p50"], "infra_us_p95": log_s["p95"], "infra_us_max": log_s["max"],
                "materialized_keys_end": end_d["materialized_keys"],
            })
            ps = total(purpose_days[sl])
            purpose_rows.append({
                "label": label, "mode": mode, "lo": lo, "hi": hi,
                **{k: ps[k] for k in (
                    "bg_sent_commercial", "bg_sent_commercial_household", "bg_sent_commercial_public", "bg_sent_infra",
                    "bg_arr_commercial", "bg_arr_commercial_household", "bg_arr_commercial_public", "bg_arr_infra",
                )},
            })
            cohorts = [(jid, meta) for jid, meta in jobs.items() if lo - 1 <= meta["ship_day"] < hi]
            for grp_name, grp in [
                ("all", cohorts),
                ("delivered", [x for x in cohorts if x[1]["state"] == "delivered"]),
                ("open_end", [x for x in cohorts if x[1]["state"] == "open"]),
            ]:
                waits = [job_waits[jid] for jid, _ in grp]
                st = _stats(waits)
                wait_rows.append({
                    "label": label, "mode": mode, "lo": lo, "hi": hi, "cohort": grp_name,
                    "units": len(grp),
                    "wait_p50": st["p50"], "wait_p90": st["p90"], "wait_p95": st["p95"],
                    "wait_max": st["max"], "wait_mean": st["mean"],
                })
            by_seller: dict[str, list] = defaultdict(list)
            for item in cohorts:
                by_seller[item[1]["src"]].append(item)
            for s_key in ["ALL"] + sorted(by_seller.keys()):
                grp = cohorts if s_key == "ALL" else by_seller[s_key]
                done_days = [
                    paid_goods[jid]["day"] - meta["ship_day"]
                    for jid, meta in grp
                    if jid in paid_goods and paid_goods[jid]["day"] <= hi
                ]
                unpaid_ages = [
                    hi - meta["ship_day"]
                    for jid, meta in grp
                    if jid not in paid_goods or paid_goods[jid]["day"] > hi
                ]
                st_d = _stats(done_days)
                st_u = _stats(unpaid_ages)
                seller_collect_rows.append({
                    "label": label, "mode": mode, "lo": lo, "hi": hi, "seller_city": s_key,
                    "shipped": len(grp), "collected_in_window": len(done_days),
                    "unpaid_at_window_end": len(unpaid_ages),
                    "collect_days_p50": st_d["p50"], "collect_days_p95": st_d["p95"],
                    "collect_days_max": st_d["max"], "collect_days_mean": st_d["mean"],
                    "unpaid_age_p50": st_u["p50"], "unpaid_age_max": st_u["max"],
                })
            for c in C:
                seq = cities_agg[c][sl]
                x = total(seq)
                _l, best, _r = streak([t_["wanted"] > 0 and t_["unmet"] > 0.5 * t_["wanted"] for t_ in seq])
                city_rows.append({
                    "label": label, "mode": mode, "lo": lo, "hi": hi, "city": c,
                    **x, "fill": round(fill(x["wanted"], x["unmet"]), 4), "longest_below50": best,
                })
                b_c = cash_days[c][sl]
                settle_rows.append({
                    "label": label, "mode": mode, "lo": lo, "hi": hi, "city": c,
                    "shipped_value": round(sum(t_["infra_shipped_value"] for t_ in b_c), 4),
                    "paid_value": round(sum(t_["infra_paid_value"] for t_ in b_c), 4),
                    "min_cash": round(min(t_["cash"] for t_ in b_c), 4),
                    "end_cash": round(b_c[-1]["cash"], 4),
                    "goods_escrow_end": round(b_c[-1]["goods_escrow_seller"], 4),
                })
            for a_id, seq in sorted(people_agg.items()):
                x = total(seq[sl])
                npc_rows.append({
                    "label": label, "mode": mode, "lo": lo, "hi": hi, "actor": a_id,
                    "role": NPC_ROLES.get(a_id, "unknown"),
                    "cash_change": round(x["cash_change"], 4),
                    "empty_days": x["empty"],
                    "loaded_days": x["mixed"] + x["bulk"] + x["other"],
                })

    _save_csv(Path(f"{out_prefix}comparison.csv"), comp_rows)
    _save_csv(Path(f"{out_prefix}daily_escrow.csv"), daily_rows)
    _save_csv(Path(f"{out_prefix}cities.csv"), city_rows)
    _save_csv(Path(f"{out_prefix}settlement.csv"), settle_rows)
    _save_csv(Path(f"{out_prefix}npc.csv"), npc_rows)
    _save_csv(Path(f"{out_prefix}purpose_split.csv"), purpose_rows)
    _save_csv(Path(f"{out_prefix}wait_dist.csv"), wait_rows)
    _save_csv(Path(f"{out_prefix}seller_collect.csv"), seller_collect_rows)
    _save_csv(Path(f"{out_prefix}perf.csv"), perf_rows)
    Path(f"{out_prefix}audit_summary.json").write_text(
        json.dumps({"A": aud_a["summary"], "B": aud_b["summary"], "first_diff": first_diff}, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print("5d3 COMPARE DONE", json.dumps({"A": aud_a["summary"], "B": aud_b["summary"], "first_diff": first_diff}, ensure_ascii=False))


def _strip_for_parity(row: dict, light: bool, is_header: bool) -> dict:
    def clean(obj):
        if isinstance(obj, dict):
            return {k: clean(v) for k, v in obj.items() if k not in OMIT_WALL}
        if isinstance(obj, list):
            return [clean(x) for x in obj]
        return obj
    out = clean(row)
    if light and not is_header:
        for k in LIGHT_DROP:
            out.pop(k, None)
    return out


def check_parity_prefix(base_jsonl: Path, quiet_jsonl: Path, light_jsonl: Path, n: int) -> None:
    """Compares first n updates of B (60d) against B_quiet (8d) and B_light (8d) without extra B_s run."""
    _require_asserts()
    with base_jsonl.open(encoding="utf-8") as fb, quiet_jsonl.open(encoding="utf-8") as fq, light_jsonl.open(encoding="utf-8") as fl:
        hb = json.loads(fb.readline())
        hq = json.loads(fq.readline())
        hl = json.loads(fl.readline())
        _check(hb == hq, "header mismatch B vs B_quiet")
        _check(hb["initial"] == hl["initial"], "initial header mismatch B vs B_light")
        for i in range(1, n + 1):
            rb = json.loads(fb.readline())
            rq = json.loads(fq.readline())
            rl = json.loads(fl.readline())
            ub = _strip_for_parity(rb, False, False)
            uq = _strip_for_parity(rq, False, False)
            _check(ub == uq, f"day {rb['day']} mismatch B vs B_quiet: {[k for k in set(ub)|set(uq) if ub.get(k)!=uq.get(k)]}")
            ubl = _strip_for_parity(rb, True, False)
            url = _strip_for_parity(rl, True, False)
            _check(ubl == url, f"day {rb['day']} mismatch B vs B_light: {[k for k in set(ubl)|set(url) if ubl.get(k)!=url.get(k)]}")
        fq_ft = json.loads(fq.readline())
        fl_ft = json.loads(fl.readline())
        _check(fq_ft == {"complete": True, "day": 119 + n, "rng": EXPECTED_RNG}, f"bad B_quiet footer: {fq_ft}")
        _check(fl_ft == {"complete": True, "day": 119 + n, "rng": EXPECTED_RNG}, f"bad B_light footer: {fl_ft}")
        _check(fq.readline() == "", "extra line in B_quiet")
        _check(fl.readline() == "", "extra line in B_light")
    print(f"5d3 PARITY PASS prefix={n} B[0..{n}] == B_quiet == B_light (rng={EXPECTED_RNG})")


def _must_fail(label: str, fn) -> None:
    try:
        fn()
    except AssertionError:
        return
    raise AssertionError(f"Self-test FAILED to detect fault: {label}")


def run_self_test() -> None:
    _require_asserts()
    base_init = {
        "initial": True, "day": 119, "payment_mode": "dispatch", "queue_mode": "i7",
        "funds": {
            "player": 0.0,
            "private": {"RE0001": 50.0, "RE0002": 100.0, "RE0003": 25.0},
            "public": {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0},
            "fleet": [],
        },
        "bg": {},
    }
    job = {
        "job_id": 1, "src": "RE0001", "dest": "RE0002", "pid": "PR053",
        "ask": 10.0, "goods": 10.0, "fee": 2.0, "freight": 2.0,
        "reserved_goods": 0.0, "payment_mode": "dispatch", "eta": 121,
        "payer": ["city_private", "RE0002", ""],
    }
    rcpt = {"1": {"id": 1}}
    ship_row = {
        "day": 120,
        "funds": {
            "player": 0.0,
            "private": {"RE0001": 60.0, "RE0002": 88.0, "RE0003": 25.0},
            "public": {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0},
            "fleet": [],
        },
        "bg": {"1": dict(job)},
        "receipts": rcpt,
        "shipment": {"day": 119, "payment_mode": "dispatch", "jobs": [dict(job)]},
        "received": {"day": 120, "edges": [], "jobs": []},
        "contracts": {},
    }
    del_job = dict(job, freight=0.0)
    del_row = {
        "day": 121,
        "funds": {
            "player": 0.0,
            "private": {"RE0001": 61.0, "RE0002": 89.0, "RE0003": 25.0},
            "public": {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0},
            "fleet": [],
        },
        "bg": {},
        "receipts": {},
        "shipment": {"day": 120, "payment_mode": "dispatch", "jobs": []},
        "received": {"day": 121, "edges": [[1, "RT01", "RE0001", "RE0002", 1.0, 1.0]], "jobs": [del_job]},
        "contracts": {},
    }
    res = audit_trace([base_init, ship_row, del_row], "dispatch")
    _check(res["goods_paid_ship"] == 10.0 and res["goods_paid_delivery"] == 0.0 and res["goods_escrow_end"] == 0.0, "normal B failed")

    # Fault 1: B goods escrow leak
    leak_row = json.loads(json.dumps(ship_row))
    leak_row["bg"]["1"]["reserved_goods"] = 10.0
    _must_fail("B goods escrow leak", lambda: audit_trace([base_init, leak_row, del_row], "dispatch"))

    # Fault 2: double pay flag on delivery
    dp_row = json.loads(json.dumps(del_row))
    dp_row["received"]["jobs"][0]["paid_on_delivery"] = True
    _must_fail("double pay flag", lambda: audit_trace([base_init, ship_row, dp_row], "dispatch"))

    # Fault 3: phantom refund flag on delivery
    rf_row = json.loads(json.dumps(del_row))
    rf_row["received"]["jobs"][0]["refunded"] = True
    _must_fail("phantom refund flag", lambda: audit_trace([base_init, ship_row, rf_row], "dispatch"))

    # Fault 4: mode mismatch
    mm_row = json.loads(json.dumps(ship_row))
    mm_row["shipment"]["jobs"][0]["payment_mode"] = "arrival"
    _must_fail("mode mismatch", lambda: audit_trace([base_init, mm_row, del_row], "dispatch"))

    # Fault 5 (TOTAL CASH CONSERVED = 175.0!): Wrong recipient (RE0003 paid +10 instead of RE0001)
    wr_ship = json.loads(json.dumps(ship_row))
    wr_ship["funds"]["private"]["RE0001"] = 50.0
    wr_ship["funds"]["private"]["RE0003"] = 35.0
    wr_del = json.loads(json.dumps(del_row))
    wr_del["funds"]["private"]["RE0001"] = 51.0
    wr_del["funds"]["private"]["RE0003"] = 35.0
    _check(sum(wr_ship["funds"]["private"].values()) + 2.0 == 175.0, "test setup cash not conserved")
    _must_fail("wrong recipient (total cash conserved)", lambda: audit_trace([base_init, wr_ship, wr_del], "dispatch"))

    # Fault 6 (TOTAL CASH CONSERVED = 175.0!): Silent double settlement at delivery (RE0001 +10, RE0003 -10)
    ds_del = json.loads(json.dumps(del_row))
    ds_del["funds"]["private"]["RE0001"] = 71.0
    ds_del["funds"]["private"]["RE0003"] = 15.0
    _check(sum(ds_del["funds"]["private"].values()) == 175.0, "test setup cash not conserved")
    _must_fail("silent double settlement (total cash conserved)", lambda: audit_trace([base_init, ship_row, ds_del], "dispatch"))

    # Fault 7 (TOTAL CASH CONSERVED = 175.0!): Silent phantom refund at delivery (RE0001 -10, RE0002 +10)
    pr_del = json.loads(json.dumps(del_row))
    pr_del["funds"]["private"]["RE0001"] = 51.0
    pr_del["funds"]["private"]["RE0002"] = 99.0
    _check(sum(pr_del["funds"]["private"].values()) == 175.0, "test setup cash not conserved")
    _must_fail("silent phantom refund (total cash conserved)", lambda: audit_trace([base_init, ship_row, pr_del], "dispatch"))

    # Fault 8: python3 -O MUST be rejected with non-zero exit code
    proc = subprocess.run(
        [sys.executable, "-O", "-B", str(Path(__file__).resolve()), "--self-test"],
        capture_output=True, text=True, check=False,
    )
    _check(proc.returncode != 0 and "Assertions required" in (proc.stderr + proc.stdout),
           f"python -O was not rejected! rc={proc.returncode} out={proc.stdout} err={proc.stderr}")

    # R1-1 regression: RE0014->RE0016 charcoal must count ONLY exact purpose == IRON (not TIN or other industry)
    mixed_jobs = [
        {"src": "RE0014", "dest": "RE0016", "pid": "PR053", "purpose": "industry:RE0016:IRON"},
        {"src": "RE0014", "dest": "RE0016", "pid": "PR053", "purpose": "industry:RE0016:IRON"},
        {"src": "RE0014", "dest": "RE0016", "pid": "PR053", "purpose": "industry:RE0016:TIN"},
        {"src": "RE0014", "dest": "RE0016", "pid": "PR053", "purpose": "industry:RE0016:SMITH"},
        {"src": "RE0014", "dest": "RE0016", "pid": "PR053", "purpose": "household"},
        {"src": "RE0014", "dest": "RE0016", "pid": "PR003", "purpose": "industry:RE0016:IRON"},
        {"src": "RE0010", "dest": "RE0016", "pid": "PR053", "purpose": "industry:RE0016:IRON"},
        {"src": "RE0014", "dest": "RE0018", "pid": "PR053", "purpose": "industry:RE0016:IRON"},
    ]
    c_all, c_iron = count_coal_14_16(mixed_jobs, "PR053", "industry:RE0016:IRON")
    _check(c_all == 5 and c_iron == 2, f"R1-1 mixed industry filter failed: all={c_all}, iron={c_iron}")

    # R1-2 regression: strict 60-day sequence (Day 120..179, footer day=179)
    ok_rows = [{"day": d} for d in range(120, 180)]
    ok_ft = {"complete": True, "day": 179, "rng": EXPECTED_RNG}
    validate_day_sequence(ok_rows, 119, EXPECTED_60D_UPDATES, ok_ft)
    # Shortened (59 rows, both footer 178 and 179)
    _must_fail("shortened 59d footer=178", lambda: validate_day_sequence(ok_rows[:-1], 119, EXPECTED_60D_UPDATES, {"complete": True, "day": 178, "rng": EXPECTED_RNG}))
    _must_fail("shortened 59d footer=179", lambda: validate_day_sequence(ok_rows[:-1], 119, EXPECTED_60D_UPDATES, ok_ft))
    # Gap / missing day 150 (both 59 rows and 60 rows shifted to 180)
    gap_59 = [r for r in ok_rows if r["day"] != 150]
    gap_60 = gap_59 + [{"day": 180}]
    _must_fail("gap 59d missing 150", lambda: validate_day_sequence(gap_59, 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("gap 60d missing 150 extra 180", lambda: validate_day_sequence(gap_60, 119, EXPECTED_60D_UPDATES, ok_ft))
    # Duplicate day 150 (both 61 rows and 60 rows dropping 179)
    dup_61 = ok_rows[:31] + [{"day": 150}] + ok_rows[31:]
    dup_60 = dup_61[:-1]
    _must_fail("duplicate 61d dup 150", lambda: validate_day_sequence(dup_61, 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("duplicate 60d dup 150 drop 179", lambda: validate_day_sequence(dup_60, 119, EXPECTED_60D_UPDATES, ok_ft))
    # Extra day 180 (61 rows, both footer 180 and 179)
    extra_61 = ok_rows + [{"day": 180}]
    _must_fail("extra 61d footer=180", lambda: validate_day_sequence(extra_61, 119, EXPECTED_60D_UPDATES, {"complete": True, "day": 180, "rng": EXPECTED_RNG}))
    _must_fail("extra 61d footer=179", lambda: validate_day_sequence(extra_61, 119, EXPECTED_60D_UPDATES, ok_ft))
    # Wrong terminal footer day even with valid 60 rows
    _must_fail("bad footer day=178", lambda: validate_day_sequence(ok_rows, 119, EXPECTED_60D_UPDATES, {"complete": True, "day": 178, "rng": EXPECTED_RNG}))

    print("5d3 CHECK SELF_TEST PASS (normal + 7 faults + python -O rejection + R1-1 mixed industry + R1-2 9 day-sequence faults caught)")


def main() -> None:
    _require_asserts()
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
    elif len(args) in (5, 6) and args[0] == "--audit-full":
        exp_u = int(args[5]) if len(args) == 6 else EXPECTED_60D_UPDATES
        audit_full_file(Path(args[1]), Path(args[2]), args[3], args[4], expected_updates=exp_u)
    elif len(args) == 6 and args[0] == "--compare":
        compare_ab(Path(args[1]), Path(args[2]), Path(args[3]), Path(args[4]), Path(args[5]))
    elif len(args) == 5 and args[0] == "--parity":
        check_parity_prefix(Path(args[1]), Path(args[2]), Path(args[3]), int(args[4]))
    elif len(args) == 2:
        path = Path(args[0])
        mode = args[1]
        rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
        res = audit_trace(rows, mode)
        out = {k: v for k, v in res.items() if k not in ("daily_escrow", "jobs", "paid_goods")}
        print("5d3 CHECK PASS", out)
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
