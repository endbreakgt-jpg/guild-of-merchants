"""Independently verify compact D-3b-1 ownership, money and contract receipts."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
import math
from pathlib import Path

from gom_c02c_d3a_game_check import NEGATIVE, POSITIVE, near, read


def settle(accounts, legs):
    for source, destination, value, reason in legs:
        assert value >= 0 and math.isfinite(value) and reason
        debit, credit = "/".join(source), "/".join(destination)
        accounts[debit] = accounts.get(debit, 0.0) - value
        accounts[credit] = accounts.get(credit, 0.0) + value
        assert accounts[debit] >= -1e-6


def compare_accounts(expected, actual, context):
    for key in expected.keys() | actual.keys():
        near(expected.get(key, 0.0), actual.get(key, 0.0), (context, key))


def verify(header, days, footer):
    assert header["schema"] == 1 and header["scope"] == "d3b1" and header["seed"] == 40401
    assert len(days) == header["days"] and header["position"] == "RE0001" and header["cap"] == 40
    funds = header["funds"]
    credit = {}
    cargo = Counter()
    origins = defaultdict(Counter)
    active = {}
    posted = set()
    money = Counter()
    counts = Counter()
    geography = Counter()
    pending = None
    position = header["position"]
    previous_mass = header["mass"]
    biggest = 0.0
    lowest = 500.0
    near(math.fsum(funds.values()), 94700, "initial funds")
    for date, row in enumerate(days, 120):
        assert row["day"] == date
        assert all(math.isfinite(v) and v >= 0 for v in row["funds"].values())
        near(math.fsum(row["funds"].values()), 94700, date)
        action_funds = funds.copy()
        plans = {}
        if row["board_visible"] and header["contract_mode"] != "off":
            counts["board_days"] += 1
            counts["empty_board_days"] += row["board_count"] == 0
            counts["offers_visible_sum"] += row["board_count"]
        for action in row["actions"]:
            kind = action["kind"]
            counts[kind] += 1
            assert action["day"] == date - 1 and action["city"] == position and pending is None
            if kind == "contract_plan":
                plans[action["id"]] = action
                continue
            if kind not in {"buy", "sell", "move"}:
                continue
            receipt = action["receipt"]
            assert receipt["ok"]
            settle(action_funds, receipt["legs"])
            if kind == "move":
                pending = action
                assert dict(+cargo) == action["cargo"]
                money["travel"] += action["fare"]
                continue
            pid, qty = action["pid"], action["qty"]
            assert qty == int(qty) and 0 < qty <= action["limit"]
            near(receipt["gross"], qty * action["unit_price"], "price")
            near(receipt["tax"], receipt["gross"] * action["tax_rate"], "tax")
            delta = qty if kind == "buy" else -qty
            assert action["cargo_before"] == cargo[pid]
            cargo[pid] += delta
            assert cargo[pid] >= 0 and action["cargo_after"] == cargo[pid]
            near(action["market_after"], action["market_before"] - delta, "market")
            if kind == "buy":
                money["purchases"] += receipt["gross"]
                origins[pid][position] += qty
            else:
                money["ordinary_gross"] += receipt["gross"]
                money["ordinary_basis"] += action["basis_sold"]
                money["tax"] += receipt["tax"]
                left = qty
                for city in sorted(origins[pid]):
                    taken = min(left, origins[pid][city])
                    origins[pid][city] -= taken
                    left -= taken
                assert left == 0
        pre_auto = row["pre_auto_funds"].copy()
        for event in row["contracts"]:
            kind, contract_id, entry = event["event"], event["id"], event["contract"]
            counts[kind] += 1
            if kind == "post":
                assert contract_id not in posted and entry["posted_day"] == date
                posted.add(contract_id)
            if kind not in {"accept", "cancel", "expire", "deliver"}:
                continue
            escrow = ["escrow", f"player_contract:{contract_id}", "reward"]
            reward = entry["reward"]
            assert len(event["legs"]) == 1
            src, dst, amount, _ = event["legs"][0]
            near(amount, reward["gross"], (date, contract_id))
            if kind == "accept":
                assert contract_id in posted and contract_id not in active
                assert event["day"] == date - 1 and src == entry["payer_account"] and dst == escrow
                active[contract_id] = entry["reservation"]
                assert len(active) <= 3
                plan = plans[contract_id]
                projected = plan["funds_before"].copy()
                settle(projected, event["legs"])
                compare_accounts(projected, plan["funds_after"], "accept receipt")
                settle(action_funds, event["legs"])
                money["escrow_peak"] = max(money["escrow_peak"], sum(v for k,v in action_funds.items()
                    if k.startswith("escrow/player_contract:")))
                continue
            assert event["day"] == date - (kind == "cancel")
            assert active.pop(contract_id) == event["released"] and src == escrow
            province = event["province"]
            old_credit = credit.get(province, 0.0)
            near(event["old_credit"], old_credit, "opening credit")
            credit[province] = max(0, min(100, old_credit + (1 if kind == "deliver" else -1)))
            near(event["credit_delta"], credit[province] - old_credit, "credit delta")
            near(event["credit"], credit[province], "closing credit")
            if kind != "deliver":
                assert dst == entry["payer_account"]
                assert kind != "expire" or date == entry["deadline"] + 1
                if kind == "cancel":
                    settle(action_funds, event["legs"])
                money["refunds"] += amount
                continue
            assert row["arrived"] and date <= entry["deadline"] and dst[0] == "player"
            item = event["transfer"]
            pid, qty, city = item["pid"], item["qty"], item["city"]
            assert city == row["position"] and qty == entry["payload"]["qty"]
            consumed = item["origins"]["consumed"]
            assert city not in consumed and sum(consumed.values()) == qty
            for source, units in consumed.items():
                origins[pid][source] -= units
                assert origins[pid][source] >= 0
            assert dict(+origins[pid]) == item["origins"]["row"]
            cargo[pid] -= qty
            assert cargo[pid] >= 0
            money["procurement_goods"] += reward["goods"]
            money["procurement_fee"] += reward["fee"]
            money["procurement_basis"] += event["basis_delivered"]
            geography[(city, pid)] += 1
            settle(pre_auto, event["legs"])
        compare_accounts(action_funds, row["after_actions_funds"], (date, "actions"))
        compare_accounts(pre_auto, row["funds"], (date, "after AUTO"))
        contract_funds = {k for k,v in row["funds"].items() if k.startswith("escrow/player_contract:") and v > 0}
        assert contract_funds == {f"escrow/player_contract:{contract_id}/reward" for contract_id in active}
        for province in set(credit) | set(row["credit"]):
            near(row["credit"].get(province, 0.0), credit.get(province, 0.0), "daily credit")
        assert dict(+cargo) == row["cargo"] and sum(header["sizes"][k] * v for k,v in cargo.items()) <= header["cap"]
        if header["contract_mode"] != "off":
            assert {k: dict(+v) for k,v in origins.items() if +v} == row["origins"]
        if row["arrived"]:
            assert pending and pending["arrives"] == date and row["position"] == pending["dest"]
            assert not row["destination"]
            position = row["position"]
            pending = None
        else:
            assert row["position"] == position
        near(row["cash"], row["funds"]["player/YOU/"], "cash")
        lowest = min(lowest, row["cash"])
        if header["level"] == "core":
            for pid in previous_mass.keys() | row["mass"].keys() | row["flows"].keys():
                fields = row["flows"].get(pid, {})
                expected = math.fsum([previous_mass.get(pid, 0)]
                    + [fields.get(key, 0) for key in POSITIVE] + [-fields.get(key, 0) for key in NEGATIVE])
                value = row["mass"].get(pid, 0)
                near(expected, value, (date, pid, "product mass"))
                assert value >= 0
                biggest = max(biggest, abs(expected - value))
        funds = row["funds"]
        previous_mass = row["mass"]
    assert pending is None
    unsold = math.fsum(footer["cost_basis"].values())
    near(money["purchases"], money["ordinary_basis"] + money["procurement_basis"] + unsold, "cost basis")
    income = money["ordinary_gross"] + money["procurement_goods"] + money["procurement_fee"] - money["tax"]
    near(days[-1]["cash"], 500 + income - money["purchases"] - money["travel"], "cash identity")
    result = {"scenario": header["run"], "contract_mode": header["contract_mode"], "policy": header["settings"]["order_quantity_policy"],
        "days": len(days), "source_sha": header["source_sha"], "geography_sha256": header["geography_sha256"],
        "master_sha256": header["master_sha256"], "elapsed_seconds": footer["elapsed_usec"] / 1e6,
        "cash": days[-1]["cash"], "min_cash": lowest, "unsold": days[-1]["cargo"], "unsold_cost": unsold,
        "realized_net": income - money["ordinary_basis"] - money["procurement_basis"] - money["travel"],
        "end_digest": days[-1]["digest"], "contract_digest": footer["contract_final_digest"], "rng": footer["rng"],
        "max_product_residual": biggest if header["level"] == "core" else None, "counts": counts,
        "money": money, "open_contracts": sorted(active), "credit": credit, "dest_product_pairs": len(geography)}
    return result


def compare_replay(left, right):
    start, rows, end = left
    other_start, other_rows, other_end = right
    for field in ("initial", "settings", "geography_sha256", "master_sha256", "run", "contract_mode"):
        assert start[field] == other_start[field], field
    for a, b in zip(rows, other_rows, strict=True):
        for field in ("day", "digest", "core_digest", "contract_digest", "actions", "contracts", "funds", "cargo", "origins", "credit"):
            assert a[field] == b[field], (a["day"], field)
    for field in ("final", "rng", "contract_final_digest", "cost_basis"):
        assert end[field] == other_end[field], field


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("--compare", type=Path, metavar="REPLAY")
    args = parser.parse_args()
    original = read(args.original)
    result = verify(*original)
    if args.compare:
        replay = read(args.compare)
        verify(*replay)
        compare_replay(original, replay)
        result["replay_equivalent"] = True
    with args.original.open("rb") as original:
        result["sha256"] = hashlib.file_digest(original, "sha256").hexdigest()
    result["bytes"] = args.original.stat().st_size
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))


if __name__ == "__main__":
    main()
