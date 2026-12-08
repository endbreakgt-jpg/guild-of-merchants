extends "res://others/tests/gom_c02c_d1_market_run.gd"

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")
const LAND = preload("res://scripts/economy_land_trial.gd")
const CORE = preload("res://scripts/economy_market_trial.gd")

var events: Array = []
var visited := {}
var cost_basis := {}


func digest(value: Variant) -> String:
    return JSON.stringify(value, "", true, true).sha256_text()


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 7 and OS.has_environment("XDG_DATA_HOME"))
    assert(args[0] in ["floor_v1", "reorder_lot_v1"] and args[2] in ["idle", "play"])
    assert(args[3] in ["off", "core"] and args[4] in ["quiet", "browse"])
    assert(args[6].length() == 40 and args[6].is_valid_hex_number(false))
    var count := int(args[1])
    assert(count >= 1 and count <= 360)
    var scene = SANDBOX.instantiate()
    scene.order_policy = args[0]
    root.add_child(scene)
    var w: World = scene.world
    assert(w != null, scene.startup_error)
    var output := FileAccess.open(args[5], FileAccess.WRITE)
    assert(output != null)
    var geography := digest([w.cities, w.routes, w.city_ports, w._warehouse.definitions])
    var master := digest([w.products, w.get_market_trial_nominal(), w.get_market_trial_price_parameters()])
    var sizes := {}
    for pid in w.products:
        sizes[pid] = w.products[pid].size
    write(output, {"schema": 1, "source_sha": args[6], "engine": Engine.get_version_info().string,
        "geography_sha256": geography, "master_sha256": master, "days": count, "seed": 40401,
        "settings": w._market_trial_options, "run": args[2], "level": args[3], "browsing": args[4],
        "initial": w.make_market_trial_checkpoint(), "mass": w.d3a_quantities(), "funds": LAND.funds(w),
        "position": w.player.city, "cap": w.player.cap, "sizes": sizes})
    var started := Time.get_ticks_usec()
    for offset in range(count):
        events.clear()
        if args[4] == "browse" and not w.player.enroute:
            var ui = scene.get_node("SandboxView")
            ui._toggle_map()
            for neighbor in w.adj[w.player.city]:
                ui._select_city(neighbor)
            ui._toggle_map()
        if args[2] == "play" and not w.player.enroute:
            act(w, START + count)
        var result: Dictionary = w.d3a_step_day(args[3]) if args[4] == "quiet" else advance_by_turn(w, args[3])
        assert(result.ok, "Day %d: %s" % [START + offset + 1, result])
        var checkpoint := w.make_market_trial_checkpoint()
        var deliveries: Array = []
        for event in result.get("events", []):
            if event.type == "carrier_arrive":
                var movement: Dictionary = event.movement
                if movement.get("hub") != movement.destination_city:
                    for job in movement.get("jobs", [movement] if movement.movement_kind == "commission" else []):
                        deliveries.append([movement.destination_city, job.product_id, job.quantity])
        write(output, {"day": w.day, "digest": digest(checkpoint), "core_digest": digest(checkpoint.core),
            "actions": events, "position": w.player.city, "destination": w.player.dest,
            "arrived": w.player.last_arrival_day == w.day, "cash": w.player.cash,
            "cargo": w.player.cargo, "funds": LAND.funds(w), "mass": w.d3a_quantities(),
            "flows": compact_flows(result.get("core", {}).get("flows", {})), "deliveries": deliveries})
    write(output, {"final": w.make_market_trial_checkpoint(), "rng": randi(), "cost_basis": cost_basis,
        "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    output.close()
    scene.free()
    print("D-3a complete ", args)
    quit()


func advance_by_turn(w: World, level: String) -> Dictionary:
    # Core output is collected by the same day action after the preceding UI turns.
    while w.turn < w.turns_per_day - 1:
        w.step_one_turn()
    return w.d3a_step_day(level)


func compact_flows(by_city: Dictionary) -> Dictionary:
    var result := {}
    for city in by_city.values():
        for pid in city:
            var row: Dictionary = result.get_or_add(pid, {})
            for field in CORE.QUANTITIES + ["correction"]:
                row[field] = row.get(field, 0.0) + city[pid].get(field, 0.0)
    return result


func act(w: World, final_day: int) -> void:
    var city: String = w.player.city
    visited[city] = w.day
    var held: Array = w.player.cargo.keys()
    held.sort()
    for pid in held:
        var sell := w.quote_player_trade("sell", pid)
        if not sell.ok or sell.limit == 0:
            events.append({"kind": "rejected_sell", "day": w.day, "city": city, "pid": pid,
                "reason": sell.get("reason", sell.get("error", "")),
                "acceptance": sell.get("acceptance"), "cash_limit": sell.get("limit")})
            continue
        settle(w, "sell", pid, sell.limit, sell)
    var routes: Array = w.adj[city].duplicate()
    routes.sort()
    var best := {}
    var scout := {}
    var route_rejections: Array = []
    var used := w._cargo_used(w.player)
    var local: Dictionary = w.d3a_market_observation(city).rows
    for dest in routes:
        if w.cities[dest].province != "Pilton":
            continue
        var move := w.d3a_quote_move(dest)
        if not move.ok:
            route_rejections.append([dest, move.error])
            continue
        if w.day + move.days > final_day:
            continue
        var remote := w.d3a_market_observation(dest)
        var score: float = visited.get(dest, 0) + move.days * 0.01
        if scout.is_empty() or score < scout.score:
            scout = {"dest": dest, "score": score}
        if not remote.has("rows"):
            continue
        var remote_tax := w.get_trade_tax_rate(dest)
        for pid in local:
            if not remote.rows.has(pid) or w.player.cargo.has(pid):
                continue
            var buy := w.quote_player_trade("buy", pid)
            if not buy.ok or buy.limit <= 0:
                continue
            var size: int = w.products[pid].size
            var qty := mini(buy.limit, 5)
            var fare: Dictionary = {}
            while qty > 0:
                fare = w._calc_edge_travel_cost(city, dest, used + size * qty)
                if w.player.cash >= fare.total + buy.unit_price * qty:
                    break
                qty -= 1
            if qty == 0:
                continue
            var estimate: float = qty * (remote.rows[pid].bid * (1.0 - remote_tax) - buy.unit_price) - fare.total
            if estimate > 0.0 and estimate > best.get("estimate", 0.0):
                best = {"dest": dest, "pid": pid, "qty": qty, "estimate": estimate,
                    "day": w.day, "kind": "opportunity", "city": city,
                    "observed_day": remote.observed_day, "received_day": remote.received_day,
                    "source": remote.source, "bid": remote.rows[pid].bid, "ask": buy.unit_price,
                    "fare": fare.total, "arrives": w.day + move.days}
    if not best.is_empty():
        events.append(best)
        settle(w, "buy", best.pid, best.qty, w.quote_player_trade("buy", best.pid))
        travel(w, best.dest)
    elif w.day >= 127 and not scout.is_empty():
        # Revisit public markets periodically to obtain actual visit information.
        if w.day % 7 == 1 or not held.is_empty():
            travel(w, scout.dest)
    elif scout.is_empty() and not route_rejections.is_empty():
        events.append({"kind": "no_route", "day": w.day, "city": city, "reasons": route_rejections})


func settle(w: World, kind: String, pid: String, qty: int, quote: Dictionary) -> void:
    var before := w.d3a_quantities()
    var cash: float = w.player.cash
    var funds := LAND.funds(w)
    var cargo: int = w.player.cargo.get(pid, 0)
    var receipt := w.d3a_trade(kind, pid, qty, quote)
    assert(receipt.ok, str(receipt))
    var removed_cost := 0.0
    if kind == "buy":
        cost_basis[pid] = cost_basis.get(pid, 0.0) + receipt.gross
    else:
        removed_cost = cost_basis[pid] * qty / cargo
        cost_basis[pid] -= removed_cost
        if not w.player.cargo.has(pid):
            cost_basis.erase(pid)
    assert(LAND.same_mass(before, w.d3a_quantities()))
    events.append({"kind": kind, "day": w.day, "city": w.player.city, "pid": pid,
        "qty": qty, "cash_before": cash, "cash_after": w.player.cash, "cargo_before": cargo,
        "cargo_after": w.player.cargo.get(pid, 0), "market_before": quote.qty_market,
        "market_after": w.stock[w.player.city][pid].qty, "receipt": receipt,
        "funds_before": involved(funds, receipt.legs), "funds_after": involved(LAND.funds(w), receipt.legs),
        "unit_price": quote.unit_price, "tax_rate": quote.tax_rate, "limit": quote.limit,
        "acceptance": quote.acceptance, "confirmed": quote.confirmed, "provisional": quote.provisional,
        "basis_sold": removed_cost})


func travel(w: World, dest: String) -> void:
    var quote := w.d3a_quote_move(dest)
    var cash: float = w.player.cash
    var funds := LAND.funds(w)
    var receipt := w.d3a_depart(quote)
    assert(receipt.ok, str(receipt))
    events.append({"kind": "move", "day": w.day, "city": w.player.city, "dest": dest,
        "arrives": receipt.arrival_day, "cash_before": cash, "cash_after": w.player.cash,
        "fare": quote.need, "receipt": receipt, "cargo": w.player.cargo.duplicate(),
        "funds_before": involved(funds, receipt.legs), "funds_after": involved(LAND.funds(w), receipt.legs)})


func involved(funds: Dictionary, legs: Array) -> Dictionary:
    var result := {}
    for leg in legs:
        for index in [0, 1]:
            var label := "/".join(leg[index])
            result[label] = funds[label]
    return result
