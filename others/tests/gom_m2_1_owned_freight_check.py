"""M2-1 Owned Freight Ledger: Independent B-04 Auditor & Fault Self-Test.

Pure Python 3 standard library. Does NOT invoke Godot or rely on GDScript verify_ledger().
Usage (python3 -O is rejected):
  python3 -B others/tests/gom_m2_1_owned_freight_check.py --self-test
  python3 -B others/tests/gom_m2_1_owned_freight_check.py --audit <b04_trace.json>
"""

from __future__ import annotations

import copy
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

EPS = 1e-7
BASE_FEE = 3.0
UNIT_DAY_FEE = 0.25


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _as_strict_int(v, name: str) -> int:
    _check(isinstance(v, (int, float)) and not isinstance(v, bool), f"{name}: not numeric")
    f = float(v)
    _check(math.isfinite(f) and f == round(f), f"{name}: non-integer {v!r}")
    return int(round(f))


def _as_fin_nonneg(v, name: str) -> float:
    _check(isinstance(v, (int, float)) and not isinstance(v, bool), f"{name}: not numeric")
    f = float(v)
    _check(math.isfinite(f) and f >= -EPS, f"{name}: negative or non-finite {v!r}")
    return max(0.0, f)


def calc_reward(qty: int, size: int, days: int) -> float:
    return BASE_FEE + UNIT_DAY_FEE * float(qty * size) * float(days)


def audit_state(cfg: dict, st: dict, label: str = "state") -> dict:
    """Independently re-aggregate all quantities, costs, freight, escrow, cash, and capacities."""
    cur_day = _as_strict_int(st["day"], f"{label}.day")
    products = {k: _as_strict_int(v["size"], f"prod.{k}") for k, v in cfg["products"].items()}
    routes = {(r["from"], r["to"]): _as_strict_int(r["days"], "route.days") for r in cfg["routes"]}
    init_owners = {k: _as_fin_nonneg(v, f"init_owner.{k}") for k, v in cfg["owners"].items()}
    init_carriers = {
        k: {
            "cash": _as_fin_nonneg(v["cash"], f"init_car.{k}.cash"),
            "capacity": _as_strict_int(v["capacity"], f"init_car.{k}.cap"),
            "external_load": _as_strict_int(v.get("external_load", 0), f"init_car.{k}.ext"),
        }
        for k, v in cfg["carriers"].items()
    }
    init_lots = {l["lot_id"]: l for l in cfg["lots"]}
    init_total_cash = sum(init_owners.values()) + sum(c["cash"] for c in init_carriers.values())

    owners = {k: _as_fin_nonneg(v, f"{label}.owner.{k}") for k, v in st["owners"].items()}
    _check(set(owners) == set(init_owners), f"{label}: owner set mismatch")

    carriers = {}
    for cid, c in st["carriers"].items():
        carriers[cid] = {
            "cash": _as_fin_nonneg(c["cash"], f"{label}.car.{cid}.cash"),
            "capacity": _as_strict_int(c["capacity"], f"{label}.car.{cid}.cap"),
            "external_load": _as_strict_int(c["external_load"], f"{label}.car.{cid}.ext"),
        }
        _check(cid in init_carriers, f"{label}: unknown carrier {cid}")
        _check(carriers[cid]["capacity"] == init_carriers[cid]["capacity"], f"{label}: cap tampered {cid}")
        _check(carriers[cid]["external_load"] == init_carriers[cid]["external_load"], f"{label}: ext load tampered {cid}")
    _check(set(carriers) == set(init_carriers), f"{label}: carrier set mismatch")

    # Independent item scan
    items = st["items"]
    lot_qty = defaultdict(int)
    lot_cost = defaultdict(float)
    lot_fr = defaultdict(float)
    seen_branch = defaultdict(set)
    for iid, it in items.items():
        _check(it["item_id"] == iid, f"{label}: item_id mismatch {iid}")
        lid = it["lot_id"]
        _check(lid in init_lots, f"{label}: orphan item {iid} -> {lid}")
        br = _as_strict_int(it["branch_id"], f"{label}.item.{iid}.branch")
        _check(br not in seen_branch[lid], f"{label}: duplicate branch {lid}:{br}")
        seen_branch[lid].add(br)
        q = _as_strict_int(it["qty"], f"{label}.item.{iid}.qty")
        _check(q > 0, f"{label}: non-positive qty {iid}")
        lot_qty[lid] += q
        lot_cost[lid] += _as_fin_nonneg(it["cost_total"], f"{label}.item.{iid}.cost")
        lot_fr[lid] += _as_fin_nonneg(it["paid_freight"], f"{label}.item.{iid}.fr")

    # Check lot qty & cost conservation
    for lid, nl in init_lots.items():
        _check(lot_qty[lid] == _as_strict_int(nl["qty"], f"lot.{lid}.qty"), f"{label}: qty conservation failed for {lid}")
        _check(abs(lot_cost[lid] - _as_fin_nonneg(nl["cost_total"], f"lot.{lid}.cost")) <= EPS,
               f"{label}: cost conservation failed for {lid}: {lot_cost[lid]} vs {nl['cost_total']}")

    # Independent contract / trip / escrow / capacity check
    owner_spent = defaultdict(float)
    carrier_earned = defaultdict(float)
    lot_fr_del = defaultdict(float)
    escrow_total = 0.0
    trip_load = defaultdict(int)
    item_to_ct = {}
    for ctid, ct in st["contracts"].items():
        oid = ct["owner"]
        cid = ct["carrier_id"]
        pid = ct["pid"]
        port, dst = ct["port"], ct["destination"]
        days = routes[(port, dst)]
        sz = products[pid]
        q = _as_strict_int(ct["qty"], f"{label}.ct.{ctid}.qty")
        exp_r = calc_reward(q, sz, days)
        tot_r = _as_fin_nonneg(ct["total_reward"], f"{label}.ct.{ctid}.total_reward")
        esc = _as_fin_nonneg(ct["escrow_amount"], f"{label}.ct.{ctid}.escrow")
        paid = _as_fin_nonneg(ct["paid_amount"], f"{label}.ct.{ctid}.paid")
        _check(abs(tot_r - exp_r) <= EPS, f"{label}: reward mismatch {ctid}: {tot_r} vs {exp_r}")
        cs = ct["state"]
        if cs in ("reserved", "in_transit"):
            _check(abs(esc - exp_r) <= EPS and paid <= EPS, f"{label}: escrow mismatch {ctid}")
        elif cs == "delivered":
            _check(esc <= EPS and abs(paid - exp_r) <= EPS, f"{label}: delivered paid mismatch {ctid}")
            del_day = _as_strict_int(ct["delivered_day"], f"{label}.ct.{ctid}.del_day")
            eta = _as_strict_int(ct["eta"], f"{label}.ct.{ctid}.eta")
            _check(eta <= del_day <= cur_day, f"{label}: delivered before eta {ctid}")
            lf_sum = 0.0
            for lfk, lfv in ct["lot_freight"].items():
                fv = _as_fin_nonneg(lfv, f"{label}.ct.{ctid}.lf.{lfk}")
                lot_fr_del[lfk] += fv
                lf_sum += fv
            _check(abs(lf_sum - exp_r) <= EPS, f"{label}: lot_freight sum mismatch {ctid}")
        else:
            raise AssertionError(f"{label}: invalid contract state {cs}")
        ct_q = 0
        for iid in ct["item_ids"]:
            _check(iid in items, f"{label}: orphan ct item {iid}")
            _check(iid not in item_to_ct, f"{label}: double reserved item {iid}")
            item_to_ct[iid] = ctid
            it = items[iid]
            lot = init_lots[it["lot_id"]]
            _check(lot["owner"] == oid and lot["pid"] == pid, f"{label}: owner/pid mismatch on {ctid}/{iid}")
            iq = _as_strict_int(it["qty"], f"{label}.item.{iid}.qty")
            ct_q += iq
            if cs in ("reserved", "in_transit"):
                trip_load[ct["trip_id"]] += iq * sz
        _check(ct_q == q, f"{label}: contract qty sum mismatch {ctid}")
        owner_spent[oid] += esc + paid
        carrier_earned[cid] += paid
        escrow_total += esc

    for tid, tr in st["trips"].items():
        cid = tr["carrier_id"]
        if tr["state"] != "closed":
            used = carriers[cid]["external_load"] + trip_load[tid]
            _check(used <= carriers[cid]["capacity"], f"{label}: overload on {tid}: {used} > {carriers[cid]['capacity']}")

    for lid, nl in init_lots.items():
        base_f = _as_fin_nonneg(nl.get("paid_freight", 0.0), f"lot.{lid}.paid_freight")
        _check(abs((lot_fr[lid] - base_f) - lot_fr_del[lid]) <= EPS,
               f"{label}: lot freight conservation failed for {lid}: {lot_fr[lid] - base_f} vs {lot_fr_del[lid]}")

    # Per-owner and per-carrier exact cash check (catches owner-swap even when total cash matches!)
    for oid, ic in init_owners.items():
        _check(abs(owners[oid] - (ic - owner_spent[oid])) <= EPS,
               f"{label}: owner cash mismatch {oid}: {owners[oid]} vs {ic - owner_spent[oid]}")
    for cid, cinfo in init_carriers.items():
        _check(abs(carriers[cid]["cash"] - (cinfo["cash"] + carrier_earned[cid])) <= EPS,
               f"{label}: carrier cash mismatch {cid}: {carriers[cid]['cash']} vs {cinfo['cash'] + carrier_earned[cid]}")

    cur_total_cash = sum(owners.values()) + sum(c["cash"] for c in carriers.values()) + escrow_total
    _check(abs(cur_total_cash - init_total_cash) <= EPS,
           f"{label}: total cash mismatch {cur_total_cash} vs {init_total_cash}")

    return {
        "total_qty": sum(lot_qty.values()),
        "total_cost": sum(lot_cost.values()),
        "total_freight_delta": sum(lot_fr_del.values()),
        "escrow_total": escrow_total,
        "cash_total": cur_total_cash,
    }


def audit_trace(trace: dict) -> dict:
    cfg = trace["initial_config"]
    prev_day = _as_strict_int(cfg["day"], "cfg.day")
    summaries = []
    for idx, step in enumerate(trace["steps"]):
        st = step["state"]
        d = _as_strict_int(st["day"], f"step[{idx}].day")
        _check(d >= prev_day, f"day reversal at step {idx}: {d} < {prev_day}")
        prev_day = d
        summaries.append(audit_state(cfg, st, label=f"step[{idx}]:{step['op']}"))
    final_sum = audit_state(cfg, trace["final_state"], label="final")
    return {"steps_audited": len(summaries), "final": final_sum}


def run_self_test() -> None:
    cfg = {
        "day": 10,
        "locations": ["RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 10.0, "B": 10.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [{
            "lot_id": "L1", "owner": "A", "pid": "PR036", "qty": 3,
            "cost_total": 100.0, "paid_freight": 0.0, "location": "RE0017",
            "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 10,
        }],
    }
    good = {
        "day": 12,
        "owners": {"A": 5.5, "B": 10.0},
        "carriers": {"X": {"cash": 4.5, "capacity": 12, "external_load": 0}},
        "trips": {"TR-000001": {"carrier_id": "X", "state": "closed"}},
        "contracts": {
            "CT-000001": {
                "owner": "A", "carrier_id": "X", "pid": "PR036",
                "port": "RE0017", "destination": "RE0016", "trip_id": "TR-000001",
                "qty": 1, "total_reward": 4.5, "escrow_amount": 0.0, "paid_amount": 4.5,
                "state": "delivered", "eta": 12, "delivered_day": 12,
                "item_ids": ["IT-1"], "lot_freight": {"L1": 4.5},
            }
        },
        "items": {
            "IT-1": {"item_id": "IT-1", "lot_id": "L1", "branch_id": 1, "qty": 1, "cost_total": 100.0 / 3.0, "paid_freight": 4.5},
            "IT-2": {"item_id": "IT-2", "lot_id": "L1", "branch_id": 2, "qty": 2, "cost_total": 100.0 - 100.0 / 3.0, "paid_freight": 0.0},
        },
    }
    audit_state(cfg, good, "good")

    # Fault 1: owner cash swap preserving total cash (A=+1, B=-1)
    bad_swap = copy.deepcopy(good)
    bad_swap["owners"]["A"] = 6.5
    bad_swap["owners"]["B"] = 9.0
    try:
        audit_state(cfg, bad_swap, "owner_swap")
    except AssertionError:
        pass
    else:
        raise AssertionError("owner_swap should fail")

    # Fault 2: cost drift
    bad_cost = copy.deepcopy(good)
    bad_cost["items"]["IT-2"]["cost_total"] += 0.01
    try:
        audit_state(cfg, bad_cost, "bad_cost")
    except AssertionError:
        pass
    else:
        raise AssertionError("bad_cost should fail")

    # Fault 3: double reservation
    bad_dup = copy.deepcopy(good)
    bad_dup["contracts"]["CT-000001"]["item_ids"].append("IT-1")
    try:
        audit_state(cfg, bad_dup, "bad_dup")
    except AssertionError:
        pass
    else:
        raise AssertionError("bad_dup should fail")

    # Fault 4: freight drift
    bad_fr = copy.deepcopy(good)
    bad_fr["items"]["IT-1"]["paid_freight"] = 4.0
    try:
        audit_state(cfg, bad_fr, "bad_fr")
    except AssertionError:
        pass
    else:
        raise AssertionError("bad_fr should fail")

    print("M2-1 B-04 CHECKER SELF-TEST PASS (good, owner_swap, bad_cost, bad_dup, bad_fr)")


TIMING_KEYS = frozenset({"us", "usec", "usec_quote", "usec_search", "elapsed", "match_usec", "elapsed_us", "wall_ms", "ms"})
COMMON_STATE_KEYS = (
    "day", "digest", "revision", "serial", "funds", "stock", "book",
    "receipts", "contracts", "fleet", "lots", "npc_lots", "player",
    "bg", "capacity", "shipment", "received", "staple",
)


def _strip_timing(obj):
    if isinstance(obj, dict):
        return {k: _strip_timing(v) for k, v in obj.items() if k not in TIMING_KEYS}
    if isinstance(obj, list):
        return [_strip_timing(x) for x in obj]
    return obj


def _load_t2_jsonl(path: Path) -> tuple[dict, list[dict], dict]:
    init_row = None
    day_rows: list[dict] = []
    footer = None
    with path.open(encoding="utf-8") as f:
        for idx, line in enumerate(f):
            s = line.strip()
            if not s:
                continue
            obj = json.loads(s)
            if idx == 0:
                _check("initial" in obj, f"{path}: missing initial header")
                init_row = obj
            elif obj.get("complete") is True:
                _check(footer is None, f"{path}: duplicate complete footer")
                footer = obj
            else:
                day_rows.append(obj)
    _check(init_row is not None and footer is not None, f"{path}: missing header or footer")
    days = [_as_strict_int(r["day"], f"{path}.day") for r in day_rows]
    _check(days == list(range(120, 240)), f"{path}: expected days 120..239, got n={len(days)} {days[:2]}..{days[-2:]}")
    _check(_as_strict_int(footer["day"], f"{path}.footer.day") == 239, f"{path}: footer day != 239")
    return init_row, day_rows, footer


def compare_t2_jsonl(base_path: Path, cand_path: Path, mode: str) -> dict:
    """Compare two T2 JSONL traces. mode='full' strips only timing keys; mode='common' compares shared state keys (ON vs OFF/light)."""
    b_init, b_days, b_foot = _load_t2_jsonl(base_path)
    c_init, c_days, c_foot = _load_t2_jsonl(cand_path)
    _check(b_init["seed"] == c_init["seed"] == 40401, "T2 seed mismatch")
    if mode == "full":
        _check(_strip_timing(b_init) == _strip_timing(c_init), "T2 initial header mismatch")
        for i, (br, cr) in enumerate(zip(b_days, c_days)):
            d = br["day"]
            sb = _strip_timing(br)
            sc = _strip_timing(cr)
            if sb != sc:
                diff_keys = sorted(k for k in (set(sb) | set(sc)) if sb.get(k) != sc.get(k))
                raise AssertionError(f"T2 full mismatch at day={d} keys={diff_keys}")
    elif mode == "common":
        for k in ("seed", "master", "geo", "scale"):
            _check(b_init.get(k) == c_init.get(k), f"T2 common header mismatch on {k}")
        for k in COMMON_STATE_KEYS:
            if k in b_init["initial"] and k in c_init["initial"]:
                _check(_strip_timing(b_init["initial"][k]) == _strip_timing(c_init["initial"][k]), f"T2 common initial.{k} mismatch")
        for br, cr in zip(b_days, c_days):
            d = br["day"]
            for k in COMMON_STATE_KEYS:
                if k in br and k in cr:
                    _check(_strip_timing(br[k]) == _strip_timing(cr[k]), f"T2 common mismatch at day={d} key={k}")
    else:
        raise AssertionError(f"unknown compare mode: {mode}")
    _check(b_foot["rng"] == c_foot["rng"], f"T2 terminal rng mismatch: {b_foot['rng']} vs {c_foot['rng']}")
    return {
        "mode": mode,
        "updates": len(b_days),
        "day_start": b_days[0]["day"],
        "day_end": b_days[-1]["day"],
        "terminal_rng": b_foot["rng"],
        "excluded_timing_keys": sorted(TIMING_KEYS),
        "compared_keys": "all_except_timing" if mode == "full" else list(COMMON_STATE_KEYS),
        "status": "MATCH",
    }


def main() -> int:
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
        return 0
    if len(args) == 2 and args[0] == "--audit":
        trace = json.loads(Path(args[1]).read_text(encoding="utf-8"))
        res = audit_trace(trace)
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0
    if len(args) == 4 and args[0] == "--t2-compare":
        res = compare_t2_jsonl(Path(args[1]), Path(args[2]), args[3])
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
