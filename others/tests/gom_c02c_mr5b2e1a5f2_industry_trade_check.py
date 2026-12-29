"""PR #117 MR-5b-2e-1a-5f-2 Industry-to-Trade read-only diagnostic analyzer (U0b-U3).

Pure Python 3 standard library. Does NOT invoke Godot, modify game code, masters,
existing audits, Economy Test Lab, or #116 deliverables.

Usage (from repository root; python -O is rejected):
  python3 -B others/tests/gom_c02c_mr5b2e1a5f2_industry_trade_check.py --self-test
  python3 -B others/tests/gom_c02c_mr5b2e1a5f2_industry_trade_check.py --run <handoff_extracted_dir> <out_dir> [--archive <gom_5f2_handoff.tar.gz>]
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

from gom_c02c_mr5b2d_logistics_evaluation_check import opportunity as player_opportunity
from gom_c02c_mr5b2e1a3_carrier_evaluation_metrics import fill, opportunities
from gom_c02c_mr5b2e1a4a_bulk_network_flow import C as CITIES_24
from gom_c02c_mr5b2e1a5d2_infra_origin_audit import NPC_ROLES
from gom_c02c_mr5b2e1b1_tool_supply_model import limits

WINDOWS = [(120, 139), (140, 159), (160, 179), (120, 179)]
ABS_TOL = 1e-6

FIXED_ARCHIVE_SHA256 = "ab19718988c72d9c888358629933c5dd29f213a66902543c0e0883d56720bb59"
FIXED_HANDOFF_FILES = {
    "F1": {
        "jsonl": ("F1/F1.jsonl", 157227500, "7fa08d7f231b0ec0d374236ffd423d8e10904fd3c21ca57d807896b30f056897"),
        "log": ("F1/F1.log", 1169, "b2f7fd7860c6fef91bbbb86f8577e2c47bb4c8c9b3d08291222d14321acb3539"),
        "target_code_sha": "08a7264cd7a4fb3d27e9bf8fe197c430b9f52778",
        "capacity_mode": None,
        "expected_shipped": 533,
        "expected_delivered": 483,
        "expected_open_end": 50,
        "expected_opp_item_days": 71,
        "expected_opp_days": 46,
        "expected_npc_cash_change": 323.3392,
    },
    "F2": {
        "jsonl": ("F2/F2.jsonl", 160825964, "1ca6c4bfa33015b144a38b712ae110c3961ff2c1e709b91162b5f7f68b0dc5d0"),
        "log": ("F2/F2.log", 1169, "669ab5229268ab67dcf7c1c79dd6eb47f40dcb5a12fae3c789268f1bfaca7ee2"),
        "target_code_sha": "46a5e68b837b3c8a810c0a371c49ca6866974086",
        "capacity_mode": "product",
        "expected_shipped": 1041,
        "expected_delivered": 979,
        "expected_open_end": 62,
        "expected_opp_item_days": 74,
        "expected_opp_days": 46,
        "expected_npc_cash_change": -115.3503,
    },
}
EXPECTED_SEED = 40401
EXPECTED_GEO = "a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55"
EXPECTED_MASTER = "54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2"
EXPECTED_GOODS_SHA = "f5c877f0d32aaf670cefd294c5fed5c30a728b1b39ee1c0f1a5a1f97078ae1d9"
EXPECTED_ROAD_SHA = "ebdc2212f45b87a5801b4df5a85c4a01e6a8617e8b8e200e658596fc125c18e1"
EXPECTED_RNG = 197902706

IRON_PURPOSE = "industry:RE0016:IRON"
TIN_PURPOSE = "industry:RE0016:TIN"
COPPER_PURPOSE = "industry:RE0016:COPPER"
REP_NON_IRON_PROCESSED = "PR015"  # Wine (class G, outside infra_goods_18, traded 4->4 in both F1 & F2)
FOCUS_PIDS = ("PR052", "PR053", "PR036", "PR057", "PR088", REP_NON_IRON_PROCESSED)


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


def _r6(v: float | int | str) -> float | int | str:
    if isinstance(v, str) or v is None:
        return "NA" if v is None else v
    if isinstance(v, bool):
        return int(v)
    if isinstance(v, int):
        return v
    if not math.isfinite(v):
        return "NA"
    return round(float(v), 6)


def _r4(v: float | int | str) -> float | int | str:
    if isinstance(v, str) or v is None:
        return "NA" if v is None else v
    if isinstance(v, float):
        if not math.isfinite(v):
            return "NA"
        return round(v, 4)
    return v


def _max_streak(flags: list[bool]) -> int:
    best = cur = 0
    for fl in flags:
        if fl:
            cur += 1
            if cur > best:
                best = cur
        else:
            cur = 0
    return best


def _load_masters(root: Path) -> dict:
    with (root / "data/economy_v1/products.csv").open(encoding="utf-8-sig") as f:
        products = {r["product_id"]: r for r in csv.DictReader(f)}
    processed_pids = sorted(
        pid for pid, r in products.items() if r["processing_output"] not in ("", "0", "0.0")
    )
    sizes = {pid: int(r["carry_size"]) for pid, r in products.items() if r["carry_size"] not in ("", None)}
    with (root / "data/economy_v1/cities.csv").open(encoding="utf-8-sig") as f:
        cities = {r["city_id"]: r for r in csv.DictReader(f)}
    with (root / "data/routes.csv").open(encoding="utf-8-sig") as f:
        routes = list(csv.DictReader(f))
    with (root / "data/economy_v1/mr/infra_goods_18.csv").open(encoding="utf-8-sig") as f:
        infra_18 = {r["pid"] for r in csv.DictReader(f)}
    # Build adjacent edge map with base travel/toll/tax rates matching mr4_trade / world.gd approximation check
    adj: dict[str, dict[str, dict]] = defaultdict(dict)
    for rt in routes:
        a, b = rt["from"], rt["to"]
        days = int(rt["days"])
        ra = int(cities[a]["rank_candidate"])
        rb = int(cities[b]["rank_candidate"])
        # Route rank_mult and toll/tax check: exact rates depend on city state; store route metadata
        adj[a][b] = {"edge": rt["route_id"], "days": days, "src_rank": ra, "dest_rank": rb}
        adj[b][a] = {"edge": rt["route_id"], "days": days, "src_rank": rb, "dest_rank": ra}
    return {
        "products": products,
        "processed_pids": processed_pids,
        "sizes": sizes,
        "cities": cities,
        "routes": routes,
        "infra_18": infra_18,
        "adj": adj,
    }


def validate_day_list(days: list[int], expected_start: int = 120, expected_count: int = 60) -> None:
    expected = list(range(expected_start, expected_start + expected_count))
    _check(len(days) == expected_count, f"day count mismatch: got {len(days)} expected {expected_count}")
    _check(len(set(days)) == len(days), f"duplicate days detected: {[d for d, c in Counter(days).items() if c > 1]}")
    _check(days == expected, f"day sequence mismatch: got {days[:5]}..{days[-3:]} expected {expected[0]}..{expected[-1]}")


def classify_re0016_arrival_purpose(purpose: str) -> str:
    """Strictly separates IRON arrivals from TIN, COPPER, household, and other purposes."""
    if purpose == IRON_PURPOSE:
        return "IRON"
    if purpose == TIN_PURPOSE:
        return "TIN"
    if purpose == COPPER_PURPOSE:
        return "COPPER"
    if purpose == "household":
        return "household"
    return "other"


def classify_coal_bound_day(
    sur14: float,
    sur01: float,
    bg_iron: int,
    buy_iron: int,
    sell_14: int,
    pre_alloc_ticks: int,
    close_ticks: int,
    ship_non_iron_ticks: int,
    resume_ticks: int,
    cost_ticks: int = 80,
) -> str:
    """Classifies a RE0016 IRON coal-bound day without overclaiming rt14_capacity_short from closing<80 alone."""
    if sur14 < 1.0 and sur01 < 1.0:
        return "source_shortage"
    if bg_iron > 0:
        return "in_transit_or_waiting_delay"
    if buy_iron < 1:
        return "no_open_iron_buy_order"
    if sell_14 < 1:
        return "no_open_re0014_sell_order"
    if pre_alloc_ticks < cost_ticks:
        return "rt14_pre_alloc_short_candidate"
    if close_ticks < cost_ticks and resume_ticks > 0 and ship_non_iron_ticks == 0:
        return "rt14_resume_consumed_candidate"
    if close_ticks < cost_ticks and (ship_non_iron_ticks > 0 or resume_ticks > 0):
        return "same_product_competition_or_capacity_candidate"
    return "cause_unconfirmed"


def sum_self_owned_fifo_cost(npc_lots: dict, actor: str) -> float:
    """Sums FIFO cost of NPC self-owned cargo ONLY (delegated carrier/relay cargo is excluded)."""
    total = 0.0
    for lots in (npc_lots.get(actor) or {}).values():
        for lot in lots:
            total += float(lot["cost"]) * float(lot["quantity"])
    return total


def reconcile_npc_day(
    actor: str,
    cash_start: float,
    cash_end: float,
    self_cost_start: float,
    self_cost_end: float,
    npc_events_day: list[dict],
    arrivals_day: list[dict],
    relay_events_day: list[dict],
) -> dict[str, float]:
    """Decomposes one NPC's daily cash flow and FIFO inventory change without double counting."""
    merchant_sales_gross = 0.0
    merchant_sale_tax = 0.0
    merchant_sales_net = 0.0
    merchant_purchases = 0.0
    merchant_cogs = 0.0
    merchant_travel = 0.0
    carrier_fare = 0.0
    carrier_reward = 0.0
    relay_revenue_paid = 0.0
    relay_cost_paid = 0.0

    for e in npc_events_day:
        if e.get("actor") != actor:
            continue
        if "side" in e:
            if e["side"] == "buy":
                # City buys from NPC => NPC sells
                gross = float(e["gross"])
                tax = float(e.get("tax", 0.0))
                merchant_sales_gross += gross
                merchant_sale_tax += tax
                merchant_sales_net += gross - tax
                for lot in e.get("fifo") or []:
                    merchant_cogs += float(lot["cost"]) * float(lot["quantity"])
            elif e["side"] == "sell":
                # City sells to NPC => NPC buys
                merchant_purchases += float(e["gross"])
            else:
                raise AssertionError(f"unexpected npc trade side: {e.get('side')}")
        elif "trip" in e:
            carrier_fare += float(e["trip"]["fare"]["total"])
        elif "edge" in e:
            merchant_travel += float(e["total"])

    for ev in arrivals_day:
        if ev.get("actor") != actor:
            continue
        for j in ev["trip"]["jobs"]:
            carrier_reward += float(j["reward"])

    for ev in relay_events_day:
        for src_ref, dst_ref, amt, _kind in ev.get("legs") or []:
            amt_f = float(amt)
            if src_ref[0] == "npc" and src_ref[1] == actor:
                relay_cost_paid += amt_f
            if dst_ref[0] == "npc" and dst_ref[1] == actor:
                relay_revenue_paid += amt_f

    cash_change = cash_end - cash_start
    decomposed = (
        merchant_sales_net
        - merchant_purchases
        - merchant_travel
        + carrier_reward
        - carrier_fare
        + relay_revenue_paid
        - relay_cost_paid
    )
    other_cash_flow = cash_change - decomposed
    self_cost_change = self_cost_end - self_cost_start
    fifo_residual = self_cost_change - (merchant_purchases - merchant_cogs)
    return {
        "cash_change": cash_change,
        "self_cost_change": self_cost_change,
        "partial_asset_change": cash_change + self_cost_change,
        "merchant_sales_gross": merchant_sales_gross,
        "merchant_sale_tax": merchant_sale_tax,
        "merchant_sales_net": merchant_sales_net,
        "merchant_purchases": merchant_purchases,
        "merchant_cogs": merchant_cogs,
        "merchant_gross_margin": merchant_sales_net - merchant_cogs,
        "merchant_travel": merchant_travel,
        "carrier_reward": carrier_reward,
        "carrier_fare": carrier_fare,
        "relay_revenue_paid": relay_revenue_paid,
        "relay_cost_paid": relay_cost_paid,
        "other_cash_flow": other_cash_flow,
        "fifo_residual": fifo_residual,
    }


def _verify_u0b_files(handoff_dir: Path, archive_path: Path | None = None) -> dict[str, dict]:
    if archive_path is not None:
        got_arc = _sha256_file(archive_path)
        _check(got_arc == FIXED_ARCHIVE_SHA256, f"archive sha256 mismatch: {got_arc}")
    sums_path = handoff_dir / "SHA256SUMS"
    _check(sums_path.is_file(), f"missing SHA256SUMS in {handoff_dir}")
    verified_sums = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        exp_sha, rel = line.split()
        target = handoff_dir / rel
        _check(target.is_file() and not target.is_symlink(), f"invalid handoff entry: {target}")
        got_sha = _sha256_file(target)
        _check(got_sha == exp_sha, f"SHA256SUMS mismatch for {rel}: {got_sha} != {exp_sha}")
        verified_sums[rel] = got_sha

    meta_out = {}
    for label, spec in FIXED_HANDOFF_FILES.items():
        j_rel, j_sz, j_sha = spec["jsonl"]
        l_rel, l_sz, l_sha = spec["log"]
        jp, lp = handoff_dir / j_rel, handoff_dir / l_rel
        _check(jp.stat().st_size == j_sz and verified_sums.get(j_rel) == j_sha, f"{label} JSONL fixed check failed")
        _check(lp.stat().st_size == l_sz and verified_sums.get(l_rel) == l_sha, f"{label} log fixed check failed")
        log_txt = lp.read_text(encoding="utf-8")
        _check("ERROR" not in log_txt and "SCRIPT ERROR" not in log_txt, f"{label} log has errors")
        _check("autonomy PASS 179" in log_txt, f"{label} log missing autonomy PASS 179")
        meta_p = handoff_dir / label / "meta.json"
        meta = json.loads(meta_p.read_text(encoding="utf-8")) if meta_p.is_file() else {}
        if meta:
            _check(meta["target_code_sha"] == spec["target_code_sha"], f"{label} meta target_code_sha mismatch")
            _check(meta["seed"] == EXPECTED_SEED and meta["updates"] == 60 and meta["pass_day"] == 179, f"{label} meta mismatch")
            _check(meta["exit_code"] == 0 and meta["error_count"] == 0, f"{label} meta exit/err mismatch")
        meta_out[label] = {"jsonl": jp, "log": lp, "meta": meta, "jsonl_sha": j_sha, "jsonl_bytes": j_sz}
    return meta_out


def _flow_sum_out(f_rec: dict) -> float:
    return (
        float(f_rec.get("current_normal_used", 0.0))
        + float(f_rec.get("current_substitute_used", 0.0))
        + float(f_rec.get("deferred_normal_used", 0.0))
        + float(f_rec.get("deferred_substitute_used", 0.0))
        + float(f_rec.get("business_used", 0.0))
        + float(f_rec.get("public_used", 0.0))
        + float(f_rec.get("maintenance_used", 0.0))
        + float(f_rec.get("supplement_used", 0.0))
        + float(f_rec.get("processing_input", 0.0))
    )


def _surplus(row: dict, city: str, pid: str) -> tuple[float, float, float, float]:
    """Returns (free, protected, physical, surplus_ge0)."""
    rec = row["stock"][city].get(pid)
    if not rec:
        return 0.0, 0.0, 0.0, 0.0
    free = float(rec[0])
    prot = float(rec[2])
    phys = float(rec[3])
    return free, prot, phys, max(0.0, free - prot)


def _has_adj_profitable_pair_book(book: dict, masters: dict, pid: str, city_tax_approx: float = 0.03) -> bool:
    """Checks whether ANY same-day book pair for pid has positive spread before dynamic city state multipliers.

    NOTE: Exact dynamic rank_mult/toll/tax are not stored in `book` for untraded routes; we use a lower-bound
    conservative check: bid * (1 - 0.05) - ask - 1.9 * days > 0 OR raw spread bid - ask > 0 tracked separately.
    Here we compute BOTH raw_spread_pos (bid > ask) and adj_est_pos (bid * (1-tax) - ask - 2.0 * days > 0).
    """
    return False  # Replaced by direct pair scan inside analyze_run


def analyze_run(label: str, jp: Path, masters: dict) -> dict:
    spec = FIXED_HANDOFF_FILES[label]
    processed_pids = masters["processed_pids"]
    processed_set = set(processed_pids)
    infra_18 = masters["infra_18"]
    adj = masters["adj"]
    products = masters["products"]

    days: list[int] = []
    footer = None
    header = None

    # Accumulators (indexed 0..59 for days 120..179)
    shipped_total = 0
    delivered_total = 0
    open_end_total = 0
    known_series: list[dict] = []
    opp_by_dest_pid: dict[tuple[str, str], dict] = {}
    player_opp_days_detail: list[dict] = []

    re0016_inputs_daily: dict[str, list[dict]] = {"PR052": [], "PR053": []}
    coal_trace_rows: list[dict] = []
    smith_daily: list[dict] = []
    staple_daily: list[dict] = []
    city_staple_daily: dict[str, list[tuple[float, float]]] = {c: [] for c in CITIES_24}

    # All 52 processed goods funnel daily rows
    proc_daily: dict[str, list[dict]] = {pid: [] for pid in processed_pids}
    # Add PR053 to focus funnel tracking
    focus_daily: dict[str, list[dict]] = {pid: [] for pid in FOCUS_PIDS}

    npc_daily: dict[str, list[dict]] = {a: [] for a in NPC_ROLES}
    carrier_profit_day: dict[str, list[float]] = {a: [0.0] * 60 for a in NPC_ROLES}
    relay_profit_day: dict[str, list[float]] = {a: [0.0] * 60 for a in NPC_ROLES}
    seen_delivered_relay: set[str] = set()
    end_npc_lots: dict = {}
    end_npc_fleet: dict = {}
    end_carrier_pending_reward: dict[str, float] = Counter()
    npc_intel_summary = Counter()

    # Exact flow conservation check
    max_flow_residual = 0.0
    max_npc_cash_residual = 0.0
    max_npc_fifo_residual = 0.0

    # Track NPC same-pair trades for player opportunity comparison
    npc_pair_bought: Counter = Counter()  # (dest, pid) -> qty bought when player dest matches
    npc_pair_plan_days: Counter = Counter()

    # R1-1 maintenance diagnostics (PR057/PR088)
    maint_diag = {
        pid: {
            "morning_buy_open": 0,
            "eod_buy_open": 0,
            "slot_count_day179": 0,
            "slot_max_unmet": 0.0,
            "slot_proj90_max": 0.0,
            "slot_proj90_ge1_city_days": 0,
            "city_unmet_max": 0.0,
            "city_unmet_ge1_city_days": 0,
            "city_proj90_net_ge1_city_days": 0,
            "city_proj90_net_ge1_cities": set(),
            "day179_unmet_sum": 0.0,
        }
        for pid in ("PR057", "PR088")
    }

    with jp.open(encoding="utf-8") as f:
        header = json.loads(next(f))
        _check(header["seed"] == EXPECTED_SEED, f"{label}: seed mismatch")
        _check(header["geo"] == EXPECTED_GEO, f"{label}: geo mismatch")
        _check(header["master"]["fingerprint"] == EXPECTED_MASTER, f"{label}: master mismatch")
        init = header["initial"]
        _check(init["day"] == 119, f"{label}: initial day != 119")
        q = (init.get("launch") or {}).get("queue") or {}
        _check(q.get("goods_csv_sha256") == EXPECTED_GOODS_SHA, f"{label}: goods_csv_sha256 mismatch")
        _check(q.get("road_levels_csv_sha256") == EXPECTED_ROAD_SHA, f"{label}: road_levels_csv_sha256 mismatch")
        _check(q.get("mode") == "i7" and q.get("payment_mode") == "dispatch", f"{label}: mode/payment mismatch")
        _check(q.get("capacity_mode") == spec["capacity_mode"], f"{label}: capacity_mode mismatch: {q.get('capacity_mode')}")

        prev = init
        prev_events_len = len(init.get("events", []))
        prev_npc_cash = {a["id"]: float(a["cash"]) for a in init["fleet"]}
        prev_npc_cost = {a: sum_self_owned_fifo_cost(init.get("npc_lots") or {}, a) for a in NPC_ROLES}
        prev_open_end = len(init.get("bg") or {})

        for line in f:
            r = json.loads(line)
            if "complete" in r:
                footer = r
                continue
            day = int(r["day"])
            days.append(day)
            idx = day - 120

            if label == "F2":
                _check(r.get("capacity_mode") == "product", f"F2 day {day}: missing capacity_mode=product")
            else:
                _check(r.get("capacity_mode") is None, f"F1 day {day}: unexpected capacity_mode")

            s = r["shipment"]
            t = r["received"]
            shipped_total += sum(int(j["quantity"]) for j in s["jobs"])
            delivered_total += sum(int(j["quantity"]) for j in t["jobs"])
            open_end_total = sum(int(j["quantity"]) for j in r["bg"].values())

            # Completed carrier/relay profit (matching #116 non-double-counted reference)
            for ev in r["arrivals"]:
                trip = ev["trip"]
                a_id = ev["actor"]
                rew = sum(float(j["reward"]) for j in trip["jobs"])
                if rew > 0 or trip["jobs"]:
                    carrier_profit_day[a_id][idx] += rew - float(trip["fare"]["total"])
            for cid, ct in r["contracts"].items():
                if ct["state"] == "delivered" and cid not in seen_delivered_relay:
                    seen_delivered_relay.add(cid)
                    for leg_i, j_ct in enumerate(ct["jobs"]):
                        a_id = j_ct["actor"]
                        rev_k = "first" if leg_i == 0 else "second"
                        cost = float(j_ct.get("spent", 0.0)) + float(j_ct.get("empty_spent", 0.0))
                        relay_profit_day[a_id][idx] += float(ct["price"][rev_k]) - cost

            # Check flows conservation across ALL 24 cities & recorded products
            flows = r["flows"]
            for c, cmap in flows.items():
                for pid, frec in cmap.items():
                    in_tot = float(frec.get("base_output", 0.0)) + float(frec.get("processing_output", 0.0)) + float(frec.get("incoming", 0.0)) + float(frec.get("correction", 0.0))
                    out_tot = _flow_sum_out(frec)
                    res = (float(frec.get("opening", 0.0)) + in_tot - out_tot) - float(frec.get("closing", 0.0))
                    if abs(res) > max_flow_residual:
                        max_flow_residual = abs(res)

            # 1) RE0016 IRON inputs (PR052 & PR053) + strict purpose separation
            recipes = r["detail"]["industry"]["recipes"]
            iron_rec = recipes["RE0016:IRON:1"]
            tin_rec = recipes.get("RE0016:TIN:1", {})
            cop_rec = recipes.get("RE0016:COPPER:1", {})
            sm1_rec = recipes.get("RE0016:SMITH:1", {})
            sm2_rec = recipes.get("RE0016:SMITH:2", {})
            ch14_rec = recipes.get("RE0014:CHARCOAL:1", {})
            ch01_rec = recipes.get("RE0001:CHARCOAL:1", {})

            _ifrac, ibind = limits(iron_rec["inputs"])
            ibkey = "+".join(sorted(ibind)) if ibind else "unconstrained"

            arr_by_pid_purp_ch: dict[str, dict[str, Counter]] = {
                "PR052": defaultdict(Counter),
                "PR053": defaultdict(Counter),
            }
            for j in t["jobs"]:
                if j["dest"] == "RE0016" and j["pid"] in ("PR052", "PR053"):
                    pk = classify_re0016_arrival_purpose(j["purpose"])
                    arr_by_pid_purp_ch[j["pid"]][pk]["bg"] += int(j["quantity"])
            for ev in r["arrivals"]:
                for j in ev["trip"]["jobs"]:
                    if j["dest"] == "RE0016" and j["pid"] in ("PR052", "PR053"):
                        pk = classify_re0016_arrival_purpose(j["purpose"])
                        arr_by_pid_purp_ch[j["pid"]][pk]["direct"] += int(j["quantity"])
            new_relay_events = r["events"][prev_events_len:]
            prev_events_len = len(r["events"])
            for e in new_relay_events:
                if e.get("event") == "deliver":
                    p_ct = r["contracts"][str(e["id"])]
                    if p_ct["dest"] == "RE0016" and p_ct["pid"] in ("PR052", "PR053"):
                        pk = classify_re0016_arrival_purpose(p_ct["purpose"])
                        arr_by_pid_purp_ch[p_ct["pid"]][pk]["relay"] += int(p_ct["quantity"])
            for e in r["npc"]:
                if e.get("side") == "buy" and e["city"] == "RE0016" and e["pid"] in ("PR052", "PR053"):
                    pk = classify_re0016_arrival_purpose(e["purpose"])
                    arr_by_pid_purp_ch[e["pid"]][pk]["merchant"] += int(e["quantity"])

            for pid in ("PR052", "PR053"):
                fr = flows["RE0016"].get(pid, {})
                iron_used = float(iron_rec["inputs"].get(pid, {}).get("used", 0.0))
                tin_used = float(tin_rec.get("inputs", {}).get(pid, {}).get("used", 0.0))
                cop_used = float(cop_rec.get("inputs", {}).get(pid, {}).get("used", 0.0))
                other_proc = max(0.0, float(fr.get("processing_input", 0.0)) - iron_used - tin_used - cop_used)
                hh_used = (
                    float(fr.get("current_normal_used", 0.0))
                    + float(fr.get("current_substitute_used", 0.0))
                    + float(fr.get("deferred_normal_used", 0.0))
                    + float(fr.get("deferred_substitute_used", 0.0))
                )
                _f_p, _pr_p, stock_phys_end, _su_p = _surplus(r, "RE0016", pid)
                re0016_inputs_daily[pid].append({
                    "day": day,
                    "opening": float(fr.get("opening", 0.0)),
                    "base_output": float(fr.get("base_output", 0.0)),
                    "processing_output": float(fr.get("processing_output", 0.0)),
                    "incoming": float(fr.get("incoming", 0.0)),
                    "correction": float(fr.get("correction", 0.0)),
                    "closing": float(fr.get("closing", 0.0)),
                    "stock_close": stock_phys_end,
                    "iron_used": iron_used,
                    "tin_used": tin_used,
                    "cop_used": cop_used,
                    "other_proc_used": other_proc,
                    "hh_used": hh_used,
                    "bus_pub_maint_supp": (
                        float(fr.get("business_used", 0.0))
                        + float(fr.get("public_used", 0.0))
                        + float(fr.get("maintenance_used", 0.0))
                        + float(fr.get("supplement_used", 0.0))
                    ),
                    "arr": {k: dict(v) for k, v in arr_by_pid_purp_ch[pid].items()},
                    "ibkey": ibkey,
                    "iron_desired": float(iron_rec.get("desired", 0.0)),
                    "iron_output": float(iron_rec.get("output", 0.0)),
                })

            # Coal-bound day trace (PR053 binding on RE0016:IRON)
            if "PR053" in ibind:
                fr53 = flows["RE0016"].get("PR053", {})
                f16, p16, ph16, _s16 = _surplus(r, "RE0016", "PR053")
                asg16 = (r["stock"]["RE0016"].get("PR053") or [0, {}, 0, 0])[1]
                _f14, _p14, ph14, sur14 = _surplus(prev, "RE0014", "PR053")
                _f01, _p01, ph01, sur01 = _surplus(prev, "RE0001", "PR053")
                bk_prev = prev["book"]
                buy_iron = bk_prev.get(f"RE0016/{IRON_PURPOSE}/PR053/buy", [0, 0])[1]
                buy_tin = bk_prev.get(f"RE0016/{TIN_PURPOSE}/PR053/buy", [0, 0])[1]
                buy_cop = bk_prev.get(f"RE0016/{COPPER_PURPOSE}/PR053/buy", [0, 0])[1]
                buy_hh = bk_prev.get("RE0016/household/PR053/buy", [0, 0])[1]
                sell_14 = bk_prev.get("RE0014/free/PR053/sell", [0, 0])[1]
                sell_01 = bk_prev.get("RE0001/free/PR053/sell", [0, 0])[1]

                sent_iron_14 = sum(j["quantity"] for j in s["jobs"] if j["pid"] == "PR053" and j["src"] == "RE0014" and j["dest"] == "RE0016" and j["purpose"] == IRON_PURPOSE)
                sent_other_14 = sum(j["quantity"] for j in s["jobs"] if j["pid"] == "PR053" and j["src"] == "RE0014" and j["dest"] == "RE0016" and j["purpose"] != IRON_PURPOSE)
                sent_iron_01 = sum(j["quantity"] for j in s["jobs"] if j["pid"] == "PR053" and j["src"] == "RE0001" and j["dest"] == "RE0016" and j["purpose"] == IRON_PURPOSE)
                bg_iron = sum(j["quantity"] for j in r["bg"].values() if j["pid"] == "PR053" and j["dest"] == "RE0016" and j["purpose"] == IRON_PURPOSE)
                bg_other = sum(j["quantity"] for j in r["bg"].values() if j["pid"] == "PR053" and j["dest"] == "RE0016" and j["purpose"] != IRON_PURPOSE)
                arr_iron = sum(arr_by_pid_purp_ch["PR053"]["IRON"].values())
                arr_other = sum(sum(v.values()) for pk, v in arr_by_pid_purp_ch["PR053"].items() if pk != "IRON")

                rt14_keys = {k: v for k, v in r["origin_ticks"].items() if k.startswith("RT14|RE0014") and (label == "F1" or k.endswith("|PR053"))}
                rt14_prev = sum(int(v["prev"]) for v in rt14_keys.values())
                rt14_added = sum(int(v["added"]) for v in rt14_keys.values())
                rt14_overflow = sum(int(v["overflow"]) for v in rt14_keys.values())
                rt14_pre_alloc = rt14_prev + rt14_added - rt14_overflow
                rt14_used = sum(int(v["used"]) for v in rt14_keys.values())
                rt14_closing = sum(int(v["closing"]) for v in rt14_keys.values())

                # Exact consumption breakdown on RT14|RE0014 (and PR053 key in F2)
                ship_rt14_non_iron_ticks = 0
                ship_rt14_items: list[str] = []
                for j in s["jobs"]:
                    if j["src"] == "RE0014" and j["path"]["edges"][0] == "RT14":
                        if label == "F2" and j["pid"] != "PR053":
                            continue
                        tks = int(j["size"]) * 16
                        ship_rt14_items.append(f"{j['pid']}:{j['purpose']}->{j['dest']}({tks}t)")
                        if not (j["pid"] == "PR053" and j["dest"] == "RE0016" and j["purpose"] == IRON_PURPOSE):
                            ship_rt14_non_iron_ticks += tks
                resume_rt14_ticks = 0
                resume_rt14_items: list[str] = []
                for jid in s["resumed"]:
                    pj = prev["bg"].get(str(jid))
                    if pj and pj["src"] == "RE0014" and pj["path"]["edges"][pj["index"]] == "RT14":
                        if label == "F2" and pj["pid"] != "PR053":
                            continue
                        tks = int(pj["size"]) * 16
                        resume_rt14_ticks += tks
                        resume_rt14_items.append(f"{pj['pid']}:{pj['purpose']}->{pj['dest']}({tks}t)")

                # R1-2: classify without overclaiming rt14_capacity_short from closing<80 alone
                cause = classify_coal_bound_day(
                    sur14=sur14,
                    sur01=sur01,
                    bg_iron=bg_iron,
                    buy_iron=buy_iron,
                    sell_14=sell_14,
                    pre_alloc_ticks=rt14_pre_alloc,
                    close_ticks=rt14_closing,
                    ship_non_iron_ticks=ship_rt14_non_iron_ticks,
                    resume_ticks=resume_rt14_ticks,
                    cost_ticks=80,
                )
                coal_trace_rows.append({
                    "label": label, "day": day, "bind": ibkey,
                    "iron_desired": _r6(iron_rec.get("desired", 0.0)),
                    "iron_output": _r6(iron_rec.get("output", 0.0)),
                    "re0016_open": _r6(fr53.get("opening", 0.0)),
                    "re0016_incoming": _r6(fr53.get("incoming", 0.0)),
                    "re0016_close": _r6(fr53.get("closing", 0.0)),
                    "re0016_free": _r6(f16),
                    "re0016_asg_iron": _r6(asg16.get(IRON_PURPOSE, 0.0)),
                    "re0016_asg_tin": _r6(asg16.get(TIN_PURPOSE, 0.0)),
                    "re0016_asg_copper": _r6(asg16.get(COPPER_PURPOSE, 0.0)),
                    "re0016_asg_hh": _r6(asg16.get("household", 0.0)),
                    "re0014_output": _r6(ch14_rec.get("output", 0.0)),
                    "re0014_prev_surplus": _r6(sur14),
                    "re0014_prev_sell": sell_14,
                    "re0001_output": _r6(ch01_rec.get("output", 0.0)),
                    "re0001_prev_surplus": _r6(sur01),
                    "re0001_prev_sell": sell_01,
                    "prev_buy_iron": buy_iron,
                    "prev_buy_tin": buy_tin,
                    "prev_buy_cop": buy_cop,
                    "prev_buy_hh": buy_hh,
                    "iron_candidate_eligible": int(buy_iron >= 1 and sell_14 >= 1 and sur14 >= 1.0),
                    "sent_iron_14": sent_iron_14,
                    "sent_other_14": sent_other_14,
                    "sent_iron_01": sent_iron_01,
                    "bg_end_iron": bg_iron,
                    "bg_end_other": bg_other,
                    "arr_iron": arr_iron,
                    "arr_other": arr_other,
                    "rt14_prev_ticks": rt14_prev,
                    "rt14_added_ticks": rt14_added,
                    "rt14_overflow_ticks": rt14_overflow,
                    "rt14_pre_alloc_ticks": rt14_pre_alloc,
                    "rt14_used_ticks": rt14_used,
                    "rt14_resume_ticks": resume_rt14_ticks,
                    "rt14_ship_non_iron_ticks": ship_rt14_non_iron_ticks,
                    "rt14_close_ticks": rt14_closing,
                    "rt14_ship_detail": ";".join(ship_rt14_items) if ship_rt14_items else "none",
                    "rt14_resume_detail": ";".join(resume_rt14_items) if resume_rt14_items else "none",
                    "cause_tag": cause,
                })

            # 2) RE0016 SMITH (PR036 -> PR057 & PR088)
            fr36 = flows["RE0016"].get("PR036", {})
            fr57 = flows["RE0016"].get("PR057", {})
            fr88 = flows["RE0016"].get("PR088", {})
            s1_u36 = float(sm1_rec.get("inputs", {}).get("PR036", {}).get("used", 0.0))
            s2_u36 = float(sm2_rec.get("inputs", {}).get("PR036", {}).get("used", 0.0))
            iron_out = float(iron_rec.get("output", 0.0))
            _f57, p57, ph57, sur57 = _surplus(r, "RE0016", "PR057")
            _f88, p88, ph88, sur88 = _surplus(r, "RE0016", "PR088")
            smith_daily.append({
                "day": day,
                "pr036_open": float(fr36.get("opening", 0.0)),
                "pr036_iron_out": iron_out,
                "pr036_incoming": float(fr36.get("incoming", 0.0)),
                "smith1_desired": float(sm1_rec.get("desired", 0.0)),
                "smith1_output": float(sm1_rec.get("output", 0.0)),
                "smith1_pr036_used": s1_u36,
                "smith2_desired": float(sm2_rec.get("desired", 0.0)),
                "smith2_output": float(sm2_rec.get("output", 0.0)),
                "smith2_pr036_used": s2_u36,
                "pr036_total_proc_in": float(fr36.get("processing_input", 0.0)),
                "pr036_close": float(fr36.get("closing", 0.0)),
                "smith_gt_iron_day": int((s1_u36 + s2_u36) > iron_out + 1e-9),
                "pr057_open": float(fr57.get("opening", 0.0)),
                "pr057_out": float(fr57.get("processing_output", 0.0)),
                "pr057_maint": float(fr57.get("maintenance_used", 0.0)),
                "pr057_other_use": _flow_sum_out(fr57) - float(fr57.get("maintenance_used", 0.0)),
                "pr057_in": float(fr57.get("incoming", 0.0)),
                "pr057_close": float(fr57.get("closing", 0.0)),
                "pr057_surplus": sur57,
                "pr088_open": float(fr88.get("opening", 0.0)),
                "pr088_out": float(fr88.get("processing_output", 0.0)),
                "pr088_maint": float(fr88.get("maintenance_used", 0.0)),
                "pr088_other_use": _flow_sum_out(fr88) - float(fr88.get("maintenance_used", 0.0)),
                "pr088_in": float(fr88.get("incoming", 0.0)),
                "pr088_close": float(fr88.get("closing", 0.0)),
                "pr088_surplus": sur88,
            })

            # R1-1: PR057/PR088 maintenance order-path diagnostics (morning.book vs EOD book + slot vs city 90d projection)
            for mk in (r.get("morning") or {}).get("book") or {}:
                if "/PR057/buy" in mk:
                    maint_diag["PR057"]["morning_buy_open"] += 1
                elif "/PR088/buy" in mk:
                    maint_diag["PR088"]["morning_buy_open"] += 1
            for mk in r["book"]:
                if "/PR057/buy" in mk:
                    maint_diag["PR057"]["eod_buy_open"] += 1
                elif "/PR088/buy" in mk:
                    maint_diag["PR088"]["eod_buy_open"] += 1
            by_cp_m: dict[tuple[str, str], list[dict]] = defaultdict(list)
            for mkey, mv in (r["detail"]["industry"].get("maintenance") or {}).items():
                parts = mkey.split(":")
                if len(parts) >= 3 and parts[2] in ("PR057", "PR088"):
                    by_cp_m[(parts[0], parts[2])].append(mv)
            for (mc, mp), items in by_cp_m.items():
                md = maint_diag[mp]
                tot_unmet = sum(float(mv["unmet"]) for mv in items)
                if tot_unmet > md["city_unmet_max"]:
                    md["city_unmet_max"] = tot_unmet
                if tot_unmet >= 1.0 - 1e-9:
                    md["city_unmet_ge1_city_days"] += 1
                if day == 179:
                    md["slot_count_day179"] += len(items)
                    md["day179_unmet_sum"] += tot_unmet
                free_m, _pm, _phm, _sm = _surplus(r, mc, mp)
                tot_proj90 = 0.0
                for mv in items:
                    um = float(mv["unmet"])
                    if um > md["slot_max_unmet"]:
                        md["slot_max_unmet"] = um
                    nd = int(mv["next_due_day"])
                    cnt90 = 0
                    cur = nd
                    while cur <= day + 90:
                        cnt90 += 1
                        cur += 30
                    sp90 = float(mv["remaining"]) + cnt90 * float(mv["cycle_required"])
                    if sp90 > md["slot_proj90_max"]:
                        md["slot_proj90_max"] = sp90
                    if sp90 >= 1.0 - 1e-9:
                        md["slot_proj90_ge1_city_days"] += 1
                    tot_proj90 += sp90
                if (tot_proj90 - free_m) >= 1.0 - 1e-9:
                    md["city_proj90_net_ge1_city_days"] += 1
                    md["city_proj90_net_ge1_cities"].add(mc)

            # 3) Processed goods funnel (all 52 processed goods + PR053 in focus)
            bk = r["book"]
            # Index open sell/buy orders by pid
            sells_by_pid: dict[str, list[tuple[str, int, float]]] = defaultdict(list)
            buys_by_pid: dict[str, list[tuple[str, int, float]]] = defaultdict(list)
            for key, (_oid, qty, price, _issued) in bk.items():
                city, purpose, pid, side = key.split("/")
                if qty <= 0 or (pid not in processed_set and pid not in FOCUS_PIDS):
                    continue
                if side == "sell" and purpose == "free":
                    sells_by_pid[pid].append((city, int(qty), float(price)))
                elif side == "buy":
                    buys_by_pid[pid].append((city, int(qty), float(price)))

            # Index profit-NPC decisions (keep logistics carrier plans separate from merchant carts)
            plan_cart_units: Counter = Counter()
            plan_cart_days: Counter = Counter()
            rej_by_pid: Counter = Counter()
            red_by_pid: Counter = Counter()
            for dec in r["decisions"]:
                a_id = dec["actor"]
                is_profit = NPC_ROLES.get(a_id) == "profit"
                if is_profit:
                    if dec.get("no_buyer"):
                        npc_intel_summary["profit_no_buyer_days"] += 1
                    npc_intel_summary["profit_reason_" + str(dec.get("reason", "unknown"))] += 1
                plan = dec.get("plan") or {}
                dest_plan = plan.get("dest", "")
                seen_p = set()
                if is_profit:
                    for item in plan.get("cart") or []:
                        if "key" in item:
                            ip = item["key"].split("/")[2]
                            plan_cart_units[ip] += int(item["count"])
                            seen_p.add(ip)
                            if dest_plan:
                                npc_pair_plan_days[(dest_plan, ip)] += 1
                    for ip in seen_p:
                        plan_cart_days[ip] += 1
                    for rej in dec.get("rejected") or []:
                        rp = rej[0].split("/")[2]
                        rej_by_pid[rp] += 1
                    for red in dec.get("reduced") or []:
                        rp = red[0].split("/")[2]
                        red_by_pid[rp] += 1

            npc_buy_units: Counter = Counter()
            npc_sell_units: Counter = Counter()
            for e in r["npc"]:
                if e.get("side") == "sell":
                    npc_buy_units[e["pid"]] += int(e["quantity"])
                elif e.get("side") == "buy":
                    npc_sell_units[e["pid"]] += int(e["quantity"])
                    npc_pair_bought[(e["city"], e["pid"])] += int(e["quantity"])

            # End-of-day NPC self-owned holding units
            npc_hold: Counter = Counter()
            for lots_map in (r.get("npc_lots") or {}).values():
                for hp, lot_list in lots_map.items():
                    npc_hold[hp] += sum(int(x["quantity"]) for x in lot_list)

            for pid in processed_pids:
                op = out_p = loc_use = inc = cl = 0.0
                sur_ge1_cd = 0
                sur_max = 0.0
                for c in CITIES_24:
                    fc = flows[c].get(pid)
                    if fc:
                        op += float(fc.get("opening", 0.0))
                        out_p += float(fc.get("base_output", 0.0)) + float(fc.get("processing_output", 0.0))
                        loc_use += _flow_sum_out(fc)
                        inc += float(fc.get("incoming", 0.0))
                        cl += float(fc.get("closing", 0.0))
                    _fc, _pc, _phc, sc = _surplus(r, c, pid)
                    if sc >= 1.0:
                        sur_ge1_cd += 1
                    if sc > sur_max:
                        sur_max = sc
                s_list = sells_by_pid.get(pid, [])
                b_list = buys_by_pid.get(pid, [])
                # Check same-day book pairs (adjacent route, theoretical spread using approximate conservative fare/tax)
                raw_spread_pos = 0
                adj_spread_pos = 0
                for scity, _sq, ask in s_list:
                    for bcity, _bq, bid in b_list:
                        if scity == bcity:
                            continue
                        if bid > ask:
                            raw_spread_pos += 1
                        if bcity in adj[scity]:
                            # Approximate 1-unit transport cost = 2.0 * days, sale tax = 0.03 * bid (clearly labeled approx!)
                            edge_d = adj[scity][bcity]["days"]
                            est_margin = bid * 0.97 - ask - 2.0 * edge_d
                            if est_margin > 0:
                                adj_spread_pos += 1
                proc_daily[pid].append({
                    "day": day, "open": op, "out": out_p, "loc_use": loc_use, "in": inc, "close": cl,
                    "sur_ge1_cd": sur_ge1_cd, "sur_max": sur_max,
                    "sell_cd": len({c for c, q_, _ in s_list if q_ >= 1}),
                    "sell_qty": sum(q_ for _, q_, _ in s_list),
                    "buy_cd": len({c for c, q_, _ in b_list if q_ >= 1}),
                    "buy_qty": sum(q_ for _, q_, _ in b_list),
                    "raw_spread_pos": raw_spread_pos,
                    "adj_est_spread_pos": adj_spread_pos,
                    "plan_cart_units": plan_cart_units[pid],
                    "plan_cart_days": int(plan_cart_days[pid] > 0),
                    "rejected": rej_by_pid[pid],
                    "reduced": red_by_pid[pid],
                    "npc_bought": npc_buy_units[pid],
                    "npc_sold": npc_sell_units[pid],
                    "npc_hold": npc_hold[pid],
                })

            for pid in FOCUS_PIDS:
                if pid in processed_set:
                    focus_daily[pid].append(proc_daily[pid][-1])
                else:
                    # PR053 / PR052 raw material entry for comparison
                    op = out_p = loc_use = inc = cl = 0.0
                    sur_ge1_cd = 0
                    sur_max = 0.0
                    for c in CITIES_24:
                        fc = flows[c].get(pid)
                        if fc:
                            op += float(fc.get("opening", 0.0))
                            out_p += float(fc.get("base_output", 0.0)) + float(fc.get("processing_output", 0.0))
                            loc_use += _flow_sum_out(fc)
                            inc += float(fc.get("incoming", 0.0))
                            cl += float(fc.get("closing", 0.0))
                        _fc, _pc, _phc, sc = _surplus(r, c, pid)
                        if sc >= 1.0:
                            sur_ge1_cd += 1
                        if sc > sur_max:
                            sur_max = sc
                    s_list = sells_by_pid.get(pid, [])
                    b_list = buys_by_pid.get(pid, [])
                    focus_daily[pid].append({
                        "day": day, "open": op, "out": out_p, "loc_use": loc_use, "in": inc, "close": cl,
                        "sur_ge1_cd": sur_ge1_cd, "sur_max": sur_max,
                        "sell_cd": len({c for c, q_, _ in s_list if q_ >= 1}),
                        "sell_qty": sum(q_ for _, q_, _ in s_list),
                        "buy_cd": len({c for c, q_, _ in b_list if q_ >= 1}),
                        "buy_qty": sum(q_ for _, q_, _ in b_list),
                        "raw_spread_pos": sum(1 for sc, _, a in s_list for bc, _, b in b_list if sc != bc and b > a),
                        "adj_est_spread_pos": 0,
                        "plan_cart_units": plan_cart_units[pid],
                        "plan_cart_days": int(plan_cart_days[pid] > 0),
                        "rejected": rej_by_pid[pid],
                        "reduced": red_by_pid[pid],
                        "npc_bought": npc_buy_units[pid],
                        "npc_sold": npc_sell_units[pid],
                        "npc_hold": npc_hold[pid],
                    })

            # 4) Player public opportunities (exact existing definition)
            public = r["detail"]["public"]
            known_day: dict[str, int] = {}
            for dest, (note, tax, fares) in public["remote"].items():
                picks = player_opportunity(day, r["player"]["cash"], public["local"], note, tax, fares)
                for pid, item in (picks or {}).items():
                    if item and item[0] > 0:
                        known_day[f"{dest}/{pid}"] = item[2]
                        opp_rec = opp_by_dest_pid.setdefault(
                            (dest, pid),
                            {"days": [], "nets": [], "qtys": [], "best_net": -1e18},
                        )
                        opp_rec["days"].append(day)
                        opp_rec["nets"].append(float(item[0]))
                        opp_rec["qtys"].append(int(item[1]))
                        if float(item[0]) > opp_rec["best_net"]:
                            opp_rec["best_net"] = float(item[0])
                        player_opp_days_detail.append({
                            "day": day, "dest": dest, "pid": pid,
                            "is_processed": int(pid in processed_set),
                            "net": float(item[0]), "qty": int(item[1]), "span_days": int(item[2]),
                        })
            known_series.append(known_day)

            # 5) NPC P&L exact daily cash & FIFO inventory reconciliation
            cur_cash = {a["id"]: float(a["cash"]) for a in r["fleet"]}
            cur_lots = r.get("npc_lots") or {}
            cur_cost = {a: sum_self_owned_fifo_cost(cur_lots, a) for a in NPC_ROLES}
            for a_id in NPC_ROLES:
                rec = reconcile_npc_day(
                    a_id, prev_npc_cash[a_id], cur_cash[a_id],
                    prev_npc_cost[a_id], cur_cost[a_id],
                    r["npc"], r["arrivals"], new_relay_events,
                )
                rec["day"] = day
                rec["cash_open"] = prev_npc_cash[a_id]
                rec["cash_close"] = cur_cash[a_id]
                rec["self_cost_open"] = prev_npc_cost[a_id]
                rec["self_cost_close"] = cur_cost[a_id]
                npc_daily[a_id].append(rec)
                if abs(rec["other_cash_flow"]) > max_npc_cash_residual:
                    max_npc_cash_residual = abs(rec["other_cash_flow"])
                if abs(rec["fifo_residual"]) > max_npc_fifo_residual:
                    max_npc_fifo_residual = abs(rec["fifo_residual"])
            prev_npc_cash = cur_cash
            prev_npc_cost = cur_cost

            # Staple fill rate per city
            w_tot = u_tot = 0.0
            b50 = 0
            for c in CITIES_24:
                tiers = r["detail"]["classes"][c + ":DG01"]
                wc = sum(float(tv["current"]["wanted"]) for tv in tiers.values())
                uc = sum(float(tv["current"]["unmet"]) for tv in tiers.values())
                w_tot += wc
                u_tot += uc
                city_staple_daily[c].append((wc, uc))
                if wc > 0 and uc > 0.5 * wc:
                    b50 += 1
            staple_daily.append({"day": day, "wanted": w_tot, "unmet": u_tot, "below50_cd": b50})

            prev = r
            if day == 179:
                end_npc_lots = r.get("npc_lots") or {}
                end_npc_fleet = {a["id"]: a for a in r["fleet"]}
                for a in r["fleet"]:
                    cj = a.get("carrier_job")
                    if cj:
                        end_carrier_pending_reward[a["id"]] += sum(float(j["reward"]) for j in cj.get("jobs") or [])

    validate_day_list(days, 120, 60)
    _check(footer and footer.get("complete") is True and footer.get("day") == 179, f"{label}: bad footer {footer}")
    _check(footer.get("rng") == EXPECTED_RNG, f"{label}: rng mismatch {footer.get('rng')}")
    _check(prev_open_end + shipped_total - delivered_total == open_end_total, f"{label}: shipment balance mismatch")
    _check(max_flow_residual < ABS_TOL, f"{label}: flow conservation residual too large: {max_flow_residual}")
    _check(max_npc_cash_residual < ABS_TOL, f"{label}: NPC cash residual too large: {max_npc_cash_residual}")
    _check(max_npc_fifo_residual < ABS_TOL, f"{label}: NPC FIFO residual too large: {max_npc_fifo_residual}")

    opp_all = opportunities(known_series)
    npc_cash_total = sum(sum(x["cash_change"] for x in seq) for seq in npc_daily.values())
    _check(shipped_total == spec["expected_shipped"], f"{label}: shipped {shipped_total} != {spec['expected_shipped']}")
    _check(delivered_total == spec["expected_delivered"], f"{label}: delivered {delivered_total} != {spec['expected_delivered']}")
    _check(open_end_total == spec["expected_open_end"], f"{label}: open_end {open_end_total} != {spec['expected_open_end']}")
    _check(opp_all["positive"] == spec["expected_opp_item_days"], f"{label}: opp item-days {opp_all['positive']} != {spec['expected_opp_item_days']}")
    _check((60 - opp_all["zero_days"]) == spec["expected_opp_days"], f"{label}: opp days != {spec['expected_opp_days']}")
    _check(abs(npc_cash_total - spec["expected_npc_cash_change"]) < 1e-3, f"{label}: npc_cash_total {npc_cash_total} != {spec['expected_npc_cash_change']}")

    return {
        "label": label,
        "footer_rng": footer["rng"],
        "shipped": shipped_total,
        "delivered": delivered_total,
        "open_end": open_end_total,
        "opp_item_days": opp_all["positive"],
        "opp_days": 60 - opp_all["zero_days"],
        "opp_zero_days": opp_all["zero_days"],
        "npc_cash_change": npc_cash_total,
        "max_flow_residual": max_flow_residual,
        "max_npc_cash_residual": max_npc_cash_residual,
        "max_npc_fifo_residual": max_npc_fifo_residual,
        "re0016_inputs_daily": re0016_inputs_daily,
        "coal_trace_rows": coal_trace_rows,
        "smith_daily": smith_daily,
        "proc_daily": proc_daily,
        "focus_daily": focus_daily,
        "known_series": known_series,
        "opp_by_dest_pid": opp_by_dest_pid,
        "player_opp_days_detail": player_opp_days_detail,
        "npc_daily": npc_daily,
        "carrier_profit_day": carrier_profit_day,
        "relay_profit_day": relay_profit_day,
        "end_npc_lots": end_npc_lots,
        "end_npc_fleet": end_npc_fleet,
        "end_carrier_pending_reward": end_carrier_pending_reward,
        "npc_intel_summary": dict(npc_intel_summary),
        "npc_pair_bought": dict(npc_pair_bought),
        "npc_pair_plan_days": dict(npc_pair_plan_days),
        "staple_daily": staple_daily,
        "city_staple_daily": city_staple_daily,
        "maint_diag": maint_diag,
    }


def _first_bottleneck_tag(agg: dict, pid: str, in_infra: bool) -> str:
    if agg["out"] <= 1e-9 and agg["open"] <= 1e-9:
        return "no_production_or_stock"
    if agg["out"] <= 1e-9:
        return "no_new_production"
    if agg["sur_ge1_cd"] == 0:
        if agg["loc_use"] >= agg["out"] - 1e-6:
            return "absorbed_locally_below_1u"
        return "below_min_trade_unit_1u"
    if agg["buy_cd"] == 0:
        return "no_external_buy_order"
    if agg["raw_spread_pos"] == 0:
        return "no_positive_book_spread"
    if agg["npc_bought"] == 0 and agg["plan_cart_units"] == 0:
        return "unselected_or_unobserved_intel_NA"
    if agg["npc_bought"] == 0 and agg["plan_cart_units"] > 0:
        return "planned_but_rejected_or_failed"
    if agg["npc_sold"] < agg["npc_bought"]:
        return "partial_or_unsold_in_transit"
    return "traded_completed"


def write_reports(results: dict[str, dict], u0b_meta: dict[str, dict], masters: dict, out_dir: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    prefix = "gom_c02c_mr5b2e1a5f2_industry_trade_"
    products = masters["products"]
    infra_18 = masters["infra_18"]

    # 1. U0b anchors
    anchor_rows = []
    for label in ("F1", "F2"):
        r = results[label]
        spec = FIXED_HANDOFF_FILES[label]
        m = u0b_meta[label]
        anchor_rows.append({
            "label": label,
            "target_code_sha": spec["target_code_sha"],
            "jsonl_bytes": m["jsonl_bytes"],
            "jsonl_sha256": m["jsonl_sha"],
            "seed": EXPECTED_SEED,
            "days": "120..179 (60)",
            "final_rng": r["footer_rng"],
            "shipped": r["shipped"],
            "shipped_expected": spec["expected_shipped"],
            "delivered": r["delivered"],
            "delivered_expected": spec["expected_delivered"],
            "open_end": r["open_end"],
            "open_end_expected": spec["expected_open_end"],
            "opp_item_days": r["opp_item_days"],
            "opp_item_days_expected": spec["expected_opp_item_days"],
            "opp_days": r["opp_days"],
            "opp_days_expected": spec["expected_opp_days"],
            "npc_cash_change": _r4(r["npc_cash_change"]),
            "npc_cash_change_plan_ref": spec["expected_npc_cash_change"],
            "npc_cash_diff_vs_plan_ref": _r6(r["npc_cash_change"] - spec["expected_npc_cash_change"]),
            "max_flow_residual": f"{r['max_flow_residual']:.2e}",
            "max_npc_cash_residual": f"{r['max_npc_cash_residual']:.2e}",
            "max_npc_fifo_residual": f"{r['max_npc_fifo_residual']:.2e}",
        })
    _save_csv(out_dir / f"{prefix}u0b_anchors.csv", anchor_rows)

    # 2. RE0016 inputs (PR052 & PR053)
    in_rows = []
    for label in ("F1", "F2"):
        r = results[label]
        for pid in ("PR052", "PR053"):
            seq = r["re0016_inputs_daily"][pid]
            prev_win_close = None
            for lo, hi in WINDOWS:
                sl = seq[lo - 120:hi - 119]
                op = sl[0]["opening"]
                cl_flow_midday = sl[-1]["closing"]
                cl = sl[-1]["stock_close"]
                if lo in (140, 160) and prev_win_close is not None:
                    _check(abs(prev_win_close - op) < ABS_TOL, f"{label} {pid} {lo}-{hi}: window carryover mismatch {prev_win_close} vs {op}")
                if lo in (120, 140):
                    prev_win_close = cl
                base_o = sum(x["base_output"] for x in sl)
                proc_o = sum(x["processing_output"] for x in sl)
                inc = sum(x["incoming"] for x in sl)
                corr = sum(x["correction"] for x in sl)
                iron_u = sum(x["iron_used"] for x in sl)
                tin_u = sum(x["tin_used"] for x in sl)
                cop_u = sum(x["cop_used"] for x in sl)
                oth_p = sum(x["other_proc_used"] for x in sl)
                hh_u = sum(x["hh_used"] for x in sl)
                bpm = sum(x["bus_pub_maint_supp"] for x in sl)

                def _asum(pk: str, ch: str) -> int:
                    return sum(x["arr"].get(pk, {}).get(ch, 0) for x in sl)

                arr_iron_tot = sum(_asum("IRON", ch) for ch in ("bg", "direct", "relay", "merchant"))
                arr_tin_tot = sum(_asum("TIN", ch) for ch in ("bg", "direct", "relay", "merchant"))
                arr_cop_tot = sum(_asum("COPPER", ch) for ch in ("bg", "direct", "relay", "merchant"))
                arr_hh_tot = sum(_asum("household", ch) for ch in ("bg", "direct", "relay", "merchant"))
                arr_oth_tot = sum(_asum("other", ch) for ch in ("bg", "direct", "relay", "merchant"))
                arr_all_tot = arr_iron_tot + arr_tin_tot + arr_cop_tot + arr_hh_tot + arr_oth_tot
                residual = (op + base_o + proc_o + inc + corr + arr_all_tot - (iron_u + tin_u + cop_u + oth_p + hh_u + bpm)) - cl
                _check(abs(residual) < ABS_TOL, f"{label} {pid} {lo}-{hi}: RE0016 balance residual={residual}")
                in_rows.append({
                    "label": label, "pid": pid, "lo": lo, "hi": hi,
                    "opening": _r6(op), "base_output": _r6(base_o), "processing_output": _r6(proc_o),
                    "flow_incoming": _r6(inc), "correction": _r6(corr),
                    "arr_iron_bg": _asum("IRON", "bg"), "arr_iron_direct": _asum("IRON", "direct"),
                    "arr_iron_relay": _asum("IRON", "relay"), "arr_iron_merchant": _asum("IRON", "merchant"),
                    "arr_iron_total": arr_iron_tot,
                    "arr_tin_total": arr_tin_tot, "arr_copper_total": arr_cop_tot,
                    "arr_household_total": arr_hh_tot, "arr_other_total": arr_oth_tot,
                    "arr_all_total": arr_all_tot,
                    "iron_used": _r6(iron_u), "tin_used": _r6(tin_u), "copper_used": _r6(cop_u),
                    "other_proc_used": _r6(oth_p), "household_used": _r6(hh_u),
                    "bus_pub_maint_supp": _r6(bpm),
                    "closing_midday_flow": _r6(cl_flow_midday),
                    "closing_end_stock": _r6(cl),
                    "balance_residual": _r6(residual),
                    "iron_unconstrained_days": sum(1 for x in sl if x["ibkey"] == "unconstrained"),
                    "iron_ore_only_days": sum(1 for x in sl if x["ibkey"] == "PR052"),
                    "iron_coal_only_days": sum(1 for x in sl if x["ibkey"] == "PR053"),
                    "iron_both_bound_days": sum(1 for x in sl if x["ibkey"] == "PR052+PR053"),
                    "iron_desired": _r6(sum(x["iron_desired"] for x in sl)),
                    "iron_actual_output": _r6(sum(x["iron_output"] for x in sl)),
                })
    _save_csv(out_dir / f"{prefix}re0016_inputs.csv", in_rows)

    # 3. Coal-bound daily trace
    coal_rows = results["F1"]["coal_trace_rows"] + results["F2"]["coal_trace_rows"]
    _save_csv(out_dir / f"{prefix}coal_trace.csv", coal_rows)

    # 4. RE0016 SMITH (PR036 -> PR057 / PR088)
    smith_rows = []
    for label in ("F1", "F2"):
        seq = results[label]["smith_daily"]
        for lo, hi in WINDOWS:
            sl = seq[lo - 120:hi - 119]
            op36 = sl[0]["pr036_open"]
            cl36 = sl[-1]["pr036_close"]
            iron_o = sum(x["pr036_iron_out"] for x in sl)
            inc36 = sum(x["pr036_incoming"] for x in sl)
            s1_d = sum(x["smith1_desired"] for x in sl)
            s1_o = sum(x["smith1_output"] for x in sl)
            s1_u = sum(x["smith1_pr036_used"] for x in sl)
            s2_d = sum(x["smith2_desired"] for x in sl)
            s2_o = sum(x["smith2_output"] for x in sl)
            s2_u = sum(x["smith2_pr036_used"] for x in sl)
            tot_u36 = sum(x["pr036_total_proc_in"] for x in sl)
            _check(abs((s1_u + s2_u) - tot_u36) < ABS_TOL, f"{label} {lo}-{hi}: PR036 SMITH use != proc_in")
            _check(abs((op36 + iron_o + inc36 - tot_u36) - cl36) < ABS_TOL, f"{label} {lo}-{hi}: PR036 balance mismatch")
            smith_rows.append({
                "label": label, "lo": lo, "hi": hi,
                "pr036_opening": _r6(op36), "pr036_iron_output": _r6(iron_o), "pr036_incoming": _r6(inc36),
                "smith1_pr057_desired": _r6(s1_d), "smith1_pr057_output": _r6(s1_o), "smith1_pr036_used": _r6(s1_u),
                "smith2_pr088_desired": _r6(s2_d), "smith2_pr088_output": _r6(s2_o), "smith2_pr036_used": _r6(s2_u),
                "pr036_total_used": _r6(tot_u36), "pr036_closing": _r6(cl36),
                "pr036_stock_drawdown": _r6(op36 - cl36),
                "days_smith_gt_iron_output": sum(x["smith_gt_iron_day"] for x in sl),
                "pr057_open": _r6(sl[0]["pr057_open"]), "pr057_out": _r6(sum(x["pr057_out"] for x in sl)),
                "pr057_maint_used": _r6(sum(x["pr057_maint"] for x in sl)),
                "pr057_other_used": _r6(sum(x["pr057_other_use"] for x in sl)),
                "pr057_in": _r6(sum(x["pr057_in"] for x in sl)),
                "pr057_close": _r6(sl[-1]["pr057_close"]),
                "pr057_surplus_end": _r6(sl[-1]["pr057_surplus"]),
                "pr088_open": _r6(sl[0]["pr088_open"]), "pr088_out": _r6(sum(x["pr088_out"] for x in sl)),
                "pr088_maint_used": _r6(sum(x["pr088_maint"] for x in sl)),
                "pr088_other_used": _r6(sum(x["pr088_other_use"] for x in sl)),
                "pr088_in": _r6(sum(x["pr088_in"] for x in sl)),
                "pr088_close": _r6(sl[-1]["pr088_close"]),
                "pr088_surplus_end": _r6(sl[-1]["pr088_surplus"]),
            })
    _save_csv(out_dir / f"{prefix}smith.csv", smith_rows)

    # 5. Funnel for ALL 52 processed goods (60d full + 3 windows for focus goods in separate file)
    funnel_rows = []
    for label in ("F1", "F2"):
        for pid in masters["processed_pids"]:
            seq = results[label]["proc_daily"][pid]
            sl = seq
            agg = {
                "open": sl[0]["open"],
                "out": sum(x["out"] for x in sl),
                "loc_use": sum(x["loc_use"] for x in sl),
                "in": sum(x["in"] for x in sl),
                "close": sl[-1]["close"],
                "sur_ge1_cd": sum(x["sur_ge1_cd"] for x in sl),
                "sur_max": max(x["sur_max"] for x in sl),
                "sell_cd": sum(x["sell_cd"] for x in sl),
                "buy_cd": sum(x["buy_cd"] for x in sl),
                "buy_qty": sum(x["buy_qty"] for x in sl),
                "raw_spread_pos": sum(x["raw_spread_pos"] for x in sl),
                "adj_est_spread_pos": sum(x["adj_est_spread_pos"] for x in sl),
                "plan_cart_units": sum(x["plan_cart_units"] for x in sl),
                "plan_cart_days": sum(x["plan_cart_days"] for x in sl),
                "rejected": sum(x["rejected"] for x in sl),
                "reduced": sum(x["reduced"] for x in sl),
                "npc_bought": sum(x["npc_bought"] for x in sl),
                "npc_sold": sum(x["npc_sold"] for x in sl),
                "npc_hold_end": sl[-1]["npc_hold"],
            }
            in_infra = pid in infra_18
            funnel_rows.append({
                "label": label, "lo": 120, "hi": 179, "pid": pid,
                "name": products[pid]["name"], "logistics_class": products[pid]["logistics_class"],
                "carry_size": products[pid]["carry_size"], "in_infra18": int(in_infra),
                "opening_24c": _r6(agg["open"]), "output_24c": _r6(agg["out"]),
                "local_used_24c": _r6(agg["loc_use"]), "incoming_24c": _r6(agg["in"]),
                "closing_24c": _r6(agg["close"]),
                "surplus_ge1_city_days": agg["sur_ge1_cd"], "surplus_max_city": _r6(agg["sur_max"]),
                "open_sell_city_days": agg["sell_cd"], "open_buy_city_days": agg["buy_cd"],
                "open_buy_qty_sum": agg["buy_qty"],
                "book_raw_spread_pos_pair_days": agg["raw_spread_pos"],
                "book_adj_est_spread_pos_pair_days": agg["adj_est_spread_pos"],
                "npc_intel_memory": "NA",
                "npc_plan_cart_units": agg["plan_cart_units"], "npc_plan_cart_days": agg["plan_cart_days"],
                "npc_rejected_events": agg["rejected"], "npc_reduced_events": agg["reduced"],
                "npc_bought_units": agg["npc_bought"], "npc_sold_units": agg["npc_sold"],
                "npc_end_holding_units": agg["npc_hold_end"],
                "first_bottleneck_tag": _first_bottleneck_tag(agg, pid, in_infra),
            })
    _save_csv(out_dir / f"{prefix}funnel.csv", funnel_rows)

    focus_rows = []
    for label in ("F1", "F2"):
        for pid in FOCUS_PIDS:
            seq = results[label]["focus_daily"][pid]
            for lo, hi in WINDOWS:
                sl = seq[lo - 120:hi - 119]
                agg = {
                    "open": sl[0]["open"],
                    "out": sum(x["out"] for x in sl),
                    "loc_use": sum(x["loc_use"] for x in sl),
                    "in": sum(x["in"] for x in sl),
                    "close": sl[-1]["close"],
                    "sur_ge1_cd": sum(x["sur_ge1_cd"] for x in sl),
                    "sur_max": max(x["sur_max"] for x in sl),
                    "sell_cd": sum(x["sell_cd"] for x in sl),
                    "buy_cd": sum(x["buy_cd"] for x in sl),
                    "buy_qty": sum(x["buy_qty"] for x in sl),
                    "raw_spread_pos": sum(x["raw_spread_pos"] for x in sl),
                    "adj_est_spread_pos": sum(x["adj_est_spread_pos"] for x in sl),
                    "plan_cart_units": sum(x["plan_cart_units"] for x in sl),
                    "plan_cart_days": sum(x["plan_cart_days"] for x in sl),
                    "rejected": sum(x["rejected"] for x in sl),
                    "reduced": sum(x["reduced"] for x in sl),
                    "npc_bought": sum(x["npc_bought"] for x in sl),
                    "npc_sold": sum(x["npc_sold"] for x in sl),
                    "npc_hold_end": sl[-1]["npc_hold"],
                }
                focus_rows.append({
                    "label": label, "lo": lo, "hi": hi, "pid": pid,
                    "name": products[pid]["name"], "logistics_class": products[pid]["logistics_class"],
                    "in_infra18": int(pid in infra_18),
                    "opening_24c": _r6(agg["open"]), "output_24c": _r6(agg["out"]),
                    "local_used_24c": _r6(agg["loc_use"]), "incoming_24c": _r6(agg["in"]),
                    "closing_24c": _r6(agg["close"]),
                    "surplus_ge1_city_days": agg["sur_ge1_cd"], "surplus_max_city": _r6(agg["sur_max"]),
                    "open_sell_city_days": agg["sell_cd"], "open_buy_city_days": agg["buy_cd"],
                    "open_buy_qty_sum": agg["buy_qty"],
                    "book_raw_spread_pos_pair_days": agg["raw_spread_pos"],
                    "book_adj_est_spread_pos_pair_days": agg["adj_est_spread_pos"],
                    "npc_intel_memory": "NA",
                    "npc_plan_cart_units": agg["plan_cart_units"], "npc_plan_cart_days": agg["plan_cart_days"],
                    "npc_rejected_events": agg["rejected"], "npc_reduced_events": agg["reduced"],
                    "npc_bought_units": agg["npc_bought"], "npc_sold_units": agg["npc_sold"],
                    "npc_end_holding_units": agg["npc_hold_end"],
                    "first_bottleneck_tag": _first_bottleneck_tag(agg, pid, pid in infra_18),
                })
    _save_csv(out_dir / f"{prefix}funnel_focus.csv", focus_rows)

    # 6. Player opportunities (exact existing definition + concentration + processed breakdown)
    opp_rows = []
    for label in ("F1", "F2"):
        r = results[label]
        tot_item_days = r["opp_item_days"]
        for (dest, pid), rec in sorted(r["opp_by_dest_pid"].items()):
            day_set = set(rec["days"])
            flags = [d in day_set for d in range(120, 180)]
            opp_rows.append({
                "label": label, "dest": dest, "pid": pid, "name": products[pid]["name"],
                "is_processed": int(pid in set(masters["processed_pids"])),
                "in_infra18": int(pid in infra_18),
                "opp_days": len(rec["days"]),
                "share_of_opp_item_days_pct": _r4(100.0 * len(rec["days"]) / tot_item_days) if tot_item_days else "NA",
                "max_consecutive_days": _max_streak(flags),
                "first_day": min(rec["days"]), "last_day": max(rec["days"]),
                "best_net_max": _r4(rec["best_net"]),
                "best_net_mean": _r4(sum(rec["nets"]) / len(rec["nets"])),
                "best_qty_sum": sum(rec["qtys"]),
                "npc_sold_same_dest_pid_units": r["npc_pair_bought"].get((dest, pid), 0),
                "npc_plan_same_dest_pid_days": r["npc_pair_plan_days"].get((dest, pid), 0),
            })
    _save_csv(out_dir / f"{prefix}opportunities.csv", opp_rows)

    # 7. NPC P&L exact decomposition (cash + self-owned FIFO inventory + reference completed profits)
    npc_rows = []
    for label in ("F1", "F2"):
        r = results[label]
        for lo, hi in WINDOWS:
            sl_slice = slice(lo - 120, hi - 119)
            role_buckets: dict[str, list[dict]] = defaultdict(list)
            for a_id in sorted(NPC_ROLES.keys()):
                role = NPC_ROLES[a_id]
                seq = r["npc_daily"][a_id][sl_slice]
                row = {
                    "label": label, "lo": lo, "hi": hi, "actor": a_id, "role": role,
                    "cash_open": _r4(seq[0]["cash_open"]),
                    "cash_close": _r4(seq[-1]["cash_close"]),
                    "cash_change": _r4(sum(x["cash_change"] for x in seq)),
                    "self_cargo_cost_open": _r4(seq[0]["self_cost_open"]),
                    "self_cargo_cost_close": _r4(seq[-1]["self_cost_close"]),
                    "self_cargo_cost_change": _r4(sum(x["self_cost_change"] for x in seq)),
                    "partial_asset_change": _r4(sum(x["partial_asset_change"] for x in seq)),
                    "merchant_sales_gross": _r4(sum(x["merchant_sales_gross"] for x in seq)),
                    "merchant_sale_tax": _r4(sum(x["merchant_sale_tax"] for x in seq)),
                    "merchant_sales_net": _r4(sum(x["merchant_sales_net"] for x in seq)),
                    "merchant_purchases": _r4(sum(x["merchant_purchases"] for x in seq)),
                    "merchant_cogs_fifo": _r4(sum(x["merchant_cogs"] for x in seq)),
                    "merchant_gross_margin": _r4(sum(x["merchant_gross_margin"] for x in seq)),
                    "merchant_travel": _r4(sum(x["merchant_travel"] for x in seq)),
                    "carrier_reward": _r4(sum(x["carrier_reward"] for x in seq)),
                    "carrier_fare": _r4(sum(x["carrier_fare"] for x in seq)),
                    "carrier_cash_net": _r4(sum(x["carrier_reward"] - x["carrier_fare"] for x in seq)),
                    "relay_revenue_paid": _r4(sum(x["relay_revenue_paid"] for x in seq)),
                    "relay_cost_paid": _r4(sum(x["relay_cost_paid"] for x in seq)),
                    "relay_cash_net": _r4(sum(x["relay_revenue_paid"] - x["relay_cost_paid"] for x in seq)),
                    "other_cash_flow": _r6(sum(x["other_cash_flow"] for x in seq)),
                    "fifo_inventory_residual": _r6(sum(x["fifo_residual"] for x in seq)),
                    "carrier_completed_profit_ref": _r4(sum(r["carrier_profit_day"][a_id][sl_slice])),
                    "relay_completed_profit_ref": _r4(sum(r["relay_profit_day"][a_id][sl_slice])),
                    "unsettled_carrier_reward_end": _r4(r["end_carrier_pending_reward"].get(a_id, 0.0)) if hi == 179 else "NA",
                }
                npc_rows.append(row)
                role_buckets[role].append(row)
                role_buckets["ALL"].append(row)
            # Window role totals
            sum_cols = [
                "cash_open", "cash_close", "cash_change",
                "self_cargo_cost_open", "self_cargo_cost_close", "self_cargo_cost_change",
                "partial_asset_change", "merchant_sales_gross", "merchant_sale_tax",
                "merchant_sales_net", "merchant_purchases", "merchant_cogs_fifo",
                "merchant_gross_margin", "merchant_travel", "carrier_reward", "carrier_fare",
                "carrier_cash_net", "relay_revenue_paid", "relay_cost_paid", "relay_cash_net",
                "other_cash_flow", "fifo_inventory_residual",
                "carrier_completed_profit_ref", "relay_completed_profit_ref",
            ]
            for rname in ("profit", "logistics", "ALL"):
                trow = {"label": label, "lo": lo, "hi": hi, "actor": f"SUM_{rname.upper()}", "role": rname}
                for col in sum_cols:
                    trow[col] = _r4(sum(float(x[col]) for x in role_buckets[rname])) if "residual" not in col and col != "other_cash_flow" else _r6(sum(float(x[col]) for x in role_buckets[rname]))
                trow["unsettled_carrier_reward_end"] = _r4(sum(float(x["unsettled_carrier_reward_end"]) for x in role_buckets[rname])) if hi == 179 else "NA"
                npc_rows.append(trow)
    _save_csv(out_dir / f"{prefix}npc_pnl.csv", npc_rows)

    # 8. Staple & NPC late-window co-summary
    risk_rows = []
    for label in ("F1", "F2"):
        r = results[label]
        for lo, hi in WINDOWS:
            sl_slice = slice(lo - 120, hi - 119)
            w_tot = sum(x["wanted"] for x in r["staple_daily"][sl_slice])
            u_tot = sum(x["unmet"] for x in r["staple_daily"][sl_slice])
            b50 = sum(x["below50_cd"] for x in r["staple_daily"][sl_slice])
            b70_c = sum(
                1 for c in CITIES_24
                if fill(sum(x[0] for x in r["city_staple_daily"][c][sl_slice]), sum(x[1] for x in r["city_staple_daily"][c][sl_slice])) < 70
            )
            worst_cities = sorted(
                (
                    (fill(sum(x[0] for x in r["city_staple_daily"][c][sl_slice]), sum(x[1] for x in r["city_staple_daily"][c][sl_slice])), c)
                    for c in CITIES_24
                )
            )[:3]
            npc_cash = sum(sum(x["cash_change"] for x in seq[sl_slice]) for seq in r["npc_daily"].values())
            npc_asset = sum(sum(x["partial_asset_change"] for x in seq[sl_slice]) for seq in r["npc_daily"].values())
            risk_rows.append({
                "label": label, "lo": lo, "hi": hi,
                "staple_fill_pct": _r4(fill(w_tot, u_tot)),
                "below70_cities": b70_c,
                "below50_city_days": b50,
                "worst_3_cities": "; ".join(f"{c}:{p:.2f}%" for p, c in worst_cities),
                "npc_cash_change_all": _r4(npc_cash),
                "npc_partial_asset_change_all": _r4(npc_asset),
                "npc_carrier_completed_profit": _r4(sum(sum(v[sl_slice]) for v in r["carrier_profit_day"].values())),
                "npc_relay_completed_profit": _r4(sum(sum(v[sl_slice]) for v in r["relay_profit_day"].values())),
            })
    _save_csv(out_dir / f"{prefix}staple_npc_risk.csv", risk_rows)

    # 9. Observable & missing-data audit matrix
    obs_rows = [
        {"question": "Q1", "metric": "RE0016 PR052/PR053 期首・流入・消費・期末", "source_column": "flows[RE0016][pid]", "unit": "units", "timing": "day 120..179 daily", "status": "実測", "missing_handling": "NA", "limitation": "なし（保存残差<1e-6確認）"},
        {"question": "Q1", "metric": "用途別着荷（IRON/TIN/COPPER/household/other）", "source_column": "received.jobs / arrivals / events(deliver) / npc(side=buy)", "unit": "units", "timing": "arrival day", "status": "実測", "missing_handling": "0", "limitation": "日次到着ベース、同日内順序なし"},
        {"question": "Q1", "metric": "製鉄制約日・実投入・実生産", "source_column": "detail.industry.recipes[RE0016:IRON:1]", "unit": "days / units", "timing": "day 120..179 daily", "status": "実測", "missing_handling": "NA", "limitation": "なし"},
        {"question": "Q2", "metric": "SMITH:1/2 別 PR036 投入・製品生産・期首鉄塊取崩", "source_column": "detail.industry.recipes[RE0016:SMITH:1|2] + flows[RE0016][PR036]", "unit": "units", "timing": "day 120..179 daily", "status": "実測", "missing_handling": "NA", "limitation": "当日鉄塊生産への帰属は仮定しない"},
        {"question": "Q3", "metric": "自由在庫・保護量・余剰(>=1単位日数)", "source_column": "stock[city][pid] ([free, assigned, protected, physical])", "unit": "units / city-days", "timing": "end of day", "status": "実測", "missing_handling": "NA", "limitation": "日次スナップショット、日中一時余剰は未観測"},
        {"question": "Q3", "metric": "同一日book上の隣接市理論黒字組数", "source_column": "book + data/routes.csv", "unit": "pair-days", "timing": "end of day", "status": "算出(近似)", "missing_handling": "NA", "limitation": "動的rank_mult/税率/通行料が未保存のため固定近似(税3%・運賃2.0*days)で算出"},
        {"question": "Q3", "metric": "NPC内部の記憶価格表（stale intelの中身）", "source_column": "(未保存)", "unit": "price/qty", "timing": "morning decision", "status": "未観測_NA", "missing_handling": "NA", "limitation": "decisions.intelは[source,observed,received]時刻のみ保存。商品非採択の厳密理由は推定止まり"},
        {"question": "Q3", "metric": "NPC計画カート・拒否・縮小・仕入・販売・期末保有", "source_column": "decisions / npc / npc_lots", "unit": "units / events", "timing": "day 120..179", "status": "実測", "missing_handling": "0", "limitation": "同一荷物の取引ID結合は未実装（集計分離）"},
        {"question": "Q4", "metric": "プレイヤー商機（既存定義）", "source_column": "detail.public + player.cash", "unit": "item-days / days", "timing": "day 120..179", "status": "実測", "missing_handling": "NA", "limitation": "RE0001周辺3市のみ。NPC情報範囲とは別"},
        {"question": "Q5", "metric": "NPC現金収支分解・自己所有FIFO原価差", "source_column": "fleet.cash / npc / arrivals / events / npc_lots", "unit": "G", "timing": "day 120..179", "status": "実測", "missing_handling": "NA", "limitation": "委託荷は除外。未決済委託報酬等は別掲。現金残差<1e-6、FIFO残差<1e-6"},
        {"question": "R1-1", "metric": "注文生成時 reason 内訳 / raw / trigger / small_net / lead / window", "source_column": "(未保存)", "unit": "count / units / days", "timing": "purpose_orders.prepare", "status": "未観測_NA", "missing_handling": "NA", "limitation": "morning.book / EOD book の 0 件から注文生成自体 0 件とは断定せず、コード上の small_lot 条件とスロット最大値から構造的制約を区別"},
        {"question": "R1-2", "metric": "RT14 配分前残高・消費内訳・中継再開消費・製鉄候補成立有無", "source_column": "origin_ticks / shipment.jobs / shipment.resumed / book", "unit": "ticks / units", "timing": "day 120..179", "status": "実測", "missing_handling": "NA", "limitation": "配分順の不採択理由列が未保存の日は候補または未確認(cause_unconfirmed)として扱う"},
        {"question": "共通", "metric": "日次非消費RNG / 丸め同点群内厳密順", "source_column": "(未保存)", "unit": "rng / rank", "timing": "day 120..179", "status": "未観測_NA", "missing_handling": "NA", "limitation": "#116からの既知制約を継承（終端RNG 197902706のみ一致確認）"},
    ]
    _save_csv(out_dir / f"{prefix}observables.csv", obs_rows)

    # 10. R1-1 Maintenance order-path diagnostic summary (PR057 / PR088)
    maint_rows = []
    for label in ("F1", "F2"):
        md_all = results[label]["maint_diag"]
        for pid in ("PR057", "PR088"):
            md = md_all[pid]
            maint_rows.append({
                "label": label,
                "pid": pid,
                "morning_buy_open_60d": md["morning_buy_open"],
                "eod_buy_open_60d": md["eod_buy_open"],
                "order_gen_reason_log": "NA",
                "small_lot_window_days": 90,
                "slot_count_day179": md["slot_count_day179"],
                "day179_unmet_sum": _r4(md["day179_unmet_sum"]),
                "slot_max_unmet_60d": _r4(md["slot_max_unmet"]),
                "slot_proj90_max_60d": _r4(md["slot_proj90_max"]),
                "slot_proj90_ge1_slot_days_60d": md["slot_proj90_ge1_city_days"],
                "city_unmet_max_60d": _r4(md["city_unmet_max"]),
                "city_unmet_ge1_city_days_60d": md["city_unmet_ge1_city_days"],
                "city_proj90_net_ge1_city_days_60d": md["city_proj90_net_ge1_city_days"],
                "city_proj90_net_ge1_unique_cities": len(md["city_proj90_net_ge1_cities"]),
                "note": "slot_unit_cannot_reach_1_within_90d_small_lot_window" if md["slot_proj90_ge1_city_days"] == 0 else "check_slot_triggers",
            })
    _save_csv(out_dir / f"{prefix}maint_audit.csv", maint_rows)


def run_self_test() -> None:
    _check(__debug__, "Assertions required")

    # 1. Missing/duplicate/out-of-order day rejection
    validate_day_list(list(range(120, 125)), 120, 5)
    for bad in ([120, 121, 123, 124, 125], [120, 121, 121, 123, 124], [120, 122, 121, 123, 124], [120, 121, 122]):
        try:
            validate_day_list(bad, 120, 5)
        except AssertionError:
            pass
        else:
            raise AssertionError(f"should reject bad day list: {bad}")

    # 2. Strict purpose separation (TIN/household MUST NOT count as IRON)
    _check(classify_re0016_arrival_purpose("industry:RE0016:IRON") == "IRON", "IRON misclassified")
    _check(classify_re0016_arrival_purpose("industry:RE0016:TIN") == "TIN", "TIN leaked into IRON")
    _check(classify_re0016_arrival_purpose("household") == "household", "household leaked into IRON")
    _check(classify_re0016_arrival_purpose("industry:RE0016:COPPER") == "COPPER", "COPPER misclassified")

    # 3. Delegated cargo excluded from NPC self-owned FIFO valuation
    fake_lots = {"NPC02": {"PR015": [{"cost": 28.0, "quantity": 2}]}}
    _check(abs(sum_self_owned_fifo_cost(fake_lots, "NPC02") - 56.0) < 1e-9, "self-owned FIFO sum wrong")
    _check(sum_self_owned_fifo_cost(fake_lots, "NPC03") == 0.0, "delegated/other actor leaked into FIFO")

    # 4. NPC daily cash & FIFO reconciliation + double-counted fee detection
    ev_buy = {"actor": "NPC02", "side": "sell", "gross": 28.0}
    ev_move = {"actor": "NPC02", "edge": "RT01", "total": 4.2}
    rec_ok = reconcile_npc_day("NPC02", 100.0, 67.8, 0.0, 28.0, [ev_buy, ev_move], [], [])
    _check(abs(rec_ok["other_cash_flow"]) < 1e-9, f"unexpected cash residual: {rec_ok['other_cash_flow']}")
    _check(abs(rec_ok["fifo_residual"]) < 1e-9, f"unexpected fifo residual: {rec_ok['fifo_residual']}")
    _check(abs(rec_ok["partial_asset_change"] - (-4.2)) < 1e-9, f"wrong partial asset change: {rec_ok['partial_asset_change']}")
    # Double-counting travel fee causes non-zero residual
    rec_dup = reconcile_npc_day("NPC02", 100.0, 67.8, 0.0, 28.0, [ev_buy, ev_move, ev_move], [], [])
    _check(abs(rec_dup["other_cash_flow"] - 4.2) < 1e-9, "double-counted travel fee not flagged")

    # 5. Relay leg settlement (no double count with carrier)
    rel_ev = {"legs": [[["npc", "NPC03", ""], ["city_private", "RE0008", ""], 4.0, "mr4_travel"], [["escrow", "mr5b2a:1", "first"], ["npc", "NPC03", ""], 20.0, "relay_reward"]]}
    rec_rel = reconcile_npc_day("NPC03", 50.0, 66.0, 0.0, 0.0, [], [], [rel_ev])
    _check(abs(rec_rel["other_cash_flow"]) < 1e-9 and rec_rel["relay_revenue_paid"] == 20.0 and rec_rel["relay_cost_paid"] == 4.0, "relay reconciliation failed")

    # 6. Opportunity consecutive streak check
    _check(_max_streak([False, True, True, True, False, True]) == 3, "max_streak wrong")
    _check(_max_streak([False, False]) == 0, "max_streak zero wrong")
    opp_res = opportunities([{"A/P1": 2}, {"A/P1": 2, "B/P2": 1}, {}, {"A/P1": 2}])
    _check(opp_res["positive"] == 4 and opp_res["zero_days"] == 1 and opp_res["longest"] == 2, f"opportunities wrong: {opp_res}")

    # 7. Missing value formatting keeps NA distinct from 0
    _check(_r6(None) == "NA" and _r6(math.nan) == "NA" and _r6(0.0) == 0.0, "NA vs 0 formatting failed")

    # 8. R1-2 coal-bound day classifier regression tests (must NOT overclaim rt14_capacity_short from closing<80 alone)
    _check(classify_coal_bound_day(0.5, 0.5, 0, 3, 0, 80, 0, 0, 0) == "source_shortage", "source_shortage")
    _check(classify_coal_bound_day(37.0, 0.1, 1, 3, 37, 80, 0, 0, 0) == "in_transit_or_waiting_delay", "Day139 in_transit")
    _check(classify_coal_bound_day(20.0, 0.8, 0, 0, 19, 80, 0, 0, 0) == "no_open_iron_buy_order", "no_buy")
    _check(classify_coal_bound_day(20.0, 0.8, 0, 3, 0, 80, 0, 0, 0) == "no_open_re0014_sell_order", "no_sell")
    _check(classify_coal_bound_day(20.0, 0.8, 0, 3, 19, 40, 40, 0, 0) == "rt14_pre_alloc_short_candidate", "pre_alloc_short")
    _check(classify_coal_bound_day(20.0, 0.8, 0, 3, 19, 80, 0, 0, 80) == "rt14_resume_consumed_candidate", "resume_consumed")
    _check(classify_coal_bound_day(20.0, 0.8, 0, 3, 19, 80, 0, 80, 0) == "same_product_competition_or_capacity_candidate", "Day125 same_product_comp")
    _check(classify_coal_bound_day(20.0, 0.8, 0, 3, 19, 80, 0, 0, 0) == "cause_unconfirmed", "closing<80 without consumption evidence must be unconfirmed")

    print("5f2 INDUSTRY-TRADE CHECK SELF-TEST PASS (day-seq, purpose-sep, delegated-excl, cash/fifo-recon, double-fee, relay-legs, opp-streak, NA-vs-0, r1-2-coal-classifier)")


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__, file=sys.stderr)
        return 2
    if args == ["--self-test"]:
        run_self_test()
        return 0
    if args[0] == "--run":
        _check(len(args) in (3, 5), "usage: --run <handoff_extracted_dir> <out_dir> [--archive <tar.gz>]")
        handoff_dir = Path(args[1])
        out_dir = Path(args[2])
        archive_path = Path(args[4]) if len(args) == 5 and args[3] == "--archive" else None
        masters = _load_masters(REPO_ROOT)
        u0b_meta = _verify_u0b_files(handoff_dir, archive_path)
        results = {}
        for label in ("F1", "F2"):
            results[label] = analyze_run(label, u0b_meta[label]["jsonl"], masters)
        write_reports(results, u0b_meta, masters, out_dir)
        print(json.dumps({
            label: {
                "shipped": r["shipped"],
                "delivered": r["delivered"],
                "open_end": r["open_end"],
                "opp_item_days": r["opp_item_days"],
                "opp_days": r["opp_days"],
                "npc_cash_change": round(r["npc_cash_change"], 4),
                "npc_partial_asset_change": round(sum(sum(x["partial_asset_change"] for x in seq) for seq in r["npc_daily"].values()), 4),
                "max_flow_residual": r["max_flow_residual"],
                "max_npc_cash_residual": r["max_npc_cash_residual"],
                "max_npc_fifo_residual": r["max_npc_fifo_residual"],
                "npc_intel_summary": r["npc_intel_summary"],
            }
            for label, r in results.items()
        }, ensure_ascii=False, indent=2))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
