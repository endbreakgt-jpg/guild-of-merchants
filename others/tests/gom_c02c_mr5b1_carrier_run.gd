extends "res://others/tests/gom_c02c_mr5a_profit_npc_run.gd"
## Replay the MR4 player unchanged. Capture both sides of the daily NPC phase.

func digest() -> String:
    var d = m.dispatch
    var state := JSON.stringify([super.digest(), m.areas, d.sequence, d.visits, d.inquiries, d.fulfilled, d.last_move],
        "", true, true).sha256_text()


    if m.background != null:
        var bg = m.background
        return JSON.stringify([state, bg.roads, bg.last_day, bg.ticks, bg.cargo,
            m.core._purpose_book.next_reservation, m.core._purpose_book.reservations], "", true, true).sha256_text()
    return state


func road_state() -> Dictionary:
    var forecast = m.core._purpose_orders._roads
    var graph := {"active":m.roads._roads.keys(), "adj":{}, "distance":forecast.distances,
        "horizon":forecast.horizon, "price":m.core._regional.fingerprint(),
        "movement":m.roads.fingerprint(), "closed":m.closed_edges,
        "regional_closed":m.core._regional_history.segments.back().closed}
    for city in w.cities:
        graph.adj[city] = m.neighbors(city)
        assert(graph.adj[city].size() == forecast.adjacent[city].size())
        for dst in graph.adj[city]:
            assert(forecast.adjacent[city].has(dst))
    return graph


func play():
    var args := OS.get_cmdline_user_args()
    var kind := args[0]
    var count := int(args[1])
    var audit := not kind.begins_with("fast")
    mode = "A" if kind in ["C","fastC"] else "B"
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "carrier_v1"
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    assert(m.ready() and m.competing and OS.has_environment("XDG_DATA_HOME"))
    out = FileAccess.open(args[2], FileAccess.WRITE)
    var scale: String = "off" if m.background == null else m.background.coefficient()
    var diagnostic := args.has("--road-audit")
    var header := {"scale":scale, "scale_hash":scale.sha256_text(), "schema": 3, "mode": kind, "source": args[3], "seed": 40401, "engine": Engine.get_version_info().string,
        "settings": w._market_trial_options, "meta": m.core._metadata, "initial": packed().merged(actors()),
        "digest": digest(), "geo": JSON.stringify([w.cities, w.routes, w.city_ports, w._warehouse.definitions], "", true, true).sha256_text()}
    if diagnostic:
        header["shock"] = m.SHOCK if m._shock_enabled else {}
        header["graph"] = road_state()
        header["areas"] = m.areas
    if m.core._ale_trial:
        header["demand_shock"] = m.core.ALE
        header["opening_prices"] = m.core._regional_reference.RE0003
    write(header)
    for i in count:
        var outgoing: Array = m.closed_edges
        events = []
        plan = {}
        evidence = {}
        if kind in ["C","D","fastD","fastC"]:
            act()
        var observations := {}
        if audit:
            for item in plan.get("cart", []):
                var target: String = item.target
                observations[target] = orders_cached[plan.dest][target].duplicate(true)
        var start := Time.get_ticks_usec()
        var report: Dictionary = m.advance(kind == "full", "", audit)
        var elapsed := Time.get_ticks_usec() - start
        if not report.get("ok", false):
            push_error("MR5a stopped " + m.stopped)
            quit(1)
            return
        var frame := packed().merged(actors())
        for event in m.npc_events:
            event.erase("session")
        frame.merge({"before_delivery": report.get("before_delivery", {}), "morning": opening() if audit else {}, "arrivals": m.dispatch.arrivals, "receipts":m.core._purpose_book.reservations, "events": events, "npc": m.npc_events, "decisions": m.decisions,
            "plan": plan, "intel": evidence, "flows": report.get("flows",{}), "projection": report.get("projection_days",{}),
            "usec": elapsed, "digest": digest()})
        if m.background != null:
            frame["background"] = [m.background.shipment, m.background.arrival, m.background.cargo]
        if audit:
            frame["observed_targets"] = observations
        if diagnostic:
            var graph := road_state()
            frame["road"] = {"depart":outgoing, "graph":graph,
                "digest":JSON.stringify([header.shock, graph, frame.digest], "", true, true).sha256_text()}
            if audit:
                frame["reference"] = m.core._regional_reference
                frame["sources"] = {}
                for k in m.core._purpose_book.open:
                    var order: Dictionary = m.core._purpose_book.open[k]
                    frame.sources[k] = [order.source_kind, order.source_city, order.lead]
        if m.core._ale_trial:
            var factor: int = m.core._household.ale_factor
            frame["demand_state"] = {"factor":factor, "fingerprint":JSON.stringify(
                [m.core.ALE,w.day,factor,frame.digest],"",true,true).sha256_text()}
            if audit:
                frame["ale"] = report.ale
        write(frame)
    write({"complete": true, "day": w.day, "rng": randi()})
    out.close()
    scene.free()
    quit()
