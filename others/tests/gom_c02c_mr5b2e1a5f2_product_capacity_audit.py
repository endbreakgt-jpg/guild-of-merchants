"""5f-2 independent replay. Adapted from 5f-1 d929865; no shared-capacity attribution for F2."""
from __future__ import annotations

import csv
import hashlib
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

TESTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = TESTS_DIR.parent.parent
if str(TESTS_DIR) not in sys.path:
    sys.path.insert(0, str(TESTS_DIR))

from gom_c02c_mr5b2e1a5d3_infra_payment_check import (
    ABS_TOL,
    EXPECTED_60D_UPDATES,
    EXPECTED_GEO,
    EXPECTED_MASTER,
    EXPECTED_RNG,
    EXPECTED_SEED,
    EXPECTED_TOTAL_CASH,
    audit_trace,
    validate_day_sequence,
)
from gom_c02c_mr5b2e1a5e_infra_goods_check import (
    EXPECTED_18,
    EXTRA10_SET,
    OLD8_SET,
    _check,
    _check_mandatory_daily_types,
    _close,
    _save_csv,
    _stats,
    check_parity_prefix,
    run_two_pass_allocation,
    verify_goods_csv,
    verify_origin_ticks_ledger,
)

EXPECTED_CHANGED_10 = ["RT11", "RT13", "RT14", "RT16", "RT22", "RT23", "RT24", "RT25", "RT27", "RT30"]
EXPECTED_CHANGED_SET = set(EXPECTED_CHANGED_10)
EXPECTED_DIST = {3: 8, 4: 13, 5: 4, 6: 3, 7: 2}
ALLOWED_18 = set(EXPECTED_18)


from gom_c02c_mr5b2e1a5f1_road_level_check import (
    classify_prefilter_capacity_reason, _count_alloc_cap_rejects,
    verify_road_levels_csv, verify_launch_road_header,
)
from gom_c02c_mr5b2e1a5a_infra_audit import graph
from functools import lru_cache
import heapq
import time


@lru_cache(None)
def route(src, dest, closed):
    queue = [(0, 0, [], [src], [])]
    seen = set()
    while queue:
        days, n, edges, cities, lengths = heapq.heappop(queue)
        city = cities[-1]
        if city == dest:
            return dict(days=days, edges=edges, cities=cities, lengths=lengths)
        if city in seen:
            continue
        seen.add(city)
        for edge, other, duration in graph[city]:
            if edge not in closed:
                heapq.heappush(queue, (days+duration, n+1, edges+[edge], cities+[other], lengths+[duration]))


def slot(product, edge, src, pid):
    assert all(x and "|" not in x for x in (edge, src, pid))
    return "|".join((edge, src, pid) if product else (edge, src))


def replay_road_level_goods(
    h: dict,
    rows: list[dict],
    mode_rates: dict[str, int],
    label: str,
    factor: int = 4,
    unit_ticks: int = 16,
) -> dict:
    """Replay both slot formats independently of observed balances."""
    from gom_c02c_mr5b2e1a5a_infra_audit import eq, sizes
    from gom_c02c_mr5b2e1a5d_infra_queue_dispatch import exclude, resets
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import _first_seq_diff

    prev = h["initial"]
    unused_bal: Counter = Counter()
    key_bal: dict[str, int] = {}
    prev_closing: dict[str, int] = {}
    pending: dict[str, dict] = {}
    ages: dict[str, int] = {}
    rounded_days = 0
    blocked_days_observed = 0
    total_ship_ticks = 0
    total_resumed_ticks = 0
    added_by_edge = {k: factor * v for k, v in mode_rates.items()}
    cap_by_edge = {k: max(160, 7 * added_by_edge[k]) for k in mode_rates}

    product = label.startswith("F2")
    _check(h["initial"]["launch"]["queue"].get("capacity_mode") == ("product" if product else None), "header mode")
    detail = defaultdict(Counter)
    held_days = {}
    ties = []
    eo_daily_metrics: dict[tuple[str, str, int], Counter] = defaultdict(Counter)
    for r in rows:
        day = r["day"]
        s = r["shipment"]
        t = r["received"]
        _check(s["day"] == day - 1 == prev["day"] and t["day"] == day, f"{label} day {day}: shipment/received day mismatch")
        _check(s.get("ticks") == {}, f"{label} day {day}: origin_mode shipment.ticks must be empty")
        blocked = set(r["blocked_edges"])
        if blocked:
            blocked_days_observed += 1
        oticks = r["origin_ticks"]
        assert s["origin_ticks"] == oticks and s["materialized_keys"] == len(oticks), day
        assert r.get("capacity_mode") == s.get("capacity_mode") == ("product" if product else None), day
        assert s["blocked_edges"] == r["blocked_edges"], day
        for key, rec in oticks.items():
            assert len(key.split("|")) == 2 + int(product) and all(type(v) is int for v in rec.values()), (day,key,rec)

        old_unused = unused_bal.copy()
        old_key_bal = key_bal.copy()
        for k in mode_rates:
            if k not in blocked:
                unused_bal[k] = min(cap_by_edge[k], unused_bal[k] + added_by_edge[k])
        for okey in list(key_bal.keys()):
            k, _src = okey.split("|", 1)
            if k not in blocked:
                key_bal[okey] = min(cap_by_edge[k], key_bal[okey] + added_by_edge[k])

        def get_bal(edge_id: str, src_city: str, pid: str) -> int:
            okey = slot(product, edge_id, src_city, pid)
            return key_bal[okey] if okey in key_bal else unused_bal[edge_id]

        def spend_bal(edge_id: str, src_city: str, pid: str, cost: int) -> None:
            okey = slot(product, edge_id, src_city, pid)
            cur = get_bal(edge_id, src_city, pid)
            _check(cur >= cost, f"{label} day {day} {okey}: insufficient ticks cur={cur} < cost={cost}")
            key_bal[okey] = cur - cost

        delayed: dict[str, int] = {}
        resumed: list[int] = []
        held: set[str] = set()
        used_by_key: Counter = Counter()
        resumed_ticks_day: Counter = Counter()
        extra10_resume_ticks: Counter = Counter()
        waiting = [j for j in pending.values() if j["state"] == "waiting"]
        for j in sorted(waiting, key=lambda x: (x["wait_since"], x["contract"], x["job_id"])):
            p, i = j["path"], j["index"]
            k = p["edges"][i]
            src_city = j["src"]
            okey = slot(product, k, src_city, j["pid"])
            cost = unit_ticks * j["size"]
            if k in blocked or okey in held or get_bal(k, src_city, j["pid"]) < cost:
                if day - 1 - j["wait_since"] >= 7 and k not in blocked:
                    held.add(okey)
                j["eta"] += 1
                delayed[str(j["job_id"])] = j["eta"]
            else:
                spend_bal(k, src_city, j["pid"], cost)
                used_by_key[okey] += cost
                resumed_ticks_day[okey] += cost
                total_resumed_ticks += cost
                eo_daily_metrics[(k, src_city, day)]["resumed_cnt"] += 1
                eo_daily_metrics[(k, src_city, day)]["resumed_ticks"] += cost
                if j["pid"] in EXTRA10_SET:
                    extra10_resume_ticks[okey] += cost
                resumed.append(j["job_id"])
                j.update(state="transit", entered=day - 1, edge_eta=day - 1 + p["lengths"][i])

        _check(delayed == s["delayed"] and resumed == s["resumed"], f"{label} day {day}: delayed/resumed mismatch")

        held_days[day] = held
        if product:
            assert s["resume_used"] == r["resume_used"] == dict(resumed_ticks_day), (day, resumed_ticks_day)
        book = prev["book"]
        reset = resets(prev)
        left: dict[str, int] = {}
        sellers: dict[str, list[str]] = defaultdict(list)
        buyers: list[str] = []
        cash: dict[tuple[str, str], float] = {}
        skipped: Counter = Counter()
        for key, (_, qty, _price, _issued) in book.items():
            city, purpose, pid, side = key.split("/")
            if pid not in ALLOWED_18:
                continue
            left[key] = qty
            if side == "buy":
                buyers.append(key)
                acct = ("public" if purpose == "public" else "private", city)
                cash[acct] = prev["funds"][acct[0]][city]
            elif purpose == "free":
                free, _, prot, _ = prev["stock"][city][pid]
                lim = math.floor(max(0.0, free - prot))
                sellers[pid].append(key)
                if not lim:
                    skipped["protection"] += 1
                left[key] = min(qty, lim)
        next_ages = {k: 0 if k in reset else ages.get(k, -1) + 1 for k in buyers}
        options: list[tuple] = []
        cap_snapshot: dict[str, int] = {}
        for buy in buyers:
            dest, purpose, pid, _ = buy.split("/")
            bid_id, need, bid, _ = book[buy]
            acct = ("public" if purpose == "public" else "private", dest)
            if not any(left[k] for k in sellers[pid]):
                skipped["supply"] += 1
            for sell in sellers[pid]:
                src = sell[:6]
                sid, _offered, ask, _ = book[sell]
                if not left[sell] or src == dest:
                    continue
                path = route(src, dest, frozenset(blocked))
                if not path:
                    skipped["route"] += 1
                    continue
                edge = path["edges"][0]
                cap_key = slot(product, edge, src, pid)
                post_bal = get_bal(edge, src, pid)
                cap_snapshot[cap_key] = post_bal
                size = sizes[pid]
                fee = 0.05 * size * math.sqrt(path["days"])
                cost = ask + fee
                is_held = (edge in blocked) or (cap_key in held)
                reasons = exclude(cost, bid, cash[acct], post_bal, unit_ticks * size, is_held)
                counts = detail[edge,src,pid,day]
                counts["pairs"] += 1
                if reasons:
                    counts[classify_prefilter_capacity_reason(reasons) or reasons[0]] += 1
                    counts["first_"+reasons[0]] += 1
                    rsn = "capacity" if reasons[0] == "hold" else reasons[0]
                    skipped[rsn] += 1
                    p_cls = classify_prefilter_capacity_reason(reasons)
                    if p_cls is not None:
                        eo_daily_metrics[(edge, src, day)][p_cls] += 1
                        if pid in OLD8_SET:
                            eo_daily_metrics[(edge, src, day)][f"{p_cls}_old8"] += 1
                    if rsn == "capacity":
                        eo_daily_metrics[(edge, src, day)]["pref_cap"] += 1
                        if pid in OLD8_SET:
                            eo_daily_metrics[(edge, src, day)]["pref_cap_old8"] += 1
                        else:
                            eo_daily_metrics[(edge, src, day)]["pref_cap_e10"] += 1
                    continue
                eo_daily_metrics[(edge, src, day)]["candidates"] += 1
                if pid in OLD8_SET:
                    eo_daily_metrics[(edge, src, day)]["candidates_old8"] += 1
                else:
                    eo_daily_metrics[(edge, src, day)]["candidates_e10"] += 1
                counts["candidates"] += 1
                score = (bid - ask - fee) / max(ask, 1e-9) + 0.01 * min(20, next_ages[buy])
                options.append(((-score, -need, path["days"], bid_id, sid), buy, sell, acct, cap_key, edge, src, size, cost, pid))

        _check(skipped == Counter(s["skipped"]), f"{label} day {day}: skipped mismatch exp={dict(skipped)} obs={s['skipped']}")
        _check(len(options) == s["candidates"], f"{label} day {day}: candidates mismatch exp={len(options)} obs={s['candidates']}")
        day_pref_cap_sum = sum(
            m["pref_cap"] for (_e, _s, d_k), m in eo_daily_metrics.items() if d_k == day
        )
        day_pref_parts_sum = sum(
            m["pref_cap_only"] + m["pref_hold_only"] + m["pref_cap_hold_combo"]
            for (_e, _s, d_k), m in eo_daily_metrics.items() if d_k == day
        )
        _check(day_pref_cap_sum == skipped["capacity"] == day_pref_parts_sum,
               f"{label} day {day}: pref_cap partition mismatch sum={day_pref_cap_sum} parts={day_pref_parts_sum} skipped={skipped['capacity']}")

        ordered = sorted(options)
        observed = [(j["buy"], j["sell"]) for j in s["jobs"]]
        matched = False
        first_raw_diff = None
        matched_rem: dict[str, int] = {}
        matched_ordered: list[tuple] = ordered
        for attempt in range(3):
            cur_ordered = ordered
            if attempt == 1:
                groups: list[list[tuple]] = []
                for cand in ordered:
                    if not groups or abs(groups[-1][0][0][0] - cand[0][0]) > 1e-12:
                        groups.append([])
                    groups[-1].append(cand)
                def _pos(item: tuple):
                    if attempt == 1:
                        return item[0][1:]
                    # Godot JSON truncates bid/ask to 15 significant digits.
                    # Last resort tests feasibility within the ambiguous group only.
                    pair = item[1:3]
                    return observed.index(pair) if pair in observed else len(observed)
                cur_ordered = [v for g in groups for v in sorted(g, key=_pos)]
            expected, _picks, rem_after, tr = run_two_pass_allocation(
                cur_ordered, left, cash, cap_snapshot, unit_ticks, extra10_resume_ticks
            )
            if expected == observed:
                matched = True
                matched_rem = rem_after
                matched_ordered = cur_ordered
                if attempt:
                    rounded_days += 1
                    ties.append((day, attempt, first_raw_diff))
                break
            if attempt == 0:
                first_raw_diff = _first_seq_diff(expected, observed)
        _check(matched, f"{label} day {day}: 2-pass allocation replay mismatch first_diff={first_raw_diff}")

        all_alloc_cap, old8_alloc_cap_check = _count_alloc_cap_rejects(
            matched_ordered, left, cash, cap_snapshot, unit_ticks
        )

        scores = {(b, k): -v[0] for v, b, k, *_ in options}
        for j in s["jobs"]:
            eq(scores[(j["buy"], j["sell"])], j["score"])

        for key, entries in all_alloc_cap.items():
            edge, src = key.split("|")[:2]
            eo_daily_metrics[edge,src,day]["alloc_cap"] += len(entries)
            eo_daily_metrics[edge,src,day]["alloc_cap_old8"] += len(old8_alloc_cap_check[key])
            for rank, pid, dest in entries:
                detail[edge,src,pid,day]["alloc_cap"] += 1

        contracts = {}
        dispatch_spend_check: Counter = Counter()
        for j in s["jobs"]:
            e0 = j["path"]["edges"][0]
            okey = slot(product, e0, j["src"], j["pid"])
            path = route(j["src"],j["dest"],frozenset(blocked))
            assert all(j["path"][f] == v for f,v in path.items()), (day,okey,j["job_id"])
            assert j["size"] == sizes[j["pid"]] and j["quantity"] == 1, (day,okey)
            assert j["sell"] == f"{j['src']}/free/{j['pid']}/sell" and j["buy"] == f"{j['dest']}/{j['purpose']}/{j['pid']}/buy"
            assert j["state"]=="transit" and j["elapsed"]==j["index"]==0
            assert j["departure_day"]==j["entered"]==day-1 and j["edge_eta"]==day-1+path["lengths"][0]
            assert j["eta"]==day-1+path["days"] and j["contract"]==contracts.setdefault((j["buy"],j["sell"]),j["job_id"])
            for side,price in (("buy","bid"),("sell","ask")):
                assert j[side+"_id"] == book[j[side]][0], (day,okey,side)
                eq(j[price], book[j[side]][2])
            eq(j["fee"],0.05*j["size"]*math.sqrt(path["days"]))
            _check(e0 not in blocked and okey not in held, f"{label} day {day} {okey}: shipped on blocked/held key")
            cost = unit_ticks * j["size"]
            spend_bal(e0, j["src"], j["pid"], cost)
            dispatch_spend_check[okey] += cost
            used_by_key[okey] += cost
            total_ship_ticks += cost
            pending[str(j["job_id"])] = j.copy()

        alloc_spend = Counter({ck: cap_snapshot[ck] - matched_rem[ck] for ck in cap_snapshot if cap_snapshot[ck] != matched_rem[ck]})
        _check(dispatch_spend_check == alloc_spend, f"{label} day {day}: dispatch spend != 2-pass alloc spend")

        prev_closing = verify_origin_ticks_ledger(
            oticks, blocked, used_by_key, old_key_bal, old_unused,
            key_bal, prev_closing, added_by_edge, cap_by_edge, day, label,
        )
        arrived = set()
        edges = {}
        delivered = {str(j["job_id"]):j for j in t["jobs"]}
        for key, j in list(pending.items()):
            if j["state"] == "waiting" or j["edge_eta"] > day:
                continue
            _check(j["edge_eta"] == day, f"{label} day {day} job {key}: bad edge_eta")
            p, i = j["path"], j["index"]
            cost = j["fee"] * p["lengths"][i] / p["days"]
            edges[key] = (p["edges"][i],p["cities"][i],p["cities"][i+1],cost/2)
            j["elapsed"] += p["lengths"][i]
            j["index"] += 1
            j["freight"] -= cost
            if i + 1 == len(p["edges"]):
                _check(j["eta"] == day, f"{label} day {day} job {key}: bad final eta")
                arrived.add(key)
                for field in ("pid","quantity","src","dest","purpose","buy","sell","job_id","eta","path"):
                    assert delivered[key][field] == j[field], (day,key,field)
                pending.pop(key)
            else:
                j.update(state="waiting", wait_since=day)
        _check(pending.keys() == r["bg"].keys(), f"{label} day {day}: replayed pending != bg keys")
        assert sorted(arrived) == sorted(str(j["job_id"]) for j in t["jobs"]), day
        assert len(edges) == len(t["edges"]), day
        for jid, edge, a, b, first, second in t["edges"]:
            eid, src, dest, half = edges.pop(str(jid))
            assert (edge,a,b) == (eid,src,dest), (day,jid)
            eq(first,half)
            eq(second,half)
        assert not edges
        assert len(set(resumed)) == len(resumed)
        for key, j in pending.items():
            for field in ("pid","src","dest","purpose","job_id","state","index","elapsed","eta","quantity","size","path"):
                assert j[field] == r["bg"][key][field], (day,key,field)
            eq(j["freight"],r["bg"][key]["freight"])
        ages = next_ages
        prev = r

    return {
        "rounded_tie_days": rounded_days,
        "blocked_days_observed": blocked_days_observed,
        "blockade_real_data_status": "OK" if blocked_days_observed > 0 else "未実施(実データ中封鎖0日; 故障回帰試験で検証済)",
        "ship_ticks": total_ship_ticks,
        "resumed_ticks": total_resumed_ticks,
        "materialized_keys": len(key_bal),
        "eo_daily_metrics":eo_daily_metrics, "detail":detail, "ties":ties, "held":held_days,
    }


def audit_full_road_file(
    jsonl_path: Path,
    log_path: Path,
    road_level_mode: str,
    label: str,
    expected_updates: int = EXPECTED_60D_UPDATES,
) -> dict:
    """Full-period auditor for F1 and F2 over goods18 + i7 + dispatch."""
    _check(__debug__, "Assertions required")
    _check(road_level_mode == "road10", f"bad road_level_mode: {road_level_mode}")
    prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
    routes_csv = REPO_ROOT / "data/routes.csv"
    cities_csv = REPO_ROOT / "data/economy_v1/cities.csv"
    csv18_sha = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr/infra_goods_18.csv", EXPECTED_18, prods_csv)
    if road_level_mode == "road10":
        expected_levels, mode_rates, road_sha = verify_road_levels_csv(
            REPO_ROOT / "data/economy_v1/mr/infra_road_levels.csv", routes_csv, cities_csv, check_initial_formula=True,
        )

    log_text = log_path.read_text(encoding="utf-8")
    _check("ERROR" not in log_text, f"ERROR in log: {log_path}")
    _check("4.3.stable.official.77dcf97d8" in log_text, f"Wrong Godot version in log: {log_path}")
    _check(f"autonomy PASS {119 + expected_updates}" in log_text, f"Missing autonomy PASS {119 + expected_updates} in {log_path}")

    with jsonl_path.open("rb") as f:
        sha = hashlib.file_digest(f, "sha256").hexdigest()
    with jsonl_path.open(encoding="utf-8") as f:
        h, *rows, ft = map(json.loads, f)

    validate_day_sequence(rows, 119, expected_updates, ft, EXPECTED_RNG)
    _check(h["master"]["fingerprint"] == EXPECTED_MASTER, "master fingerprint mismatch")
    _check(h["geo"] == EXPECTED_GEO, "geo fingerprint mismatch")
    _check(h["seed"] == EXPECTED_SEED, f"seed mismatch: {h['seed']}")
    _check(h["scale"] == "infra8", f"scale mismatch: {h['scale']}")
    _check(h["initial"]["day"] == 119 and not h["initial"]["bg"], "bad initial state")
    q = h["initial"].get("launch", {}).get("queue", {})
    for k, v in [
        ("mode", "i7"), ("factor", 4), ("preserve", True), ("threshold", 7),
        ("capacity_unit", "16ticks"), ("origin_mode", True), ("payment_mode", "dispatch"),
        ("goods_mode", "goods18"), ("goods_ids", EXPECTED_18),
        ("goods_csv", "res://data/economy_v1/mr/infra_goods_18.csv"),
        ("goods_csv_sha256", csv18_sha),
    ]:
        _check(q.get(k) == v, f"queue setting mismatch {k}: {q.get(k)} != {v}")
    verify_launch_road_header(q, road_level_mode, expected_levels, road_sha)

    for line_no, r in enumerate(rows, start=2):
        _check_mandatory_daily_types(r, line_no)
        for j in r["shipment"]["jobs"]:
            _check(j["pid"] in ALLOWED_18, f"day {r['day']} job {j['job_id']}: out-of-scope pid={j['pid']}")

    replay_info = replay_road_level_goods(h, rows, mode_rates, label, factor=4, unit_ticks=16)

    init_row = dict(h["initial"])
    init_row["initial"] = True
    init_row["payment_mode"] = "dispatch"
    res = audit_trace([init_row] + rows, "dispatch", check_full_stock=True)
    for de in res["daily_escrow"]:
        _close(de["total_cash"], EXPECTED_TOTAL_CASH, f"{label} day {de['day']} cash != 94700", tol=1e-7)
        _close(de["goods_escrow"], 0.0, f"{label} day {de['day']} B goods_escrow != 0", tol=ABS_TOL)

    meta_path = jsonl_path.parent / "meta.json"
    meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.is_file() else {}

    summary = {
        "tie_details": replay_info["ties"],
        "label": label,
        "road_level_mode": road_level_mode,
        "target_code_sha": meta.get("target_code_sha", "unknown"),
        "goods_csv_sha256": csv18_sha,
        "road_levels_csv_sha256": road_sha,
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
        "wall_ms": meta.get("wall_ms", "NA"),
        "peak_rss_kb": meta.get("peak_rss_kb", None),
        "accounts_checked": 58,
        "physical_stock_checked": True,
        "receipts_exact": True,
        "origin_ticks_strict": True,
        "full_5d2_replay_pass": True,
        "rounded_tie_days": replay_info["rounded_tie_days"],
        "ship_ticks_verified": replay_info["ship_ticks"],
        "resumed_ticks_verified": replay_info["resumed_ticks"],
        "materialized_keys_verified": replay_info["materialized_keys"],
        "blocked_days_observed": replay_info["blocked_days_observed"],
        "blockade_real_data_status": replay_info["blockade_real_data_status"],
    }
    print(f"5f2 FULL AUDIT PASS {label} mode={road_level_mode} shipped={summary['shipped']} delivered={summary['delivered']} open={summary['open_end']} ship_t={summary['ship_ticks_verified']} res_t={summary['resumed_ticks_verified']} mat_k={summary['materialized_keys_verified']} rounded={summary['rounded_tie_days']} sha={sha[:16]}")
    return {"summary": summary, "header": h, "rows": rows, "footer": ft, "res": res, "replay": replay_info}



def audit(folder, name):
    start = time.perf_counter()
    base = folder/name
    meta = json.loads((base/"meta.json").read_text())
    assert meta["run_id"] == name and meta["exit_code"] == meta["error_count"] == 0
    n = 8 if name.endswith("_quiet") else 60
    assert meta["updates"] == n and meta["pass_day"] == 119+n and meta["seed"] == 40401
    assert meta["godot_binary_sha256"] == "6e100966e49c69a2d4c163673f606eec1bafe54b4c6170eec5a6a2ee50756ddd"
    if name == "F1":
        assert meta["target_code_sha"] == "08a7264cd7a4fb3d27e9bf8fe197c430b9f52778"
    for field in ["raw_jsonl","run_log"]:
        artifact = meta[field]
        with (base/artifact["path"]).open("rb") as f:
            assert artifact["sha256"] == hashlib.file_digest(f,"sha256").hexdigest()
    aud = audit_full_road_file(base/(name+".jsonl"), base/(name+".log"), "road10", name, n)
    print("audit_seconds",name,round(time.perf_counter()-start,3),flush=True)
    return aud


def parity(folder, light):
    from gom_c02c_mr5b2e1a5d3_infra_payment_check import LIGHT_DROP
    def clean(row):
        if isinstance(row,dict):
            return {k:clean(v) for k,v in row.items() if k not in
                    {"session","us","usec","usec_search","usec_quote","match_usec"}}
        if isinstance(row,list):
            return [clean(v) for v in row]
        return row
    def raw(name):
        return folder/name/(name+".jsonl")
    name = "F2_light" if light else "F2_quiet"
    with raw("F2").open() as a, raw(name).open() as b:
        left,right = json.loads(next(a)),json.loads(next(b))
        assert ({"initial":left["initial"]} if light else left) == right
        for day in range(120,128):
            x,y = clean(json.loads(next(a))),clean(json.loads(next(b)))
            for r in (x,y):
                r.get("detail",{}).pop("elapsed",None)
                if light:
                    for k in LIGHT_DROP:
                        r.pop(k,None)
            assert x == y, (day,[k for k in x.keys()|y.keys() if x.get(k)!=y.get(k)])
        assert json.loads(next(b)) == dict(complete=True,day=127,rng=EXPECTED_RNG) and not b.read()
    if light:
        check_parity_prefix(raw("F2"),raw("F2_quiet"),raw(name),8)
    print("prefix OK",name)


def fault_checks(aud):
    # Reject a foreign debit and a missing candidate on a day with two competing products.
    from copy import deepcopy
    rates = {k:2*v for k,v in aud["header"]["initial"]["launch"]["queue"]["road_levels"].items()}
    for i,r in enumerate(aud["rows"]):
        by_pair = defaultdict(list)
        for k,v in r["origin_ticks"].items():
            if v["used"]:
                by_pair[k.rsplit("|",1)[0]].append(k)
        pair = next((v for v in by_pair.values() if len(v)>1),None)
        if pair and r["shipment"]["candidates"] and r["shipment"]["jobs"]:
            break
    else:
        raise AssertionError("missing concurrent-product fixture")
    for fault in ("cross_debit","cross_hold","competition","fraction"):
        changed = deepcopy(r)
        s = changed["shipment"]
        if fault=="cross_debit":
            for t in (s["origin_ticks"],changed["origin_ticks"]):
                t[pair[0]]["used"] -= 16
                t[pair[1]]["used"] += 16
        elif fault=="fraction":
            for t in (s["origin_ticks"],changed["origin_ticks"]):
                t[pair[0]]["prev"] += 0.1
        elif fault=="cross_hold":
            s["skipped"]["capacity"] += 1
            s["candidates"] -= 1
        else:
            s["jobs"].pop()
        try:
            replay_road_level_goods(aud["header"],aud["rows"][:i]+[changed],rates,"F2")
        except AssertionError as err:
            print("mutation rejected",fault,r["day"],pair[:2],str(err)[:160])
        else:
            raise AssertionError(fault)


def main(folder, stage):
    import gom_c02c_mr5b2e1a5f2_product_capacity_report as report
    if stage=="F2_light":
        meta = json.loads((folder/stage/"meta.json").read_text())
        assert meta["exit_code"] == meta["error_count"] == 0 and meta["pass_day"] == 127
        for k in ("run_log","raw_jsonl"):
            ref = meta[k]
            with (folder/stage/ref["path"]).open("rb") as f:
                assert hashlib.file_digest(f,"sha256").hexdigest()==ref["sha256"]
        parity(folder,True)
    elif stage=="compare":
        runs = {name:audit(folder,name) for name in ("F1","F2")}
        assert runs["F1"]["header"]["initial"]["digest"] == runs["F2"]["header"]["initial"]["digest"]
        start = time.perf_counter()
        tables = report.summarize(runs)
        report.flows(runs,tables)
        prefix = Path(__file__).with_name("gom_c02c_mr5b2e1a5f2_product_capacity_")
        for name,rows in tables.items():
            _save_csv(Path(f"{prefix}{name}.csv"),rows)
        print("aggregation_seconds",round(time.perf_counter()-start,3))
    else:
        aud = audit(folder,stage)
        if stage=="F1":
            start = time.perf_counter()
            report.reproduce(aud)
            print("reference_seconds",round(time.perf_counter()-start,3))
        if stage=="F2":
            fault_checks(aud)
        if stage=="F2_quiet":
            parity(folder,False)
        print(json.dumps(aud["summary"],ensure_ascii=False))


if __name__=="__main__":
    main(Path(sys.argv[1]),sys.argv[2])
