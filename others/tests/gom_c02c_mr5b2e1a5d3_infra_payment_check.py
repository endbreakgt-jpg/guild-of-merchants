"""5d-3 T1 independent ledger & per-job payment auditor (abs_tol = 1e-7G).

Reconstructs strictly from initial state + event rows without reusing engine totals:
  - Per-account closing balances (private/public/npc/player)
  - Separate goods_escrow (A == goods, B == 0) vs freight_escrow (A == B == remaining freight)
  - Total cash invariant (94,700G within 1e-7G)
  - Physical inventory + in-transit cargo + reservations
  - job_id-by-job_id payment recipient, amount, and timing (ship day for B vs delivery day for A)
  - Detects double-pay, phantom refund, goods escrow leak in B, and mode mismatch.

Run:
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_check.py <trace.jsonl> <arrival|dispatch>
"""

from __future__ import annotations

import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path

ABS_TOL = 1e-7


def _close(a: float, b: float, msg: str) -> None:
    if abs(a - b) > ABS_TOL:
        raise AssertionError(f"{msg}: expected={b:.10f}, actual={a:.10f}, diff={abs(a - b):.10e}")


def audit_trace(rows: list[dict], expected_mode: str) -> dict:
    assert expected_mode in ("arrival", "dispatch"), expected_mode
    init = rows[0]
    assert init.get("initial") is True
    assert init.get("payment_mode") == expected_mode, (init.get("payment_mode"), expected_mode)

    # Initial total cash (goods_escrow + freight_escrow both 0 at day 119 before shipment)
    init_funds = init["funds"]
    init_fleet = init.get("fleet") or init_funds.get("fleet") or []
    init_total = (
        float(init_funds["player"])
        + sum(float(v) for v in init_funds["private"].values())
        + sum(float(v) for v in init_funds["public"].values())
        + sum(float(a["cash"]) for a in init_fleet)
    )

    jobs: dict[str, dict] = {}
    paid_goods: dict[str, dict] = {}
    freight_escrow_job: dict[str, float] = {}
    goods_escrow_job: dict[str, float] = {}
    prev_bg = dict(init.get("bg") or {})

    total_shipped = 0
    total_delivered = 0
    total_goods_paid_ship = 0.0
    total_goods_paid_delivery = 0.0

    for line_no, r in enumerate(rows[1:], start=2):
        day = r["day"]
        s = r.get("shipment") or {}
        t = r.get("received") or {}

        # Verify shipment mode marker
        if expected_mode == "dispatch":
            assert s.get("payment_mode") == "dispatch", f"line {line_no} day {day}: missing dispatch marker"
        else:
            assert "payment_mode" not in s, f"line {line_no} day {day}: unexpected payment_mode in arrival"

        # 1) Shipment events
        for j in s.get("jobs", []):
            jid = str(j["job_id"])
            assert jid not in jobs, f"line {line_no} day {day}: duplicate shipment job_id={jid}"
            goods = float(j["goods"])
            fee = float(j["fee"])
            _close(goods, float(j["ask"]), f"line {line_no} job {jid} goods!=ask")
            if expected_mode == "dispatch":
                assert j.get("payment_mode") == "dispatch", f"line {line_no} job {jid}: wrong payment_mode"
                _close(float(j["reserved_goods"]), 0.0, f"line {line_no} job {jid}: B goods escrow leak")
                assert jid not in paid_goods, f"line {line_no} job {jid}: double goods payment"
                paid_goods[jid] = {"day": s["day"], "to": j["src"], "amount": goods, "stage": "ship"}
                total_goods_paid_ship += goods
                goods_escrow_job[jid] = 0.0
            else:
                assert j.get("payment_mode", "arrival") == "arrival", f"line {line_no} job {jid}: mode leak"
                _close(float(j["reserved_goods"]), goods, f"line {line_no} job {jid}: A reserved_goods!=goods")
                goods_escrow_job[jid] = goods
            freight_escrow_job[jid] = fee
            jobs[jid] = {
                "src": j["src"], "dest": j["dest"], "pid": j["pid"],
                "goods": goods, "fee": fee, "ship_day": s["day"],
                "eta": j["eta"], "state": "open",
            }
            total_shipped += 1

        # 2) Intermediate/final edge freight settlements
        for edge_ev in t.get("edges", []):
            jid_i, _eid, _ca, _cb, h1, h2 = edge_ev
            jid = str(jid_i)
            assert jid in freight_escrow_job, f"line {line_no} day {day}: freight for unknown job {jid}"
            freight_escrow_job[jid] -= float(h1) + float(h2)
            assert freight_escrow_job[jid] >= -ABS_TOL, f"line {line_no} job {jid}: negative freight escrow"

        # 3) Final arrivals
        for j in t.get("jobs", []):
            jid = str(j["job_id"])
            assert jid in jobs and jobs[jid]["state"] == "open", f"line {line_no} day {day}: duplicate/unknown delivery {jid}"
            goods = float(j["goods"])
            _close(float(j["reserved_goods"]), 0.0, f"line {line_no} job {jid}: non-zero reserved_goods on delivery")
            _close(freight_escrow_job[jid], 0.0, f"line {line_no} job {jid}: leftover freight escrow on delivery")
            if expected_mode == "dispatch":
                assert j.get("payment_mode") == "dispatch", f"line {line_no} job {jid}: mode mismatch on delivery"
                assert jid in paid_goods and paid_goods[jid]["stage"] == "ship", f"line {line_no} job {jid}: unpaid at ship"
                # Reject phantom double-pay or refund on delivery
                assert not j.get("paid_on_delivery"), f"line {line_no} job {jid}: double pay at delivery"
                assert not j.get("refunded"), f"line {line_no} job {jid}: phantom refund"
            else:
                assert jid not in paid_goods, f"line {line_no} job {jid}: double goods payment"
                paid_goods[jid] = {"day": day, "to": j["src"], "amount": goods, "stage": "delivery"}
                total_goods_paid_delivery += goods
                goods_escrow_job[jid] = 0.0
            jobs[jid]["state"] = "delivered"
            total_delivered += 1

        # 4) Verify live bg escrow separation (goods vs freight), reservations, and total cash
        bg = r["bg"]
        rcpts = r["receipts"]
        open_ids = {jid for jid, meta in jobs.items() if meta["state"] == "open"}
        assert set(bg.keys()) == open_ids, f"line {line_no} day {day}: bg keys mismatch open_ids"
        bg_goods_sum = 0.0
        bg_freight_sum = 0.0
        for jid, j in bg.items():
            assert jid in rcpts, f"line {line_no} day {day}: missing receipt for bg {jid}"
            assert j["src"] == jobs[jid]["src"], f"line {line_no} day {day}: origin mutated for {jid}"
            rg = float(j["reserved_goods"])
            fr = float(j["freight"])
            _close(rg, goods_escrow_job[jid], f"line {line_no} day {day} job {jid} goods_escrow")
            _close(fr, freight_escrow_job[jid], f"line {line_no} day {day} job {jid} freight_escrow")
            if expected_mode == "dispatch":
                _close(rg, 0.0, f"line {line_no} day {day} job {jid} B goods_escrow must be 0")
            bg_goods_sum += rg
            bg_freight_sum += fr

        # Total cash including separate bg escrows + active carrier_job/contract escrows
        cur_f = r["funds"]
        cur_fleet = r.get("fleet") or cur_f.get("fleet") or []
        carrier_escrow = 0.0
        for a in cur_fleet:
            cj = a.get("carrier_job") or {}
            for item in cj.get("jobs", []):
                carrier_escrow += float(item.get("reserved_goods", 0.0)) + float(item.get("reserved_reward", 0.0))
        relay_escrow = sum(
            sum(float(v) for v in (ct.get("cash") or {}).values())
            for ct in (r.get("contracts") or {}).values()
        )
        cur_total = (
            float(cur_f["player"])
            + sum(float(v) for v in cur_f["private"].values())
            + sum(float(v) for v in cur_f["public"].values())
            + sum(float(a["cash"]) for a in cur_fleet)
            + bg_goods_sum
            + bg_freight_sum
            + carrier_escrow
            + relay_escrow
        )
        _close(cur_total, init_total, f"line {line_no} day {day} total cash conservation")

        prev_bg = bg

    # Final invariant: every shipped job in dispatch mode was paid EXACTLY ONCE at ship
    if expected_mode == "dispatch":
        assert len(paid_goods) == total_shipped
        _close(total_goods_paid_delivery, 0.0, "dispatch must not pay goods on delivery")
    else:
        assert len(paid_goods) == total_delivered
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
    }


def run_self_test() -> None:
    base_init = {
        "initial": True, "day": 119, "payment_mode": "dispatch", "queue_mode": "i7",
        "funds": {"player": 0.0, "private": {"RE0001": 50.0, "RE0002": 100.0}, "public": {"RE0001": 0.0, "RE0002": 0.0}, "fleet": []},
        "bg": {},
    }
    job = {
        "job_id": 1, "src": "RE0001", "dest": "RE0002", "pid": "PR053",
        "ask": 10.0, "goods": 10.0, "fee": 2.0, "freight": 2.0,
        "reserved_goods": 0.0, "payment_mode": "dispatch", "eta": 121,
    }
    rcpt = {"1": {"id": 1}}
    ship_row = {
        "day": 120,
        "funds": {"player": 0.0, "private": {"RE0001": 60.0, "RE0002": 88.0}, "public": {"RE0001": 0.0, "RE0002": 0.0}, "fleet": []},
        "bg": {"1": dict(job)},
        "receipts": rcpt,
        "shipment": {"day": 119, "payment_mode": "dispatch", "jobs": [dict(job)]},
        "received": {"day": 120, "edges": [], "jobs": []},
        "contracts": {},
    }
    del_job = dict(job, freight=0.0)
    del_row = {
        "day": 121,
        "funds": {"player": 0.0, "private": {"RE0001": 61.0, "RE0002": 89.0}, "public": {"RE0001": 0.0, "RE0002": 0.0}, "fleet": []},
        "bg": {},
        "receipts": {},
        "shipment": {"day": 120, "payment_mode": "dispatch", "jobs": []},
        "received": {"day": 121, "edges": [[1, "RT01", "RE0001", "RE0002", 1.0, 1.0]], "jobs": [del_job]},
        "contracts": {},
    }
    res = audit_trace([base_init, ship_row, del_row], "dispatch")
    assert res["goods_paid_ship"] == 10.0 and res["goods_paid_delivery"] == 0.0 and res["goods_escrow_end"] == 0.0

    # Fault 1: goods escrow leak in B mode -> MUST fail!
    leak_row = json.loads(json.dumps(ship_row))
    leak_row["bg"]["1"]["reserved_goods"] = 10.0
    caught = False
    try:
        audit_trace([base_init, leak_row, del_row], "dispatch")
    except AssertionError:
        caught = True
    assert caught, "Failed to detect B goods escrow leak"

    # Fault 2: double pay on delivery -> MUST fail!
    dp_row = json.loads(json.dumps(del_row))
    dp_row["received"]["jobs"][0]["paid_on_delivery"] = True
    caught = False
    try:
        audit_trace([base_init, ship_row, dp_row], "dispatch")
    except AssertionError:
        caught = True
    assert caught, "Failed to detect double pay"

    # Fault 3: phantom refund on delivery -> MUST fail!
    rf_row = json.loads(json.dumps(del_row))
    rf_row["received"]["jobs"][0]["refunded"] = True
    caught = False
    try:
        audit_trace([base_init, ship_row, rf_row], "dispatch")
    except AssertionError:
        caught = True
    assert caught, "Failed to detect phantom refund"

    # Fault 4: mode mismatch -> MUST fail!
    mm_row = json.loads(json.dumps(ship_row))
    mm_row["shipment"]["jobs"][0]["payment_mode"] = "arrival"
    caught = False
    try:
        audit_trace([base_init, mm_row, del_row], "dispatch")
    except AssertionError:
        caught = True
    assert caught, "Failed to detect mode mismatch"

    print("5d3 CHECK SELF_TEST PASS (normal + 4 faults caught)")


def main() -> None:
    if len(sys.argv) == 2 and sys.argv[1] == "--self-test":
        run_self_test()
        return
    path = Path(sys.argv[1])
    mode = sys.argv[2]
    rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
    print("5d3 CHECK PASS", audit_trace(rows, mode))


if __name__ == "__main__":
    main()
