"""5d-2 independent auditor & CSV reporter for origin-keyed 16-tick capacity (I6/I7/I8).

Reuses #104 5a/5c/5d modules read-only without modifying existing auditors.
Run from repository root: python3 -B others/tests/gom_c02c_mr5b2e1a5d2_infra_origin_audit.py <raw_root> <mode...>
"""

from __future__ import annotations

import csv
import hashlib
import json
import math
import sys
from collections import Counter, defaultdict
from math import ceil
from pathlib import Path
from statistics import median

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
    close,
    coal_routes,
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

PREFIX = TESTS_DIR / "gom_c02c_mr5b2e1a5d2_infra_origin_"
EXPECTED_MASTER = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"

# Fixed 6 distant (>=6d) staple demand pairs verified from #104 gom_c02c_mr5b2e1a5d_infra_queue_products.csv
FIXED_REMOTE_6 = (
    ("RE0009", "PR053"),
    ("RE0018", "PR016"),
    ("RE0018", "PR053"),
    ("RE0019", "PR053"),
    ("RE0021", "PR053"),
    ("RE0023", "PR053"),
)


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
        return {"p50": None, "p95": None, "max": None}
    return {"p50": median(vals), "p95": vals[ceil(0.95 * len(vals)) - 1], "max": max(vals)}


def replay_origin(h: dict, rows: list[dict], n: int, mode: str) -> dict:
    rule = origin_settings(mode)
    factor = rule["factor"]
    prior.days(rows, n)
    prev = h["initial"]
    assert h["seed"] == 40401 and h["scale"] == "infra8" and prev["day"] == 119 and not prev["bg"]

    # Independent reference day-by-day capacity tracker for EVERY (edge, origin) pair seen
    unused_bal = Counter()       # edge -> exact balance for any unmaterialized key
    key_bal: dict[str, int] = {} # edge|origin -> balance of materialized key
    prev_closing: dict[str, int] = {}

    pending: dict[str, dict] = {}
    seen: set[str] = set()
    jobs_meta: dict[int, dict] = {}
    arrivals: dict[int, int] = {}
    delays = Counter()
    escrow = Escrow()

    daily_out: list[dict] = []
    cargo_out: list[dict] = []
    same_key_passes: list[dict] = []
    # Per-road daily tracking (ALL 30 roads)
    road_days: dict[str, list[dict]] = defaultdict(list)

    for r in rows:
        day = r["day"]
        s = r["shipment"]
        t = r["received"]
        assert s["day"] == day - 1 == prev["day"] and t["day"] == day
        assert r["capacity_unit"] == "16ticks"
        assert s["ticks"] == {}
        blocked = set(r["blocked_edges"])
        assert isinstance(r["blocked_edges"], list)
        oticks = r["origin_ticks"]
        assert isinstance(oticks, dict)

        # Advance independent capacity balances (16 ticks/size)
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
        used_by_key = Counter()
        # Road stats for today
        dep_count = Counter()
        dep_size = Counter()
        relay_dep_size = Counter()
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

        # Validate every newly shipped job
        used_book, paid, contracts = Counter(), Counter(), {}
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
            used_by_key[okey] += cost
            dep_count[e0] += 1
            dep_size[e0] += j["size"]
            dep_origins[e0].add(j["src"])
            dep_products[e0].add(j["pid"])
            jobs_meta[j["job_id"]] = j
            pending[key] = j.copy()

        # Verify every single materialized origin_ticks entry independently (5 columns + carryover + blockade freeze!)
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
            assert j["src"] == jobs_meta[int(key)]["src"]  # immutable origin
            assert j["eta"] > day

        for j in t["jobs"]:
            arrivals[j["job_id"]] = day

        escrow.step(day, s["jobs"], t["jobs"], r["bg"], r["receipts"])
        d_row = base_daily(mode, r)
        assert d_row["sent"] - d_row["arrived"] == len(pending) - len(prev["bg"])
        eq(sum(escrow.balance.values()), d_row["held_goods"])

        # Track waiting jobs per road at day end
        wait_by_road = Counter(j["path"]["edges"][j["index"]] for j in pending.values() if j["state"] == "waiting")
        max_wait_by_road: dict[str, int] = defaultdict(int)
        for j in pending.values():
            if j["state"] == "waiting":
                rk = j["path"]["edges"][j["index"]]
                max_wait_by_road[rk] = max(max_wait_by_road[rk], day - j["wait_since"])

        # Track NPC edge entries (loaded vs empty) from movement log
        npc_entries = Counter()
        for a in r.get("fleet", []):
            # Fallback handled at report layer if edge transition missing; count from decisions/npc below
            pass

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
                "overflow": sum(rec["overflow"] for ok, rec in oticks.items() if ok.startswith(k + "|")),
            })

        d_row.update({
            "ship_day": day - 1,
            "oldest_wait": max((delays[j["job_id"]] for j in pending.values()), default=0),
            "pending20": sum(delays[j["job_id"]] >= 20 for j in pending.values()),
            "held_keys": len(held),
            "materialized_keys": len(oticks),
            "overflow_ticks": sum(rec["overflow"] for rec in oticks.values()),
            "same_key_passes_total": sum(1 for x in same_key_passes if x["day"] == day),
            "same_key_passes_7d": sum(1 for x in same_key_passes if x["day"] == day and x["threshold"]),
            "iron_sent": sum(1 for j in s["jobs"] if j["pid"] == COAL and j["dest"] == "RE0016" and j["purpose"] == IRON),
            "coal_14_to_16_sent": sum(1 for j in s["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016"),
            "coal_14_to_16_arr": sum(1 for j in t["jobs"] if j["pid"] == COAL and j["src"] == "RE0014" and j["dest"] == "RE0016"),
        })
        daily_out.append(d_row)
        prev = r

    for jid, j in jobs_meta.items():
        stop = arrivals.get(jid)
        cargo_out.append({
            "mode": mode, "job": jid, "pid": j["pid"], "src": j["src"], "dest": j["dest"],
            "purpose": j["purpose"], "start": j["departure_day"], "arrival": stop,
            "elapsed": (stop or (119 + n)) - j["departure_day"], "wait": delays[jid], "goods": j["goods"],
        })
    assert sum(delays.values()) == sum(x["delayed"] for x in daily_out)
    return {
        "daily": daily_out,
        "cargo": cargo_out,
        "passes": same_key_passes,
        "road_days": road_days,
    }


def main(raw_root: Path, modes: list[str]) -> None:
    results = {}
    for mode in modes:
        if mode == "I5":
            h, rows, f = read_5d(raw_root / "I5", "I5", 60)
            out5 = replay_5d(h, rows, 60, "I5")
            ledger(h, rows, f)
            save_csv("I5_daily", out5["daily"])
            results["I5"] = ("5d", h, rows, f, out5)
        else:
            h, rows, f, sha = read_origin(raw_root / mode, mode, 60)
            out = replay_origin(h, rows, 60, mode)
            ledger(h, rows, f)
            save_csv(f"{mode}_daily", out["daily"])
            save_csv(f"{mode}_cargo", out["cargo"])
            save_csv(f"{mode}_passes", out["passes"])
            results[mode] = ("5d2", h, rows, f, out)
        print(f"AUDIT PASS {mode} (94,700G + physical + reservations + escrow + origin ledger)")

    # Build comparison, roads (all 30), remote, economy, cities, settlement, npc, products, perf CSVs
    comp_rows: list[dict] = []
    roads_rows: list[dict] = []
    remote_rows: list[dict] = []
    perf_rows: list[dict] = []
    npc_rows: list[dict] = []
    settle_rows: list[dict] = []
    city_rows: list[dict] = []
    prod_rows: list[dict] = []

    # Build edge lookup for NPC transitions (undirected city pair -> route_id)
    from gom_c02c_mr5b2c_relay_profit_check import roads as road_defs
    pair_to_edge = {}
    for rd in road_defs:
        pair_to_edge[(rd["from"], rd["to"])] = rd["route_id"]
        pair_to_edge[(rd["to"], rd["from"])] = rd["route_id"]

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
        npc_edge_entries = defaultdict(Counter) # day -> Counter((edge, role, empty_flag))
        prev_fleet = {a["id"]: a for a in prev["fleet"]}

        for r, macro in zip(rows, macro_daily(h, rows), strict=True):
            d = r["day"]
            for a_id, t_rec in actors(prev, r):
                people_agg[a_id].append(t_rec)
            # Detect NPC undirected road entries per day
            for a in r["fleet"]:
                pa = prev_fleet.get(a["id"])
                if pa is not None and pa.get("city") != a.get("city"):
                    eid = pair_to_edge.get((pa.get("city"), a.get("city")))
                    if eid:
                        role_lbl = a.get("role", a.get("kind", "npc"))
                        load_qty = sum(a.get("cargo", {}).values()) if isinstance(a.get("cargo"), dict) else 0
                        empty_lbl = "empty" if load_qty <= 0 else "loaded"
                        npc_edge_entries[d][(eid, role_lbl, empty_lbl)] += 1
                prev_fleet[a["id"]] = a
            for item in cashday(mode, prev, r, esc):
                cash_agg[item["city"]].append(item)
            fields = demands(r)
            for key, entry in r["morning"]["book"].items():
                c, role_s, p, side = key.split("/")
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
                    free_s, _asg, held_s, stock_s = r["stock"][c].get(p, [0, {}, 0, 0])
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
            coal_14_16_s = sum(x.get("coal_14_to_16_sent", 0) for x in d_part) if kind == "5d2" else "NA"
            coal_14_16_a = sum(x.get("coal_14_to_16_arr", 0) for x in d_part) if kind == "5d2" else "NA"
            mat_keys_end = end_d.get("materialized_keys", "NA")
            ovf_sum = sum(x.get("overflow_ticks", 0) for x in d_part) if kind == "5d2" else "NA"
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
                "coal_14_to_16_sent": coal_14_16_s,
                "coal_14_to_16_arr": coal_14_16_a,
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
                npc_rows.append({"mode": mode, "lo": lo, "hi": hi, "actor": actor_id, "cash_change": round(x["cash_change"], 4), "empty_days": x["empty"], "loaded_days": x["mixed"] + x["bulk"] + x["other"]})
            for (c, p), seq in sorted(prods_agg.items()):
                part = seq[sl]
                g = gap([(i, t_["buy"], t_["arr"]) for i, t_ in enumerate(part, lo)])
                x = total(part)
                sources = [a_c for a_c in C if any(t_["rated"] for t_ in prods_agg[a_c, p]) and (a_c, c) in DIST]
                dist_v = min((DIST[a_c, c][0][0] for a_c in sources), default=None)
                band = "NA" if dist_v is None else "local" if not dist_v else "1-2" if dist_v <= 2 else "3-5" if dist_v <= 5 else "6+"
                prod_rows.append({
                    "mode": mode, "lo": lo, "hi": hi, "city": c, "pid": p, "band": band, "distance": dist_v,
                    "fixed_102": int((c, p) in FIXED_REMOTE_6),
                    "buy": x["buy"], "arr": x["arr"], "zero": x["zero"], "first": g["first"], "arrival": g["arrival"],
                    "pending_end": part[-1]["pending"],
                })

            # All 30 roads (5d2 only has full origin/relay breakdown; I5 keeps NA where absent)
            if kind == "5d2":
                for eid in sorted(rate):
                    rd_sl = raw["road_days"][eid][sl]
                    tot_dep = sum(x["dep_count"] for x in rd_sl)
                    tot_size = sum(x["dep_size"] for x in rd_sl)
                    rel_size = sum(x["relay_dep_size"] for x in rd_sl)
                    all_orig = set().union(*(x["dep_origins"] for x in rd_sl))
                    all_prod = set().union(*(x["dep_products"] for x in rd_sl))
                    npc_cnt = sum(v for d_i in range(lo, hi + 1) for (e_i, _r, _e), v in npc_edge_entries[d_i].items() if e_i == eid)
                    npc_empty = sum(v for d_i in range(lo, hi + 1) for (e_i, _r, em), v in npc_edge_entries[d_i].items() if e_i == eid and em == "empty")
                    roads_rows.append({
                        "mode": mode, "lo": lo, "hi": hi, "edge": eid,
                        "dep_count": tot_dep, "dep_size": tot_size,
                        "distinct_origins": len(all_orig), "distinct_products": len(all_prod),
                        "relay_ratio": round(rel_size / tot_size, 4) if tot_size > 0 else "NA",
                        "npc_entries": npc_cnt, "npc_empty_entries": npc_empty,
                        "waiting_days": sum(x["end_waiting"] for x in rd_sl),
                        "end_waiting": rd_sl[-1]["end_waiting"],
                        "max_wait": max(x["max_wait"] for x in rd_sl),
                        "held_key_days": sum(x["held_keys"] for x in rd_sl),
                        "overflow_ticks": sum(x["overflow"] for x in rd_sl),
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
    save_csv("remote", remote_rows)
    save_csv("perf", perf_rows)
    save_csv("cities", city_rows)
    save_csv("settlement", settle_rows)
    save_csv("npc", npc_rows)
    save_csv("products", prod_rows)
    print("REPORTS WRITTEN:", [x for x in ("comparison", "roads", "remote", "perf", "cities", "settlement", "npc", "products")])


if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2:])
