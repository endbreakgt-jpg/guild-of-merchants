"""Stream schema 6 and the unmodified MR3 trace side by side. No simulated trades."""
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

import gom_c02c_mr3_regional_price_check as old

EPS = 1e-8
close = old.close


def scopes(city):
    return ("world", "Pilton") if province[city] == "Pilton" else ("world",)


def add(city, key, value=1):
    for group in scopes(city):
        totals[group][key] += value


def production(city, pid, n, qty, stage, local):
    local[pid] += qty
    if n == 1:
        prediction[city, pid, stage] += qty
    if n == 1:
        chain[city, pid]["next_" + stage] += qty
        add(city, "next_" + stage + "_cap", qty * sizes[pid])


def simulate(city, sim, frame, forecast, previous):
    # Expand lossless daily runs. No reservations or handoffs in isolated B02.
    horizon = sim["days"]
    normal = max(v[0] + v[1] for v in forecast.values())
    assert normal == sim["normal"] and normal <= horizon <= 366
    add(city, "scans")
    add(city, "days", horizon)
    add(city, "extensions", horizon > normal)
    phases = [[[] for _ in range(7)] for _ in range(horizon + 1)]
    for start, end, stage, key, buyer, values in sim["trace"]:
        assert 1 <= start <= end <= horizon
        for n in range(start, end + 1):
            phases[n][stage].append((key, buyer, values))
    inventory = {p: row[0] for p, row in frame["balances"][city].items()}
    local, held = Counter(), Counter()
    stats = {k: [0.] * 7 for k in forecast}
    cycles = [(r, frame["maintenance"][i]) for i, r in model["maintenance"].items() if r["city_id"] == city]
    required = Counter()
    for i, r in model["recipes"].items():
        if r["city_id"] != city or not r["nominal"]:
            continue
        p = r["product_id"]
        rate = header["nominal"][city][p]["s"]
        ratio = sale.get((city, p), 0) / (rate * old.window(products[p])) if rate else 0
        factor = min(1, max(0, 2 - ratio))
        close(frame["suppression"].get(i, {}).get("factor", 1), factor, i)
        for pid, qty in r["inputs"].items():
            required[pid, "industry:" + r["placement"]] += qty * r["nominal"] * factor
    for k, row in forecast.items():
        close(row[2], required[k], k)
    empty = {}
    cap_by_product = Counter()
    made_by_product = Counter()
    for n, phases_today in enumerate(phases[1:], 1):
        equipment = {}
        for stage in range(5):
            allocated = {}
            for p, buyer, (q, own, eta, free, made) in phases_today[stage]:
                k = p, buyer
                assert own == eta == 0 and 0 <= free + made <= q + EPS and k not in allocated
                inventory[p] = inventory.get(p, 0) - free
                local[p] -= made
                assert inventory[p] >= -EPS and local[p] >= -EPS and min(free, made) >= 0
                allocated[k] = q, free + made
                lead, window, adjusted = forecast[k][:3]
                needed = adjusted if stage == 2 else q
                short = max(0, needed - free - made)
                a = stats[k]
                if n <= lead + window:
                    held[p] += free
                    a[0] += needed
                    a[1] += short
                    a[2] += free
                    a[3] += made
                    if n <= lead:
                        a[4] += needed
                        a[5] += short
                if n <= 90:
                    a[6] += short
            if stage == 0:
                for rule, state in cycles:
                    place = rule["placement"]
                    if frame["day"] + n == state["next_due_day"]:
                        state.update(cycle_started=True, cycle_fulfilled=0)
                        state["next_due_day"] += rule["period"]
                    state["cycle_fulfilled"] += allocated.get((rule["product_id"], "industry:" + place), (0, 0))[1]
                    ratio = state["cycle_fulfilled"] / rule["quantity"] if state["cycle_started"] else 1
                    assert ratio <= 1 + EPS
                    equipment[place] = min(equipment.get(place, 1), .5 + .5 * ratio)
            if stage not in (1, 2):
                continue
            used = Counter()
            for ident, _, (cap, rate) in phases_today[stage + 4]:
                r = model["base" if stage == 1 else "recipes"][ident]
                place = r.get("placement", ident)
                close(cap, equipment.get(place, 1), ident)
                inputs = r.get("inputs", r.get("supplements"))
                limit = cap
                for p, amount in inputs.items():
                    k = p, "industry:" + place
                    q, got = allocated[k]
                    limit = min(limit, got / q)
                    used[k] += amount * r.get("nominal", 1) * rate
                close(rate, limit, ident)
                if stage == 1:
                    for p, qty in r["outputs"].items():
                        production(city, p, n, qty * (rate + (cap - rate) * r["self_supply"]), "base", local)
                else:
                    if n <= normal:
                        cap_by_product[r["product_id"]] += cap * r["nominal"]
                        made_by_product[r["product_id"]] += rate * r["nominal"]
                    production(city, r["product_id"], n, r["nominal"] * rate, "processing", local)
            for k, (_, got) in allocated.items():
                assert used[k] <= got + EPS
                if n == 1:
                    add(city, "held_input", got)
                    add(city, "used_input", used[k])
                    add(city, "unused_cap", max(0, got - used[k]) * sizes[k[0]])
        for p in lead_days[city].get(n, ()):
            empty[p] = inventory.get(p, 0) + local[p] <= 1e-9
    for p, row in frame["balances"][city].items():
        close(row[0] - sale[city, p], max(row[3], held[p]), (city, p, "external"))
    extended = False
    for (p, buyer), a in stats.items():
        key = f"{city}/{buyer}/{p}/buy"
        lead, window, _, req, deficit, free, made, raw, trigger, small, control, first = forecast[p, buyer]
        for x, y in zip(a, [req, deficit, free, made]):
            close(x, y, key)
        close(raw, deficit, key)
        assert trigger == (a[5] > 1e-9 or (empty[p] and raw > 1e-9)), (key, a, trigger)
        active = trigger or key in previous
        lot = active and products[p]["decay_review"] != "H" and 1e-9 < raw < 1 and lead + window <= 90
        assert lot == (small is not None), (key, raw, small)
        if lot:
            extended = True
            close(a[6], small, key)
        qty = int(raw) if active else 0
        if lot and small >= 1 - 1e-9:
            qty = 1
        quote = frame["offers"].get(key)
        observed = quote[1] if quote else 0
        if observed != qty:
            assert active and observed == qty - 1 and abs(raw - qty) < 1e-12, (key, qty, raw, quote)
            add(city, "floor_rounding")
            qty = observed
        if quote:
            close(quote[5], a[5], key)
            close(quote[6], a[4], key)
        if qty and cap_by_product[p] > 0:
            add(city, "processed_buy")
            add(city, "processed_no_output", int(made_by_product[p] == 0))
            add(city, "processed_input_limited", int(made_by_product[p] + EPS < cap_by_product[p]))
            add(city, "processed_early", int(first <= frame["day"] + lead))
            inputs = {pid for r in recipes[city, p] for pid in r["inputs"]}
            simultaneous = any((city, pid) in buying for pid in inputs)
            add(city, "processed_and_input", int(simultaneous))
            chain[city, p]["input_order_together"] += int(simultaneous)
        if control:
            chain[city, p]["control_buy"] += 1
        add(city, "control_buy", int(control > 0))
        add(city, "control_buy_cap", control * sizes[p])
        if control and not qty:
            add(city, "removed_buy")
        if qty and not control:
            add(city, "new_buy")
    assert horizon == (max(normal, 90) if extended else normal)


def orders(frame, label):
    offers = frame["offers"]
    sellers = defaultdict(set)
    goods = defaultdict(set)
    for key, quote in offers.items():
        c, _, p, side = key.split("/")
        if side == "sell":
            sellers[p].add(c)
            for group in scopes(c):
                goods[group].add(p)
    for group in totals:
        totals[group][label + "_distinct_pid_days"] += len(goods[group])
    budgets = Counter()
    pressure = Counter()
    counts = Counter()
    for key, quote in offers.items():
        c, buyer, p, side = key.split("/")
        if side == "buy":
            counts[c, buyer == "public"] += 1
            if quote[11] == "actual":
                assert quote[12] in sellers[p] - {c}
                pressure[quote[12], p] += quote[1]
    for (c, p), qty in pressure.items():
        add(c, label + "_overlap", int(qty > offers[f"{c}/free/{p}/sell"][1]))
    for (c, public), number in counts.items():
        add(c, label + "_shared_account", int(number > 1))
    for key, quote in offers.items():
        c, buyer, p, side = key.split("/")
        row = frame["book"]["open"][key]
        ident, qty, price, ref, fallback, deficit, requested, urgency, cut = quote[:9]
        assert (ident, qty) == tuple(row[:2]) and qty > 0 and row[3] == frame["day"]
        basis = header["structure"][c][p]
        assert fallback == basis["reference_fallback"]
        close(ref, basis["reference"], key)
        close(row[7], ref, key)
        add(c, label + "_" + side)
        add(c, label + "_" + side + "_cap", qty * sizes[p])
        add(c, label + "_R_missing", int(fallback))
        chain[c, p][label + "_" + side] += 1
        chain[c, p][label + "_" + side + "_qty"] += qty
        if side == "sell":
            rate = header["nominal"][c][p]["s"]
            close(cut, .15 * min(1, max(0, row[8] / (rate * old.window(products[p])) - 1)) if rate else 0, key)
            close(price, ref * (1 - cut), key)
            continue
        close(urgency, deficit / requested if requested else 0, key)
        close(price, ref * (1 + .1 * urgency), key)
        account = ["city_public", c, "funds"] if buyer == "public" else ["city_private", c, ""]
        assert row[6] == account
        budgets["/".join(account)] += qty * price
        add(c, label + "_small", int(quote[10]))
        other = sellers[p] - {c}
        add(c, label + "_no_source", int(not other))
        add(c, label + "_outside_only", int(bool(other) and all(province[x] != province[c] for x in other)))
        if c in sellers[p]:
            ask = offers[f"{c}/free/{p}/sell"]
            tax = .03 * (1 + .02 * (ranks[c] - 5))
            margin = price * (1 - tax) - ask[2]
            add(c, label + "_pairs")
            add(c, label + "_positive", int(margin > EPS))
            if label == "new":
                pairs.append([frame["day"], key, min(qty, ask[1]), margin, frame["forecast"][key]])
    assert budgets.keys() == frame["budget"].keys()
    for account, wanted in budgets.items():
        b = frame["budget"][account]
        kind, city, _ = account.split("/")
        close(b["available"], header["funds"][kind.removeprefix("city_")][city], account)
        close(wanted, b["wanted"], account)
        close(max(0, wanted - b["available"]), b["shortfall"], account)
        c = account.split("/")[1]
        add(c, label + "_short_accounts", int(wanted > b["available"] + EPS))


if __name__ == "__main__":
    assert __debug__
    started = perf_counter()
    path, baseline, out = map(Path, sys.argv[1:4])
    if len(sys.argv) == 5:
        old.detail_parity(path, Path(sys.argv[4]))
    series, base = old.records(path), old.records(baseline)
    header, prior = next(series), next(base)
    assert header["checkpoint_schema"] == 6 and header["settings"]["market_reconstruction_mode"] == "local_supply_v1"
    for k in ["seed", "start_day", "master", "geography", "priority", "order_fingerprint",
              "offer_fingerprint", "price_parameters", "stock", "funds", "structure", "nominal", "price"]:
        assert header[k] == prior[k], k
    assert header["days"] == prior["days"] in (8, 120)
    model = header["model"]
    products = old.Definition().products
    sizes = {p: int(v["carry_size"]) for p, v in products.items()}
    ranks, province, roads = old.market_geography()
    old.validate_structure(header, old.Definition(), ranks, roads)
    cols = header["columns"]
    previous = old.decode_book(header["opening_book"], cols["order"])
    old.verify_lifecycle(None, previous, [], True)
    stock = {(c, p): r["qty"] for c, rows in header["stock"].items() for p, r in rows.items()}
    totals = {"world": Counter(), "Pilton": Counter()}
    chain, pairs = defaultdict(Counter), []
    recipes = defaultdict(list)
    for r in model["recipes"].values():
        recipes[r["city_id"], r["product_id"]].append(r)
    prediction = Counter()
    peak = 0
    for day in range(120, 120 + header["days"]):
        frame, before = next(series), next(base)
        assert frame["day"] == day == frame["external"]["day"]
        for k in ["day", "funds", "flows", "balances", "household_desired", "household_repayment",
                  "substitutions", "structure"]:
            assert frame[k] == before[k], (day, k)
        assert frame["funds"] == header["funds"]
        flows = old.unpack(frame["flows"], cols["flows"])
        balances = old.unpack(frame["balances"], cols["balances"])
        peak = max(peak, old.validate_balance(day, flows, balances, stock))
        stock = {k: v["closing"] for k, v in flows.items()}
        book = old.decode_book(frame["book"], cols["order"])
        old.verify_lifecycle(previous, book, [dict(zip(cols["events"], e, strict=True)) for e in frame["events"]])
        assert book["open"].keys() == frame["offers"].keys()
        sale = {}
        for (c, p), b in balances.items():
            protected = frame["external"]["protection"][c].get(p, b["protected"])
            assert b["protected"] <= protected <= b["free"] + EPS
            sale[c, p] = b["free"] - protected
            add(c, "extra_cap", (protected - b["protected"]) * sizes[p])
            add(c, "zeroed", int(b["purchase_limit"] > 0 and sale[c, p] < 1 - EPS))
            sell = book["open"].get(f"{c}/free/{p}/sell", {})
            assert -EPS <= sale[c, p] - sell.get("open_qty", 0) <= 1 + EPS
            if sell:
                close(sell["raw"], sale[c, p], p)
            for name in ["processing", "base"]:
                q = flows[c, p][name + "_output"]
                chain[c, p]["actual_" + name] += q
                add(c, "actual_" + name + "_cap", q * sizes[p])
        if day > 120:
            for (c, p), flow in flows.items():
                for stage in ("processing", "base"):
                    actual = flow[stage + "_output"]
                    value = prediction[c, p, stage]
                    add(c, "matched_" + stage, value * sizes[p])
                    add(c, "real_" + stage, actual * sizes[p])
                    add(c, "absolute_error_" + stage, abs(actual - value) * sizes[p])
        prediction.clear()
        buying = {(v[0], v[2]) for v in map(lambda k: k.split("/"), book["open"]) if v[3] == "buy"}
        lead_days = defaultdict(lambda: defaultdict(set))
        groups = defaultdict(dict)
        for key, row in frame["forecast"].items():
            c, b, p, _ = key.split("/")
            groups[c][p, b] = row
            lead_days[c][row[0]].add(p)
        assert len(groups) == len(frame["simulation"]) == 24
        for c, sim in frame["simulation"].items():
            add(c, "source_changes", len(frame["external"]["sources"][c]))
            simulate(c, sim, frame, groups[c], previous["open"])
        for c, changes in frame["external"]["sources"].items():
            for p, (a, origin, lead, b, final, days) in changes.items():
                assert (a, origin) != (b, final)
                assert int(lead) > 0 and int(days) > 0
                if a == "actual" and b != "actual":
                    add(c, "lost_actual")
        orders(before, "old")
        orders(frame, "new")
        previous = book
    footer, end = next(series), next(base)
    assert footer["complete"] and end["complete"] and footer["rng"] == end["rng"] == 197902706
    assert footer["day"] == end["day"] == day and footer["funds"] == end["funds"] == header["funds"]
    assert next(series, None) is next(base, None) is None
    info = {k: header[k] for k in ["source", "seed", "engine", "settings", "start_day", "days", "master",
            "geography", "priority", "local_policy", "order_fingerprint", "offer_fingerprint", "price_parameters",
            "observation_schema", "checkpoint_schema"]}
    info.update(raw=old.hash_file(path), original=old.hash_file(baseline), size=path.stat().st_size,
                peak=peak, totals=totals, pairs=pairs, footer={k: v for k,v in footer.items() if k != "funds"},
                seconds=perf_counter() - started)
    out.mkdir(exist_ok=True)
    (out / "audit.json").write_text(json.dumps(info, indent=2) + "\n")
    with (out / "chain.csv").open("w") as f:
        fields = sorted(set().union(*chain.values()))
        print("city", "pid", *fields, sep=",", file=f)
        for (c,p), row in sorted(chain.items()):
            print(c,p, *(round(row[k], 8) for k in fields), sep=",", file=f)
    print(totals)
