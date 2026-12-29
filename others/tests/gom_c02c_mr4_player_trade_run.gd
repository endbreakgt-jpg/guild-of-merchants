extends SceneTree
## Restricted to adjacent Pilton roads. No access to future states.

var m
var w: World
var mode: String
var out: FileAccess
var events := []
var plan := {}
var visited := {}
var evidence := {}


func _initialize():
    call_deferred("play")


func observe(city: String) -> Dictionary:
    if city == w.player.city or mode == "B":
        return m.intel.market(w, city)
    var row: Dictionary = m.intel._observe(w, city)
    return row.merged({"age": 0, "received_day": w.day, "source": "diagnostic"})


func orders(city: String) -> Dictionary:
    var record := observe(city)
    evidence[city] = [record.get("source", "unknown"), record.get("observed_day"), record.get("received_day")]
    return record.get("rows", {})


func sell() -> void:
    for i in range(6):
        var best := {}
        for key in orders(w.player.city):
            if not key.ends_with("/buy") or not w.player.cargo.has(key.get_slice("/", 2)):
                continue
            var q: Dictionary = m.quote(key, 1)
            if q.limit and (best.is_empty() or q.price > best.price):
                best = q
        if best.is_empty():
            break
        transact(m.quote(best.key, best.limit))


func transact(q: Dictionary) -> void:
    var started := Time.get_ticks_usec()
    assert(m.trade(q))
    var event: Dictionary = m.log_rows.back().duplicate(true)
    event.erase("session")
    event["usec"] = Time.get_ticks_usec() - started
    var v := w.get_market_external_stock(q.city, q.pid)
    event["after"] = [v.free, v.assigned, v.purchase_limit]
    events.append(event)


func candidate(dest: String, local: Dictionary) -> Dictionary:
    var here: String = w.player.city
    var bids := {}
    for key in orders_cached[dest]:
        var r: Dictionary = orders_cached[dest][key]
        if r.side == "buy" and (not bids.has(r.pid) or r.price > bids[r.pid].price):
            bids[r.pid] = r.merged({"key": key})
    var list := []
    var tax: float = m.roads.sale_tax(dest)
    var gain := 0.0
    for pid in w.player.cargo:
        if bids.has(pid):
            var n := mini(w.player.cargo[pid], bids[pid].qty)
            gain += n * bids[pid].price * (1 - tax)
            bids[pid].qty -= n
    for key in local:
        var r: Dictionary = local[key]
        if r.side != "sell" or not bids.has(r.pid):
            continue
        var profit: float = bids[r.pid].price * (1 - tax) - r.price
        if profit > 0 and bids[r.pid].qty > 0:
            list.append({"key": key, "target": bids[r.pid].key, "profit": profit,
                "unit": profit / w.products[r.pid].size, "price": r.price, "bid": bids[r.pid].price,
                "max": mini(r.qty, bids[r.pid].qty), "size": w.products[r.pid].size})
    list.sort_custom(func(a,b): return a.unit > b.unit or (a.unit == b.unit and a.key < b.key))
    var used: int = m.used()
    var cash: float = w.player.cash
    var cart := []
    var back: float = m.route(dest, here, 0).total
    for item in list:
        var n := mini(item.max, floori(float(w.player.cap - used) / item.size))
        while n > 0 and cash < item.price * n + m.route(here, dest, used + item.size * n).total + back:
            n -= 1
        if n > 0:
            used += item.size * n
            cash -= item.price * n
            gain += item.profit * n
            cart.append(item.merged({"count": n}))
            if cart.size() == 3:
                break
    var costs: Dictionary = m.route(here, dest, used)
    return {"dest": dest, "cart": cart, "score": (gain - costs.total - back) / (2 * costs.days),
        "arrival": w.day + costs.days, "source": evidence[dest]}


var orders_cached := {}


func act() -> void:
    if w.player.enroute:
        return
    var city: String = w.player.city
    visited[city] = w.day
    sell()
    var local := orders(city)
    var best := {}
    var explore := ""
    for dest in m.neighbors(city):
        if w.cities[dest].province != "Pilton":
            continue
        orders_cached[dest] = orders(dest)
        var choice := candidate(dest, local)
        if choice.score > 0 and (best.is_empty() or choice.score > best.score):
            best = choice
        if explore.is_empty() or visited.get(dest, 0) < visited.get(explore, 0):
            explore = dest
    if best.is_empty():
        if explore.is_empty() or w.day - visited.get(explore, 0) < 3:
            return
        best = {"dest": explore, "cart": [], "score": 0, "source": evidence[explore]}
    plan = best
    for item in best.cart:
        var q: Dictionary = m.quote(item.key, item.count)
        if not q.is_empty() and q.limit >= item.count:
            transact(q)
    var move: Dictionary = m.move_quote(best.dest)
    if not move.is_empty() and move.total <= w.player.cash:
        assert(m.depart(move))
        move.erase("session")
        events.append(move)


func packed() -> Dictionary:
    var book := {}
    for key in m.core._purpose_book.open:
        var r: Dictionary = m.core._purpose_book.open[key]
        book[key] = [r.id, r.open_qty, m.core._regional_offers[key].price, r.issued]
    var stock := {}
    for c in w.stock:
        stock[c] = {}
        for p in w.stock[c]:
            var row: Dictionary = m.core._purpose.rows[c][p]
            var external: float = m.core._external.protection[c].get(p, row.protected)
            stock[c][p] = [row.free, row.assigned, external, w.stock[c][p].qty]
    return {"day": w.day, "player": w.player, "funds": w._market_trial_funds(), "stock": stock,
        "book": book, "revision": m.revision}


func write(value: Dictionary):
    out.store_line(JSON.stringify(value, "", true, true))
    out.flush()
    assert(out.get_error() == OK)


func play():
    var args := OS.get_cmdline_user_args()
    mode = args[0]
    var count := int(args[1])
    assert(mode in ["A", "B"] and count in [8, 120] and OS.has_environment("XDG_DATA_HOME"))
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    out = FileAccess.open(args[2], FileAccess.WRITE)
    write({"mode": mode, "source": args[3], "engine": Engine.get_version_info().string, "seed": 40401, "schema": 1,
        "settings": w._market_trial_options, "meta": m.core._metadata, "initial": packed(),
        "geo": JSON.stringify([w.cities, w.routes, w.city_ports, w._warehouse.definitions], "", true, true).sha256_text()})
    for i in range(count):
        events = []
        plan = {}
        evidence = {}
        act()
        var start := Time.get_ticks_usec()
        var report: Dictionary = m.advance(false, "", true)
        var elapsed := Time.get_ticks_usec() - start
        if not report.get("ok", false):
            push_error("MR4 stopped " + m.stopped)
            quit(1)
            return
        var frame := packed()
        frame.merge({"flows": report.flows, "events": events, "plan": plan, "intel": evidence,
            "projection": report.projection_days, "usec": elapsed})
        write(frame)
    write({"complete": true, "day": w.day, "rng": randi(), "lots": m.lots, "cash": w.player.cash})
    out.close()
    scene.free()
    quit()
