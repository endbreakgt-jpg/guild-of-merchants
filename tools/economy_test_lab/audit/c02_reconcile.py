"""ET-3a C02 independent per-owner, per-product, per-day balance, transit, reservation, and settlement audit."""

from __future__ import annotations

from collections import defaultdict
from typing import Any

from ..checks import make_check
from .constants import CASH_ABS_TOL, QTY_ABS_TOL
from .models import BalanceRecord, ReservationRecord, RoleLedgerBundle, SettlementRecord, TransactionRecord
from .plan import ValidatedAuditRole


def _index_balances(
    records: tuple[BalanceRecord, ...],
    expected_days: tuple[int, ...],
) -> tuple[
    dict[tuple[int, str, str, str], BalanceRecord],
    dict[str, list[dict[str, Any]]],
]:
    """Index BalanceRecords and bucket structural balance anomalies by check category."""
    expected_day_set = set(expected_days)
    idx: dict[tuple[int, str, str, str], BalanceRecord] = {}
    anomalies: dict[str, list[dict[str, Any]]] = {
        "cash_escrow": [],
        "stock_transit": [],
        "reservations": [],
    }

    def _bucket(kind: str) -> str:
        if kind in ("cash", "escrow"):
            return "cash_escrow"
        if kind in ("stock", "in_transit"):
            return "stock_transit"
        return "reservations"

    for rec in records:
        b = _bucket(rec.asset_kind)
        tol = CASH_ABS_TOL if b == "cash_escrow" else QTY_ABS_TOL
        if rec.day not in expected_day_set:
            anomalies[b].append({
                "day": rec.day,
                "reason": "balance_day_out_of_range",
                "owner": rec.owner,
                "asset_kind": rec.asset_kind,
                "asset_id": rec.asset_id,
                "source": rec.loc.to_dict(),
            })
            continue
        if rec.opening < -tol or rec.closing < -tol:
            anomalies[b].append({
                "day": rec.day,
                "reason": "negative_reported_balance",
                "owner": rec.owner,
                "asset_kind": rec.asset_kind,
                "asset_id": rec.asset_id,
                "opening": rec.opening,
                "closing": rec.closing,
                "source": rec.loc.to_dict(),
            })
        key = (rec.day, rec.owner, rec.asset_kind, rec.asset_id)
        if key in idx:
            anomalies[b].append({
                "day": rec.day,
                "reason": "duplicate_balance_row",
                "owner": rec.owner,
                "asset_kind": rec.asset_kind,
                "asset_id": rec.asset_id,
                "source": rec.loc.to_dict(),
            })
        else:
            idx[key] = rec
    return idx, anomalies


def run_c02_reconciliation_for_role(
    role_cfg: ValidatedAuditRole,
    bundle: RoleLedgerBundle,
) -> list[dict[str, Any]]:
    """Independently derive expected balances from initial opening + ledger details and reconcile 4 separate checks."""
    role = role_cfg.role
    scope = f"role:{role}"
    expected_days = tuple(range(role_cfg.initial_day + 1, role_cfg.initial_day + role_cfg.updates + 1))
    expected_day_set = set(expected_days)
    day0 = expected_days[0]

    present = bundle.present_slots
    checks: list[dict[str, Any]] = []

    def _missing_slots(*needed: str) -> list[str]:
        return [s for s in needed if s not in present]

    bal_idx: dict[tuple[int, str, str, str], BalanceRecord] = {}
    bal_anomalies: dict[str, list[dict[str, Any]]] = {
        "cash_escrow": [],
        "stock_transit": [],
        "reservations": [],
    }
    if "balances" in present:
        bal_idx, bal_anomalies = _index_balances(bundle.balances, expected_days)

    # Pre-group transactions, reservations, settlements by day while preserving file order
    tx_by_day: dict[int, list[TransactionRecord]] = defaultdict(list)
    res_by_day: dict[int, list[ReservationRecord]] = defaultdict(list)
    stl_by_day: dict[int, list[SettlementRecord]] = defaultdict(list)
    for tx in bundle.transactions:
        tx_by_day[tx.day].append(tx)
    for rv in bundle.reservations:
        res_by_day[rv.day].append(rv)
    for st in bundle.settlements:
        stl_by_day[st.day].append(st)

    # ------------------------------------------------------------------
    # Shared physical replay (used by stock_transit, reservations, and settlements)
    # ------------------------------------------------------------------
    shipments: dict[str, dict[str, Any]] = {}
    deliveries: dict[str, dict[str, Any]] = {}
    shipment_remaining_eod: dict[tuple[int, str], float] = {}
    stock_eod: dict[tuple[int, str, str], float] = {}
    stock_transit_issues: list[dict[str, Any]] = []

    miss_st = _missing_slots("balances", "transactions")
    if miss_st:
        checks_stock_transit = make_check(
            f"c02_stock_transit:{role}",
            scope,
            "未実施",
            expected="balances and transactions datasets present",
            actual=f"missing_required_dataset:{','.join(miss_st)}",
            count=0,
            ng_count=0,
            notes="必須資料一式欠落のため在庫・輸送中検算は未実施",
        )
    else:
        stock_transit_issues.extend(bal_anomalies["stock_transit"])
        seen_tx_ids: set[str] = set()
        for tx in bundle.transactions:
            if tx.tx_id in seen_tx_ids:
                stock_transit_issues.append({
                    "day": tx.day,
                    "reason": "duplicate_tx_id",
                    "tx_id": tx.tx_id,
                    "source": tx.loc.to_dict(),
                })
            seen_tx_ids.add(tx.tx_id)
            if tx.day not in expected_day_set and tx.event_type != "cash_transfer":
                stock_transit_issues.append({
                    "day": tx.day,
                    "reason": "transaction_day_out_of_range",
                    "tx_id": tx.tx_id,
                    "source": tx.loc.to_dict(),
                })

        tracked_pairs: set[tuple[str, str]] = set()
        for (_d, owner, akind, aid) in bal_idx:
            if akind in ("stock", "in_transit"):
                tracked_pairs.add((owner, aid))
        for tx in bundle.transactions:
            if tx.event_type in ("ship", "deliver", "produce", "consume") and tx.product:
                if tx.from_owner:
                    tracked_pairs.add((tx.from_owner, tx.product))
                if tx.to_owner:
                    tracked_pairs.add((tx.to_owner, tx.product))

        exp_stock: dict[tuple[str, str], float] = {}
        exp_transit: dict[tuple[str, str], float] = {}
        for pair in sorted(tracked_pairs):
            owner, prod = pair
            b_st0 = bal_idx.get((day0, owner, "stock", prod))
            b_tr0 = bal_idx.get((day0, owner, "in_transit", prod))
            exp_stock[pair] = b_st0.opening if b_st0 is not None else 0.0
            exp_transit[pair] = b_tr0.opening if b_tr0 is not None else 0.0

        initial_untracked_transit = sum(exp_transit.values())
        checked_cells = 0

        for d in expected_days:
            # Verify opening carryover matches expected closing from d-1 (derived strictly from day0 opening + prior txs)
            for owner, prod in sorted(tracked_pairs):
                for akind, exp_map in (("stock", exp_stock), ("in_transit", exp_transit)):
                    rec = bal_idx.get((d, owner, akind, prod))
                    if rec is None:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "missing_balance_row",
                            "owner": owner,
                            "product": prod,
                            "asset_kind": akind,
                            "source": {"file": bundle.balances[0].loc.file, "line": 1},
                        })
                        continue
                    exp_open = exp_map[(owner, prod)]
                    if abs(rec.opening - exp_open) > QTY_ABS_TOL:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "opening_carryover_mismatch",
                            "owner": owner,
                            "product": prod,
                            "asset_kind": akind,
                            "expected": exp_open,
                            "actual": rec.opening,
                            "source": rec.loc.to_dict(),
                        })

            for tx in tx_by_day.get(d, []):
                et = tx.event_type
                if et == "cash_transfer":
                    if abs(tx.qty) > QTY_ABS_TOL or tx.product != "":
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "cash_transfer_with_physical_qty",
                            "tx_id": tx.tx_id,
                            "source": tx.loc.to_dict(),
                        })
                    continue

                if et == "ship":
                    if (
                        not tx.shipment_id
                        or tx.delivery_id != ""
                        or not tx.product
                        or tx.qty <= 0
                        or not tx.from_owner
                        or not tx.to_owner
                        or not tx.edge_id
                        or abs(tx.cash_amount) > CASH_ABS_TOL
                    ):
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "invalid_ship_record",
                            "tx_id": tx.tx_id,
                            "shipment_id": tx.shipment_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    if tx.shipment_id in shipments:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "duplicate_shipment_id",
                            "tx_id": tx.tx_id,
                            "shipment_id": tx.shipment_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    exp_stock[(tx.from_owner, tx.product)] -= tx.qty
                    exp_transit[(tx.from_owner, tx.product)] += tx.qty
                    shipments[tx.shipment_id] = {
                        "shipment_id": tx.shipment_id,
                        "seller": tx.from_owner,
                        "buyer": tx.to_owner,
                        "product": tx.product,
                        "shipped_qty": tx.qty,
                        "delivered_qty": 0.0,
                        "remaining_qty": tx.qty,
                        "last_edge": tx.edge_id,
                        "relay_hops": 0,
                        "ship_day": d,
                        "loc": tx.loc,
                    }

                elif et == "relay_pass":
                    # Multi-edge transit pass MUST NOT re-ship or deliver physical goods!
                    sh = shipments.get(tx.shipment_id)
                    if (
                        sh is None
                        or tx.delivery_id != ""
                        or tx.product != sh["product"]
                        or tx.qty <= 0
                        or tx.qty > sh["remaining_qty"] + QTY_ABS_TOL
                        or not tx.edge_id
                        or abs(tx.cash_amount) > CASH_ABS_TOL
                    ):
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "invalid_relay_pass",
                            "tx_id": tx.tx_id,
                            "shipment_id": tx.shipment_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    sh["last_edge"] = tx.edge_id
                    sh["relay_hops"] += 1

                elif et == "deliver":
                    sh = shipments.get(tx.shipment_id)
                    if (
                        sh is None
                        or not tx.delivery_id
                        or tx.product != sh["product"]
                        or tx.from_owner != sh["seller"]
                        or tx.to_owner != sh["buyer"]
                        or tx.qty <= 0
                        or abs(tx.cash_amount) > CASH_ABS_TOL
                    ):
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "invalid_deliver_record",
                            "tx_id": tx.tx_id,
                            "shipment_id": tx.shipment_id,
                            "delivery_id": tx.delivery_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    if tx.delivery_id in deliveries:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "duplicate_delivery_id",
                            "tx_id": tx.tx_id,
                            "delivery_id": tx.delivery_id,
                            "shipment_id": tx.shipment_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    if tx.qty > sh["remaining_qty"] + QTY_ABS_TOL:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "over_delivery_exceeds_in_transit",
                            "tx_id": tx.tx_id,
                            "delivery_id": tx.delivery_id,
                            "shipment_id": tx.shipment_id,
                            "expected_max_qty": sh["remaining_qty"],
                            "actual_qty": tx.qty,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    exp_transit[(sh["seller"], sh["product"])] -= tx.qty
                    exp_stock[(sh["buyer"], sh["product"])] += tx.qty
                    sh["delivered_qty"] += tx.qty
                    sh["remaining_qty"] = max(0.0, sh["remaining_qty"] - tx.qty)
                    deliveries[tx.delivery_id] = {
                        "delivery_id": tx.delivery_id,
                        "shipment_id": tx.shipment_id,
                        "day": d,
                        "seller": sh["seller"],
                        "buyer": sh["buyer"],
                        "product": sh["product"],
                        "qty": tx.qty,
                        "loc": tx.loc,
                    }

                elif et == "produce":
                    if not tx.product or not tx.to_owner or tx.from_owner != "" or tx.qty <= 0:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "invalid_produce_record",
                            "tx_id": tx.tx_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    exp_stock[(tx.to_owner, tx.product)] += tx.qty

                elif et == "consume":
                    if not tx.product or not tx.from_owner or tx.to_owner != "" or tx.qty <= 0:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "invalid_consume_record",
                            "tx_id": tx.tx_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    exp_stock[(tx.from_owner, tx.product)] -= tx.qty

            for sh_id, sh in shipments.items():
                shipment_remaining_eod[(d, sh_id)] = sh["remaining_qty"]

            for owner, prod in sorted(tracked_pairs):
                stock_eod[(d, owner, prod)] = exp_stock[(owner, prod)]
                for akind, exp_val in (("stock", exp_stock[(owner, prod)]), ("in_transit", exp_transit[(owner, prod)])):
                    checked_cells += 1
                    rec = bal_idx.get((d, owner, akind, prod))
                    if exp_val < -QTY_ABS_TOL:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": f"negative_expected_{akind}",
                            "owner": owner,
                            "product": prod,
                            "asset_kind": akind,
                            "expected": exp_val,
                            "source": rec.loc.to_dict() if rec else {"file": bundle.balances[0].loc.file, "line": 1},
                        })
                    if rec is not None and abs(rec.closing - exp_val) > QTY_ABS_TOL:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": f"closing_{akind}_mismatch",
                            "owner": owner,
                            "product": prod,
                            "asset_kind": akind,
                            "expected": exp_val,
                            "actual": rec.closing,
                            "diff": rec.closing - exp_val,
                            "source": rec.loc.to_dict(),
                        })

            if abs(initial_untracked_transit) <= QTY_ABS_TOL:
                open_by_pair: dict[tuple[str, str], float] = defaultdict(float)
                for sh in shipments.values():
                    open_by_pair[(sh["seller"], sh["product"])] += sh["remaining_qty"]
                for pair in sorted(tracked_pairs):
                    if abs(open_by_pair[pair] - exp_transit[pair]) > QTY_ABS_TOL:
                        stock_transit_issues.append({
                            "day": d,
                            "reason": "active_shipments_vs_transit_mismatch",
                            "owner": pair[0],
                            "product": pair[1],
                            "expected": open_by_pair[pair],
                            "actual": exp_transit[pair],
                            "source": {"file": bundle.balances[0].loc.file, "line": 1},
                        })

        stock_transit_issues.sort(key=lambda x: (int(x.get("day", 0)), str(x.get("owner", "")), str(x.get("asset_kind", ""))))
        checks_stock_transit = make_check(
            f"c02_stock_transit:{role}",
            scope,
            "NG" if stock_transit_issues else "OK",
            expected=f"per-owner per-product daily stock & in_transit match opening+txs (tol={QTY_ABS_TOL} qty)",
            actual=f"{len(stock_transit_issues)} discrepancy/discrepancies" if stock_transit_issues else f"{checked_cells} owner-product-day cells reconciled",
            count=checked_cells,
            ng_count=len(stock_transit_issues),
            first_diff=stock_transit_issues[0] if stock_transit_issues else None,
            examples=stock_transit_issues[:10],
            notes="予約は現物非加算・分納は明細単位・中継辺通過は再出荷/納品非算入・期末輸送中は未着繰越",
        )

    # ------------------------------------------------------------------
    # Check 1: Cash & Escrow reconciliation (per-owner, per-day, unit G)
    # ------------------------------------------------------------------
    miss_ce = _missing_slots("balances", "transactions", "settlements")
    if miss_ce:
        checks_cash_escrow = make_check(
            f"c02_cash_escrow:{role}",
            scope,
            "未実施",
            expected="balances, transactions, and settlements datasets present",
            actual=f"missing_required_dataset:{','.join(miss_ce)}",
            count=0,
            ng_count=0,
            notes="必須資料一式欠落のため現金・預託検算は未実施",
        )
    else:
        ce_issues: list[dict[str, Any]] = list(bal_anomalies["cash_escrow"])
        for tx in bundle.transactions:
            if tx.event_type == "cash_transfer" and tx.day not in expected_day_set:
                ce_issues.append({
                    "day": tx.day,
                    "reason": "cash_transfer_day_out_of_range",
                    "tx_id": tx.tx_id,
                    "source": tx.loc.to_dict(),
                })
        for st in bundle.settlements:
            if st.day not in expected_day_set:
                ce_issues.append({
                    "day": st.day,
                    "reason": "settlement_day_out_of_range",
                    "settlement_id": st.settlement_id,
                    "source": st.loc.to_dict(),
                })

        money_owners: set[str] = set()
        for (_d, owner, akind, _aid) in bal_idx:
            if akind in ("cash", "escrow"):
                money_owners.add(owner)
        for tx in bundle.transactions:
            if tx.event_type == "cash_transfer":
                if tx.from_owner:
                    money_owners.add(tx.from_owner)
                if tx.to_owner:
                    money_owners.add(tx.to_owner)
        for st in bundle.settlements:
            money_owners.add(st.payer)
            money_owners.add(st.payee)

        exp_cash: dict[str, float] = {}
        exp_escrow: dict[str, float] = {}
        for owner in sorted(money_owners):
            bc0 = bal_idx.get((day0, owner, "cash", "G"))
            be0 = bal_idx.get((day0, owner, "escrow", "G"))
            exp_cash[owner] = bc0.opening if bc0 is not None else 0.0
            exp_escrow[owner] = be0.opening if be0 is not None else 0.0

        checked_money_cells = 0
        for d in expected_days:
            for owner in sorted(money_owners):
                for akind, exp_map in (("cash", exp_cash), ("escrow", exp_escrow)):
                    rec = bal_idx.get((d, owner, akind, "G"))
                    if rec is None:
                        ce_issues.append({
                            "day": d,
                            "reason": "missing_balance_row",
                            "owner": owner,
                            "asset_kind": akind,
                            "source": {"file": bundle.balances[0].loc.file, "line": 1},
                        })
                        continue
                    if abs(rec.opening - exp_map[owner]) > CASH_ABS_TOL:
                        ce_issues.append({
                            "day": d,
                            "reason": "opening_carryover_mismatch",
                            "owner": owner,
                            "asset_kind": akind,
                            "expected": exp_map[owner],
                            "actual": rec.opening,
                            "source": rec.loc.to_dict(),
                        })

            for tx in tx_by_day.get(d, []):
                if tx.event_type == "cash_transfer":
                    if not tx.from_owner or not tx.to_owner or tx.cash_amount <= 0:
                        ce_issues.append({
                            "day": d,
                            "reason": "invalid_cash_transfer",
                            "tx_id": tx.tx_id,
                            "source": tx.loc.to_dict(),
                        })
                        continue
                    exp_cash[tx.from_owner] -= tx.cash_amount
                    exp_cash[tx.to_owner] += tx.cash_amount

            for st in stl_by_day.get(d, []):
                if st.amount <= 0:
                    ce_issues.append({
                        "day": d,
                        "reason": "nonpositive_settlement_amount",
                        "settlement_id": st.settlement_id,
                        "source": st.loc.to_dict(),
                    })
                    continue
                if st.action == "deposit":
                    exp_cash[st.payer] -= st.amount
                    exp_escrow[st.payer] += st.amount
                elif st.action == "settle":
                    exp_escrow[st.payer] -= st.amount
                    exp_cash[st.payee] += st.amount
                elif st.action == "refund":
                    exp_escrow[st.payer] -= st.amount
                    exp_cash[st.payer] += st.amount

            for owner in sorted(money_owners):
                for akind, exp_val in (("cash", exp_cash[owner]), ("escrow", exp_escrow[owner])):
                    checked_money_cells += 1
                    rec = bal_idx.get((d, owner, akind, "G"))
                    if exp_val < -CASH_ABS_TOL:
                        ce_issues.append({
                            "day": d,
                            "reason": f"negative_expected_{akind}",
                            "owner": owner,
                            "asset_kind": akind,
                            "expected": exp_val,
                            "source": rec.loc.to_dict() if rec else {"file": bundle.balances[0].loc.file, "line": 1},
                        })
                    if rec is not None and abs(rec.closing - exp_val) > CASH_ABS_TOL:
                        ce_issues.append({
                            "day": d,
                            "reason": f"closing_{akind}_mismatch",
                            "owner": owner,
                            "asset_kind": akind,
                            "expected": exp_val,
                            "actual": rec.closing,
                            "diff": rec.closing - exp_val,
                            "source": rec.loc.to_dict(),
                        })

        ce_issues.sort(key=lambda x: (int(x.get("day", 0)), str(x.get("owner", "")), str(x.get("asset_kind", ""))))
        checks_cash_escrow = make_check(
            f"c02_cash_escrow:{role}",
            scope,
            "NG" if ce_issues else "OK",
            expected=f"per-owner daily cash & escrow match opening+legs (unit=G, tol={CASH_ABS_TOL})",
            actual=f"{len(ce_issues)} discrepancy/discrepancies" if ce_issues else f"{checked_money_cells} owner-day money cells reconciled",
            count=checked_money_cells,
            ng_count=len(ce_issues),
            first_diff=ce_issues[0] if ce_issues else None,
            examples=ce_issues[:10],
            notes="所有者別・日別突合（総額一致のみで合格としない）",
        )

    # ------------------------------------------------------------------
    # Check 3: Reservation lock & release reconciliation (separate from stock!)
    # ------------------------------------------------------------------
    miss_rv = _missing_slots("balances", "transactions", "reservations")
    if miss_rv:
        checks_reservations = make_check(
            f"c02_reservations:{role}",
            scope,
            "未実施",
            expected="balances, transactions, and reservations datasets present",
            actual=f"missing_required_dataset:{','.join(miss_rv)}",
            count=0,
            ng_count=0,
            notes="必須資料一式欠落のため予約拘束・解除検算は未実施",
        )
    else:
        rv_issues: list[dict[str, Any]] = list(bal_anomalies["reservations"])
        seen_ev_ids: set[str] = set()
        for rv in bundle.reservations:
            if rv.event_id in seen_ev_ids:
                rv_issues.append({
                    "day": rv.day,
                    "reason": "duplicate_reservation_event_id",
                    "event_id": rv.event_id,
                    "source": rv.loc.to_dict(),
                })
            seen_ev_ids.add(rv.event_id)
            if rv.day not in expected_day_set:
                rv_issues.append({
                    "day": rv.day,
                    "reason": "reservation_day_out_of_range",
                    "event_id": rv.event_id,
                    "source": rv.loc.to_dict(),
                })

        res_pairs: set[tuple[str, str]] = set()
        for (_d, owner, akind, aid) in bal_idx:
            if akind == "reserved":
                res_pairs.add((owner, aid))
        for rv in bundle.reservations:
            res_pairs.add((rv.owner, rv.product))

        exp_reserved: dict[tuple[str, str], float] = {}
        for pair in sorted(res_pairs):
            owner, prod = pair
            br0 = bal_idx.get((day0, owner, "reserved", prod))
            exp_reserved[pair] = br0.opening if br0 is not None else 0.0

        open_res: dict[str, dict[str, Any]] = {}
        checked_res_cells = 0

        for d in expected_days:
            for owner, prod in sorted(res_pairs):
                rec = bal_idx.get((d, owner, "reserved", prod))
                if rec is None:
                    rv_issues.append({
                        "day": d,
                        "reason": "missing_reserved_balance_row",
                        "owner": owner,
                        "product": prod,
                        "source": {"file": bundle.balances[0].loc.file, "line": 1},
                    })
                    continue
                if abs(rec.opening - exp_reserved[(owner, prod)]) > QTY_ABS_TOL:
                    rv_issues.append({
                        "day": d,
                        "reason": "opening_reserved_carryover_mismatch",
                        "owner": owner,
                        "product": prod,
                        "expected": exp_reserved[(owner, prod)],
                        "actual": rec.opening,
                        "source": rec.loc.to_dict(),
                    })

            for rv in res_by_day.get(d, []):
                if rv.qty <= 0:
                    rv_issues.append({
                        "day": d,
                        "reason": "nonpositive_reservation_qty",
                        "reservation_id": rv.reservation_id,
                        "source": rv.loc.to_dict(),
                    })
                    continue
                if rv.action == "reserve":
                    if rv.reservation_id in open_res or rv.delivery_id != "":
                        rv_issues.append({
                            "day": d,
                            "reason": "duplicate_or_invalid_reserve",
                            "reservation_id": rv.reservation_id,
                            "source": rv.loc.to_dict(),
                        })
                        continue
                    if rv.shipment_id:
                        sh = shipments.get(rv.shipment_id)
                        if sh is None or sh["ship_day"] > d or sh["product"] != rv.product:
                            rv_issues.append({
                                "day": d,
                                "reason": "reserve_unknown_or_mismatched_shipment",
                                "reservation_id": rv.reservation_id,
                                "shipment_id": rv.shipment_id,
                                "owner": rv.owner,
                                "source": rv.loc.to_dict(),
                            })
                            continue
                        expected_owner = sh["buyer"] if rv.kind == "buyer_order" else sh["seller"]
                        if rv.owner != expected_owner:
                            rv_issues.append({
                                "day": d,
                                "reason": "reserve_shipment_owner_mismatch",
                                "reservation_id": rv.reservation_id,
                                "shipment_id": rv.shipment_id,
                                "kind": rv.kind,
                                "owner": rv.owner,
                                "expected_owner": expected_owner,
                                "source": rv.loc.to_dict(),
                            })
                            continue
                    exp_reserved[(rv.owner, rv.product)] += rv.qty
                    open_res[rv.reservation_id] = {
                        "reservation_id": rv.reservation_id,
                        "kind": rv.kind,
                        "owner": rv.owner,
                        "product": rv.product,
                        "initial_qty": rv.qty,
                        "remaining_qty": rv.qty,
                        "shipment_id": rv.shipment_id,
                        "loc": rv.loc,
                    }
                else:  # release
                    rs = open_res.get(rv.reservation_id)
                    if (
                        rs is None
                        or rs["kind"] != rv.kind
                        or rs["owner"] != rv.owner
                        or rs["product"] != rv.product
                        or rv.qty > rs["remaining_qty"] + QTY_ABS_TOL
                    ):
                        rv_issues.append({
                            "day": d,
                            "reason": "invalid_or_over_release",
                            "reservation_id": rv.reservation_id,
                            "owner": rv.owner,
                            "product": rv.product,
                            "source": rv.loc.to_dict(),
                        })
                        continue
                    if rv.shipment_id:
                        sh = shipments.get(rv.shipment_id)
                        if sh is None or sh["ship_day"] > d or sh["product"] != rv.product:
                            rv_issues.append({
                                "day": d,
                                "reason": "release_unknown_or_mismatched_shipment",
                                "reservation_id": rv.reservation_id,
                                "shipment_id": rv.shipment_id,
                                "expected_shipment_id": rs["shipment_id"] or None,
                                "owner": rv.owner,
                                "source": rv.loc.to_dict(),
                            })
                            continue
                        expected_owner = sh["buyer"] if rv.kind == "buyer_order" else sh["seller"]
                        if rv.owner != expected_owner:
                            rv_issues.append({
                                "day": d,
                                "reason": "release_shipment_owner_mismatch",
                                "reservation_id": rv.reservation_id,
                                "shipment_id": rv.shipment_id,
                                "kind": rv.kind,
                                "owner": rv.owner,
                                "expected_owner": expected_owner,
                                "source": rv.loc.to_dict(),
                            })
                            continue
                        if rs["shipment_id"] and rv.shipment_id != rs["shipment_id"]:
                            rv_issues.append({
                                "day": d,
                                "reason": "release_shipment_mismatch",
                                "reservation_id": rv.reservation_id,
                                "shipment_id": rv.shipment_id,
                                "expected_shipment_id": rs["shipment_id"],
                                "owner": rv.owner,
                                "source": rv.loc.to_dict(),
                            })
                            continue
                    if rv.delivery_id:
                        dl = deliveries.get(rv.delivery_id)
                        expected_dl_owner = (
                            (dl["buyer"] if rv.kind == "buyer_order" else dl["seller"])
                            if dl is not None
                            else None
                        )
                        if (
                            dl is None
                            or dl["day"] != d
                            or dl["product"] != rv.product
                            or rv.owner != expected_dl_owner
                            or (rs["shipment_id"] and dl["shipment_id"] != rs["shipment_id"])
                            or (rv.shipment_id and dl["shipment_id"] != rv.shipment_id)
                        ):
                            rv_issues.append({
                                "day": d,
                                "reason": "release_delivery_mismatch",
                                "reservation_id": rv.reservation_id,
                                "delivery_id": rv.delivery_id,
                                "shipment_id": rv.shipment_id or rs["shipment_id"] or None,
                                "owner": rv.owner,
                                "source": rv.loc.to_dict(),
                            })
                            continue
                    exp_reserved[(rv.owner, rv.product)] -= rv.qty
                    rs["remaining_qty"] = max(0.0, rs["remaining_qty"] - rv.qty)

            # End-of-day checks: closing balance, seller_stock coverage, and no lingering reservation on delivered shipments
            seller_hold_by_pair: dict[tuple[str, str], float] = defaultdict(float)
            for rs in open_res.values():
                if rs["kind"] == "seller_stock" and rs["remaining_qty"] > QTY_ABS_TOL:
                    seller_hold_by_pair[(rs["owner"], rs["product"])] += rs["remaining_qty"]
                if rs["shipment_id"]:
                    sh_rem = shipment_remaining_eod.get((d, rs["shipment_id"]), 0.0)
                    if rs["remaining_qty"] > sh_rem + QTY_ABS_TOL:
                        rv_issues.append({
                            "day": d,
                            "reason": "lingering_reservation_exceeds_in_transit",
                            "reservation_id": rs["reservation_id"],
                            "shipment_id": rs["shipment_id"],
                            "owner": rs["owner"],
                            "product": rs["product"],
                            "expected_max_remaining": sh_rem,
                            "actual_remaining": rs["remaining_qty"],
                            "source": rs["loc"].to_dict(),
                        })

            for (owner, prod), held_qty in sorted(seller_hold_by_pair.items()):
                avail_stock = stock_eod.get((d, owner, prod), 0.0)
                if held_qty > avail_stock + QTY_ABS_TOL:
                    rv_issues.append({
                        "day": d,
                        "reason": "seller_stock_reservation_exceeds_physical_stock",
                        "owner": owner,
                        "product": prod,
                        "held_qty": held_qty,
                        "physical_stock": avail_stock,
                        "source": {"file": bundle.balances[0].loc.file, "line": 1},
                    })

            for owner, prod in sorted(res_pairs):
                checked_res_cells += 1
                rec = bal_idx.get((d, owner, "reserved", prod))
                exp_val = exp_reserved[(owner, prod)]
                if exp_val < -QTY_ABS_TOL:
                    rv_issues.append({
                        "day": d,
                        "reason": "negative_expected_reserved",
                        "owner": owner,
                        "product": prod,
                        "expected": exp_val,
                        "source": rec.loc.to_dict() if rec else {"file": bundle.balances[0].loc.file, "line": 1},
                    })
                if rec is not None and abs(rec.closing - exp_val) > QTY_ABS_TOL:
                    rv_issues.append({
                        "day": d,
                        "reason": "closing_reserved_mismatch",
                        "owner": owner,
                        "product": prod,
                        "expected": exp_val,
                        "actual": rec.closing,
                        "diff": rec.closing - exp_val,
                        "source": rec.loc.to_dict(),
                    })

        rv_issues.sort(
            key=lambda x: (
                int(x.get("day", 0)),
                0 if x.get("reservation_id") else 1,
                str(x.get("owner", "")),
                str(x.get("reservation_id", "")),
            )
        )
        checks_reservations = make_check(
            f"c02_reservations:{role}",
            scope,
            "NG" if rv_issues else "OK",
            expected="reservations locked/released cleanly without lingering after delivery or exceeding seller stock",
            actual=f"{len(rv_issues)} reservation issue(s)" if rv_issues else f"{checked_res_cells} reservation cells reconciled",
            count=checked_res_cells,
            ng_count=len(rv_issues),
            first_diff=rv_issues[0] if rv_issues else None,
            examples=rv_issues[:10],
        )

    # ------------------------------------------------------------------
    # Check 4: Settlement uniqueness & escrow-delivery linkage
    # ------------------------------------------------------------------
    miss_su = _missing_slots("transactions", "settlements")
    if miss_su:
        checks_settlements = make_check(
            f"c02_settlement_uniqueness:{role}",
            scope,
            "未実施",
            expected="transactions and settlements datasets present",
            actual=f"missing_required_dataset:{','.join(miss_su)}",
            count=0,
            ng_count=0,
            notes="必須資料一式欠落のため決済一意性検算は未実施",
        )
    else:
        su_issues: list[dict[str, Any]] = []
        seen_settlement_ids: dict[str, SettlementRecord] = {}
        settled_delivery_ids: dict[str, SettlementRecord] = {}
        escrows: dict[str, dict[str, Any]] = {}
        escrow_by_shipment: dict[str, str] = {}

        for d in expected_days:
            for st in stl_by_day.get(d, []):
                if st.settlement_id in seen_settlement_ids:
                    su_issues.append({
                        "day": d,
                        "reason": "duplicate_settlement_id",
                        "settlement_id": st.settlement_id,
                        "escrow_id": st.escrow_id,
                        "first_line": seen_settlement_ids[st.settlement_id].loc.line,
                        "source": st.loc.to_dict(),
                    })
                    continue
                seen_settlement_ids[st.settlement_id] = st

                if st.action == "deposit":
                    if st.escrow_id in escrows or st.delivery_id != "" or st.amount <= 0:
                        su_issues.append({
                            "day": d,
                            "reason": "duplicate_or_invalid_escrow_deposit",
                            "settlement_id": st.settlement_id,
                            "escrow_id": st.escrow_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    if st.shipment_id:
                        sh = shipments.get(st.shipment_id)
                        if sh is None or sh["buyer"] != st.payer or sh["seller"] != st.payee:
                            su_issues.append({
                                "day": d,
                                "reason": "deposit_shipment_party_mismatch",
                                "settlement_id": st.settlement_id,
                                "shipment_id": st.shipment_id,
                                "source": st.loc.to_dict(),
                            })
                            continue
                        escrow_by_shipment[st.shipment_id] = st.escrow_id
                    escrows[st.escrow_id] = {
                        "escrow_id": st.escrow_id,
                        "shipment_id": st.shipment_id,
                        "payer": st.payer,
                        "payee": st.payee,
                        "deposited": st.amount,
                        "settled": 0.0,
                        "refunded": 0.0,
                        "remaining": st.amount,
                        "loc": st.loc,
                    }

                elif st.action == "settle":
                    esc = escrows.get(st.escrow_id)
                    if esc is None:
                        su_issues.append({
                            "day": d,
                            "reason": "settle_unknown_escrow_id",
                            "settlement_id": st.settlement_id,
                            "escrow_id": st.escrow_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    if st.payer != esc["payer"] or st.payee != esc["payee"]:
                        su_issues.append({
                            "day": d,
                            "reason": "settle_party_mismatch",
                            "settlement_id": st.settlement_id,
                            "escrow_id": st.escrow_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    if not st.delivery_id:
                        su_issues.append({
                            "day": d,
                            "reason": "settle_missing_delivery_id",
                            "settlement_id": st.settlement_id,
                            "escrow_id": st.escrow_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    if st.delivery_id in settled_delivery_ids:
                        su_issues.append({
                            "day": d,
                            "reason": "duplicate_delivery_settlement",
                            "settlement_id": st.settlement_id,
                            "delivery_id": st.delivery_id,
                            "shipment_id": st.shipment_id or esc["shipment_id"],
                            "prior_settlement_id": settled_delivery_ids[st.delivery_id].settlement_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    dl = deliveries.get(st.delivery_id)
                    if (
                        dl is None
                        or dl["day"] > d
                        or dl["buyer"] != st.payer
                        or dl["seller"] != st.payee
                        or (esc["shipment_id"] and dl["shipment_id"] != esc["shipment_id"])
                        or (st.shipment_id and dl["shipment_id"] != st.shipment_id)
                    ):
                        su_issues.append({
                            "day": d,
                            "reason": "settle_unknown_or_mismatched_delivery",
                            "settlement_id": st.settlement_id,
                            "delivery_id": st.delivery_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    if st.amount > esc["remaining"] + CASH_ABS_TOL:
                        su_issues.append({
                            "day": d,
                            "reason": "settlement_exceeds_escrow_remaining",
                            "settlement_id": st.settlement_id,
                            "escrow_id": st.escrow_id,
                            "delivery_id": st.delivery_id,
                            "expected_max": esc["remaining"],
                            "actual": st.amount,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    settled_delivery_ids[st.delivery_id] = st
                    esc["settled"] += st.amount
                    esc["remaining"] = max(0.0, esc["remaining"] - st.amount)

                elif st.action == "refund":
                    esc = escrows.get(st.escrow_id)
                    if (
                        esc is None
                        or st.delivery_id != ""
                        or st.payer != esc["payer"]
                        or st.payee != esc["payee"]
                        or st.amount > esc["remaining"] + CASH_ABS_TOL
                    ):
                        su_issues.append({
                            "day": d,
                            "reason": "invalid_or_excess_escrow_refund",
                            "settlement_id": st.settlement_id,
                            "escrow_id": st.escrow_id,
                            "source": st.loc.to_dict(),
                        })
                        continue
                    esc["refunded"] += st.amount
                    esc["remaining"] = max(0.0, esc["remaining"] - st.amount)

            # Check deliveries of escrow-backed shipments on day d were settled & fully delivered shipments leave 0 escrow
            for dl in deliveries.values():
                if dl["day"] == d and dl["shipment_id"] in escrow_by_shipment:
                    if dl["delivery_id"] not in settled_delivery_ids:
                        su_issues.append({
                            "day": d,
                            "reason": "unsettled_delivery_for_escrowed_shipment",
                            "delivery_id": dl["delivery_id"],
                            "shipment_id": dl["shipment_id"],
                            "source": dl["loc"].to_dict(),
                        })
            for sh_id, esc_id in sorted(escrow_by_shipment.items()):
                sh_rem = shipment_remaining_eod.get((d, sh_id), 0.0)
                esc = escrows[esc_id]
                if sh_rem <= QTY_ABS_TOL and esc["remaining"] > CASH_ABS_TOL:
                    su_issues.append({
                        "day": d,
                        "reason": "unsettled_escrow_remaining_after_full_delivery",
                        "escrow_id": esc_id,
                        "shipment_id": sh_id,
                        "remaining_escrow": esc["remaining"],
                        "source": esc["loc"].to_dict(),
                    })

        for st in bundle.settlements:
            if st.day not in expected_day_set:
                su_issues.append({
                    "day": st.day,
                    "reason": "settlement_day_out_of_range",
                    "settlement_id": st.settlement_id,
                    "source": st.loc.to_dict(),
                })

        su_issues.sort(key=lambda x: (int(x.get("day", 0)), str(x.get("settlement_id", "")), str(x.get("reason", ""))))
        checks_settlements = make_check(
            f"c02_settlement_uniqueness:{role}",
            scope,
            "NG" if su_issues else "OK",
            expected="unique settlement_id & delivery_id payouts matching open escrow deposits",
            actual=f"{len(su_issues)} settlement issue(s)" if su_issues else f"{len(bundle.settlements)} settlement record(s) verified",
            count=max(len(bundle.settlements), len(deliveries)),
            ng_count=len(su_issues),
            first_diff=su_issues[0] if su_issues else None,
            examples=su_issues[:10],
        )

    checks.extend([
        checks_cash_escrow,
        checks_stock_transit,
        checks_reservations,
        checks_settlements,
    ])
    return checks
