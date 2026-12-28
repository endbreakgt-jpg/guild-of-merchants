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
    _strict_nonneg_int,
    classify_prefilter_preemption,
    run_two_pass_allocation,
    verify_goods_csv,
    verify_origin_ticks_ledger,
)

EXPECTED_CHANGED_10 = ["RT11", "RT13", "RT14", "RT16", "RT22", "RT23", "RT24", "RT25", "RT27", "RT30"]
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
                total_resumed_ticks += cost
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
                    skipped["capacity" if reasons[0] == "hold" else reasons[0]] += 1
                    if pid in OLD8_SET:
                        old8_prefilter[cap_key].append((pid, dest, reasons, post_bal, unit_ticks * size))
                    continue
                score = (bid - ask - fee) / max(ask, 1e-9) + 0.01 * min(20, next_ages[buy])
                options.append(((-score, -need, path["days"], bid_id, sid), buy, sell, acct, cap_key, edge, src, size, cost, pid))

        _check(skipped == Counter(s["skipped"]), f"{label} day {day}: skipped mismatch exp={dict(skipped)} obs={s['skipped']}")
        _check(len(options) == s["candidates"], f"{label} day {day}: candidates mismatch exp={len(options)} obs={s['candidates']}")

        ordered = sorted(options)
        observed = [(j["buy"], j["sell"]) for j in s["jobs"]]
        matched = False
        first_raw_diff = None
        matched_trace: dict = {}
        matched_rem: dict[str, int] = {}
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
                if attempt == 1:
                    rounded_days += 1
                break
            if attempt == 0:
                first_raw_diff = _first_seq_diff(expected, observed)
        _check(matched, f"{label} day {day}: 2-pass allocation replay mismatch first_diff={first_raw_diff}")

        scores = {(b, k): -v[0] for v, b, k, *_ in options}
        for j in s["jobs"]:
            eq(scores[(j["buy"], j["sell"])], j["score"])

        e10_alloc = matched_trace["e10_alloc"]
        e10_ship_unit_reqs = matched_trace["e10_ship_unit_reqs"]
        old8_alloc_cap = matched_trace["old8_alloc_cap"]
        all_o_keys = set(old8_prefilter.keys()) | set(old8_alloc_cap.keys()) | set(e10_alloc.keys()) | set(extra10_resume_ticks.keys())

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
            e10_day = e10_alloc[okey] + extra10_resume_ticks[okey]
            direct_alloc = [x for x in old8_alloc_cap[okey] if x[6] > 0 and x[4] + x[6] >= x[5]]
            direct_pref = [
                x for x in old8_prefilter[okey]
                if (x[2] == ["capacity"] and extra10_resume_ticks[okey] > 0 and x[3] + extra10_resume_ticks[okey] >= x[4])
                or (x[2] == ["hold"] and okey in held_by_extra10)
            ]
            pre_cap_old8 = [x for x in old8_prefilter[okey] if x[2] == ["capacity"] or x[2] == ["hold"]]
            if e10_day > 0:
                eo_r1[ek]["e10_active_days"] += 1
                if direct_alloc or direct_pref:
                    eo_r1[ek]["confirmed_same_day_direct_days"] += 1
                elif pre_cap_old8:
                    e10_items = e10_ship_unit_reqs[okey] + e10_res_unit_reqs[okey]
                    bucket, _hits = classify_prefilter_preemption(pre_cap_old8, e10_items, unit_ticks)
                    if bucket == "size4_vs_size5":
                        eo_r1[ek]["size4_preempt_prefilter_days"] += 1
                        next_carry_watch[okey] = {"day": day, "e10_day": e10_day}
                    elif bucket == "other_smaller":
                        eo_r1[ek]["other_smaller_preempt_prefilter_days"] += 1
                        next_carry_watch[okey] = {"day": day, "e10_day": e10_day}
                    else:
                        eo_r1[ek]["e10_active_old8_prefilter_other_days"] += 1
                elif old8_alloc_cap[okey]:
                    eo_r1[ek]["e10_active_old8_cap_insuff_sameday"] += 1
                else:
                    eo_r1[ek]["e10_active_no_old8_cap_loss_days"] += 1

        dispatch_spend_check: Counter = Counter()
        for j in s["jobs"]:
            e0 = j["path"]["edges"][0]
            okey = f"{e0}|{j['src']}"
            _check(e0 not in blocked and okey not in held, f"{label} day {day} {okey}: shipped on blocked/held key")
            cost = unit_ticks * j["size"]
            spend_bal(e0, j["src"], cost)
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

    summary = {
        "label": label,
        "road_level_mode": road_level_mode,
        "goods_csv_sha256": csv18_sha,
        "road_levels_csv_sha256": road_sha,
        "sha256": sha,
        "updates": len(rows),
        "final_day": ft["day"],
        "final_digest": rows[-1]["digest"],
        "final_rng": ft["rng"],
        "shipped": res["shipped"],
        "delivered": res["delivered"],
        "open_end": res["open_end"],
        "ship_ticks_verified": replay_info["ship_ticks"],
        "resumed_ticks_verified": replay_info["resumed_ticks"],
        "materialized_keys_verified": replay_info["materialized_keys"],
        "rounded_tie_days": replay_info["rounded_tie_days"],
        "blocked_days_observed": replay_info["blocked_days_observed"],
    }
    print(f"5f1 FULL AUDIT PASS {label} mode={road_level_mode} shipped={summary['shipped']} delivered={summary['delivered']} open={summary['open_end']} sha={sha[:16]}")
    return {"summary": summary, "header": h, "rows": rows, "footer": ft, "res": res, "replay": replay_info}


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

    print(f"5f1 CHECK SELF_TEST PASS (csv18={csv18_sha[:16]} road={road_sha[:16]} + 30-edge formula/F0+F1/mutation checks verified)")


def main() -> None:
    if not __debug__:
        raise RuntimeError("Assertions required: do not run with python -O")
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
    elif len(args) in (5, 6) and args[0] == "--audit-full":
        exp_u = int(args[5]) if len(args) == 6 else EXPECTED_60D_UPDATES
        audit_full_road_file(Path(args[1]), Path(args[2]), args[3], args[4], expected_updates=exp_u)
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
