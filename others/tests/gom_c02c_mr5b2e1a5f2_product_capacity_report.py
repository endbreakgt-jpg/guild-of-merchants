"""5f-2 window reports; retain #115 d929865 definitions for comparable economic columns."""
import csv
import json
from pathlib import Path
from collections import Counter, defaultdict
from gom_c02c_mr5b2e1a5f2_product_capacity_audit import (
    _stats, _save_csv, _check, route, EXPECTED_CHANGED_SET, EXPECTED_18, OLD8_SET, EXTRA10_SET,
)
from gom_c02c_mr5b2e1a5c_infra_evaluation_build import WINDOWS, C
from gom_c02c_mr5b2e1a5a_infra_audit import sizes


def summarize(runs):
    from gom_c02c_mr5b2e1a5a_infra_report import daily as base_daily
    from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
        C, COAL, IRON, WINDOWS, actors, daily as macro_daily, fill,
        industry, limits, opportunities, ratios, streak, total,
    )
    from gom_c02c_mr5b2e1a5d2_infra_origin_audit import NPC_ROLES

    opportunity_rows = []
    comp_rows: list[dict] = []
    prod_rows: list[dict] = []
    city_rows: list[dict] = []
    npc_rows: list[dict] = []
    perf_rows: list[dict] = []
    iron_rows: list[dict] = []

    for label, aud in runs.items():
        h = aud["header"]
        rows = aud["rows"]
        rmode = aud["summary"]["road_level_mode"]
        de_list = aud["res"]["daily_escrow"]
        prev = h["initial"]

        days_agg: list[dict] = []
        cities_agg: dict[str, list] = defaultdict(list)
        people_agg: dict[str, list] = defaultdict(list)
        known_list: list[list] = []
        cash_days: dict[str, list[float]] = defaultdict(list)
        prod_daily: dict[str, list[dict]] = {pid: [] for pid in EXPECTED_18}
        carrier_profit_day: dict[str, list[float]] = defaultdict(lambda: [0.0] * 60)
        relay_profit_day: dict[str, list[float]] = defaultdict(lambda: [0.0] * 60)
        seen_delivered_relay: set[str] = set()
        iron_daily: list[dict] = []

        for idx, (r, macro, de) in enumerate(zip(rows, macro_daily(h, rows), de_list, strict=True)):
            d = r["day"]
            for a_id, t_rec in actors(prev, r):
                people_agg[a_id].append(t_rec)

            for ev in r["arrivals"]:
                trip = ev["trip"]
                actor_id = ev["actor"]
                if trip.get("jobs"):
                    rew = sum(float(j.get("reward", 0.0)) for j in trip["jobs"])
                    carrier_profit_day[actor_id][idx] += rew - float(trip["fare"]["total"])

            for cid, ct in r["contracts"].items():
                if ct["state"] == "delivered" and cid not in seen_delivered_relay:
                    seen_delivered_relay.add(cid)
                    for leg_i, j_ct in enumerate(ct["jobs"]):
                        a_id = j_ct["actor"]
                        rev_k = "first" if leg_i == 0 else "second"
                        cost = float(j_ct.get("spent", 0.0)) + float(j_ct.get("empty_spent", 0.0))
                        relay_profit_day[a_id][idx] += float(ct["price"][rev_k]) - cost

            recipes = r["detail"]["industry"]["recipes"]
            iron_rec = recipes["RE0016:IRON:1"]
            _ifrac, ibind = limits(iron_rec["inputs"])
            ibkey = "+".join(sorted(ibind)) if ibind else "unconstrained"
            tin_rec = recipes.get("RE0016:TIN:1", {})
            _tfrac, tbind = limits(tin_rec["inputs"]) if tin_rec else (1.0, [])
            tbkey = "+".join(sorted(tbind)) if tbind else "unconstrained"
            sm1_rec = recipes.get("RE0016:SMITH:1", {})
            sm2_rec = recipes.get("RE0016:SMITH:2", {})
            ch14_rec = recipes.get("RE0014:CHARCOAL:1", {})

            pr052_ch: Counter = Counter()
            pr053_iron_ch: Counter = Counter()
            for j in r["received"]["jobs"]:
                if j["dest"] == "RE0016":
                    if j["pid"] == "PR052" and j["purpose"] == IRON:
                        pr052_ch["bg"] += j["quantity"]
                    elif j["pid"] == COAL and j["purpose"] == IRON:
                        pr053_iron_ch["bg"] += j["quantity"]
            for ev in r["arrivals"]:
                for j in ev["trip"]["jobs"]:
                    if j["dest"] == "RE0016":
                        if j["pid"] == "PR052" and j["purpose"] == IRON:
                            pr052_ch["direct"] += j["quantity"]
                        elif j["pid"] == COAL and j["purpose"] == IRON:
                            pr053_iron_ch["direct"] += j["quantity"]
            for e in r["events"]:
                if e["day"] == d and e["event"] == "deliver":
                    p_ct = r["contracts"][str(e["id"])]
                    if p_ct["dest"] == "RE0016":
                        if p_ct["pid"] == "PR052" and p_ct["purpose"] == IRON:
                            pr052_ch["relay"] += p_ct["quantity"]
                        elif p_ct["pid"] == COAL and p_ct["purpose"] == IRON:
                            pr053_iron_ch["relay"] += p_ct["quantity"]
            for e in r["npc"]:
                if e.get("side") == "buy" and e["city"] == "RE0016":
                    if e["pid"] == "PR052" and e["purpose"] == IRON:
                        pr052_ch["merchant"] += e["quantity"]
                    elif e["pid"] == COAL and e["purpose"] == IRON:
                        pr053_iron_ch["merchant"] += e["quantity"]
            iron_daily.append({
                "unconstrained": int(ibkey == "unconstrained"),
                "iron_ore_only": int(ibkey == "PR052"),
                "coal_only": int(ibkey == "PR053"),
                "both_bound": int(ibkey == "PR052+PR053"),
                "other_bound": int(ibkey not in ("unconstrained", "PR052", "PR053", "PR052+PR053")),
                "iron_desired": float(iron_rec["desired"]),
                "iron_output": float(iron_rec["output"]),
                "iron_pr052_desired": float(iron_rec["inputs"]["PR052"]["desired"]),
                "iron_pr052_used": float(iron_rec["inputs"]["PR052"]["used"]),
                "iron_pr053_desired": float(iron_rec["inputs"][COAL]["desired"]),
                "iron_pr053_used": float(iron_rec["inputs"][COAL]["used"]),
                "pr052_bg": pr052_ch["bg"], "pr052_direct": pr052_ch["direct"],
                "pr052_relay": pr052_ch["relay"], "pr052_merchant": pr052_ch["merchant"],
                "pr053_iron_bg": pr053_iron_ch["bg"], "pr053_iron_direct": pr053_iron_ch["direct"],
                "pr053_iron_relay": pr053_iron_ch["relay"], "pr053_iron_merchant": pr053_iron_ch["merchant"],
                "smith1_desired": float(sm1_rec.get("desired", 0.0)),
                "smith1_output": float(sm1_rec.get("output", 0.0)),
                "smith1_pr036_used": float(sm1_rec.get("inputs", {}).get("PR036", {}).get("used", 0.0)),
                "smith2_desired": float(sm2_rec.get("desired", 0.0)),
                "smith2_output": float(sm2_rec.get("output", 0.0)),
                "smith2_pr036_used": float(sm2_rec.get("inputs", {}).get("PR036", {}).get("used", 0.0)),
                "tin_unconstrained": int(tbkey == "unconstrained"),
                "tin_pr019_only": int(tbkey == "PR019"),
                "tin_coal_only": int(tbkey == "PR053"),
                "tin_both_bound": int(tbkey == "PR019+PR053"),
                "tin_output": float(tin_rec.get("output", 0.0)),
                "ch14_output": float(ch14_rec.get("output", 0.0)),
            })

            m_buy_pids = {k.split("/")[2] for k in (r.get("morning") or {}).get("book", {}) if k.endswith("/buy")}
            p_sent: Counter = Counter()
            p_arr: Counter = Counter()
            p_open: Counter = Counter()
            p_wait: Counter = Counter()
            p_ticks: Counter = Counter()
            p_goods: Counter = Counter()
            p_fee: Counter = Counter()
            grp_ship: Counter = Counter()
            grp_ticks: Counter = Counter()
            for j in r["shipment"]["jobs"]:
                pid = j["pid"]
                tk = 16 * int(j["size"])
                e0 = j["path"]["edges"][0]
                p_sent[pid] += 1
                p_ticks[pid] += tk
                p_goods[pid] += float(j["goods"])
                p_fee[pid] += float(j["fee"])
                egrp = "changed10" if e0 in EXPECTED_CHANGED_SET else "unchanged20"
                grp_ship[egrp] += 1
                grp_ticks[egrp] += tk
            for j in r["received"]["jobs"]:
                p_arr[j["pid"]] += 1
            for j in r["bg"].values():
                pid = j["pid"]
                p_open[pid] += 1
                if j["state"] == "waiting":
                    p_wait[pid] += 1
            for pid in EXPECTED_18:
                prod_daily[pid].append({
                    "sent": p_sent[pid], "arr": p_arr[pid], "open": p_open[pid],
                    "wait": p_wait[pid], "ticks": p_ticks[pid],
                    "goods": p_goods[pid], "fee": p_fee[pid],
                    "demand_day": int(pid in m_buy_pids),
                })

            ot = r["origin_ticks"]
            day_rec = industry(r)
            below50_day = 0
            for c in C:
                tiers = r["detail"]["classes"][c + ":DG01"]
                w_val = sum(t_["current"]["wanted"] for t_ in tiers.values())
                u_val = sum(t_["current"]["unmet"] for t_ in tiers.values())
                if w_val > 0 and u_val > 0.5 * w_val:
                    below50_day += 1
                cities_agg[c].append(Counter(wanted=w_val, unmet=u_val, net=macro["net"][c]))
                cash_days[c].append(float(r["funds"]["private"][c]))
                day_rec.update(cities_agg[c][-1])
            known_list.append(macro["known"])
            day_rec.update(positive=len(known_list[-1]), zero_days=int(not known_list[-1]))
            t_d = base_daily("goods18", r)
            sk = r["shipment"].get("skipped") or {}
            old8_s = sum(p_sent[p] for p in OLD8_SET)
            ext10_s = sum(p_sent[p] for p in EXTRA10_SET)
            old8_a = sum(p_arr[p] for p in OLD8_SET)
            ext10_a = sum(p_arr[p] for p in EXTRA10_SET)
            old8_o = sum(p_open[p] for p in OLD8_SET)
            ext10_o = sum(p_open[p] for p in EXTRA10_SET)
            dm_cur = aud["replay"]["eo_daily_metrics"]
            d_pref_cap_only = sum(v["pref_cap_only"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_pref_hold_only = sum(v["pref_hold_only"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_pref_cap_hold = sum(v["pref_cap_hold_combo"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_pref_other_cap = sum(v["pref_other_cap_combo"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_alloc_cap = sum(v["alloc_cap"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            d_alloc_cap_old8 = sum(v["alloc_cap_old8"] for (_e, _s, dk), v in dm_cur.items() if dk == d)
            _check(d_pref_cap_only + d_pref_hold_only + d_pref_cap_hold == int(sk.get("capacity", 0)),
                   f"{label} day {d}: skipped_capacity partition mismatch")
            day_rec.update({
                "sent": len(r["shipment"]["jobs"]),
                "arrived": len(r["received"]["jobs"]),
                "pending": len(r["bg"]),
                "waiting": sum(p_wait.values()),
                "changed10_sent": grp_ship["changed10"],
                "unchanged20_sent": grp_ship["unchanged20"],
                "changed10_ticks": grp_ticks["changed10"],
                "unchanged20_ticks": grp_ticks["unchanged20"],
                "old8_sent": old8_s, "old8_arr": old8_a, "old8_open": old8_o,
                "old8_ticks": sum(p_ticks[p] for p in OLD8_SET),
                "old8_wait": sum(p_wait[p] for p in OLD8_SET),
                "extra10_sent": ext10_s, "extra10_arr": ext10_a, "extra10_open": ext10_o,
                "extra10_ticks": sum(p_ticks[p] for p in EXTRA10_SET),
                "extra10_wait": sum(p_wait[p] for p in EXTRA10_SET),
                "delayed": len(r["shipment"].get("delayed") or {}),
                "resumed": len(r["shipment"].get("resumed") or []),
                "oldest_wait": max((d - int(j.get("wait_since", d)) for j in r["bg"].values() if j["state"] == "waiting"), default=0),
                "pending20": sum(1 for j in r["bg"].values() if d - int(j["departure_day"]) >= 20),
                "skipped_capacity": int(sk.get("capacity", 0)),
                "pref_cap_only": d_pref_cap_only,
                "pref_hold_only": d_pref_hold_only,
                "pref_cap_hold_combo": d_pref_cap_hold,
                "pref_other_cap_combo": d_pref_other_cap,
                "alloc_cap_rejects": d_alloc_cap,
                "alloc_cap_old8": d_alloc_cap_old8,
                "skipped_funds": int(sk.get("funds", 0)),
                "skipped_price": int(sk.get("price", 0)),
                "skipped_protection": int(sk.get("protection", 0)),
                "skipped_route": int(sk.get("route", 0)),
                "skipped_supply": int(sk.get("supply", 0)),
                "candidates": int(r["shipment"].get("candidates", 0)),
                "materialized_keys": int(r["shipment"].get("materialized_keys", 0)),
                "overflow_ticks": sum(int(v["overflow"]) for v in ot.values()),
                "us": int(r.get("us", 0)),
                "log_us": int(t_d.get("logistics_us", 0)),
                "ship_us": int(r["shipment"].get("usec", 0)),
                "recv_us": int(r["received"].get("usec", 0)),
                "goods_escrow": de["goods_escrow"],
                "freight_escrow": de["freight_escrow"],
                "goods_paid_ship": de["goods_paid_ship"],
                "goods_paid_delivery": de["goods_paid_delivery"],
                "below50_cities": below50_day,
            })
            _check(grp_ship["changed10"] + grp_ship["unchanged20"] == day_rec["sent"], f"day {d} edge group mismatch")
            days_agg.append(day_rec)
            prev = r

        for lo, hi in WINDOWS:
            sl = slice(lo - 120, hi - 119)
            w_days = days_agg[sl]
            open_start = 0 if lo == 120 else days_agg[lo - 121]["pending"]
            sent_sum = sum(x["sent"] for x in w_days)
            arr_sum = sum(x["arrived"] for x in w_days)
            open_end = w_days[-1]["pending"]
            _check(open_start + sent_sum - arr_sum == open_end, f"{label} {lo}-{hi}: window balance mismatch")

            old8_os = 0 if lo == 120 else days_agg[lo - 121]["old8_open"]
            ext10_os = 0 if lo == 120 else days_agg[lo - 121]["extra10_open"]

            ir_sl = iron_daily[sl]
            i_des = sum(x["iron_desired"] for x in ir_sl)
            i_out = sum(x["iron_output"] for x in ir_sl)
            s1_des = sum(x["smith1_desired"] for x in ir_sl)
            s1_out = sum(x["smith1_output"] for x in ir_sl)
            s2_des = sum(x["smith2_desired"] for x in ir_sl)
            s2_out = sum(x["smith2_output"] for x in ir_sl)
            iron_rows.append({
                "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                "unconstrained_days": sum(x["unconstrained"] for x in ir_sl),
                "iron_ore_only_days": sum(x["iron_ore_only"] for x in ir_sl),
                "coal_only_days": sum(x["coal_only"] for x in ir_sl),
                "both_bound_days": sum(x["both_bound"] for x in ir_sl),
                "other_bound_days": sum(x["other_bound"] for x in ir_sl),
                "iron_desired": round(i_des, 6),
                "iron_actual_output": round(i_out, 6),
                "iron_output_pct": round(100.0 * i_out / i_des, 4) if i_des > 0 else "NA",
                "iron_pr052_used": round(sum(x["iron_pr052_used"] for x in ir_sl), 6),
                "iron_pr053_used": round(sum(x["iron_pr053_used"] for x in ir_sl), 6),
                "re0016_pr052_arr_bg": sum(x["pr052_bg"] for x in ir_sl),
                "re0016_pr052_arr_direct": sum(x["pr052_direct"] for x in ir_sl),
                "re0016_pr052_arr_relay": sum(x["pr052_relay"] for x in ir_sl),
                "re0016_pr052_arr_merchant": sum(x["pr052_merchant"] for x in ir_sl),
                "re0016_pr052_arr_total": sum(x["pr052_bg"] + x["pr052_direct"] + x["pr052_relay"] + x["pr052_merchant"] for x in ir_sl),
                "re0016_pr053_iron_arr_bg": sum(x["pr053_iron_bg"] for x in ir_sl),
                "re0016_pr053_iron_arr_direct": sum(x["pr053_iron_direct"] for x in ir_sl),
                "re0016_pr053_iron_arr_relay": sum(x["pr053_iron_relay"] for x in ir_sl),
                "re0016_pr053_iron_arr_merchant": sum(x["pr053_iron_merchant"] for x in ir_sl),
                "re0016_pr053_iron_arr_total": sum(x["pr053_iron_bg"] + x["pr053_iron_direct"] + x["pr053_iron_relay"] + x["pr053_iron_merchant"] for x in ir_sl),
                "smith1_desired": round(s1_des, 6),
                "smith1_actual_output": round(s1_out, 6),
                "smith1_output_pct": round(100.0 * s1_out / s1_des, 4) if s1_des > 0 else "NA",
                "smith1_pr036_used": round(sum(x["smith1_pr036_used"] for x in ir_sl), 6),
                "smith2_desired": round(s2_des, 6),
                "smith2_actual_output": round(s2_out, 6),
                "smith2_pr036_used": round(sum(x["smith2_pr036_used"] for x in ir_sl), 6),
                "tin_actual_output": round(sum(x["tin_output"] for x in ir_sl), 6),
                "re0014_charcoal_output": round(sum(x["ch14_output"] for x in ir_sl), 6),
            })

            data = total(w_days)
            data.update({k: v for k, v in opportunities(known_list[sl]).items() if k not in data})
            rat = ratios(data)
            us_s = _stats([x["us"] for x in w_days])
            log_s = _stats([x["log_us"] for x in w_days])
            sh_s = _stats([x["ship_us"] for x in w_days])
            rc_s = _stats([x["recv_us"] for x in w_days])
            cd_s = _stats([x["candidates"] for x in w_days])
            npc_chg = sum(sum(t_["cash_change"] for t_ in seq[sl]) for seq in people_agg.values())
            tot_cp = sum(sum(v[sl]) for v in carrier_profit_day.values())
            tot_rp = sum(sum(v[sl]) for v in relay_profit_day.values())
            below50_cd = sum(1 for c in C for x in cities_agg[c][sl] if x["wanted"] > 0 and x["unmet"] > 0.5 * x["wanted"])
            below70_c = sum(1 for c in C if fill(sum(x["wanted"] for x in cities_agg[c][sl]), sum(x["unmet"] for x in cities_agg[c][sl])) < 70)
            end_d = w_days[-1]
            opp = opportunities(known_list[sl])
            series = known_list[sl]
            opportunity_rows.append(dict(label=label,lo=lo,hi=hi,profitable_destination_product_days=opp["positive"],
                                         days_with_opportunity=len(series)-opp["zero_days"],zero_days=opp["zero_days"],
                                         longest_zero=longest(not v for v in series),longest_same_pair=opp["longest"],
                                         duration_proxy=opp["span_proxy"]))
            comp_rows.append({
                "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                "open_start": open_start, "sent": sent_sum, "arrived": arr_sum, "open_end": open_end,
                "changed10_sent": sum(x["changed10_sent"] for x in w_days),
                "changed10_ticks": sum(x["changed10_ticks"] for x in w_days),
                "unchanged20_sent": sum(x["unchanged20_sent"] for x in w_days),
                "unchanged20_ticks": sum(x["unchanged20_ticks"] for x in w_days),
                "old8_open_start": old8_os, "old8_sent": sum(x["old8_sent"] for x in w_days),
                "old8_arr": sum(x["old8_arr"] for x in w_days), "old8_open_end": end_d["old8_open"],
                "old8_ticks": sum(x["old8_ticks"] for x in w_days), "old8_wait_days": sum(x["old8_wait"] for x in w_days),
                "extra10_open_start": ext10_os, "extra10_sent": sum(x["extra10_sent"] for x in w_days),
                "extra10_arr": sum(x["extra10_arr"] for x in w_days), "extra10_open_end": end_d["extra10_open"],
                "extra10_ticks": sum(x["extra10_ticks"] for x in w_days), "extra10_wait_days": sum(x["extra10_wait"] for x in w_days),
                "end_waiting": end_d["waiting"], "end_transit": open_end - end_d["waiting"],
                "waiting_days": sum(x["waiting"] for x in w_days), "delayed": sum(x["delayed"] for x in w_days),
                "resumed": sum(x["resumed"] for x in w_days), "oldest_wait": end_d["oldest_wait"], "pending20": end_d["pending20"],
                "skipped_capacity": sum(x["skipped_capacity"] for x in w_days),
                "pref_cap_only": sum(x["pref_cap_only"] for x in w_days),
                "pref_hold_only": sum(x["pref_hold_only"] for x in w_days),
                "pref_cap_hold_combo": sum(x["pref_cap_hold_combo"] for x in w_days),
                "pref_other_cap_combo": sum(x["pref_other_cap_combo"] for x in w_days),
                "alloc_cap_rejects": sum(x["alloc_cap_rejects"] for x in w_days),
                "alloc_cap_old8": sum(x["alloc_cap_old8"] for x in w_days),
                "skipped_funds": sum(x["skipped_funds"] for x in w_days),
                "skipped_price": sum(x["skipped_price"] for x in w_days),
                "skipped_protection": sum(x["skipped_protection"] for x in w_days),
                "skipped_route": sum(x["skipped_route"] for x in w_days),
                "skipped_supply": sum(x["skipped_supply"] for x in w_days),
                "goods_escrow_end": round(end_d["goods_escrow"], 4),
                "freight_escrow_end": round(end_d["freight_escrow"], 4),
                "goods_paid_ship": round(sum(x["goods_paid_ship"] for x in w_days), 4),
                "goods_paid_delivery": round(sum(x["goods_paid_delivery"] for x in w_days), 4),
                "fill_pct": round(rat["fill"], 4), "below70_cities": below70_c, "below50_city_days": below50_cd,
                "net_prod_pct": round(rat["net_pct"], 4),
                "iron_actual_output": round(i_out, 6), "iron_ore_only_days": sum(x["iron_ore_only"] for x in ir_sl),
                "iron_coal_only_days": sum(x["coal_only"] for x in ir_sl), "iron_both_bound_days": sum(x["both_bound"] for x in ir_sl),
                "smith1_actual_output": round(s1_out, 6), "smith2_actual_output": round(s2_out, 6),
                "positive_opp_days": data.get("positive", 0), "zero_opp_days": data.get("zero_days", 0),
                "npc_cash_change": round(npc_chg, 4),
                "npc_carrier_completed_profit": round(tot_cp, 4),
                "npc_relay_completed_profit": round(tot_rp, 4),
                "materialized_keys_end": end_d["materialized_keys"],
                "overflow_ticks": sum(x["overflow_ticks"] for x in w_days),
                "candidates_p50": cd_s["p50"], "candidates_max": cd_s["max"],
                "us_p50": us_s["p50"], "us_p95": us_s["p95"], "us_max": us_s["max"],
                "log_us_p50": log_s["p50"], "log_us_p95": log_s["p95"], "log_us_max": log_s["max"],
                "ship_us_p50": sh_s["p50"], "ship_us_p95": sh_s["p95"],
                "recv_us_p50": rc_s["p50"], "recv_us_p95": rc_s["p95"],
            })
            perf_rows.append({
                "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                "daily_us_p50": us_s["p50"], "daily_us_p95": us_s["p95"], "daily_us_max": us_s["max"],
                "infra_us_p50": log_s["p50"], "infra_us_p95": log_s["p95"], "infra_us_max": log_s["max"],
                "ship_us_p50": sh_s["p50"], "ship_us_p95": sh_s["p95"],
                "recv_us_p50": rc_s["p50"], "recv_us_p95": rc_s["p95"],
                "candidates_p50": cd_s["p50"], "candidates_max": cd_s["max"],
                "materialized_keys_end": end_d["materialized_keys"],
                "wall_ms_60d": aud["summary"]["wall_ms"],
                "jsonl_bytes_60d": aud["summary"]["bytes"],
                "peak_rss_kb": aud["summary"]["peak_rss_kb"] if aud["summary"]["peak_rss_kb"] is not None else "NA",
            })
            for pid in EXPECTED_18:
                p_sl = prod_daily[pid][sl]
                p_os = 0 if lo == 120 else prod_daily[pid][lo - 121]["open"]
                p_s = sum(x["sent"] for x in p_sl)
                p_a = sum(x["arr"] for x in p_sl)
                p_oe = p_sl[-1]["open"]
                _check(p_os + p_s - p_a == p_oe, f"{label} {pid} {lo}-{hi}: product balance mismatch")
                grp = "old8" if pid in OLD8_SET else "extra10"
                prod_rows.append({
                    "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi,
                    "group": grp, "pid": pid,
                    "open_start": p_os, "sent": p_s, "arrived": p_a, "open_end": p_oe,
                    "waiting_days": sum(x["wait"] for x in p_sl),
                    "ticks_shipped": sum(x["ticks"] for x in p_sl),
                    "goods_paid_ship": round(sum(x["goods"] for x in p_sl), 4),
                    "freight_total": round(sum(x["fee"] for x in p_sl), 4),
                    "demand_days": sum(x["demand_day"] for x in p_sl),
                })
            for c in C:
                seq = cities_agg[c][sl]
                x = total(seq)
                _l, best, _r = streak([t_["wanted"] > 0 and t_["unmet"] > 0.5 * t_["wanted"] for t_ in seq])
                city_rows.append({
                    "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi, "city": c,
                    "wanted": round(x["wanted"], 4), "unmet": round(x["unmet"], 4),
                    "fill_pct": round(fill(x["wanted"], x["unmet"]), 4),
                    "below50_days": sum(t_["wanted"] > 0 and t_["unmet"] > 0.5 * t_["wanted"] for t_ in seq),
                    "longest_below50": best,
                    "net_prod": round(x["net"], 4),
                    "end_cash": round(cash_days[c][sl][-1], 4),
                    "min_cash": round(min(cash_days[c][sl]), 4),
                })
            for a_id, seq in sorted(people_agg.items()):
                x = total(seq[sl])
                npc_rows.append({
                    "label": label, "road_level_mode": rmode, "lo": lo, "hi": hi, "actor": a_id,
                    "role": NPC_ROLES.get(a_id, "unknown"),
                    "cash_change": round(x["cash_change"], 4),
                    "carrier_completed_profit": round(sum(carrier_profit_day[a_id][sl]), 4),
                    "relay_completed_profit": round(sum(relay_profit_day[a_id][sl]), 4),
                    "empty_days": x["empty"],
                    "loaded_days": x["mixed"] + x["bulk"] + x["other"],
                })

    return dict(opportunities=opportunity_rows,comparison=comp_rows, cities=city_rows, npc=npc_rows, products=prod_rows,
                perf=perf_rows, iron_constraint=iron_rows)


def reproduce(aud):
    """Check #115 saved aggregates before authorizing the F2 stage."""
    prefix = Path(__file__).with_name("gom_c02c_mr5b2e1a5f1_road_level_")
    ref = json.loads(Path(f"{prefix}audit_summary.json").read_text())["F1"]
    excluded = {"bytes","sha256","wall_ms","peak_rss_kb","label"}
    for k in sorted(ref.keys()-excluded):
        assert ref[k] == aud["summary"][k], (k, ref[k], aud["summary"][k])
    for name, rows in summarize({"F1_road10":aud}).items():
        if name in ("perf","opportunities"):
            continue
        with Path(f"{prefix}{name}.csv").open() as stream:
            old = [r for r in csv.DictReader(stream) if r["label"]=="F1_road10"]
        assert len(old) == len(rows) > 0
        checked = 0
        for i,(a,b) in enumerate(zip(old,rows,strict=True)):
            for k,v in a.items():
                if "us_" not in k:
                    assert v == str(b[k]), (name,i,k,v,b[k])
                    checked += 1
        print("reproduced",name,len(rows),checked)


def longest(flags):
    peak = run = 0
    for flag in flags:
        run = run + 1 if flag else 0
        peak = max(peak,run)
    return peak


def stock(row,city,pid):
    free, assigned, protected, physical = row["stock"][city].get(pid,[0,{},0,0])
    return physical, max(0,free-protected)


def flows(runs, tables):
    roads, origins, focus, inventory, daily, rt11 = [], [], [], [], [], []
    for label, aud in runs.items():
        init, rows = aud["header"]["initial"], aud["rows"]
        levels = init["launch"]["queue"]["road_levels"]
        prev = init
        counts = aud["replay"]["detail"]
        ledger = defaultdict(Counter)
        offer, demand = set(), set()
        for r in rows:
            day = r["day"]
            s = r["shipment"]
            for k, (_,qty,*_) in prev["book"].items():
                city,purpose,pid,side = k.split("/")
                if not qty or pid not in EXPECTED_18:
                    continue
                if side == "buy":
                    demand.add((city,pid,day))
                elif purpose == "free" and stock(prev,city,pid)[1] >= 1:
                    offer.add((city,pid,day))
            for key, record in r["origin_ticks"].items():
                edge,src = key.split("|")[:2]
                ledger[edge,src,day].update(record)
                ledger[edge,src,day]["key_days"] += 1
            for j in s["jobs"]:
                edge, src, pid = j["path"]["edges"][0], j["src"], j["pid"]
                counts[edge,src,pid,day].update(sent=1, ship_ticks=16*sizes[pid])
                if edge=="RT11" and src=="RE0010":
                    rt11.append(dict(label=label, day=day, departure=j["departure_day"], job=j["job_id"],
                                     edge=edge, src=src, pid=pid, size=j["size"], ticks=j["size"]*16,
                                     purpose=j["purpose"], dest=j["dest"]))
            for jid in s["resumed"]:
                j = prev["bg"][str(jid)]
                edge = j["path"]["edges"][j["index"]]
                counts[edge,j["src"],j["pid"],day].update(resumed=1, resume_ticks=16*j["size"])
            for j in r["bg"].values():
                if j["state"] == "waiting":
                    key = j["path"]["edges"][j["index"]],j["src"],j["pid"],day
                    counts[key]["waiting_days"] += 1
            for j in r["received"]["jobs"]:
                counts[j["path"]["edges"][0],j["src"],j["pid"],day]["arrived"] += 1
            daily.append(dict(label=label,day=day,keys=len(r["origin_ticks"]),sent=len(s["jobs"]),
                              resumed=len(s["resumed"]),arrived=len(r["received"]["jobs"]),pending=len(r["bg"]),
                              waiting=sum(j["state"]=="waiting" for j in r["bg"].values()),
                              held=len(aud["replay"]["held"][day]),us=r["us"],
                              logistics_us=s["usec"]+r["received"]["usec"]))
            prev = r
        fields = "pairs candidates first_price first_funds pref_cap_only pref_hold_only pref_cap_hold_combo pref_other_cap_combo alloc_cap sent arrived ship_ticks resumed resume_ticks waiting_days".split()
        slots = "key_days prev added overflow used closing".split()
        for lo,hi in WINDOWS:
            days = range(lo,hi+1)
            top = dict(label=label,lo=lo,hi=hi)
            edge_sum, src_sum, by_pid = defaultdict(Counter), defaultdict(Counter), defaultdict(Counter)
            active = set()
            for (edge,src,pid,day),c in counts.items():
                if day in days:
                    edge_sum[edge].update(c)
                    src_sum[edge,src].update(c)
                    by_pid[pid].update(c)
                    active.add((edge,src,pid))
            for (edge,src,day),c in ledger.items():
                if day in days:
                    edge_sum[edge].update(c)
                    src_sum[edge,src].update(c)
            def totals(c):
                assert c["used"] == c["ship_ticks"] + c["resume_ticks"]
                assert c["prev"] + c["added"] - c["overflow"] - c["used"] == c["closing"]
                return {k:c[k] for k in fields+slots}
            for edge in sorted(levels):
                roads.append(dict(top, edge=edge, level=levels[edge], **totals(edge_sum[edge])))
            for edge,src in sorted(src_sum):
                origins.append(dict(top, edge=edge, src=src, **totals(src_sum[edge,src])))
            for pid in "PR003 PR008 PR082 PR083 PR084".split():
                active.add(("RT11","RE0010",pid))
            for edge,src,pid in sorted(active):
                if edge not in ("RT10","RT11","RT31","RT14","RT15"):
                    continue
                seq = [counts.get((edge,src,pid,d), Counter()) for d in days]
                def needs(d):
                    return any((dest,pid,d) in demand and dest != src and
                               route(src,dest,frozenset(rows[d-120]["blocked_edges"]))["edges"][0]==edge for dest in C)
                wants = [needs(d) for d in days]
                c = sum(seq,Counter())
                focus.append(dict(top,edge=edge,src=src,pid=pid,demand_days=sum(wants),
                                  offer_days=sum((src,pid,d) in offer for d in days),
                                  pair_days=sum(bool(x["pairs"]) for x in seq),
                                  no_send_streak=longest(not x["sent"] for x in seq),
                                  demand_no_send_streak=longest(w and not x["sent"] for w,x in zip(wants,seq)),
                                  pair_no_send_streak=longest(x["pairs"] and not x["sent"] for x in seq),
                                  no_arrival_streak=longest(not x["arrived"] for x in seq),
                                  **{k:c[k] for k in fields}))
            comp, = [v for v in tables["comparison"] if all(v[k]==val for k,val in top.items())]
            prods = [v for v in tables["products"] if all(v[k]==val for k,val in top.items())]
            assert len(prods)==18 and sum(v["sent"] for v in prods)==comp["sent"]
            assert sum(v["arrived"] for v in prods)==comp["arrived"]
            assert sum(c["resumed"] for c in edge_sum.values()) == comp["resumed"]
            for v in prods:
                pid = v["pid"]
                c = by_pid[pid]
                assert c["sent"]==v["sent"] and c["arrived"]==v["arrived"]
                assert c["ship_ticks"]==v["ticks_shipped"]==16*sizes[pid]*c["sent"]
                assert c["resume_ticks"]==16*sizes[pid]*c["resumed"]
                v.update(resumed=c["resumed"],resume_ticks=c["resume_ticks"])
                for city in C:
                    start = stock(init if lo==120 else rows[lo-121],city,pid)
                    seq = [stock(rows[d-120],city,pid) for d in days]
                    present = [x[1]>=1 for x in seq]
                    if not any(present) and not start[0] and not seq[-1][0]:
                        continue
                    inventory.append(dict(top,city=city,pid=pid,start=round(start[0],5),end=round(seq[-1][0],5),
                                          net=round(seq[-1][0]-start[0],5),end_free=round(seq[-1][1],5),
                                          min_free=round(min(x[1] for x in seq),5),free_days=sum(present),
                                          longest_free=longest(present)))
    risk = []
    for label in runs:
        for lo,hi in WINDOWS:
            def window(rows):
                return [v for v in rows if (v["label"],v["lo"],v["hi"])==(label,lo,hi)]
            cities = window(tables["cities"])
            inv = window(inventory)
            assert len(cities)==24
            low = min(cities,key=lambda x:x["fill_pct"])
            high = max(cities,key=lambda x:x["fill_pct"])
            all_days = [v for v in inv if v["free_days"] == hi-lo+1]
            risk.append(dict(label=label,lo=lo,hi=hi,lowest_city=low["city"],low_pct=low["fill_pct"],
                             high_pct=high["fill_pct"],gap_pp=round(high["fill_pct"]-low["fill_pct"],4),
                             below50_cities=sum(v["fill_pct"]<50 for v in cities),
                             free_every_day_pairs=len(all_days),growing_pairs=sum(v["net"]>0 for v in all_days),
                             free_at_end=round(sum(v["end_free"] for v in inv),4),
                             stock_change=round(sum(v["net"] for v in inv),4)))
    tables.update(risk=risk,road_edges=roads,origin_edges=origins,focus=focus,inventory=inventory,daily=daily,rt11=rt11)
