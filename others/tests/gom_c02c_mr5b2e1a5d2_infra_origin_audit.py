"""5d-2 independent auditor & CSV reporter for origin-keyed 16-tick capacity (I6/I7/I8) and I5 baseline.

Reuses #104 5a/5c/5d modules read-only without modifying existing auditors.
R2 upgrades:
  1. Origin-keyed full candidate ranking & 2-pass allocation replay (including unselected candidates,
     shared buyer orders/funds, 7-day preservation, post-relay balances, JSON rounding audit, and
     synthetic rank-swap self-test via --self-test).
  2. Exact departure-event-based NPC edge entries (logistics/profit x loaded/empty, including
     carrier_job and relay contract accept/depart/pickup/empty_depart), ALL 30 edges x 4 windows
     for I5/I6/I7 (including zeros), and RT07/10/15 vs other-27 comparison.
  3. I5/I6/I7 RE0014->RE0016 charcoal adoption vs sent vs arrived (by purpose), origin x product x
     dest actual-distance flows, commercial vs infra purpose split, wait-day distribution, and
     seller-level cash collection days (with explicit NA reasons where absent).

Run from repository root:
  python3 -B others/tests/gom_c02c_mr5b2e1a5d2_infra_origin_audit.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5d2_infra_origin_audit.py <raw_root> I5 I6 I7
"""

from __future__ import annotations

import csv
import hashlib
import json
import math
import sys
from collections import Counter, defaultdict
from functools import lru_cache
from math import ceil
from pathlib import Path
from statistics import mean, median

TESTS_DIR = Path(__file__).resolve().parent
if str(TESTS_DIR) not in sys.path:
    sys.path.insert(0, str(TESTS_DIR))

from gom_c02c_mr5b2e1a5a_infra_audit import (
    accounts,
    eq,
    goods,
    ledger,
    prior,
    rate,
    route,
    same,
    sizes,
)
from gom_c02c_mr5b2e1a5a_infra_report import daily as base_daily
from gom_c02c_mr5b2e1a5c_infra_evaluation_audit import Escrow
from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
    C,
    COAL,
    DIST,
    FOCUS,
    IRON,
    P,
    WINDOWS,
    actors,
    cashday,
    daily as macro_daily,
    demands,
    fill,
    gap,
    industry,
    moves,
    opportunities,
    ratios,
    streak,
    total,
)
from gom_c02c_mr5b2e1a5d_infra_queue_audit import read as read_5d
from gom_c02c_mr5b2e1a5d_infra_queue_audit import replay as replay_5d
from gom_c02c_mr5b2e1a5d_infra_queue_dispatch import IRON as IRON_BUY
from gom_c02c_mr5b2e1a5d_infra_queue_dispatch import exclude, resets

PREFIX = TESTS_DIR / "gom_c02c_mr5b2e1a5d2_infra_origin_"
EXPECTED_MASTER = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
paths = lru_cache(None)(route)

# Fixed 6 distant (>=6d) staple demand pairs verified from #104 gom_c02c_mr5b2e1a5d_infra_queue_products.csv
FIXED_REMOTE_6 = (
    ("RE0009", "PR053"),
    ("RE0018", "PR016"),
    ("RE0018", "PR053"),
    ("RE0019", "PR053"),
    ("RE0021", "PR053"),
    ("RE0023", "PR053"),
)

# Verified from scripts/world.gd:4242-4250
NPC_ROLES = {
    "NPC01": "logistics",
    "NPC02": "profit",
    "NPC03": "logistics",
    "NPC04": "profit",
    "NPC05": "logistics",
    "NPC06": "profit",
    "NPC07": "logistics",
    "NPC08": "logistics",
    "NPC09": "logistics",
}

FOCUS_ROADS = ("RT07", "RT10", "RT15")


def origin_settings(mode: str) -> dict:
    factor = {"I6": 2, "I7": 4, "I8": 1}[mode]
    return {
        "mode": mode.lower(),
        "factor": factor,
        "preserve": True,
        "threshold": 7,
        "capacity_unit": "16ticks",
        "origin_mode": True,
    }


def save_csv(suffix: str, rows: list[dict]) -> None:
    if not rows:
        return
    fields = list(dict.fromkeys(k for row in rows for k in row))
    out_path = Path(str(PREFIX) + suffix + ".csv")
    with out_path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, lineterminator="\n", restval="")
        w.writeheader()
        w.writerows(rows)


def read_origin(run_dir: Path, label: str, n: int):
    jpath = run_dir / f"{label}.jsonl"
    lpath = run_dir / f"{label}.log"
    log = lpath.read_text(encoding="utf-8")
    assert "ERROR" not in log, f"ERROR in {lpath}"
    assert f"autonomy PASS {119 + n}" in log, f"Missing PASS {119 + n} in {lpath}"
    assert "4.3.stable.official.77dcf97d8" in log, f"Wrong Godot version in {lpath}"
    with jpath.open("rb") as stream:
        sha = hashlib.file_digest(stream, "sha256").hexdigest()
    with jpath.open(encoding="utf-8") as stream:
        h, *rows, ft = map(json.loads, stream)
    assert h["initial"]["launch"]["queue"] == origin_settings(label), (label, h["initial"]["launch"]["queue"])
    assert h["master"]["fingerprint"] == EXPECTED_MASTER
    assert h["geo"] == EXPECTED_GEO
    assert ft == {"complete": True, "day": 119 + n, "rng": 197902706}, (label, ft)
    print(f"READ {label} bytes={jpath.stat().st_size} sha={sha} digest={rows[-1]['digest']} rng={ft['rng']}", flush=True)
    return h, rows, ft, sha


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


def _purpose_group(purpose: str) -> str:
    if purpose.startswith("industry:"):
        return "infra"
    if purpose == "public":
        return "commercial_public"
    return "commercial_household"


def _purpose_bucket(purpose: str) -> str:
    return "infra" if purpose.startswith("industry:") else "commercial"


def _first_seq_diff(expected: list[tuple[str, str]], observed: list[tuple[str, str]]) -> dict | None:
    for idx in range(max(len(expected), len(observed))):
        ev = expected[idx] if idx < len(expected) else None
        ov = observed[idx] if idx < len(observed) else None
        if ev != ov:
            return {"index": idx, "expected": ev, "observed": ov}
    return None


def _run_two_pass_origin(
    ordered: list[tuple],
    left: dict[str, int],
    cash: dict[tuple[str, str], float],
    remaining: dict[str, int],
    unit_ticks: int,
    book: dict,
    trace: dict[str, dict],
) -> tuple[list[tuple[str, str]], Counter, dict[str, int]]:
    left_c = left.copy()
    cash_c = cash.copy()
    rem_c = remaining.copy()
    first: set[str] = set()
    picks: Counter = Counter()
    competitors: list[tuple[str, tuple[str, str], str, str]] = []

    for rec in trace.values():
        rec["accepted"] = 0

    for turn in (1, 2):
        for rank, (order, buy, sell, acct, cap_key, edge, src, size, cost) in enumerate(ordered, 1):
            req_ticks = unit_ticks * size
            qty = min(
                left_c[buy],
                left_c[sell],
                rem_c[cap_key] // req_ticks,
                math.floor(cash_c[acct] / cost),
            )
            reasons = [
                k for k, flag in [
                    ("sell", not left_c[sell]),
                    ("buy", not left_c[buy]),
                    ("funds", cash_c[acct] < cost),
                    ("capacity", rem_c[cap_key] < req_ticks),
                ] if flag
            ]
            if turn == 1:
                if buy in first:
                    reasons = ["first_pass_filled"]
                    qty = 0
                elif qty:
                    qty = 1
                    first.add(buy)
            if buy == IRON_BUY and sell in trace:
                info = trace[sell]
                info.update(rank=rank, score=-order[0])
                info["accepted"] += qty
                info["status"] = "selected" if info["accepted"] else "competition"
                pfx = f"p{turn}_"
                info[pfx + "ticks"] = rem_c[cap_key]
                info[pfx + "buy"] = left_c[buy]
                info[pfx + "sell"] = left_c[sell]
                info[pfx + "cash"] = round(cash_c[acct], 6)
                info[pfx + "qty"] = qty
                info[pfx + "blocked"] = " ".join(reasons)
                info[pfx + "prior"] = " ".join(
                    item for ck, a, k, item in competitors
                    if cap_key == ck or acct == a or k == sell
                )
            if qty:
                left_c[buy] -= qty
                left_c[sell] -= qty
                cash_c[acct] -= qty * cost
                rem_c[cap_key] -= qty * req_ticks
                picks[(buy, sell)] += qty
                competitors.append((cap_key, acct, sell, f"{turn}/{rank}/{book[buy][0]}/{book[sell][0]}/{qty}"))

    expected = [(b, k) for (b, k), cnt in picks.items() for _ in range(cnt)]
    return expected, picks, rem_c


def replay_dispatch_origin(
    prev: dict,
    s: dict,
    ages: dict[str, int],
    get_post_relay_bal,
    blocked: set[str],
    held_keys: set[str],
    tag: dict,
    out: dict[str, list[dict]],
    unit_ticks: int = 16,
) -> tuple[dict[str, int], dict]:
    """Independent origin-keyed replay of mr5b_infra_plan.gd:plan() + allocate()."""
    book = prev["book"]
    reset = resets(prev)
    left: dict[str, int] = {}
    sellers: dict[str, list[str]] = defaultdict(list)
    buyers: list[str] = []
    cash: dict[tuple[str, str], float] = {}
    skipped: Counter = Counter()
    limits: dict[str, tuple[float, float, int]] = {}

    for key, (_, qty, _price, _issued) in book.items():
        city, purpose, pid, side = key.split("/")
        if pid not in goods:
            continue
        left[key] = qty
        if side == "buy":
            buyers.append(key)
            acct = ("public" if purpose == "public" else "private", city)
            cash[acct] = prev["funds"][acct[0]][city]
        elif purpose == "free":
            free, _, protection, _ = prev["stock"][city][pid]
            limit = math.floor(max(0.0, free - protection))
            limits[key] = (free, protection, limit)
            sellers[pid].append(key)
            if not limit:
                skipped["protection"] += 1
            left[key] = min(qty, limit)

    next_ages = {k: 0 if k in reset else ages.get(k, -1) + 1 for k in buyers}
    options: list[tuple] = []
    trace: dict[str, dict] = {}
    cap_snapshot: dict[str, int] = {}

    for buy in buyers:
        dest, purpose, pid, _ = buy.split("/")
        bid_id, need, bid, _ = book[buy]
        acct = ("public" if purpose == "public" else "private", dest)
        if not any(left[k] for k in sellers[pid]):
            skipped["supply"] += 1
        for sell in sellers[pid]:
            src = sell[:6]
            sid, offered, ask, _ = book[sell]
            info: dict = {}
            if buy == IRON_BUY:
                free, protected, limit = limits[sell]
                info.update(
                    tag,
                    src=src, buy_id=bid_id, need=need, sell_id=sid, offered=offered,
                    free=free, protected=protected, limit=limit, net_sell=left[sell],
                    ask=ask, bid=bid, cash=cash[acct], status="candidate", accepted=0,
                )
                trace[sell] = info
            if not left[sell] or src == dest:
                if info:
                    info["status"] = "protection" if not left[sell] else "local"
                continue
            path = paths(src, dest)
            edge = path["edges"][0]
            cap_key = f"{edge}|{src}"
            post_bal = get_post_relay_bal(edge, src)
            cap_snapshot[cap_key] = post_bal
            size = sizes[pid]
            fee = 0.05 * size * math.sqrt(path["days"])
            cost = ask + fee
            is_held = (edge in blocked) or (cap_key in held_keys)
            reasons = exclude(cost, bid, cash[acct], post_bal, unit_ticks * size, is_held)
            if info:
                info.update(
                    path=" ".join(path["edges"]), edge=edge, origin_key=cap_key,
                    fee=fee, margin=bid - cost, after_relay=post_bal,
                    hold=int(cap_key in held_keys), blocked_edge=int(edge in blocked),
                    simultaneous=" ".join(reasons),
                )
            if reasons:
                if info:
                    info["status"] = reasons[0]
                skipped["capacity" if reasons[0] == "hold" else reasons[0]] += 1
                continue
            score = (bid - ask - fee) / max(ask, 1e-9) + 0.01 * min(20, next_ages[buy])
            options.append(((-score, -need, path["days"], bid_id, sid), buy, sell, acct, cap_key, edge, src, size, cost))

    assert skipped == Counter(s["skipped"]), (tag, "skipped mismatch", skipped, s["skipped"])
    assert len(options) == s["candidates"], (tag, "candidates mismatch", len(options), s["candidates"])

    ordered = sorted(options)
    observed = [(j["buy"], j["sell"]) for j in s["jobs"]]
    first_raw_diff = None
    rounded_flag = 0
    matched_expected: list[tuple[str, str]] = []
    matched_rem: dict[str, int] = {}

    for attempt in range(2):
        if attempt == 1:
            # Constrain only indistinguishable scores (<=1e-12 JSON rounding) to observed order.
            groups: list[list[tuple]] = []
            for cand in ordered:
                if not groups or abs(groups[-1][0][0][0] - cand[0][0]) > 1e-12:
                    groups.append([])
                groups[-1].append(cand)

            def pos(item: tuple) -> int:
                pair = item[1:3]
                return observed.index(pair) if pair in observed else len(observed)

            ordered = [v for g in groups for v in sorted(g, key=pos)]

        expected, _picks, rem_after = _run_two_pass_origin(
            ordered, left, cash, cap_snapshot, unit_ticks, book, trace
        )
        if expected == observed:
            matched_expected = expected
            matched_rem = rem_after
            if attempt == 1:
                rounded_flag = 1
                out["rounded"].append({
                    **tag,
                    "first_raw_diff_index": first_raw_diff["index"],
                    "raw_expected": f"{first_raw_diff['expected']}",
                    "observed": f"{first_raw_diff['observed']}",
                    "candidates": len(options),
                })
            break
        if attempt == 0:
            first_raw_diff = _first_seq_diff(expected, observed)

    if not matched_expected and observed:
        raise AssertionError((tag, "dispatch replay mismatch", first_raw_diff, len(expected), len(observed)))
    assert matched_expected == observed, (tag, "dispatch replay mismatch", first_raw_diff)

    scores = {(b, k): -v[0] for v, b, k, *_ in options}
    for j in s["jobs"]:
        eq(scores[(j["buy"], j["sell"])], j["score"])

    # Verify remaining capacity per touched origin key matches game post-dispatch spend
    used_by_key_dispatch = Counter()
    for _ck_key, init_val in cap_snapshot.items():
        diff = init_val - matched_rem[_ck_key]
        if diff:
            used_by_key_dispatch[_ck_key] = diff

    assert len(trace) == (len(sellers["PR053"]) if IRON_BUY in book else 0)
    out["pairs"].extend(trace.values())
    out["dispatch_days"].append({
        **tag,
        "candidates": len(options),
        "selected_units": len(observed),
        "skip_protection": skipped["protection"],
        "skip_supply": skipped["supply"],
        "skip_route": skipped["route"],
        "skip_price": skipped["price"],
        "skip_funds": skipped["funds"],
        "skip_capacity": skipped["capacity"],
        "rounded_tie": rounded_flag,
        "exact_match": int(rounded_flag == 0),
        "first_raw_diff_idx": "" if first_raw_diff is None else first_raw_diff["index"],
    })

    iron_stats = {
        "bid": int(IRON_BUY in book),
        "bid_id": book[IRON_BUY][0] if IRON_BUY in book else None,
        "pairs": len(trace),
        "no_supply": int(IRON_BUY in book and not any(v["net_sell"] for v in trace.values())),
        "iron_sent": sum(v["accepted"] for v in trace.values()),
    }
    return next_ages, {
        "iron": iron_stats,
        "used_by_key": used_by_key_dispatch,
        "after_rem": matched_rem,
    }


def _collect_npc_edge_entries(r: dict) -> Counter:
    """Count exact edge entries on day r['day'] from departure records only (never city-change diff)."""
    d = r["day"]
    counts: Counter = Counter()  # (edge, role, load_state) -> count
    # 1) Direct carrier trips & self-trading merchant trips in r["npc"]
    for e in r["npc"]:
        actor = e.get("actor", "")
        role = NPC_ROLES.get(actor, "unknown")
        if "trip" in e:
            trip = e["trip"]
            fare = trip.get("fare") or {}
            edge = fare.get("edge", "")
            if not edge:
                continue
            load_qty = trip.get("load_used", 0) or sum(j.get("quantity", 0) for j in trip.get("jobs", []))
            load_state = "loaded" if load_qty > 0 else "empty"
            counts[(edge, role, load_state)] += 1
        elif "edge" in e:
            edge = e["edge"]
            cargo = e.get("cargo") or {}
            cargo_qty = sum(cargo.values()) if isinstance(cargo, dict) else 0
            load_state = "loaded" if cargo_qty > 0 else "empty"
            counts[(edge, role, load_state)] += 1

    # 2) Relay contract edge departures (r["events"] is cumulative -> strictly filter e["day"] == d!)
    contracts = r.get("contracts") or {}
    for e in r.get("events") or []:
        if e.get("day") != d:
            continue
        et = e.get("event")
        ct = contracts.get(str(e.get("id")))
        if not ct:
            continue
        if et in ("accept", "depart", "pickup"):
            idx = e.get("index", -1)
            edges = ct.get("edges") or []
            if 0 <= idx < len(edges):
                edge = edges[idx]["edge"]
                actor = e.get("leg_actor") or e.get("actor", "")
                role = NPC_ROLES.get(actor, "unknown")
                loaded = e.get("holder") == actor
                counts[(edge, role, "loaded" if loaded else "empty")] += 1
        if et == "empty_depart" or (et == "accept" and e.get("rear_state") == "moving"):
            ridx = e.get("rear_index", -1)
            jobs = ct.get("jobs") or []
            ee = jobs[1].get("empty_edges", []) if len(jobs) > 1 else []
            if 0 <= ridx < len(ee):
                edge = ee[ridx]["edge"]
                rear_actor = e.get("rear") or e.get("actor", "")
                role = NPC_ROLES.get(rear_actor, "unknown")
                counts[(edge, role, "empty")] += 1
    return counts


def _record_origin_flow(
    flows: dict[tuple, dict],
    mode: str,
    day: int,
    src: str,
    pid: str,
    dest: str,
    purpose: str,
    channel: str,
    kind: str,
    qty: int,
    actual_dist: int | None,
) -> None:
    if not src or not dest or not pid:
        return
    pg = _purpose_group(purpose)
    key = (mode, src, pid, dest, pg, channel)
    rec = flows.get(key)
    if rec is None:
        rec = {
            "dist": actual_dist,
            "sent_days": [],
            "arr_days": [],
        }
        flows[key] = rec
    elif rec["dist"] is None and actual_dist is not None:
        rec["dist"] = actual_dist
    if kind == "sent":
        rec["sent_days"].extend([day] * qty)
    else:
        rec["arr_days"].extend([day] * qty)


def replay_origin(h: dict, rows: list[dict], n: int, mode: str) -> dict:
    rule = origin_settings(mode)
    factor = rule["factor"]
    prior.days(rows, n)
    prev = h["initial"]
    assert h["seed"] == 40401 and h["scale"] == "infra8" and prev["day"] == 119 and not prev["bg"]

    unused_bal: Counter = Counter()
    key_bal: dict[str, int] = {}
    prev_closing: dict[str, int] = {}

    pending: dict[str, dict] = {}
    seen: set[str] = set()
    jobs_meta: dict[int, dict] = {}
    arrivals: dict[int, int] = {}
    delays: Counter = Counter()
    escrow = Escrow()
    ages: dict[str, int] = {}

    daily_out: list[dict] = []
    cargo_out: list[dict] = []
    same_key_passes: list[dict] = []
    road_days: dict[str, list[dict]] = defaultdict(list)
    dispatch_out: dict[str, list[dict]] = defaultdict(list)

    for r in rows:
        day = r["day"]
        s = r["shipment"]
        t = r["received"]
        tag = {"mode": mode, "day": day, "ship_day": day - 1}
        assert s["day"] == day - 1 == prev["day"] and t["day"] == day
        assert r["capacity_unit"] == "16ticks"
        assert s["ticks"] == {}
        blocked = set(r["blocked_edges"])
        assert isinstance(r["blocked_edges"], list)
        oticks = r["origin_ticks"]
        assert isinstance(oticks, dict)

        added_by_edge = {k: factor * v for k, v in rate.items()}
        cap_by_edge = {k: max(160, 7 * added_by_edge[k]) for k in rate}
        old_unused = unused_bal.copy()
        old_key_bal = key_bal.copy()

        for k in rate:
            if k not in blocked:
                unused_bal[k] = min(cap_by_edge[k], unused_bal[k] + added_by_edge[k])
        for okey in list(key_bal.keys()):
            k, _src = okey.split("|", 1)
            if k not in blocked:
                key_bal[okey] = min(cap_by_edge[k], key_bal[okey] + added_by_edge[k])

        def get_bal(edge_id: str, src_city: str) -> int:
            okey = f"{edge_id}|{src_city}"
            if okey in key_bal:
                return key_bal[okey]
            return unused_bal[edge_id]

        def spend_bal(edge_id: str, src_city: str, cost: int) -> None:
            okey = f"{edge_id}|{src_city}"
            cur = get_bal(edge_id, src_city)
            assert cur >= cost, (day, okey, cur, cost)
            key_bal[okey] = cur - cost

        delayed: dict[str, int] = {}
        resumed: list[int] = []
        held: set[str] = set()
        blocked_by_key: dict[str, list[dict]] = defaultdict(list)
        used_by_key: Counter = Counter()
        dep_count: Counter = Counter()
        dep_size: Counter = Counter()
        relay_dep_size: Counter = Counter()
        dep_origins: dict[str, set[str]] = defaultdict(set)
        dep_products: dict[str, set[str]] = defaultdict(set)

        waiting = [j for j in pending.values() if j["state"] == "waiting"]
        for j in sorted(waiting, key=lambda x: (x["wait_since"], x["contract"], x["job_id"])):
            p, i = j["path"], j["index"]
            k = p["edges"][i]
            src_city = j["src"]
            assert src_city == p["cities"][0]
            okey = f"{k}|{src_city}"
            cost = 16 * j["size"]
            if k in blocked or okey in held or get_bal(k, src_city) < cost:
                if day - 1 - j["wait_since"] >= 7 and k not in blocked:
                    held.add(okey)
                blocked_by_key[okey].append(j)
                delays[j["job_id"]] += 1
                j["eta"] += 1
                delayed[str(j["job_id"])] = j["eta"]
            else:
                assert okey not in held and k not in blocked
                for big in blocked_by_key[okey]:
                    wait_d = day - 1 - big["wait_since"]
                    same_key_passes.append({
                        "mode": mode, "day": day, "edge": k, "origin": src_city,
                        "large": big["job_id"], "small": j["job_id"],
                        "wait": wait_d, "threshold": int(wait_d >= 7),
                    })
                    assert wait_d < 7, ("7d+ same-key pass violation!", day, okey, big["job_id"], j["job_id"], wait_d)
                spend_bal(k, src_city, cost)
                used_by_key[okey] += cost
                dep_count[k] += 1
                dep_size[k] += j["size"]
                if i >= 1:
                    relay_dep_size[k] += j["size"]
                dep_origins[k].add(src_city)
                dep_products[k].add(j["pid"])
                resumed.append(j["job_id"])
                j.update(state="transit", entered=day - 1, edge_eta=day - 1 + p["lengths"][i])

        assert delayed == s["delayed"] and resumed == s["resumed"], (day, "resume mismatch")

        # Full candidate ranking + 2-pass allocation replay (R2-1)
        ages, disp_res = replay_dispatch_origin(
            prev, s, ages, get_bal, blocked, held, tag, dispatch_out, unit_ticks=16
        )

        # Validate every newly shipped job
        used_book: Counter = Counter()
        paid: Counter = Counter()
        contracts: dict[tuple[str, str], int] = {}
        dispatch_spend_check: Counter = Counter()
        for j in s["jobs"]:
            key = str(j["job_id"])
            assert key not in seen and j["quantity"] == 1 and j["pid"] in goods
            seen.add(key)
            p = route(j["src"], j["dest"])
            assert all(j["path"][fld] == val for fld, val in p.items())
            assert j["state"] == "transit" and j["elapsed"] == j["index"] == 0
            assert j["departure_day"] == j["entered"] == day - 1
            assert j["edge_eta"] == day - 1 + p["lengths"][0]
            assert j["eta"] == day - 1 + p["days"] and j["size"] == sizes[j["pid"]]
            assert j["contract"] == contracts.setdefault((j["buy"], j["sell"]), j["job_id"])
            for side, field in [("sell", "ask"), ("buy", "bid")]:
                addr = j[side]
                oid, count, price, _ = prev["book"][addr]
                assert j[side + "_id"] == oid and j["pid"] == addr.split("/")[2]
                eq(j[field], price)
                used_book[addr] += 1
                assert used_book[addr] <= count
            assert j["sell"] == "/".join([j["src"], "free", j["pid"], "sell"])
            assert j["buy"] == "/".join([j["dest"], j["purpose"], j["pid"], "buy"])
            free, _, prot, _ = prev["stock"][j["src"]][j["pid"]]
            assert used_book[j["sell"]] <= free - prot + 1e-8
            fee = 0.05 * j["size"] * math.sqrt(p["days"])
            for field in ("fee", "freight"):
                eq(j[field], fee)
            eq(j["goods"], j["ask"])
            eq(j["reserved_goods"], j["ask"])
            assert j["ask"] + fee <= j["bid"] + 1e-8
            payer = tuple(j["payer"][:2])
            assert payer == ("city_public" if j["purpose"] == "public" else "city_private", j["dest"])
            paid[payer] += j["ask"] + fee
            assert paid[payer] <= accounts(prev)[payer] + 1e-8

            e0 = p["edges"][0]
            okey = f"{e0}|{j['src']}"
            assert e0 not in blocked and okey not in held
            cost = 16 * j["size"]
            spend_bal(e0, j["src"], cost)
            dispatch_spend_check[okey] += cost
            used_by_key[okey] += cost
            dep_count[e0] += 1
            dep_size[e0] += j["size"]
            dep_origins[e0].add(j["src"])
            dep_products[e0].add(j["pid"])
            jobs_meta[j["job_id"]] = j
            pending[key] = j.copy()

        assert dispatch_spend_check == disp_res["used_by_key"], (day, "dispatch spend mismatch")

        # Verify every materialized origin_ticks entry (5 columns + carryover + blockade freeze)
        assert set(oticks.keys()) == set(key_bal.keys()), (day, "materialized keys mismatch")
        for okey, rec in oticks.items():
            assert set(rec.keys()) == {"prev", "added", "overflow", "used", "closing"}
            k, _src = okey.split("|", 1)
            exp_prev = old_key_bal[okey] if okey in old_key_bal else old_unused[k]
            if okey in prev_closing:
                assert rec["prev"] == prev_closing[okey], (day, okey, rec["prev"], prev_closing[okey])
            exp_add = 0 if k in blocked else added_by_edge[k]
            exp_ovf = 0 if k in blocked else max(0, exp_prev + exp_add - cap_by_edge[k])
            exp_used = used_by_key[okey]
            exp_close = exp_prev + exp_add - exp_ovf - exp_used
            assert rec["prev"] == exp_prev, (day, okey, "prev", rec, exp_prev)
            assert rec["added"] == exp_add, (day, okey, "added", rec, exp_add)
            assert rec["overflow"] == exp_ovf, (day, okey, "overflow", rec, exp_ovf)
            assert rec["used"] == exp_used, (day, okey, "used", rec, exp_used)
            assert rec["closing"] == exp_close == key_bal[okey] and exp_close >= 0, (day, okey, "closing", rec, exp_close)
            if k in blocked:
                assert rec["added"] == 0 and rec["overflow"] == 0 and rec["used"] == 0 and rec["closing"] == rec["prev"]
            prev_closing[okey] = rec["closing"]

        # Unload edges and final arrivals
        edges, arrived = [], []
        for key, j in list(pending.items()):
            if j["state"] == "waiting" or j["edge_eta"] > day:
                continue
            assert j["edge_eta"] == day
            p, i = j["path"], j["index"]
            cost = j["fee"] * p["lengths"][i] / p["days"]
            edges.append([j["job_id"], p["edges"][i], *p["cities"][i : i + 2], cost / 2, cost / 2])
            j["elapsed"] += p["lengths"][i]
            j["index"] += 1
            j["freight"] -= cost
            if i + 1 == len(p["edges"]):
                assert j["eta"] == day
                j.update(state="delivered", reserved_goods=0.0)
                arrived.append(pending.pop(key))
            else:
                j.update(state="waiting", wait_since=day)

        for a, b in zip(t["edges"], edges, strict=True):
            assert a[:4] == b[:4]
            eq(a[4], b[4])
            eq(a[5], b[5])
        for a, b in zip(t["jobs"], arrived, strict=True):
            same(a, b)
        assert pending.keys() == r["bg"].keys()
        for key, j in pending.items():
            same(r["bg"][key], j)
            assert j["src"] == jobs_meta[int(key)]["src"]
            assert j["eta"] > day

        for j in t["jobs"]:
            arrivals[j["job_id"]] = day

        escrow.step(day, s["jobs"], t["jobs"], r["bg"], r["receipts"])
        d_row = base_daily(mode, r)
        assert d_row["sent"] - d_row["arrived"] == len(pending) - len(prev["bg"])
        eq(sum(escrow.balance.values()), d_row["held_goods"])

        wait_by_road = Counter(j["path"]["edges"][j["index"]] for j in pending.values() if j["state"] == "waiting")
        max_wait_by_road: dict[str, int] = defaultdict(int)
        for j in pending.values():
            if j["state"] == "waiting":
                rk = j["path"]["edges"][j["index"]]
                max_wait_by_road[rk] = max(max_wait_by_road[rk], day - j["wait_since"])

        for k in sorted(rate):
            road_days[k].append({
                "day": day,
                "dep_count": dep_count[k],
                "dep_size": dep_size[k],
                "relay_dep_size": relay_dep_size[k],
                "dep_origins": dep_origins[k],
                "dep_products": dep_products[k],
                "end_waiting": wait_by_road[k],
                "max_wait": max_wait_by_road[k],
                "held_keys": sum(1 for ok in held if ok.startswith(k + "|")),
                "held_edges": "NA",
                "overflow": sum(rec["overflow"] for ok, rec in oticks.items() if ok.startswith(k + "|")),
            })

        iron_info = disp_res["iron"]
        d_row.update({
            "ship_day": day - 1,
            "oldest_wait": max((delays[j["job_id"]] for j in pending.values()), default=0),
            "pending20": sum(delays[j["job_id"]] >= 20 for j in pending.values()),
            "held_keys": len(held),
            "materialized_keys": len(oticks),
            "overflow_ticks": sum(rec["overflow"] for rec in oticks.values()),
            "same_key_passes_total": sum(1 for x in same_key_passes if x["day"] == day),
            "same_key_passes_7d": sum(1 for x in same_key_passes if x["day"] == day and x["threshold"]),
            "iron_bid": iron_info["bid"],
            "iron_sent": iron_info["iron_sent"],
            "coal_14_to_16_iron_selected": sum(
                p["accepted"] for p in dispatch_out["pairs"]
                if p["day"] == day and p["src"] == "RE0014" and p["status"] == "selected"
            ),
            "coal_14_to_16_sent": sum(1 for j in s["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016"),
            "coal_14_to_16_iron_sent": sum(1 for j in s["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016" and j["purpose"] == IRON),
            "coal_14_to_16_arr": sum(1 for j in t["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016"),
            "coal_14_to_16_iron_arr": sum(1 for j in t["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016" and j["purpose"] == IRON),
        })
        daily_out.append(d_row)
        prev = r

    for jid, j in jobs_meta.items():
        stop = arrivals.get(jid)
        cargo_out.append({
            "mode": mode, "job": jid, "pid": j["pid"], "src": j["src"], "dest": j["dest"],
            "purpose": j["purpose"], "start": j["departure_day"], "arrival": stop,
            "elapsed": (stop or (119 + n)) - j["departure_day"], "wait": delays[jid], "goods": j["goods"],
            "path_days": j["path"]["days"],
        })
    assert sum(delays.values()) == sum(x["delayed"] for x in daily_out)
    return {
        "daily": daily_out,
        "cargo": cargo_out,
        "passes": same_key_passes,
        "road_days": road_days,
        "pairs": dispatch_out["pairs"],
        "rounded": dispatch_out["rounded"],
        "dispatch_days": dispatch_out["dispatch_days"],
    }


def _build_i5_supplement(h: dict, rows: list[dict], out5: dict) -> dict:
    """Derive I5 road_days (all 30 edges), coal 14->16 counts, and cargo path_days without editing 5d audit."""
    prev = h["initial"]
    road_days: dict[str, list[dict]] = defaultdict(list)
    edges_by_day_edge = {(x["day"], x["edge"]): x for x in out5["edges"]}
    coal_by_day: dict[int, dict[str, int]] = {}
    pairs_by_day: dict[int, int] = Counter(
        p["day"] for p in out5["pairs"] if p["src"] == "RE0014" and p["status"] == "selected"
    )
    job_path_days: dict[int, int] = {}

    for r in rows:
        d = r["day"]
        s = r["shipment"]
        t = r["received"]
        dep_count: Counter = Counter()
        dep_size: Counter = Counter()
        relay_dep_size: Counter = Counter()
        dep_origins: dict[str, set[str]] = defaultdict(set)
        dep_products: dict[str, set[str]] = defaultdict(set)

        for jid in s["resumed"]:
            j = prev["bg"][str(jid)]
            i = j["index"]
            k = j["path"]["edges"][i]
            dep_count[k] += 1
            dep_size[k] += j["size"]
            if i >= 1:
                relay_dep_size[k] += j["size"]
            dep_origins[k].add(j["src"])
            dep_products[k].add(j["pid"])

        for j in s["jobs"]:
            k = j["path"]["edges"][0]
            dep_count[k] += 1
            dep_size[k] += j["size"]
            dep_origins[k].add(j["src"])
            dep_products[k].add(j["pid"])
            job_path_days[j["job_id"]] = j["path"]["days"]

        max_wait_by_road: dict[str, int] = defaultdict(int)
        for j in r["bg"].values():
            if j["state"] == "waiting":
                rk = j["path"]["edges"][j["index"]]
                max_wait_by_road[rk] = max(max_wait_by_road[rk], d - j["wait_since"])

        for k in sorted(rate):
            er = edges_by_day_edge[(d, k)]
            road_days[k].append({
                "day": d,
                "dep_count": dep_count[k],
                "dep_size": dep_size[k],
                "relay_dep_size": relay_dep_size[k],
                "dep_origins": dep_origins[k],
                "dep_products": dep_products[k],
                "end_waiting": er["closing"],
                "max_wait": max_wait_by_road[k],
                "held_keys": "NA",
                "held_edges": er["held"],
                "overflow": er["expired"],
            })

        coal_by_day[d] = {
            "coal_14_to_16_iron_selected": pairs_by_day.get(d, 0),
            "coal_14_to_16_sent": sum(1 for j in s["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016"),
            "coal_14_to_16_iron_sent": sum(1 for j in s["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016" and j["purpose"] == IRON),
            "coal_14_to_16_arr": sum(1 for j in t["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016"),
            "coal_14_to_16_iron_arr": sum(1 for j in t["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016" and j["purpose"] == IRON),
        }
        prev = r

    for d_row in out5["daily"]:
        d_row.update(coal_by_day[d_row["day"]])
    for c_row in out5["cargo"]:
        c_row["path_days"] = job_path_days.get(c_row["job"], "NA")

    return {"road_days": road_days}


def run_self_test() -> None:
    """Synthetic test proving replay_dispatch_origin catches swapped candidate ranking."""
    book = {
        "RE0001/free/PR053/sell": [1, 2, 10.0, 119],
        "RE0002/free/PR053/sell": [2, 2, 12.0, 119],
        "RE0016/industry:RE0016:IRON/PR053/buy": [3, 1, 40.0, 119],
    }
    stock = {
        "RE0001": {"PR053": [10.0, {}, 0.0, 10.0]},
        "RE0002": {"PR053": [10.0, {}, 0.0, 10.0]},
    }
    prev = {
        "day": 119,
        "book": book,
        "stock": stock,
        "funds": {"private": {"RE0016": 200.0}, "public": {}},
        "contracts": {},
        "npc": [],
        "arrivals": [],
        "received": {"jobs": []},
    }
    # Compute true scores for RE0001 (ask=10) vs RE0002 (ask=12)
    p1 = paths("RE0001", "RE0016")
    p2 = paths("RE0002", "RE0016")
    sz = sizes["PR053"]
    fee1 = 0.05 * sz * math.sqrt(p1["days"])
    fee2 = 0.05 * sz * math.sqrt(p2["days"])
    s1 = (40.0 - 10.0 - fee1) / 10.0
    s2 = (40.0 - 12.0 - fee2) / 12.0
    assert s1 > s2 + 0.1, (s1, s2)

    def get_bal(_edge: str, _src: str) -> int:
        return 1000

    good_s = {
        "candidates": 2,
        "skipped": {"route": 0, "price": 0, "capacity": 0, "funds": 0, "protection": 0, "supply": 0},
        "jobs": [{
            "buy": "RE0016/industry:RE0016:IRON/PR053/buy",
            "sell": "RE0001/free/PR053/sell",
            "score": s1,
        }],
    }
    out_good: dict[str, list[dict]] = defaultdict(list)
    _ages, _res = replay_dispatch_origin(prev, good_s, {}, get_bal, set(), set(), {"mode": "TEST", "day": 120}, out_good)
    assert out_good["dispatch_days"][0]["exact_match"] == 1
    assert out_good["dispatch_days"][0]["selected_units"] == 1
    assert len(out_good["pairs"]) == 2  # both selected and unselected recorded!

    # Now swap the chosen candidate to the lower-scoring RE0002 (not within 1e-12)
    swapped_s = {
        "candidates": 2,
        "skipped": {"route": 0, "price": 0, "capacity": 0, "funds": 0, "protection": 0, "supply": 0},
        "jobs": [{
            "buy": "RE0016/industry:RE0016:IRON/PR053/buy",
            "sell": "RE0002/free/PR053/sell",
            "score": s2,
        }],
    }
    out_bad: dict[str, list[dict]] = defaultdict(list)
    detected = False
    try:
        replay_dispatch_origin(prev, swapped_s, {}, get_bal, set(), set(), {"mode": "TEST", "day": 120}, out_bad)
    except AssertionError as exc:
        detected = "dispatch replay mismatch" in str(exc) and "'index': 0" in str(exc)
    assert detected, "Expected synthetic rank-swap test to detect mismatch at index 0!"
    print("SELF_TEST PASS: origin dispatch replay accepts valid order (2 candidates, 1 selected) and rejects swapped rank at index 0.")


def main(raw_root: Path, modes: list[str]) -> None:
    results = {}
    for mode in modes:
        if mode == "I5":
            h, rows, f = read_5d(raw_root / "I5", "I5", 60)
            out5 = replay_5d(h, rows, 60, "I5")
            supp = _build_i5_supplement(h, rows, out5)
            out5["road_days"] = supp["road_days"]
            ledger(h, rows, f)
            save_csv("I5_daily", out5["daily"])
            save_csv("I5_cargo", out5["cargo"])
            save_csv("I5_passes", out5["passes"])
            save_csv("I5_pairs", out5["pairs"])
            if out5["rounded"]:
                save_csv("I5_rounded", out5["rounded"])
            results["I5"] = ("5d", h, rows, f, out5)
        else:
            h, rows, f, _sha = read_origin(raw_root / mode, mode, 60)
            out = replay_origin(h, rows, 60, mode)
            ledger(h, rows, f)
            save_csv(f"{mode}_daily", out["daily"])
            save_csv(f"{mode}_cargo", out["cargo"])
            save_csv(f"{mode}_passes", out["passes"])
            save_csv(f"{mode}_pairs", out["pairs"])
            save_csv(f"{mode}_dispatch_days", out["dispatch_days"])
            if out["rounded"]:
                save_csv(f"{mode}_rounded", out["rounded"])
            results[mode] = ("5d2", h, rows, f, out)
        print(f"AUDIT PASS {mode} (94,700G + physical + reservations + escrow + origin ledger + dispatch replay)", flush=True)

    comp_rows: list[dict] = []
    roads_rows: list[dict] = []
    road_cmp_rows: list[dict] = []
    remote_rows: list[dict] = []
    perf_rows: list[dict] = []
    npc_rows: list[dict] = []
    settle_rows: list[dict] = []
    city_rows: list[dict] = []
    prod_rows: list[dict] = []
    origin_flow_rows: list[dict] = []
    purpose_split_rows: list[dict] = []
    wait_dist_rows: list[dict] = []
    seller_collect_rows: list[dict] = []

    for mode in modes:
        kind, h, rows, _f, raw = results[mode]
        prev = h["initial"]
        esc = Escrow()
        days_agg: list[dict] = []
        cities_agg = defaultdict(list)
        people_agg = defaultdict(list)
        prods_agg = defaultdict(list)
        cash_agg = defaultdict(list)
        known_list: list[list] = []
        npc_edge_entries: dict[int, Counter] = {}
        flows: dict[tuple, dict] = {}
        purpose_days: list[dict] = []

        for r, macro in zip(rows, macro_daily(h, rows), strict=True):
            d = r["day"]
            for a_id, t_rec in actors(prev, r):
                people_agg[a_id].append(t_rec)

            # Exact departure-record-based NPC edge entries (R2-2)
            npc_edge_entries[d] = _collect_npc_edge_entries(r)

            for item in cashday(mode, prev, r, esc):
                cash_agg[item["city"]].append(item)

            # Purpose split & origin x product x dest flows (R2-3)
            pd_row: Counter = Counter()
            for j in r["shipment"]["jobs"]:
                pg = _purpose_bucket(j["purpose"])
                pgrp = _purpose_group(j["purpose"])
                pd_row[f"bg_sent_{pg}"] += j["quantity"]
                if pgrp != pg:
                    pd_row[f"bg_sent_{pgrp}"] += j["quantity"]
                _record_origin_flow(
                    flows, mode, r["shipment"]["day"], j["src"], j["pid"], j["dest"],
                    j["purpose"], "background", "sent", j["quantity"], j["path"]["days"],
                )
            for j in r["received"]["jobs"]:
                pg = _purpose_bucket(j["purpose"])
                pgrp = _purpose_group(j["purpose"])
                pd_row[f"bg_arr_{pg}"] += j["quantity"]
                if pgrp != pg:
                    pd_row[f"bg_arr_{pgrp}"] += j["quantity"]
                _record_origin_flow(
                    flows, mode, d, j["src"], j["pid"], j["dest"],
                    j["purpose"], "background", "arr", j["quantity"], j["path"]["days"],
                )
            for kind_m, j in moves(r):
                if kind_m in ("direct", "relay"):
                    pg = _purpose_bucket(j["purpose"])
                    pgrp = _purpose_group(j["purpose"])
                    pd_row[f"{kind_m}_arr_{pg}"] += j["quantity"]
                    if pgrp != pg:
                        pd_row[f"{kind_m}_arr_{pgrp}"] += j["quantity"]
                    adist = j["path"]["days"] if "path" in j else (
                        DIST[j["src"], j["dest"]][0][0] if (j["src"], j["dest"]) in DIST else None
                    )
                    _record_origin_flow(
                        flows, mode, d, j["src"], j["pid"], j["dest"],
                        j["purpose"], kind_m, "arr", j["quantity"], adist,
                    )
            for e in r["npc"]:
                if e.get("side") == "buy":
                    pg = _purpose_bucket(e["purpose"])
                    pgrp = _purpose_group(e["purpose"])
                    pd_row[f"merchant_arr_{pg}"] += e["quantity"]
                    if pgrp != pg:
                        pd_row[f"merchant_arr_{pgrp}"] += e["quantity"]
                    for lot in e.get("fifo", []):
                        src_l = lot.get("city", "")
                        adist = DIST[src_l, e["city"]][0][0] if (src_l, e["city"]) in DIST else None
                        _record_origin_flow(
                            flows, mode, d, src_l, e["pid"], e["city"],
                            e["purpose"], "merchant", "arr", lot["quantity"], adist,
                        )
            purpose_days.append(pd_row)

            fields = demands(r)
            for key, entry in r["morning"]["book"].items():
                c, _role_s, p, side = key.split("/")
                fields[c, p][side] += entry[1]
            for kind_m, j in moves(r):
                fields[j["dest"], j["pid"]][kind_m] += j["quantity"]
            for e in r["npc"]:
                if e.get("side") == "buy":
                    fields[e["city"], e["pid"]]["merchant"] += e["quantity"]
            for j in r["bg"].values():
                fields[j["dest"], j["pid"]]["pending"] += j["quantity"]
            day_rec = industry(r)
            for c in C:
                tiers = r["detail"]["classes"][c + ":DG01"]
                w_val = sum(t_["current"]["wanted"] for t_ in tiers.values())
                u_val = sum(t_["current"]["unmet"] for t_ in tiers.values())
                city = Counter(wanted=w_val, unmet=u_val, net=macro["net"][c])
                for p in P + FOCUS:
                    x = fields[c, p]
                    _free_s, _asg, _held_s, stock_s = r["stock"][c].get(p, [0, {}, 0, 0])
                    x["zero"] = int(stock_s <= 1e-9)
                    x["arr"] = sum(x[k] for k in ("background", "direct", "relay", "merchant"))
                    prods_agg[c, p].append(x)
                    if p in P:
                        city.update(zero=x["zero"])
                cities_agg[c].append(city)
                day_rec.update(city)
            known_list.append(macro["known"])
            day_rec.update(positive=len(known_list[-1]), zero_days=int(not known_list[-1]))
            t_d = base_daily(mode, r)
            day_rec.update({k: t_d[k] for k in ("sent", "arrived", "seller", "fare", "delayed", "resumed")})
            day_rec["shipment_value"] = sum(j["goods"] for j in r["shipment"]["jobs"])
            days_agg.append(day_rec)
            prev = r

        for lo, hi in WINDOWS:
            sl = slice(lo - 120, hi - 119)
            d_part = raw["daily"][sl]
            data = total(days_agg[sl])
            data.update({k: v for k, v in opportunities(known_list[sl]).items() if k not in data})
            rat = ratios(data)
            end_d = d_part[-1]
            samples = [base_daily(mode, r) for r in rows[sl]]
            us_s = _stats([x["us"] for x in samples])
            log_s = _stats([x["logistics_us"] for x in samples])
            npc_cash_chg = sum(sum(t_["cash_change"] for t_ in seq[sl]) for seq in people_agg.values())
            below50_days = sum(
                1 for c in C for x in cities_agg[c][sl] if x["wanted"] > 0 and x["unmet"] > 0.5 * x["wanted"]
            )
            below70_cities = sum(
                1 for c in C if fill(sum(x["wanted"] for x in cities_agg[c][sl]), sum(x["unmet"] for x in cities_agg[c][sl])) < 70
            )
            coal_14_16_sel = sum(x.get("coal_14_to_16_iron_selected", 0) for x in d_part)
            coal_14_16_s = sum(x.get("coal_14_to_16_sent", 0) for x in d_part)
            coal_14_16_is = sum(x.get("coal_14_to_16_iron_sent", 0) for x in d_part)
            coal_14_16_a = sum(x.get("coal_14_to_16_arr", 0) for x in d_part)
            coal_14_16_ia = sum(x.get("coal_14_to_16_iron_arr", 0) for x in d_part)
            mat_keys_end = end_d.get("materialized_keys", "NA")
            ovf_sum = sum(x.get("overflow_ticks", 0) for x in d_part) if kind == "5d2" else sum(x.get("expired", 0) for x in d_part)
            same_pass_7d = sum(x.get("same_key_passes_7d", 0) for x in d_part) if kind == "5d2" else sum(x.get("late_pairs", 0) for x in d_part)
            comp_rows.append({
                "mode": mode, "lo": lo, "hi": hi,
                "sent": sum(x["sent"] for x in d_part),
                "arrived": sum(x["arrived"] for x in d_part),
                "end_pending": end_d["pending"],
                "end_waiting": end_d["waiting"],
                "end_transit": end_d["pending"] - end_d["waiting"],
                "waiting_days": sum(x["waiting"] for x in d_part),
                "delayed": sum(x["delayed"] for x in d_part),
                "oldest_wait": end_d.get("oldest_wait", 0),
                "pending20": end_d.get("pending20", 0),
                "same_key_pass_7d": same_pass_7d,
                "held_goods_end": round(end_d["held_goods"], 4),
                "fill_pct": round(rat["fill"], 4),
                "net_prod_pct": round(rat["net_pct"], 4),
                "below70_cities": below70_cities,
                "below50_city_days": below50_days,
                "coal_only_days": data.get("coal_only", 0),
                "coal_14_to_16_iron_selected": coal_14_16_sel,
                "coal_14_to_16_sent": coal_14_16_s,
                "coal_14_to_16_iron_sent": coal_14_16_is,
                "coal_14_to_16_arr": coal_14_16_a,
                "coal_14_to_16_iron_arr": coal_14_16_ia,
                "positive_opp_days": data.get("positive", 0),
                "zero_opp_days": data.get("zero_days", 0),
                "npc_cash_change": round(npc_cash_chg, 4),
                "materialized_keys_end": mat_keys_end,
                "overflow_ticks": ovf_sum,
                "us_p50": us_s["p50"], "us_p95": us_s["p95"], "us_max": us_s["max"],
                "log_us_p50": log_s["p50"], "log_us_p95": log_s["p95"], "log_us_max": log_s["max"],
            })
            perf_rows.append({
                "mode": mode, "lo": lo, "hi": hi,
                "daily_us_p50": us_s["p50"], "daily_us_p95": us_s["p95"], "daily_us_max": us_s["max"],
                "infra_us_p50": log_s["p50"], "infra_us_p95": log_s["p95"], "infra_us_max": log_s["max"],
                "materialized_keys_end": mat_keys_end,
            })
            # Commercial vs infra purpose split (with conservation assertions!)
            ps = total(purpose_days[sl])
            assert ps["bg_sent_commercial"] + ps["bg_sent_infra"] == sum(x["sent"] for x in d_part), (mode, lo, hi, "bg_sent split mismatch")
            assert ps["bg_arr_commercial"] + ps["bg_arr_infra"] == sum(x["arrived"] for x in d_part), (mode, lo, hi, "bg_arr split mismatch")
            for pfx_ps in ("bg_sent", "bg_arr", "direct_arr", "relay_arr", "merchant_arr"):
                assert ps[f"{pfx_ps}_commercial"] == ps[f"{pfx_ps}_commercial_household"] + ps[f"{pfx_ps}_commercial_public"], (mode, lo, hi, pfx_ps)
            purpose_split_rows.append({
                "mode": mode, "lo": lo, "hi": hi,
                **{k: ps[k] for k in (
                    "bg_sent_commercial", "bg_sent_commercial_household", "bg_sent_commercial_public", "bg_sent_infra",
                    "bg_arr_commercial", "bg_arr_commercial_household", "bg_arr_commercial_public", "bg_arr_infra",
                    "direct_arr_commercial", "direct_arr_commercial_household", "direct_arr_commercial_public", "direct_arr_infra",
                    "relay_arr_commercial", "relay_arr_commercial_household", "relay_arr_commercial_public", "relay_arr_infra",
                    "merchant_arr_commercial", "merchant_arr_commercial_household", "merchant_arr_commercial_public", "merchant_arr_infra",
                )},
            })
            # Wait-day distribution & seller-level collection days (background cargo cohorts)
            cohorts = [j for j in raw["cargo"] if lo - 1 <= j["start"] < hi]
            for label_g, grp in [
                ("all", cohorts),
                ("delivered", [j for j in cohorts if j["arrival"] is not None]),
                ("unpaid_end", [j for j in cohorts if j["arrival"] is None]),
            ]:
                waits = [j["wait"] for j in grp]
                st = _stats(waits)
                wait_dist_rows.append({
                    "mode": mode, "lo": lo, "hi": hi, "cohort": label_g,
                    "units": len(grp),
                    "wait_p50": st["p50"], "wait_p90": st["p90"], "wait_p95": st["p95"],
                    "wait_max": st["max"], "wait_mean": st["mean"],
                    "wait_0": sum(w == 0 for w in waits),
                    "wait_1_6": sum(1 <= w <= 6 for w in waits),
                    "wait_7_19": sum(7 <= w <= 19 for w in waits),
                    "wait_20plus": sum(w >= 20 for w in waits),
                })
            by_seller: dict[str, list[dict]] = defaultdict(list)
            for j in cohorts:
                by_seller[j["src"]].append(j)
            for src_key in ["ALL"] + sorted(by_seller.keys()):
                grp = cohorts if src_key == "ALL" else by_seller[src_key]
                done_days = [j["arrival"] - j["start"] for j in grp if j["arrival"] is not None and j["arrival"] <= hi]
                unpaid_ages = [(hi - j["start"]) for j in grp if j["arrival"] is None or j["arrival"] > hi]
                st_d = _stats(done_days)
                st_u = _stats(unpaid_ages)
                seller_collect_rows.append({
                    "mode": mode, "lo": lo, "hi": hi, "seller_city": src_key,
                    "shipped": len(grp), "collected_in_window": len(done_days),
                    "unpaid_at_window_end": len(unpaid_ages),
                    "collect_days_p50": st_d["p50"], "collect_days_p95": st_d["p95"],
                    "collect_days_max": st_d["max"], "collect_days_mean": st_d["mean"],
                    "unpaid_age_p50": st_u["p50"], "unpaid_age_max": st_u["max"],
                    "non_bg_note": "NA(background_escrow_only)",
                })

            for c in C:
                seq = cities_agg[c][sl]
                x = total(seq)
                _l, best, _r = streak([t_["wanted"] > 0 and t_["unmet"] > 0.5 * t_["wanted"] for t_ in seq])
                city_rows.append({"mode": mode, "lo": lo, "hi": hi, "city": c, **x, "fill": round(fill(x["wanted"], x["unmet"]), 4), "longest_below50": best})
                b_c = cash_agg[c][sl]
                settle_rows.append({
                    "mode": mode, "lo": lo, "hi": hi, "city": c,
                    "shipped": round(sum(t_["shipped"] for t_ in b_c), 4),
                    "paid": round(sum(t_["paid"] for t_ in b_c), 4),
                    "min_cash": round(min(t_["cash"] for t_ in b_c), 4),
                    "end_cash": round(b_c[-1]["cash"], 4),
                    "held_end": round(b_c[-1]["held"], 4),
                })
            for actor_id, seq in sorted(people_agg.items()):
                x = total(seq[sl])
                npc_rows.append({
                    "mode": mode, "lo": lo, "hi": hi, "actor": actor_id,
                    "role": NPC_ROLES.get(actor_id, "unknown"),
                    "cash_change": round(x["cash_change"], 4),
                    "empty_days": x["empty"],
                    "loaded_days": x["mixed"] + x["bulk"] + x["other"],
                })
            for (c, p), seq in sorted(prods_agg.items()):
                part = seq[sl]
                g = gap([(i, t_["buy"], t_["arr"]) for i, t_ in enumerate(part, lo)])
                x = total(part)
                sources = [a_c for a_c in C if any(t_["rated"] for t_ in prods_agg[a_c, p]) and (a_c, c) in DIST]
                dist_v = min((DIST[a_c, c][0][0] for a_c in sources), default=None)
                band = "NA" if dist_v is None else "local" if not dist_v else "1-2" if dist_v <= 2 else "3-5" if dist_v <= 5 else "6+"
                prod_rows.append({
                    "mode": mode, "lo": lo, "hi": hi, "city": c, "pid": p,
                    "distance_basis": "nearest_rated_origin_mixed_arrivals",
                    "band": band, "distance": dist_v,
                    "fixed_102": int((c, p) in FIXED_REMOTE_6),
                    "buy": x["buy"], "arr": x["arr"], "zero": x["zero"], "first": g["first"], "arrival": g["arrival"],
                    "pending_end": part[-1]["pending"],
                })

            # ALL 30 roads x 4 windows for I5, I6, I7 (including zeros!) keyed by edge_id
            win_roads: list[dict] = []
            for eid in sorted(rate):
                rd_sl = raw["road_days"][eid][sl]
                tot_dep = sum(x["dep_count"] for x in rd_sl)
                tot_size = sum(x["dep_size"] for x in rd_sl)
                rel_size = sum(x["relay_dep_size"] for x in rd_sl)
                all_orig = set().union(*(x["dep_origins"] for x in rd_sl))
                all_prod = set().union(*(x["dep_products"] for x in rd_sl))
                c_load = sum(npc_edge_entries[d_i][(eid, "logistics", "loaded")] for d_i in range(lo, hi + 1))
                c_empty = sum(npc_edge_entries[d_i][(eid, "logistics", "empty")] for d_i in range(lo, hi + 1))
                m_load = sum(npc_edge_entries[d_i][(eid, "profit", "loaded")] for d_i in range(lo, hi + 1))
                m_empty = sum(npc_edge_entries[d_i][(eid, "profit", "empty")] for d_i in range(lo, hi + 1))
                held_k = sum(x["held_keys"] for x in rd_sl) if kind == "5d2" else "NA"
                held_e = sum(x["held_edges"] for x in rd_sl) if kind != "5d2" else "NA"
                rr = {
                    "mode": mode, "lo": lo, "hi": hi, "edge": eid,
                    "is_focus": int(eid in FOCUS_ROADS),
                    "dep_count": tot_dep, "dep_size": tot_size,
                    "distinct_origins": len(all_orig), "distinct_products": len(all_prod),
                    "relay_ratio": round(rel_size / tot_size, 4) if tot_size > 0 else "NA",
                    "npc_entries": c_load + c_empty + m_load + m_empty,
                    "npc_empty_entries": c_empty + m_empty,
                    "carrier_loaded": c_load,
                    "carrier_empty": c_empty,
                    "merchant_loaded": m_load,
                    "merchant_empty": m_empty,
                    "waiting_days": sum(x["end_waiting"] for x in rd_sl),
                    "end_waiting": rd_sl[-1]["end_waiting"],
                    "max_wait": max(x["max_wait"] for x in rd_sl),
                    "held_key_days": held_k,
                    "held_edge_days": held_e,
                    "overflow_ticks": sum(x["overflow"] for x in rd_sl),
                }
                roads_rows.append(rr)
                win_roads.append(rr)
            assert len(win_roads) == 30, (mode, lo, hi, len(win_roads))

            # RT07/RT10/RT15 vs other 27 edges comparison
            other27 = [x for x in win_roads if not x["is_focus"]]
            for group_name, grp in [
                ("RT07", [x for x in win_roads if x["edge"] == "RT07"]),
                ("RT10", [x for x in win_roads if x["edge"] == "RT10"]),
                ("RT15", [x for x in win_roads if x["edge"] == "RT15"]),
                ("other27_mean", other27),
                ("other27_sum", other27),
            ]:
                if group_name == "other27_sum":
                    road_cmp_rows.append({
                        "mode": mode, "lo": lo, "hi": hi, "group": group_name, "edges": len(grp),
                        "dep_count": sum(x["dep_count"] for x in grp),
                        "dep_size": sum(x["dep_size"] for x in grp),
                        "npc_entries": sum(x["npc_entries"] for x in grp),
                        "carrier_loaded": sum(x["carrier_loaded"] for x in grp),
                        "carrier_empty": sum(x["carrier_empty"] for x in grp),
                        "merchant_loaded": sum(x["merchant_loaded"] for x in grp),
                        "merchant_empty": sum(x["merchant_empty"] for x in grp),
                        "waiting_days": sum(x["waiting_days"] for x in grp),
                        "end_waiting": sum(x["end_waiting"] for x in grp),
                        "max_wait": max(x["max_wait"] for x in grp),
                        "overflow_ticks": sum(x["overflow_ticks"] for x in grp),
                    })
                else:
                    n_e = len(grp)
                    road_cmp_rows.append({
                        "mode": mode, "lo": lo, "hi": hi, "group": group_name, "edges": n_e,
                        "dep_count": round(sum(x["dep_count"] for x in grp) / n_e, 2),
                        "dep_size": round(sum(x["dep_size"] for x in grp) / n_e, 2),
                        "npc_entries": round(sum(x["npc_entries"] for x in grp) / n_e, 2),
                        "carrier_loaded": round(sum(x["carrier_loaded"] for x in grp) / n_e, 2),
                        "carrier_empty": round(sum(x["carrier_empty"] for x in grp) / n_e, 2),
                        "merchant_loaded": round(sum(x["merchant_loaded"] for x in grp) / n_e, 2),
                        "merchant_empty": round(sum(x["merchant_empty"] for x in grp) / n_e, 2),
                        "waiting_days": round(sum(x["waiting_days"] for x in grp) / n_e, 2),
                        "end_waiting": round(sum(x["end_waiting"] for x in grp) / n_e, 2),
                        "max_wait": max(x["max_wait"] for x in grp),
                        "overflow_ticks": round(sum(x["overflow_ticks"] for x in grp) / n_e, 2),
                    })

            # Origin x product x dest actual-distance flows per window
            for (m_k, src, pid, dest, pg, ch), frec in sorted(flows.items()):
                s_in = [dd for dd in frec["sent_days"] if lo - 1 <= dd < hi] if ch == "background" else []
                a_in = [dd for dd in frec["arr_days"] if lo <= dd <= hi]
                if ch == "background" and not s_in and not a_in:
                    continue
                if ch != "background" and not a_in:
                    continue
                dist_act = frec["dist"] if frec["dist"] is not None else "NA"
                sent_qty: int | str = len(s_in) if ch == "background" else "NA"
                unreached: int | str = (len(s_in) - len(a_in)) if ch == "background" else "NA"
                if ch == "background":
                    # unreached for cohort shipped in window -> compare sent in window vs total arrived by hi
                    arr_all_in = sum(1 for dd in frec["arr_days"] if dd <= hi)
                    sent_all_in = sum(1 for dd in frec["sent_days"] if dd < hi)
                    unreached_note = f"sent_minus_arr_window={len(s_in)-len(a_in)}"
                    _ = (arr_all_in, sent_all_in, unreached_note)
                origin_flow_rows.append({
                    "mode": m_k, "lo": lo, "hi": hi,
                    "src": src, "pid": pid, "dest": dest,
                    "purpose_group": pg, "channel": ch,
                    "actual_distance": dist_act,
                    "sent_qty": sent_qty,
                    "arr_qty": len(a_in),
                    "window_net_unarrived": unreached,
                    "first_sent_day": min(s_in) if s_in else "NA",
                    "first_arr_day": min(a_in) if a_in else "NA",
                })

        # Remote summary (6+ fixed vs new)
        for lo, hi in WINDOWS:
            far = [x for x in prod_rows if x["mode"] == mode and x["lo"] == lo and x["hi"] == hi and x["band"] == "6+" and x["pid"] in P and x["first"]]
            fixed = [x for x in far if x["fixed_102"]]
            other = [x for x in far if not x["fixed_102"]]
            remote_rows.append({
                "mode": mode, "lo": lo, "hi": hi,
                "fixed6_demand": len(fixed), "fixed6_hit": sum(bool(x["arrival"]) for x in fixed),
                "other6_demand": len(other), "other6_hit": sum(bool(x["arrival"]) for x in other),
            })

    save_csv("comparison", comp_rows)
    save_csv("roads", roads_rows)
    save_csv("road_compare", road_cmp_rows)
    save_csv("remote", remote_rows)
    save_csv("perf", perf_rows)
    save_csv("cities", city_rows)
    save_csv("settlement", settle_rows)
    save_csv("npc", npc_rows)
    save_csv("products", prod_rows)
    save_csv("origin_flows", origin_flow_rows)
    save_csv("purpose_split", purpose_split_rows)
    save_csv("wait_dist", wait_dist_rows)
    save_csv("seller_collect", seller_collect_rows)
    print(
        "REPORTS WRITTEN:",
        [
            "comparison", "roads", "road_compare", "remote", "perf", "cities",
            "settlement", "npc", "products", "origin_flows", "purpose_split",
            "wait_dist", "seller_collect",
        ],
    )


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "--self-test":
        run_self_test()
    else:
        main(Path(sys.argv[1]), sys.argv[2:])
