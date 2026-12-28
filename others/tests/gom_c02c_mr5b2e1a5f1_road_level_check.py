"""5f-1 independent auditor: independent road-level rate + 5d-2-equivalent replay + strict origin_ticks + 5d-3/5e checks + T1c mutation tests.

Run from repository root with python3 -B (python -O is rejected):
  python3 -B others/tests/gom_c02c_mr5b2e1a5f1_road_level_check.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5f1_road_level_check.py <trace.jsonl> <city_rank|road10>
  python3 -B others/tests/gom_c02c_mr5b2e1a5f1_road_level_check.py --audit-full <run.jsonl> <run.log> <city_rank|road10> <label> [expected_updates]
"""

from __future__ import annotations

import csv
import hashlib
import json
import math
import subprocess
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
    _must_fail,
    _save_csv,
    _stats,
    _strict_nonneg_int,
    check_parity_prefix,
    classify_prefilter_preemption,
    run_two_pass_allocation,
    verify_goods_csv,
    verify_origin_ticks_ledger,
)

EXPECTED_CHANGED_10 = ["RT11", "RT13", "RT14", "RT16", "RT22", "RT23", "RT24", "RT25", "RT27", "RT30"]
EXPECTED_CHANGED_SET = set(EXPECTED_CHANGED_10)
EXPECTED_DIST = {3: 8, 4: 13, 5: 4, 6: 3, 7: 2}
ALLOWED_18 = set(EXPECTED_18)


def load_city_rank_rates(routes_csv: Path, cities_csv: Path) -> dict[str, int]:
    """Computes legacy F0 edge rates (city_a.rank_candidate + city_b.rank_candidate). Never used for F1."""
    with cities_csv.open(encoding="utf-8-sig") as f:
        ranks = {r["city_id"]: int(r["rank_candidate"]) for r in csv.DictReader(f)}
    with routes_csv.open(encoding="utf-8-sig") as f:
        routes = list(csv.DictReader(f))
    rates = {r["route_id"]: ranks[r["from"]] + ranks[r["to"]] for r in routes}
    _check(len(rates) == 30 and sum(rates.values()) == 246, f"bad legacy rates: {len(rates)} {sum(rates.values())}")
    return rates


def verify_road_levels_csv(
    road_csv: Path,
    routes_csv: Path,
    cities_csv: Path,
    check_initial_formula: bool = True,
) -> tuple[dict[str, int], dict[str, int], str]:
    """Independently verifies infra_road_levels.csv and returns (levels, rates_2x_level, sha256)."""
    raw = road_csv.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    lines = raw.decode("utf-8").splitlines()
    _check(lines and lines[0] == "route_id,level", f"bad header in {road_csv}: {lines[:1]}")

    with routes_csv.open(encoding="utf-8-sig") as f:
        routes = list(csv.DictReader(f))
    route_map = {r["route_id"]: r for r in routes}
    _check(len(route_map) == 30, f"expected 30 routes, got {len(route_map)}")

    levels: dict[str, int] = {}
    for idx, line in enumerate(lines[1:], start=2):
        parts = line.split(",")
        _check(len(parts) == 2, f"line {idx}: expected 2 columns, got {parts}")
        rid, lv_s = parts
        _check(rid in route_map and rid not in levels, f"line {idx}: invalid/dup route_id={rid!r}")
        _check(lv_s in {"1", "2", "3", "4", "5", "6", "7", "8", "9", "10"}, f"line {idx}: bad level={lv_s!r}")
        levels[rid] = int(lv_s)
    _check(set(levels.keys()) == set(route_map.keys()), "route_id set mismatch in infra_road_levels.csv")

    if check_initial_formula:
        with cities_csv.open(encoding="utf-8-sig") as f:
            ranks = {r["city_id"]: int(r["rank_candidate"]) for r in csv.DictReader(f)}
        changed: list[str] = []
        dist: Counter = Counter()
        old_sum = 0
        new_sum = 0
        for r in routes:
            rid = r["route_id"]
            ra, rb = ranks[r["from"]], ranks[r["to"]]
            exp_lv = (ra + rb + 1) // 2
            _check(levels[rid] == exp_lv, f"{rid}: level={levels[rid]} != expected ceil_avg={exp_lv}")
            old_add = 4 * (ra + rb)
            new_add = 8 * levels[rid]
            old_sum += old_add
            new_sum += new_add
            dist[levels[rid]] += 1
            if new_add != old_add:
                _check(new_add - old_add == 4 and max(160, 7 * new_add) - max(160, 7 * old_add) == 28, rid)
                changed.append(rid)
        _check(changed == EXPECTED_CHANGED_10, f"changed routes mismatch: {changed}")
        _check(dict(dist) == EXPECTED_DIST, f"level distribution mismatch: {dict(dist)}")
        _check(old_sum == 984 and new_sum == 1024, f"sums mismatch: {old_sum} -> {new_sum}")

    rates = {rid: 2 * lv for rid, lv in levels.items()}
    return levels, rates, sha


def verify_launch_road_header(
    launch_or_row: dict,
    road_level_mode: str,
    expected_levels: dict[str, int] | None = None,
    expected_road_sha: str | None = None,
) -> None:
    """Validates launch/queue road level metadata cleanly without letting F0 pass as F1 or vice versa."""
    _check(road_level_mode in ("city_rank", "road10"), f"bad road_level_mode: {road_level_mode}")
    if road_level_mode == "road10":
        _check(launch_or_row.get("road_level_mode") == "road10", f"missing road_level_mode=road10: {launch_or_row.get('road_level_mode')}")
        _check(launch_or_row.get("road_levels_csv") == "res://data/economy_v1/mr/infra_road_levels.csv",
               f"bad road_levels_csv: {launch_or_row.get('road_levels_csv')}")
        if expected_road_sha is not None:
            _check(launch_or_row.get("road_levels_csv_sha256") == expected_road_sha, "road_levels_csv_sha256 mismatch")
        if expected_levels is not None:
            rl = launch_or_row.get("road_levels")
            _check(isinstance(rl, dict) and set(rl.keys()) == set(expected_levels.keys()), "road_levels keys mismatch")
            for rid, exp_lv in expected_levels.items():
                got_lv = _strict_nonneg_int(rl[rid], f"launch.road_levels.{rid}")
                _check(got_lv == exp_lv, f"launch.road_levels.{rid}={got_lv} != {exp_lv}")
    else:
        _check(launch_or_row.get("road_level_mode", "city_rank") == "city_rank",
               f"unexpected road_level_mode in city_rank run: {launch_or_row.get('road_level_mode')}")
        _check(not launch_or_row.get("road_levels"), "unexpected road_levels in city_rank run")


def audit_road_trace(
    rows: list[dict],
    road_level_mode: str,
    expected_goods_sha: str,
    mode_rates: dict[str, int],
    expected_levels: dict[str, int] | None = None,
    expected_road_sha: str | None = None,
    check_ticks: bool = True,
) -> dict:
    """Audits a 12-day fault/trace JSONL under goods18 + dispatch + (city_rank or road10)."""
    _check(__debug__, "Assertions required")
    _check(road_level_mode in ("city_rank", "road10"), f"bad road_level_mode: {road_level_mode}")

    init = rows[0]
    _check(init.get("goods_mode") == "goods18", f"init goods_mode mismatch: {init.get('goods_mode')}")
    _check(init.get("goods_ids") == EXPECTED_18, "init goods_ids mismatch")
    _check(init.get("goods_csv_sha256") == expected_goods_sha, "init goods_csv_sha256 mismatch")
    verify_launch_road_header(init, road_level_mode, expected_levels, expected_road_sha)

    added_by_edge = {k: 4 * v for k, v in mode_rates.items()}
    cap_by_edge = {k: max(160, 7 * added_by_edge[k]) for k in mode_rates}
    prev_ot: dict[str, int] = {}

    for line_no, r in enumerate(rows[1:], start=2):
        day = r.get("day")
        for j in (r.get("shipment") or {}).get("jobs", []):
            _check(j["pid"] in ALLOWED_18, f"line {line_no} day {day}: out-of-scope shipment pid={j['pid']}")
        for j in (r.get("bg") or {}).values():
            _check(j["pid"] in ALLOWED_18, f"line {line_no} day {day}: out-of-scope bg pid={j['pid']}")
        for j in (r.get("received") or {}).get("jobs", []):
            _check(j["pid"] in ALLOWED_18, f"line {line_no} day {day}: out-of-scope received pid={j['pid']}")
        if check_ticks:
            _check("origin_ticks" in r and isinstance(r["origin_ticks"], dict), f"line {line_no} day {day}: missing/non-dict origin_ticks")
            _check("blocked_edges" in r and isinstance(r["blocked_edges"], list), f"line {line_no} day {day}: missing/non-list blocked_edges")
            ot = r["origin_ticks"]
            blocked = set(r["blocked_edges"])
            missing_prev = sorted(set(prev_ot.keys()) - set(ot.keys()))
            _check(not missing_prev, f"line {line_no} day {day}: dropped materialized keys {missing_prev}")
            shipped_ticks: Counter = Counter()
            for j in (r.get("shipment") or {}).get("jobs", []):
                edge = j["path"]["edges"][0]
                okey = f"{edge}|{j['src']}"
                _check(edge not in blocked and okey in ot, f"line {line_no} day {day}: missing/blocked shipped key {okey}")
                shipped_ticks[okey] += 16 * int(j.get("size", 0))
            for okey, rec in ot.items():
                _check(isinstance(rec, dict) and set(rec.keys()) == {"prev", "added", "overflow", "used", "closing"},
                       f"line {line_no} day {day} {okey}: malformed origin_ticks entry {rec}")
                pv = _strict_nonneg_int(rec["prev"], f"line {line_no} day {day} {okey}.prev")
                ad = _strict_nonneg_int(rec["added"], f"line {line_no} day {day} {okey}.added")
                ov = _strict_nonneg_int(rec["overflow"], f"line {line_no} day {day} {okey}.overflow")
                us = _strict_nonneg_int(rec["used"], f"line {line_no} day {day} {okey}.used")
                cl = _strict_nonneg_int(rec["closing"], f"line {line_no} day {day} {okey}.closing")
                edge = okey.split("|", 1)[0]
                _check(edge in added_by_edge, f"line {line_no} day {day} {okey}: unknown edge")
                exp_ad = 0 if edge in blocked else added_by_edge[edge]
                exp_ov = 0 if edge in blocked else max(0, pv + exp_ad - cap_by_edge[edge])
                _check(ad == exp_ad, f"line {line_no} day {day} {okey}: added={ad} != expected={exp_ad} (mode={road_level_mode})")
                _check(ov == exp_ov, f"line {line_no} day {day} {okey}: overflow={ov} != expected={exp_ov}")
                _check(cl >= 0 and pv + ad - ov - us == cl, f"line {line_no} day {day} {okey}: bad ticks {rec}")
                if okey in prev_ot:
                    _check(pv == prev_ot[okey], f"line {line_no} day {day} {okey}: prev != prior closing")
                if edge in blocked:
                    _check(ad == 0 and ov == 0 and us == 0 and cl == pv, f"line {line_no} day {day} {okey}: blockade mutated")
                if okey in shipped_ticks:
                    _check(us >= shipped_ticks[okey], f"line {line_no} day {day} {okey}: used < shipped_ticks")
                prev_ot[okey] = cl

    res = audit_trace(rows, "dispatch")
    out = {k: v for k, v in res.items() if k not in ("daily_escrow", "jobs", "paid_goods")}
    out["road_level_mode"] = road_level_mode
    return out


def classify_prefilter_capacity_reason(reasons: list[str]) -> str | None:
    """Separates prefilter rejections involving capacity/hold without altering game skip.capacity."""
    if not reasons:
        return None
    if reasons == ["capacity"]:
        return "pref_cap_only"
    if reasons == ["hold"]:
        return "pref_hold_only"
    if reasons == ["capacity", "hold"]:
        return "pref_cap_hold_combo"
    if reasons[0] in ("price", "funds") and ("capacity" in reasons or "hold" in reasons):
        return "pref_other_cap_combo"
    return None


def _count_alloc_cap_rejects(
    ordered: list[tuple],
    left: dict[str, int],
    cash: dict[tuple[str, str], float],
    cap_snapshot: dict[str, int],
    unit_ticks: int,
) -> tuple[dict[str, set[tuple[int, str, str]]], dict[str, set[tuple[int, str, str]]]]:
    """Counts distinct 2-pass allocation-stage capacity rejections (all 18 goods vs old8)."""
    left_c = left.copy()
    cash_c = cash.copy()
    rem_c = cap_snapshot.copy()
    first: set[str] = set()
    all_cap: dict[str, set[tuple[int, str, str]]] = defaultdict(set)
    old8_cap: dict[str, set[tuple[int, str, str]]] = defaultdict(set)

    for turn in (1, 2):
        for rank, (_order, buy, sell, acct, cap_key, _edge, _src, size, cost, pid) in enumerate(ordered, 1):
            req = unit_ticks * size
            qty = min(
                left_c[buy],
                left_c[sell],
                rem_c[cap_key] // req,
                math.floor(cash_c[acct] / cost),
            )
            reasons = [
                k for k, fl in [
                    ("sell", not left_c[sell]),
                    ("buy", not left_c[buy]),
                    ("funds", cash_c[acct] < cost),
                    ("capacity", rem_c[cap_key] < req),
                ] if fl
            ]
            if turn == 1:
                if buy in first:
                    reasons = ["first_pass_filled"]
                    qty = 0
                elif qty:
                    qty = 1
                    first.add(buy)
            if qty == 0 and reasons == ["capacity"]:
                entry = (rank, pid, buy.split("/")[0])
                all_cap[cap_key].add(entry)
                if pid in OLD8_SET:
                    old8_cap[cap_key].add(entry)
            if qty:
                left_c[buy] -= qty
                left_c[sell] -= qty
                cash_c[acct] -= qty * cost
                rem_c[cap_key] -= qty * req
    return all_cap, old8_cap


def replay_road_level_goods(
    h: dict,
    rows: list[dict],
    mode_rates: dict[str, int],
    label: str,
    factor: int = 4,
    unit_ticks: int = 16,
) -> dict:
    """5d-2-equivalent full replay using explicit edge rates (2*level for F1, city-rank sum for F0)."""
    from gom_c02c_mr5b2e1a5a_infra_audit import eq, sizes
    from gom_c02c_mr5b2e1a5d_infra_queue_dispatch import exclude, resets
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import _first_seq_diff, paths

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

    eo_r1: dict[tuple[str, str], Counter] = defaultdict(Counter)
    eo_direct_samples: dict[tuple[str, str], list[str]] = defaultdict(list)
    eo_preempt_samples: dict[tuple[str, str], list[str]] = defaultdict(list)
    eo_other_samples: dict[tuple[str, str], list[str]] = defaultdict(list)
    eo_daily_metrics: dict[tuple[str, str, int], Counter] = defaultdict(Counter)
    eo_daily_ledger: dict[tuple[str, str, int], dict[str, int]] = {}
    carry_watch: dict[str, dict] = {}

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

        old_unused = unused_bal.copy()
        old_key_bal = key_bal.copy()
        for k in mode_rates:
            if k not in blocked:
                unused_bal[k] = min(cap_by_edge[k], unused_bal[k] + added_by_edge[k])
        for okey in list(key_bal.keys()):
            k, _src = okey.split("|", 1)
            if k not in blocked:
                key_bal[okey] = min(cap_by_edge[k], key_bal[okey] + added_by_edge[k])

        def get_bal(edge_id: str, src_city: str) -> int:
            okey = f"{edge_id}|{src_city}"
            return key_bal[okey] if okey in key_bal else unused_bal[edge_id]

        def spend_bal(edge_id: str, src_city: str, cost: int) -> None:
            okey = f"{edge_id}|{src_city}"
            cur = get_bal(edge_id, src_city)
            _check(cur >= cost, f"{label} day {day} {okey}: insufficient ticks cur={cur} < cost={cost}")
            key_bal[okey] = cur - cost

        delayed: dict[str, int] = {}
        resumed: list[int] = []
        held: set[str] = set()
        held_by_extra10: set[str] = set()
        used_by_key: Counter = Counter()
        ship_ticks_day: Counter = Counter()
        resumed_ticks_day: Counter = Counter()
        extra10_resume_ticks: Counter = Counter()
        e10_res_unit_reqs: dict[str, list[tuple[str, int]]] = defaultdict(list)
        waiting = [j for j in pending.values() if j["state"] == "waiting"]
        for j in sorted(waiting, key=lambda x: (x["wait_since"], x["contract"], x["job_id"])):
            p, i = j["path"], j["index"]
            k = p["edges"][i]
            src_city = j["src"]
            okey = f"{k}|{src_city}"
            cost = unit_ticks * j["size"]
            if k in blocked or okey in held or get_bal(k, src_city) < cost:
                if day - 1 - j["wait_since"] >= 7 and k not in blocked:
                    held.add(okey)
                    if j["pid"] in EXTRA10_SET:
                        held_by_extra10.add(okey)
                j["eta"] += 1
                delayed[str(j["job_id"])] = j["eta"]
            else:
                spend_bal(k, src_city, cost)
                used_by_key[okey] += cost
                resumed_ticks_day[okey] += cost
                total_resumed_ticks += cost
                eo_daily_metrics[(k, src_city, day)]["resumed_cnt"] += 1
                eo_daily_metrics[(k, src_city, day)]["resumed_ticks"] += cost
                if j["pid"] in EXTRA10_SET:
                    extra10_resume_ticks[okey] += cost
                    e10_res_unit_reqs[okey].append((j["pid"], cost))
                resumed.append(j["job_id"])
                j.update(state="transit", entered=day - 1, edge_eta=day - 1 + p["lengths"][i])

        _check(delayed == s["delayed"] and resumed == s["resumed"], f"{label} day {day}: delayed/resumed mismatch")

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
        old8_prefilter: dict[str, list[tuple]] = defaultdict(list)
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
                path = paths(src, dest)
                edge = path["edges"][0]
                cap_key = f"{edge}|{src}"
                post_bal = get_bal(edge, src)
                cap_snapshot[cap_key] = post_bal
                size = sizes[pid]
                fee = 0.05 * size * math.sqrt(path["days"])
                cost = ask + fee
                is_held = (edge in blocked) or (cap_key in held)
                reasons = exclude(cost, bid, cash[acct], post_bal, unit_ticks * size, is_held)
                if reasons:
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
                    if pid in OLD8_SET:
                        old8_prefilter[cap_key].append((pid, dest, reasons, post_bal, unit_ticks * size))
                    continue
                eo_daily_metrics[(edge, src, day)]["candidates"] += 1
                if pid in OLD8_SET:
                    eo_daily_metrics[(edge, src, day)]["candidates_old8"] += 1
                else:
                    eo_daily_metrics[(edge, src, day)]["candidates_e10"] += 1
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
        matched_trace: dict = {}
        matched_rem: dict[str, int] = {}
        matched_ordered: list[tuple] = ordered
        for attempt in range(2):
            cur_ordered = ordered
            if attempt == 1:
                groups: list[list[tuple]] = []
                for cand in ordered:
                    if not groups or abs(groups[-1][0][0][0] - cand[0][0]) > 1e-12:
                        groups.append([])
                    groups[-1].append(cand)
                def _pos(item: tuple) -> int:
                    pair = item[1:3]
                    return observed.index(pair) if pair in observed else len(observed)
                cur_ordered = [v for g in groups for v in sorted(g, key=_pos)]
            expected, _picks, rem_after, tr = run_two_pass_allocation(
                cur_ordered, left, cash, cap_snapshot, unit_ticks, extra10_resume_ticks
            )
            if expected == observed:
                matched = True
                matched_trace = tr
                matched_rem = rem_after
                matched_ordered = cur_ordered
                if attempt == 1:
                    rounded_days += 1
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

        e10_alloc = matched_trace["e10_alloc"]
        e10_ship_pids = matched_trace["e10_ship_pids"]
        e10_ship_unit_reqs = matched_trace["e10_ship_unit_reqs"]
        old8_alloc_cap = matched_trace["old8_alloc_cap"]
        old8_alloc_non_cap = matched_trace["old8_alloc_non_cap"]
        all_o_keys = (
            set(old8_prefilter.keys()) | set(old8_alloc_cap.keys())
            | set(old8_alloc_non_cap.keys()) | set(e10_alloc.keys()) | set(extra10_resume_ticks.keys())
            | set(all_alloc_cap.keys())
        )

        for okey, w in list(carry_watch.items()):
            if w["day"] != day - 1:
                continue
            e_id, src_city = okey.split("|", 1)
            if e_id in blocked:
                continue
            cf_post_bal = min(cap_by_edge[e_id], w["cf_prev_closing"] + added_by_edge[e_id])
            cap_blocked_reqs = [(x[0], x[3], x[4]) for x in old8_prefilter[okey] if x[2] == ["capacity"]] + [(x[2], x[4], x[5]) for x in old8_alloc_cap[okey]]
            if any(actual_bal < o_req <= cf_post_bal for _opid, actual_bal, o_req in cap_blocked_reqs):
                eo_r1[(e_id, src_city)]["carryover_nextday_old8_blocked_days"] += 1

        next_carry_watch: dict[str, dict] = {}
        for okey in all_o_keys:
            e_id, src_city = okey.split("|", 1)
            ek = (e_id, src_city)
            expected_old8_alloc_set = {(x[1], x[2], x[3]) for x in old8_alloc_cap[okey]}
            _check(old8_alloc_cap_check[okey] == expected_old8_alloc_set,
                   f"{label} day {day} {okey}: alloc_cap_old8 mismatch")
            if all_alloc_cap[okey]:
                eo_daily_metrics[(e_id, src_city, day)]["alloc_cap"] += len(all_alloc_cap[okey])
            if old8_alloc_cap[okey]:
                # Count unique (turn=1) or total capacity-only old8 alloc rejections
                eo_daily_metrics[(e_id, src_city, day)]["alloc_cap_old8"] += len(expected_old8_alloc_set)
            e10_day = e10_alloc[okey] + extra10_resume_ticks[okey]
            direct_alloc = [x for x in old8_alloc_cap[okey] if x[6] > 0 and x[4] + x[6] >= x[5]]
            direct_pref = [
                x for x in old8_prefilter[okey]
                if (x[2] == ["capacity"] and extra10_resume_ticks[okey] > 0 and x[3] + extra10_resume_ticks[okey] >= x[4])
                or (x[2] == ["hold"] and okey in held_by_extra10)
            ]
            pre_cap_old8 = [x for x in old8_prefilter[okey] if x[2] == ["capacity"] or x[2] == ["hold"]]
            pre_non_cap_old8 = [x for x in old8_prefilter[okey] if x[2] != ["capacity"] and x[2] != ["hold"]]
            if e10_day > 0:
                eo_r1[ek]["e10_active_days"] += 1
                if direct_alloc or direct_pref:
                    eo_r1[ek]["confirmed_same_day_direct_days"] += 1
                    if len(eo_direct_samples[ek]) < 4:
                        ex = direct_alloc[0] if direct_alloc else direct_pref[0]
                        if direct_alloc:
                            eo_direct_samples[ek].append(
                                f"d{day}(e10={e10_ship_pids[okey]}->old8:{ex[2]}->{ex[3]},rem={ex[4]},req={ex[5]},e10t={ex[6]})"
                            )
                        else:
                            eo_direct_samples[ek].append(
                                f"d{day}(e10_relay={extra10_resume_ticks[okey]}->old8:{ex[0]}->{ex[1]},bal={ex[3]},req={ex[4]})"
                            )
                elif pre_cap_old8:
                    e10_items = e10_ship_unit_reqs[okey] + e10_res_unit_reqs[okey]
                    bucket, hits = classify_prefilter_preemption(pre_cap_old8, e10_items, unit_ticks)
                    if bucket == "size4_vs_size5":
                        eo_r1[ek]["size4_preempt_prefilter_days"] += 1
                        if len(eo_preempt_samples[ek]) < 3:
                            ep, er, op, oreq, pbal = hits[0]
                            eo_preempt_samples[ek].append(f"d{day}({ep}:{er}t<old8:{op}:{oreq}t,post_bal={pbal})")
                        next_carry_watch[okey] = {"day": day, "e10_day": e10_day}
                    elif bucket == "other_smaller":
                        eo_r1[ek]["other_smaller_preempt_prefilter_days"] += 1
                        if len(eo_other_samples[ek]) < 3:
                            ep, er, op, oreq, pbal = hits[0]
                            eo_other_samples[ek].append(f"d{day}({ep}:{er}t<old8:{op}:{oreq}t,post_bal={pbal})")
                        next_carry_watch[okey] = {"day": day, "e10_day": e10_day}
                    else:
                        eo_r1[ek]["e10_active_old8_prefilter_other_days"] += 1
                elif old8_alloc_cap[okey]:
                    eo_r1[ek]["e10_active_old8_cap_insuff_sameday"] += 1
                else:
                    eo_r1[ek]["e10_active_no_old8_cap_loss_days"] += 1
            else:
                if old8_alloc_cap[okey] or pre_cap_old8:
                    eo_r1[ek]["old8_cap_blocked_no_e10_today_days"] += 1
            if pre_non_cap_old8 or old8_alloc_non_cap[okey]:
                eo_r1[ek]["old8_non_cap_reject_days"] += 1

        dispatch_spend_check: Counter = Counter()
        for j in s["jobs"]:
            e0 = j["path"]["edges"][0]
            okey = f"{e0}|{j['src']}"
            _check(e0 not in blocked and okey not in held, f"{label} day {day} {okey}: shipped on blocked/held key")
            cost = unit_ticks * j["size"]
            spend_bal(e0, j["src"], cost)
            dispatch_spend_check[okey] += cost
            used_by_key[okey] += cost
            ship_ticks_day[okey] += cost
            total_ship_ticks += cost
            pending[str(j["job_id"])] = j.copy()

        alloc_spend = Counter({ck: cap_snapshot[ck] - matched_rem[ck] for ck in cap_snapshot if cap_snapshot[ck] != matched_rem[ck]})
        _check(dispatch_spend_check == alloc_spend, f"{label} day {day}: dispatch spend != 2-pass alloc spend")

        prev_closing = verify_origin_ticks_ledger(
            oticks, blocked, used_by_key, old_key_bal, old_unused,
            key_bal, prev_closing, added_by_edge, cap_by_edge, day, label,
        )
        for okey, rec in oticks.items():
            e_id, src_city = okey.split("|", 1)
            eo_daily_ledger[(e_id, src_city, day)] = {
                "prev": int(rec["prev"]),
                "added": int(rec["added"]),
                "overflow": int(rec["overflow"]),
                "used": int(rec["used"]),
                "closing": int(rec["closing"]),
                "ship_ticks": int(ship_ticks_day[okey]),
                "resumed_ticks": int(resumed_ticks_day[okey]),
            }
        for okey, w in next_carry_watch.items():
            e_id = okey.split("|", 1)[0]
            w["cf_prev_closing"] = min(cap_by_edge[e_id], prev_closing[okey] + w["e10_day"])
        carry_watch = next_carry_watch

        for key, j in list(pending.items()):
            if j["state"] == "waiting" or j["edge_eta"] > day:
                continue
            _check(j["edge_eta"] == day, f"{label} day {day} job {key}: bad edge_eta")
            p, i = j["path"], j["index"]
            cost = j["fee"] * p["lengths"][i] / p["days"]
            j["elapsed"] += p["lengths"][i]
            j["index"] += 1
            j["freight"] -= cost
            if i + 1 == len(p["edges"]):
                _check(j["eta"] == day, f"{label} day {day} job {key}: bad final eta")
                pending.pop(key)
            else:
                j.update(state="waiting", wait_since=day)
        _check(pending.keys() == r["bg"].keys(), f"{label} day {day}: replayed pending != bg keys")
        ages = next_ages
        prev = r

    return {
        "rounded_tie_days": rounded_days,
        "blocked_days_observed": blocked_days_observed,
        "blockade_real_data_status": "OK" if blocked_days_observed > 0 else "未実施(実データ中封鎖0日; 故障回帰試験で検証済)",
        "ship_ticks": total_ship_ticks,
        "resumed_ticks": total_resumed_ticks,
        "materialized_keys": len(key_bal),
        "eo_r1": eo_r1,
        "eo_direct_samples": eo_direct_samples,
        "eo_preempt_samples": eo_preempt_samples,
        "eo_other_samples": eo_other_samples,
        "eo_daily_metrics": eo_daily_metrics,
        "eo_daily_ledger": eo_daily_ledger,
        "added_by_edge": added_by_edge,
        "cap_by_edge": cap_by_edge,
    }


def audit_full_road_file(
    jsonl_path: Path,
    log_path: Path,
    road_level_mode: str,
    label: str,
    expected_updates: int = EXPECTED_60D_UPDATES,
) -> dict:
    """Full-period auditor for F0 (city_rank) and F1 (road10) over goods18 + i7 + dispatch."""
    _check(__debug__, "Assertions required")
    _check(road_level_mode in ("city_rank", "road10"), f"bad road_level_mode: {road_level_mode}")
    prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
    routes_csv = REPO_ROOT / "data/routes.csv"
    cities_csv = REPO_ROOT / "data/economy_v1/cities.csv"
    csv18_sha = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr/infra_goods_18.csv", EXPECTED_18, prods_csv)
    if road_level_mode == "road10":
        expected_levels, mode_rates, road_sha = verify_road_levels_csv(
            REPO_ROOT / "data/economy_v1/mr/infra_road_levels.csv", routes_csv, cities_csv, check_initial_formula=True,
        )
    else:
        expected_levels, road_sha = None, None
        mode_rates = load_city_rank_rates(routes_csv, cities_csv)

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
        _close(de["total_cash"], EXPECTED_TOTAL_CASH, f"{label} day {de['day']} cash != 94700", tol=1e-6)
        _close(de["goods_escrow"], 0.0, f"{label} day {de['day']} B goods_escrow != 0", tol=ABS_TOL)

    meta_path = jsonl_path.parent / "meta.json"
    meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.is_file() else {}

    summary = {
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
    print(f"5f1 FULL AUDIT PASS {label} mode={road_level_mode} shipped={summary['shipped']} delivered={summary['delivered']} open={summary['open_end']} ship_t={summary['ship_ticks_verified']} res_t={summary['resumed_ticks_verified']} mat_k={summary['materialized_keys_verified']} rounded={summary['rounded_tie_days']} sha={sha[:16]}")
    return {"summary": summary, "header": h, "rows": rows, "footer": ft, "res": res, "replay": replay_info}


def compare_f0_f1(f0_jsonl: Path, f0_log: Path, f1_jsonl: Path, f1_log: Path, out_prefix: Path) -> None:
    """Audits F0 (#114 E18 city_rank reused) vs F1 (road10) over 60d and writes all 5f-1 comparison/30-edge/origin/iron/product/city/NPC/perf CSVs."""
    _check(__debug__, "Assertions required")
    aud0 = audit_full_road_file(f0_jsonl, f0_log, "city_rank", "F0_city_rank_reused", expected_updates=EXPECTED_60D_UPDATES)
    aud1 = audit_full_road_file(f1_jsonl, f1_log, "road10", "F1_road10", expected_updates=EXPECTED_60D_UPDATES)

    from gom_c02c_mr5b2e1a5a_infra_report import daily as base_daily
    from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
        C, COAL, IRON, WINDOWS, actors, daily as macro_daily, fill,
        industry, limits, opportunities, ratios, streak, total,
    )
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import NPC_ROLES

    routes_csv = REPO_ROOT / "data/routes.csv"
    cities_csv = REPO_ROOT / "data/economy_v1/cities.csv"
    road_csv = REPO_ROOT / "data/economy_v1/mr/infra_road_levels.csv"
    with routes_csv.open(encoding="utf-8-sig") as f:
        route_rows = list(csv.DictReader(f))
    f0_rates = load_city_rank_rates(routes_csv, cities_csv)
    f1_levels, f1_rates, _rsha = verify_road_levels_csv(road_csv, routes_csv, cities_csv, check_initial_formula=True)

    first_diff = None
    for ra, rb in zip(aud0["rows"], aud1["rows"]):
        if ra["digest"] != rb["digest"]:
            first_diff = {
                "day": ra["day"],
                "f0_sent": len(ra["shipment"]["jobs"]),
                "f1_sent": len(rb["shipment"]["jobs"]),
                "f0_digest": ra["digest"],
                "f1_digest": rb["digest"],
            }
            break

    comp_rows: list[dict] = []
    prod_rows: list[dict] = []
    city_rows: list[dict] = []
    npc_rows: list[dict] = []
    perf_rows: list[dict] = []
    iron_rows: list[dict] = []

    edge_daily: dict[str, dict[tuple[str, int], Counter]] = {"F0": defaultdict(Counter), "F1": defaultdict(Counter)}
    eo_daily_ship: dict[str, dict[tuple[str, str, int], Counter]] = {"F0": defaultdict(Counter), "F1": defaultdict(Counter)}
    eo_stats: dict[str, dict[tuple[str, str], Counter]] = {"F0": defaultdict(Counter), "F1": defaultdict(Counter)}

    for short_lbl, label, aud in [("F0", "F0_city_rank", aud0), ("F1", "F1_road10", aud1)]:
        h = aud["header"]
        rows = aud["rows"]
        rmode = aud["summary"]["road_level_mode"]
        de_list = aud["res"]["daily_escrow"]
        prev = h["initial"]

        days_agg: list[dict] = []
        cities_agg: dict[str, list] = defaultdict(list)
        people_agg: dict[str, list] = defaultdict(list)
        known_list: list[list] = []
        cash_days: dict[str, list[float]] = defaultdict(list)
        prod_daily: dict[str, list[dict]] = {pid: [] for pid in EXPECTED_18}
        carrier_profit_day: dict[str, list[float]] = defaultdict(lambda: [0.0] * 60)
        relay_profit_day: dict[str, list[float]] = defaultdict(lambda: [0.0] * 60)
        seen_delivered_relay: set[str] = set()
        iron_daily: list[dict] = []

        for idx, (r, macro, de) in enumerate(zip(rows, macro_daily(h, rows), de_list, strict=True)):
            d = r["day"]
            for a_id, t_rec in actors(prev, r):
                people_agg[a_id].append(t_rec)

            for ev in r["arrivals"]:
                trip = ev["trip"]
                actor_id = ev["actor"]
                if trip.get("jobs"):
                    rew = sum(float(j.get("reward", 0.0)) for j in trip["jobs"])
                    carrier_profit_day[actor_id][idx] += rew - float(trip["fare"]["total"])

            for cid, ct in r["contracts"].items():
                if ct["state"] == "delivered" and cid not in seen_delivered_relay:
                    seen_delivered_relay.add(cid)
                    for leg_i, j_ct in enumerate(ct["jobs"]):
                        a_id = j_ct["actor"]
                        rev_k = "first" if leg_i == 0 else "second"
                        cost = float(j_ct.get("spent", 0.0)) + float(j_ct.get("empty_spent", 0.0))
                        relay_profit_day[a_id][idx] += float(ct["price"][rev_k]) - cost

            recipes = r["detail"]["industry"]["recipes"]
            iron_rec = recipes["RE0016:IRON:1"]
            _ifrac, ibind = limits(iron_rec["inputs"])
            ibkey = "+".join(sorted(ibind)) if ibind else "unconstrained"
            tin_rec = recipes.get("RE0016:TIN:1", {})
            _tfrac, tbind = limits(tin_rec["inputs"]) if tin_rec else (1.0, [])
            tbkey = "+".join(sorted(tbind)) if tbind else "unconstrained"
            sm1_rec = recipes.get("RE0016:SMITH:1", {})
            sm2_rec = recipes.get("RE0016:SMITH:2", {})
            ch14_rec = recipes.get("RE0014:CHARCOAL:1", {})

            pr052_ch: Counter = Counter()
            pr053_iron_ch: Counter = Counter()
            for j in r["received"]["jobs"]:
                if j["dest"] == "RE0016":
                    if j["pid"] == "PR052" and j["purpose"] == IRON:
                        pr052_ch["bg"] += j["quantity"]
                    elif j["pid"] == COAL and j["purpose"] == IRON:
                        pr053_iron_ch["bg"] += j["quantity"]
            for ev in r["arrivals"]:
                for j in ev["trip"]["jobs"]:
                    if j["dest"] == "RE0016":
                        if j["pid"] == "PR052" and j["purpose"] == IRON:
                            pr052_ch["direct"] += j["quantity"]
                        elif j["pid"] == COAL and j["purpose"] == IRON:
                            pr053_iron_ch["direct"] += j["quantity"]
            for e in r["events"]:
                if e["day"] == d and e["event"] == "deliver":
                    p_ct = r["contracts"][str(e["id"])]
                    if p_ct["dest"] == "RE0016":
                        if p_ct["pid"] == "PR052" and p_ct["purpose"] == IRON:
                            pr052_ch["relay"] += p_ct["quantity"]
                        elif p_ct["pid"] == COAL and p_ct["purpose"] == IRON:
                            pr053_iron_ch["relay"] += p_ct["quantity"]
            for e in r["npc"]:
                if e.get("side") == "buy" and e["city"] == "RE0016":
                    if e["pid"] == "PR052" and e["purpose"] == IRON:
                        pr052_ch["merchant"] += e["quantity"]
                    elif e["pid"] == COAL and e["purpose"] == IRON:
                        pr053_iron_ch["merchant"] += e["quantity"]
            iron_daily.append({
                "unconstrained": int(ibkey == "unconstrained"),
                "iron_ore_only": int(ibkey == "PR052"),
                "coal_only": int(ibkey == "PR053"),
                "both_bound": int(ibkey == "PR052+PR053"),
                "other_bound": int(ibkey not in ("unconstrained", "PR052", "PR053", "PR052+PR053")),
                "iron_desired": float(iron_rec["desired"]),
                "iron_output": float(iron_rec["output"]),
                "iron_pr052_desired": float(iron_rec["inputs"]["PR052"]["desired"]),
                "iron_pr052_used": float(iron_rec["inputs"]["PR052"]["used"]),
                "iron_pr053_desired": float(iron_rec["inputs"][COAL]["desired"]),
                "iron_pr053_used": float(iron_rec["inputs"][COAL]["used"]),
                "pr052_bg": pr052_ch["bg"], "pr052_direct": pr052_ch["direct"],
                "pr052_relay": pr052_ch["relay"], "pr052_merchant": pr052_ch["merchant"],
                "pr053_iron_bg": pr053_iron_ch["bg"], "pr053_iron_direct": pr053_iron_ch["direct"],
                "pr053_iron_relay": pr053_iron_ch["relay"], "pr053_iron_merchant": pr053_iron_ch["merchant"],
                "smith1_desired": float(sm1_rec.get("desired", 0.0)),
                "smith1_output": float(sm1_rec.get("output", 0.0)),
                "smith1_pr036_used": float(sm1_rec.get("inputs", {}).get("PR036", {}).get("used", 0.0)),
                "smith2_desired": float(sm2_rec.get("desired", 0.0)),
                "smith2_output": float(sm2_rec.get("output", 0.0)),
                "smith2_pr036_used": float(sm2_rec.get("inputs", {}).get("PR036", {}).get("used", 0.0)),
                "tin_unconstrained": int(tbkey == "unconstrained"),
                "tin_pr019_only": int(tbkey == "PR019"),
                "tin_coal_only": int(tbkey == "PR053"),
                "tin_both_bound": int(tbkey == "PR019+PR053"),
                "tin_output": float(tin_rec.get("output", 0.0)),
                "ch14_output": float(ch14_rec.get("output", 0.0)),
            })

            m_buy_pids = {k.split("/")[2] for k in (r.get("morning") or {}).get("book", {}) if k.endswith("/buy")}
            p_sent: Counter = Counter()
            p_arr: Counter = Counter()
            p_open: Counter = Counter()
            p_wait: Counter = Counter()
            p_ticks: Counter = Counter()
            p_goods: Counter = Counter()
            p_fee: Counter = Counter()
            grp_ship: Counter = Counter()
            grp_ticks: Counter = Counter()
            for j in r["shipment"]["jobs"]:
                pid = j["pid"]
                tk = 16 * int(j["size"])
                e0 = j["path"]["edges"][0]
                ek = (e0, j["src"])
                p_sent[pid] += 1
                p_ticks[pid] += tk
                p_goods[pid] += float(j["goods"])
                p_fee[pid] += float(j["fee"])
                pgrp = "old8" if pid in OLD8_SET else "extra10"
                egrp = "changed10" if e0 in EXPECTED_CHANGED_SET else "unchanged20"
                grp_ship[egrp] += 1
                grp_ticks[egrp] += tk
                edge_daily[short_lbl][(e0, d)]["ship"] += 1
                edge_daily[short_lbl][(e0, d)][f"{pgrp}_ship"] += 1
                edge_daily[short_lbl][(e0, d)]["ship_ticks"] += tk
                eo_daily_ship[short_lbl][(e0, j["src"], d)]["ship"] += 1
                eo_daily_ship[short_lbl][(e0, j["src"], d)][f"{pgrp}_ship"] += 1
                eo_stats[short_lbl][ek]["ship"] += 1
                eo_stats[short_lbl][ek][f"{pgrp}_ship"] += 1
                eo_stats[short_lbl][ek][f"{pgrp}_ticks"] += tk
            for j in r["received"]["jobs"]:
                p_arr[j["pid"]] += 1
            for j in r["bg"].values():
                pid = j["pid"]
                p_open[pid] += 1
                if j["state"] == "waiting":
                    p_wait[pid] += 1
                    ew = j["path"]["edges"][j["index"]]
                    edge_daily[short_lbl][(ew, d)]["waiting_days"] += 1
                    eo_daily_ship[short_lbl][(ew, j["src"], d)]["waiting_days"] += 1
                    eo_stats[short_lbl][(ew, j["src"])]["waiting_days"] += 1
            for pid in EXPECTED_18:
                prod_daily[pid].append({
                    "sent": p_sent[pid], "arr": p_arr[pid], "open": p_open[pid],
                    "wait": p_wait[pid], "ticks": p_ticks[pid],
                    "goods": p_goods[pid], "fee": p_fee[pid],
                    "demand_day": int(pid in m_buy_pids),
                })

            ot = r["origin_ticks"]
            for okey, rec in ot.items():
                edge_id, orig_c = okey.split("|", 1)
                eo_stats[short_lbl][(edge_id, orig_c)]["mat_days"] += 1
                eo_stats[short_lbl][(edge_id, orig_c)]["added"] += int(rec["added"])
                eo_stats[short_lbl][(edge_id, orig_c)]["used"] += int(rec["used"])
                eo_stats[short_lbl][(edge_id, orig_c)]["overflow"] += int(rec["overflow"])

            day_rec = industry(r)
            below50_day = 0
            for c in C:
                tiers = r["detail"]["classes"][c + ":DG01"]
                w_val = sum(t_["current"]["wanted"] for t_ in tiers.values())
                u_val = sum(t_["current"]["unmet"] for t_ in tiers.values())
                if w_val > 0 and u_val > 0.5 * w_val:
                    below50_day += 1
                cities_agg[c].append(Counter(wanted=w_val, unmet=u_val, net=macro["net"][c]))
                cash_days[c].append(float(r["funds"]["private"][c]))
                day_rec.update(cities_agg[c][-1])
            known_list.append(macro["known"])
            day_rec.update(positive=len(known_list[-1]), zero_days=int(not known_list[-1]))
            t_d = base_daily("goods18", r)
            sk = r["shipment"].get("skipped") or {}
            old8_s = sum(p_sent[p] for p in OLD8_SET)
            ext10_s = sum(p_sent[p] for p in EXTRA10_SET)
            old8_a = sum(p_arr[p] for p in OLD8_SET)
            ext10_a = sum(p_arr[p] for p in EXTRA10_SET)
            old8_o = sum(p_open[p] for p in OLD8_SET)
            ext10_o = sum(p_open[p] for p in EXTRA10_SET)
            dm_cur = aud["replay"]["eo_daily_metrics"]
            d_pref_cap_only = sum(v["pref_cap_only"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_pref_hold_only = sum(v["pref_hold_only"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_pref_cap_hold = sum(v["pref_cap_hold_combo"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_pref_other_cap = sum(v["pref_other_cap_combo"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_alloc_cap = sum(v["alloc_cap"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_alloc_cap_old8 = sum(v["alloc_cap_old8"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            _check(d_pref_cap_only + d_pref_hold_only + d_pref_cap_hold == int(sk.get("capacity", 0)),
                   f"{label} day {d}: skipped_capacity partition mismatch")
            day_rec.update({
                "sent": len(r["shipment"]["jobs"]),
                "arrived": len(r["received"]["jobs"]),
                "pending": len(r["bg"]),
                "waiting": sum(p_wait.values()),
                "changed10_sent": grp_ship["changed10"],
                "unchanged20_sent": grp_ship["unchanged20"],
                "changed10_ticks": grp_ticks["changed10"],
                "unchanged20_ticks": grp_ticks["unchanged20"],
                "old8_sent": old8_s, "old8_arr": old8_a, "old8_open": old8_o,
                "old8_ticks": sum(p_ticks[p] for p in OLD8_SET),
                "old8_wait": sum(p_wait[p] for p in OLD8_SET),
                "extra10_sent": ext10_s, "extra10_arr": ext10_a, "extra10_open": ext10_o,
                "extra10_ticks": sum(p_ticks[p] for p in EXTRA10_SET),
                "extra10_wait": sum(p_wait[p] for p in EXTRA10_SET),
                "delayed": len(r["shipment"].get("delayed") or {}),
                "resumed": len(r["shipment"].get("resumed") or []),
                "oldest_wait": max((d - int(j.get("wait_since", d)) for j in r["bg"].values() if j["state"] == "waiting"), default=0),
                "pending20": sum(1 for j in r["bg"].values() if d - int(j["departure_day"]) >= 20),
                "skipped_capacity": int(sk.get("capacity", 0)),
                "pref_cap_only": d_pref_cap_only,
                "pref_hold_only": d_pref_hold_only,
                "pref_cap_hold_combo": d_pref_cap_hold,
                "pref_other_cap_combo": d_pref_other_cap,
                "alloc_cap_rejects": d_alloc_cap,
                "alloc_cap_old8": d_alloc_cap_old8,
                "skipped_funds": int(sk.get("funds", 0)),
                "skipped_price": int(sk.get("price", 0)),
                "skipped_protection": int(sk.get("protection", 0)),
                "skipped_route": int(sk.get("route", 0)),
                "skipped_supply": int(sk.get("supply", 0)),
                "candidates": int(r["shipment"].get("candidates", 0)),
                "materialized_keys": int(r["shipment"].get("materialized_keys", 0)),
                "overflow_ticks": sum(int(v["overflow"]) for v in ot.values()),
                "us": int(r.get("us", 0)),
                "log_us": int(t_d.get("logistics_us", 0)),
                "ship_us": int(r["shipment"].get("usec", 0)),
                "recv_us": int(r["received"].get("usec", 0)),
                "goods_escrow": de["goods_escrow"],
                "freight_escrow": de["freight_escrow"],
                "goods_paid_ship": de["goods_paid_ship"],
                "goods_paid_delivery": de["goods_paid_delivery"],
                "below50_cities": below50_day,
            })
            _check(grp_ship["changed10"] + grp_ship["unchanged20"] == day_rec["sent"], f"day {d} edge group mismatch")
            days_agg.append(day_rec)
            prev = r

        for lo, hi in WINDOWS:
            sl = slice(lo - 120, hi - 119)
            w_days = days_agg[sl]
            open_start = 0 if lo == 120 else days_agg[lo - 121]["pending"]
            sent_sum = sum(x["sent"] for x in w_days)
            arr_sum = sum(x["arrived"] for x in w_days)
            open_end = w_days[-1]["pending"]
            _check(open_start + sent_sum - arr_sum == open_end, f"{label} {lo}-{hi}: window balance mismatch")

            old8_os = 0 if lo == 120 else days_agg[lo - 121]["old8_open"]
            ext10_os = 0 if lo == 120 else days_agg[lo - 121]["extra10_open"]

            ir_sl = iron_daily[sl]
            i_des = sum(x["iron_desired"] for x in ir_sl)
            i_out = sum(x["iron_output"] for x in ir_sl)
            s1_des = sum(x["smith1_desired"] for x in ir_sl)
            s1_out = sum(x["smith1_output"] for x in ir_sl)
            s2_des = sum(x["smith2_desired"] for x in ir_sl)
            s2_out = sum(x["smith2_output"] for x in ir_sl)
            iron_rows.append({
                "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                "unconstrained_days": sum(x["unconstrained"] for x in ir_sl),
                "iron_ore_only_days": sum(x["iron_ore_only"] for x in ir_sl),
                "coal_only_days": sum(x["coal_only"] for x in ir_sl),
                "both_bound_days": sum(x["both_bound"] for x in ir_sl),
                "other_bound_days": sum(x["other_bound"] for x in ir_sl),
                "iron_desired": round(i_des, 6),
                "iron_actual_output": round(i_out, 6),
                "iron_output_pct": round(100.0 * i_out / i_des, 4) if i_des > 0 else "NA",
                "iron_pr052_used": round(sum(x["iron_pr052_used"] for x in ir_sl), 6),
                "iron_pr053_used": round(sum(x["iron_pr053_used"] for x in ir_sl), 6),
                "re0016_pr052_arr_bg": sum(x["pr052_bg"] for x in ir_sl),
                "re0016_pr052_arr_direct": sum(x["pr052_direct"] for x in ir_sl),
                "re0016_pr052_arr_relay": sum(x["pr052_relay"] for x in ir_sl),
                "re0016_pr052_arr_merchant": sum(x["pr052_merchant"] for x in ir_sl),
                "re0016_pr052_arr_total": sum(x["pr052_bg"] + x["pr052_direct"] + x["pr052_relay"] + x["pr052_merchant"] for x in ir_sl),
                "re0016_pr053_iron_arr_bg": sum(x["pr053_iron_bg"] for x in ir_sl),
                "re0016_pr053_iron_arr_direct": sum(x["pr053_iron_direct"] for x in ir_sl),
                "re0016_pr053_iron_arr_relay": sum(x["pr053_iron_relay"] for x in ir_sl),
                "re0016_pr053_iron_arr_merchant": sum(x["pr053_iron_merchant"] for x in ir_sl),
                "re0016_pr053_iron_arr_total": sum(x["pr053_iron_bg"] + x["pr053_iron_direct"] + x["pr053_iron_relay"] + x["pr053_iron_merchant"] for x in ir_sl),
                "smith1_desired": round(s1_des, 6),
                "smith1_actual_output": round(s1_out, 6),
                "smith1_output_pct": round(100.0 * s1_out / s1_des, 4) if s1_des > 0 else "NA",
                "smith1_pr036_used": round(sum(x["smith1_pr036_used"] for x in ir_sl), 6),
                "smith2_desired": round(s2_des, 6),
                "smith2_actual_output": round(s2_out, 6),
                "smith2_pr036_used": round(sum(x["smith2_pr036_used"] for x in ir_sl), 6),
                "tin_actual_output": round(sum(x["tin_output"] for x in ir_sl), 6),
                "re0014_charcoal_output": round(sum(x["ch14_output"] for x in ir_sl), 6),
            })

            data = total(w_days)
            data.update({k: v for k, v in opportunities(known_list[sl]).items() if k not in data})
            rat = ratios(data)
            us_s = _stats([x["us"] for x in w_days])
            log_s = _stats([x["log_us"] for x in w_days])
            sh_s = _stats([x["ship_us"] for x in w_days])
            rc_s = _stats([x["recv_us"] for x in w_days])
            cd_s = _stats([x["candidates"] for x in w_days])
            npc_chg = sum(sum(t_["cash_change"] for t_ in seq[sl]) for seq in people_agg.values())
            tot_cp = sum(sum(v[sl]) for v in carrier_profit_day.values())
            tot_rp = sum(sum(v[sl]) for v in relay_profit_day.values())
            below50_cd = sum(1 for c in C for x in cities_agg[c][sl] if x["wanted"] > 0 and x["unmet"] > 0.5 * x["wanted"])
            below70_c = sum(1 for c in C if fill(sum(x["wanted"] for x in cities_agg[c][sl]), sum(x["unmet"] for x in cities_agg[c][sl])) < 70)
            end_d = w_days[-1]
            comp_rows.append({
                "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                "open_start": open_start, "sent": sent_sum, "arrived": arr_sum, "open_end": open_end,
                "changed10_sent": sum(x["changed10_sent"] for x in w_days),
                "changed10_ticks": sum(x["changed10_ticks"] for x in w_days),
                "unchanged20_sent": sum(x["unchanged20_sent"] for x in w_days),
                "unchanged20_ticks": sum(x["unchanged20_ticks"] for x in w_days),
                "old8_open_start": old8_os, "old8_sent": sum(x["old8_sent"] for x in w_days),
                "old8_arr": sum(x["old8_arr"] for x in w_days), "old8_open_end": end_d["old8_open"],
                "old8_ticks": sum(x["old8_ticks"] for x in w_days), "old8_wait_days": sum(x["old8_wait"] for x in w_days),
                "extra10_open_start": ext10_os, "extra10_sent": sum(x["extra10_sent"] for x in w_days),
                "extra10_arr": sum(x["extra10_arr"] for x in w_days), "extra10_open_end": end_d["extra10_open"],
                "extra10_ticks": sum(x["extra10_ticks"] for x in w_days), "extra10_wait_days": sum(x["extra10_wait"] for x in w_days),
                "end_waiting": end_d["waiting"], "end_transit": open_end - end_d["waiting"],
                "waiting_days": sum(x["waiting"] for x in w_days), "delayed": sum(x["delayed"] for x in w_days),
                "resumed": sum(x["resumed"] for x in w_days), "oldest_wait": end_d["oldest_wait"], "pending20": end_d["pending20"],
                "skipped_capacity": sum(x["skipped_capacity"] for x in w_days),
                "pref_cap_only": sum(x["pref_cap_only"] for x in w_days),
                "pref_hold_only": sum(x["pref_hold_only"] for x in w_days),
                "pref_cap_hold_combo": sum(x["pref_cap_hold_combo"] for x in w_days),
                "pref_other_cap_combo": sum(x["pref_other_cap_combo"] for x in w_days),
                "alloc_cap_rejects": sum(x["alloc_cap_rejects"] for x in w_days),
                "alloc_cap_old8": sum(x["alloc_cap_old8"] for x in w_days),
                "skipped_funds": sum(x["skipped_funds"] for x in w_days),
                "skipped_price": sum(x["skipped_price"] for x in w_days),
                "skipped_protection": sum(x["skipped_protection"] for x in w_days),
                "skipped_route": sum(x["skipped_route"] for x in w_days),
                "skipped_supply": sum(x["skipped_supply"] for x in w_days),
                "goods_escrow_end": round(end_d["goods_escrow"], 4),
                "freight_escrow_end": round(end_d["freight_escrow"], 4),
                "goods_paid_ship": round(sum(x["goods_paid_ship"] for x in w_days), 4),
                "goods_paid_delivery": round(sum(x["goods_paid_delivery"] for x in w_days), 4),
                "fill_pct": round(rat["fill"], 4), "below70_cities": below70_c, "below50_city_days": below50_cd,
                "net_prod_pct": round(rat["net_pct"], 4),
                "iron_actual_output": round(i_out, 6), "iron_ore_only_days": sum(x["iron_ore_only"] for x in ir_sl),
                "iron_coal_only_days": sum(x["coal_only"] for x in ir_sl), "iron_both_bound_days": sum(x["both_bound"] for x in ir_sl),
                "smith1_actual_output": round(s1_out, 6), "smith2_actual_output": round(s2_out, 6),
                "positive_opp_days": data.get("positive", 0), "zero_opp_days": data.get("zero_days", 0),
                "npc_cash_change": round(npc_chg, 4),
                "npc_carrier_completed_profit": round(tot_cp, 4),
                "npc_relay_completed_profit": round(tot_rp, 4),
                "materialized_keys_end": end_d["materialized_keys"],
                "overflow_ticks": sum(x["overflow_ticks"] for x in w_days),
                "candidates_p50": cd_s["p50"], "candidates_max": cd_s["max"],
                "us_p50": us_s["p50"], "us_p95": us_s["p95"], "us_max": us_s["max"],
                "log_us_p50": log_s["p50"], "log_us_p95": log_s["p95"], "log_us_max": log_s["max"],
                "ship_us_p50": sh_s["p50"], "ship_us_p95": sh_s["p95"],
                "recv_us_p50": rc_s["p50"], "recv_us_p95": rc_s["p95"],
            })
            perf_rows.append({
                "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                "daily_us_p50": us_s["p50"], "daily_us_p95": us_s["p95"], "daily_us_max": us_s["max"],
                "infra_us_p50": log_s["p50"], "infra_us_p95": log_s["p95"], "infra_us_max": log_s["max"],
                "ship_us_p50": sh_s["p50"], "ship_us_p95": sh_s["p95"],
                "recv_us_p50": rc_s["p50"], "recv_us_p95": rc_s["p95"],
                "candidates_p50": cd_s["p50"], "candidates_max": cd_s["max"],
                "materialized_keys_end": end_d["materialized_keys"],
                "wall_ms_60d": aud["summary"]["wall_ms"],
                "jsonl_bytes_60d": aud["summary"]["bytes"],
                "peak_rss_kb": aud["summary"]["peak_rss_kb"] if aud["summary"]["peak_rss_kb"] is not None else "NA",
            })
            for pid in EXPECTED_18:
                p_sl = prod_daily[pid][sl]
                p_os = 0 if lo == 120 else prod_daily[pid][lo - 121]["open"]
                p_s = sum(x["sent"] for x in p_sl)
                p_a = sum(x["arr"] for x in p_sl)
                p_oe = p_sl[-1]["open"]
                _check(p_os + p_s - p_a == p_oe, f"{label} {pid} {lo}-{hi}: product balance mismatch")
                grp = "old8" if pid in OLD8_SET else "extra10"
                prod_rows.append({
                    "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                    "group": grp, "pid": pid,
                    "open_start": p_os, "sent": p_s, "arrived": p_a, "open_end": p_oe,
                    "waiting_days": sum(x["wait"] for x in p_sl),
                    "ticks_shipped": sum(x["ticks"] for x in p_sl),
                    "goods_paid_ship": round(sum(x["goods"] for x in p_sl), 4),
                    "freight_total": round(sum(x["fee"] for x in p_sl), 4),
                    "demand_days": sum(x["demand_day"] for x in p_sl),
                })
            for c in C:
                seq = cities_agg[c][sl]
                x = total(seq)
                _l, best, _r = streak([t_["wanted"] > 0 and t_["unmet"] > 0.5 * t_["wanted"] for t_ in seq])
                city_rows.append({
                    "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi, "city": c,
                    "wanted": round(x["wanted"], 4), "unmet": round(x["unmet"], 4),
                    "fill_pct": round(fill(x["wanted"], x["unmet"]), 4),
                    "below50_days": sum(t_["wanted"] > 0 and t_["unmet"] > 0.5 * t_["wanted"] for t_ in seq),
                    "longest_below50": best,
                    "net_prod": round(x["net"], 4),
                    "end_cash": round(cash_days[c][sl][-1], 4),
                    "min_cash": round(min(cash_days[c][sl]), 4),
                })
            for a_id, seq in sorted(people_agg.items()):
                x = total(seq[sl])
                npc_rows.append({
                    "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi, "actor": a_id,
                    "role": NPC_ROLES.get(a_id, "unknown"),
                    "cash_change": round(x["cash_change"], 4),
                    "carrier_completed_profit": round(sum(carrier_profit_day[a_id][sl]), 4),
                    "relay_completed_profit": round(sum(relay_profit_day[a_id][sl]), 4),
                    "empty_days": x["empty"],
                    "loaded_days": x["mixed"] + x["bulk"] + x["other"],
                })

    # Build 30-edge window comparison CSV (zero rows included, explicit denominator for materialized key-days)
    rep0, rep1 = aud0["replay"], aud1["replay"]
    dm0, dl0 = rep0["eo_daily_metrics"], rep0["eo_daily_ledger"]
    dm1, dl1 = rep1["eo_daily_metrics"], rep1["eo_daily_ledger"]
    road_edge_rows: list[dict] = []
    for lo, hi in WINDOWS:
        for rr in route_rows:
            eid = rr["route_id"]
            grp = "changed10" if eid in EXPECTED_CHANGED_SET else "unchanged20"
            f0_add = 4 * f0_rates[eid]
            f1_add = 4 * f1_rates[eid]
            f0_cap = max(160, 7 * f0_add)
            f1_cap = max(160, 7 * f1_add)

            def _agg_edge(short_l: str, rep: dict, dm: dict, dl: dict) -> dict:
                mat_keys = sorted({ek[1] for ek in dl if ek[0] == eid and lo <= ek[2] <= hi})
                mat_kd = sum(1 for ek in dl if ek[0] == eid and lo <= ek[2] <= hi)
                mat_add = sum(v["added"] for ek, v in dl.items() if ek[0] == eid and lo <= ek[2] <= hi)
                mat_used = sum(v["used"] for ek, v in dl.items() if ek[0] == eid and lo <= ek[2] <= hi)
                mat_sh_t = sum(v["ship_ticks"] for ek, v in dl.items() if ek[0] == eid and lo <= ek[2] <= hi)
                mat_rs_t = sum(v["resumed_ticks"] for ek, v in dl.items() if ek[0] == eid and lo <= ek[2] <= hi)
                mat_ovf = sum(v["overflow"] for ek, v in dl.items() if ek[0] == eid and lo <= ek[2] <= hi)
                mat_cls = [v["closing"] for ek, v in dl.items() if ek[0] == eid and lo <= ek[2] <= hi]
                ed_ship = sum(edge_daily[short_l][(eid, d)]["ship"] for d in range(lo, hi + 1))
                ed_o8 = sum(edge_daily[short_l][(eid, d)]["old8_ship"] for d in range(lo, hi + 1))
                ed_e10 = sum(edge_daily[short_l][(eid, d)]["extra10_ship"] for d in range(lo, hi + 1))
                ed_wait = sum(edge_daily[short_l][(eid, d)]["waiting_days"] for d in range(lo, hi + 1))
                ed_res = sum(v["resumed_cnt"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_cand = sum(v["candidates"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_pref_cap = sum(v["pref_cap"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_pref_cap_only = sum(v["pref_cap_only"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_pref_hold_only = sum(v["pref_hold_only"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_pref_cap_hold = sum(v["pref_cap_hold_combo"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_pref_other_cap = sum(v["pref_other_cap_combo"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_pref_cap_o8 = sum(v["pref_cap_old8"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_alloc_cap = sum(v["alloc_cap"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                ed_alloc_cap_o8 = sum(v["alloc_cap_old8"] for ek, v in dm.items() if ek[0] == eid and lo <= ek[2] <= hi)
                _check(ed_pref_cap_only + ed_pref_hold_only + ed_pref_cap_hold == ed_pref_cap,
                       f"{short_l} {eid} {lo}-{hi}: edge pref_cap partition mismatch")
                return {
                    "mat_keys": len(mat_keys), "mat_kd": mat_kd, "mat_add": mat_add,
                    "mat_used": mat_used, "mat_sh_t": mat_sh_t, "mat_rs_t": mat_rs_t,
                    "mat_ovf": mat_ovf, "mat_cls_avg": round(sum(mat_cls) / len(mat_cls), 2) if mat_cls else "NA",
                    "ship": ed_ship, "old8": ed_o8, "extra10": ed_e10, "resumed": ed_res,
                    "wait": ed_wait, "cand": ed_cand, "pref_cap": ed_pref_cap,
                    "pref_cap_only": ed_pref_cap_only, "pref_hold_only": ed_pref_hold_only,
                    "pref_cap_hold": ed_pref_cap_hold, "pref_other_cap": ed_pref_other_cap,
                    "pref_cap_o8": ed_pref_cap_o8, "alloc_cap": ed_alloc_cap, "alloc_cap_o8": ed_alloc_cap_o8,
                }

            a0 = _agg_edge("F0", rep0, dm0, dl0)
            a1 = _agg_edge("F1", rep1, dm1, dl1)
            r0_cr = sum((rep0["eo_r1"][ek] for ek in rep0["eo_r1"] if ek[0] == eid), Counter())
            r1_cr = sum((rep1["eo_r1"][ek] for ek in rep1["eo_r1"] if ek[0] == eid), Counter())
            road_edge_rows.append({
                "lo": lo, "hi": hi, "edge": eid, "from": rr["from"], "to": rr["to"], "days": rr["days"],
                "group": grp, "f0_rank2": f0_rates[eid], "f1_level": f1_levels[eid],
                "f0_daily_add": f0_add, "f1_daily_add": f1_add, "delta_daily_add": f1_add - f0_add,
                "f0_cap": f0_cap, "f1_cap": f1_cap, "delta_cap": f1_cap - f0_cap,
                "f0_mat_keys": a0["mat_keys"], "f1_mat_keys": a1["mat_keys"],
                "f0_mat_key_days": a0["mat_kd"], "f1_mat_key_days": a1["mat_kd"],
                "f0_mat_added_ticks": a0["mat_add"], "f1_mat_added_ticks": a1["mat_add"],
                "f0_mat_used_ticks": a0["mat_used"], "f1_mat_used_ticks": a1["mat_used"],
                "f0_ship_ticks": a0["mat_sh_t"], "f1_ship_ticks": a1["mat_sh_t"],
                "f0_resumed_ticks": a0["mat_rs_t"], "f1_resumed_ticks": a1["mat_rs_t"],
                "f0_mat_overflow_ticks": a0["mat_ovf"], "f1_mat_overflow_ticks": a1["mat_ovf"],
                "f0_mat_closing_avg": a0["mat_cls_avg"], "f1_mat_closing_avg": a1["mat_cls_avg"],
                "f0_ship": a0["ship"], "f1_ship": a1["ship"], "delta_ship": a1["ship"] - a0["ship"],
                "f0_old8_ship": a0["old8"], "f1_old8_ship": a1["old8"], "delta_old8_ship": a1["old8"] - a0["old8"],
                "f0_extra10_ship": a0["extra10"], "f1_extra10_ship": a1["extra10"], "delta_extra10_ship": a1["extra10"] - a0["extra10"],
                "f0_relay_resumed": a0["resumed"], "f1_relay_resumed": a1["resumed"],
                "f0_waiting_days": a0["wait"], "f1_waiting_days": a1["wait"],
                "f0_candidates": a0["cand"], "f1_candidates": a1["cand"],
                "f0_pref_cap_rejects": a0["pref_cap"], "f1_pref_cap_rejects": a1["pref_cap"],
                "f0_pref_cap_only": a0["pref_cap_only"], "f1_pref_cap_only": a1["pref_cap_only"],
                "f0_pref_hold_only": a0["pref_hold_only"], "f1_pref_hold_only": a1["pref_hold_only"],
                "f0_pref_cap_hold_combo": a0["pref_cap_hold"], "f1_pref_cap_hold_combo": a1["pref_cap_hold"],
                "f0_pref_other_cap_combo": a0["pref_other_cap"], "f1_pref_other_cap_combo": a1["pref_other_cap"],
                "f0_pref_cap_old8": a0["pref_cap_o8"], "f1_pref_cap_old8": a1["pref_cap_o8"],
                "f0_alloc_cap_rejects": a0["alloc_cap"], "f1_alloc_cap_rejects": a1["alloc_cap"],
                "f0_alloc_cap_old8": a0["alloc_cap_o8"], "f1_alloc_cap_old8": a1["alloc_cap_o8"],
                "f0_confirmed_direct_60d": r0_cr["confirmed_same_day_direct_days"] if (lo, hi) == (120, 179) else "NA",
                "f1_confirmed_direct_60d": r1_cr["confirmed_same_day_direct_days"] if (lo, hi) == (120, 179) else "NA",
                "f0_size4_prefilter_60d": r0_cr["size4_preempt_prefilter_days"] if (lo, hi) == (120, 179) else "NA",
                "f1_size4_prefilter_60d": r1_cr["size4_preempt_prefilter_days"] if (lo, hi) == (120, 179) else "NA",
                "f0_other_smaller_60d": r0_cr["other_smaller_preempt_prefilter_days"] if (lo, hi) == (120, 179) else "NA",
                "f1_other_smaller_60d": r1_cr["other_smaller_preempt_prefilter_days"] if (lo, hi) == (120, 179) else "NA",
                "f0_carryover_nextday_60d": r0_cr["carryover_nextday_old8_blocked_days"] if (lo, hi) == (120, 179) else "NA",
                "f1_carryover_nextday_60d": r1_cr["carryover_nextday_old8_blocked_days"] if (lo, hi) == (120, 179) else "NA",
            })

    # Per-(edge, origin) 60d table with explicit materialized/unmaterialized denominators
    all_eks = sorted(
        set(eo_stats["F0"].keys()) | set(eo_stats["F1"].keys())
        | set(rep0["eo_r1"].keys()) | set(rep1["eo_r1"].keys())
        | {(ek[0], ek[1]) for ek in dm0} | {(ek[0], ek[1]) for ek in dm1}
    )
    origin_edge_rows: list[dict] = []
    for eid, orig in all_eks:
        s0, s1 = eo_stats["F0"][(eid, orig)], eo_stats["F1"][(eid, orig)]
        r0, r1 = rep0["eo_r1"][(eid, orig)], rep1["eo_r1"][(eid, orig)]
        c0 = sum(v["candidates"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        c1 = sum(v["candidates"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        pc0 = sum(v["pref_cap"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        pc1 = sum(v["pref_cap"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        pco0 = sum(v["pref_cap_only"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        pco1 = sum(v["pref_cap_only"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        pho0 = sum(v["pref_hold_only"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        pho1 = sum(v["pref_hold_only"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        pch0 = sum(v["pref_cap_hold_combo"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        pch1 = sum(v["pref_cap_hold_combo"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        poc0 = sum(v["pref_other_cap_combo"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        poc1 = sum(v["pref_other_cap_combo"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        _check(pco0 + pho0 + pch0 == pc0 and pco1 + pho1 + pch1 == pc1,
               f"{eid}|{orig}: origin pref_cap partition mismatch")
        aca0 = sum(v["alloc_cap"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        aca1 = sum(v["alloc_cap"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        ac0 = sum(v["alloc_cap_old8"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        ac1 = sum(v["alloc_cap_old8"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        rs0 = sum(v["resumed_cnt"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        rs1 = sum(v["resumed_cnt"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        rt0 = sum(v["resumed_ticks"] for k, v in dm0.items() if k[0] == eid and k[1] == orig)
        rt1 = sum(v["resumed_ticks"] for k, v in dm1.items() if k[0] == eid and k[1] == orig)
        origin_edge_rows.append({
            "edge": eid, "origin": orig,
            "group": "changed10" if eid in EXPECTED_CHANGED_SET else "unchanged20",
            "f0_daily_add": 4 * f0_rates[eid], "f1_daily_add": 4 * f1_rates[eid],
            "delta_daily_add": 4 * (f1_rates[eid] - f0_rates[eid]),
            "f0_mat_days": s0["mat_days"], "f0_unmat_days": 60 - s0["mat_days"],
            "f1_mat_days": s1["mat_days"], "f1_unmat_days": 60 - s1["mat_days"],
            "f0_mat_added_ticks": s0["added"], "f1_mat_added_ticks": s1["added"],
            "f0_mat_used_ticks": s0["used"], "f1_mat_used_ticks": s1["used"],
            "f0_resumed_ticks": rt0, "f1_resumed_ticks": rt1,
            "f0_overflow": s0["overflow"], "f1_overflow": s1["overflow"],
            "f0_ship": s0["ship"], "f1_ship": s1["ship"], "delta_ship": s1["ship"] - s0["ship"],
            "f0_old8_ship": s0["old8_ship"], "f1_old8_ship": s1["old8_ship"], "delta_old8_ship": s1["old8_ship"] - s0["old8_ship"],
            "f0_extra10_ship": s0["extra10_ship"], "f1_extra10_ship": s1["extra10_ship"],
            "f0_relay_resumed": rs0, "f1_relay_resumed": rs1,
            "f0_waiting_days": s0["waiting_days"], "f1_waiting_days": s1["waiting_days"],
            "f0_candidates": c0, "f1_candidates": c1,
            "f0_pref_cap_rejects": pc0, "f1_pref_cap_rejects": pc1,
            "f0_pref_cap_only": pco0, "f1_pref_cap_only": pco1,
            "f0_pref_hold_only": pho0, "f1_pref_hold_only": pho1,
            "f0_pref_cap_hold_combo": pch0, "f1_pref_cap_hold_combo": pch1,
            "f0_pref_other_cap_combo": poc0, "f1_pref_other_cap_combo": poc1,
            "f0_alloc_cap_rejects": aca0, "f1_alloc_cap_rejects": aca1,
            "f0_alloc_cap_old8": ac0, "f1_alloc_cap_old8": ac1,
            "f0_e10_active_days": r0["e10_active_days"], "f1_e10_active_days": r1["e10_active_days"],
            "f0_confirmed_direct_days": r0["confirmed_same_day_direct_days"], "f1_confirmed_direct_days": r1["confirmed_same_day_direct_days"],
            "f0_size4_prefilter_days": r0["size4_preempt_prefilter_days"], "f1_size4_prefilter_days": r1["size4_preempt_prefilter_days"],
            "f0_other_smaller_days": r0["other_smaller_preempt_prefilter_days"], "f1_other_smaller_days": r1["other_smaller_preempt_prefilter_days"],
            "f0_carryover_nextday_days": r0["carryover_nextday_old8_blocked_days"], "f1_carryover_nextday_days": r1["carryover_nextday_old8_blocked_days"],
            "f1_direct_samples": "; ".join(rep1["eo_direct_samples"][(eid, orig)]),
            "f1_preempt_samples": "; ".join(rep1["eo_preempt_samples"][(eid, orig)]),
        })
    origin_edge_rows.sort(key=lambda r: (r["origin"], -abs(r["delta_ship"]), r["edge"]))

    _save_csv(Path(f"{out_prefix}comparison.csv"), comp_rows)
    _save_csv(Path(f"{out_prefix}road_edges.csv"), road_edge_rows)
    _save_csv(Path(f"{out_prefix}origin_edges.csv"), origin_edge_rows)
    _save_csv(Path(f"{out_prefix}iron_constraint.csv"), iron_rows)
    _save_csv(Path(f"{out_prefix}products.csv"), prod_rows)
    _save_csv(Path(f"{out_prefix}cities.csv"), city_rows)
    _save_csv(Path(f"{out_prefix}npc.csv"), npc_rows)
    _save_csv(Path(f"{out_prefix}perf.csv"), perf_rows)
    Path(f"{out_prefix}audit_summary.json").write_text(
        json.dumps({"F0": aud0["summary"], "F1": aud1["summary"], "first_diff": first_diff}, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print("5f1 COMPARE DONE", json.dumps({"F0": aud0["summary"], "F1": aud1["summary"], "first_diff": first_diff}, ensure_ascii=False))


def run_self_test() -> None:
    _check(__debug__, "Assertions required")
    prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
    routes_csv = REPO_ROOT / "data/routes.csv"
    cities_csv = REPO_ROOT / "data/economy_v1/cities.csv"
    csv18_sha = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr/infra_goods_18.csv", EXPECTED_18, prods_csv)
    levels, f1_rates, road_sha = verify_road_levels_csv(
        REPO_ROOT / "data/economy_v1/mr/infra_road_levels.csv", routes_csv, cities_csv, check_initial_formula=True,
    )
    f0_rates = load_city_rank_rates(routes_csv, cities_csv)
    # Explicitly confirm F1 changed 10 routes (+4 added ticks/day) and preserved 20 routes
    _check(f1_rates["RT11"] == 8 and f0_rates["RT11"] == 7, "RT11 rate check")
    _check(f1_rates["RT14"] == 10 and f0_rates["RT14"] == 9, "RT14 rate check")
    _check(f1_rates["RT01"] == 8 and f0_rates["RT01"] == 8, "RT01 rate check")

    # Build minimal synthetic valid F1 trace over RT11 (where F1 add=32 vs F0 add=28)
    base_init = {
        "initial": True, "day": 119, "payment_mode": "dispatch", "queue_mode": "i7",
        "goods_mode": "goods18", "goods_ids": EXPECTED_18, "goods_csv_sha256": csv18_sha,
        "road_level_mode": "road10", "road_levels_csv": "res://data/economy_v1/mr/infra_road_levels.csv",
        "road_levels_csv_sha256": road_sha, "road_levels": dict(levels),
        "funds": {"player": 0.0, "private": {"RE0010": 50.0, "RE0012": 100.0, "RE0001": 25.0}, "public": {"RE0010": 0.0, "RE0012": 0.0, "RE0001": 0.0}, "fleet": []},
        "bg": {},
    }
    job = {
        "job_id": 1, "src": "RE0010", "dest": "RE0012", "pid": "PR008", "size": 5,
        "path": {"edges": ["RT11"], "days": 2, "cities": ["RE0010", "RE0012"], "lengths": [2]},
        "ask": 10.0, "goods": 10.0, "fee": 2.0, "freight": 2.0,
        "reserved_goods": 0.0, "payment_mode": "dispatch", "eta": 121,
        "payer": ["city_private", "RE0012", ""],
    }
    ship_row = {
        "day": 120,
        "funds": {"player": 0.0, "private": {"RE0010": 60.0, "RE0012": 88.0, "RE0001": 25.0}, "public": {"RE0010": 0.0, "RE0012": 0.0, "RE0001": 0.0}, "fleet": []},
        "bg": {"1": dict(job)},
        "receipts": {"1": {"id": 1}},
        "shipment": {"day": 119, "payment_mode": "dispatch", "jobs": [dict(job)]},
        "received": {"day": 120, "edges": [], "jobs": []},
        "contracts": {},
        "blocked_edges": [],
        "origin_ticks": {"RT11|RE0010": {"prev": 192, "added": 32, "overflow": 0, "used": 80, "closing": 144}},
    }
    del_row = {
        "day": 121,
        "funds": {"player": 0.0, "private": {"RE0010": 61.0, "RE0012": 89.0, "RE0001": 25.0}, "public": {"RE0010": 0.0, "RE0012": 0.0, "RE0001": 0.0}, "fleet": []},
        "bg": {},
        "receipts": {},
        "shipment": {"day": 120, "payment_mode": "dispatch", "jobs": []},
        "received": {"day": 121, "edges": [[1, "RT11", "RE0010", "RE0012", 1.0, 1.0]], "jobs": [dict(job, freight=0.0)]},
        "contracts": {},
        "blocked_edges": [],
        "origin_ticks": {"RT11|RE0010": {"prev": 144, "added": 32, "overflow": 0, "used": 0, "closing": 176}},
    }
    ok = audit_road_trace([base_init, ship_row, del_row], "road10", csv18_sha, f1_rates, levels, road_sha)
    _check(ok["shipped"] == 1 and ok["road_level_mode"] == "road10", "normal F1 trace failed")

    # Normal F0 trace on RT11 (added=28)
    f0_init = {
        "initial": True, "day": 119, "payment_mode": "dispatch", "queue_mode": "i7",
        "goods_mode": "goods18", "goods_ids": EXPECTED_18, "goods_csv_sha256": csv18_sha,
        "road_level_mode": "city_rank",
        "funds": base_init["funds"], "bg": {},
    }
    f0_ship = json.loads(json.dumps(ship_row))
    f0_ship["origin_ticks"]["RT11|RE0010"] = {"prev": 168, "added": 28, "overflow": 0, "used": 80, "closing": 116}
    f0_del = json.loads(json.dumps(del_row))
    f0_del["origin_ticks"]["RT11|RE0010"] = {"prev": 116, "added": 28, "overflow": 0, "used": 0, "closing": 144}
    ok0 = audit_road_trace([f0_init, f0_ship, f0_del], "city_rank", csv18_sha, f0_rates)
    _check(ok0["shipped"] == 1 and ok0["road_level_mode"] == "city_rank", "normal F0 trace failed")

    # --- T1c Mutation & Fault Tests ---
    # M1: Reverted to city-rank formula in F1 (RT11 added=28 instead of 32)
    m1_ship = json.loads(json.dumps(ship_row))
    m1_ship["origin_ticks"]["RT11|RE0010"] = {"prev": 196, "added": 28, "overflow": 0, "used": 80, "closing": 144}
    _must_fail("M1 city-rank revert (RT11 added=28 under F1)",
               lambda: audit_road_trace([base_init, m1_ship, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))

    # M2: Wrong road level (RT11 lv=3 -> added=24) in origin_ticks and in launch header
    m2_ship = json.loads(json.dumps(ship_row))
    m2_ship["origin_ticks"]["RT11|RE0010"] = {"prev": 200, "added": 24, "overflow": 0, "used": 80, "closing": 144}
    _must_fail("M2 wrong level added=24",
               lambda: audit_road_trace([base_init, m2_ship, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))
    m2_hdr = json.loads(json.dumps(base_init)); m2_hdr["road_levels"]["RT11"] = 3
    _must_fail("M2b wrong level in launch header",
               lambda: audit_road_trace([m2_hdr, ship_row, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))
    m2_sha = json.loads(json.dumps(base_init)); m2_sha["road_levels_csv_sha256"] = "0" * 64
    _must_fail("M2c wrong road_levels_csv_sha256",
               lambda: audit_road_trace([m2_sha, ship_row, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))

    # M3: Wrong cap / overflow (RT11 cap=224 in F1 vs old 196; prev=190, add=32 -> ovf=0, NOT 26!)
    m3_ship = json.loads(json.dumps(ship_row))
    m3_ship["origin_ticks"]["RT11|RE0010"] = {"prev": 190, "added": 32, "overflow": 26, "used": 80, "closing": 116}
    _must_fail("M3 wrong cap/overflow",
               lambda: audit_road_trace([base_init, m3_ship, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))

    # M4: Dropped materialized key on next day
    m4_del = json.loads(json.dumps(del_row)); m4_del["origin_ticks"] = {}
    _must_fail("M4 dropped materialized key",
               lambda: audit_road_trace([base_init, ship_row, m4_del], "road10", csv18_sha, f1_rates, levels, road_sha))

    # M5: Fractional/string/bool/negative/NaN/Inf/oversized ticks
    for fld, bval in [
        ("prev", 192.5), ("added", "32"), ("overflow", False), ("used", True),
        ("closing", -1), ("prev", float("nan")), ("added", float("inf")), ("closing", 1e20),
    ]:
        bad_sr = json.loads(json.dumps(ship_row))
        bad_sr["origin_ticks"]["RT11|RE0010"][fld] = bval
        _must_fail(f"M5 bad tick {fld}={bval!r}",
                   lambda sr=bad_sr: audit_road_trace([base_init, sr, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))

    # M6: verify_origin_ticks_ledger (5d-2 replay check) blockade freeze + relay resume + rank-swap
    added_f1 = {"RT11": 32}
    cap_f1 = {"RT11": 224}
    ot_ok = {"RT11|RE0010": {"prev": 200, "added": 32, "overflow": 8, "used": 144, "closing": 80}}
    pc = verify_origin_ticks_ledger(
        ot_ok, set(), Counter({"RT11|RE0010": 144}),
        {"RT11|RE0010": 200}, Counter({"RT11": 200}), {"RT11|RE0010": 80},
        {"RT11|RE0010": 200}, added_f1, cap_f1, 125, "selftest",
    )
    _check(pc["RT11|RE0010"] == 80, "ledger ok failed")
    _must_fail("M6 blockade freeze violated", lambda: verify_origin_ticks_ledger(
        {"RT11|RE0010": {"prev": 80, "added": 32, "overflow": 0, "used": 0, "closing": 112}},
        {"RT11"}, Counter(), {"RT11|RE0010": 80}, Counter({"RT11": 80}), {"RT11|RE0010": 80},
        pc, added_f1, cap_f1, 126, "selftest",
    ))

    # M7: Out-of-scope product & cash-conserving wrong recipient
    bad_pid = json.loads(json.dumps(ship_row)); bad_pid["shipment"]["jobs"][0]["pid"] = "PR002"
    _must_fail("M7 out-of-scope PR002",
               lambda: audit_road_trace([base_init, bad_pid, del_row], "road10", csv18_sha, f1_rates, levels, road_sha))
    wr_ship = json.loads(json.dumps(ship_row))
    wr_ship["funds"]["private"]["RE0010"] = 50.0; wr_ship["funds"]["private"]["RE0001"] = 35.0
    wr_del = json.loads(json.dumps(del_row))
    wr_del["funds"]["private"]["RE0010"] = 51.0; wr_del["funds"]["private"]["RE0001"] = 35.0
    _must_fail("M7 wrong recipient",
               lambda: audit_road_trace([base_init, wr_ship, wr_del], "road10", csv18_sha, f1_rates, levels, road_sha))

    # M8: 60d sequence integrity
    ok_rows = [{"day": d} for d in range(120, 180)]
    ok_ft = {"complete": True, "day": 179, "rng": EXPECTED_RNG}
    validate_day_sequence(ok_rows, 119, EXPECTED_60D_UPDATES, ok_ft)
    _must_fail("M8 shortened 59d", lambda: validate_day_sequence(ok_rows[:-1], 119, EXPECTED_60D_UPDATES, ok_ft))

    # M9: python -O rejected
    proc = subprocess.run(
        [sys.executable, "-O", "-B", str(Path(__file__).resolve()), "--self-test"],
        capture_output=True, text=True, check=False,
    )
    _check(proc.returncode != 0 and "Assertions required" in (proc.stderr + proc.stdout), "python -O not rejected")

    # R1-1: prefilter breakdown (capacity-only, hold-only, capacity+hold combo, price/funds+capacity/hold combo)
    # and allocation-stage capacity rejection separation, tested both on classifier and via replay_road_level_goods().
    _check(classify_prefilter_capacity_reason(["capacity"]) == "pref_cap_only", "R1-1 cap_only")
    _check(classify_prefilter_capacity_reason(["hold"]) == "pref_hold_only", "R1-1 hold_only")
    _check(classify_prefilter_capacity_reason(["capacity", "hold"]) == "pref_cap_hold_combo", "R1-1 cap_hold_combo")
    _check(classify_prefilter_capacity_reason(["price", "capacity"]) == "pref_other_cap_combo", "R1-1 price+cap")
    _check(classify_prefilter_capacity_reason(["funds", "hold"]) == "pref_other_cap_combo", "R1-1 funds+hold")
    _check(classify_prefilter_capacity_reason(["price", "capacity", "hold"]) == "pref_other_cap_combo", "R1-1 price+cap+hold")
    _check(classify_prefilter_capacity_reason(["price"]) is None, "R1-1 price_only")
    _check(classify_prefilter_capacity_reason(["funds"]) is None, "R1-1 funds_only")

    from gom_c02c_mr5b2e1a5a_infra_audit import sizes as _sizes
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import paths as _paths

    def _mk_funds(cash_val: float = 1000.0) -> dict:
        c_dict = {f"RE{i:04d}": cash_val for i in range(1, 26)}
        return {"player": 0.0, "private": dict(c_dict), "public": dict(c_dict), "fleet": []}

    def _mk_stock(qty_val: float = 20.0) -> dict:
        return {
            f"RE{i:04d}": {pid: [qty_val, 0.0, 0.0, 0.0] for pid in EXPECTED_18}
            for i in range(1, 26)
        }

    def _mk_book_pair(seq_id: int, src_c: str, dst_c: str, pid: str, ask: float, bid: float) -> dict:
        bk_s = f"{src_c}/free/{pid}/sell"
        bk_b = f"{dst_c}/household/{pid}/buy"
        return {
            bk_s: [seq_id, 5, ask, 119],
            bk_b: [seq_id + 1, 5, bid, 119],
        }

    def _mk_job(jid: int, src_c: str, dst_c: str, pid: str, d_ship: int, bid_p: float = 20.0, ask_p: float = 10.0, purpose: str = "household") -> dict:
        p = _paths(src_c, dst_c)
        sz = _sizes[pid]
        fee = 0.05 * sz * math.sqrt(p["days"])
        return {
            "job_id": jid, "buy": f"{dst_c}/{purpose}/{pid}/buy", "sell": f"{src_c}/free/{pid}/sell",
            "src": src_c, "dest": dst_c, "purpose": purpose, "pid": pid,
            "buy_id": jid * 10 + 1, "sell_id": jid * 10, "payer": ["city_public" if purpose == "public" else "city_private", dst_c, ""],
            "issued": d_ship, "departure_day": d_ship, "size": sz, "path": p,
            "ask": ask_p, "bid": bid_p, "need": 1, "quantity": 1, "goods": ask_p, "fee": fee, "freight": fee,
            "reserved_goods": 0.0, "payment_mode": "dispatch", "state": "transit",
            "entered": d_ship, "elapsed": 0, "index": 0,
            "edge_eta": d_ship + p["lengths"][0], "eta": d_ship + p["days"],
            "score": (bid_p - ask_p - fee) / max(ask_p, 1e-9), "contract": -1,
        }

    r1_init = {"initial": True, "day": 119, "funds": _mk_funds(), "stock": _mk_stock(), "book": {}, "bg": {}, "arrivals": [], "received": {"jobs": []}, "npc": [], "contracts": {}}
    r1_rows: list[dict] = []
    # RT07 add=24: d124 ships PR016 (120->56), d125 closes at 80, d126 blocked_edges=['RT07'] freezes bal=80 & triggers is_held=True
    # RT11 add=32: d123 ships PR052 (128->32), d126 post_bal=128 -> 1st PR052 ships 96 (rem=32), 2nd fails alloc capacity
    r1_jobs_by_ship: dict[int, list[dict]] = {
        122: [_mk_job(1, "RE0010", "RE0012", "PR052", 122, purpose="public")],                  # d123: RT11|RE0010 128->32
        123: [_mk_job(2, "RE0002", "RE0006", "PR016", 123, purpose="business")],                # d124: RT07|RE0002 120->56
        125: [_mk_job(3, "RE0010", "RE0012", "PR052", 125, bid_p=30.0, purpose="household")],   # d126: RT11|RE0010 128->32 (blocks 2nd PR052)
    }
    sim_unused = Counter()
    sim_key: dict[str, int] = {}
    sim_pending: dict[str, dict] = {}
    for d_cur in range(120, 127):
        blk_cur = ["RT07"] if d_cur == 126 else []
        blk_set = set(blk_cur)
        for ek_r in f1_rates:
            if ek_r not in blk_set:
                ad_r = 4 * f1_rates[ek_r]
                sim_unused[ek_r] = min(max(160, 7 * ad_r), sim_unused[ek_r] + ad_r)
        for ok_r in list(sim_key):
            ek_r = ok_r.split("|", 1)[0]
            if ek_r not in blk_set:
                ad_r = 4 * f1_rates[ek_r]
                sim_key[ok_r] = min(max(160, 7 * ad_r), sim_key[ok_r] + ad_r)
        sim_used_key: Counter = Counter()

        book_prev: dict = {}
        exp_skip = Counter()
        if (d_cur - 1) in r1_jobs_by_ship:
            for jj in r1_jobs_by_ship[d_cur - 1]:
                book_prev[jj["sell"]] = [jj["sell_id"], 1, jj["ask"], d_cur - 1]
                book_prev[jj["buy"]] = [jj["buy_id"], 1, jj["bid"], d_cur - 1]
        if d_cur == 126:
            # 1) RT07|RE0002 hold-only (PR016 size=4 req=64 <= 80, bid>cost)
            book_prev["RE0002/free/PR016/sell"] = [101, 1, 10.0, 125]
            book_prev["RE0006/household/PR016/buy"] = [102, 1, 25.0, 125]
            # 2) RT07|RE0002 capacity+hold combo (PR001 size=8 req=128 > 80, bid>cost)
            book_prev["RE0002/free/PR001/sell"] = [103, 1, 10.0, 125]
            book_prev["RE0006/household/PR001/buy"] = [104, 1, 25.0, 125]
            # 3) RT07|RE0002 price-only (PR083 size=4 req=64 <= 80, bid < ask+fee)
            book_prev["RE0002/free/PR083/sell"] = [105, 1, 20.0, 125]
            book_prev["RE0006/household/PR083/buy"] = [106, 1, 10.0, 125]
            # 4) RT07|RE0002 price+capacity+hold combo (PR073 size=10 req=160 > 80, bid < ask+fee)
            book_prev["RE0002/free/PR073/sell"] = [107, 1, 20.0, 125]
            book_prev["RE0006/household/PR073/buy"] = [108, 1, 10.0, 125]
            # 5) RT11|RE0010 alloc-stage capacity reject: 2nd PR052 candidate (bid=22 < 30, passes prefilter 96<=128, fails alloc rem=32<96)
            book_prev["RE0010/free/PR052/sell"] = [30, 2, 10.0, 125]
            book_prev["RE0012/household/PR052/buy"] = [31, 1, 30.0, 125]
            book_prev["RE0012/public/PR052/buy"] = [52, 1, 22.0, 125]
            exp_skip = Counter({"capacity": 2, "price": 2})

        r_prev_state = r1_rows[-1] if r1_rows else r1_init
        r_prev_state["book"] = book_prev
        if (d_cur - 1) in r1_jobs_by_ship:
            for jj in r1_jobs_by_ship[d_cur - 1]:
                ok_s = f"{jj['path']['edges'][0]}|{jj['src']}"
                cur_b = sim_key[ok_s] if ok_s in sim_key else sim_unused[jj["path"]["edges"][0]]
                req_s = 16 * jj["size"]
                _check(cur_b >= req_s, f"R1-1 test setup insufficient ticks at d{d_cur} {ok_s}")
                sim_key[ok_s] = cur_b - req_s
                sim_used_key[ok_s] += req_s
                sim_pending[str(jj["job_id"])] = jj.copy()

        ot_cur = {}
        for ok_r, end_b in sim_key.items():
            ek_r = ok_r.split("|", 1)[0]
            ad_r = 0 if ek_r in blk_set else 4 * f1_rates[ek_r]
            cap_r = max(160, 7 * 4 * f1_rates[ek_r])
            prev_close_r = r_prev_state.get("origin_ticks", {}).get(ok_r, {}).get("closing")
            if prev_close_r is None:
                prev_close_r = min(cap_r, (d_cur - 120) * (4 * f1_rates[ek_r]))
            ov_r = 0 if ek_r in blk_set else max(0, prev_close_r + ad_r - cap_r)
            ot_cur[ok_r] = {"prev": prev_close_r, "added": ad_r, "overflow": ov_r, "used": sim_used_key[ok_r], "closing": end_b}

        rec_jobs: list[dict] = []
        for jk in sorted(list(sim_pending.keys()), key=int):
            jp = sim_pending[jk]
            if jp["state"] == "waiting" or jp["edge_eta"] > d_cur:
                continue
            pk, pi = jp["path"], jp["index"]
            jp["elapsed"] += pk["lengths"][pi]
            jp["index"] += 1
            jp["freight"] -= jp["fee"] * pk["lengths"][pi] / pk["days"]
            if pi + 1 == len(pk["edges"]):
                rec_jobs.append(dict(jp))
                sim_pending.pop(jk)
            else:
                jp.update(state="waiting", wait_since=d_cur)

        r1_rows.append({
            "day": d_cur,
            "funds": _mk_funds(),
            "stock": _mk_stock(),
            "book": {},
            "arrivals": [],
            "npc": [],
            "contracts": {},
            "blocked_edges": blk_cur,
            "origin_ticks": ot_cur,
            "bg": {k: dict(v) for k, v in sim_pending.items()},
            "shipment": {
                "day": d_cur - 1, "payment_mode": "dispatch",
                "delayed": {}, "resumed": [],
                "skipped": dict(exp_skip),
                "candidates": (2 if d_cur == 126 else len(r1_jobs_by_ship.get(d_cur - 1, []))),
                "jobs": [dict(x) for x in r1_jobs_by_ship.get(d_cur - 1, [])],
                "ticks": {},
            },
            "received": {"day": d_cur, "jobs": rec_jobs},
        })
    r1_rep = replay_road_level_goods({"initial": r1_init}, r1_rows, f1_rates, "r1_1_selftest")
    d126_rt07 = r1_rep["eo_daily_metrics"][("RT07", "RE0002", 126)]
    d126_rt11 = r1_rep["eo_daily_metrics"][("RT11", "RE0010", 126)]
    _check(d126_rt07["pref_cap"] == 2 and d126_rt07["pref_cap_only"] == 0
           and d126_rt07["pref_hold_only"] == 1 and d126_rt07["pref_cap_hold_combo"] == 1
           and d126_rt07["pref_other_cap_combo"] == 2 and d126_rt07["alloc_cap"] == 0,
           f"R1-1 RT07 d126 hold/combo breakdown mismatch: {dict(d126_rt07)}")
    _check(d126_rt11["pref_cap"] == 0 and d126_rt11["pref_cap_only"] == 0
           and d126_rt11["pref_hold_only"] == 0 and d126_rt11["pref_cap_hold_combo"] == 0
           and d126_rt11["alloc_cap"] == 1 and d126_rt11["alloc_cap_old8"] == 1,
           f"R1-1 RT11 d126 alloc vs prefilter separation mismatch: {dict(d126_rt11)}")

    print(f"5f1 CHECK SELF_TEST PASS (csv18={csv18_sha[:16]} road={road_sha[:16]} + 30-edge formula/F0+F1/R1-1 hold+combo/mutation checks verified)")


def main() -> None:
    if not __debug__:
        raise RuntimeError("Assertions required: do not run with python -O")
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
    elif len(args) in (5, 6) and args[0] == "--audit-full":
        exp_u = int(args[5]) if len(args) == 6 else EXPECTED_60D_UPDATES
        audit_full_road_file(Path(args[1]), Path(args[2]), args[3], args[4], expected_updates=exp_u)
    elif len(args) == 6 and args[0] == "--compare":
        compare_f0_f1(Path(args[1]), Path(args[2]), Path(args[3]), Path(args[4]), Path(args[5]))
    elif len(args) == 5 and args[0] == "--parity":
        check_parity_prefix(Path(args[1]), Path(args[2]), Path(args[3]), int(args[4]))
    elif len(args) == 2:
        path = Path(args[0])
        rmode = args[1]
        prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
        routes_csv = REPO_ROOT / "data/routes.csv"
        cities_csv = REPO_ROOT / "data/economy_v1/cities.csv"
        csv18_sha = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr/infra_goods_18.csv", EXPECTED_18, prods_csv)
        if rmode == "road10":
            expected_levels, mode_rates, road_sha = verify_road_levels_csv(
                REPO_ROOT / "data/economy_v1/mr/infra_road_levels.csv", routes_csv, cities_csv, check_initial_formula=True,
            )
        else:
            expected_levels, road_sha = None, None
            mode_rates = load_city_rank_rates(routes_csv, cities_csv)
        rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
        print("5f1 CHECK PASS", audit_road_trace(rows, rmode, csv18_sha, mode_rates, expected_levels, road_sha))
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
