"""PR #119 All-93-Product Production & Circulation Diagnostic Analyzer (U0-U3).

Pure Python 3 standard library. Read-only over reused #116/#117 F1 & F2 originals.
Does NOT invoke Godot, modify game code, masters, thresholds, existing audits, or Lab.

Usage (from repository root; python -O is rejected):
  python3 -B others/tests/gom_c02c_product_flow_check.py --self-test
  python3 -B others/tests/gom_c02c_product_flow_check.py --run <handoff_extracted_dir> <out_dir> [--funnel-117 <path>]
"""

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

from gom_c02c_mr5b2e1a4a_bulk_network_flow import C as CITIES_24

WINDOWS = [(120, 139), (140, 159), (160, 179), (120, 179)]
ABS_TOL = 1e-6

FIXED_HANDOFF_FILES = {
    "F1": {
        "jsonl": ("F1/F1.jsonl", 157227500, "7fa08d7f231b0ec0d374236ffd423d8e10904fd3c21ca57d807896b30f056897"),
        "log": ("F1/F1.log", 1169, "b2f7fd7860c6fef91bbbb86f8577e2c47bb4c8c9b3d08291222d14321acb3539"),
        "target_code_sha": "08a7264cd7a4fb3d27e9bf8fe197c430b9f52778",
        "capacity_mode": None,
        "expected_shipped": 533,
        "expected_delivered": 483,
        "expected_open_end": 50,
        "expected_salt_shipped": 43,
        "expected_salt_delivered": 40,
        "expected_salt_open_end": 3,
    },
    "F2": {
        "jsonl": ("F2/F2.jsonl", 160825964, "1ca6c4bfa33015b144a38b712ae110c3961ff2c1e709b91162b5f7f68b0dc5d0"),
        "log": ("F2/F2.log", 1169, "669ab5229268ab67dcf7c1c79dd6eb47f40dcb5a12fae3c789268f1bfaca7ee2"),
        "target_code_sha": "46a5e68b837b3c8a810c0a371c49ca6866974086",
        "capacity_mode": "product",
        "expected_shipped": 1041,
        "expected_delivered": 979,
        "expected_open_end": 62,
        "expected_salt_shipped": 43,
        "expected_salt_delivered": 40,
        "expected_salt_open_end": 3,
    },
}
EXPECTED_SEED = 40401
EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
EXPECTED_MASTER = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
EXPECTED_GOODS_SHA = "f5c877f0d32aaf670cefd294c5fed5c30a728b1b39ee1c0f1a5a1f97078ae1d9"
EXPECTED_ROAD_SHA = "ebdc2212f45b87a5801b4df5a85c4a01e6a8617e8b8e200e658596fc125c18e1"
EXPECTED_RNG = 197902706

SALT_PID = "PR006"
SALT_SITES = ("RE0003", "RE0009", "RE0011", "RE0017", "RE0018")
UPSTREAM_FOCUS_PIDS = ("PR062", "PR077", "PR087", "PR018", "PR036", "PR057", "PR088", "PR006")


def _check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _save_csv(path: Path, rows: list[dict], fieldnames: list[str] | None = None) -> None:
    if fieldnames is None:
        fieldnames = list(dict.fromkeys(k for row in rows for k in row))
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames, lineterminator="\n", restval="NA")
        w.writeheader()
        w.writerows(rows)


def _r6(v: float | int | str | None) -> float | int | str:
    if v is None:
        return "NA"
    if isinstance(v, str):
        return v
    if isinstance(v, bool):
        return int(v)
    if isinstance(v, int):
        return v
    if not math.isfinite(v):
        return "NA"
    return round(float(v), 6)


def _r4(v: float | int | str | None) -> float | int | str:
    if v is None:
        return "NA"
    if isinstance(v, str):
        return v
    if isinstance(v, bool):
        return int(v)
    if isinstance(v, float):
        if not math.isfinite(v):
            return "NA"
        return round(v, 4)
    return v


def _pct(num: float, den: float) -> float | str:
    if den <= 1e-12:
        return "NA"
    return round(100.0 * num / den, 4)


def _flow_out_parts(fr: dict) -> dict[str, float]:
    hh = (
        float(fr.get("current_normal_used", 0.0))
        + float(fr.get("current_substitute_used", 0.0))
        + float(fr.get("deferred_normal_used", 0.0))
        + float(fr.get("deferred_substitute_used", 0.0))
    )
    return {
        "hh": hh,
        "proc_in": float(fr.get("processing_input", 0.0)),
        "supp": float(fr.get("supplement_used", 0.0)),
        "maint": float(fr.get("maintenance_used", 0.0)),
        "bus": float(fr.get("business_used", 0.0)),
        "pub": float(fr.get("public_used", 0.0)),
    }


def _flow_out_sum(fr: dict) -> float:
    return sum(_flow_out_parts(fr).values())


def _stock_tuple(row: dict, city: str, pid: str) -> tuple[float, float, float, float]:
    rec = row["stock"].get(city, {}).get(pid)
    if not rec:
        return 0.0, 0.0, 0.0, 0.0
    free = float(rec[0])
    prot = float(rec[2])
    phys = float(rec[3])
    return free, prot, phys, max(0.0, free - prot)


def validate_day_list(days: list[int], expected_start: int = 120, expected_count: int = 60) -> None:
    expected = list(range(expected_start, expected_start + expected_count))
    _check(len(days) == expected_count, f"day count mismatch: got {len(days)} expected {expected_count}")
    _check(len(set(days)) == len(days), f"duplicate days: {[d for d, c in Counter(days).items() if c > 1]}")
    _check(days == expected, f"day sequence mismatch: {days[:5]}..{days[-3:]}")


def classify_movement_state(
    shipped_total_units: int,
    delivered_or_sold_total_units: int,
    npc_bought_units: int,
) -> str:
    """Distinguish confirmed delivery/sale vs in-transit shipment vs NPC-bought (unconfirmed inter-city move)."""
    if delivered_or_sold_total_units > 0:
        return "delivered_or_sold"
    if shipped_total_units > 0:
        return "shipped_not_delivered"
    if npc_bought_units > 0:
        return "npc_bought_unconfirmed"
    return "no_movement"


def classify_f_subtag(
    sell_cd: int,
    buy_cd: int,
    shipped_total_units: int,
    delivered_or_sold_total_units: int,
    npc_bought_units: int,
    same_day_diff_city_pairs: int,
    raw_spread_pos: int,
) -> str:
    """Sub-classify cases where both open sell and buy exist without confirmed delivery/sale."""
    if not (sell_cd > 0 and buy_cd > 0 and delivered_or_sold_total_units == 0):
        return "NA"
    if shipped_total_units > 0:
        return "F_shipped_in_transit"
    if npc_bought_units > 0:
        return "F_npc_bought_unconfirmed"
    if same_day_diff_city_pairs == 0:
        return "F_same_city_only"
    if raw_spread_pos > 0:
        return "F_spread_pos_no_action"
    return "F_diff_city_no_pos_spread"


def classify_product_causes(
    initial_flow: str,
    site_count: int,
    nominal_out: float,
    desired_out: float,
    actual_out: float,
    local_used: float,
    surplus_ge1_cd: int,
    sell_cd: int,
    buy_cd: int,
    raw_spread_pos: int,
    moved_total_units: int,
    input_constrained_days: int,
    has_ext_demand_persistent: bool,
    shipped_total_units: int = 0,
    npc_bought_units: int = 0,
    same_day_diff_city_pairs: int | None = None,
) -> str:
    """Assigns multi-label candidate cause tags A..H (with R1-1 movement & F sub-state separation)."""
    tags: list[str] = []
    if same_day_diff_city_pairs is None:
        same_day_diff_city_pairs = raw_spread_pos
    if site_count == 0 or (initial_flow in ("F", "R") and nominal_out <= 1e-9):
        tags.append("H")
    if site_count > 0:
        if nominal_out > 1e-9 and (nominal_out < 1.0 or (actual_out >= 0.85 * nominal_out and local_used + 1e-6 >= actual_out and has_ext_demand_persistent)):
            # Candidate A: low nominal capacity OR near-full utilization absorbed locally while external demand persists
            if nominal_out < 1.0 or (actual_out >= 0.85 * nominal_out and surplus_ge1_cd == 0 and has_ext_demand_persistent):
                tags.append("A")
        if input_constrained_days > 0 or (desired_out > 1e-9 and actual_out < 0.9 * desired_out):
            tags.append("B")
        if actual_out > 1e-9 and surplus_ge1_cd == 0 and local_used >= actual_out - 1e-6:
            tags.append("C")
        if surplus_ge1_cd > 0 and sell_cd == 0:
            tags.append("D")
        if sell_cd > 0 and buy_cd == 0:
            tags.append("E")
        if sell_cd > 0 and buy_cd > 0 and moved_total_units == 0:
            f_sub = classify_f_subtag(
                sell_cd=sell_cd,
                buy_cd=buy_cd,
                shipped_total_units=shipped_total_units,
                delivered_or_sold_total_units=moved_total_units,
                npc_bought_units=npc_bought_units,
                same_day_diff_city_pairs=same_day_diff_city_pairs,
                raw_spread_pos=raw_spread_pos,
            )
            tag_map = {
                "F_shipped_in_transit": "F_TR",
                "F_npc_bought_unconfirmed": "F_NP",
                "F_same_city_only": "F_SAMECITY",
                "F_spread_pos_no_action": "F",
                "F_diff_city_no_pos_spread": "F_NOSPREAD",
            }
            tags.append(tag_map[f_sub])
    if moved_total_units > 0:
        tags.append("G")
    elif shipped_total_units > 0 and "F_TR" not in tags:
        tags.append("TR")
    elif npc_bought_units > 0 and "F_NP" not in tags:
        tags.append("NP")
    if not tags:
        return "HOLD"
    return "+".join(tags)


def validate_products_rows(products_list: list[dict], expected_count: int | None = 93) -> dict[str, dict]:
    if expected_count is not None:
        _check(len(products_list) == expected_count, f"expected {expected_count} products, got {len(products_list)}")
    products: dict[str, dict] = {}
    for r in products_list:
        pid = r["product_id"]
        _check(pid not in products, f"duplicate product_id in products.csv: {pid}")
        products[pid] = r
    return products


def load_masters(root: Path) -> dict:
    with (root / "data/economy_v1/products.csv").open(encoding="utf-8-sig") as f:
        products_list = list(csv.DictReader(f))
    products = validate_products_rows(products_list, expected_count=93)
    all_pids = sorted(products.keys())
    with (root / "data/economy_v1/mr/infra_goods_18.csv").open(encoding="utf-8-sig") as f:
        infra_18 = {r["pid"] for r in csv.DictReader(f)}
    proc_52 = {pid for pid, r in products.items() if r["processing_output"] not in ("", "0", "0.0")}
    with (root / "data/economy_v1/base_placements.csv").open(encoding="utf-8-sig") as f:
        base_places = list(csv.DictReader(f))
    with (root / "data/economy_v1/processing_placements.csv").open(encoding="utf-8-sig") as f:
        proc_places = list(csv.DictReader(f))
    with (root / "data/routes.csv").open(encoding="utf-8-sig") as f:
        routes = list(csv.DictReader(f))
    adj: dict[str, dict[str, int]] = defaultdict(dict)
    for rt in routes:
        adj[rt["from"]][rt["to"]] = int(rt["days"])
        adj[rt["to"]][rt["from"]] = int(rt["days"])
    return {
        "all_pids": all_pids,
        "products": products,
        "infra_18": infra_18,
        "proc_52": proc_52,
        "base_places": base_places,
        "proc_places": proc_places,
        "adj": adj,
    }


def verify_u0(handoff_dir: Path) -> dict[str, dict]:
    sums_path = handoff_dir / "SHA256SUMS"
    _check(sums_path.is_file(), f"missing SHA256SUMS in {handoff_dir}")
    sums = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        sha, rel = line.split()
        tp = handoff_dir / rel
        _check(tp.is_file() and not tp.is_symlink(), f"missing/invalid handoff file: {tp}")
        got = _sha256_file(tp)
        _check(got == sha, f"SHA256SUMS mismatch for {rel}: {got} != {sha}")
        sums[rel] = got

    out = {}
    for label, spec in FIXED_HANDOFF_FILES.items():
        jr, jsz, jsha = spec["jsonl"]
        lr, lsz, lsha = spec["log"]
        jp, lp = handoff_dir / jr, handoff_dir / lr
        _check(jp.stat().st_size == jsz and sums.get(jr) == jsha, f"{label} JSONL fixed check failed")
        _check(lp.stat().st_size == lsz and sums.get(lr) == lsha, f"{label} log fixed check failed")
        log_txt = lp.read_text(encoding="utf-8")
        _check("ERROR" not in log_txt and "SCRIPT ERROR" not in log_txt and "autonomy PASS 179" in log_txt, f"{label} log check failed")
        out[label] = {"jsonl": jp, "log": lp, "sha256": jsha, "bytes": jsz}
    return out


def analyze_records(
    label: str,
    init: dict,
    records,
    masters: dict,
    *,
    cities=CITIES_24,
    start_day: int = 120,
    day_count: int = 60,
    spec: dict | None = None,
    enforce_fixed_anchors: bool = True,
) -> dict:
    all_pids = masters["all_pids"]
    pid_set = set(all_pids)
    adj = masters["adj"]
    end_day = start_day + day_count - 1

    days: list[int] = []
    footer = None
    # Per-product daily accumulators (index 0..day_count-1)
    p_daily = {pid: [None] * day_count for pid in all_pids}
    # Per-(city, pid) daily site records for production sites and salt tracking
    site_nominal = defaultdict(lambda: [0.0] * day_count)
    site_desired = defaultdict(lambda: [0.0] * day_count)
    site_actual = defaultdict(lambda: [0.0] * day_count)
    site_base_flag = set()
    site_proc_flag = set()
    site_input_bound_days = Counter()
    site_equip_lt1_days = Counter()
    site_supp_lt1_days = Counter()

    # Exact upstream-1 input deficit tracking for recipes
    upstream_deficits = defaultdict(lambda: Counter())  # (pid, input_pid) -> Counter(days_unmet, total_unmet, total_desired, total_used)
    upstream_sites = defaultdict(set)

    # Infra / carrier / relay / merchant flows separated by job/contract ID (no double counting!)
    infra_shipped_jobs = 0
    infra_delivered_jobs = 0
    infra_open_end_jobs = 0
    salt_ship_ids: set[int] = set()
    salt_deliv_ids: set[int] = set()
    salt_open_end_ids: set[int] = set()

    # Per-(city, pid) window conservation tracking
    max_flow_res = 0.0
    max_city_win_res = 0.0
    max_carryover_res = 0.0

    # Site-level daily accumulators for products that actually produce or are in SALT_SITES
    cp_arr_all = defaultdict(lambda: [0] * day_count)
    cp_arr_by_ch: Counter = Counter()  # (dest, pid, ch, win_idx) -> units
    cp_ship_by_src: Counter = Counter()  # (src, pid, ch, win_idx) -> units (ch in bg/direct/relay)

    # Daily city-level balance check state
    prev_end_phys: dict[tuple[str, str], float] = {}
    cp_win_open = {}
    cp_win_in = defaultdict(float)
    cp_win_out = defaultdict(float)
    cp_win_corr = defaultdict(float)
    cp_win_close = {}

    # Salt (PR006) per-site window stats
    salt_site_win = defaultdict(lambda: defaultdict(lambda: {
        "nominal": 0.0, "desired": 0.0, "actual": 0.0, "equip_lt1": 0, "supp_lt1": 0,
        "local_used": 0.0, "arr": 0, "sur_ge1_days": 0, "sell_days": 0,
        "bg_ship_cnt": 0, "bg_arr_cnt": 0, "npc_buy_units": 0, "npc_sell_units": 0,
        "open_phys": None, "close_phys": 0.0,
    }))
    salt_remote_arr = Counter()  # (dest, ch) -> units across window

    # Global per-product production site sets observed in simulation
    prod_cities_by_pid: dict[str, set[str]] = defaultdict(set)
    base_cities_by_pid: dict[str, set[str]] = defaultdict(set)
    proc_cities_by_pid: dict[str, set[str]] = defaultdict(set)

    prev_ev_len = len(init.get("events", []))
    for c in cities:
        for pid in all_pids:
            _fr, _pr, ph, _su = _stock_tuple(init, c, pid)
            prev_end_phys[(c, pid)] = ph

    seen_bg_ship_ids: set[int] = set()
    seen_bg_deliv_ids: set[int] = set()
    seen_relay_deliv_ids: set[int] = set()

    for r in records:
        if "complete" in r:
            footer = r
            continue
        day = int(r["day"])
        days.append(day)
        idx = day - start_day
        _check(0 <= idx < day_count, f"{label}: day out of range: {day}")
        w_idx = min(2, idx // 20)  # 0, 1, 2

        # Verify mode header when running fixed handoff originals
        if enforce_fixed_anchors:
            if label == "F2":
                _check(r.get("capacity_mode") == "product", f"F2 day {day}: missing capacity_mode")
            else:
                _check(r.get("capacity_mode") is None, f"F1 day {day}: unexpected capacity_mode")

        # Initialize daily product buckets
        day_rec = {
            pid: {
                "open": 0.0, "base_nom": 0.0, "base_des": 0.0, "base_out": 0.0,
                "proc_nom": 0.0, "proc_des": 0.0, "proc_out": 0.0,
                "hh": 0.0, "proc_in": 0.0, "supp": 0.0, "maint": 0.0, "bus": 0.0, "pub": 0.0,
                "inc_flow": 0.0, "corr": 0.0, "close_flow": 0.0, "close_phys": 0.0,
                "sur_sum": 0.0, "sur_ge1_cd": 0, "prot_sum": 0.0,
                "sell_cd": 0, "sell_qty": 0, "buy_cd": 0, "buy_qty": 0,
                "diff_city_pairs": 0, "raw_spread_pos": 0, "adj_est_spread_pos": 0,
                "infra_ship": 0, "infra_arr": 0, "infra_open_end": 0,
                "direct_ship": 0, "direct_arr": 0,
                "relay_ship": 0, "relay_arr": 0,
                "npc_buy": 0, "npc_sell": 0, "npc_hold": 0,
                "in_bound_days": 0, "equip_lt1_days": 0, "supp_lt1_days": 0,
                "src_sur_ge1_cd": 0, "src_sell_cd": 0,
            }
            for pid in all_pids
        }
        if True:

            # 1) Production detail (nominal, desired, output, constraints) — NEVER reverse-compute nominal from actual!
            ind = r["detail"]["industry"]
            day_bound_pids: set[str] = set()
            day_equip_lt1_pids: set[str] = set()
            day_supp_lt1_pids: set[str] = set()

            for bkey, bv in (ind.get("base") or {}).items():
                city = bkey.split(":")[0]
                eq_coef = float(bv.get("equipment", 1.0))
                rate_coef = float(bv.get("rate", 1.0))
                sf = float(bv.get("supplement_fraction", 1.0))
                nom_map = bv.get("nominal_outputs") or {}
                out_map = bv.get("outputs") or {}
                for pid, nom_q in nom_map.items():
                    _check(pid in pid_set, f"unknown pid in base: {pid}")
                    nom_f = float(nom_q)
                    des_f = nom_f * eq_coef
                    act_f = float(out_map.get(pid, 0.0))
                    dr = day_rec[pid]
                    dr["base_nom"] += nom_f
                    dr["base_des"] += des_f
                    dr["base_out"] += act_f
                    site_nominal[(city, pid)][idx] += nom_f
                    site_desired[(city, pid)][idx] += des_f
                    site_actual[(city, pid)][idx] += act_f
                    site_base_flag.add((city, pid))
                    prod_cities_by_pid[pid].add(city)
                    base_cities_by_pid[pid].add(city)
                    if eq_coef < 1.0 - 1e-9:
                        day_equip_lt1_pids.add(pid)
                        site_equip_lt1_days[(city, pid)] += 1
                    if sf < 1.0 - 1e-9:
                        day_supp_lt1_pids.add(pid)
                        day_bound_pids.add(pid)
                        site_supp_lt1_days[(city, pid)] += 1
                        site_input_bound_days[(city, pid)] += 1
                    if pid == SALT_PID and city in SALT_SITES:
                        for wk in (w_idx, 3):
                            sw = salt_site_win[city][wk]
                            sw["nominal"] += nom_f
                            sw["desired"] += des_f
                            sw["actual"] += act_f
                            if eq_coef < 1.0 - 1e-9:
                                sw["equip_lt1"] += 1
                            if sf < 1.0 - 1e-9:
                                sw["supp_lt1"] += 1

            for rkey, rv in (ind.get("recipes") or {}).items():
                city = rkey.split(":")[0]
                pid = rv["product_id"]
                _check(pid in pid_set, f"unknown pid in recipe: {pid}")
                nom_f = float(rv.get("nominal", 0.0))
                des_f = float(rv.get("desired", 0.0))
                act_f = float(rv.get("output", 0.0))
                eq_coef = float(rv.get("equipment", 1.0))
                ifrac = float(rv.get("input_fraction", 1.0))
                dr = day_rec[pid]
                dr["proc_nom"] += nom_f
                dr["proc_des"] += des_f
                dr["proc_out"] += act_f
                site_nominal[(city, pid)][idx] += nom_f
                site_desired[(city, pid)][idx] += des_f
                site_actual[(city, pid)][idx] += act_f
                site_proc_flag.add((city, pid))
                prod_cities_by_pid[pid].add(city)
                proc_cities_by_pid[pid].add(city)
                if eq_coef < 1.0 - 1e-9:
                    day_equip_lt1_pids.add(pid)
                    site_equip_lt1_days[(city, pid)] += 1
                if ifrac < 1.0 - 1e-9:
                    day_bound_pids.add(pid)
                    site_input_bound_days[(city, pid)] += 1
                # Upstream-1 tracking for focus goods
                if pid in UPSTREAM_FOCUS_PIDS:
                    upstream_sites[pid].add(rkey)
                    for in_pid, iv in (rv.get("inputs") or {}).items():
                        uc = upstream_deficits[(pid, in_pid)]
                        unmet_q = float(iv.get("unmet", 0.0))
                        uc["desired"] += float(iv.get("desired", 0.0))
                        uc["used"] += float(iv.get("used", 0.0))
                        uc["unmet"] += unmet_q
                        if unmet_q > 1e-9:
                            uc["unmet_site_days"] += 1

            for pid in day_bound_pids:
                day_rec[pid]["in_bound_days"] = 1
            for pid in day_equip_lt1_pids:
                day_rec[pid]["equip_lt1_days"] = 1
            for pid in day_supp_lt1_pids:
                day_rec[pid]["supp_lt1_days"] = 1

            # 2) Transport events (deduplicated by job/contract ID — NEVER double-count relay edges!)
            s = r["shipment"]
            t = r["received"]
            for j in s["jobs"]:
                jid = int(j["job_id"])
                _check(jid not in seen_bg_ship_ids, f"{label} day {day}: dup bg ship job_id={jid}")
                seen_bg_ship_ids.add(jid)
                pid = j["pid"]
                qty = int(j["quantity"])
                day_rec[pid]["infra_ship"] += qty
                cp_ship_by_src[(j["src"], pid, "infra", w_idx)] += qty
                cp_ship_by_src[(j["src"], pid, "infra", 3)] += qty
                infra_shipped_jobs += 1
                if pid == SALT_PID:
                    salt_ship_ids.add(jid)
                    if j["src"] in SALT_SITES:
                        for wk in (w_idx, 3):
                            salt_site_win[j["src"]][wk]["bg_ship_cnt"] += qty

            for j in t["jobs"]:
                jid = int(j["job_id"])
                _check(jid not in seen_bg_deliv_ids, f"{label} day {day}: dup bg deliv job_id={jid}")
                seen_bg_deliv_ids.add(jid)
                pid = j["pid"]
                qty = int(j["quantity"])
                day_rec[pid]["infra_arr"] += qty
                cp_arr_all[(j["dest"], pid)][idx] += qty
                cp_arr_by_ch[(j["dest"], pid, "infra", w_idx)] += qty
                cp_arr_by_ch[(j["dest"], pid, "infra", 3)] += qty
                infra_delivered_jobs += 1
                if pid == SALT_PID:
                    salt_deliv_ids.add(jid)
                    salt_remote_arr[(j["dest"], "infra")] += qty
                    if j["src"] in SALT_SITES:
                        for wk in (w_idx, 3):
                            salt_site_win[j["src"]][wk]["bg_arr_cnt"] += qty

            for j in r["bg"].values():
                day_rec[j["pid"]]["infra_open_end"] += int(j["quantity"])
            if day == end_day:
                infra_open_end_jobs = sum(int(j["quantity"]) for j in r["bg"].values())
                salt_open_end_ids = {int(j["job_id"]) for j in r["bg"].values() if j["pid"] == SALT_PID}

            # Direct carrier shipments & arrivals
            for e in r["npc"]:
                if "trip" in e:
                    trip = e["trip"]
                    for j in trip["jobs"]:
                        pid = j["pid"]
                        qty = int(j["quantity"])
                        day_rec[pid]["direct_ship"] += qty
                        cp_ship_by_src[(j["src"], pid, "direct", w_idx)] += qty
                        cp_ship_by_src[(j["src"], pid, "direct", 3)] += qty
                elif "side" in e:
                    pid = e["pid"]
                    qty = int(e["quantity"])
                    if e["side"] == "sell":
                        # City sells to NPC => NPC buys
                        day_rec[pid]["npc_buy"] += qty
                        if pid == SALT_PID and e["city"] in SALT_SITES:
                            for wk in (w_idx, 3):
                                salt_site_win[e["city"]][wk]["npc_buy_units"] += qty
                    elif e["side"] == "buy":
                        # City buys from NPC => NPC sells (arrival)
                        day_rec[pid]["npc_sell"] += qty
                        cp_arr_all[(e["city"], pid)][idx] += qty
                        cp_arr_by_ch[(e["city"], pid, "merchant", w_idx)] += qty
                        cp_arr_by_ch[(e["city"], pid, "merchant", 3)] += qty
                        if pid == SALT_PID:
                            salt_remote_arr[(e["city"], "merchant")] += qty
                            if e["city"] in SALT_SITES:
                                for wk in (w_idx, 3):
                                    salt_site_win[e["city"]][wk]["npc_sell_units"] += qty

            for ev in r["arrivals"]:
                for j in ev["trip"]["jobs"]:
                    pid = j["pid"]
                    qty = int(j["quantity"])
                    day_rec[pid]["direct_arr"] += qty
                    cp_arr_all[(j["dest"], pid)][idx] += qty
                    cp_arr_by_ch[(j["dest"], pid, "direct", w_idx)] += qty
                    cp_arr_by_ch[(j["dest"], pid, "direct", 3)] += qty
                    if pid == SALT_PID:
                        salt_remote_arr[(j["dest"], "direct")] += qty

            new_evs = r["events"][prev_ev_len:]
            prev_ev_len = len(r["events"])
            for ev in new_evs:
                ek = ev.get("event")
                cid = int(ev["id"])
                ct = r["contracts"].get(str(cid))
                if not ct:
                    continue
                if ek == "accept":
                    pid = ct["pid"]
                    qty = int(ct["quantity"])
                    day_rec[pid]["relay_ship"] += qty
                    cp_ship_by_src[(ct["src"], pid, "relay", w_idx)] += qty
                    cp_ship_by_src[(ct["src"], pid, "relay", 3)] += qty
                elif ek == "deliver":
                    _check(cid not in seen_relay_deliv_ids, f"{label} day {day}: dup relay deliver id={cid}")
                    seen_relay_deliv_ids.add(cid)
                    pid = ct["pid"]
                    qty = int(ct["quantity"])
                    day_rec[pid]["relay_arr"] += qty
                    cp_arr_all[(ct["dest"], pid)][idx] += qty
                    cp_arr_by_ch[(ct["dest"], pid, "relay", w_idx)] += qty
                    cp_arr_by_ch[(ct["dest"], pid, "relay", 3)] += qty
                    if pid == SALT_PID:
                        salt_remote_arr[(ct["dest"], "relay")] += qty

            # NPC self-owned holdings at EOD
            for lots_map in (r.get("npc_lots") or {}).values():
                for hp, lot_list in lots_map.items():
                    if hp in day_rec:
                        day_rec[hp]["npc_hold"] += sum(int(x["quantity"]) for x in lot_list)

            # Per-(city, pid) daily transport deltas for exact carryover & window conservation
            bg_ship_cp: Counter = Counter()
            post_ship_cp: Counter = Counter()
            for j in s["jobs"]:
                bg_ship_cp[(j["src"], j["pid"])] += int(j["quantity"])
            for e in r["npc"]:
                if "trip" in e:
                    for j in e["trip"]["jobs"]:
                        post_ship_cp[(j["src"], j["pid"])] += int(j["quantity"])
                elif e.get("side") == "sell":
                    post_ship_cp[(e["city"], e["pid"])] += int(e["quantity"])
            for ev in new_evs:
                if ev.get("event") == "accept":
                    ct = r["contracts"].get(str(ev["id"]))
                    if ct:
                        post_ship_cp[(ct["src"], ct["pid"])] += int(ct["quantity"])

            # 3) Per-city flows & post-arrival stock conservation check
            # Exact daily order: prev_end_phys -> -bg_ship -> flows.opening -> (prod+inc+corr-local_used) -> flows.closing -> +arrivals -direct/relay/npc_buy -> end_phys
            flows = r["flows"]
            for c in cities:
                cmap = flows[c]
                for fpid in cmap:
                    _check(fpid in pid_set, f"{label} day {day}: unknown pid in flows[{c}]: {fpid}")
                for pid in all_pids:
                    fr = cmap.get(pid)
                    free, prot, phys, sur = _stock_tuple(r, c, pid)
                    dr = day_rec[pid]
                    dr["close_phys"] += phys
                    dr["sur_sum"] += sur
                    dr["prot_sum"] += prot
                    if sur >= 1.0:
                        dr["sur_ge1_cd"] += 1
                        if c in prod_cities_by_pid[pid]:
                            dr["src_sur_ge1_cd"] += 1
                        if pid == SALT_PID and c in SALT_SITES:
                            for wk in (w_idx, 3):
                                salt_site_win[c][wk]["sur_ge1_days"] += 1
                    arr_today = cp_arr_all[(c, pid)][idx]
                    bg_s_today = bg_ship_cp.get((c, pid), 0)
                    post_s_today = post_ship_cp.get((c, pid), 0)
                    if fr:
                        op = float(fr.get("opening", 0.0))
                        bo = float(fr.get("base_output", 0.0))
                        po = float(fr.get("processing_output", 0.0))
                        inc_f = float(fr.get("incoming", 0.0))
                        corr = float(fr.get("correction", 0.0))
                        cl_f = float(fr.get("closing", 0.0))
                        parts = _flow_out_parts(fr)
                        out_s = sum(parts.values())
                        f_res = (op + bo + po + inc_f + corr - out_s) - cl_f
                        if abs(f_res) > max_flow_res:
                            max_flow_res = abs(f_res)
                        # Carryover check: prev_end_phys - bg_ship_today == flows.opening
                        co_res = (prev_end_phys[(c, pid)] - bg_s_today) - op
                        if abs(co_res) > max_carryover_res:
                            max_carryover_res = abs(co_res)
                        # Window accounting (use true start-of-day prev_end_phys for opening)
                        for wk in (w_idx, 3):
                            key_w = (c, pid, wk)
                            if key_w not in cp_win_open:
                                cp_win_open[key_w] = prev_end_phys[(c, pid)]
                            cp_win_in[key_w] += bo + po + inc_f + arr_today
                            cp_win_out[key_w] += out_s + bg_s_today + post_s_today
                            cp_win_corr[key_w] += corr
                            cp_win_close[key_w] = phys
                        dr["open"] += prev_end_phys[(c, pid)]
                        dr["hh"] += parts["hh"]
                        dr["proc_in"] += parts["proc_in"]
                        dr["supp"] += parts["supp"]
                        dr["maint"] += parts["maint"]
                        dr["bus"] += parts["bus"]
                        dr["pub"] += parts["pub"]
                        dr["inc_flow"] += inc_f
                        dr["corr"] += corr
                        dr["close_flow"] += cl_f
                        if pid == SALT_PID and c in SALT_SITES:
                            for wk in (w_idx, 3):
                                sw = salt_site_win[c][wk]
                                if sw["open_phys"] is None:
                                    sw["open_phys"] = prev_end_phys[(c, pid)]
                                sw["local_used"] += out_s
                                sw["arr"] += arr_today
                                sw["close_phys"] = phys
                    else:
                        for wk in (w_idx, 3):
                            key_w = (c, pid, wk)
                            if key_w not in cp_win_open:
                                cp_win_open[key_w] = prev_end_phys[(c, pid)]
                            cp_win_in[key_w] += arr_today
                            cp_win_out[key_w] += bg_s_today + post_s_today
                            cp_win_close[key_w] = phys
                    prev_end_phys[(c, pid)] = phys

            # 4) EOD book orders & same-day cross-city spread check
            sells_by_pid: dict[str, list[tuple[str, int, float]]] = defaultdict(list)
            buys_by_pid: dict[str, list[tuple[str, int, float]]] = defaultdict(list)
            for key, (_oid, qty, price, _issued) in r["book"].items():
                city, purpose, pid, side = key.split("/")
                if qty <= 0 or pid not in pid_set:
                    continue
                if side == "sell" and purpose == "free":
                    sells_by_pid[pid].append((city, int(qty), float(price)))
                elif side == "buy":
                    buys_by_pid[pid].append((city, int(qty), float(price)))
            for pid in all_pids:
                sl = sells_by_pid.get(pid, [])
                bl = buys_by_pid.get(pid, [])
                s_cities = {c for c, q_, _ in sl if q_ >= 1}
                b_cities = {c for c, q_, _ in bl if q_ >= 1}
                dr = day_rec[pid]
                dr["sell_cd"] = len(s_cities)
                dr["sell_qty"] = sum(q_ for _, q_, _ in sl)
                dr["buy_cd"] = len(b_cities)
                dr["buy_qty"] = sum(q_ for _, q_, _ in bl)
                dr["src_sell_cd"] = len(s_cities & prod_cities_by_pid[pid])
                if pid == SALT_PID:
                    for sc in s_cities:
                        if sc in SALT_SITES:
                            for wk in (w_idx, 3):
                                salt_site_win[sc][wk]["sell_days"] += 1
                diff_pairs = 0
                raw_pos = 0
                adj_pos = 0
                for sc, _sq, ask in sl:
                    for bc, _bq, bid in bl:
                        if sc == bc:
                            continue
                        diff_pairs += 1
                        if bid > ask:
                            raw_pos += 1
                        if bc in adj[sc]:
                            # Conservative fixed approx: dynamic rank_mult/tax not saved in book
                            if bid * 0.97 - ask - 2.0 * adj[sc][bc] > 0:
                                adj_pos += 1
                dr["diff_city_pairs"] = diff_pairs
                dr["raw_spread_pos"] = raw_pos
                dr["adj_est_spread_pos"] = adj_pos

            for pid in all_pids:
                p_daily[pid][idx] = day_rec[pid]

    validate_day_list(days, start_day, day_count)
    _check(footer and footer.get("complete") is True and footer.get("day") == end_day, f"{label}: bad footer")
    if enforce_fixed_anchors:
        _check(spec is not None, f"{label}: missing spec")
        _check(footer.get("rng") == EXPECTED_RNG, f"{label}: rng mismatch")
        _check(infra_shipped_jobs == spec["expected_shipped"], f"{label}: infra shipped {infra_shipped_jobs} != {spec['expected_shipped']}")
        _check(infra_delivered_jobs == spec["expected_delivered"], f"{label}: infra delivered {infra_delivered_jobs} != {spec['expected_delivered']}")
        _check(infra_open_end_jobs == spec["expected_open_end"], f"{label}: infra open_end {infra_open_end_jobs} != {spec['expected_open_end']}")
        _check(len(salt_ship_ids) == spec["expected_salt_shipped"], f"{label}: salt shipped {len(salt_ship_ids)}")
        _check(len(salt_deliv_ids) == spec["expected_salt_delivered"], f"{label}: salt delivered {len(salt_deliv_ids)}")
        _check(len(salt_open_end_ids) == spec["expected_salt_open_end"], f"{label}: salt open_end {len(salt_open_end_ids)}")

    # Verify per-(city, pid, window) conservation residual
    for key_w, op in cp_win_open.items():
        res = (op + cp_win_in[key_w] + cp_win_corr[key_w] - cp_win_out[key_w]) - cp_win_close[key_w]
        if abs(res) > max_city_win_res:
            max_city_win_res = abs(res)
    _check(max_flow_res < ABS_TOL, f"{label}: flow residual too large: {max_flow_res}")
    _check(max_carryover_res < ABS_TOL, f"{label}: carryover residual too large: {max_carryover_res}")
    _check(max_city_win_res < ABS_TOL, f"{label}: city window residual too large: {max_city_win_res}")

    return {
        "label": label,
        "footer_rng": footer.get("rng"),
        "infra_shipped": infra_shipped_jobs,
        "infra_delivered": infra_delivered_jobs,
        "infra_open_end": infra_open_end_jobs,
        "salt_shipped": len(salt_ship_ids),
        "salt_delivered": len(salt_deliv_ids),
        "salt_open_end": len(salt_open_end_ids),
        "max_flow_res": max_flow_res,
        "max_carryover_res": max_carryover_res,
        "max_city_win_res": max_city_win_res,
        "p_daily": p_daily,
        "site_nominal": site_nominal,
        "site_desired": site_desired,
        "site_actual": site_actual,
        "site_base_flag": site_base_flag,
        "site_proc_flag": site_proc_flag,
        "site_input_bound_days": site_input_bound_days,
        "site_equip_lt1_days": site_equip_lt1_days,
        "site_supp_lt1_days": site_supp_lt1_days,
        "prod_cities_by_pid": prod_cities_by_pid,
        "base_cities_by_pid": base_cities_by_pid,
        "proc_cities_by_pid": proc_cities_by_pid,
        "upstream_deficits": upstream_deficits,
        "upstream_sites": upstream_sites,
        "salt_site_win": salt_site_win,
        "salt_remote_arr": dict(salt_remote_arr),
        "cp_ship_by_src": dict(cp_ship_by_src),
        "cp_arr_by_ch": dict(cp_arr_by_ch),
        "cp_win_open": dict(cp_win_open),
        "cp_win_in": dict(cp_win_in),
        "cp_win_out": dict(cp_win_out),
        "cp_win_corr": dict(cp_win_corr),
        "cp_win_close": dict(cp_win_close),
    }


def analyze_run(label: str, jp: Path, masters: dict) -> dict:
    spec = FIXED_HANDOFF_FILES[label]
    with jp.open(encoding="utf-8") as f:
        header = json.loads(next(f))
        _check(header["seed"] == EXPECTED_SEED, f"{label}: seed mismatch")
        _check(header["geo"] == EXPECTED_GEO, f"{label}: geo mismatch")
        _check(header["master"]["fingerprint"] == EXPECTED_MASTER, f"{label}: master mismatch")
        init = header["initial"]
        _check(init["day"] == 119, f"{label}: init day != 119")
        q = (init.get("launch") or {}).get("queue") or {}
        _check(q.get("goods_csv_sha256") == EXPECTED_GOODS_SHA, f"{label}: goods sha mismatch")
        _check(q.get("road_levels_csv_sha256") == EXPECTED_ROAD_SHA, f"{label}: road sha mismatch")
        _check(q.get("capacity_mode") == spec["capacity_mode"], f"{label}: capacity_mode mismatch")
        return analyze_records(
            label,
            init,
            (json.loads(line) for line in f),
            masters,
            cities=CITIES_24,
            start_day=120,
            day_count=60,
            spec=spec,
            enforce_fixed_anchors=True,
        )


def write_outputs(results: dict[str, dict], u0_meta: dict[str, dict], masters: dict, out_dir: Path, funnel_117_path: Path | None) -> dict:
    out_dir.mkdir(parents=True, exist_ok=True)
    prefix = "gom_c02c_product_flow_"
    products = masters["products"]
    all_pids = masters["all_pids"]
    infra_18 = masters["infra_18"]
    proc_52 = masters["proc_52"]

    # 1. products.csv (93 products x 4 windows x 2 conditions = 744 unique rows)
    prod_rows: list[dict] = []
    seen_keys: set[tuple[str, str, int, int]] = set()
    for label in ("F1", "F2"):
        r = results[label]
        for pid in all_pids:
            pm = products[pid]
            seq = r["p_daily"][pid]
            all_sites = sorted(r["prod_cities_by_pid"].get(pid, set()))
            b_sites = sorted(r["base_cities_by_pid"].get(pid, set()))
            p_sites = sorted(r["proc_cities_by_pid"].get(pid, set()))
            for lo, hi in WINDOWS:
                key = (label, pid, lo, hi)
                _check(key not in seen_keys, f"duplicate key in products.csv: {key}")
                seen_keys.add(key)
                sl = seq[lo - 120:hi - 119]
                op = sl[0]["open"]
                cl_flow = sl[-1]["close_flow"]
                cl_phys = sl[-1]["close_phys"]
                b_nom = sum(x["base_nom"] for x in sl)
                b_des = sum(x["base_des"] for x in sl)
                b_out = sum(x["base_out"] for x in sl)
                p_nom = sum(x["proc_nom"] for x in sl)
                p_des = sum(x["proc_des"] for x in sl)
                p_out = sum(x["proc_out"] for x in sl)
                tot_nom = b_nom + p_nom
                tot_des = b_des + p_des
                tot_out = b_out + p_out
                hh = sum(x["hh"] for x in sl)
                pin = sum(x["proc_in"] for x in sl)
                supp = sum(x["supp"] for x in sl)
                maint = sum(x["maint"] for x in sl)
                bus = sum(x["bus"] for x in sl)
                pub = sum(x["pub"] for x in sl)
                loc_used = hh + pin + supp + maint + bus + pub
                inc_f = sum(x["inc_flow"] for x in sl)
                corr = sum(x["corr"] for x in sl)
                sur_ge1 = sum(x["sur_ge1_cd"] for x in sl)
                sell_cd = sum(x["sell_cd"] for x in sl)
                buy_cd = sum(x["buy_cd"] for x in sl)
                diff_pairs = sum(x["diff_city_pairs"] for x in sl)
                raw_pos = sum(x["raw_spread_pos"] for x in sl)
                adj_pos = sum(x["adj_est_spread_pos"] for x in sl)
                in_ship = sum(x["infra_ship"] for x in sl)
                in_arr = sum(x["infra_arr"] for x in sl)
                dir_ship = sum(x["direct_ship"] for x in sl)
                dir_arr = sum(x["direct_arr"] for x in sl)
                rel_ship = sum(x["relay_ship"] for x in sl)
                rel_arr = sum(x["relay_arr"] for x in sl)
                npc_b = sum(x["npc_buy"] for x in sl)
                npc_s = sum(x["npc_sell"] for x in sl)
                shipped_tot = in_ship + dir_ship + rel_ship
                moved_tot = in_arr + dir_arr + rel_arr + npc_s
                move_state = classify_movement_state(shipped_tot, moved_tot, npc_b)
                f_subtag = classify_f_subtag(
                    sell_cd=sell_cd,
                    buy_cd=buy_cd,
                    shipped_total_units=shipped_tot,
                    delivered_or_sold_total_units=moved_tot,
                    npc_bought_units=npc_b,
                    same_day_diff_city_pairs=diff_pairs,
                    raw_spread_pos=raw_pos,
                )
                in_bound_d = sum(x["in_bound_days"] for x in sl)
                eq_lt1_d = sum(x["equip_lt1_days"] for x in sl)
                sp_lt1_d = sum(x["supp_lt1_days"] for x in sl)
                cause = classify_product_causes(
                    initial_flow=pm["initial_flow"],
                    site_count=len(all_sites),
                    nominal_out=tot_nom,
                    desired_out=tot_des,
                    actual_out=tot_out,
                    local_used=loc_used,
                    surplus_ge1_cd=sur_ge1,
                    sell_cd=sell_cd,
                    buy_cd=buy_cd,
                    raw_spread_pos=raw_pos,
                    moved_total_units=moved_tot,
                    input_constrained_days=in_bound_d,
                    has_ext_demand_persistent=(buy_cd >= (hi - lo + 1) // 2),
                    shipped_total_units=shipped_tot,
                    npc_bought_units=npc_b,
                    same_day_diff_city_pairs=diff_pairs,
                )
                group = "both_i18_p52" if (pid in infra_18 and pid in proc_52) else ("infra18_only" if pid in infra_18 else ("proc52_only" if pid in proc_52 else "outside_28"))
                prod_rows.append({
                    "label": label, "pid": pid, "name": pm["name"],
                    "initial_flow": pm["initial_flow"],
                    "logistics_class": pm["logistics_class"],
                    "carry_size": pm["carry_size"],
                    "base_price": pm["base_price"],
                    "in_infra18": int(pid in infra_18),
                    "in_proc52": int(pid in proc_52),
                    "cohort_group": group,
                    "has_base_site": int(bool(b_sites)),
                    "has_proc_site": int(bool(p_sites)),
                    "site_count": len(all_sites),
                    "base_site_count": len(b_sites),
                    "proc_site_count": len(p_sites),
                    "lo": lo, "hi": hi,
                    "opening_24c": _r6(op),
                    "nominal_out_total": _r6(tot_nom) if all_sites else "NA",
                    "desired_out_total": _r6(tot_des) if all_sites else "NA",
                    "actual_out_total": _r6(tot_out),
                    "util_vs_nominal_pct": _pct(tot_out, tot_nom) if all_sites else "NA",
                    "util_vs_desired_pct": _pct(tot_out, tot_des) if all_sites else "NA",
                    "equip_lt1_days": eq_lt1_d if all_sites else "NA",
                    "input_bound_days": in_bound_d if all_sites else "NA",
                    "supp_lt1_days": sp_lt1_d if b_sites else "NA",
                    "hh_used": _r6(hh), "proc_input_used": _r6(pin), "supp_used": _r6(supp),
                    "maint_used": _r6(maint), "business_used": _r6(bus), "public_used": _r6(pub),
                    "local_used_total": _r6(loc_used),
                    "net_out_minus_local": _r6(tot_out - loc_used),
                    "flow_incoming": _r6(inc_f), "correction": _r6(corr),
                    "closing_midday_flow": _r6(cl_flow),
                    "closing_end_stock": _r6(cl_phys),
                    "stock_drawdown": _r6(op - cl_phys),
                    "surplus_ge1_cd": sur_ge1,
                    "src_surplus_ge1_cd": sum(x["src_sur_ge1_cd"] for x in sl),
                    "open_sell_cd_eod": sell_cd,
                    "src_open_sell_cd_eod": sum(x["src_sell_cd"] for x in sl),
                    "open_buy_cd_eod": buy_cd,
                    "open_buy_qty_sum_eod": sum(x["buy_qty"] for x in sl),
                    "same_day_diff_city_pair_days": diff_pairs,
                    "book_raw_spread_pos_pair_days": raw_pos,
                    "book_adj_est_spread_pos_pair_days": adj_pos,
                    "infra_ship_units": in_ship, "infra_arr_units": in_arr,
                    "infra_open_end_units": sl[-1]["infra_open_end"],
                    "direct_ship_units": dir_ship, "direct_arr_units": dir_arr,
                    "relay_ship_units": rel_ship, "relay_arr_units": rel_arr,
                    "npc_bought_units": npc_b, "npc_sold_units": npc_s,
                    "npc_hold_end_units": sl[-1]["npc_hold"],
                    "shipped_total_units": shipped_tot,
                    "delivered_or_sold_total_units": moved_tot,
                    "moved_arr_total_units": moved_tot,
                    "in_transit_or_unarrived_flag": int(shipped_tot > 0 and moved_tot == 0),
                    "npc_bought_only_flag": int(npc_b > 0 and shipped_tot == 0 and moved_tot == 0),
                    "movement_state": move_state,
                    "f_subtag": f_subtag,
                    "cause_candidates": cause,
                })
    _check(len(prod_rows) == 93 * 4 * 2, f"expected 744 rows in products.csv, got {len(prod_rows)}")
    _save_csv(out_dir / f"{prefix}products.csv", prod_rows)

    # 2. sites.csv (all production site x product x condition 60d totals)
    site_rows: list[dict] = []
    for label in ("F1", "F2"):
        r = results[label]
        all_site_keys = sorted(r["site_base_flag"] | r["site_proc_flag"])
        for city, pid in all_site_keys:
            nom_s = sum(r["site_nominal"][(city, pid)])
            des_s = sum(r["site_desired"][(city, pid)])
            act_s = sum(r["site_actual"][(city, pid)])
            site_rows.append({
                "label": label, "city": city, "pid": pid, "name": products[pid]["name"],
                "site_type": "both" if ((city, pid) in r["site_base_flag"] and (city, pid) in r["site_proc_flag"]) else ("base" if (city, pid) in r["site_base_flag"] else "proc"),
                "nominal_out_60d": _r6(nom_s),
                "desired_out_60d": _r6(des_s),
                "actual_out_60d": _r6(act_s),
                "util_vs_nominal_pct": _pct(act_s, nom_s),
                "equip_lt1_days": r["site_equip_lt1_days"].get((city, pid), 0),
                "input_bound_days": r["site_input_bound_days"].get((city, pid), 0),
                "supp_lt1_days": r["site_supp_lt1_days"].get((city, pid), 0),
                "ship_infra_60d": r["cp_ship_by_src"].get((city, pid, "infra", 3), 0),
                "ship_direct_60d": r["cp_ship_by_src"].get((city, pid, "direct", 3), 0),
                "ship_relay_60d": r["cp_ship_by_src"].get((city, pid, "relay", 3), 0),
            })
    _save_csv(out_dir / f"{prefix}sites.csv", site_rows)

    # 3. salt.csv (PR006 all 5 sites x 4 windows x 2 conditions)
    salt_rows: list[dict] = []
    for label in ("F1", "F2"):
        r = results[label]
        for city in SALT_SITES:
            for wk, (lo, hi) in enumerate(WINDOWS):
                sw = r["salt_site_win"][city][wk]
                salt_rows.append({
                    "label": label, "city": city, "lo": lo, "hi": hi,
                    "open_phys": _r6(sw["open_phys"]),
                    "nominal_out": _r6(sw["nominal"]),
                    "desired_out": _r6(sw["desired"]),
                    "actual_out": _r6(sw["actual"]),
                    "util_vs_nominal_pct": _pct(sw["actual"], sw["nominal"]),
                    "equip_lt1_days": sw["equip_lt1"],
                    "supp_lt1_days": sw["supp_lt1"],
                    "local_used": _r6(sw["local_used"]),
                    "out_minus_local": _r6(sw["actual"] - sw["local_used"]),
                    "arr_total": sw["arr"],
                    "close_phys": _r6(sw["close_phys"]),
                    "surplus_ge1_days": sw["sur_ge1_days"],
                    "open_sell_days_eod": sw["sell_days"],
                    "infra_ship_cnt": sw["bg_ship_cnt"],
                    "infra_arr_cnt": sw["bg_arr_cnt"],
                    "npc_buy_units": sw["npc_buy_units"],
                    "npc_sell_units": sw["npc_sell_units"],
                })
    _save_csv(out_dir / f"{prefix}salt.csv", salt_rows)

    # 4. upstream.csv (upstream-1 input deficits for focus goods)
    up_rows: list[dict] = []
    for label in ("F1", "F2"):
        r = results[label]
        for (pid, in_pid), cnt in sorted(r["upstream_deficits"].items()):
            up_rows.append({
                "label": label, "pid": pid, "name": products[pid]["name"],
                "input_pid": in_pid, "input_name": products[in_pid]["name"],
                "site_count": len(r["upstream_sites"][pid]),
                "desired_sum": _r6(cnt["desired"]),
                "used_sum": _r6(cnt["used"]),
                "unmet_sum": _r6(cnt["unmet"]),
                "unmet_site_days": cnt["unmet_site_days"],
            })
    _save_csv(out_dir / f"{prefix}upstream.csv", up_rows)

    # 5. Cross-check against #117 funnel.csv (52 processed goods)
    funnel_diffs = []
    if funnel_117_path is not None and funnel_117_path.is_file():
        with funnel_117_path.open(encoding="utf-8") as f:
            f117 = {(r["label"], r["pid"]): r for r in csv.DictReader(f)}
        prod_60_map = {(r["label"], r["pid"]): r for r in prod_rows if r["lo"] == 120 and r["hi"] == 179}
        _check(len(f117) == 104, f"expected 104 rows in #117 funnel.csv, got {len(f117)}")
        for (lab, pid), ref in sorted(f117.items()):
            cur = prod_60_map[(lab, pid)]
            checks = [
                ("output", float(ref["output_24c"]), float(cur["actual_out_total"])),
                ("surplus_ge1_cd", int(ref["surplus_ge1_city_days"]), int(cur["surplus_ge1_cd"])),
                ("open_sell_cd", int(ref["open_sell_city_days"]), int(cur["open_sell_cd_eod"])),
                ("open_buy_cd", int(ref["open_buy_city_days"]), int(cur["open_buy_cd_eod"])),
                ("npc_bought", int(ref["npc_bought_units"]), int(cur["npc_bought_units"])),
                ("npc_sold", int(ref["npc_sold_units"]), int(cur["npc_sold_units"])),
            ]
            for metric, ev, av in checks:
                if abs(ev - av) > 1e-4:
                    funnel_diffs.append({"label": lab, "pid": pid, "metric": metric, "ref_117": ev, "actual_119": av})
    _check(not funnel_diffs, f"#117 funnel cross-check mismatches: {funnel_diffs[:10]}")

    # 6. u0_anchors.csv
    anchor_rows = []
    for label in ("F1", "F2"):
        r = results[label]
        spec = FIXED_HANDOFF_FILES[label]
        m = u0_meta[label]
        anchor_rows.append({
            "label": label,
            "target_code_sha": spec["target_code_sha"],
            "jsonl_bytes": m["bytes"],
            "jsonl_sha256": m["sha256"],
            "seed": EXPECTED_SEED,
            "days": "120..179 (60)",
            "final_rng": r["footer_rng"],
            "infra_shipped": r["infra_shipped"],
            "infra_delivered": r["infra_delivered"],
            "infra_open_end": r["infra_open_end"],
            "salt_shipped": r["salt_shipped"],
            "salt_delivered": r["salt_delivered"],
            "salt_open_end": r["salt_open_end"],
            "products_rows": 93 * 4,
            "max_flow_residual": f"{r['max_flow_res']:.2e}",
            "max_carryover_residual": f"{r['max_carryover_res']:.2e}",
            "max_city_window_residual": f"{r['max_city_win_res']:.2e}",
            "funnel_117_diff_count": len(funnel_diffs),
        })
    _save_csv(out_dir / f"{prefix}u0_anchors.csv", anchor_rows)

    return {"products_rows": len(prod_rows), "sites_rows": len(site_rows), "funnel_117_diffs": len(funnel_diffs)}


def _assert_raises(fn, label: str) -> None:
    try:
        fn()
    except AssertionError:
        return
    raise AssertionError(f"expected AssertionError for {label}")


def _make_fake_masters() -> dict:
    return {
        "all_pids": ["PR001", "PR002"],
        "products": {
            "PR001": {"product_id": "PR001", "name": "Test1", "initial_flow": "A", "logistics_class": "B", "carry_size": "1", "base_price": "10", "processing_output": "0"},
            "PR002": {"product_id": "PR002", "name": "Test2", "initial_flow": "A", "logistics_class": "G", "carry_size": "1", "base_price": "20", "processing_output": "1"},
        },
        "infra_18": {"PR001"},
        "proc_52": {"PR002"},
        "base_places": [],
        "proc_places": [],
        "adj": {"C1": {"C2": 1}, "C2": {"C1": 1}},
    }


def _make_day_row(
    day: int,
    *,
    flows: dict | None = None,
    stock: dict | None = None,
    base: dict | None = None,
    recipes: dict | None = None,
    bg_ship: list | None = None,
    bg_deliv: list | None = None,
    bg_open: dict | None = None,
    npc: list | None = None,
    arrivals: list | None = None,
    events: list | None = None,
    contracts: dict | None = None,
    npc_lots: dict | None = None,
    book: dict | None = None,
) -> dict:
    return {
        "day": day,
        "detail": {"industry": {"base": base or {}, "recipes": recipes or {}}},
        "shipment": {"jobs": bg_ship or []},
        "received": {"jobs": bg_deliv or []},
        "bg": bg_open or {},
        "npc": npc or [],
        "arrivals": arrivals or [],
        "events": events or [],
        "contracts": contracts or {},
        "npc_lots": npc_lots or {},
        "flows": flows or {"C1": {}, "C2": {}},
        "stock": stock or {"C1": {}, "C2": {}},
        "book": book or {},
    }


def run_self_test() -> None:
    _check(__debug__, "Assertions required")

    # 1. Day sequence (missing / duplicate / short)
    validate_day_list([120, 121, 122], 120, 3)
    for bad in ([120, 122, 123], [120, 120, 121], [120, 121]):
        _assert_raises(lambda b=bad: validate_day_list(b, 120, 3), f"bad days {bad}")

    # 2. Duplicate product_id rejection in master validation
    _assert_raises(
        lambda: validate_products_rows([{"product_id": "PR001"}, {"product_id": "PR001"}], expected_count=None),
        "duplicate product_id",
    )

    # 3. Movement state & F sub-classification & cause tags (R1-1)
    _check(classify_movement_state(0, 1, 0) == "delivered_or_sold", "move delivered")
    _check(classify_movement_state(1, 0, 0) == "shipped_not_delivered", "move shipped not delivered")
    _check(classify_movement_state(0, 0, 1) == "npc_bought_unconfirmed", "move npc bought unconfirmed")
    _check(classify_movement_state(0, 0, 0) == "no_movement", "move none")

    t_unplaced = classify_product_causes("F", 0, 0.0, 0.0, 0.0, 0.0, 0, 0, 0, 0, 0, 0, False)
    _check("H" in t_unplaced and "G" not in t_unplaced, f"unplaced wrong: {t_unplaced}")

    t_placed_bound = classify_product_causes("A", 1, 0.96, 0.96, 0.0, 0.0, 0, 0, 0, 0, 0, 60, False)
    _check("A" in t_placed_bound and "B" in t_placed_bound and "H" not in t_placed_bound, f"placed bound wrong: {t_placed_bound}")

    t_local_abs = classify_product_causes("A", 1, 18.0, 18.0, 7.4, 9.3, 0, 0, 57, 0, 0, 37, True)
    _check("B" in t_local_abs and "C" in t_local_abs, f"local abs wrong: {t_local_abs}")

    t_no_buyer = classify_product_causes("A", 1, 21.6, 21.6, 7.6, 2.57, 60, 60, 0, 0, 0, 17, False)
    _check("E" in t_no_buyer and "D" not in t_no_buyer, f"no buyer wrong: {t_no_buyer}")

    t_surplus_no_sell = classify_product_causes("A", 1, 10.0, 10.0, 5.0, 1.0, 10, 0, 5, 0, 0, 0, False)
    _check("D" in t_surplus_no_sell, f"surplus no sell wrong: {t_surplus_no_sell}")

    # F sub-states: spread>0 vs no spread (diff city) vs same city vs shipped-in-transit vs npc-bought-unconfirmed
    t_f_spread = classify_product_causes("A", 1, 10.0, 5.0, 5.0, 1.0, 10, 10, 10, 5, 0, 0, False, shipped_total_units=0, npc_bought_units=0, same_day_diff_city_pairs=5)
    _check(t_f_spread == "F", f"F spread wrong: {t_f_spread}")
    t_f_nospread = classify_product_causes("A", 1, 10.0, 5.0, 5.0, 1.0, 10, 10, 10, 0, 0, 0, False, shipped_total_units=0, npc_bought_units=0, same_day_diff_city_pairs=3)
    _check(t_f_nospread == "F_NOSPREAD", f"F nospread wrong: {t_f_nospread}")
    t_f_samecity = classify_product_causes("A", 1, 10.0, 5.0, 5.0, 1.0, 10, 10, 10, 0, 0, 0, False, shipped_total_units=0, npc_bought_units=0, same_day_diff_city_pairs=0)
    _check(t_f_samecity == "F_SAMECITY", f"F samecity wrong: {t_f_samecity}")
    t_f_tr = classify_product_causes("A", 1, 10.0, 5.0, 5.0, 1.0, 10, 10, 10, 5, 0, 0, False, shipped_total_units=1, npc_bought_units=0, same_day_diff_city_pairs=5)
    _check(t_f_tr == "F_TR", f"F_TR wrong: {t_f_tr}")
    t_f_np = classify_product_causes("A", 1, 10.0, 5.0, 5.0, 1.0, 10, 10, 10, 5, 0, 0, False, shipped_total_units=0, npc_bought_units=1, same_day_diff_city_pairs=5)
    _check(t_f_np == "F_NP", f"F_NP wrong: {t_f_np}")
    t_traded = classify_product_causes("A", 5, 100.0, 60.0, 40.0, 20.0, 120, 100, 300, 200, 40, 20, True)
    _check("G" in t_traded, f"traded wrong: {t_traded}")

    # 4. NA vs explicit 0 distinction & missing flow field summation
    _check(_r6(None) == "NA" and _r6(math.nan) == "NA" and _r6(0.0) == 0.0, "NA vs 0 failed")
    _check(_pct(0.0, 0.0) == "NA" and _pct(0.0, 10.0) == 0.0, "pct NA vs 0 failed")
    fr = {"current_normal_used": 1.0, "current_substitute_used": 0.5, "processing_input": 2.0, "maintenance_used": 0.25}
    _check(abs(_flow_out_sum(fr) - 3.75) < 1e-9, "flow_out_sum mismatch")

    # 5. Artificial end-to-end tests through REAL analyze_records() (R1-2)
    fm = _make_fake_masters()
    init_base = {
        "events": [],
        "stock": {
            "C1": {"PR001": [10.0, 0.0, 0.0, 10.0], "PR002": [2.0, 0.0, 0.0, 2.0]},
            "C2": {"PR001": [0.0, 0.0, 0.0, 0.0], "PR002": [0.0, 0.0, 0.0, 0.0]},
        },
    }

    # 5a. Opening stock drawdown (C1 PR001: 10 -> -3 hh -> 7) + arrival stock increase (C2 PR002: 0 -> +5 infra_arr -> 5)
    #     + partial delivery & relay across window boundary (Day 139 -> Day 140)
    d139 = _make_day_row(
        139,
        base={"C1:B": {"equipment": 1.0, "rate": 1.0, "supplement_fraction": 1.0, "nominal_outputs": {"PR001": 0.0}, "outputs": {"PR001": 0.0}}},
        bg_ship=[{"job_id": 1, "src": "C1", "dest": "C2", "pid": "PR001", "quantity": 2}],
        bg_deliv=[{"job_id": 2, "src": "C1", "dest": "C2", "pid": "PR002", "quantity": 5}],
        bg_open={"1": {"job_id": 1, "src": "C1", "dest": "C2", "pid": "PR001", "quantity": 2}},
        npc=[{"side": "sell", "city": "C1", "pid": "PR002", "quantity": 1}],
        events=[{"event": "accept", "id": 100}],
        contracts={"100": {"src": "C1", "dest": "C2", "pid": "PR001", "quantity": 1}},
        flows={
            "C1": {
                "PR001": {"opening": 8.0, "current_normal_used": 3.0, "closing": 5.0},
                "PR002": {"opening": 2.0, "closing": 2.0},
            },
            "C2": {
                "PR001": {"opening": 0.0, "closing": 0.0},
                "PR002": {"opening": 0.0, "closing": 0.0},
            },
        },
        stock={
            "C1": {"PR001": [4.0, 0.0, 0.0, 4.0], "PR002": [1.0, 0.0, 0.0, 1.0]},
            "C2": {"PR001": [0.0, 0.0, 0.0, 0.0], "PR002": [5.0, 0.0, 0.0, 5.0]},
        },
        book={
            "C1/free/PR001/sell": [1, 4, 10.0, 139],
            "C2/free/PR001/buy": [2, 2, 10.0, 139],  # diff-city, zero spread (bid == ask)
        },
    )
    d140 = _make_day_row(
        140,
        bg_deliv=[{"job_id": 1, "src": "C1", "dest": "C2", "pid": "PR001", "quantity": 2}],
        events=[{"event": "accept", "id": 100}, {"event": "deliver", "id": 100}],
        contracts={"100": {"src": "C1", "dest": "C2", "pid": "PR001", "quantity": 1}},
        flows={
            "C1": {
                "PR001": {"opening": 4.0, "closing": 4.0},
                "PR002": {"opening": 1.0, "closing": 1.0},
            },
            "C2": {
                "PR001": {"opening": 0.0, "closing": 0.0},
                "PR002": {"opening": 5.0, "closing": 5.0},
            },
        },
        stock={
            "C1": {"PR001": [4.0, 0.0, 0.0, 4.0], "PR002": [1.0, 0.0, 0.0, 1.0]},
            "C2": {"PR001": [3.0, 0.0, 0.0, 3.0], "PR002": [5.0, 0.0, 0.0, 5.0]},
        },
    )
    res_art = analyze_records(
        "ART",
        init_base,
        [d139, d140, {"complete": True, "day": 140, "rng": 0}],
        fm,
        cities=("C1", "C2"),
        start_day=139,
        day_count=2,
        enforce_fixed_anchors=False,
    )
    _check(res_art["max_flow_res"] < ABS_TOL and res_art["max_city_win_res"] < ABS_TOL, "art residuals should be 0")
    p1_d0, p1_d1 = res_art["p_daily"]["PR001"]
    p2_d0 = res_art["p_daily"]["PR002"][0]
    _check(p1_d0["infra_ship"] == 2 and p1_d0["infra_arr"] == 0 and p1_d0["relay_ship"] == 1 and p1_d0["relay_arr"] == 0, "d139 ship/arr split wrong")
    _check(p1_d1["infra_arr"] == 2 and p1_d1["relay_arr"] == 1, "d140 cross-window delivery wrong")
    _check(p1_d0["diff_city_pairs"] == 1 and p1_d0["raw_spread_pos"] == 0, "diff-city zero-spread tracking wrong")
    _check(p2_d0["npc_buy"] == 1 and p2_d0["npc_sell"] == 0 and p2_d0["infra_arr"] == 5, "npc_buy vs infra_arr wrong")
    _check(classify_movement_state(p1_d0["infra_ship"] + p1_d0["relay_ship"], 0, 0) == "shipped_not_delivered", "d139 PR001 movement_state wrong")
    _check(classify_movement_state(0, 0, p2_d0["npc_buy"]) == "npc_bought_unconfirmed", "d139 PR002 npc_bought movement_state wrong")
    # Opening stock drawdown on C1 PR001: 10 -> 4
    _check(abs(res_art["cp_win_open"][("C1", "PR001", 3)] - 10.0) < 1e-9 and abs(res_art["cp_win_close"][("C1", "PR001", 3)] - 4.0) < 1e-9, "opening drawdown mismatch")
    # Arrival stock increase on C2 PR002: 0 -> 5
    _check(abs(res_art["cp_win_open"][("C2", "PR002", 3)] - 0.0) < 1e-9 and abs(res_art["cp_win_close"][("C2", "PR002", 3)] - 5.0) < 1e-9, "arrival stock increase mismatch")

    # 5b. Unknown product ID rejection in flows / base / recipes
    d_unk_flow = _make_day_row(139, flows={"C1": {"PR999": {"opening": 0.0, "closing": 0.0}}, "C2": {}})
    _assert_raises(
        lambda: analyze_records("UNK_FLOW", init_base, [d_unk_flow, {"complete": True, "day": 139}], fm, cities=("C1", "C2"), start_day=139, day_count=1, enforce_fixed_anchors=False),
        "unknown pid in flows",
    )
    d_unk_base = _make_day_row(139, base={"C1:B": {"nominal_outputs": {"PR999": 1.0}}})
    _assert_raises(
        lambda: analyze_records("UNK_BASE", init_base, [d_unk_base, {"complete": True, "day": 139}], fm, cities=("C1", "C2"), start_day=139, day_count=1, enforce_fixed_anchors=False),
        "unknown pid in base",
    )
    d_unk_rec = _make_day_row(139, recipes={"C1:R": {"product_id": "PR999", "nominal": 1.0}})
    _assert_raises(
        lambda: analyze_records("UNK_REC", init_base, [d_unk_rec, {"complete": True, "day": 139}], fm, cities=("C1", "C2"), start_day=139, day_count=1, enforce_fixed_anchors=False),
        "unknown pid in recipes",
    )

    # 5c. Injected flow residual MUST be rejected
    d_res = _make_day_row(
        139,
        flows={"C1": {"PR001": {"opening": 10.0, "current_normal_used": 3.0, "closing": 7.5}}, "C2": {}},
        stock={"C1": {"PR001": [7.5, 0.0, 0.0, 7.5]}, "C2": {}},
    )
    _assert_raises(
        lambda: analyze_records("BAD_RES", init_base, [d_res, {"complete": True, "day": 139}], fm, cities=("C1", "C2"), start_day=139, day_count=1, enforce_fixed_anchors=False),
        "injected flow residual",
    )

    # 5d. Double-counted transport (duplicate bg ship ID & duplicate relay deliver ID) MUST be rejected
    d_dup_bg = _make_day_row(
        139,
        bg_ship=[
            {"job_id": 99, "src": "C1", "dest": "C2", "pid": "PR001", "quantity": 1},
            {"job_id": 99, "src": "C1", "dest": "C2", "pid": "PR001", "quantity": 1},
        ],
    )
    _assert_raises(
        lambda: analyze_records("DUP_BG", init_base, [d_dup_bg, {"complete": True, "day": 139}], fm, cities=("C1", "C2"), start_day=139, day_count=1, enforce_fixed_anchors=False),
        "duplicate bg ship id",
    )
    d_dup_rel = _make_day_row(
        139,
        events=[{"event": "deliver", "id": 100}, {"event": "deliver", "id": 100}],
        contracts={"100": {"src": "C1", "dest": "C2", "pid": "PR001", "quantity": 1}},
    )
    _assert_raises(
        lambda: analyze_records("DUP_REL", init_base, [d_dup_rel, {"complete": True, "day": 139}], fm, cities=("C1", "C2"), start_day=139, day_count=1, enforce_fixed_anchors=False),
        "duplicate relay deliver id",
    )

    print("PR119 PRODUCT-FLOW CHECK SELF-TEST PASS (day-seq, dup/unknown-pid, move-state, F-subtags, NA-vs-0, drawdown, arrival, cross-window-relay, residual-inject, dup-transport)")


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__, file=sys.stderr)
        return 2
    if args == ["--self-test"]:
        run_self_test()
        return 0
    if args[0] == "--run":
        _check(len(args) in (3, 5), "usage: --run <handoff_extracted_dir> <out_dir> [--funnel-117 <path>]")
        handoff_dir = Path(args[1])
        out_dir = Path(args[2])
        funnel_117 = Path(args[4]) if len(args) == 5 and args[3] == "--funnel-117" else None
        masters = load_masters(REPO_ROOT)
        u0_meta = verify_u0(handoff_dir)
        results = {}
        for label in ("F1", "F2"):
            results[label] = analyze_run(label, u0_meta[label]["jsonl"], masters)
        stats = write_outputs(results, u0_meta, masters, out_dir, funnel_117)
        print(json.dumps({
            "stats": stats,
            "F1": {k: results["F1"][k] for k in ("infra_shipped", "infra_delivered", "infra_open_end", "salt_shipped", "salt_delivered", "salt_open_end", "max_flow_res", "max_carryover_res", "max_city_win_res")},
            "F2": {k: results["F2"][k] for k in ("infra_shipped", "infra_delivered", "infra_open_end", "salt_shipped", "salt_delivered", "salt_open_end", "max_flow_res", "max_carryover_res", "max_city_win_res")},
        }, ensure_ascii=False, indent=2))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
