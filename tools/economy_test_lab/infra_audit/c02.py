"""C02 streaming reconciliation for 5d/5d2 (`5d-jsonl-v1`) raw JSONL files."""

from __future__ import annotations

import math
from collections import Counter
from pathlib import Path
from typing import Any

from .constants import (
    CASH_ABS_TOL,
    INFRA_CONVERTER_VERSION,
    ORIGIN_KEYED_MODES,
    QTY_ABS_TOL,
    SHARED_ROAD_MODES,
    make_infra_check as make_check,
)
from .io_stream import InfraFormatError, iter_jsonl_records
from .plan import InfraRole

REQUIRED_ORIGIN_TICK_FIELDS = ("prev", "added", "overflow", "used", "closing")


def _is_strict_num(val: Any) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(float(val))


def _is_header(obj: dict[str, Any], line_no: int) -> bool:
    return obj.get("record_type") == "header" or (line_no == 1 and "initial" in obj)


def _is_footer(obj: dict[str, Any]) -> bool:
    return obj.get("record_type") == "footer" or ("complete" in obj and "day" in obj and "shipment" not in obj)


def _job_origin(j: dict[str, Any]) -> str | None:
    src = j.get("src")
    return src if isinstance(src, str) and src else None


def _job_first_edge(j: dict[str, Any]) -> str | None:
    p = j.get("path")
    if isinstance(p, dict):
        edges = p.get("edges")
        if isinstance(edges, list) and edges and isinstance(edges[0], str):
            return edges[0]
    if isinstance(j.get("edge"), str):
        return j["edge"]
    return None


def _job_current_edge(j: dict[str, Any]) -> str | None:
    p = j.get("path")
    idx = j.get("index", 0)
    if isinstance(p, dict) and isinstance(idx, int) and not isinstance(idx, bool):
        edges = p.get("edges")
        if isinstance(edges, list) and 0 <= idx < len(edges) and isinstance(edges[idx], str):
            return edges[idx]
    if isinstance(j.get("edge"), str):
        return j["edge"]
    return None


def _owner_from_payer(j: dict[str, Any]) -> str | None:
    payer = j.get("payer")
    if isinstance(payer, list) and len(payer) >= 2:
        return f"{payer[0]}:{payer[1]}"
    if isinstance(payer, str) and payer:
        return payer
    if isinstance(j.get("buyer_owner"), str) and j["buyer_owner"]:
        return j["buyer_owner"]
    return None


def _extract_edge_departures(
    sent_jobs: list[dict[str, Any]],
    resumed_ids: list[Any],
    prev_bg: dict[str, dict[str, Any]],
    unit_ticks: int,
) -> tuple[Counter[tuple[str, str]], Counter[str]]:
    by_origin: Counter[tuple[str, str]] = Counter()
    by_road: Counter[str] = Counter()
    for j in sent_jobs:
        edge = _job_first_edge(j)
        src = _job_origin(j)
        size = j.get("size", 1)
        if edge and src and isinstance(size, (int, float)) and not isinstance(size, bool):
            cost = int(round(size * unit_ticks))
            by_origin[(edge, src)] += cost
            by_road[edge] += cost
    for rid in resumed_ids:
        key = str(rid)
        j = prev_bg.get(key)
        if j is None:
            continue
        edge = _job_current_edge(j)
        src = _job_origin(j)
        size = j.get("size", 1)
        if edge and src and isinstance(size, (int, float)) and not isinstance(size, bool):
            cost = int(round(size * unit_ticks))
            by_origin[(edge, src)] += cost
            by_road[edge] += cost
    return by_origin, by_road


def run_c02_for_role(
    role: InfraRole,
    raw_path: Path,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Stream a single role's JSONL for C02 reconciliation and extract daily summaries for C03."""
    rel = role.artifacts["raw_jsonl"].rel_path
    mode = role.settings.mode
    is_origin_mode = mode in ORIGIN_KEYED_MODES
    is_shared_mode = mode in SHARED_ROAD_MODES
    unit_ticks = 16 if is_origin_mode else 8

    checks: list[dict[str, Any]] = []
    day_summaries: list[dict[str, Any]] = []

    day_cont_ng = 0
    day_cont_first: dict[str, Any] | None = None

    flow_ng = 0
    flow_first: dict[str, Any] | None = None
    flow_count = 0

    origin_ng = 0
    origin_first: dict[str, Any] | None = None
    origin_count = 0

    escrow_ng = 0
    escrow_first: dict[str, Any] | None = None
    escrow_count = 0

    res_ng = 0
    res_first: dict[str, Any] | None = None
    res_count = 0
    res_missing_detail = False
    res_missing_first: dict[str, Any] | None = None
    res_source_counts: Counter[str] = Counter()
    res_union_seen = False

    cap_ng = 0
    cap_first: dict[str, Any] | None = None
    cap_count = 0
    cap_seen_ledger = False
    cap_unit_mismatch = False
    cap_missing_first: dict[str, Any] | None = None
    cap_missing_count = 0
    materialized_keys: set[str] = set()
    last_closing_by_key: dict[str, tuple[float, int]] = {}

    seen_jobs: dict[str, dict[str, Any]] = {}
    open_jobs: dict[str, dict[str, Any]] = {}
    settled_jobs: dict[str, int] = {}
    escrow_by_src: Counter[str] = Counter()
    prev_bg: dict[str, dict[str, Any]] = {}
    prev_day = role.initial_day
    days_seen = 0
    has_header = False
    has_footer = False
    protected_seen = False

    for ln, obj in iter_jsonl_records(raw_path, rel):
        if _is_header(obj, ln) and not has_header:
            has_header = True
            init = obj.get("initial")
            if isinstance(init, dict):
                if isinstance(init.get("day"), int) and not isinstance(init.get("day"), bool):
                    prev_day = init["day"]
                if isinstance(init.get("bg"), dict):
                    prev_bg = {str(k): v for k, v in init["bg"].items() if isinstance(v, dict)}
            continue
        if _is_footer(obj):
            has_footer = True
            continue

        days_seen += 1
        exp_day = role.initial_day + days_seen
        day = obj.get("day")
        ship = obj.get("shipment")
        recv = obj.get("received")
        bg = obj.get("bg")
        receipts = obj.get("receipts")

        if (
            not isinstance(day, int) or isinstance(day, bool) or day != exp_day
            or not isinstance(ship, dict) or ship.get("day") != (day - 1 if isinstance(day, int) else -1)
            or not isinstance(recv, dict) or recv.get("day") != day
        ):
            day_cont_ng += 1
            if day_cont_first is None:
                day_cont_first = {
                    "day": day if isinstance(day, int) else exp_day,
                    "expected_day": exp_day,
                    "ship_day": ship.get("day") if isinstance(ship, dict) else None,
                    "recv_day": recv.get("day") if isinstance(recv, dict) else None,
                    "source_line": ln,
                    "run_id": role.run_id,
                    "reason": "day_continuity_or_ship_recv_day_mismatch",
                }
            if not isinstance(day, int) or isinstance(day, bool):
                continue

        sent_jobs = ship.get("jobs", []) if isinstance(ship, dict) and isinstance(ship.get("jobs"), list) else []
        resumed_ids = ship.get("resumed", []) if isinstance(ship, dict) and isinstance(ship.get("resumed"), list) else []
        arrived_jobs = recv.get("jobs", []) if isinstance(recv, dict) and isinstance(recv.get("jobs"), list) else []
        relay_edges = recv.get("edges", []) if isinstance(recv, dict) and isinstance(recv.get("edges"), list) else []
        bg_map = {str(k): v for k, v in bg.items() if isinstance(v, dict)} if isinstance(bg, dict) else {}

        # Optional per-day capacity unit declaration check (forbid mixing 8 vs 16 ticks)
        if "capacity_unit" in obj and obj["capacity_unit"] is not None:
            expected_u = "16ticks" if is_origin_mode else "8ticks"
            if obj["capacity_unit"] != expected_u:
                cap_unit_mismatch = True
                cap_ng += 1
                if cap_first is None:
                    cap_first = {
                        "day": day,
                        "source_line": ln,
                        "run_id": role.run_id,
                        "reason": f"capacity_unit_mix(expected={expected_u}, actual={obj['capacity_unit']})",
                    }

        # 1. Check initial shipments (shipment.jobs)
        for j in sent_jobs:
            if not isinstance(j, dict):
                flow_ng += 1
                continue
            flow_count += 1
            jid = str(j.get("job_id"))
            src = _job_origin(j)
            qty = j.get("quantity", 1)
            if jid in seen_jobs:
                flow_ng += 1
                if flow_first is None:
                    flow_first = {"day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id, "reason": "duplicate_job_id_shipped"}
                continue
            if not src:
                origin_ng += 1
                if origin_first is None:
                    origin_first = {"day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id, "reason": "missing_origin_src_on_ship"}
            else:
                origin_count += 1
            goods_val = float(j.get("goods", j.get("ask", 0.0)))
            res_goods = float(j.get("reserved_goods", goods_val))
            escrow_count += 1
            if goods_val < -CASH_ABS_TOL or not math.isclose(goods_val, res_goods, rel_tol=0.0, abs_tol=CASH_ABS_TOL):
                escrow_ng += 1
                if escrow_first is None:
                    escrow_first = {
                        "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                        "reason": "ship_escrow_mismatch_or_negative", "goods": goods_val, "reserved_goods": res_goods,
                    }
            seen_jobs[jid] = {
                "src": src,
                "dest": j.get("dest"),
                "pid": j.get("pid"),
                "quantity": qty,
                "goods": goods_val,
                "payer": _owner_from_payer(j),
                "departure_day": j.get("departure_day", day - 1),
            }
            open_jobs[jid] = seen_jobs[jid]
            if src:
                escrow_by_src[src] += goods_val

        # 2. Check resumed waits (shipment.resumed) — distinct from initial ship
        seen_resumed_today: set[str] = set()
        for rid in resumed_ids:
            rkey = str(rid)
            flow_count += 1
            if rkey in seen_resumed_today or rkey not in prev_bg:
                flow_ng += 1
                if flow_first is None:
                    flow_first = {"day": day, "source_line": ln, "target_id": rkey, "run_id": role.run_id, "reason": "invalid_or_duplicate_resumed_job"}
            seen_resumed_today.add(rkey)

        # 3. Check relay edge hops (received.edges) — distinct from final delivery; check origin immutability
        for hop in relay_edges:
            if isinstance(hop, dict):
                jid = str(hop.get("job_id"))
                hop_src = hop.get("src", hop.get("origin"))
                if jid in seen_jobs and hop_src is not None:
                    origin_count += 1
                    if hop_src != seen_jobs[jid]["src"]:
                        origin_ng += 1
                        if origin_first is None:
                            origin_first = {
                                "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                "reason": "origin_changed_on_relay",
                                "expected_origin": seen_jobs[jid]["src"],
                                "actual_origin": hop_src,
                            }
            elif isinstance(hop, list) and len(hop) >= 4:
                jid = str(hop[0])
                if jid not in seen_jobs:
                    flow_ng += 1
                    if flow_first is None:
                        flow_first = {"day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id, "reason": "relay_hop_unknown_job"}

        # 4. Check final deliveries (received.jobs) — release escrow & detect duplicate settlement
        for j in arrived_jobs:
            if not isinstance(j, dict):
                flow_ng += 1
                continue
            flow_count += 1
            jid = str(j.get("job_id"))
            escrow_count += 1
            if jid in settled_jobs:
                escrow_ng += 1
                if escrow_first is None:
                    escrow_first = {
                        "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                        "reason": "duplicate_settlement", "first_settled_day": settled_jobs[jid],
                    }
                continue
            if jid not in open_jobs:
                escrow_ng += 1
                if escrow_first is None:
                    escrow_first = {
                        "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                        "reason": "delivery_without_open_job",
                    }
                continue
            orig = open_jobs.pop(jid)
            settled_jobs[jid] = day
            arr_src = _job_origin(j)
            origin_count += 1
            if arr_src != orig["src"]:
                origin_ng += 1
                if origin_first is None:
                    origin_first = {
                        "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                        "reason": "origin_changed_on_delivery",
                        "expected_origin": orig["src"],
                        "actual_origin": arr_src,
                    }
            if orig["src"]:
                escrow_by_src[orig["src"]] -= float(j.get("goods", orig["goods"]))

        # 5. Check pending background jobs (bg) continuity + origin immutability + escrow balance
        sent_qty = sum(float(j.get("quantity", 1)) for j in sent_jobs if isinstance(j, dict))
        arr_qty = sum(float(j.get("quantity", 1)) for j in arrived_jobs if isinstance(j, dict))
        prev_pending_qty = sum(float(j.get("quantity", 1)) for j in prev_bg.values())
        cur_transit_qty = sum(float(j.get("quantity", 1)) for j in bg_map.values() if j.get("state") == "transit")
        cur_waiting_qty = sum(float(j.get("quantity", 1)) for j in bg_map.values() if j.get("state") == "waiting")
        cur_pending_qty = cur_transit_qty + cur_waiting_qty

        flow_count += 1
        if not math.isclose(prev_pending_qty + sent_qty - arr_qty, cur_pending_qty, rel_tol=0.0, abs_tol=QTY_ABS_TOL):
            flow_ng += 1
            if flow_first is None:
                flow_first = {
                    "day": day, "source_line": ln, "run_id": role.run_id,
                    "reason": "pending_flow_mismatch",
                    "expected": prev_pending_qty + sent_qty - arr_qty,
                    "actual": cur_pending_qty,
                }
        if set(bg_map.keys()) != set(open_jobs.keys()):
            flow_ng += 1
            if flow_first is None:
                flow_first = {
                    "day": day, "source_line": ln, "run_id": role.run_id,
                    "reason": "open_jobs_vs_bg_keys_mismatch",
                    "missing_in_bg": sorted(set(open_jobs.keys()) - set(bg_map.keys()))[:5],
                    "extra_in_bg": sorted(set(bg_map.keys()) - set(open_jobs.keys()))[:5],
                }

        bg_escrow_by_src: Counter[str] = Counter()
        for jid, j in bg_map.items():
            if jid in seen_jobs:
                origin_count += 1
                j_src = _job_origin(j)
                if j_src != seen_jobs[jid]["src"]:
                    origin_ng += 1
                    if origin_first is None:
                        origin_first = {
                            "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                            "reason": "origin_changed_in_bg",
                            "expected_origin": seen_jobs[jid]["src"],
                            "actual_origin": j_src,
                        }
                if seen_jobs[jid]["src"]:
                    bg_escrow_by_src[seen_jobs[jid]["src"]] += float(j.get("reserved_goods", 0.0))

        for src_city in set(escrow_by_src.keys()) | set(bg_escrow_by_src.keys()):
            escrow_count += 1
            if not math.isclose(escrow_by_src[src_city], bg_escrow_by_src[src_city], rel_tol=0.0, abs_tol=CASH_ABS_TOL):
                escrow_ng += 1
                if escrow_first is None:
                    escrow_first = {
                        "day": day, "source_line": ln, "target_id": src_city, "run_id": role.run_id,
                        "reason": "escrow_balance_mismatch_by_origin",
                        "expected": escrow_by_src[src_city],
                        "actual": bg_escrow_by_src[src_city],
                    }

        # Check per-owner cash non-negativity (never rely solely on 94,700G total)
        funds = obj.get("funds")
        if isinstance(funds, dict):
            for bucket in ("private", "public"):
                b_map = funds.get(bucket)
                if isinstance(b_map, dict):
                    for owner_id, bal in b_map.items():
                        if isinstance(bal, (int, float)) and not isinstance(bal, bool):
                            escrow_count += 1
                            if float(bal) < -CASH_ABS_TOL:
                                escrow_ng += 1
                                if escrow_first is None:
                                    escrow_first = {
                                        "day": day, "source_line": ln, "target_id": f"{bucket}:{owner_id}", "run_id": role.run_id,
                                        "reason": "negative_owner_cash", "actual": bal,
                                    }

        # 6. Check reservations: receipts (buyer arrival) vs protected (seller stock)
        # Real format (per gom_c02c_mr5b2a_relay_foundation_check.py L51-69):
        #   union of bg + fleet/player carrier_job.jobs + undelivered contracts, unique by job_id.
        #   BG escrow tracking above strictly excludes carrier_job and contracts.
        if isinstance(obj.get("protected"), dict):
            protected_seen = True
        if not isinstance(receipts, dict):
            if bg_map or any(k in obj for k in ("fleet", "player", "contracts")):
                res_missing_detail = True
                if res_missing_first is None:
                    res_missing_first = {
                        "day": day, "source_line": ln, "run_id": role.run_id,
                        "reason": "receipts_detail_missing",
                    }
        else:
            has_any_real_col = any(k in obj for k in ("fleet", "player", "contracts"))
            expected_claims: dict[str, tuple[str, dict[str, Any]]] = {}
            union_complete = True

            for jid, j in bg_map.items():
                expected_claims[jid] = ("bg", j)
                res_source_counts["bg"] += 1

            if has_any_real_col:
                res_union_seen = True
                missing_cols = [k for k in ("fleet", "player", "contracts") if k not in obj]
                if missing_cols:
                    union_complete = False
                    res_missing_detail = True
                    if res_missing_first is None:
                        res_missing_first = {
                            "day": day, "source_line": ln, "run_id": role.run_id,
                            "reason": "reservation_source_collections_missing",
                            "missing_collections": missing_cols,
                        }
                actors_to_scan: list[Any] = []
                if "fleet" in obj:
                    if not isinstance(obj["fleet"], list):
                        raise InfraFormatError(f"{rel}:{ln}: fleet は配列である必要があります")
                    actors_to_scan.extend(obj["fleet"])
                if "player" in obj:
                    if not isinstance(obj["player"], dict):
                        raise InfraFormatError(f"{rel}:{ln}: player はJSONオブジェクトである必要があります")
                    actors_to_scan.append(obj["player"])
                for actor in actors_to_scan:
                    if not isinstance(actor, dict):
                        raise InfraFormatError(f"{rel}:{ln}: fleet/player 要素はJSONオブジェクトである必要があります")
                    cj = actor.get("carrier_job")
                    if cj is None:
                        continue
                    if not isinstance(cj, dict):
                        raise InfraFormatError(f"{rel}:{ln}: carrier_job はJSONオブジェクトである必要があります")
                    cjobs = cj.get("jobs", [])
                    if not isinstance(cjobs, list):
                        raise InfraFormatError(f"{rel}:{ln}: carrier_job.jobs は配列である必要があります")
                    for j in cjobs:
                        if not isinstance(j, dict):
                            raise InfraFormatError(f"{rel}:{ln}: carrier_job.jobs 要素はJSONオブジェクトである必要があります")
                        if "job_id" not in j:
                            union_complete = False
                            res_missing_detail = True
                            if res_missing_first is None:
                                res_missing_first = {
                                    "day": day, "source_line": ln, "run_id": role.run_id,
                                    "reason": "reservation_source_fields_missing",
                                    "source": "carrier_job", "missing_fields": ["job_id"],
                                }
                            continue
                        jid = str(j["job_id"])
                        res_source_counts["carrier_job"] += 1
                        if jid in expected_claims:
                            res_ng += 1
                            if res_first is None:
                                res_first = {
                                    "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                    "reason": "duplicate_reservation_job_id",
                                    "sources": [expected_claims[jid][0], "carrier_job"],
                                }
                        else:
                            expected_claims[jid] = ("carrier_job", j)

                if "contracts" in obj:
                    if not isinstance(obj["contracts"], dict):
                        raise InfraFormatError(f"{rel}:{ln}: contracts はJSONオブジェクトである必要があります")
                    for _ck, ct in obj["contracts"].items():
                        if not isinstance(ct, dict):
                            raise InfraFormatError(f"{rel}:{ln}: contracts 要素はJSONオブジェクトである必要があります")
                        if ct.get("state") == "delivered":
                            continue
                        if "job_id" not in ct:
                            union_complete = False
                            res_missing_detail = True
                            if res_missing_first is None:
                                res_missing_first = {
                                    "day": day, "source_line": ln, "run_id": role.run_id,
                                    "reason": "reservation_source_fields_missing",
                                    "source": "contract", "missing_fields": ["job_id"],
                                }
                            continue
                        jid = str(ct["job_id"])
                        res_source_counts["contract"] += 1
                        if jid in expected_claims:
                            res_ng += 1
                            if res_first is None:
                                res_first = {
                                    "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                    "reason": "duplicate_reservation_job_id",
                                    "sources": [expected_claims[jid][0], "contract"],
                                }
                        else:
                            expected_claims[jid] = ("contract", ct)

            for rk, rv in receipts.items():
                if not isinstance(rv, dict):
                    raise InfraFormatError(f"{rel}:{ln}: receipts[{rk}] はJSONオブジェクトである必要があります")

            exp_keys = set(expected_claims.keys())
            rcpt_keys = set(receipts.keys())
            if union_complete and exp_keys != rcpt_keys:
                res_ng += 1
                if res_first is None:
                    res_first = {
                        "day": day, "source_line": ln, "run_id": role.run_id,
                        "reason": "receipts_keys_mismatch_union" if has_any_real_col else "receipts_keys_mismatch_bg",
                        "missing": sorted(exp_keys - rcpt_keys)[:5],
                        "extra": sorted(rcpt_keys - exp_keys)[:5],
                    }

            req_src_fields = ("job_id", "dest", "buy", "buy_id", "purpose", "pid", "eta", "quantity")
            for jid, (src_kind, j) in expected_claims.items():
                if jid not in receipts:
                    continue
                tkt = receipts[jid]
                if not isinstance(tkt, dict):
                    raise InfraFormatError(f"{rel}:{ln}: receipts[{jid}] はJSONオブジェクトである必要があります")
                res_count += 1
                if has_any_real_col:
                    miss_f = [k for k in req_src_fields if k not in j]
                    if miss_f:
                        res_missing_detail = True
                        if res_missing_first is None:
                            res_missing_first = {
                                "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                "reason": "reservation_source_fields_missing",
                                "source": src_kind, "missing_fields": miss_f,
                            }
                        continue
                    exp_tkt = {
                        "id": j["job_id"],
                        "city": j["dest"],
                        "key": j["buy"],
                        "buy_id": j["buy_id"],
                        "purpose": j["purpose"],
                        "pid": j["pid"],
                        "eta": j["eta"],
                        "remaining": j["quantity"],
                        "state": "reserved",
                    }
                    # Note: derived owner is NOT treated as an independent guarantee.
                    if src_kind == "bg":
                        exp_owner = seen_jobs[jid]["payer"] if jid in seen_jobs else _owner_from_payer(j)
                        tkt_owner = tkt.get("owner", tkt.get("buyer"))
                        if exp_owner is not None and tkt_owner is not None and tkt_owner != exp_owner:
                            res_ng += 1
                            if res_first is None:
                                res_first = {
                                    "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                    "reason": "reservation_owner_swap",
                                    "source": src_kind,
                                    "expected_owner": exp_owner,
                                    "actual_owner": tkt_owner,
                                }
                            continue
                    if (
                        tkt.get("id") != exp_tkt["id"]
                        or tkt.get("city") != exp_tkt["city"]
                        or tkt.get("key") != exp_tkt["key"]
                        or tkt.get("buy_id") != exp_tkt["buy_id"]
                        or tkt.get("purpose") != exp_tkt["purpose"]
                        or tkt.get("pid") != exp_tkt["pid"]
                        or tkt.get("eta") != exp_tkt["eta"]
                        or tkt.get("state") != exp_tkt["state"]
                        or not _is_strict_num(tkt.get("remaining"))
                        or not math.isclose(float(tkt["remaining"]), float(exp_tkt["remaining"]), rel_tol=0.0, abs_tol=QTY_ABS_TOL)
                    ):
                        res_ng += 1
                        if res_first is None:
                            res_first = {
                                "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                "reason": "reservation_ticket_mismatch",
                                "source": src_kind,
                                "expected": exp_tkt,
                                "actual": tkt,
                            }
                else:
                    exp_owner = seen_jobs[jid]["payer"] if jid in seen_jobs else _owner_from_payer(j)
                    tkt_owner = tkt.get("owner", tkt.get("buyer"))
                    if exp_owner is not None and tkt_owner is not None and tkt_owner != exp_owner:
                        res_ng += 1
                        if res_first is None:
                            res_first = {
                                "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                "reason": "reservation_owner_swap",
                                "expected_owner": exp_owner,
                                "actual_owner": tkt_owner,
                            }
                    elif (
                        not math.isclose(float(tkt.get("remaining", -1)), float(j.get("quantity", 1)), rel_tol=0.0, abs_tol=QTY_ABS_TOL)
                        or tkt.get("eta") != j.get("eta")
                        or tkt.get("city") != j.get("dest")
                        or tkt.get("pid") != j.get("pid")
                    ):
                        res_ng += 1
                        if res_first is None:
                            res_first = {
                                "day": day, "source_line": ln, "target_id": jid, "run_id": role.run_id,
                                "reason": "reservation_ticket_mismatch",
                                "expected": {"remaining": j.get("quantity", 1), "eta": j.get("eta"), "city": j.get("dest"), "pid": j.get("pid")},
                                "actual": tkt,
                            }

        # 7. Capacity ledger (#106 I6/I7/I8 origin_ticks, or I2-I5 shared ticks)
        dep_by_origin, dep_by_road = _extract_edge_departures(sent_jobs, resumed_ids, prev_bg, unit_ticks)
        has_blocked_edges = "blocked_edges" in obj
        blocked_edges: set[str] = set()
        if has_blocked_edges:
            blocked_raw = obj["blocked_edges"]
            if not isinstance(blocked_raw, list) or any(not isinstance(e, str) or e.strip() == "" for e in blocked_raw):
                raise InfraFormatError(f"{rel}:{ln}: blocked_edges は空でない文字列の配列である必要があります")
            blocked_edges = set(blocked_raw)
        elif is_origin_mode:
            cap_missing_count += 1
            if cap_missing_first is None:
                cap_missing_first = {
                    "day": day, "source_line": ln, "run_id": role.run_id,
                    "reason": "blocked_edges_missing_on_day",
                }

        if is_origin_mode:
            if "origin_ticks" not in obj:
                cap_missing_count += 1
                if cap_missing_first is None:
                    cap_missing_first = {
                        "day": day, "source_line": ln, "run_id": role.run_id,
                        "reason": "origin_ticks_missing_on_day",
                    }
            else:
                origin_ticks = obj["origin_ticks"]
                if not isinstance(origin_ticks, dict):
                    raise InfraFormatError(f"{rel}:{ln}: origin_ticks はJSONオブジェクトである必要があります")
                cap_seen_ledger = True
                # Detect missing previously-materialized or departing keys (distinguished from unmaterialized)
                for (edge_id, src_city), dep_cost in dep_by_origin.items():
                    okey = f"{edge_id}|{src_city}"
                    if okey not in origin_ticks:
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                "reason": "missing_origin_tick_entry_for_departure", "expected_used": dep_cost,
                            }
                for mkey in sorted(materialized_keys):
                    if mkey not in origin_ticks:
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": mkey, "run_id": role.run_id,
                                "reason": "missing_previously_materialized_origin_key",
                            }
                for okey, rec in sorted(origin_ticks.items()):
                    if not isinstance(rec, dict):
                        raise InfraFormatError(f"{rel}:{ln}: origin_ticks[{okey}] はJSONオブジェクトである必要があります")
                    if "materialized" in rec and not isinstance(rec["materialized"], bool):
                        raise InfraFormatError(f"{rel}:{ln}: origin_ticks[{okey}].materialized はboolである必要があります")
                    if rec.get("materialized") is False:
                        # Explicitly unmaterialized — skip balance equation unless departure occurred
                        parts = okey.split("|", 1)
                        if len(parts) == 2 and dep_by_origin.get((parts[0], parts[1]), 0) > 0:
                            cap_ng += 1
                            if cap_first is None:
                                cap_first = {
                                    "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                    "reason": "departure_on_unmaterialized_key",
                                }
                        continue
                    materialized_keys.add(okey)
                    cap_count += 1
                    parts = okey.split("|", 1)
                    edge_id = parts[0]
                    src_city = parts[1] if len(parts) == 2 else ""

                    missing_cols = [k for k in REQUIRED_ORIGIN_TICK_FIELDS if k not in rec]
                    if missing_cols:
                        # Validate types of any present columns first (type error -> exit 2)
                        for k in REQUIRED_ORIGIN_TICK_FIELDS:
                            if k in rec and not _is_strict_num(rec[k]):
                                raise InfraFormatError(
                                    f"{rel}:{ln}: origin_ticks[{okey}].{k} は真偽値ではない有限数値である必要があります"
                                )
                        cap_missing_count += 1
                        if cap_missing_first is None:
                            cap_missing_first = {
                                "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                "reason": "missing_origin_tick_fields",
                                "missing_fields": missing_cols,
                            }
                        continue

                    for k in REQUIRED_ORIGIN_TICK_FIELDS:
                        if not _is_strict_num(rec[k]):
                            raise InfraFormatError(
                                f"{rel}:{ln}: origin_ticks[{okey}].{k} は真偽値ではない有限数値である必要があります"
                            )

                    prev_t = rec["prev"]
                    added_t = rec["added"]
                    overflow_t = rec["overflow"]
                    used_t = rec["used"]
                    closing_t = rec["closing"]

                    # Carryover check for previously materialized keys on consecutive days
                    # (first materialization respects #106 lazy addition; missing intervening days return exit 3)
                    if okey in last_closing_by_key:
                        prev_closing, prev_closing_day = last_closing_by_key[okey]
                        if prev_closing_day == day - 1 and not math.isclose(
                            float(prev_t), float(prev_closing), rel_tol=0.0, abs_tol=QTY_ABS_TOL
                        ):
                            cap_ng += 1
                            if cap_first is None:
                                cap_first = {
                                    "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                    "reason": "origin_tick_carryover_mismatch",
                                    "prev_day": prev_closing_day,
                                    "expected_prev": prev_closing,
                                    "actual_prev": prev_t,
                                }
                    last_closing_by_key[okey] = (float(closing_t), day)

                    if closing_t < -QTY_ABS_TOL or prev_t < -QTY_ABS_TOL:
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                "reason": "negative_capacity_balance", "prev": prev_t, "closing": closing_t,
                            }
                    elif not math.isclose(prev_t + added_t - overflow_t - used_t, closing_t, rel_tol=0.0, abs_tol=QTY_ABS_TOL):
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                "reason": "capacity_balance_equation_mismatch",
                                "expected_closing": prev_t + added_t - overflow_t - used_t,
                                "actual_closing": closing_t,
                            }
                    if edge_id in blocked_edges and (added_t != 0 or overflow_t != 0 or used_t != 0 or closing_t != prev_t):
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                "reason": "blockade_freeze_violation",
                                "edge": edge_id, "prev": prev_t, "added": added_t, "overflow": overflow_t, "used": used_t, "closing": closing_t,
                            }
                    exp_used = dep_by_origin.get((edge_id, src_city), 0)
                    if not math.isclose(float(used_t), float(exp_used), rel_tol=0.0, abs_tol=QTY_ABS_TOL):
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": okey, "run_id": role.run_id,
                                "reason": "edge_departure_cost_mismatch",
                                "expected_used": exp_used, "actual_used": used_t,
                            }
        elif is_shared_mode:
            ticks = ship.get("ticks") if isinstance(ship, dict) else None
            if isinstance(ticks, dict):
                cap_seen_ledger = True
                for edge_id, bal in sorted(ticks.items()):
                    cap_count += 1
                    if not _is_strict_num(bal):
                        raise InfraFormatError(f"{rel}:{ln}: shipment.ticks[{edge_id}] は真偽値ではない有限数値である必要があります")
                    if bal < -QTY_ABS_TOL:
                        cap_ng += 1
                        if cap_first is None:
                            cap_first = {
                                "day": day, "source_line": ln, "target_id": edge_id, "run_id": role.run_id,
                                "reason": "negative_shared_road_ticks", "actual": bal,
                            }

        day_summaries.append({
            "day": day,
            "source_line": ln,
            "shipped": int(round(sent_qty)),
            "final_arrived": int(round(arr_qty)),
            "end_pending": int(round(cur_pending_qty)),
            "end_waiting": int(round(cur_waiting_qty)),
            "end_transit": int(round(cur_transit_qty)),
            "relay_hops": len(relay_edges),
            "resumed_count": len(resumed_ids),
            "total_cash": (
                float(funds.get("player", 0.0))
                + sum(float(v) for v in (funds.get("private") or {}).values() if isinstance(v, (int, float)))
                + sum(float(v) for v in (funds.get("public") or {}).values() if isinstance(v, (int, float)))
                + sum(escrow_by_src.values())
                if isinstance(funds, dict) else None
            ),
        })
        prev_bg = bg_map
        prev_day = day

    # Emit checks
    prefix = f"c02:{role.role}"
    ev = {"run_id": role.run_id, "mode": mode, "unit_ticks": unit_ticks, "converter_version": INFRA_CONVERTER_VERSION}

    if days_seen == 0:
        checks.append(make_check(
            f"{prefix}:day_continuity", "c02", "未実施",
            expected=f"{role.updates} daily records", actual="no_daily_records",
            count=0, ng_count=0, evidence=ev,
        ))
        return checks, {"days": [], "initial_day": role.initial_day, "updates": role.updates, "verdict": "未実施", "first_diff": None}

    checks.append(make_check(
        f"{prefix}:day_continuity", "c02", "OK" if day_cont_ng == 0 and days_seen == role.updates else "NG",
        expected=f"{role.updates} consecutive days",
        actual=f"days={days_seen}, ng={day_cont_ng}",
        count=days_seen, ng_count=day_cont_ng + (0 if days_seen == role.updates else 1),
        first_diff=day_cont_first, evidence=ev,
    ))
    checks.append(make_check(
        f"{prefix}:jobs_and_flow", "c02", "OK" if flow_ng == 0 else "NG",
        expected="unique jobs, flow balance (sent - arrived == pending_end - pending_prev), relay/resume separated",
        actual=f"checked={flow_count}, ng={flow_ng}",
        count=flow_count, ng_count=flow_ng, first_diff=flow_first, evidence=ev,
    ))
    checks.append(make_check(
        f"{prefix}:origin_immutability", "c02", "OK" if origin_ng == 0 else "NG",
        expected="origin src immutable across ship/relay/bg/delivery",
        actual=f"checked={origin_count}, ng={origin_ng}",
        count=origin_count, ng_count=origin_ng, first_diff=origin_first, evidence=ev,
    ))
    checks.append(make_check(
        f"{prefix}:escrow_and_settlement", "c02", "OK" if escrow_ng == 0 else "NG",
        expected="buyer escrow == held goods, no duplicate settlement, owner cash >= 0",
        actual=f"checked={escrow_count}, ng={escrow_ng}",
        count=escrow_count, ng_count=escrow_ng, first_diff=escrow_first, evidence=ev,
    ))
    res_scope = "union_bg_carrier_contract" if res_union_seen else "bg_only_no_fleet_player_contracts"
    res_ev: dict[str, Any] = {
        **ev,
        "protected_seen": protected_seen,
        "reservation_scope": res_scope,
        "derived_owner_used": False,
        "source_counts": {k: res_source_counts[k] for k in ("bg", "carrier_job", "contract")},
    }
    if res_ng > 0:
        if res_missing_first is not None:
            res_ev["missing_first"] = res_missing_first
        checks.append(make_check(
            f"{prefix}:reservations", "c02", "NG",
            expected="receipts matching unique union of bg + fleet/player carrier_job.jobs + undelivered contracts (protected separated)",
            actual=f"checked={res_count}, ng={res_ng}",
            count=res_count, ng_count=res_ng, first_diff=res_first, evidence=res_ev,
        ))
    elif res_missing_detail:
        miss_reason = str(res_missing_first.get("reason")) if isinstance(res_missing_first, dict) else "receipts_detail_missing"
        checks.append(make_check(
            f"{prefix}:reservations", "c02", "未実施",
            expected="receipts matching unique union of bg + fleet/player carrier_job.jobs + undelivered contracts (protected separated)",
            actual=miss_reason,
            count=res_count, ng_count=0, first_diff=res_missing_first, evidence=res_ev,
        ))
    else:
        checks.append(make_check(
            f"{prefix}:reservations", "c02", "OK",
            expected="receipts matching unique union of bg + fleet/player carrier_job.jobs + undelivered contracts (protected separated)",
            actual=f"checked={res_count}, ng=0",
            count=res_count, ng_count=0, first_diff=None, evidence=res_ev,
        ))

    if is_origin_mode:
        if cap_ng > 0:
            ev_ng = {**ev, "missing_count": cap_missing_count}
            if cap_missing_first is not None:
                ev_ng["missing_first"] = cap_missing_first
            checks.append(make_check(
                f"{prefix}:capacity_ledger", "c02", "NG",
                expected="prev + added - overflow - used == closing, carryover match, non-negative, blockade frozen (16ticks/size)",
                actual=f"checked={cap_count}, ng={cap_ng}, materialized_keys={len(materialized_keys)}",
                count=cap_count, ng_count=cap_ng, first_diff=cap_first, evidence=ev_ng,
            ))
        elif cap_missing_count > 0:
            if not cap_seen_ledger and not cap_unit_mismatch:
                checks.append(make_check(
                    f"{prefix}:capacity_ledger", "c02", "未実施",
                    expected="16-tick origin_ticks ledger (edge|origin)",
                    actual="origin_ticks_ledger_missing",
                    count=0, ng_count=0, evidence=ev,
                ))
            else:
                reason = str(cap_missing_first.get("reason")) if isinstance(cap_missing_first, dict) else "origin_ticks_incomplete"
                checks.append(make_check(
                    f"{prefix}:capacity_ledger", "c02", "未実施",
                    expected="all days with origin_ticks (5 required fields) and blocked_edges",
                    actual=reason,
                    count=cap_count, ng_count=cap_missing_count, first_diff=cap_missing_first, evidence=ev,
                ))
        elif not cap_seen_ledger and not cap_unit_mismatch:
            checks.append(make_check(
                f"{prefix}:capacity_ledger", "c02", "未実施",
                expected="16-tick origin_ticks ledger (edge|origin)",
                actual="origin_ticks_ledger_missing",
                count=0, ng_count=0, evidence=ev,
            ))
        else:
            checks.append(make_check(
                f"{prefix}:capacity_ledger", "c02", "OK",
                expected="prev + added - overflow - used == closing, carryover match, non-negative, blockade frozen (16ticks/size)",
                actual=f"checked={cap_count}, ng=0, materialized_keys={len(materialized_keys)}",
                count=cap_count, ng_count=0, first_diff=None, evidence=ev,
            ))
    elif is_shared_mode:
        if not cap_seen_ledger and not cap_unit_mismatch:
            checks.append(make_check(
                f"{prefix}:capacity_ledger", "c02", "未実施",
                expected="8-tick shared shipment.ticks",
                actual="shared_ticks_missing",
                count=0, ng_count=0, evidence=ev,
            ))
        else:
            checks.append(make_check(
                f"{prefix}:capacity_ledger", "c02", "OK" if cap_ng == 0 else "NG",
                expected="8-tick shared road ticks non-negative",
                actual=f"checked={cap_count}, ng={cap_ng}",
                count=cap_count, ng_count=cap_ng, first_diff=cap_first, evidence=ev,
            ))
    else:
        checks.append(make_check(
            f"{prefix}:capacity_ledger", "c02", "対象外",
            expected="infra mode I2-I8",
            actual=f"mode={mode}_no_infra_capacity",
            count=0, ng_count=0, evidence=ev,
        ))

    any_ng = any(c["status"] == "NG" for c in checks)
    any_unmet = any(c["status"] == "未実施" for c in checks)
    verdict = "NG" if any_ng else ("未実施" if any_unmet else "OK")
    first_ng = next((c["first_diff"] for c in checks if c["status"] == "NG" and c["first_diff"]), None)

    return checks, {
        "days": day_summaries,
        "initial_day": role.initial_day,
        "updates": role.updates,
        "verdict": verdict,
        "first_diff": first_ng,
    }
