"""5e independent auditor: 5d-2-equivalent full replay + mandatory ledgers + 5d-3 R1 58-account/60d audit + R1-1/R1-2/R1-3.

Run from repository root with python3 -B (python -O is rejected):
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py <trace.jsonl> <goods8|goods18>
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py --audit-full <run.jsonl> <run.log> <goods8|goods18> <label> [expected_updates]
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py --compare <E8_jsonl> <E8_log> <E18_jsonl> <E18_log> <out_prefix>
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py --parity <E18_jsonl> <E18_quiet_jsonl> <E18_light_jsonl> <n>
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
    LIGHT_DROP,
    OMIT_WALL,
    audit_trace,
    count_coal_14_16,
    validate_day_sequence,
)

EXPECTED_8 = [
    "PR001", "PR016", "PR073", "PR053", "PR052", "PR003", "PR022", "PR042",
]
EXTRA_10 = [
    "PR006", "PR008", "PR019", "PR054", "PR055", "PR067", "PR074", "PR082", "PR083", "PR084",
]
EXPECTED_18 = EXPECTED_8 + EXTRA_10
OLD8_SET = set(EXPECTED_8)
EXTRA10_SET = set(EXTRA_10)

MANDATORY_DAILY_DICTS = (
    "funds", "bg", "receipts", "shipment", "received",
    "contracts", "stock", "flows", "book", "player", "origin_ticks",
)
MANDATORY_DAILY_LISTS = ("fleet", "arrivals", "npc", "events", "blocked_edges")


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _close(a: float, b: float, msg: str, tol: float = ABS_TOL) -> None:
    if abs(a - b) > tol:
        raise AssertionError(f"{msg}: expected={b:.10f}, actual={a:.10f}, diff={abs(a - b):.10e}")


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


def _save_csv(path: Path, rows: list[dict]) -> None:
    if not rows:
        return
    fields = list(dict.fromkeys(k for row in rows for k in row))
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, lineterminator="\n", restval="")
        w.writeheader()
        w.writerows(rows)


def verify_goods_csv(csv_path: Path, expected_ids: list[str], products_csv: Path) -> str:
    """Independently verifies CSV header, exact ID set/order, no duplicates, and carry_size in 1..10."""
    raw = csv_path.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    lines = raw.decode("utf-8").splitlines()
    _check(lines and lines[0] == "pid", f"bad header in {csv_path}: {lines[:1]}")
    ids = lines[1:]
    _check(ids == expected_ids, f"CSV ids mismatch in {csv_path}: got {ids}")
    _check(len(set(ids)) == len(ids), f"duplicate ids in {csv_path}")
    with products_csv.open(encoding="utf-8-sig") as f:
        prods = {r["product_id"]: r for r in csv.DictReader(f)}
    for pid in ids:
        _check(pid in prods, f"unknown pid in {csv_path}: {pid}")
        sz = int(prods[pid]["carry_size"])
        _check(1 <= sz <= 10, f"bad carry_size for {pid}: {sz}")
    if expected_ids == EXPECTED_18:
        ab_set = {pid for pid, r in prods.items() if r["initial_flow"] == "A" and r["logistics_class"] == "B"}
        _check(set(ids) == (ab_set | {"PR016"}), "EXPECTED_18 does not match products.csv classification")
    return sha


def _strict_nonneg_int(val, ctx: str) -> int:
    """Strictly validates a non-negative integer tick value before conversion.

    Rejects None, bool, str, non-numeric types, non-finite floats (NaN/Inf),
    fractional floats, oversized imprecise floats (>2**53), and negative values.
    Accepts int (excluding bool) and finite integral float (JSON integer-equivalent).
    """
    _check(not isinstance(val, bool), f"{ctx}: bool is not allowed ({val!r})")
    _check(isinstance(val, (int, float)), f"{ctx}: non-numeric type {type(val).__name__} ({val!r})")
    if isinstance(val, float):
        _check(math.isfinite(val), f"{ctx}: non-finite float ({val!r})")
        _check(abs(val) <= (1 << 53), f"{ctx}: imprecise large float ({val!r})")
        _check(val.is_integer(), f"{ctx}: non-integer float ({val!r})")
        ival = int(val)
    else:
        ival = val
    _check(ival >= 0, f"{ctx}: negative value ({ival})")
    return ival


def verify_origin_ticks_ledger(
    oticks: dict,
    blocked: set[str],
    used_by_key: Counter,
    old_key_bal: dict[str, int],
    old_unused: Counter,
    key_bal: dict[str, int],
    prev_closing: dict[str, int],
    added_by_edge: dict[str, int],
    cap_by_edge: dict[str, int],
    day: int,
    label: str = "",
) -> dict[str, int]:
    """Independent 5d-2-equivalent verification of origin_ticks: monotonic keys, strict tick types, added, overflow, used (incl. relays), closing, and blockade freeze."""
    _check(isinstance(oticks, dict), f"{label} day {day}: origin_ticks is not dict")
    prev_keys = set(prev_closing.keys())
    actual_keys = set(oticks.keys())
    missing_mat = sorted(prev_keys - actual_keys)
    _check(not missing_mat, f"{label} day {day}: dropped already-materialized keys: {missing_mat[:5]}")
    _check(actual_keys == set(key_bal.keys()), f"{label} day {day}: materialized keys mismatch actual!=expected (diff={sorted(actual_keys ^ set(key_bal.keys()))[:5]})")

    next_closing = dict(prev_closing)
    for okey, rec in oticks.items():
        _check(isinstance(rec, dict) and set(rec.keys()) == {"prev", "added", "overflow", "used", "closing"},
               f"{label} day {day} {okey}: malformed origin_ticks entry {rec}")
        vals = {
            rk: _strict_nonneg_int(rec[rk], f"{label} day {day} {okey}.{rk}")
            for rk in ("prev", "added", "overflow", "used", "closing")
        }
        k, _src = okey.split("|", 1)
        _check(k in added_by_edge and k in cap_by_edge, f"{label} day {day} {okey}: unknown edge {k}")
        exp_prev = old_key_bal[okey] if okey in old_key_bal else old_unused[k]
        if okey in prev_closing:
            _check(vals["prev"] == prev_closing[okey],
                   f"{label} day {day} {okey}: prev={vals['prev']} != prior_closing={prev_closing[okey]}")
        exp_add = 0 if k in blocked else added_by_edge[k]
        exp_ovf = 0 if k in blocked else max(0, exp_prev + exp_add - cap_by_edge[k])
        exp_used = int(used_by_key[okey])
        exp_close = exp_prev + exp_add - exp_ovf - exp_used
        _check(vals["prev"] == exp_prev, f"{label} day {day} {okey}: prev={vals['prev']} != expected={exp_prev}")
        _check(vals["added"] == exp_add, f"{label} day {day} {okey}: added={vals['added']} != expected={exp_add}")
        _check(vals["overflow"] == exp_ovf, f"{label} day {day} {okey}: overflow={vals['overflow']} != expected={exp_ovf}")
        _check(vals["used"] == exp_used, f"{label} day {day} {okey}: used={vals['used']} != expected={exp_used}")
        _check(vals["closing"] == exp_close == key_bal[okey] and exp_close >= 0,
               f"{label} day {day} {okey}: closing={vals['closing']} != expected={exp_close}")
        if k in blocked:
            _check(
                vals["added"] == 0 and vals["overflow"] == 0
                and vals["used"] == 0 and vals["closing"] == vals["prev"],
                f"{label} day {day} {okey}: blockade freeze violated: {rec}",
            )
        next_closing[okey] = vals["closing"]
    return next_closing


def run_two_pass_allocation(
    ordered: list[tuple],
    left: dict[str, int],
    cash: dict[tuple[str, str], float],
    cap_snapshot: dict[str, int],
    unit_ticks: int,
    extra10_resume_ticks: Counter | None = None,
) -> tuple[list[tuple[str, str]], Counter, dict[str, int], dict]:
    """Exact 2-pass allocation matching mr5b_infra_plan.gd:allocate(), with per-candidate trace for R1-1."""
    left_c = left.copy()
    cash_c = cash.copy()
    rem_c = cap_snapshot.copy()
    first: set[str] = set()
    picks: Counter = Counter()
    e10_res = extra10_resume_ticks or Counter()
    e10_alloc: Counter = Counter()
    e10_ship_pids: dict[str, list[tuple[str, int]]] = defaultdict(list)
    e10_ship_unit_reqs: dict[str, list[tuple[str, int]]] = defaultdict(list)
    old8_alloc_cap: dict[str, list[tuple]] = defaultdict(list)
    old8_alloc_non_cap: dict[str, list[tuple]] = defaultdict(list)
    old8_alloc_ok: Counter = Counter()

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
            if pid in OLD8_SET:
                if qty > 0:
                    old8_alloc_ok[cap_key] += qty
                elif reasons == ["capacity"]:
                    old8_alloc_cap[cap_key].append((
                        turn, rank, pid, buy.split("/")[0], rem_c[cap_key], req, e10_alloc[cap_key] + e10_res[cap_key],
                    ))
                else:
                    old8_alloc_non_cap[cap_key].append((turn, rank, pid, buy.split("/")[0], reasons))
            if qty:
                left_c[buy] -= qty
                left_c[sell] -= qty
                cash_c[acct] -= qty * cost
                rem_c[cap_key] -= qty * req
                picks[(buy, sell)] += qty
                if pid in EXTRA10_SET:
                    e10_alloc[cap_key] += qty * req
                    e10_ship_pids[cap_key].append((pid, qty * req))
                    e10_ship_unit_reqs[cap_key].append((pid, req))

    expected = [(b, k) for (b, k), cnt in picks.items() for _ in range(cnt)]
    trace = {
        "e10_alloc": e10_alloc,
        "e10_ship_pids": e10_ship_pids,
        "e10_ship_unit_reqs": e10_ship_unit_reqs,
        "old8_alloc_cap": old8_alloc_cap,
        "old8_alloc_non_cap": old8_alloc_non_cap,
        "old8_alloc_ok": old8_alloc_ok,
    }
    return expected, picks, rem_c, trace


def classify_prefilter_preemption(
    pre_cap_old8: list[tuple],
    e10_items: list[tuple[str, int]],
    unit_ticks: int = 16,
) -> tuple[str, list[tuple[str, int, str, int, int]]]:
    """Classifies non-direct same-day prefilter capacity/hold cases using actual per-unit tick requirements and balance.

    Returns (bucket, matching_pairs) where matching_pairs are (e10_pid, e10_req, old8_pid, old8_req, post_bal):
    - "size4_vs_size5": at least one extra10 item has req == 4*unit_ticks (64) and an old8 pre-filtered
      capacity candidate has req == 5*unit_ticks (80) with 64 <= post_bal < 80.
    - "other_smaller": no size-4-vs-size-5 hit, but at least one extra10 item satisfies
      e10_req <= post_bal < old8_req and e10_req < old8_req (e.g., PR008(80) vs PR001(128) at post_bal=84).
    - "other_prefilter": pre-filtered capacity/hold with no smaller-item preemption pair (e.g., hold-only
      or extra10 item req >= old8 req).
    """
    cap_old8 = [x for x in pre_cap_old8 if x[2] == ["capacity"] and x[3] < x[4]]
    s45_hits: list[tuple[str, int, str, int, int]] = []
    other_hits: list[tuple[str, int, str, int, int]] = []
    sz4 = 4 * unit_ticks
    sz5 = 5 * unit_ticks
    for e_pid, e_req in e10_items:
        for o_pid, _o_dest, _o_rsn, post_bal, o_req in cap_old8:
            if e_req < o_req and e_req <= post_bal < o_req:
                tup = (e_pid, e_req, o_pid, o_req, post_bal)
                if e_req == sz4 and o_req == sz5:
                    s45_hits.append(tup)
                else:
                    other_hits.append(tup)
    if s45_hits:
        return "size4_vs_size5", s45_hits
    if other_hits:
        return "other_smaller", other_hits
    return "other_prefilter", []


def replay_origin_goods(
    h: dict,
    rows: list[dict],
    allowed: set[str],
    label: str,
    factor: int = 4,
    unit_ticks: int = 16,
) -> dict:
    """5d-2-equivalent full replay for E8/E18 (dispatch mode): relays, candidate ranking, 2-pass allocation, exact origin_ticks, and R1-1 crowding evidence."""
    from gom_c02c_mr5b2e1a5a_infra_audit import eq, rate, sizes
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
    added_by_edge = {k: factor * v for k, v in rate.items()}
    cap_by_edge = {k: max(160, 7 * added_by_edge[k]) for k in rate}

    # Per-(edge, origin) R1-1 / R2-1 crowding telemetry
    eo_r1: dict[tuple[str, str], Counter] = defaultdict(Counter)
    eo_direct_samples: dict[tuple[str, str], list[str]] = defaultdict(list)
    eo_preempt_samples: dict[tuple[str, str], list[str]] = defaultdict(list)
    eo_other_preempt_samples: dict[tuple[str, str], list[str]] = defaultdict(list)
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
        for k in rate:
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

        # 1) Waiting relays resumption (7-day preservation + blockade freeze)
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

        # 2) Full candidate generation, ranking, and 2-pass allocation
        book = prev["book"]
        reset = resets(prev)
        left: dict[str, int] = {}
        sellers: dict[str, list[str]] = defaultdict(list)
        buyers: list[str] = []
        cash: dict[tuple[str, str], float] = {}
        skipped: Counter = Counter()
        for key, (_, qty, _price, _issued) in book.items():
            city, purpose, pid, side = key.split("/")
            if pid not in allowed:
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

        # Record R1-1 / R2-1 exact same-day crowding vs size-4-vs-5 vs other smaller-item preemption vs next-day carryover
        e10_alloc = matched_trace["e10_alloc"]
        e10_ship_pids = matched_trace["e10_ship_pids"]
        e10_ship_unit_reqs = matched_trace["e10_ship_unit_reqs"]
        old8_alloc_cap = matched_trace["old8_alloc_cap"]
        old8_alloc_non_cap = matched_trace["old8_alloc_non_cap"]
        all_o_keys = (
            set(old8_prefilter.keys()) | set(old8_alloc_cap.keys())
            | set(old8_alloc_non_cap.keys()) | set(e10_alloc.keys()) | set(extra10_resume_ticks.keys())
        )
        # First, evaluate single-step next-day counterfactual impact for keys flagged on day-1
        for okey, w in list(carry_watch.items()):
            if w["day"] != day - 1:
                continue
            e_id, src_city = okey.split("|", 1)
            ek = (e_id, src_city)
            if e_id in blocked:
                continue
            cf_post_bal = min(cap_by_edge[e_id], w["cf_prev_closing"] + added_by_edge[e_id])
            # Check old8 capacity-blocked candidates on `day` (prefilter capacity or alloc capacity)
            cap_blocked_reqs = [
                (x[0], x[3], x[4]) for x in old8_prefilter[okey] if x[2] == ["capacity"]
            ] + [
                (x[2], x[4], x[5]) for x in old8_alloc_cap[okey]
            ]
            if any(actual_bal < o_req <= cf_post_bal for _opid, actual_bal, o_req in cap_blocked_reqs):
                eo_r1[ek]["carryover_nextday_old8_blocked_days"] += 1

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
                            eo_preempt_samples[ek].append(
                                f"d{day}({ep}:{er}t<old8:{op}:{oreq}t,post_bal={pbal})"
                            )
                        next_carry_watch[okey] = {"day": day, "bucket": bucket, "e10_day": e10_day}
                    elif bucket == "other_smaller":
                        eo_r1[ek]["other_smaller_preempt_prefilter_days"] += 1
                        if len(eo_other_preempt_samples[ek]) < 3:
                            ep, er, op, oreq, pbal = hits[0]
                            eo_other_preempt_samples[ek].append(
                                f"d{day}({ep}:{er}t<old8:{op}:{oreq}t,post_bal={pbal})"
                            )
                        next_carry_watch[okey] = {"day": day, "bucket": bucket, "e10_day": e10_day}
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

        # 3) Apply initial shipments & verify dispatch spend matches 2-pass allocation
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

        # 4) Independent origin_ticks verification (exact 5 fields + strict types + monotonic materialized keys + blockade freeze)
        prev_closing = verify_origin_ticks_ledger(
            oticks, blocked, used_by_key, old_key_bal, old_unused,
            key_bal, prev_closing, added_by_edge, cap_by_edge, day, label,
        )

        # Populate counterfactual closing (without today's extra10 spend, clamped to cap) for single-step next-day check
        for okey, w in next_carry_watch.items():
            e_id = okey.split("|", 1)[0]
            w["cf_prev_closing"] = min(cap_by_edge[e_id], prev_closing[okey] + w["e10_day"])
        carry_watch = next_carry_watch

        # 5) Advance pending cargo through edges / final delivery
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
        "eo_other_preempt_samples": eo_other_preempt_samples,
    }


def _check_mandatory_daily_types(row: dict, line_no: int) -> None:
    day = row.get("day")
    for k in MANDATORY_DAILY_DICTS:
        _check(k in row and isinstance(row[k], dict), f"line {line_no} day {day}: missing or non-dict mandatory field '{k}'")
    for k in MANDATORY_DAILY_LISTS:
        _check(k in row and isinstance(row[k], list), f"line {line_no} day {day}: missing or non-list mandatory field '{k}'")
    _check(row.get("capacity_unit") == "16ticks", f"line {line_no} day {day}: capacity_unit != 16ticks")
    _check(row.get("payment_mode") == "dispatch", f"line {line_no} day {day}: payment_mode != dispatch")


def audit_goods_trace(
    rows: list[dict],
    goods_mode: str,
    expected_csv_sha: str | None = None,
    check_ticks: bool = False,
) -> dict:
    """Runs 5d-3 dispatch audit plus strict goods-set membership and mandatory origin_ticks check."""
    _check(__debug__, "Assertions required")
    _check(goods_mode in ("goods8", "goods18"), f"bad goods_mode: {goods_mode}")
    allowed = set(EXPECTED_8 if goods_mode == "goods8" else EXPECTED_18)
    expected_ids = EXPECTED_8 if goods_mode == "goods8" else EXPECTED_18

    init = rows[0]
    _check(init.get("goods_mode", "goods8") == goods_mode, f"init goods_mode mismatch: {init.get('goods_mode')} != {goods_mode}")
    if goods_mode == "goods18":
        _check(init.get("goods_ids") == expected_ids, f"init goods_ids mismatch: {init.get('goods_ids')}")
        if expected_csv_sha is not None:
            _check(init.get("goods_csv_sha256") == expected_csv_sha, "init goods_csv_sha256 mismatch")

    prev_ot: dict[str, int] = {}
    for line_no, r in enumerate(rows[1:], start=2):
        day = r.get("day")
        for j in (r.get("shipment") or {}).get("jobs", []):
            _check(j["pid"] in allowed, f"line {line_no} day {day}: out-of-scope shipment pid={j['pid']} for {goods_mode}")
        for j in (r.get("bg") or {}).values():
            _check(j["pid"] in allowed, f"line {line_no} day {day}: out-of-scope bg pid={j['pid']} for {goods_mode}")
        for j in (r.get("received") or {}).get("jobs", []):
            _check(j["pid"] in allowed, f"line {line_no} day {day}: out-of-scope received pid={j['pid']} for {goods_mode}")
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
                _check(cl >= 0 and pv + ad - ov - us == cl, f"line {line_no} day {day} {okey}: bad ticks {rec}")
                if okey in prev_ot:
                    _check(pv == prev_ot[okey], f"line {line_no} day {day} {okey}: prev != prior closing")
                if okey.split("|", 1)[0] in blocked:
                    _check(ad == 0 and ov == 0 and us == 0 and cl == pv, f"line {line_no} day {day} {okey}: blockade mutated")
                if okey in shipped_ticks:
                    _check(us >= shipped_ticks[okey], f"line {line_no} day {day} {okey}: used < shipped_ticks")
                prev_ot[okey] = cl

    res = audit_trace(rows, "dispatch")
    out = {k: v for k, v in res.items() if k not in ("daily_escrow", "jobs", "paid_goods")}
    out["goods_mode"] = goods_mode
    return out


def audit_full_goods_file(
    jsonl_path: Path,
    log_path: Path,
    goods_mode: str,
    label: str,
    expected_updates: int = EXPECTED_60D_UPDATES,
) -> dict:
    """Strict full-period E8/E18 audit: 60d continuity + 5d-2 full replay + mandatory ledgers + goods set + 58 accounts + physical stock."""
    _check(__debug__, "Assertions required")
    _check(goods_mode in ("goods8", "goods18"), f"bad goods_mode: {goods_mode}")
    prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
    csv_name = "infra_goods.csv" if goods_mode == "goods8" else "infra_goods_18.csv"
    exp_ids = EXPECTED_8 if goods_mode == "goods8" else EXPECTED_18
    allowed = set(exp_ids)
    csv_sha = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr" / csv_name, exp_ids, prods_csv)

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
    _check("launch" in h["initial"] and isinstance(h["initial"]["launch"].get("queue"), dict), "missing initial.launch.queue")
    q = h["initial"]["launch"]["queue"]
    for k, v in [
        ("mode", "i7"), ("factor", 4), ("preserve", True), ("threshold", 7),
        ("capacity_unit", "16ticks"), ("origin_mode", True), ("payment_mode", "dispatch"),
    ]:
        _check(q.get(k) == v, f"queue setting mismatch {k}: {q.get(k)} != {v}")
    if goods_mode == "goods18":
        _check(q.get("goods_mode") == "goods18", f"missing goods_mode=goods18 in launch.queue: {q}")
        _check(q.get("goods_ids") == EXPECTED_18, "launch.queue goods_ids mismatch")
        _check(q.get("goods_csv") == "res://data/economy_v1/mr/infra_goods_18.csv", "launch.queue goods_csv mismatch")
        _check(q.get("goods_csv_sha256") == csv_sha, "launch.queue goods_csv_sha256 mismatch")
    else:
        _check(q.get("goods_mode", "goods8") == "goods8", f"unexpected goods_mode in E8 launch.queue: {q}")

    from gom_c02c_mr5b2e1a5a_infra_audit import route as calc_route, sizes as item_sizes
    for line_no, r in enumerate(rows, start=2):
        _check_mandatory_daily_types(r, line_no)
        day = r["day"]
        for j in r["shipment"]["jobs"]:
            _check(j["pid"] in allowed, f"day {day} job {j['job_id']}: out-of-scope shipment pid={j['pid']} for {goods_mode}")
            p = calc_route(j["src"], j["dest"])
            _check(all(j["path"][k] == v for k, v in p.items()), f"day {day} job {j['job_id']}: route mismatch")
            _check(j["size"] == item_sizes[j["pid"]], f"day {day} job {j['job_id']}: size mismatch")
            _close(float(j["fee"]), 0.05 * j["size"] * math.sqrt(p["days"]), f"day {day} job {j['job_id']} fee")
            _check(float(j["ask"]) + float(j["fee"]) <= float(j["bid"]) + 1e-8, f"day {day} job {j['job_id']}: ask+fee>bid")
            payer = tuple(j["payer"][:2])
            expected_payer = ("city_public" if j["purpose"] == "public" else "city_private", j["dest"])
            _check(payer == expected_payer, f"day {day} job {j['job_id']}: payer mismatch")
        for j in r["bg"].values():
            _check(j["pid"] in allowed, f"day {day} bg {j['job_id']}: out-of-scope pid={j['pid']}")
            p = j["path"]
            _close(float(j["freight"]), float(j["fee"]) * (p["days"] - j["elapsed"]) / p["days"],
                   f"day {day} bg {j['job_id']} remaining freight", tol=1e-7)
        for j in r["received"]["jobs"]:
            _check(j["pid"] in allowed, f"day {day} recv {j['job_id']}: out-of-scope pid={j['pid']}")

    # Full 5d-2-equivalent candidate ranking, 2-pass allocation, relay+ship ticks, and origin_ticks ledger replay (R1-3)
    replay_info = replay_origin_goods(h, rows, allowed, label, factor=4, unit_ticks=16)

    # Full 58-account + physical stock + exact receipts + dispatch zero-escrow audit (5d-3 R1)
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
        "goods_mode": goods_mode,
        "target_code_sha": meta.get("target_code_sha", "unknown"),
        "csv_sha256": csv_sha,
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
    print(f"5e FULL AUDIT PASS {label} mode={goods_mode} shipped={summary['shipped']} delivered={summary['delivered']} open={summary['open_end']} ship_t={summary['ship_ticks_verified']} res_t={summary['resumed_ticks_verified']} mat_k={summary['materialized_keys_verified']} rounded={summary['rounded_tie_days']} sha={sha[:16]}")
    return {"summary": summary, "header": h, "rows": rows, "footer": ft, "res": res, "replay": replay_info}


def compare_e8_e18(e8_jsonl: Path, e8_log: Path, e18_jsonl: Path, e18_log: Path, out_prefix: Path) -> None:
    """Audits reused E8 (#113 B) and new E18 (goods18) over 60d and writes all R1 comparison/contention/iron-constraint/product/NPC/perf CSVs."""
    _check(__debug__, "Assertions required")
    aud8 = audit_full_goods_file(e8_jsonl, e8_log, "goods8", "E8_goods8_reused", expected_updates=EXPECTED_60D_UPDATES)
    aud18 = audit_full_goods_file(e18_jsonl, e18_log, "goods18", "E18_goods18", expected_updates=EXPECTED_60D_UPDATES)

    from gom_c02c_mr5b2e1a5a_infra_report import daily as base_daily
    from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
        C, COAL, IRON, P, WINDOWS, actors, daily as macro_daily, fill,
        industry, limits, opportunities, ratios, streak, total,
    )
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import NPC_ROLES

    first_diff = None
    for ra, rb in zip(aud8["rows"], aud18["rows"]):
        if ra["digest"] != rb["digest"]:
            first_diff = {
                "day": ra["day"],
                "e8_sent": len(ra["shipment"]["jobs"]),
                "e18_sent": len(rb["shipment"]["jobs"]),
                "e8_digest": ra["digest"],
                "e18_digest": rb["digest"],
            }
            break

    comp_rows: list[dict] = []
    prod_rows: list[dict] = []
    city_rows: list[dict] = []
    npc_rows: list[dict] = []
    perf_rows: list[dict] = []
    iron_rows: list[dict] = []

    eo_stats: dict[str, dict[tuple[str, str], dict]] = {"E8": defaultdict(lambda: defaultdict(int)), "E18": defaultdict(lambda: defaultdict(int))}
    eo_daily: dict[str, dict[tuple[str, str, int], dict]] = {"E8": defaultdict(lambda: defaultdict(int)), "E18": defaultdict(lambda: defaultdict(int))}

    for short_lbl, label, aud in [("E8", "E8_goods8", aud8), ("E18", "E18_goods18", aud18)]:
        h = aud["header"]
        rows = aud["rows"]
        gmode = aud["summary"]["goods_mode"]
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

            # R1-2: RE0016:IRON:1 and RE0016:TIN:1 daily constraints, outputs, consumption, and arrivals by channel
            recipes = r["detail"]["industry"]["recipes"]
            iron_rec = recipes["RE0016:IRON:1"]
            _ifrac, ibind = limits(iron_rec["inputs"])
            ibkey = "+".join(sorted(ibind)) if ibind else "unconstrained"
            tin_rec = recipes.get("RE0016:TIN:1", {})
            _tfrac, tbind = limits(tin_rec["inputs"]) if tin_rec else (1.0, [])
            tbkey = "+".join(sorted(tbind)) if tbind else "unconstrained"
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
                "tin_unconstrained": int(tbkey == "unconstrained"),
                "tin_pr019_only": int(tbkey == "PR019"),
                "tin_coal_only": int(tbkey == "PR053"),
                "tin_both_bound": int(tbkey == "PR019+PR053"),
                "tin_output": float(tin_rec.get("output", 0.0)),
                "tin_coal_used": float(tin_rec.get("inputs", {}).get(COAL, {}).get("used", 0.0)),
                "tin_pr019_used": float(tin_rec.get("inputs", {}).get("PR019", {}).get("used", 0.0)),
            })

            m_buy_pids = {k.split("/")[2] for k in (r.get("morning") or {}).get("book", {}) if k.endswith("/buy")}
            p_sent: Counter = Counter()
            p_arr: Counter = Counter()
            p_open: Counter = Counter()
            p_wait: Counter = Counter()
            p_ticks: Counter = Counter()
            p_goods: Counter = Counter()
            p_fee: Counter = Counter()
            for j in r["shipment"]["jobs"]:
                pid = j["pid"]
                tk = 16 * int(j["size"])
                p_sent[pid] += 1
                p_ticks[pid] += tk
                p_goods[pid] += float(j["goods"])
                p_fee[pid] += float(j["fee"])
                ek = (j["path"]["edges"][0], j["src"])
                grp = "old8" if pid in OLD8_SET else "extra10"
                eo_stats[short_lbl][ek][f"{grp}_sent"] += 1
                eo_stats[short_lbl][ek][f"{grp}_ticks"] += tk
                eo_daily[short_lbl][(ek[0], ek[1], d)][f"{grp}_sent"] += 1
                eo_daily[short_lbl][(ek[0], ek[1], d)][f"{grp}_ticks"] += tk
            for j in r["received"]["jobs"]:
                p_arr[j["pid"]] += 1
            for j in r["bg"].values():
                pid = j["pid"]
                p_open[pid] += 1
                if j["state"] == "waiting":
                    p_wait[pid] += 1
                    ek = (j["path"]["edges"][j["index"]], j["src"])
                    grp = "old8" if pid in OLD8_SET else "extra10"
                    eo_daily[short_lbl][(ek[0], ek[1], d)][f"{grp}_waiting"] += 1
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
                eo_stats[short_lbl][(edge_id, orig_c)]["overflow"] += int(rec["overflow"])
                eo_daily[short_lbl][(edge_id, orig_c, d)]["closing"] = int(rec["closing"])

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
            t_d = base_daily(gmode, r)
            sk = r["shipment"].get("skipped") or {}
            c_sent, c_iron_sent = count_coal_14_16(r["shipment"]["jobs"], COAL, IRON)
            c_arr, c_iron_arr = count_coal_14_16(r["received"]["jobs"], COAL, IRON)
            old8_s = sum(p_sent[p] for p in EXPECTED_8)
            ext10_s = sum(p_sent[p] for p in EXTRA_10)
            old8_a = sum(p_arr[p] for p in EXPECTED_8)
            ext10_a = sum(p_arr[p] for p in EXTRA_10)
            old8_o = sum(p_open[p] for p in EXPECTED_8)
            ext10_o = sum(p_open[p] for p in EXTRA_10)
            day_rec.update({
                "sent": len(r["shipment"]["jobs"]),
                "arrived": len(r["received"]["jobs"]),
                "pending": len(r["bg"]),
                "waiting": sum(p_wait.values()),
                "old8_sent": old8_s, "old8_arr": old8_a, "old8_open": old8_o,
                "old8_ticks": sum(p_ticks[p] for p in EXPECTED_8),
                "old8_wait": sum(p_wait[p] for p in EXPECTED_8),
                "extra10_sent": ext10_s, "extra10_arr": ext10_a, "extra10_open": ext10_o,
                "extra10_ticks": sum(p_ticks[p] for p in EXTRA_10),
                "extra10_wait": sum(p_wait[p] for p in EXTRA_10),
                "delayed": len(r["shipment"].get("delayed") or {}),
                "resumed": len(r["shipment"].get("resumed") or []),
                "oldest_wait": max((d - int(j.get("wait_since", d)) for j in r["bg"].values() if j["state"] == "waiting"), default=0),
                "pending20": sum(1 for j in r["bg"].values() if d - int(j["departure_day"]) >= 20),
                "skipped_funds": int(sk.get("funds", 0)),
                "skipped_capacity": int(sk.get("capacity", 0)),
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
                "coal_14_16_sent": c_sent,
                "coal_14_16_iron_sent": c_iron_sent,
                "coal_14_16_arr": c_arr,
                "coal_14_16_iron_arr": c_iron_arr,
            })
            _check(old8_s + ext10_s == day_rec["sent"], f"day {d} split sent mismatch")
            _check(old8_a + ext10_a == day_rec["arrived"], f"day {d} split arr mismatch")
            _check(old8_o + ext10_o == day_rec["pending"], f"day {d} split open mismatch")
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
            _check(old8_os + sum(x["old8_sent"] for x in w_days) - sum(x["old8_arr"] for x in w_days) == w_days[-1]["old8_open"], "old8 balance")
            _check(ext10_os + sum(x["extra10_sent"] for x in w_days) - sum(x["extra10_arr"] for x in w_days) == w_days[-1]["extra10_open"], "extra10 balance")

            # R1-2 window aggregation
            ir_sl = iron_daily[sl]
            i_des = sum(x["iron_desired"] for x in ir_sl)
            i_out = sum(x["iron_output"] for x in ir_sl)
            iron_rows.append({
                "label": label, "goods_mode": gmode, "lo": lo, "hi": hi,
                "unconstrained_days": sum(x["unconstrained"] for x in ir_sl),
                "iron_ore_only_days": sum(x["iron_ore_only"] for x in ir_sl),
                "coal_only_days": sum(x["coal_only"] for x in ir_sl),
                "both_bound_days": sum(x["both_bound"] for x in ir_sl),
                "other_bound_days": sum(x["other_bound"] for x in ir_sl),
                "iron_desired": round(i_des, 6),
                "iron_actual_output": round(i_out, 6),
                "iron_output_pct": round(100.0 * i_out / i_des, 4) if i_des > 0 else "NA",
                "iron_pr052_desired": round(sum(x["iron_pr052_desired"] for x in ir_sl), 6),
                "iron_pr052_used": round(sum(x["iron_pr052_used"] for x in ir_sl), 6),
                "iron_pr053_desired": round(sum(x["iron_pr053_desired"] for x in ir_sl), 6),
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
                "tin_unconstrained_days": sum(x["tin_unconstrained"] for x in ir_sl),
                "tin_pr019_only_days": sum(x["tin_pr019_only"] for x in ir_sl),
                "tin_coal_only_days": sum(x["tin_coal_only"] for x in ir_sl),
                "tin_both_bound_days": sum(x["tin_both_bound"] for x in ir_sl),
                "tin_actual_output": round(sum(x["tin_output"] for x in ir_sl), 6),
                "tin_coal_used": round(sum(x["tin_coal_used"] for x in ir_sl), 6),
                "tin_pr019_used": round(sum(x["tin_pr019_used"] for x in ir_sl), 6),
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
                "label": label, "goods_mode": gmode, "lo": lo, "hi": hi,
                "open_start": open_start, "sent": sent_sum, "arrived": arr_sum, "open_end": open_end,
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
                "net_prod_pct": round(rat["net_pct"], 4), "coal_only_days": data.get("coal_only", 0),
                "iron_actual_output": round(i_out, 6),
                "iron_ore_only_days": sum(x["iron_ore_only"] for x in ir_sl),
                "iron_both_bound_days": sum(x["both_bound"] for x in ir_sl),
                "coal_14_16_sent": sum(x["coal_14_16_sent"] for x in w_days),
                "coal_14_16_iron_sent": sum(x["coal_14_16_iron_sent"] for x in w_days),
                "coal_14_16_arr": sum(x["coal_14_16_arr"] for x in w_days),
                "coal_14_16_iron_arr": sum(x["coal_14_16_iron_arr"] for x in w_days),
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
                "label": label, "goods_mode": gmode, "lo": lo, "hi": hi,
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
                note = "excluded_in_E8" if (gmode == "goods8" and grp == "extra10") else "eligible"
                prod_rows.append({
                    "label": label, "goods_mode": gmode, "lo": lo, "hi": hi,
                    "group": grp, "pid": pid, "status": note,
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
                    "label": label, "goods_mode": gmode, "lo": lo, "hi": hi, "city": c,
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
                    "label": label, "goods_mode": gmode, "lo": lo, "hi": hi, "actor": a_id,
                    "role": NPC_ROLES.get(a_id, "unknown"),
                    "cash_change": round(x["cash_change"], 4),
                    "carrier_completed_profit": round(sum(carrier_profit_day[a_id][sl]), 4),
                    "relay_completed_profit": round(sum(relay_profit_day[a_id][sl]), 4),
                    "empty_days": x["empty"],
                    "loaded_days": x["mixed"] + x["bulk"] + x["other"],
                })

    # R1-1 / R2-1: Separate contention candidates, confirmed same-day direct crowding, strict size-4-vs-size-5 preemption,
    # other smaller-item preemption, other prefilter cases, and single-step next-day carryover blocks
    e18_r1 = aud18["replay"]["eo_r1"]
    e18_dir_samples = aud18["replay"]["eo_direct_samples"]
    e18_pre_samples = aud18["replay"]["eo_preempt_samples"]
    e18_oth_samples = aud18["replay"]["eo_other_preempt_samples"]
    all_eks = sorted(set(eo_stats["E8"].keys()) | set(eo_stats["E18"].keys()) | set(e18_r1.keys()))
    contention_rows: list[dict] = []
    for ek in all_eks:
        s8 = eo_stats["E8"][ek]
        s18 = eo_stats["E18"][ek]
        d_old8 = s18["old8_sent"] - s8["old8_sent"]
        cand_days = sum(
            1 for d in range(120, 180)
            if eo_daily["E18"][(ek[0], ek[1], d)]["extra10_ticks"] > 0
            and (
                eo_daily["E18"][(ek[0], ek[1], d)]["old8_waiting"] > 0
                or eo_daily["E18"][(ek[0], ek[1], d)]["old8_sent"] < eo_daily["E8"][(ek[0], ek[1], d)]["old8_sent"]
            )
        )
        r1 = e18_r1[ek]
        contention_rows.append({
            "edge": ek[0], "origin": ek[1],
            "e8_old8_sent": s8["old8_sent"], "e18_old8_sent": s18["old8_sent"], "delta_old8_sent": d_old8,
            "e18_extra10_sent": s18["extra10_sent"],
            "e8_old8_ticks": s8["old8_ticks"], "e18_old8_ticks": s18["old8_ticks"],
            "e18_extra10_ticks": s18["extra10_ticks"],
            "e8_overflow": s8["overflow"], "e18_overflow": s18["overflow"],
            "contention_candidate_days": cand_days,
            "e18_e10_active_days": r1["e10_active_days"],
            "confirmed_same_day_direct_days": r1["confirmed_same_day_direct_days"],
            "size4_preempt_prefilter_days": r1["size4_preempt_prefilter_days"],
            "other_smaller_preempt_prefilter_days": r1["other_smaller_preempt_prefilter_days"],
            "e10_active_old8_prefilter_other_days": r1["e10_active_old8_prefilter_other_days"],
            "e10_active_no_old8_cap_loss_days": r1["e10_active_no_old8_cap_loss_days"],
            "carryover_nextday_old8_blocked_days": r1["carryover_nextday_old8_blocked_days"],
            "old8_cap_blocked_no_e10_today_days": r1["old8_cap_blocked_no_e10_today_days"],
            "old8_non_cap_reject_days": r1["old8_non_cap_reject_days"],
            "confirmed_direct_samples": "; ".join(e18_dir_samples[ek]),
            "size4_preempt_samples": "; ".join(e18_pre_samples[ek]),
            "other_smaller_preempt_samples": "; ".join(e18_oth_samples[ek]),
        })
    contention_rows.sort(key=lambda r: (r["delta_old8_sent"], -r["confirmed_same_day_direct_days"], r["edge"], r["origin"]))

    _save_csv(Path(f"{out_prefix}comparison.csv"), comp_rows)
    _save_csv(Path(f"{out_prefix}products.csv"), prod_rows)
    _save_csv(Path(f"{out_prefix}contention.csv"), contention_rows)
    _save_csv(Path(f"{out_prefix}iron_constraint.csv"), iron_rows)
    _save_csv(Path(f"{out_prefix}cities.csv"), city_rows)
    _save_csv(Path(f"{out_prefix}npc.csv"), npc_rows)
    _save_csv(Path(f"{out_prefix}perf.csv"), perf_rows)
    Path(f"{out_prefix}audit_summary.json").write_text(
        json.dumps({"E8": aud8["summary"], "E18": aud18["summary"], "first_diff": first_diff}, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print("5e COMPARE DONE", json.dumps({"E8": aud8["summary"], "E18": aud18["summary"], "first_diff": first_diff}, ensure_ascii=False))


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
    """Compares first n updates of E18 (60d) against E18_quiet (8d) and E18_light (8d)."""
    _check(__debug__, "Assertions required")
    with base_jsonl.open(encoding="utf-8") as fb, quiet_jsonl.open(encoding="utf-8") as fq, light_jsonl.open(encoding="utf-8") as fl:
        hb = json.loads(fb.readline())
        hq = json.loads(fq.readline())
        hl = json.loads(fl.readline())
        _check(hb == hq, "header mismatch E18 vs E18_quiet")
        _check(hb["initial"] == hl["initial"], "initial header mismatch E18 vs E18_light")
        for i in range(1, n + 1):
            rb = json.loads(fb.readline())
            rq = json.loads(fq.readline())
            rl = json.loads(fl.readline())
            ub = _strip_for_parity(rb, False, False)
            uq = _strip_for_parity(rq, False, False)
            _check(ub == uq, f"day {rb['day']} mismatch E18 vs E18_quiet: {[k for k in set(ub)|set(uq) if ub.get(k)!=uq.get(k)]}")
            ubl = _strip_for_parity(rb, True, False)
            url = _strip_for_parity(rl, True, False)
            _check(ubl == url, f"day {rb['day']} mismatch E18 vs E18_light: {[k for k in set(ubl)|set(url) if ubl.get(k)!=url.get(k)]}")
        fq_ft = json.loads(fq.readline())
        fl_ft = json.loads(fl.readline())
        _check(fq_ft == {"complete": True, "day": 119 + n, "rng": EXPECTED_RNG}, f"bad E18_quiet footer: {fq_ft}")
        _check(fl_ft == {"complete": True, "day": 119 + n, "rng": EXPECTED_RNG}, f"bad E18_light footer: {fl_ft}")
        _check(fq.readline() == "", "extra line in E18_quiet")
        _check(fl.readline() == "", "extra line in E18_light")
    print(f"5e PARITY PASS prefix={n} E18[0..{n}] == E18_quiet == E18_light (rng={EXPECTED_RNG})")


def _must_fail(label: str, fn) -> None:
    try:
        fn()
    except AssertionError:
        return
    raise AssertionError(f"5e self-test FAILED to detect fault: {label}")


def run_self_test() -> None:
    _check(__debug__, "Assertions required")
    prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
    sha8 = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr/infra_goods.csv", EXPECTED_8, prods_csv)
    sha18 = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr/infra_goods_18.csv", EXPECTED_18, prods_csv)

    base_init = {
        "initial": True, "day": 119, "payment_mode": "dispatch", "queue_mode": "i7",
        "goods_mode": "goods18", "goods_ids": EXPECTED_18, "goods_csv_sha256": sha18,
        "funds": {"player": 0.0, "private": {"RE0001": 50.0, "RE0002": 100.0, "RE0003": 25.0}, "public": {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0}, "fleet": []},
        "bg": {},
    }
    job = {
        "job_id": 1, "src": "RE0001", "dest": "RE0002", "pid": "PR074", "size": 6,
        "path": {"edges": ["RT01"], "days": 2, "cities": ["RE0001", "RE0002"], "lengths": [2]},
        "ask": 10.0, "goods": 10.0, "fee": 2.0, "freight": 2.0,
        "reserved_goods": 0.0, "payment_mode": "dispatch", "eta": 121,
        "payer": ["city_private", "RE0002", ""],
    }
    ship_row = {
        "day": 120,
        "funds": {"player": 0.0, "private": {"RE0001": 60.0, "RE0002": 88.0, "RE0003": 25.0}, "public": {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0}, "fleet": []},
        "bg": {"1": dict(job)},
        "receipts": {"1": {"id": 1}},
        "shipment": {"day": 119, "payment_mode": "dispatch", "jobs": [dict(job)]},
        "received": {"day": 120, "edges": [], "jobs": []},
        "contracts": {},
        "blocked_edges": [],
        "origin_ticks": {"RT01|RE0001": {"prev": 160, "added": 0, "overflow": 0, "used": 96, "closing": 64}},
    }
    del_row = {
        "day": 121,
        "funds": {"player": 0.0, "private": {"RE0001": 61.0, "RE0002": 89.0, "RE0003": 25.0}, "public": {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0}, "fleet": []},
        "bg": {},
        "receipts": {},
        "shipment": {"day": 120, "payment_mode": "dispatch", "jobs": []},
        "received": {"day": 121, "edges": [[1, "RT01", "RE0001", "RE0002", 1.0, 1.0]], "jobs": [dict(job, freight=0.0)]},
        "contracts": {},
        "blocked_edges": [],
        "origin_ticks": {"RT01|RE0001": {"prev": 64, "added": 20, "overflow": 0, "used": 0, "closing": 84}},
    }
    ok = audit_goods_trace([base_init, ship_row, del_row], "goods18", sha18, check_ticks=True)
    _check(ok["shipped"] == 1 and ok["goods_escrow_end"] == 0.0, "normal goods18 failed")

    # Faults 1-2: out-of-scope products
    g8_init = dict(base_init, goods_mode="goods8")
    g8_init.pop("goods_ids"); g8_init.pop("goods_csv_sha256")
    _must_fail("PR074 shipped under goods8", lambda: audit_goods_trace([g8_init, ship_row, del_row], "goods8"))
    bad_pid = json.loads(json.dumps(ship_row))
    bad_pid["shipment"]["jobs"][0]["pid"] = "PR002"
    _must_fail("out-of-scope PR002 under goods18", lambda: audit_goods_trace([base_init, bad_pid, del_row], "goods18", sha18))

    # Fault 3: wrong recipient (total cash conserved = 175.0)
    wr_ship = json.loads(json.dumps(ship_row))
    wr_ship["funds"]["private"]["RE0001"] = 50.0
    wr_ship["funds"]["private"]["RE0003"] = 35.0
    wr_del = json.loads(json.dumps(del_row))
    wr_del["funds"]["private"]["RE0001"] = 51.0
    wr_del["funds"]["private"]["RE0003"] = 35.0
    _must_fail("wrong recipient (total cash conserved)", lambda: audit_goods_trace([base_init, wr_ship, wr_del], "goods18", sha18))

    # Fault 4: capacity overflow (closing < 0)
    ovf_ship = json.loads(json.dumps(ship_row))
    ovf_ship["origin_ticks"]["RT01|RE0001"]["closing"] = -16
    _must_fail("capacity overflow", lambda: audit_goods_trace([base_init, ovf_ship, del_row], "goods18", sha18, check_ticks=True))

    # Faults 5-8: mandatory origin_ticks / blocked_edges missing/null
    no_ot = json.loads(json.dumps(ship_row)); no_ot.pop("origin_ticks")
    _must_fail("missing origin_ticks key", lambda: audit_goods_trace([base_init, no_ot, del_row], "goods18", sha18, check_ticks=True))
    null_ot = json.loads(json.dumps(ship_row)); null_ot["origin_ticks"] = None
    _must_fail("null origin_ticks", lambda: audit_goods_trace([base_init, null_ot, del_row], "goods18", sha18, check_ticks=True))
    no_be = json.loads(json.dumps(ship_row)); no_be.pop("blocked_edges")
    _must_fail("missing blocked_edges key", lambda: audit_goods_trace([base_init, no_be, del_row], "goods18", sha18, check_ticks=True))
    miss_key = json.loads(json.dumps(ship_row)); miss_key["origin_ticks"] = {}
    _must_fail("missing shipped key in origin_ticks", lambda: audit_goods_trace([base_init, miss_key, del_row], "goods18", sha18, check_ticks=True))

    # Faults 9-12: 5d-3 R1-2 day sequence integrity
    ok_rows = [{"day": d} for d in range(120, 180)]
    ok_ft = {"complete": True, "day": 179, "rng": EXPECTED_RNG}
    validate_day_sequence(ok_rows, 119, EXPECTED_60D_UPDATES, ok_ft)
    _must_fail("shortened 59d", lambda: validate_day_sequence(ok_rows[:-1], 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("gap 60d shifted", lambda: validate_day_sequence([r for r in ok_rows if r["day"] != 150] + [{"day": 180}], 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("dup 60d drop 179", lambda: validate_day_sequence(ok_rows[:31] + [{"day": 150}] + ok_rows[31:-1], 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("extra 61d", lambda: validate_day_sequence(ok_rows + [{"day": 180}], 119, EXPECTED_60D_UPDATES, {"complete": True, "day": 180, "rng": EXPECTED_RNG}))

    # R1-3 Faults 13-19: Independent origin_ticks ledger (relay+ship ticks, dropped materialized key, added, overflow, blockade freeze) + 2-pass allocation rank-swap
    added_m = {"RT01": 40}
    cap_m = {"RT01": 280}
    # Normal day with overflow + ship (80) + relay resume (64) = used 144: prev=260, add=40, ovf=20, used=144, close=136
    ot_ok = {"RT01|RE0001": {"prev": 260, "added": 40, "overflow": 20, "used": 144, "closing": 136}}
    prev_c = verify_origin_ticks_ledger(
        ot_ok, set(), Counter({"RT01|RE0001": 144}),
        {"RT01|RE0001": 260}, Counter({"RT01": 260}), {"RT01|RE0001": 136},
        {"RT01|RE0001": 260}, added_m, cap_m, 125, "selftest",
    )
    _check(prev_c["RT01|RE0001"] == 136, "normal R1-3 ledger failed")

    # Normal blockade freeze day: blocked={"RT01"}, prev=136, add=0, ovf=0, used=0, close=136
    ot_blk_ok = {"RT01|RE0001": {"prev": 136, "added": 0, "overflow": 0, "used": 0, "closing": 136}}
    prev_c2 = verify_origin_ticks_ledger(
        ot_blk_ok, {"RT01"}, Counter(),
        {"RT01|RE0001": 136}, Counter({"RT01": 136}), {"RT01|RE0001": 136},
        prev_c, added_m, cap_m, 126, "selftest",
    )
    _check(prev_c2["RT01|RE0001"] == 136, "normal blockade freeze failed")

    # Fault 13: used misses resumed relay ticks (reports 80 instead of 144)
    ot_miss_relay = {"RT01|RE0001": {"prev": 260, "added": 40, "overflow": 20, "used": 80, "closing": 200}}
    _must_fail("R1-3 missing relay ticks in used", lambda: verify_origin_ticks_ledger(
        ot_miss_relay, set(), Counter({"RT01|RE0001": 144}),
        {"RT01|RE0001": 260}, Counter({"RT01": 260}), {"RT01|RE0001": 136},
        {"RT01|RE0001": 260}, added_m, cap_m, 125, "selftest",
    ))

    # Fault 14: dropped already-materialized key on next day
    _must_fail("R1-3 dropped already-materialized key", lambda: verify_origin_ticks_ledger(
        {}, set(), Counter(),
        {"RT01|RE0001": 136}, Counter({"RT01": 136}), {"RT01|RE0001": 176},
        prev_c, added_m, cap_m, 126, "selftest",
    ))

    # Fault 15: wrong added value (36 instead of 40)
    ot_bad_add = {"RT01|RE0001": {"prev": 260, "added": 36, "overflow": 16, "used": 144, "closing": 136}}
    _must_fail("R1-3 wrong added", lambda: verify_origin_ticks_ledger(
        ot_bad_add, set(), Counter({"RT01|RE0001": 144}),
        {"RT01|RE0001": 260}, Counter({"RT01": 260}), {"RT01|RE0001": 136},
        {"RT01|RE0001": 260}, added_m, cap_m, 125, "selftest",
    ))

    # Fault 16: wrong overflow value (0 instead of 20)
    ot_bad_ovf = {"RT01|RE0001": {"prev": 260, "added": 40, "overflow": 0, "used": 144, "closing": 156}}
    _must_fail("R1-3 wrong overflow", lambda: verify_origin_ticks_ledger(
        ot_bad_ovf, set(), Counter({"RT01|RE0001": 144}),
        {"RT01|RE0001": 260}, Counter({"RT01": 260}), {"RT01|RE0001": 136},
        {"RT01|RE0001": 260}, added_m, cap_m, 125, "selftest",
    ))

    # Fault 17: blockade freeze violated (edge blocked yet added=40)
    ot_bad_blk = {"RT01|RE0001": {"prev": 136, "added": 40, "overflow": 0, "used": 0, "closing": 176}}
    _must_fail("R1-3 blockade freeze violated", lambda: verify_origin_ticks_ledger(
        ot_bad_blk, {"RT01"}, Counter(),
        {"RT01|RE0001": 136}, Counter({"RT01": 136}), {"RT01|RE0001": 136},
        prev_c, added_m, cap_m, 126, "selftest",
    ))

    # Fault 18: R1-3 2-pass allocation rank-swap & R1-1 direct crowding confirmation
    c_e10 = ((-2.0, -1, 2, 10, 20), "RE0002/household/PR008/buy", "RE0001/free/PR008/sell", ("private", "RE0002"), "RT01|RE0001", "RT01", "RE0001", 5, 10.0, "PR008")
    c_old = ((-1.0, -1, 2, 11, 21), "RE0003/household/PR042/buy", "RE0001/free/PR042/sell", ("private", "RE0003"), "RT01|RE0001", "RT01", "RE0001", 5, 10.0, "PR042")
    exp_seq, _pk, _rm, tr = run_two_pass_allocation(
        [c_e10, c_old],
        {c_e10[1]: 1, c_e10[2]: 1, c_old[1]: 1, c_old[2]: 1},
        {("private", "RE0002"): 100.0, ("private", "RE0003"): 100.0},
        {"RT01|RE0001": 96}, 16,
    )
    _check(exp_seq == [(c_e10[1], c_e10[2])], f"2-pass alloc expected PR008 only, got {exp_seq}")
    _check(len(tr["old8_alloc_cap"]["RT01|RE0001"]) == 2, f"R1-1 expected pass1+pass2 records, got {tr['old8_alloc_cap']['RT01|RE0001']}")
    ev_c = tr["old8_alloc_cap"]["RT01|RE0001"][0]
    _check(ev_c[0] == 1 and ev_c[2] == "PR042" and ev_c[4] == 16 and ev_c[5] == 80 and ev_c[6] == 80 and ev_c[4] + ev_c[6] >= ev_c[5], f"bad R1-1 record {ev_c}")
    # Rank-swap tamper check
    _must_fail("R1-3 2-pass rank-swap mismatch", lambda: _check(exp_seq == [(c_old[1], c_old[2])], "rank-swap mismatch"))

    # R2-1 regression: distinguish size-4-vs-size-5 from general smaller-item preemption and non-preemption prefilter
    b1, h1 = classify_prefilter_preemption([("PR001", "RE0001", ["capacity"], 84, 128)], [("PR008", 80)], 16)
    _check(b1 == "other_smaller" and h1 == [("PR008", 80, "PR001", 128, 84)], f"R2-1 PR008 vs PR001 misclassified: {b1} {h1}")
    b2, h2 = classify_prefilter_preemption([("PR003", "RE0001", ["capacity"], 64, 80)], [("PR083", 64)], 16)
    _check(b2 == "size4_vs_size5" and h2 == [("PR083", 64, "PR003", 80, 64)], f"R2-1 PR083 vs PR003 misclassified: {b2} {h2}")
    b3, h3 = classify_prefilter_preemption([("PR042", "RE0001", ["capacity"], 64, 80)], [("PR008", 80)], 16)
    _check(b3 == "other_prefilter" and h3 == [], f"R2-1 equal-size prefilter misclassified: {b3} {h3}")
    b4, h4 = classify_prefilter_preemption([("PR042", "RE0001", ["hold"], 160, 80)], [("PR083", 64)], 16)
    _check(b4 == "other_prefilter" and h4 == [], f"R2-1 hold-only prefilter misclassified: {b4} {h4}")
    # Multi-unit shipment must record per-unit req (64), not total qty*req (128)
    c_e10_2 = ((-2.0, -2, 2, 10, 20), "RE0002/household/PR083/buy", "RE0001/free/PR083/sell", ("private", "RE0002"), "RT01|RE0001", "RT01", "RE0001", 4, 10.0, "PR083")
    _es2, _pk2, _rm2, tr2 = run_two_pass_allocation(
        [c_e10_2], {c_e10_2[1]: 2, c_e10_2[2]: 2}, {("private", "RE0002"): 100.0}, {"RT01|RE0001": 128}, 16,
    )
    _check(tr2["e10_alloc"]["RT01|RE0001"] == 128 and all(rq == 64 for _p, rq in tr2["e10_ship_unit_reqs"]["RT01|RE0001"]),
           f"R2-1 per-unit req corrupted for qty=2: {tr2['e10_ship_unit_reqs']}")

    # R2-2 regression: strict origin_ticks numeric validation before conversion
    # Normal integer-equivalent finite floats are accepted and normalized to int
    ot_flt_ok = {"RT01|RE0001": {"prev": 260.0, "added": 40.0, "overflow": 20.0, "used": 144.0, "closing": 136.0}}
    pc_flt = verify_origin_ticks_ledger(
        ot_flt_ok, set(), Counter({"RT01|RE0001": 144}),
        {"RT01|RE0001": 260}, Counter({"RT01": 260}), {"RT01|RE0001": 136},
        {"RT01|RE0001": 260}, added_m, cap_m, 125, "selftest",
    )
    _check(type(pc_flt["RT01|RE0001"]) is int and pc_flt["RT01|RE0001"] == 136, f"R2-2 float-int norm failed: {pc_flt}")
    _check(_strict_nonneg_int(-0.0, "negzero") == 0, "R2-2 -0.0 failed")

    # Faults 20-29: non-integer, string, bool, negative, NaN, Inf, -Inf, None, oversized float across all 5 fields
    bad_tick_vals = [
        ("fractional_float", 260.5),
        ("string_num", "260"),
        ("bool_true", True),
        ("bool_false", False),
        ("negative_int", -1),
        ("negative_float", -1.0),
        ("nan", float("nan")),
        ("pos_inf", float("inf")),
        ("neg_inf", float("-inf")),
        ("none", None),
        ("oversized_float", 1e20),
    ]
    r22_fault_count = 0
    for fld in ("prev", "added", "overflow", "used", "closing"):
        for bname, bval in bad_tick_vals:
            bad_ot = {"RT01|RE0001": dict(ot_ok["RT01|RE0001"])}
            bad_ot["RT01|RE0001"][fld] = bval
            _must_fail(
                f"R2-2 ledger {fld}={bname}",
                lambda o=bad_ot: verify_origin_ticks_ledger(
                    o, set(), Counter({"RT01|RE0001": 144}),
                    {"RT01|RE0001": 260}, Counter({"RT01": 260}), {"RT01|RE0001": 136},
                    {"RT01|RE0001": 260}, added_m, cap_m, 125, "selftest",
                ),
            )
            r22_fault_count += 1
    for fld, bval in [("prev", 160.5), ("added", "0"), ("overflow", False), ("used", -96), ("closing", float("nan"))]:
        bad_sr = json.loads(json.dumps(ship_row))
        bad_sr["origin_ticks"]["RT01|RE0001"][fld] = bval
        _must_fail(
            f"R2-2 audit_goods_trace {fld}={bval!r}",
            lambda sr=bad_sr: audit_goods_trace([base_init, sr, del_row], "goods18", sha18, check_ticks=True),
        )
        r22_fault_count += 1

    # Fault: python -O rejected
    proc = subprocess.run(
        [sys.executable, "-O", "-B", str(Path(__file__).resolve()), "--self-test"],
        capture_output=True, text=True, check=False,
    )
    _check(proc.returncode != 0 and "Assertions required" in (proc.stderr + proc.stdout), "python -O not rejected")

    print(f"5e CHECK SELF_TEST PASS (csv8={sha8[:16]} csv18={sha18[:16]} + 20 base faults + {r22_fault_count} R2-2 tick-type faults + R2-1 preemption/blockade/crowding/2-pass replay verified)")


def main() -> None:
    if not __debug__:
        raise RuntimeError("Assertions required: do not run with python -O")
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
    elif len(args) in (5, 6) and args[0] == "--audit-full":
        exp_u = int(args[5]) if len(args) == 6 else EXPECTED_60D_UPDATES
        audit_full_goods_file(Path(args[1]), Path(args[2]), args[3], args[4], expected_updates=exp_u)
    elif len(args) == 6 and args[0] == "--compare":
        compare_e8_e18(Path(args[1]), Path(args[2]), Path(args[3]), Path(args[4]), Path(args[5]))
    elif len(args) == 5 and args[0] == "--parity":
        check_parity_prefix(Path(args[1]), Path(args[2]), Path(args[3]), int(args[4]))
    elif len(args) == 2:
        path = Path(args[0])
        gmode = args[1]
        prods_csv = REPO_ROOT / "data/economy_v1/products.csv"
        csv_name = "infra_goods.csv" if gmode == "goods8" else "infra_goods_18.csv"
        exp_ids = EXPECTED_8 if gmode == "goods8" else EXPECTED_18
        sha = verify_goods_csv(REPO_ROOT / "data/economy_v1/mr" / csv_name, exp_ids, prods_csv)
        rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
        print("5e CHECK PASS", audit_goods_trace(rows, gmode, sha if gmode == "goods18" else None))
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
