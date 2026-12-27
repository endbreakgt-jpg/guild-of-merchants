"""5e independent auditor wrapping 5d-3 R1 checks with goods-set/order/SHA enforcement.

Run from repository root with python3 -B (python -O is rejected):
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5e_infra_goods_check.py <trace.jsonl> <goods8|goods18>
"""

from __future__ import annotations

import csv
import hashlib
import json
import subprocess
import sys
from pathlib import Path

if not __debug__:
    raise RuntimeError("Assertions required: do not run with python -O")

TESTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = TESTS_DIR.parent.parent
if str(TESTS_DIR) not in sys.path:
    sys.path.insert(0, str(TESTS_DIR))

from gom_c02c_mr5b2e1a5d3_infra_payment_check import (
    EXPECTED_RNG,
    audit_trace,
    validate_day_sequence,
)

EXPECTED_8 = [
    "PR001", "PR016", "PR073", "PR053", "PR052", "PR003", "PR022", "PR042",
]
EXTRA_10 = [
    "PR006", "PR008", "PR019", "PR054", "PR055", "PR067", "PR074", "PR082", "PR083", "PR084",
]
EXPECTED_18 = EXPECTED_8 + EXTRA_10


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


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
    # Confirm 18-good rule matches products.csv (initial_flow=A & logistics_class=B) + PR016
    if expected_ids == EXPECTED_18:
        ab_set = {pid for pid, r in prods.items() if r["initial_flow"] == "A" and r["logistics_class"] == "B"}
        _check(set(ids) == (ab_set | {"PR016"}), "EXPECTED_18 does not match products.csv classification")
    return sha


def audit_goods_trace(
    rows: list[dict],
    goods_mode: str,
    expected_csv_sha: str | None = None,
    check_ticks: bool = False,
) -> dict:
    """Runs 5d-3 dispatch audit plus strict goods-set membership and optional origin_ticks check."""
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

    # Verify every shipped/open/received job belongs to allowed goods set
    for line_no, r in enumerate(rows[1:], start=2):
        day = r.get("day")
        for j in (r.get("shipment") or {}).get("jobs", []):
            _check(j["pid"] in allowed, f"line {line_no} day {day}: out-of-scope shipment pid={j['pid']} for {goods_mode}")
        for j in (r.get("bg") or {}).values():
            _check(j["pid"] in allowed, f"line {line_no} day {day}: out-of-scope bg pid={j['pid']} for {goods_mode}")
        for j in (r.get("received") or {}).get("jobs", []):
            _check(j["pid"] in allowed, f"line {line_no} day {day}: out-of-scope received pid={j['pid']} for {goods_mode}")
        if check_ticks:
            ot = r.get("origin_ticks") or {}
            for okey, rec in ot.items():
                closing = int(rec["closing"])
                _check(closing >= 0, f"line {line_no} day {day} {okey}: negative capacity closing={closing}")
                _check(
                    int(rec["prev"]) + int(rec["added"]) - int(rec["overflow"]) - int(rec["used"]) == closing,
                    f"line {line_no} day {day} {okey}: tick conservation mismatch",
                )

    res = audit_trace(rows, "dispatch")
    out = {k: v for k, v in res.items() if k not in ("daily_escrow", "jobs", "paid_goods")}
    out["goods_mode"] = goods_mode
    return out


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
        "job_id": 1, "src": "RE0001", "dest": "RE0002", "pid": "PR074",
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
        "origin_ticks": {"RT01|RE0001": {"prev": 64, "added": 20, "overflow": 0, "used": 0, "closing": 84}},
    }
    ok = audit_goods_trace([base_init, ship_row, del_row], "goods18", sha18, check_ticks=True)
    _check(ok["shipped"] == 1 and ok["goods_escrow_end"] == 0.0, "normal goods18 failed")

    # Fault 1: unknown/out-of-scope product shipped (PR074 under goods8, or PR002 under goods18)
    g8_init = dict(base_init, goods_mode="goods8")
    g8_init.pop("goods_ids"); g8_init.pop("goods_csv_sha256")
    _must_fail("PR074 shipped under goods8", lambda: audit_goods_trace([g8_init, ship_row, del_row], "goods8"))
    bad_pid = json.loads(json.dumps(ship_row))
    bad_pid["shipment"]["jobs"][0]["pid"] = "PR002"
    _must_fail("out-of-scope PR002 under goods18", lambda: audit_goods_trace([base_init, bad_pid, del_row], "goods18", sha18))

    # Fault 2: wrong recipient (total cash conserved = 175.0)
    wr_ship = json.loads(json.dumps(ship_row))
    wr_ship["funds"]["private"]["RE0001"] = 50.0
    wr_ship["funds"]["private"]["RE0003"] = 35.0
    wr_del = json.loads(json.dumps(del_row))
    wr_del["funds"]["private"]["RE0001"] = 51.0
    wr_del["funds"]["private"]["RE0003"] = 35.0
    _must_fail("wrong recipient (total cash conserved)", lambda: audit_goods_trace([base_init, wr_ship, wr_del], "goods18", sha18))

    # Fault 3: capacity overflow (closing < 0)
    ovf_ship = json.loads(json.dumps(ship_row))
    ovf_ship["origin_ticks"]["RT01|RE0001"]["closing"] = -16
    _must_fail("capacity overflow", lambda: audit_goods_trace([base_init, ovf_ship, del_row], "goods18", sha18, check_ticks=True))

    # Fault 4: missing day (reuses 5d-3 R1-2 validator)
    _must_fail(
        "missing day 120",
        lambda: validate_day_sequence([del_row], 119, 2, {"complete": True, "day": 121, "rng": EXPECTED_RNG}),
    )

    # Fault 5: python -O rejected
    proc = subprocess.run(
        [sys.executable, "-O", "-B", str(Path(__file__).resolve()), "--self-test"],
        capture_output=True, text=True, check=False,
    )
    _check(proc.returncode != 0 and "Assertions required" in (proc.stderr + proc.stdout), "python -O not rejected")

    print(f"5e CHECK SELF_TEST PASS (csv8={sha8[:16]} csv18={sha18[:16]} + 6 faults caught)")


def main() -> None:
    if not __debug__:
        raise RuntimeError("Assertions required: do not run with python -O")
    args = sys.argv[1:]
    if args == ["--self-test"]:
        run_self_test()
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
