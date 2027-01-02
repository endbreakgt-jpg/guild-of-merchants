#!/usr/bin/env python3
"""Independent Python auditor for M2-2 scheduled sea freight traces (stdlib only).

Refuses execution under python -O so assertions can never be stripped.
"""

from __future__ import annotations

import copy
import json
import math
import sys

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

EPS = 1e-7
BASE_FEE = 3.0
UNIT_DAY_FEE = 0.25
PORT_A = "RE0003"
PORT_B = "RE0017"
PERIOD = 10
SAIL_DAYS = 4
HANDLE_DAYS = 1
SEA_CAP = 60
SEA_RATE = 0.02


def _assert(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _is_strict_int(v: object) -> bool:
    return type(v) is int


def _calc_sea_fee(load_units: int) -> float:
    return float(load_units) * float(SAIL_DAYS) * SEA_RATE


def _calc_land_reward(qty: int, size: int, days: int) -> float:
    return BASE_FEE + UNIT_DAY_FEE * float(qty * size) * float(days)


def audit_scenario(name: str, bundle: dict) -> dict:
    cfg = bundle["initial_config"]
    steps = bundle["steps"]
    sea_cfg = cfg["sea"]
    first_day = int(sea_cfg["first_day"])
    _assert(sea_cfg["port_a"] == PORT_A and sea_cfg["port_b"] == PORT_B, f"{name}: bad sea ports")
    _assert(int(sea_cfg["capacity"]) == SEA_CAP, f"{name}: bad sea capacity")
    _assert(abs(float(sea_cfg["rate_per_size_day"]) - SEA_RATE) <= EPS, f"{name}: bad sea rate")

    products = {k: int(v["size"]) for k, v in cfg["products"].items()}
    routes = {f"{r['from']}->{r['to']}": int(r["days"]) for r in cfg["routes"]}
    owner_init = {k: float(v) for k, v in cfg["owners"].items()}
    carrier_init = {k: float(v["cash"]) for k, v in cfg["carriers"].items()}
    init_cash = sum(owner_init.values()) + sum(carrier_init.values())
    lots_init = {l["lot_id"]: l for l in cfg["lots"]}
    for lid, l in lots_init.items():
        _assert(float(owner_init[l["owner"]]) >= 0.0, f"{name}: initial negative owner cash")

    # Track independent expected state for sailings, owner cash, sea owner cash
    seen_sails: dict[str, dict] = {}
    exp_owner_cash = dict(owner_init)
    exp_sea_owner_cash = 0.0
    exp_sea_wait: list[dict] = []  # queued items waiting at sea_port
    prev_m_day = int(cfg["day"]) if int(cfg["day"]) < first_day else first_day - 1
    next_exp_sea_seq = 1

    for idx, step in enumerate(steps):
        op = step["op"]
        res = step["res"]
        st = step["state"]
        _assert(res.get("ok") is True, f"{name} step {idx}: op not ok")
        tag = f"{name}[{idx}:{step.get('label', op)}]"

        if op == "deposit_sea":
            lid = res["lot_id"]
            lot = lots_init[lid]
            dep_day = int(res["deposit_day"])
            qty = int(res["qty"])
            seq = int(res["sea_seq"])
            _assert(seq == next_exp_sea_seq, f"{tag}: sea_seq mismatch {seq} != {next_exp_sea_seq}")
            next_exp_sea_seq += 1
            exp_sea_wait.append({
                "lot_id": lid,
                "owner": lot["owner"],
                "pid": lot["pid"],
                "sea_port": lot["sea_port"],
                "sea_dest": lot["sea_dest"],
                "qty": qty,
                "sea_seq": seq,
                "deposit_day": dep_day,
            })
        elif op == "advance_morning":
            day = int(res["day"])
            _assert(day == prev_m_day + 1, f"{tag}: non-continuous day {day} vs {prev_m_day}")
            prev_m_day = day
            rel = day - first_day
            phase = rel % PERIOD if rel >= 0 else -1

            # Check release timing (cannot release before arrival+handle)
            for rel_ev in res["released_to_land"] + res["released_direct"]:
                sk = rel_ev["sail_key"]
                _assert(sk in seen_sails, f"{tag}: release unknown sail {sk}")
                sail_exp = seen_sails[sk]
                _assert(day == sail_exp["release_day"], f"{tag}: early/late release {sk} day={day} exp={sail_exp['release_day']}")

            # Check arrivals
            for arr_ev in res["arrived"]:
                sk = arr_ev["sail_key"]
                _assert(sk in seen_sails, f"{tag}: arrival unknown sail {sk}")
                _assert(day == seen_sails[sk]["arrival_day"], f"{tag}: bad arrival day for {sk}")

            # Check departures & independently recompute FIFO stowage & sea fees
            if phase in (0, 5):
                from_p = PORT_A if phase == 0 else PORT_B
                to_p = PORT_B if phase == 0 else PORT_A
                exp_sk = f"{from_p}->{to_p}@{day}"
                _assert(exp_sk not in seen_sails, f"{tag}: duplicate sailing {exp_sk}")
                _assert(len(res["departed"]) == 1, f"{tag}: expected 1 departure")
                dep_ev = res["departed"][0]
                _assert(dep_ev["sail_key"] == exp_sk, f"{tag}: sail_key mismatch {dep_ev['sail_key']} != {exp_sk}")

                # Independent FIFO stowage
                frozen = dict(exp_owner_cash)
                rem_cap = SEA_CAP
                new_wait = []
                exp_load = 0
                exp_fee = 0.0
                exp_charges: dict[str, float] = {}
                elig = sorted(
                    [w for w in exp_sea_wait if w["sea_port"] == from_p and w["deposit_day"] < day],
                    key=lambda x: (x["sea_seq"], x["lot_id"]),
                )
                other = [w for w in exp_sea_wait if not (w["sea_port"] == from_p and w["deposit_day"] < day)]
                for w in elig:
                    sz = products[w["pid"]]
                    _assert(sz <= SEA_CAP, f"{tag}: oversized item {w['pid']}")
                    if frozen[w["owner"]] < -EPS:
                        new_wait.append(w)
                        continue
                    if sz > rem_cap:
                        new_wait.append(w)
                        continue
                    take = min(w["qty"], rem_cap // sz)
                    lu = take * sz
                    fee = _calc_sea_fee(lu)
                    rem_cap -= lu
                    exp_load += lu
                    exp_fee += fee
                    exp_charges[w["owner"]] = exp_charges.get(w["owner"], 0.0) + fee
                    if take < w["qty"]:
                        left = dict(w)
                        left["qty"] = w["qty"] - take
                        new_wait.append(left)
                exp_sea_wait = other + new_wait

                _assert(int(dep_ev["load_units"]) == exp_load, f"{tag}: load mismatch {dep_ev['load_units']} != {exp_load}")
                _assert(exp_load <= SEA_CAP, f"{tag}: over capacity {exp_load}")
                _assert(abs(float(dep_ev["total_fee"]) - exp_fee) <= EPS, f"{tag}: total_fee mismatch {dep_ev['total_fee']} != {exp_fee}")
                act_charges = {k: float(v) for k, v in dep_ev["charges_by_owner"].items()}
                _assert(set(act_charges.keys()) == set(exp_charges.keys()), f"{tag}: charge owner set mismatch")
                for oid, ef in exp_charges.items():
                    _assert(frozen[oid] >= -EPS, f"{tag}: charged already-negative owner {oid}")
                    _assert(abs(act_charges[oid] - ef) <= EPS, f"{tag}: owner {oid} fee mismatch {act_charges[oid]} != {ef}")
                    exp_owner_cash[oid] -= ef
                exp_sea_owner_cash += exp_fee
                seen_sails[exp_sk] = {
                    "arrival_day": day + SAIL_DAYS,
                    "release_day": day + SAIL_DAYS + HANDLE_DAYS,
                    "load_units": exp_load,
                    "total_fee": exp_fee,
                }
            else:
                _assert(len(res["departed"]) == 0, f"{tag}: unexpected departure on phase {phase}")
        elif op == "accept":
            ct = st["contracts"][res["contract_id"]]
            oid = ct["owner"]
            d_rew = float(res["delta_reward"])
            _assert(exp_owner_cash[oid] + 1e-12 >= d_rew, f"{tag}: land accept while cash insufficient")
            exp_owner_cash[oid] -= d_rew

        # Validate full ledger state conservation at every single step
        owners = st["owners"]
        carriers = st["carriers"]
        sea = st["sea"]
        items = st["items"]
        lots = st["lots"]
        contracts = st["contracts"]
        sailings = sea["sailings"]

        _assert(set(owners.keys()) == set(owner_init.keys()), f"{tag}: owner set mismatch")
        for oid, ec in exp_owner_cash.items():
            ac = float(owners[oid])
            _assert(math.isfinite(ac), f"{tag}: non-finite owner cash {oid}")
            _assert(abs(ac - ec) <= EPS, f"{tag}: owner {oid} cash mismatch {ac} != {ec}")
        _assert(abs(float(sea["owner_cash"]) - exp_sea_owner_cash) <= EPS, f"{tag}: sea owner_cash mismatch")

        # Per-sailing uniqueness & no double charge
        sail_fee_sum = 0.0
        lot_sea_fr = {lid: 0.0 for lid in lots_init}
        for sk, srec in sailings.items():
            _assert(int(srec["load_units"]) <= SEA_CAP, f"{tag}: sailing {sk} over cap")
            calc_l = 0
            calc_f = 0.0
            for li in srec["loaded_items"]:
                lid = li["lot_id"]
                _assert(li["owner"] == lots_init[lid]["owner"], f"{tag}: loaded owner swap {lid}")
                _assert(li["pid"] == lots_init[lid]["pid"], f"{tag}: loaded pid swap {lid}")
                lu = int(li["qty"]) * products[li["pid"]]
                _assert(lu == int(li["load_units"]), f"{tag}: load_units mismatch {lid}")
                lf = _calc_sea_fee(lu)
                _assert(abs(float(li["fee"]) - lf) <= EPS, f"{tag}: loaded fee mismatch {lid}")
                calc_l += lu
                calc_f += lf
                lot_sea_fr[lid] += lf
            _assert(calc_l == int(srec["load_units"]), f"{tag}: sailing load sum mismatch {sk}")
            _assert(abs(calc_f - float(srec["total_fee"])) <= EPS, f"{tag}: sailing fee sum mismatch {sk}")
            sail_fee_sum += calc_f
        _assert(abs(sail_fee_sum - float(sea["owner_cash"])) <= EPS, f"{tag}: double charge / sea cash sum mismatch")

        # Land contracts & escrow
        escrow_sum = 0.0
        lot_land_fr = {lid: 0.0 for lid in lots_init}
        for ctid, ct in contracts.items():
            er = _calc_land_reward(int(ct["qty"]), products[ct["pid"]], routes[f"{ct['port']}->{ct['destination']}"])
            _assert(abs(float(ct["total_reward"]) - er) <= EPS, f"{tag}: land reward mismatch {ctid}")
            escrow_sum += float(ct["escrow_amount"])
            if ct["state"] == "delivered":
                for lid, fv in ct["lot_freight"].items():
                    lot_land_fr[lid] += float(fv)

        # Total cash conservation
        cur_cash = sum(float(v) for v in owners.values()) + sum(float(c["cash"]) for c in carriers.values())
        _assert(abs((cur_cash + escrow_sum + float(sea["owner_cash"])) - init_cash) <= EPS, f"{tag}: total cash conservation failed")

        # Lot quantity, cost, freight conservation & owner immutability
        lot_q = {lid: 0 for lid in lots_init}
        lot_c = {lid: 0.0 for lid in lots_init}
        lot_f = {lid: 0.0 for lid in lots_init}
        for iid, it in items.items():
            lid = it["lot_id"]
            _assert(lid in lots_init, f"{tag}: unknown lot {lid}")
            _assert(lots[lid]["owner"] == lots_init[lid]["owner"], f"{tag}: lot owner changed {lid}")
            q = it["qty"]
            _assert(_is_strict_int(q) and q > 0, f"{tag}: bad item qty {iid}")
            lot_q[lid] += q
            lot_c[lid] += float(it["cost_total"])
            lot_f[lid] += float(it["paid_freight"])
            if it["state"] == "port_open" and lots_init[lid].get("mode") == "sea":
                sk = it["sea_sail_id"]
                _assert(sk in sailings and int(st["day"]) >= int(sailings[sk]["release_day"]), f"{tag}: early land release {iid}")
            if it["state"] == "delivered" and lots_init[lid].get("mode") == "sea" and lots_init[lid]["destination"] == lots_init[lid]["sea_dest"]:
                sk = it["sea_sail_id"]
                _assert(sk in sailings and int(st["day"]) >= int(sailings[sk]["release_day"]), f"{tag}: early sea delivery {iid}")
        for lid, nl in lots_init.items():
            _assert(lot_q[lid] == int(nl["qty"]), f"{tag}: lot qty conservation failed {lid}: {lot_q[lid]} != {nl['qty']}")
            _assert(abs(lot_c[lid] - float(nl["cost_total"])) <= EPS, f"{tag}: lot cost conservation failed {lid}")
            exp_fr_delta = lot_sea_fr[lid] + lot_land_fr[lid]
            _assert(abs((lot_f[lid] - float(nl.get("paid_freight", 0.0))) - exp_fr_delta) <= EPS, f"{tag}: lot freight conservation failed {lid}")

    return {
        "scenario": name,
        "steps": len(steps),
        "sailings": len(seen_sails),
        "sea_owner_cash": round(exp_sea_owner_cash, 6),
    }


def self_test() -> None:
    good = {
        "initial_config": {
            "day": 9,
            "locations": ["RE0003", "RE0017", "RE0016"],
            "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
            "sea": {"port_a": PORT_A, "port_b": PORT_B, "first_day": 10, "period": 10, "sail_days": 4, "handle_days": 1, "capacity": 60, "rate_per_size_day": 0.02},
            "products": {"PR036": {"size": 3}},
            "owners": {"A": 0.0, "B": 10.0},
            "carriers": {},
            "lots": [{"lot_id": "L1", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": 9}],
        },
        "steps": [
            {
                "label": "dep", "op": "deposit_sea",
                "res": {"ok": True, "lot_id": "L1", "deposit_day": 9, "qty": 2, "sea_seq": 1},
                "state": {
                    "day": 9, "owners": {"A": 0.0, "B": 10.0}, "carriers": {}, "contracts": {},
                    "lots": {"L1": {"owner": "A"}},
                    "items": {"IT-000002": {"lot_id": "L1", "state": "sea_wait", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "sea_sail_id": ""}},
                    "sea": {"owner_cash": 0.0, "sailings": {}},
                },
            },
            {
                "label": "m10", "op": "advance_morning",
                "res": {
                    "ok": True, "day": 10, "released_to_land": [], "released_direct": [], "arrived": [],
                    "departed": [{"sail_key": "RE0003->RE0017@10", "load_units": 6, "total_fee": 0.48, "charges_by_owner": {"A": 0.48}}],
                },
                "state": {
                    "day": 10, "owners": {"A": -0.48, "B": 10.0}, "carriers": {}, "contracts": {},
                    "lots": {"L1": {"owner": "A"}},
                    "items": {"IT-000003": {"lot_id": "L1", "state": "sea_onboard", "qty": 2, "cost_total": 84.0, "paid_freight": 0.48, "sea_sail_id": "RE0003->RE0017@10"}},
                    "sea": {
                        "owner_cash": 0.48,
                        "sailings": {
                            "RE0003->RE0017@10": {
                                "load_units": 6, "total_fee": 0.48, "release_day": 15,
                                "loaded_items": [{"lot_id": "L1", "owner": "A", "pid": "PR036", "qty": 2, "load_units": 6, "fee": 0.48}],
                            }
                        },
                    },
                },
            },
        ],
    }
    audit_scenario("good", good)

    # 1. Quantity duplication
    bad_dup = copy.deepcopy(good)
    bad_dup["steps"][1]["state"]["items"]["IT-000099"] = {"lot_id": "L1", "state": "sea_wait", "qty": 1, "cost_total": 0.0, "paid_freight": 0.0, "sea_sail_id": ""}
    # 2. Owner swap
    bad_owner = copy.deepcopy(good)
    bad_owner["steps"][1]["state"]["lots"]["L1"]["owner"] = "B"
    # 3. Double charge
    bad_dbl = copy.deepcopy(good)
    bad_dbl["steps"][1]["state"]["sea"]["owner_cash"] = 0.96
    # 4. Early release
    bad_early = copy.deepcopy(good)
    bad_early["steps"][1]["state"]["items"]["IT-000003"]["state"] = "port_open"
    # 5. Ungrounded negative cash
    bad_neg = copy.deepcopy(good)
    bad_neg["steps"][1]["state"]["owners"]["A"] = -1.48
    bad_neg["steps"][1]["state"]["owners"]["B"] = 11.0
    # 6. Over capacity
    bad_cap = copy.deepcopy(good)
    bad_cap["steps"][1]["res"]["departed"][0]["load_units"] = 61

    for label, case in [
        ("dup_qty", bad_dup),
        ("owner_swap", bad_owner),
        ("double_charge", bad_dbl),
        ("early_release", bad_early),
        ("bad_negative_cash", bad_neg),
        ("over_capacity", bad_cap),
    ]:
        failed = False
        try:
            audit_scenario(label, case)
        except AssertionError:
            failed = True
        _assert(failed, f"self-test failed to reject {label}")
    print("M2-2 CHECKER SELF-TEST PASS (good + dup_qty, owner_swap, double_charge, early_release, bad_negative_cash, over_capacity)")


def main() -> int:
    args = sys.argv[1:]
    if args == ["--self-test"]:
        self_test()
        return 0
    if len(args) == 2 and args[0] == "--audit":
        with open(args[1], "r", encoding="utf-8") as f:
            bundle = json.load(f)
        out = []
        for name in sorted(bundle.keys()):
            out.append(audit_scenario(name, bundle[name]))
        print(json.dumps({"scenarios_audited": len(out), "results": out}, ensure_ascii=False, indent=2))
        return 0
    print("Usage: gom_m2_2_scheduled_freight_check.py --self-test | --audit <traces.json>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
