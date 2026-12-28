extends RefCounted
## Session for the dedicated MR4 owner. World remains the physical ledger.
const Finance = preload("res://scripts/finance_system.gd")
const Roads = preload("res://scripts/regional_price_routes.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")
var w: World
var core
var roads := Roads.new()
var lots := {}
var revision := 0
var intel := preload("res://scripts/mr4_intel.gd").new()
var busy := false
var stopped := ""
var log_rows := []
var opening_sources := {}
var opening_keys := {}
var deferred := {}
var closed := {}
var plan_day := -1
var _day_inputs := {}
const HOMES := {"NPC02": "RE0002", "NPC04": "RE0010", "NPC06": "RE0017"}
const Carrier = preload("res://scripts/mr5b_policy.gd")
var background
var relay
var _profit := "off"
var profit_mode: String:
    get:
        return _profit
var _auto_enabled := false
var auto_enabled: bool:
    get:
        return _auto_enabled
var _npc_phase := false
var _turns := {}
var _auto_candidate := {}
var _auto_serial := -1
const RelayPolicy = preload("res://scripts/mr5b_relay_policy.gd")


func try_auto(id: String, entry: Dictionary, fault: String) -> bool:
    if not auto_turn(id):
        return false
    var started := Time.get_ticks_usec()
    _auto_serial = serial
    var data := RelayPolicy.payload(self,id)
    var selection := RelayPolicy.choose(data)
    var detail := {"counts":selection.counts,"candidates":selection.candidates.size(),
        "attempts":0,"usec_search":Time.get_ticks_usec()-started,"rejected":{}}
    entry["relay"] = detail
    if _auto_serial != serial:
        return false
    started = Time.get_ticks_usec()
    for candidate in selection.candidates:
        _auto_candidate = candidate
        var result: Dictionary = relay.try_candidate(self,candidate,fault)
        _auto_candidate = {}
        detail.attempts += 1
        if result.ok:
            _auto_serial = -1
            detail["accepted"] = result
            detail["usec_quote"] = Time.get_ticks_usec()-started
            entry.reason = "relay_accepted"
            return true
        RelayPolicy.count(detail.rejected,result.reason)
        if result.get("fatal",false):
            _auto_serial = -1
            return false
    _auto_serial = -1
    detail["usec_quote"] = Time.get_ticks_usec()-started
    return true



func auto_turn(id: String) -> bool:
    return auto_enabled and _npc_phase and active_id == id and areas.has(id) and ready() \
        and _turns.get(id) == "active" and dispatch.last_move.get(id) != w.day


func auto_partner(id: String) -> bool:
    if not auto_enabled or not _npc_phase or not areas.has(id) or id == active_id or _turns.has(id) \
            or dispatch.last_move.get(id) == w.day or dispatch.inquiries.get(id) == w.day:
        return false
    var a := _actor(id)
    return not a.is_empty() and not a.enroute and a.cargo.is_empty() and relay.assignment(id).is_empty()

var dispatch := preload("res://scripts/mr5b_dispatch.gd").new()
var areas := {}
var homes := HOMES.duplicate()
var competing := false
const Policy = preload("res://scripts/mr5a_profit.gd")
var decisions := []
var morning_book := {}
var morning_stock := {}
var npc_intel := {}
var npc_lots := {}
var npc_events := []
var active_id := ""
var serial := 0


func _actor(id: String) -> Dictionary:
    if id == "YOU":
        return w.player
    if areas.has(id):
        for npc in w.traders:
            if npc.id == id:
                return npc
    if competing and id in HOMES:
        for npc in w.traders:
            if npc.id == id and w.cities.has(npc.city) and w.cities[npc.city].province == w.cities[HOMES[id]].province:
                return npc
    return {}


func _authorized(id: String) -> bool:
    return not areas.has(id) and ready() and (id == "YOU" if active_id.is_empty() else id == active_id) and not _actor(id).is_empty()



const SHOCK = {"mode":"rt01_v1", "edge":"RT01", "start":134, "end":144}
var _shock_enabled := false
var closed_edges := []
var _adj := {}


func neighbors(city: String) -> Array:
    return _adj.get(city, [])


func closure_for(day: int) -> Array:
    if _shock_enabled and day >= SHOCK.start and day < SHOCK.end:
        return [SHOCK.edge]
    return []


var placement := {}
var position_mode := "off"
var position_observe := true
var goods_selection := "goods8"
var goods_csv_path := ""
var goods_csv_sha256 := ""
var goods_ids: Array[String] = []
var road_level_mode := "city_rank"
var road_levels_csv_path := ""
var road_levels_csv_sha256 := ""
var road_levels := {}


func start(world: World, factor := 2, shock := false, ale := false, relay_mode := false, auto_mode := false, profit := "off", position := "off", freight := "legacy", goods_mode := "goods8", road_mode := "city_rank") -> bool:
    if w != null or world._mr4_owner == null or world.get_parent() != world._mr4_owner \
            or not world._mr4_scene(world._mr4_owner) or world._market_trial == null:
        return false
    if world._mr4_owner.market != self or not world._mr4_owner.competition in ["off", "profit_v1", "carrier_v1"]:
        return false
    w = world
    if shock and (factor != 1 or w._mr4_owner.competition != "carrier_v1" or w._mr4_owner.background != "background_v1"):
        return false
    if ale and (shock or factor != 1 or w._mr4_owner.competition != "carrier_v1" or w._mr4_owner.background != "background_v1"):
        return false
    if auto_mode and not relay_mode:
        return false
    if not profit in ["off","guard_v1","floor_v1"] or (profit!="off" and not auto_mode):
        return false
    if not position in ["off", "reposition_v1", "placement_v1", "both_v1"]:
        return false
    if position != "off" and (profit != "guard_v1" or factor != 1 or w._mr4_owner.background != "background_v1"):
        return false
    if freight != "legacy" and (not freight in ["adjacent8", "infra8"] or position != "reposition_v1" or shock or ale):
        return false
    if not goods_mode in ["goods8", "goods18"]:
        return false
    if goods_mode == "goods18" and (freight != "infra8" or w._mr4_owner.competition != "carrier_v1" or w._mr4_owner.background != "background_v1"):
        return false
    if not road_mode in ["city_rank", "road10"]:
        return false
    if road_mode == "road10" and (freight != "infra8" or goods_mode != "goods18" \
            or w._mr4_owner.competition != "carrier_v1" or w._mr4_owner.background != "background_v1"):
        return false
    position_mode = position
    _profit = profit
    _auto_enabled = auto_mode
    if relay_mode:
        if shock or ale or w._mr4_owner.competition != "carrier_v1":
            return false
        relay = preload("res://scripts/mr5b_relay.gd").new()
        if not relay.configure(w):
            return false
    _shock_enabled = shock
    _adj = w.adj
    core = w._market_trial
    if ale and not core.enable_ale_trial(w.day):
        return false
    var reader := CsvLoader.new()
    var definitions := reader.load_csv_dicts(w.data_dir + w.key_items_file)
    reader.free()
    for row in definitions:
        w.key_items[row.key_id] = row
    if w.key_items.is_empty():
        return false
    if not w.traders.is_empty():
        return false
    competing = w._mr4_owner.competition != "off"
    if w._mr4_owner.competition == "carrier_v1":
        if w._mr4_owner.background == "background_v1":
            if freight == "infra8":
                background = load("res://scripts/mr5b_infra.gd").new()
            else:
                background = preload("res://scripts/mr5bb_background.gd").new()
            if freight != "legacy":
                var infra_cfg := preload("res://scripts/mr5b_infra_config.gd")
                if goods_mode == "goods18":
                    var queue_cfg := preload("res://scripts/mr5b_infra_queue.gd")
                    var qm := queue_cfg.mode(OS.get_cmdline_user_args(), freight)
                    var pm := queue_cfg.payment_mode(OS.get_cmdline_user_args(), freight, qm)
                    if qm != "i7" or pm != "dispatch":
                        return false
                var gpath := infra_cfg.goods_path(goods_mode)
                var expected := infra_cfg.expected_ids(goods_mode)
                background.goods_filter = infra_cfg.goods(w.products, gpath, expected)
                if background.goods_filter.is_empty():
                    return false
                if goods_mode == "goods18":
                    var gsha := infra_cfg.file_sha256(gpath)
                    if gsha.is_empty():
                        return false
                    goods_selection = goods_mode
                    goods_csv_path = gpath
                    goods_csv_sha256 = gsha
                    goods_ids = expected
                if road_mode == "road10":
                    if not background.has_method("configure") or freight != "infra8" or goods_mode != "goods18":
                        return false
                    var rpath := infra_cfg.road_levels_path(road_mode)
                    var rsha := infra_cfg.file_sha256(rpath)
                    var rlevels := infra_cfg.road_levels(w.routes, rpath)
                    if rsha.is_empty() or rlevels.is_empty():
                        return false
                    road_level_mode = road_mode
                    road_levels_csv_path = rpath
                    road_levels_csv_sha256 = rsha
                    road_levels = rlevels
                    background.road_level_mode = road_mode
                    background.road_levels = rlevels
            elif road_mode == "road10":
                return false
            if not background.configure(w, factor):
                return false
        areas = Carrier.areas(w.adj)
        homes.merge(Carrier.HOMES)
        var ids := homes.keys()
        ids.sort()
        homes = {}
        for id in ids:
            homes[id] = HOMES.get(id, Carrier.HOMES.get(id))
        intel.show_issued = true
    var starts := homes.duplicate()
    if position in ["placement_v1", "both_v1"]:
        placement = preload("res://scripts/mr5b_position_start.gd").select_starts(areas, w.adj, core.get_nominal())
        starts.merge(placement.starts, true)
    if competing:
        for id in homes:
            if not areas.has(id):
                npc_lots[id] = {}
            w.traders.append({"id": id, "city": starts[id], "cash": 200.0, "cap": 30,
                "cargo": {}, "key_items": {}, "enroute": false, "dest": "",
                "arrival_day": 0, "last_arrival_day": 119})
    for npc in w.traders:
        var reader_npc := preload("res://scripts/mr4_intel.gd").new()
        reader_npc.show_issued = not areas.is_empty()
        npc_intel[npc.id] = reader_npc
        reader_npc.visit(reader_npc.context(w, npc))
    intel.visit(w)
    _freeze()
    var cfg: Dictionary = core._regional_settings
    return roads.configure(cfg.cities, cfg.roads, cfg.costs) and valid_funds(w._market_trial_funds())


func valid_funds(f: Dictionary) -> bool:
    var total: float = f.player
    if not areas.is_empty():
        total += dispatch.escrow(self)
    if not f.treasury.is_empty() or not is_finite(total) or total < 0:
        return false
    for account in [f.public, f.private]:
        if account.size() != w.cities.size():
            return false
        for city in w.cities:
            if not account.has(city) or not is_finite(account[city]) or account[city] < 0:
                return false
            total += account[city]
    if w.traders.size() != (homes.size() if competing else 0):
        return false
    for i in w.traders.size():
        var npc := w.traders[i]
        if npc.id != homes.keys()[i] or not is_finite(npc.cash) or npc.cash < 0:
            return false
        total += npc.cash
    return absf(total - (92900 + 200 * w.traders.size())) < 0.000001


func ready() -> bool:
    return is_instance_valid(w) and w._mr4_owner != null and w.get_parent() == w._mr4_owner \
        and w._mr4_owner.market == self and w._market_trial == core and w.turn == 0 \
        and w._market_trial_modes_valid() and w.day == core._purpose_book.day and stopped.is_empty() and not busy


func used(id := "YOU") -> int:
    var merchant := _actor(id)
    if merchant.is_empty():
        return -1
    var n: int = relay.load_for(id) if relay != null else 0
    for p in merchant.cargo:
        n += w.products[p].size * merchant.cargo[p]
    return n


func stamp(id := "YOU") -> Dictionary:
    var merchant := _actor(id)
    return {"actor": id, "serial": serial, "session": get_instance_id(), "day": w.day, "turn": w.turn, "revision": revision,
        "city": merchant.city, "cash": merchant.cash, "cap": merchant.cap, "used": used(id),
        "cargo": merchant.cargo.duplicate(), "enroute": merchant.enroute}


func quote(key: String, qty: Variant) -> Dictionary:
    return _quote_for("YOU", key, qty)


func _quote_for(id: String, key: String, qty: Variant) -> Dictionary:
    if not _authorized(id):
        return {}
    var merchant := _actor(id)
    if merchant.enroute or not qty is int or qty <= 0 or qty > merchant.cap:
        return {}
    var order: Dictionary = core._purpose_book.open.get(key, {})
    var offer: Dictionary = core._regional_offers.get(key, {})
    if order.is_empty() or offer.is_empty() or order.city != merchant.city or order.updated != w.day \
            or offer.order_id != order.id or offer.day != w.day or offer.quantity != order.open_qty \
            or not order.side in ["sell", "buy"] or not w.products.has(order.pid) \
            or key != Book.key(order.city, order.purpose, order.pid, order.side):
        return {}
    var c: String = order.city
    var p: String = order.pid
    var purchase: bool = order.side == "sell"
    var size: int = w.products[p].size
    var price: float = offer.price
    if price <= 0 or not is_finite(price) or size < 1:
        return {}
    var limit: int = order.open_qty
    var payer := Finance.actor(merchant, id == "YOU") if purchase else Demand.account(c, order.purpose)
    var balance: float = merchant.cash
    if purchase:
        var view := w.get_market_external_stock(c, p)
        if not view.registered or order.purpose != "free" or order.payer != Finance.private_account(c):
            return {}
        limit = mini(limit, mini(view.purchase_limit, floori(float(merchant.cap - used(id)) / size)))
    else:
        if order.payer != payer or not core._purpose.eligible(c, p, order.purpose):
            return {}
        balance = w.cities[c].funds if order.purpose == "public" else w.city_private[c]
        limit = mini(limit, merchant.cargo.get(p, 0))
    limit = mini(limit, floori(balance / price))
    var gross: float = qty * price
    var tax := 0.0 if purchase else gross * roads.sale_tax(c)
    var result := stamp(id)
    result.merge({"key": key, "id": order.id, "side": order.side, "pid": p, "purpose": order.purpose,
        "payer": payer, "balance": balance, "quantity": qty, "limit": limit, "price": price, "size": size,
        "gross": gross, "tax": tax, "remaining": order.open_qty, "registered": w.stock[c].has(p)})
    return result


func _goods(q: Dictionary) -> Dictionary:
    var id: String = q.actor
    var merchant := _actor(id)
    var c: String = q.city
    var p: String = q.pid
    var purchase: bool = q.side == "sell"
    var delta: int = q.quantity if purchase else -q.quantity
    var stock := w.stock.duplicate(true)
    var prices := w.price.duplicate(true)
    var purpose = core._purpose.fork()
    var cargo: Dictionary = merchant.cargo.duplicate()
    var origin: Dictionary = (lots if id == "YOU" else npc_lots[id]).duplicate(true)
    var consumed := []
    var legs := []
    var actor := Finance.actor(merchant, id == "YOU")
    if not q.registered:
        if purchase:
            return {}
        stock[c][p] = core._market_fields(c, p)
        stock[c][p].qty = 0.0
        prices[c][p] = core._regional_reference[c][p]
        purpose.rows[c][p] = {"free": 0.0, "assigned": {}, "last_used": {}, "protected": 0.0, "handoff": 0.0}
    var row: Dictionary = purpose.rows[c][p]
    stock[c][p].qty -= delta
    cargo[p] = cargo.get(p, 0) + delta
    if purchase:
        row.free -= delta
        origin.get_or_add(p, []).append({"city": c, "quantity": delta, "cost": q.price, "day": w.day})
        legs.append(Finance.leg(actor, Finance.private_account(c), q.gross, "mr4_purchase"))
    else:
        row.assigned[q.purpose] = row.assigned.get(q.purpose, 0.0) - delta
        var left: int = q.quantity
        while left > 0:
            if origin.get(p, []).is_empty():
                return {}
            var lot: Dictionary = origin[p][0]
            var n := mini(left, lot.quantity)
            consumed.append(lot.merged({"quantity": n}, true))
            lot.quantity -= n
            left -= n
            if lot.quantity == 0:
                origin[p].pop_front()
        if cargo[p] == 0:
            cargo.erase(p)
            origin.erase(p)
        legs.append(Finance.leg(q.payer, actor, q.gross - q.tax, "mr4_wholesale"))
        legs.append(Finance.leg(q.payer, Finance.public_account(c), q.tax, "mr4_tax"))
    var settlement := Finance._prepare_settlement(w, legs, {}, false, false, true)
    if not settlement.ok or not valid_funds(w._market_trial_funds()):
        return {}
    var quantities := {}
    for city in stock:
        quantities[city] = {}
        for pid in stock[city]:
            quantities[city][pid] = stock[city][pid].qty
    if not purpose.valid(quantities) or prices != core._regional.market_references(stock):
        return {}
    return {"stock": stock, "price": prices, "purpose": purpose, "cargo": cargo, "lots": origin,
        "writes": settlement.writes, "consumed": consumed}


func _settle(writes: Array) -> void:
    for entry in writes:
        entry[0][entry[1]] = entry[2]
    # Keep the fixed validator strict between authorized operations.
    core._fixed_funds = w._market_trial_funds().duplicate(true)


func _publish(event: Dictionary) -> void:
    serial += 1
    if event.get("actor", "YOU") != "YOU":
        npc_events.append(event.duplicate(true))
        busy = false
        return
    revision += 1
    log_rows.append(event.duplicate(true))
    if log_rows.size() > 200:
        log_rows.pop_front()
    w.world_updated.emit()
    busy = false


func trade(q: Dictionary, fault := "") -> bool:
    return _trade_for("YOU", q, fault)


func _trade_for(id: String, q: Dictionary, fault := "") -> bool:
    if not q.get("key") is String or q != _quote_for(id, q.key, q.get("quantity")) or q.quantity > q.limit:
        return false
    if not core._validate_market(w.stock, w.price, w._market_trial_funds()).ok:
        return false
    var next := _goods(q)
    if next.is_empty() or fault in ["goods", "finance", "register"]:
        return false
    if not _replan(next, q) or not fault.is_empty():
        return false
    busy = true
    if not q.registered:
        core._markets[q.city][q.pid] = core._market_fields(q.city, q.pid)
        core._registered_since.get_or_add(q.city, {})[q.pid] = w.day
    w.stock = next.stock
    w.price = next.price
    _actor(id).cargo = next.cargo
    if id == "YOU":
        lots = next.lots
    else:
        npc_lots[id] = next.lots
    core._purpose = next.purpose
    core._purpose_book = next.book
    core._regional_offers = next.offers
    core._external = next.external
    deferred = next.deferred
    closed = next.closed
    _settle(next.writes)
    _visit(id)
    _publish(q.merged({"fifo": next.consumed, "changes": next.changes, "scans": next.scans, "days": next.days}))
    return true


func _freeze() -> void:
    var o = core._purpose_orders
    opening_sources = o._roads.sources(core._purpose, o._nominal, w.products)
    opening_keys = {}
    for key in core._purpose_book.open:
        opening_keys[key] = true
    deferred = {}
    closed = {}
    _day_inputs = {}
    plan_day = w.day


# Only nominal calendar entries are read from demand by LocalSupply.configure.
# Actual processing quantities are always recomputed after physical protection.
func _inputs(purpose, day: int) -> Dictionary:
    var o = core._purpose_orders
    var later: Dictionary = core._purpose_later_claims(core._household, core._regional_reference)
    if not later.ok:
        return {}
    var demand: Dictionary = o._demand.snapshot(day, core._production, core._household, core._services,
        core._regional_reference, purpose, o._roads.horizon)
    if not demand.ok:
        return {}
    return {"demand": demand, "claims": core._production.purpose_claims(day + 1) + later.claims,
        "floor": core._production.purpose_base_floor(day + 1)}


func _terms(inputs: Dictionary) -> void:
    var o = core._purpose_orders
    var demand: Dictionary = inputs.demand
    var terms := {}
    for c in demand.demand:
        terms[c] = {}
        for p in demand.demand[c]:
            var fresh: bool = o._demand.fresh(p)
            var src: Dictionary = o._roads.source_for(c, opening_sources.get(p, {}), w.products[p].size, fresh)
            var active := {}
            for b in demand.demand[c][p]:
                if opening_keys.has(Book.key(c, b, p, "buy")):
                    active[b] = true
            terms[c][p] = {"lead": src.lead, "kind": src.kind, "city": src.city,
                "window": o._demand.window(p), "fresh": fresh, "open": active}
    inputs["terms"] = terms
    inputs["maintenance"] = core._production.snapshot().maintenance


func _replan(next: Dictionary, q: Dictionary, all_cities := false) -> bool:
    if plan_day != w.day:
        return false
    var o = core._purpose_orders
    var day := w.day
    var purpose = next.purpose
    var inputs := _day_inputs
    if all_cities or inputs.is_empty():
        inputs = _inputs(purpose, day)
        if inputs.is_empty():
            return false
        if not all_cities:
            _day_inputs = inputs
    if not inputs.has("terms"):
        _terms(inputs)
    var affected: Array = q.get("affected", [q.city])
    var book: Dictionary = next.get("candidate_book", core._purpose_book).duplicate(true)
    var receipts := {}
    for r in book.reservations.values():
        if r.state == "reserved":
            receipts.get_or_add(r.city, {}).get_or_add(r.pid, []).append(r)
    # A booking only changes physical stock at the source, delivery only at its destination.
    for physical_city in ([""] if all_cities else q.get("physical", [q.city])):
        purpose.protect(inputs.claims, inputs.floor, false, physical_city)
        if not purpose.error.is_empty():
            return false
    var terms: Dictionary = inputs.terms
    var demand: Dictionary = inputs.demand
    var maintenance: Dictionary = inputs.maintenance
    var export_stock = purpose.fork()
    var simulations := {}
    var state: Dictionary = core._external.duplicate(true)
    for c in demand.demand:
        if not all_cities and not c in affected:
            for p in state.protection[c]:
                export_stock.rows[c][p].protected = state.protection[c][p]
            continue
        var sim := preload("res://scripts/local_supply.gd").new()
        if not sim.configure(c, core._production._model, maintenance, demand.demand[c], purpose.rows[c],
                purpose.priority, receipts.get(c, {}), day, terms[c], false):
            return false
        sim.advance(sim.horizon)
        sim.protect(export_stock.rows[c])
        simulations[c] = sim
        state.protection[c] = {}
        for p in export_stock.rows[c]:
            var amount: float = export_stock.rows[c][p].protected
            if amount > purpose.rows[c][p].protected:
                state.protection[c][p] = amount
    var adjusted: Dictionary
    if all_cities:
        adjusted = o._demand.snapshot(day, core._production, core._household, core._services,
            core._regional_reference, export_stock, o._roads.horizon)
    else:
        adjusted = o._demand.adjusted(demand.demand, core._production._model, export_stock, q.city)
    if not adjusted.ok:
        return false
    if not all_cities and affected.size() > 1:
        for c in affected:
            if c != q.city:
                adjusted.demand[c] = o._demand.adjusted(demand.demand, core._production._model, export_stock, c).demand[c]
    var offers: Dictionary = core._regional_offers.duplicate(true)
    var wishes := {}
    var days := 0
    var waiting := deferred.duplicate(true)
    for c in simulations:
        var projected: Dictionary = simulations[c].project(day, adjusted.demand[c], terms[c], purpose.rows[c])
        if projected.is_empty():
            return false
        days += simulations[c].elapsed
        waiting[c] = {}
        for p in projected:
            for b in projected[p]:
                var row: Dictionary = projected[p][b]
                wishes[Book.key(c, b, p, "buy")] = [row.qty, row.raw]
        for p in export_stock.rows[c]:
            var v: Dictionary = export_stock.view(c, p)
            wishes[Book.key(c, "free", p, "sell")] = [v.purchase_limit, v.sale_quantity]
    var changes := {}
    var history := closed.duplicate(true)
    for key in wishes:
        var n: int = wishes[key][0]
        var order: Dictionary = book.open.get(key, {})
        var left := 0
        if not order.is_empty():
            var filled: int = q.get("fills", {}).get(key, 0)
            if key == q.get("key", ""):
                filled = q.quantity
            if filled > order.open_qty:
                return false
            left = mini(order.open_qty - filled, n)
            if left < order.open_qty:
                changes[key] = [order.open_qty, filled, n, left, wishes[key][1]]
            if q.has("fills") and order.side == "buy":
                order.reserved += filled
            else:
                order.delivered += filled
            order.open_qty = left
            offers[key].quantity = left
            if left == 0:
                history[key] = order
                book.open.erase(key)
                offers.erase(key)
        if n > left:
            waiting[key.get_slice("/", 0)][key] = n - left
    for key in q.get("fills", {}):
        if not changes.has(key):
            return false
    if q.has("key") and not changes.has(q.key):
        return false
    # Reachability follows the public remainder, including closed or capped sellers.
    var final: Dictionary = o._roads.sources(export_stock, o._nominal, w.products)
    for p in final:
        for c in final[p]:
            final[p][c].units = book.open.get(Book.key(c, "free", p, "sell"), {}).get("open_qty", 0)
    for c in terms:
        state.sources[c] = {}
        for p in terms[c]:
            var t: Dictionary = terms[c][p]
            var end: Dictionary = o._roads.source_for(c, final.get(p, {}), w.products[p].size, t.fresh)
            if end.kind != t.kind or end.city != t.city:
                state.sources[c][p] = [t.kind, t.city, str(t.lead), end.kind, end.city, str(end.lead)]
    next.merge({"book": book, "offers": offers, "changes": changes, "external": state,
        "deferred": waiting, "closed": history, "scans": simulations.size(), "days": days})
    return true


func route(origin: String, dest: String, load_used: int, id := "YOU") -> Dictionary:
    var merchant := _actor(id)
    if merchant.is_empty() or not w.cities.has(dest) or not w.cities.has(origin):
        return {}
    if areas.has(id) and not Carrier.allowed(areas[id], origin, dest):
        return {}
    if id in HOMES and (w.cities[dest].province != w.cities[HOMES[id]].province or w.cities[origin].province != w.cities[dest].province):
        return {}
    if load_used < 0 or load_used > merchant.cap or not dest in neighbors(origin):
        return {}
    var factors := roads.tax_privileges(w.key_items, merchant.key_items)
    for road in w.routes:
        if (road.from == origin and road.to == dest) or (road.to == origin and road.from == dest):
            var fees := roads.edge_cost(road.route_id, origin, load_used, factors.get(dest, 1.0))
            if not fees.is_empty():
                fees["edge"] = road.route_id
                return fees
    return {}


func move_quote(dest: String) -> Dictionary:
    return _move_for("YOU", dest)


func _move_for(id: String, dest: String) -> Dictionary:
    if not _authorized(id):
        return {}
    var merchant := _actor(id)
    if merchant.enroute:
        return {}
    var fees := route(merchant.city, dest, used(id), id)
    if fees.is_empty():
        return {}
    return fees.merged(stamp(id))


func depart(q: Dictionary, fault := "") -> bool:
    return _depart_for("YOU", q, fault)


func _depart_for(id: String, q: Dictionary, fault := "") -> bool:
    if not q.get("dest") is String or q != _move_for(id, q.dest):
        return false
    var merchant := _actor(id)
    if q.total > merchant.cash:
        return false
    var actor := Finance.actor(merchant, id == "YOU")
    var legs := [Finance.leg(actor, Finance.private_account(q.dest), q.travel, "mr4_travel"),
        Finance.leg(actor, Finance.public_account(q.dest), q.tax + q.toll, "mr4_road")]
    var prepared := Finance._prepare_settlement(w, legs, {}, false, false, true)
    if not prepared.ok or not fault.is_empty() or not valid_funds(w._market_trial_funds()):
        return false
    busy = true
    _settle(prepared.writes)
    _visit(id)
    merchant.enroute = true
    merchant.dest = q.dest
    merchant.arrival_day = w.day + q.days
    _publish(q)
    return true


func advance(detail := false, fault := "", audit := false, relay_holds: Array = []) -> Dictionary:
    if not active_id.is_empty() or not ready():
        return {}
    if not valid_funds(w._market_trial_funds()):
        if not areas.is_empty():
            stopped = "入荷台帳・残高異常"
            _day_inputs = {}
        return {}
    busy = true
    if background != null and not background.process(self, false):
        stopped = "基礎物流出荷停止"
        busy = false
        return {}
    var core_fault := "" if competing and fault == "npc" else fault
    var prepared_inputs := {}
    var revision: Variant = null
    var next_roads := roads
    var next_adj := _adj
    var target := closure_for(w.day + 1)
    if target != closed_edges:
        revision = target
        var cfg: Dictionary = core._regional_settings
        next_roads = Roads.new()
        if not next_roads.configure(cfg.cities, cfg.roads, cfg.costs, target):
            stopped = "街道更新失敗"
            busy = false
            return {}
        next_adj = w.adj.duplicate(true)
        for road in cfg.roads:
            if road.route_id in target:
                next_adj[road.from].erase(road.to)
                next_adj[road.to].erase(road.from)
    var next: Dictionary = core.prepare(w.day + 1, w.stock, w.price, w._market_trial_funds(),
        {}, detail, core_fault, revision, audit, prepared_inputs, _shock_enabled)
    if not next.ok or not core_fault.is_empty():
        _day_inputs = {}
        stopped = next.get("error", "commit failed")
        busy = false
        return {}
    w._adopt_market_day(next)
    if revision != null:
        roads = next_roads
        _adj = next_adj
        closed_edges = target
        background.closed_edges = target
    _freeze()
    _day_inputs = prepared_inputs
    var arrived := _arrive(w.player)
    if not areas.is_empty():
        if background != null and not background.process(self, true):
            stopped = "基礎物流到着停止"
            busy = false
            return {}
        dispatch.arrivals = []
        if relay != null and not relay.process(self,relay_holds):
            stopped = "中継処理停止 Day %d" % w.day
            busy = false
            return {}
        if audit:
            next.report["before_delivery"] = {}
            for key in core._purpose_book.open:
                var order: Dictionary = core._purpose_book.open[key]
                next.report.before_delivery[key] = [order.id, order.open_qty, core._regional_offers[key].price, order.issued]
        for npc in w.traders:
            if areas.has(npc.id) and npc.enroute and npc.arrival_day == w.day and (relay == null or relay.assignment(npc.id).is_empty()):
                if not dispatch.deliver(self, npc):
                    stopped = "納品停止 Day %d %s" % [w.day, npc.id]
                    busy = false
                    return {}
    intel.completed_day(w)
    if competing:
        if audit:
            # Same-day trades replace these objects, leaving a read-only opening.
            morning_book = {"orders": core._purpose_book.open, "offers": core._regional_offers}
            morning_stock = {"stock": w.stock, "rows": core._purpose.rows, "protection": core._external.protection}
        if not _morning(fault):
            return {}
    intel.visit(w)
    if arrived:
        w.player_arrived.emit(w.player.city)
    _publish({"day": w.day, "arrived": arrived})
    return next.report


func _visit(id: String) -> void:
    if id == "YOU":
        intel.visit(w)
    else:
        var reader = npc_intel[id]
        reader.visit(reader.context(w, _actor(id)))


func _payload(id: String) -> Dictionary:
    var actor := _actor(id)
    if actor.is_empty() or not npc_intel.has(id) or actor.enroute:
        return {}
    var reader = npc_intel[id]
    var local: Dictionary = reader.known(w, actor, actor.city)
    var neighbors := {}
    var sizes := {}
    for row in local.rows.values():
        sizes[row.pid] = w.products[row.pid].size
    for dest in neighbors(actor.city):
        var fees := route(actor.city, dest, 0, id)
        if fees.is_empty():
            continue
        var known: Dictionary = reader.known(w, actor, dest)
        known["tax"] = roads.sale_tax(dest)
        known["days"] = fees.days
        known["back"] = route(dest, actor.city, 0, id).total
        known["fares"] = []
        for load_used in range(actor.cap + 1):
            known.fares.append(route(actor.city, dest, load_used, id).total)
        neighbors[dest] = known
    return {"day": w.day, "city": actor.city, "cash": actor.cash, "cap": actor.cap,
        "cargo": actor.cargo.duplicate(), "used": used(id), "sizes": sizes,
        "local": local.rows, "neighbors": neighbors}


func _arrive(actor: Dictionary) -> bool:
    if not actor.enroute or actor.arrival_day != w.day:
        return false
    actor.city = actor.dest
    actor.enroute = false
    actor.dest = ""
    actor.arrival_day = 0
    actor.last_arrival_day = w.day
    return true


func _execute_order(id: String, q: Dictionary) -> bool:
    var start_time := Time.get_ticks_usec()
    if not _trade_for(id, q):
        return false
    var event: Dictionary = npc_events.back()
    event.usec = Time.get_ticks_usec() - start_time
    var view := w.get_market_external_stock(q.city, q.pid)
    event.after = [view.free, view.assigned.duplicate(), view.purchase_limit]
    return true


func _act(id: String, log_entry: Dictionary) -> bool:
    var npc := _actor(id)
    if npc.is_empty():
        return false
    if npc.enroute:
        log_entry.reason = "transit"
        return npc.arrival_day > w.day
    _visit(id)
    var report: Dictionary = npc_intel[id].known(w, npc, npc.city)
    for i in 6:
        if npc.cargo.is_empty():
            break
        var sold := false
        for key in Policy.sales({"local": report.rows, "cargo": npc.cargo}):
            var q := _quote_for(id, key, 1)
            if q.is_empty():
                return false
            if q.limit == 0:
                log_entry.rejected.append([key, "payer"])
                continue
            if q.limit < npc.cargo[q.pid]:
                log_entry.reduced.append([key, npc.cargo[q.pid], q.limit])
            if not _execute_order(id, _quote_for(id, key, q.limit)):
                return false
            sold = true
            report = npc_intel[id].known(w, npc, npc.city)
            break
        if not sold:
            log_entry.no_buyer = true
            break
    var data := _payload(id)
    var plan := Policy.choose(data)
    log_entry.reason = plan.reason
    log_entry.plan = plan
    for dest in data.neighbors:
        var note: Dictionary = data.neighbors[dest]
        log_entry.intel[dest] = [note.source, note.observed, note.received]
    if not plan.has("dest"):
        return true
    for item in plan.cart:
        var q := _quote_for(id, item.key, item.count)
        if q.is_empty() or q.limit == 0:
            log_entry.rejected.append([item.key, "unavailable"])
            continue
        if q.limit < item.count:
            log_entry.reduced.append([item.key, item.count, q.limit])
            q = _quote_for(id, item.key, q.limit)
        if not _execute_order(id, q):
            return false
    var move := _move_for(id, plan.dest)
    if move.is_empty():
        return false
    if move.total > npc.cash:
        log_entry.reason = "departure_denied"
        return true
    return _depart_for(id, move)


func _morning(fault: String) -> bool:
    npc_events = []
    decisions = []
    for npc in w.traders:
        if not areas.has(npc.id):
            _arrive(npc)
        var reader = npc_intel[npc.id]
        reader.completed_day(reader.context(w, npc))
    _npc_phase = true
    _turns = {}
    for i in w.traders.size():
        active_id = w.traders[(w.day - 120 + i) % w.traders.size()].id
        _turns[active_id] = "active"
        var entry := {"actor": active_id, "intel": {}, "rejected": [], "reduced": [], "no_buyer": false}
        var start_time := Time.get_ticks_usec()
        busy = false
        var ok := true
        if relay != null and not relay.assignment(active_id).is_empty():
            entry.reason = "relay"
        else:
            ok = dispatch.act(self, active_id, entry) if areas.has(active_id) else _act(active_id, entry)
        busy = true
        entry.usec = Time.get_ticks_usec() - start_time
        decisions.append(entry)
        _turns[active_id] = entry.get("reason","unknown")
        active_id = ""
        if not ok or fault == "npc" or not valid_funds(w._market_trial_funds()):
            _day_inputs = {}
            _npc_phase = false
            stopped = "NPC処理停止 Day %d %s" % [w.day, entry.actor]
            busy = false
            return false
    _npc_phase = false
    return true
