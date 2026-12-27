"""5e independent auditor: strict mandatory ledgers + 5d-3 R1 58-account/60d audit + 8 vs 18 comparison & contention analysis.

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


def _check_mandatory_origin_ledgers(
    row: dict,
    line_no: int,
    prev_ot: dict[str, int],
    require_full_daily: bool = False,
) -> dict[str, int]:
    """Strictly rejects missing/null/malformed origin_ticks and blocked_edges (never defaults missing to empty)."""
    day = row.get("day")
    if require_full_daily:
        for k in MANDATORY_DAILY_DICTS:
            _check(k in row and isinstance(row[k], dict), f"line {line_no} day {day}: missing or non-dict mandatory field '{k}'")
        for k in MANDATORY_DAILY_LISTS:
            _check(k in row and isinstance(row[k], list), f"line {line_no} day {day}: missing or non-list mandatory field '{k}'")
        _check(row.get("capacity_unit") == "16ticks", f"line {line_no} day {day}: capacity_unit != 16ticks")
        _check(row.get("payment_mode") == "dispatch", f"line {line_no} day {day}: payment_mode != dispatch")
    else:
        _check("origin_ticks" in row and isinstance(row["origin_ticks"], dict), f"line {line_no} day {day}: missing or non-dict origin_ticks")
        _check("blocked_edges" in row and isinstance(row["blocked_edges"], list), f"line {line_no} day {day}: missing or non-list blocked_edges")

    ot: dict = row["origin_ticks"]
    blocked = set(row["blocked_edges"])
    # Every shipped job's first-hop (edge|src) key MUST exist in origin_ticks and consume >= 16*size ticks
    shipped_ticks: Counter = Counter()
    for j in (row.get("shipment") or {}).get("jobs", []):
        edge = j["path"]["edges"][0]
        okey = f"{edge}|{j['src']}"
        _check(edge not in blocked, f"line {line_no} day {day}: shipped on blocked edge {edge}")
        _check(okey in ot, f"line {line_no} day {day}: missing origin_ticks entry for shipped key {okey}")
        shipped_ticks[okey] += 16 * int(j.get("size", 0))

    # Validate tick conservation & continuity across all materialized keys
    next_ot = dict(prev_ot)
    for okey, rec in ot.items():
        _check(isinstance(rec, dict), f"line {line_no} day {day} {okey}: origin_ticks entry not dict")
        for rk in ("prev", "added", "overflow", "used", "closing"):
            _check(rk in rec and rec[rk] is not None and not isinstance(rec[rk], bool),
                   f"line {line_no} day {day} {okey}: missing '{rk}'")
        prev_v = int(rec["prev"])
        added = int(rec["added"])
        ovf = int(rec["overflow"])
        used = int(rec["used"])
        closing = int(rec["closing"])
        _check(closing >= 0, f"line {line_no} day {day} {okey}: negative capacity closing={closing}")
        _check(prev_v + added - ovf - used == closing, f"line {line_no} day {day} {okey}: tick conservation mismatch")
        if okey in prev_ot:
            _check(prev_v == prev_ot[okey], f"line {line_no} day {day} {okey}: prev_bal {prev_v} != prior closing {prev_ot[okey]}")
        edge_id = okey.split("|", 1)[0]
        if edge_id in blocked:
            _check(added == 0 and ovf == 0 and used == 0, f"line {line_no} day {day} {okey}: blocked edge mutated")
        if okey in shipped_ticks and shipped_ticks[okey] > 0:
            _check(used >= shipped_ticks[okey], f"line {line_no} day {day} {okey}: used={used} < shipped_ticks={shipped_ticks[okey]}")
        next_ot[okey] = closing
    return next_ot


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
            prev_ot = _check_mandatory_origin_ledgers(r, line_no, prev_ot, require_full_daily=False)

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
    """Strict full-period E8/E18 audit: 60d continuity + mandatory ledgers + goods set + 58 accounts + physical stock."""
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
        _check(q.get("goods_ids") == EXPECTED_18, f"launch.queue goods_ids mismatch")
        _check(q.get("goods_csv") == "res://data/economy_v1/mr/infra_goods_18.csv", f"launch.queue goods_csv mismatch")
        _check(q.get("goods_csv_sha256") == csv_sha, f"launch.queue goods_csv_sha256 mismatch")
    else:
        _check(q.get("goods_mode", "goods8") == "goods8", f"unexpected goods_mode in E8 launch.queue: {q}")

    # Mandatory ledgers + goods-set + origin_ticks + route/fee/bid invariants
    from gom_c02c_mr5b2e1a5a_infra_audit import route as calc_route, sizes as item_sizes
    prev_ot: dict[str, int] = {}
    for line_no, r in enumerate(rows, start=2):
        prev_ot = _check_mandatory_origin_ledgers(r, line_no, prev_ot, require_full_daily=True)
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

    # Full 58-account + physical stock + exact receipts + dispatch zero-escrow audit (5d-3 R1)
    init_row = dict(h["initial"])
    init_row["initial"] = True
    init_row["payment_mode"] = "dispatch"
    res = audit_trace([init_row] + rows, "dispatch", check_full_stock=True)
    for de in res["daily_escrow"]:
        _close(de["total_cash"], EXPECTED_TOTAL_CASH, f"{label} day {de['day']} cash != 94700", tol=1e-6)
        _close(de["goods_escrow"], 0.0, f"{label} day {de['day']} B goods_escrow != 0", tol=ABS_TOL)

    # Read meta.json if present for wall_ms / peak_rss_kb / target_code_sha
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
    }
    print(f"5e FULL AUDIT PASS {label} mode={goods_mode} shipped={summary['shipped']} delivered={summary['delivered']} open={summary['open_end']} g_ship={summary['goods_paid_ship']} g_esc={summary['goods_escrow_end']} f_esc={summary['freight_escrow_end']} sha={sha[:16]}")
    return {"summary": summary, "header": h, "rows": rows, "footer": ft, "res": res}


def compare_e8_e18(e8_jsonl: Path, e8_log: Path, e18_jsonl: Path, e18_log: Path, out_prefix: Path) -> None:
    """Audits reused E8 (#113 B) and new E18 (goods18) over 60d and writes all comparison/contention/product/NPC/perf CSVs."""
    _check(__debug__, "Assertions required")
    aud8 = audit_full_goods_file(e8_jsonl, e8_log, "goods8", "E8_goods8_reused", expected_updates=EXPECTED_60D_UPDATES)
    aud18 = audit_full_goods_file(e18_jsonl, e18_log, "goods18", "E18_goods18", expected_updates=EXPECTED_60D_UPDATES)

    from gom_c02c_mr5b2e1a5a_infra_report import daily as base_daily
    from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
        C, COAL, IRON, P, WINDOWS, actors, daily as macro_daily, fill,
        industry, opportunities, ratios, streak, total,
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

    # Per-(edge, origin) tracking for direct contention analysis across full 60d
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
        # Per-product daily series (length 60)
        prod_daily: dict[str, list[dict]] = {pid: [] for pid in EXPECTED_18}
        # NPC completed job profit tracking (direct carrier arrivals + delivered relay contracts)
        carrier_profit_day: dict[str, list[float]] = defaultdict(lambda: [0.0] * 60)
        relay_profit_day: dict[str, list[float]] = defaultdict(lambda: [0.0] * 60)
        seen_delivered_relay: set[str] = set()

        for idx, (r, macro, de) in enumerate(zip(rows, macro_daily(h, rows), de_list, strict=True)):
            d = r["day"]
            for a_id, t_rec in actors(prev, r):
                people_agg[a_id].append(t_rec)

            # Completed direct carrier job profit (reward - trip fare) on arrival day
            for ev in r["arrivals"]:
                trip = ev["trip"]
                actor_id = ev["actor"]
                if trip.get("jobs"):
                    rew = sum(float(j.get("reward", 0.0)) for j in trip["jobs"])
                    fare_tot = float(trip["fare"]["total"])
                    carrier_profit_day[actor_id][idx] += rew - fare_tot

            # Completed relay contract profit (once upon delivered state)
            for cid, ct in r["contracts"].items():
                if ct["state"] == "delivered" and cid not in seen_delivered_relay:
                    seen_delivered_relay.add(cid)
                    for leg_i, j_ct in enumerate(ct["jobs"]):
                        a_id = j_ct["actor"]
                        rev_k = "first" if leg_i == 0 else "second"
                        rev = float(ct["price"][rev_k])
                        cost = float(j_ct.get("spent", 0.0)) + float(j_ct.get("empty_spent", 0.0))
                        relay_profit_day[a_id][idx] += rev - cost

            # Morning book demand presence per product
            m_buy_pids = {k.split("/")[2] for k in (r.get("morning") or {}).get("book", {}) if k.endswith("/buy")}

            # Per-product & (edge, origin) tracking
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
                eo_daily[short_lbl][(edge_id, orig_c, d)]["has_ot"] = 1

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

    # Direct (edge, origin) contention table across all keys touched by E8 or E18
    all_eks = sorted(set(eo_stats["E8"].keys()) | set(eo_stats["E18"].keys()))
    contention_rows: list[dict] = []
    for ek in all_eks:
        s8 = eo_stats["E8"][ek]
        s18 = eo_stats["E18"][ek]
        d_old8 = s18["old8_sent"] - s8["old8_sent"]
        direct_days = []
        for d in range(120, 180):
            rec18 = eo_daily["E18"][(ek[0], ek[1], d)]
            rec8 = eo_daily["E8"][(ek[0], ek[1], d)]
            if rec18["extra10_ticks"] > 0 and (rec18["old8_waiting"] > 0 or rec18["old8_sent"] < rec8["old8_sent"]):
                direct_days.append(f"{d}(e10t={rec18['extra10_ticks']},o8s={rec8['old8_sent']}->{rec18['old8_sent']},o8w={rec18['old8_waiting']},cl={rec18['closing']})")
        contention_rows.append({
            "edge": ek[0], "origin": ek[1],
            "e8_old8_sent": s8["old8_sent"], "e18_old8_sent": s18["old8_sent"], "delta_old8_sent": d_old8,
            "e18_extra10_sent": s18["extra10_sent"],
            "e8_old8_ticks": s8["old8_ticks"], "e18_old8_ticks": s18["old8_ticks"],
            "e18_extra10_ticks": s18["extra10_ticks"],
            "e8_overflow": s8["overflow"], "e18_overflow": s18["overflow"],
            "direct_contention_days": len(direct_days),
            "sample_days": "; ".join(direct_days[:5]),
        })
    contention_rows.sort(key=lambda r: (r["delta_old8_sent"], -r["direct_contention_days"], r["edge"], r["origin"]))

    _save_csv(Path(f"{out_prefix}comparison.csv"), comp_rows)
    _save_csv(Path(f"{out_prefix}products.csv"), prod_rows)
    _save_csv(Path(f"{out_prefix}contention.csv"), contention_rows)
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

    # Faults 5-8: mandatory origin_ticks / blocked_edges MUST NOT default to empty!
    no_ot = json.loads(json.dumps(ship_row)); no_ot.pop("origin_ticks")
    _must_fail("missing origin_ticks key", lambda: audit_goods_trace([base_init, no_ot, del_row], "goods18", sha18, check_ticks=True))
    null_ot = json.loads(json.dumps(ship_row)); null_ot["origin_ticks"] = None
    _must_fail("null origin_ticks", lambda: audit_goods_trace([base_init, null_ot, del_row], "goods18", sha18, check_ticks=True))
    no_be = json.loads(json.dumps(ship_row)); no_be.pop("blocked_edges")
    _must_fail("missing blocked_edges key", lambda: audit_goods_trace([base_init, no_be, del_row], "goods18", sha18, check_ticks=True))
    miss_key = json.loads(json.dumps(ship_row)); miss_key["origin_ticks"] = {}
    _must_fail("missing shipped key in origin_ticks", lambda: audit_goods_trace([base_init, miss_key, del_row], "goods18", sha18, check_ticks=True))

    # Fault 9: missing/dup/short/extra day (5d-3 R1-2)
    ok_rows = [{"day": d} for d in range(120, 180)]
    ok_ft = {"complete": True, "day": 179, "rng": EXPECTED_RNG}
    validate_day_sequence(ok_rows, 119, EXPECTED_60D_UPDATES, ok_ft)
    _must_fail("shortened 59d", lambda: validate_day_sequence(ok_rows[:-1], 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("gap 60d shifted", lambda: validate_day_sequence([r for r in ok_rows if r["day"] != 150] + [{"day": 180}], 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("dup 60d drop 179", lambda: validate_day_sequence(ok_rows[:31] + [{"day": 150}] + ok_rows[31:-1], 119, EXPECTED_60D_UPDATES, ok_ft))
    _must_fail("extra 61d", lambda: validate_day_sequence(ok_rows + [{"day": 180}], 119, EXPECTED_60D_UPDATES, {"complete": True, "day": 180, "rng": EXPECTED_RNG}))

    # Fault 10: python -O rejected
    proc = subprocess.run(
        [sys.executable, "-O", "-B", str(Path(__file__).resolve()), "--self-test"],
        capture_output=True, text=True, check=False,
    )
    _check(proc.returncode != 0 and "Assertions required" in (proc.stderr + proc.stdout), "python -O not rejected")

    print(f"5e CHECK SELF_TEST PASS (csv8={sha8[:16]} csv18={sha18[:16]} + 14 faults caught)")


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
