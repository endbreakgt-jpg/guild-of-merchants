extends "res://others/tests/gom_c02c_d3a_game_run.gd"


class DiagnosticIntel extends "res://scripts/d3a_market_intel.gd":
    func market(w, city: String) -> Dictionary:
        return _observe(w, city).merged({"status": "known", "source": "diagnostic",
            "received_day": w.day, "age": 0})


var _roads := {}
var _rotation_completed := 0
var _ordinary_until := -1


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 7 and OS.has_environment("XDG_DATA_HOME"))
    assert(args[0] in ["floor_v1", "reorder_lot_v1"] and args[2] in ["idle", "diagnostic", "procurement", "mixed", "rotation"])
    assert(args[3] in ["off", "core"] and args[4] in ["quiet", "browse"])
    assert(args[2] != "diagnostic" or args[4] == "quiet")
    assert(args[6].length() == 40 and args[6].is_valid_hex_number(false))
    var count := int(args[1])
    assert(count >= 1 and count <= 360)
    var scene = SANDBOX.instantiate()
    scene.order_policy = args[0]
    scene.contract_mode = "off" if args[2] == "diagnostic" else "procurement_v1"
    root.add_child(scene)
    var w: World = scene.world
    assert(w != null, scene.startup_error)
    if args[2] == "diagnostic":
        # Developer-only market intelligence must never reach the player UI.
        scene.get_node("SandboxView").free()
        w._d3a_intel = DiagnosticIntel.new()
    for city in w.cities:
        _roads[city] = w._orders._travel_days(w, city)
    var output := FileAccess.open(args[5], FileAccess.WRITE)
    assert(output != null)
    var sizes := {}
    for pid in w.products:
        sizes[pid] = w.products[pid].size
    write(output, {"schema": 1, "scope": "d3b1", "source_sha": args[6], "engine": Engine.get_version_info().string,
        "geography_sha256": digest([w.cities, w.routes, w.city_ports, w._warehouse.definitions]),
        "master_sha256": digest([w.products, w.get_market_trial_nominal(), w.get_market_trial_price_parameters()]),
        "days": count, "seed": 40401, "settings": w._market_trial_options, "contract_mode": scene.contract_mode,
        "run": args[2], "level": args[3], "browsing": args[4], "position": w.player.city, "cap": w.player.cap, "sizes": sizes,
        "initial": w.make_market_trial_checkpoint(), "mass": w.d3a_quantities(), "funds": LAND.funds(w)})
    var started := Time.get_ticks_usec()
    for offset in range(count):
        var action_day := w.day
        events.clear()
        if args[4] == "browse" and not w.player.enroute:
            var ui = scene.get_node("SandboxView")
            ui._toggle_contracts()
            ui._toggle_contracts()
        var board_visible: bool = not w.player.enroute
        var advertised := w.d3b_contract_board()
        if not w.player.enroute and args[2] != "idle":
            if args[2] == "diagnostic":
                act(w, START + count)
            elif args[2] == "rotation" and ordinary_window(w):
                act(w, START + count)
            elif not contract_act(w, advertised, START + count) and args[2] in ["mixed", "rotation"]:
                act(w, START + count)
        var after_actions := LAND.funds(w)
        var step: Dictionary = w.d3a_step_day(args[3]) if args[4] == "quiet" else advance_by_turn(w, args[3])
        assert(step.ok, "Day %d %s" % [action_day + 1, step])
        var contract_events := []
        if w._player_contracts != null:
            # Posts and terminal events from this day's close; accept/cancel actions from its opening.
            for e in w._player_contracts.events:
                if (e.day == action_day + 1 and e.event not in ["accept", "cancel"]) \
                        or (e.day == action_day and e.event in ["accept", "cancel"]):
                    contract_events.append(e.duplicate(true))
                    if e.event == "deliver":
                        var transfer: Dictionary = e.transfer
                        var held: int = transfer.qty + int(w.player.cargo.get(transfer.pid, 0))
                        e = contract_events[-1]
                        var basis: float = cost_basis.get(transfer.pid, 0.0) * transfer.qty / held
                        cost_basis[transfer.pid] = cost_basis.get(transfer.pid, 0.0) - basis
                        if not w.player.cargo.has(transfer.pid):
                            cost_basis.erase(transfer.pid)
                        e["basis_delivered"] = basis
        var checkpoint := w.make_market_trial_checkpoint()
        var full := w.d3b_contract_checkpoint()
        write(output, {"day": w.day, "position": w.player.city, "destination": w.player.dest,
            "arrived": w.player.last_arrival_day == w.day, "cash": w.player.cash, "cargo": w.player.cargo,
            "funds": LAND.funds(w), "pre_auto_funds": step.funds, "after_actions_funds": after_actions,
            "mass": w.d3a_quantities(), "flows": compact_flows(step.get("core", {}).get("flows", {})),
            "digest": digest(checkpoint), "core_digest": digest(checkpoint.core),
            "contract_digest": digest(full), "origins": full.get("contracts", {}).get("origins", {}),
            "credit": w.rep_by_province, "actions": events, "contracts": contract_events,
            "board_count": advertised.size(), "board_visible": board_visible})
    write(output, {"final": w.make_market_trial_checkpoint(), "rng": randi(),
        "cost_basis": cost_basis, "contract_final_digest": digest(w.d3b_contract_checkpoint()),
        "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    output.close()
    scene.free()
    print("D-3b-1 complete ", args)
    quit()


func ordinary_window(w: World) -> bool:
    if w.day <= _ordinary_until:
        return true
    var completed := 0
    for entry in w.d3b_contract_history():
        if entry.status == "ACTIVE":
            return false
        completed += int(entry.status == "DONE")
    if completed < _rotation_completed + 4:
        return false
    _rotation_completed = completed
    _ordinary_until = w.day + 6
    return true


func contract_act(w: World, board: Array, final_day: int) -> bool:
    var active: Dictionary = {}
    for entry in w.d3b_contract_history():
        if entry.status == "ACTIVE":
            active = entry
            break
    if not active.is_empty():
        pursue(w, active, final_day)
        return true
    var best := {}
    for entry in board:
        var quote := w.d3b_contract_quote(entry.id)
        if not quote.ok:
            continue
        var plan := procurement_plan(w, entry, final_day)
        if not plan.is_empty() and plan.margin > best.get("margin", 0.0):
            best = plan.merged({"entry": entry, "quote": quote})
    if not best.is_empty():
        var funds := LAND.funds(w)
        var result := w.d3b_contract_accept(best.entry.id, best.quote)
        if result.ok:
            var entry: Dictionary = best.entry
            entry.eligible_qty = entry.get("eligible_qty", 0)
            events.append({"kind": "contract_plan", "id": entry.id, "city": w.player.city, "source": best.source,
                "expected_margin": best.margin, "observed_day": best.observed_day, "day": w.day,
                "funds_before": funds, "funds_after": LAND.funds(w)})
            pursue(w, entry, final_day)
            return true
    return false


func procurement_plan(w: World, entry: Dictionary, final_day: int) -> Dictionary:
    var p: Dictionary = entry.payload
    var city: String = w.player.city
    var needed := maxi(0, p.qty - int(entry.get("eligible_qty", 0)))
    var used := w._cargo_used(w.player)
    if used + needed * p.size > w.player.cap:
        return {}
    var best := {}
    if needed == 0:
        var direct := route(w, city, p.dst, used)
        if direct.get("hop", "") != "" and w.day + direct.days <= mini(entry.deadline, final_day) and w.player.cash >= direct.cost:
            return {"source": "", "margin": entry.reward.net - direct.cost, "observed_day": w.day}
        return {}
    for source in w.cities:
        if source == p.dst or w.get_city_province_id(source) != w.get_city_province_id(city):
            continue
        var information := w.d3a_market_observation(source)
        var good: Dictionary = information.get("rows", {}).get(p.pid, {})
        if good.get("qty", 0.0) < needed:
            continue
        if source == city:
            var quote := w.quote_player_trade("buy", p.pid)
            if not quote.ok or quote.limit < needed:
                continue
        var outward := route(w, city, source, used)
        var inbound := route(w, source, p.dst, used + needed * p.size)
        if outward.is_empty() or inbound.is_empty() or w.day + outward.days + inbound.days > mini(entry.deadline, final_day):
            continue
        var total: float = outward.cost + needed * good.ask + inbound.cost
        var margin: float = entry.reward.net - total
        if w.player.cash >= total and (best.is_empty() or margin > best.margin):
            best = {"source": source, "margin": margin, "observed_day": information.observed_day}
    return best


func pursue(w: World, entry: Dictionary, final_day: int) -> void:
    var p: Dictionary = entry.payload
    var city: String = w.player.city
    var needed := maxi(0, p.qty - int(entry.get("eligible_qty", 0)))
    var dest: String = p.dst
    if needed > 0:
        var plan := procurement_plan(w, entry, final_day)
        if plan.is_empty():
            return
        if plan.source == city:
            var quote := w.quote_player_trade("buy", p.pid)
            if not quote.ok or quote.limit < needed:
                return
            settle(w, "buy", p.pid, needed, quote)
        else:
            dest = plan.source
    var path := route(w, city, dest, w._cargo_used(w.player))
    if path.get("hop", "") != "" and w.day + path.days <= mini(entry.deadline, final_day):
        if w.d3a_quote_move(path.hop).ok:
            travel(w, path.hop)


func route(w: World, from: String, dest: String, cap: int) -> Dictionary:
    if not _roads[from].has(dest):
        return {}
    var city := from
    var cost := 0.0
    var first := ""
    while city != dest:
        var neighbors: Array = w.adj[city].duplicate()
        neighbors.sort()
        for neighbor in neighbors:
            var leg := w._calc_edge_travel_cost(city, neighbor, cap)
            if _roads[neighbor].get(dest, 100000) + leg.days != _roads[city][dest]:
                continue
            if first.is_empty():
                first = neighbor
            cost += leg.total
            city = neighbor
            break
    return {"hop": first, "cost": cost, "days": _roads[from][dest]}
