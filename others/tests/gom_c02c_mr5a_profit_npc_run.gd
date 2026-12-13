extends "res://others/tests/gom_c02c_mr4_player_trade_run.gd"
## Replay the MR4 player unchanged. Capture both sides of the daily NPC phase.

func opening() -> Dictionary:
    var book := {}
    for key in m.morning_book.orders:
        var r: Dictionary = m.morning_book.orders[key]
        book[key] = [r.id, r.open_qty, m.morning_book.offers[key].price, r.issued]
    var stock := {}
    var snapshot: Dictionary = m.morning_stock
    for city in snapshot.stock:
        stock[city] = {}
        for p in snapshot.stock[city]:
            var row: Dictionary = snapshot.rows[city][p]
            var protection: float = snapshot.protection[city].get(p, row.protected)
            stock[city][p] = [row.free, row.assigned, protection, snapshot.stock[city][p].qty]
    return {"book": book, "stock": stock}


func actors() -> Dictionary:
    return {"fleet": w.traders, "lots": m.lots, "npc_lots": m.npc_lots, "serial": m.serial}


func digest() -> String:
    var records := [m.intel.history()]
    for npc in w.traders:
        records.append(m.npc_intel[npc.id].history())
    var state = m.core.checkpoint(w.day, w.turn, w.stock, w.price, w._market_trial_funds())
    return JSON.stringify([m.core.checkpoint_json(state), w.player, actors(), records,
        m.deferred, m.closed, m.revision], "", true, true).sha256_text()


func play():
    var args := OS.get_cmdline_user_args()
    var kind := args[0]
    var count := int(args[1])
    assert((kind in ["C", "D"] and count == 120) or (kind in ["full", "off"] and count == 8))
    mode = "A" if kind == "C" else "B"
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "profit_v1"
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    assert(m.ready() and m.competing and OS.has_environment("XDG_DATA_HOME"))
    out = FileAccess.open(args[2], FileAccess.WRITE)
    write({"schema": 2, "mode": kind, "source": args[3], "seed": 40401, "engine": Engine.get_version_info().string,
        "settings": w._market_trial_options, "meta": m.core._metadata, "initial": packed().merged(actors()),
        "digest": digest(), "geo": JSON.stringify([w.cities, w.routes, w.city_ports, w._warehouse.definitions], "", true, true).sha256_text()})
    for i in count:
        events = []
        plan = {}
        evidence = {}
        if count == 120:
            act()
        var start := Time.get_ticks_usec()
        var report: Dictionary = m.advance(kind == "full", "", true)
        var elapsed := Time.get_ticks_usec() - start
        if not report.get("ok", false):
            push_error("MR5a stopped " + m.stopped)
            quit(1)
            return
        var frame := packed().merged(actors())
        for event in m.npc_events:
            event.erase("session")
        frame.merge({"morning": opening(), "events": events, "npc": m.npc_events, "decisions": m.decisions,
            "plan": plan, "intel": evidence, "flows": report.flows, "projection": report.projection_days,
            "usec": elapsed, "digest": digest()})
        write(frame)
    write({"complete": true, "day": w.day, "rng": randi()})
    out.close()
    scene.free()
    quit()
