"""Offline external-trade and all-product analysis from schema 9 or 10 EXP traces."""

import argparse
import csv
import json
from collections import Counter, defaultdict
from decimal import Decimal
from pathlib import Path
from time import perf_counter

from gom_c01be52b_finance_check import read
from gom_c01be52c1_private_check import equal, num, reconcile
from gom_c01be52c2b_public_check import verify_spending

PRODUCT_FLOWS = (
    "base_capacity", "base_produced", "industry_output", "household_demand", "household_consumed",
    "unmet", "industry_input", "industry_required_full", "external_import", "external_export",
)
REGION_FLOWS = (*PRODUCT_FLOWS, "npc_in", "water_in", "unregistered_demand")


def file_rows(path):
    with path.open(encoding="utf-8-sig", newline="") as source:
        yield from csv.DictReader(source)


def ratio(a, b):
    return a / b if b else ""


def accrue(buckets, key, row, fields):
    target = buckets[key]
    for field in fields:
        if row[field] != "":
            target[field] += float(row[field])
    return target


def route_checks(folder, world, items, routes, schema):
    # Cash comes from World, values come from external physical dispatch.
    for direction, column in (("import", "external_out"), ("export", "external_in")):
        values = Counter()
        for row in items:
            if row["direction"] == direction:
                values[int(row["day"])] += num(row, "value_ref")
                equal(num(row, "executed") * num(row, "unit_price_ref"), num(row, "value_ref"))
        for day, account in world.items():
            equal(values[day], num(account, column))
    if schema < 10:
        return
    totals = Counter()
    for row in items:
        q = num(row,"executed")
        used = num(row,"capacity_used")
        equal(used, q * num(row,"unit_size"))
        equal(num(row,"capacity_before") - used, num(row,"capacity_left"))
        equal(num(row,"market_before") - q, num(row,"shared_limit_left"))
        assert q <= min(num(row,"requested"), num(row,"market_before"))
        if q and row["exportable_before"] != "":
            assert q <= num(row,"exportable_before") + Decimal("1e-9")
        totals[int(row["day"]),row["route_id"],row["direction"]] += used
    for row in routes:
        day, rid = int(row["day"]), row["route_id"]
        equal(sum(totals[day,rid,d] for d in ("import","export")),num(row,"capacity_used"))
        if row["import_effective_capacity"] == "":
            continue
        for direction in ("import","export"):
            cap = num(row,direction+"_effective_capacity")
            equal(totals[day,rid,direction],num(row,direction+"_used"))
            equal(cap-totals[day,rid,direction],num(row,direction+"_left"))
        assert num(row,"import_effective_capacity")+num(row,"export_effective_capacity") <= num(row,"effective_capacity")


def diagnose(folder, master, market_pair=None):
    t0 = perf_counter()
    meta = json.loads((folder/"session.txt").read_text())
    assert meta["end_reason"] == "stopped"
    world, private, _, _, _, *errors = reconcile(folder)
    public = verify_spending(folder, {**meta["public_spending"],"mode":meta["effective_public_spending"]}) if "public_spending" in meta else {}
    dates = sorted(world)
    products = {r["product_id"]:r for r in file_rows(master/"products.csv")}
    provinces = {r["city_id"]:r["province"] for r in file_rows(master/"cities.csv")}
    items = list(read(folder,"external_trade_daily"))
    routes = list(read(folder,"external_route_daily"))
    route_checks(folder,world,items,routes,meta["schema_version"])
    gateways = {r["city_id"] for r in routes}
    daily_economy = list(read(folder,"city_daily"))
    industry = list(read(folder,"industry_daily"))
    jobs = list(read(folder,"finance_npc_recirculation_daily"))
    recirc = list(read(folder,"npc_daily"))
    fiscal = {(int(r["day"]),r["city_id"]):r for r in read(folder,"city_accounts_daily")}
    detailed = (folder/"product_daily.csv").is_file()
    result = {key:[] for key in ("comparison","product","region_product","gateway_product","city","route","trade_item")}
    for days in sorted({120,360,720,len(dates)}):
        if days > len(dates):
            continue
        end = dates[days-1]
        attrs = {"profile":meta.get("external_trade_profile","test_v1"),"mode":meta["external_trade_mode"],"days":days}
        output = {k:Counter() for k in products}
        for r in read(folder,"product_balance_daily"):
            if int(r["day"]) <= end:
                row = output[r["pid"]]
                row.update({f:float(r[f]) for f in PRODUCT_FLOWS})
                row["observations"] += 1
                row["market_qty_day_sum"] += float(r["closing_market"])
                if int(r["day"]) == end:
                    row["ending_market_qty"] = float(r["closing_market"])
        regions = defaultdict(Counter)
        gateway_stock = defaultdict(Counter)
        for r in read(folder,"city_product_flows_daily"):
            if int(r["day"]) > end:
                break
            row = accrue(regions,(r["province"],r["pid"]),r,REGION_FLOWS)
            if r["registered"] == "true":
                row["registered_market_days"] += 1
                row["stockout_market_days"] += float(r["closing_market"]) < 1
            else:
                row["unregistered_observations"] += 1
            if r["city_id"] in gateways:
                gateway = accrue(gateway_stock,(r["city_id"],r["pid"]),r,REGION_FLOWS)
                gateway["registered_market_days"] += r["registered"] == "true"
                gateway["stockout_market_days"] += r["registered"] == "true" and float(r["closing_market"]) < 1
        if detailed:
            for r in read(folder,"product_daily"):
                if int(r["day"]) > end:
                    break
                row = regions[provinces[r["city_id"]],r["pid"]]
                row["target_samples"] += 1
                row["above_target_qty_days"] += max(0.0,float(r["qty"])-float(r["target"]))
                if r["city_id"] in gateways:
                    gateway = gateway_stock[r["city_id"],r["pid"]]
                    gateway["target_samples"] += 1
                    gateway["above_2x_target_qty_days"] += max(0.0,float(r["qty"])-2*float(r["target"]))
        values = defaultdict(Counter)
        trade_groups = defaultdict(Counter)
        ship = defaultdict(Counter)
        by_city = defaultdict(Counter)
        for r in items:
            if int(r["day"]) > end or r["scheduled"] != "true":
                continue
            direction = r["direction"]
            qty,value,used = (float(r[k]) for k in ("executed","value_ref","capacity_used"))
            row = trade_groups[r["route_id"],r["market_id"],r["city_id"],direction,r["pid"]]
            row.update({"quantity":qty,"value":value,"used_capacity":used, "observed_cycles":1})
            row["requested"] += float(r["requested"])
            if r.get("market_limit"):
                row["market_limit"] = float(r["market_limit"])
            if r.get("exportable_before"):
                row["protected_surplus_days"] += 1
                row["protected_surplus_qty"] += float(r["exportable_before"])
            for reason in (r.get("limit_reasons") or r["status"]).split("|"):
                if reason not in ("executed", "disabled"):
                    row["limited_"+reason] += 1
            values[r["pid"]][direction+"_value"] += value
            by_city[r["city_id"]][direction+"_value"] += value
            ship[r["route_id"]][direction+"_qty"] += qty
            ship[r["route_id"]][direction+"_value"] += value
            ship[r["route_id"]][direction+"_used"] += used
        totals = Counter(import_qty=0,import_value=0,export_qty=0,export_value=0)
        for r in routes:
            if int(r["day"]) > end or r["scheduled"] != "true":
                continue
            row = ship[r["route_id"]]
            row.update({"scheduled_cycles":1,"enabled_cycles":int(r["enabled"]=="true"),
                        "stopped_cycles":int(float(r["multiplier"])==0.0),
                        "effective_capacity":float(r["effective_capacity"]),
                        "used_capacity":float(r["capacity_used"])})
            for direction in ("import","export"):
                if r.get(direction+"_effective_capacity"):
                    row[direction+"_capacity"] += float(r[direction+"_effective_capacity"])
        for rid,row in sorted(ship.items()):
            for direction in ("import","export"):
                totals[direction+"_qty"] += row[direction+"_qty"]
                totals[direction+"_value"] += row[direction+"_value"]
            result["route"].append({**attrs,"route_id":rid,**row,"total_utilization":ratio(row["used_capacity"],row["effective_capacity"]),
                **{d+"_utilization":ratio(row[d+"_used"],row[d+"_capacity"]) for d in ("import","export")}})
        for (route,market,city,direction,pid),row in sorted(trade_groups.items()):
            result["trade_item"].append({**attrs,"route_id":route,"market_id":market,"city_id":city,
                "direction":direction,"pid":pid,**row,"unit_value_per_capacity":ratio(row["value"],row["used_capacity"]),
                "avg_protected_surplus":ratio(row["protected_surplus_qty"],row["protected_surplus_days"])})
        for pid,m in products.items():
            row = output[pid]
            used = row["market_qty_day_sum"] != 0 or any(row[field] != 0 for field in PRODUCT_FLOWS)
            result["product"].append({**attrs,"pid":pid,"name":m["name"],"base_price":m["base_price"],"carry_size":m["carry_size"],
                "category":m["category"],"trade_scope":m["trade_scope"],"decay_rate":m["decay_rate"],
                "base_per_capacity":float(m["base_price"])/max(1,int(m["carry_size"])),
                "status":"missing" if not row["observations"] else
                    ("partial" if row["observations"] != days else ("used" if used else "unused")),
                "ending_market_qty":row["ending_market_qty"] if row["observations"] == days else "",
                **{f:row[f] if row["observations"] else "" for f in PRODUCT_FLOWS},"observations":row["observations"],
                "domestic_surplus_per_day":(row["base_produced"]+row["industry_output"]-row["household_demand"]-row["industry_input"])/days if row["observations"] else "",
                **values[pid]})
        for region in sorted(set(provinces.values())):
            for pid in products:
                row = regions[region,pid]
                n = row["registered_market_days"]
                result["region_product"].append({**attrs,"province":region,"pid":pid,**row,
                    "market_status":"registered" if n else ("unregistered" if row["unregistered_observations"] else "missing"),
                    "stockout_fraction":ratio(row["stockout_market_days"],n),
                    "avg_surplus_above_target":ratio(row["above_target_qty_days"],row["target_samples"]) if detailed else ""})
        for (city,pid),row in sorted(gateway_stock.items()):
            result["gateway_product"].append({**attrs,"city_id":city,"pid":pid,**row,
                "stockout_fraction":ratio(row["stockout_market_days"],row["registered_market_days"]),
                "avg_surplus_above_2x_target":ratio(row["above_2x_target_qty_days"],row["target_samples"]) if detailed else ""})
        public_totals = defaultdict(Counter)
        for (day,city),rows in public.items():
            if day <= end:
                for r in rows:
                    if r["status"] == "rejected":
                        continue
                    public_totals[city]["paid"] += float(r["paid"])
                    if r["kind"] != "public_discretionary":
                        public_totals[city]["required"] += float(r["quoted"])
                        public_totals[city]["required_paid"] += float(r["paid"])
        for city,region in provinces.items():
            final = fiscal[end,city]
            stock = next(r for r in daily_economy if int(r["day"]) == end and r["city_id"] == city)
            balance = private.get((end,city),{})
            result["city"].append({**attrs,"city_id":city,"province":region,"funds":final["closing_funds"],
                "treasury":final["closing_treasury"],"position":balance.get("closing_position",""),
                "private_debt":balance.get("diagnostic_debt",""),"public_paid":public_totals[city]["paid"],
                "public_required_fraction":ratio(public_totals[city]["required_paid"],public_totals[city]["required"]),
                "buyable_varieties":stock["buyable_count"],**by_city[city]})
        utilization = [float(r["utilization"]) for r in industry if int(r["day"]) <= end]
        completed = [r for r in jobs if int(r["day"]) <= end and r["kind"] == "commission_arrival"]
        profit_cash = sum(float(r["cash"]) for r in recirc if int(r["day"]) == end and r["role"] == "profit")
        total_demand = sum(v["household_demand"] for v in output.values())
        stats = {**attrs,**totals,"net_outflow":totals["import_value"]-totals["export_value"],
            "export_cover_fraction":ratio(totals["export_value"],totals["import_value"]),
            "private_debt":world[end]["private_debt"],"world_cash_net":world[end]["closing"],
            "public_funds":world[end]["funds"],"public_paid":sum(r["paid"] for r in public_totals.values()),
            "public_required_fraction":ratio(sum(r["required_paid"] for r in public_totals.values()),
                                             sum(r["required"] for r in public_totals.values())),
            "household_fulfillment":ratio(sum(v["household_consumed"] for v in output.values()),total_demand),
            "workshop_utilization":ratio(sum(utilization),len(utilization)),
            "buyable_varieties_sum":sum(int(r["buyable_count"]) for r in daily_economy if int(r["day"]) == end),
            "commission_deliveries":len(completed),"commission_net_paid":sum(float(r["net_paid"] or 0) for r in completed),
            "commission_loss_fraction":ratio(sum(float(r["net_quote"]) < 0 for r in completed),len(completed)),
            "profit_npc_cash_share":ratio(profit_cash,float(world[end]["npc"]))}
        if detailed and market_pair:
            source, destination, pid = market_pair
            gap = {r["city_id"]:r for r in read(folder,"product_daily") if int(r["day"]) == end
                and r["pid"] == pid and r["city_id"] in (source,destination)}
            if source in gap and destination in gap:
                stats.update(reference_from=source, reference_to=destination, reference_pid=pid,
                    reference_source_qty=float(gap[source]["qty"]),
                    reference_gross_price_gap=float(gap[destination]["bid"])-float(gap[source]["ask"]))
        result["comparison"].append(stats)
    metrics = {k:str(v) for k,v in zip(("account_error","world_error","product_error"),errors)}
    metrics.update(seconds=round(perf_counter()-t0,3),
                   trace_bytes=sum(p.stat().st_size for p in folder.iterdir() if p.is_file()))
    return result, metrics


def write_rows(path, rows):
    if not rows:
        return
    cols = list(dict.fromkeys(key for row in rows for key in row))
    with path.open("w",encoding="utf-8",newline="") as f:
        writer = csv.DictWriter(f,cols,lineterminator="\n")
        writer.writeheader()
        for row in rows:
            writer.writerow({k:round(v,8) if isinstance(v,float) else v for k,v in row.items()})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("trace",type=Path)
    parser.add_argument("master",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("--market-pair", nargs=3, metavar=("FROM","TO","PRODUCT"))
    args = parser.parse_args()
    tables, metrics = diagnose(args.trace,args.master,args.market_pair)
    args.output.mkdir(parents=True,exist_ok=True)
    for key,rows in tables.items():
        write_rows(args.output/(key+".csv"),rows)
    (args.output/"metrics.json").write_text(json.dumps(metrics),encoding="utf-8")
