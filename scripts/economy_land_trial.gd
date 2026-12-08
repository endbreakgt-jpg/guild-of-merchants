extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const Trial = preload("res://scripts/economy_market_trial.gd")
const SCHEMA := 3
const COMPARISON_SCHEMA := 4
const Comparison = preload("res://scripts/land_order_comparison.gd")
const POLICIES := ["off", "observe_v1", "direct_v1", "mixed_relay_v1"]
const COST := ["paid_v1", "legacy_exempt_v1"]
const LEVELS := ["off", "core", "detail"]

var policy: String
var cost: String
var seed_value: int
var phase := "complete"
var forecast := {}
var events: Array = []
var rejects := {}
var level := "off"
var event_day := -1
var reject_samples := 0
var block_settlement_for_fixture := false
var profile_signature := ""
var comparison: Comparison


func configure(w, opts: Dictionary) -> void:
    policy = opts.land_policy
    cost = opts.carrier_cost_policy
    seed_value = opts.land_seed
    if opts.order_quantity_policy != "floor_v1":
        comparison = Comparison.new(w, opts.order_quantity_policy, opts.arrival_policy)
    profile_signature = signature(w)


func transports() -> bool:
    return policy in ["direct_v1", "mixed_relay_v1"]


func signature(w) -> String:
    var values := [policy, cost, seed_value, w.finance_mode, w.order_mode, w.warehouse_mode,
        w.relay_mode, w.carrier_search_mode, w.carrier_efficiency_mode, w.logistics_reward_base,
        w.logistics_reward_per_cap_day, w.travel_cost_per_day, w.travel_tax_per_cap,
        w.pay_toll_on_depart, w.rank_travel_multipliers, w.trade_tax_rate, w.rank_tax_k, w.depart_same_day, w.logistics_depart_same_day,
        w.logistics_allow_empty_move, w.logistics_unlock_cross_province, w.enable_commission_logistics]
    if comparison != null:
        values.append_array([COMPARISON_SCHEMA, comparison.mode, comparison.eta_mode])
    return JSON.stringify(values, "", true, true).sha256_text()


func event(kind: String, row: Dictionary) -> void:
    if phase != "running" or level == "off":
        return
    events.append(row.duplicate(true).merged({"sequence": events.size() + 1, "type": kind, "day": event_day, "phase": "land"}))


func reject(reason: String, candidate: Dictionary = {}) -> void:
    if phase == "running" and level != "off":
        rejects[reason] = rejects.get(reason, 0) + 1
        if level == "detail" and not candidate.is_empty() and reject_samples < 128:
            reject_samples += 1
            var sample := candidate.merged({"reason": reason})
            if comparison != null:
                sample.merge({"stage": null, "actor": null, "src": null, "dst": null, "product": null,
                    "order_id": null, "job_id": null})
            event("candidate_reject", sample)


func record_allocation(job: Dictionary, buy: int, sell: int) -> void:
    event("order_allocate", {"src": job.source_city, "dst": job.destination_city, "product": job.product_id,
        "job_id": job.job_id, "buy_id": job.get("buy_order_id"), "sell_id": job.get("sell_order_id"),
        "buy_qty": buy, "sell_qty": sell})


func project(w) -> Dictionary:
    var requirements: Dictionary = w._market_trial.land_requirements(w.day, w.price)
    if not requirements.ok:
        return requirements
    var arrivals: Dictionary = w._classified_incoming_cargo()
    var result := {}
    for cid in w.cities:
        result[cid] = {}
        for pid in w.products:
            var nominal: Dictionary = requirements.nominal[cid][pid]
            var industry: Dictionary = requirements.production.get(cid, {}).get(pid, {})
            var horizon := 2 if w.products[pid].decay_review == "H" else 5
            var living: float = requirements.household.get(cid, {}).get(pid, 0.0)
            var repayment: float = requirements.deferred.get(cid, {}).get(pid, 0.0)
            var maintenance: float = requirements.maintenance.get(cid, {}).get(pid, 0.0)
            var supplement: float = industry.get("supplement_daily", 0.0)
            var service: float = maxf(0.0, nominal.b - (industry.get("maintenance_daily", 0.0) + supplement))
            var use: float = (living + nominal.i + supplement + service + nominal.p) * horizon + repayment + maintenance
            var supply: float = nominal.s * horizon
            var net := maxf(0.0, use - supply)
            var keep := maxf(nominal.target, net)
            var row := {"h": horizon, "P": use, "S": supply, "T": nominal.target, "N": net,
                "replenishment_target": maxf(0.8 * nominal.target, net), "source_protection_target": keep,
                "acceptance_target": keep, "net_requirement": net, "household_daily_average": living,
                "industry_max_input": nominal.i, "repayment": repayment, "maintenance": maintenance,
                "supplement_daily": supplement, "business_daily": service, "public_daily": nominal.p}
            _update_basis(w, cid, pid, row, arrivals)
            if not Trial.quantity_valid(use) or not Trial.quantity_valid(supply) or row.additional_need >= 9007199254740992.0 or row.exportable_surplus >= 9007199254740992.0:
                return Trial.failure("invalid land forecast: %s/%s" % [cid,pid])
            result[cid][pid] = row
    if comparison != null and not comparison.attach(w, result, arrivals):
        return Trial.failure("invalid dated order forecast")
    forecast = result
    return {"ok": true}


func basis(w, cid: String, pid: String, incoming: Dictionary) -> Dictionary:
    var row: Dictionary = forecast[cid][pid].duplicate(comparison != null)
    _update_basis(w, cid, pid, row, incoming)
    return row


func _update_basis(w, cid: String, pid: String, row: Dictionary, arrivals: Dictionary) -> void:
    var planned: Dictionary = arrivals.get(cid, {}).get(pid, {})
    var quantity: float = w.stock[cid].get(pid, {}).get("qty", 0.0)
    row.registered = w.stock[cid].has(pid)
    row.stock = quantity
    row.incoming_confirmed = planned.get("confirmed", 0)
    row.incoming_provisional = planned.get("provisional", 0)
    row.incoming_total = row.incoming_confirmed + row.incoming_provisional
    row.additional_need = maxf(0.0, row.replenishment_target - quantity - row.incoming_total)
    row.exportable_surplus = maxf(0.0, quantity - row.source_protection_target)
    row.buy_floor = floori(row.additional_need)
    row.sell_floor = floori(row.exportable_surplus)
    if row.has("comparison"):
        comparison.update(row, planned)


func acceptance(w, cid: String, pid: String) -> int:
    var row: Dictionary = forecast[cid][pid]
    var arriving: Dictionary = w._classified_incoming_cargo().get(cid, {}).get(pid, {})
    return floori(maxf(0.0, row.acceptance_target - w.stock[cid].get(pid, {}).get("qty", 0.0)
        - arriving.get("confirmed", 0) - arriving.get("provisional", 0)))


static func funds(w) -> Dictionary:
    var result := {}
    var live := Finance.snapshot(w)
    for account in live:
        result["/".join(account)] = live[account]
    return result


static func quantities(w) -> Dictionary:
    var result := {}
    for city in w.stock.values():
        for pid in city:
            result[pid] = result.get(pid, 0.0) + city[pid].qty
    for npc in w.traders:
        for pid in npc.cargo:
            result[pid] = result.get(pid, 0.0) + npc.cargo[pid]
    for entry in w._warehouse.book.entries.values():
        if entry.kind == "relay":
            result[entry.pid] = result.get(entry.pid, 0.0) + entry.qty
    return result


static func total(accounts: Dictionary) -> float:
    var result := 0.0
    for value in accounts.values():
        if not Trial.quantity_valid(value):
            return INF
        result += float(value)
    return result


static func same_mass(opening: Dictionary, closing: Dictionary) -> bool:
    for pid in opening:
        if not Trial.quantity_valid(closing.get(pid, 0.0)) or absf(opening[pid] - closing.get(pid, 0.0)) > Trial.EPSILON:
            return false
    for pid in closing:
        if not opening.has(pid) and closing[pid] > Trial.EPSILON:
            return false
    return true


func markets(w) -> Dictionary:
    var result := {}
    for cid in w.stock:
        result[cid] = {}
        for pid in w.stock[cid]:
            var info: Dictionary = w.get_market_trial_price_info(cid, pid)
            result[cid][pid] = {"qty": info.qty, "target": info.target, "mid": info.mid,
                "bid": info.bid, "ask": info.ask, "registered_day": info.registered_day}
    return result


func arrivals(w) -> Array:
    var rows := []
    for actor in w.traders:
        if not actor.enroute:
            continue
        var move: Dictionary = actor.get("carrier_job", {})
        if actor.role == "profit":
            for pid in actor.cargo:
                if actor.cargo[pid] > 0:
                    rows.append({"kind": "provisional", "actor": actor.id, "src": actor.city, "dst": actor.dest,
                        "product": pid, "qty": actor.cargo[pid], "eta": actor.arrival_day, "job_id": null})
            continue
        var jobs: Array = move.get("jobs", [move] if move.get("movement_kind") == "commission" else [])
        for job in jobs:
            var eta: int = actor.arrival_day if actor.dest == job.destination_city else -1
            rows.append({"kind": "confirmed", "actor": actor.id, "src": job.source_city, "dst": job.destination_city,
                "product": job.product_id, "qty": job.quantity, "eta": eta if eta >= 0 else null,
                "earliest_eta": actor.arrival_day if eta >= 0 else actor.arrival_day + w._route_days(actor.dest, job.destination_city),
                "job_id": job.job_id})
    for entry in w._warehouse.book.entries.values():
        if entry.kind == "relay":
            rows.append({"kind": "confirmed", "storage_id": entry.id, "src": entry.job.source_city,
                "dst": entry.job.destination_city, "product": entry.pid, "qty": entry.qty,
                "eta": null, "earliest_eta": w.day + w._route_days(entry.city, entry.job.destination_city),
                "job_id": entry.job.job_id})
    return rows


func checkpoint(w) -> Dictionary:
    var state := {"schema": SCHEMA, "phase": "complete", "land_policy": policy, "cost_policy": cost,
        "seed": seed_value, "signature": profile_signature,
        "core": w._market_trial.checkpoint(w.day, w.turn, w.stock, w.price, w._market_trial_funds()),
        "orders": w._orders.snapshot(), "forecast": forecast.duplicate(true), "actors": w.traders.duplicate(true),
        "warehouse": w._warehouse.book.duplicate(true), "next_job_id": w._next_order_job_id,
        "search": w._carrier_search.snapshot(), "waits": w._carrier_efficiency.waits.duplicate(true)}
    if comparison != null:
        state.merge({"schema": COMPARISON_SCHEMA, "order_quantity_policy": comparison.mode,
            "arrival_policy": comparison.eta_mode}, true)
    return state


func prepare_restore(w, state: Dictionary) -> Dictionary:
    var expected_schema := SCHEMA if comparison == null else COMPARISON_SCHEMA
    if state.size() != (14 if comparison == null else 16) or state.get("schema") != expected_schema or state.get("phase") != "complete" or state.get("signature") != profile_signature \
        or state.get("land_policy") != policy or state.get("cost_policy") != cost or state.get("seed") != seed_value:
        return Trial.failure("incompatible land checkpoint")
    if comparison != null and (state.get("order_quantity_policy") != comparison.mode or state.get("arrival_policy") != comparison.eta_mode):
        return Trial.failure("incompatible quantity/arrival policy")
    for key in ["core", "orders", "forecast", "warehouse", "search", "waits"]:
        if not state.get(key) is Dictionary:
            return Trial.failure("invalid land checkpoint field: " + key)
    var candidate: Dictionary = w._market_trial.prepare_restore(state.core)
    if not candidate.ok:
        return candidate
    if not _valid_state(w, state, candidate):
        return Trial.failure("invalid land checkpoint orders, forecast, cargo, accounts or travel")
    candidate["land"] = state.duplicate(true)
    return candidate


func _valid_state(w, state: Dictionary, core: Dictionary) -> bool:
    var day: int = core.day
    var book: Dictionary = state.orders
    var started: bool = day > state.core.start_day
    var master = w._master
    var validation_master := {"city_ranks": w.cities, "products": w.products}
    if not _valid_forecast(w, state.forecast, started, day):
        return false
    var dated: Dictionary = state.forecast if comparison != null else {}
    if not w.OrderSystem.valid(w.order_mode if transports() else "observe_v1", book, day, validation_master, w._save, dated):
        return false
    if book.last_day != (day if started else -1) or not w._save.integer(state.get("next_job_id"), 1):
        return false
    if not state.get("actors") is Array or state.actors.size() != w.traders.size():
        return false
    var custody := {}
    var actors := {}
    var money := _valid_city_funds(w, core.funds)
    for i in range(state.actors.size()):
        var npc: Variant = state.actors[i]
        var live: Dictionary = w.traders[i]
        if not npc is Dictionary or not _valid_actor(w, npc, live, day, core.stock, custody, state.next_job_id, book.next_id):
            return false
        actors[npc.id] = npc
        money += npc.cash
        var move: Dictionary = npc.get("carrier_job", {})
        for job in move.get("jobs", [move] if move.get("movement_kind") == "commission" else []):
            money += job.reserved_goods + job.reserved_reward
    if not w.WarehouseSystem.valid(state.warehouse, w.warehouse_mode,
        {"player": w.player, "stock": core.stock, "traders": state.actors, "day": day}, master, w._save, true):
        return false
    var recovering := {}
    var reservations := {}
    for entry in state.warehouse.entries.values():
        money += entry.held
        if entry.kind == "reservation":
            var depot_actor: Dictionary = actors.get(entry.depositor[1], {})
            var move: Dictionary = depot_actor.get("carrier_job", {})
            if not move.has("hub") or move.jobs[0].job_id != entry.relay_job_id or move.jobs[0].storage_id != entry.id \
                or move.hub != entry.city or move.jobs[0].destination_city != entry.final_city:
                return false
            reservations[entry.relay_job_id] = true
        elif entry.kind == "relay":
            if not _claim_job(entry.job, custody, state.next_job_id):
                return false
            money += entry.job.reserved_goods + entry.job.reserved_reward
        else:
            return false
        if entry.has("recovery"):
            var r: Variant = entry.recovery
            if not r is Dictionary or r.size() != 3 or not actors.has(r.get("npc")) or recovering.has(r.npc) or entry.kind != "relay":
                return false
            if actors[r.npc].role != "logistics" or actors[r.npc].id == entry.job.first_carrier \
                or not Trial.integer_valid(r.get("assigned_day"), entry.day, day) \
                or not Trial.integer_valid(r.get("progress_day"), int(r.assigned_day), day):
                return false
            recovering[r.npc] = true
    for npc in state.actors:
        var move: Dictionary = npc.get("carrier_job", {})
        if move.has("hub") and move.hub == npc.dest and not reservations.has(move.jobs[0].job_id):
            return false
    if not w.CarrierSearch.valid_state(state.search, w.carrier_search_mode, actors, recovering, master, day, w._save):
        return false
    if not w.CarrierEfficiency.valid_state(state.waits, w.carrier_efficiency_mode, actors, recovering, state.search.intents, day, w._save):
        return false
    return is_finite(money) and absf(money - (94700.0 if transports() else 92900.0)) <= Trial.EPSILON


func _valid_city_funds(w, balances: Dictionary) -> float:
    if balances.size() != 4 or not Trial.quantity_valid(balances.get("player")) or balances.player != 500.0:
        return INF
    if not balances.get("treasury") is Dictionary or not balances.treasury.is_empty():
        return INF
    var money: float = balances.player
    for field in ["private", "public"]:
        var ledger: Variant = balances.get(field)
        if not ledger is Dictionary or ledger.size() != w.cities.size():
            return INF
        for city in w.cities:
            if not Trial.quantity_valid(ledger.get(city)):
                return INF
            money += ledger[city]
    return money


func _valid_forecast(w, data: Dictionary, started: bool, day: int) -> bool:
    if not started:
        return data.is_empty()
    if data.size() != w.cities.size():
        return false
    for cid in w.cities:
        if not data.get(cid) is Dictionary or data[cid].size() != w.products.size():
            return false
        for pid in w.products:
            var row: Variant = data[cid].get(pid)
            if not row is Dictionary or not row.get("registered") is bool:
                return false
            for key in ["h", "P", "S", "T", "N", "net_requirement", "replenishment_target", "source_protection_target",
                "acceptance_target", "household_daily_average", "industry_max_input", "repayment", "maintenance",
                "supplement_daily", "business_daily", "public_daily", "stock", "incoming_confirmed", "incoming_provisional",
                "incoming_total", "additional_need", "exportable_surplus", "buy_floor", "sell_floor"]:
                if not Trial.quantity_valid(row.get(key)):
                    return false
            if row.h != (2 if w.products[pid].decay_review == "H" else 5) or row.T != w._market_trial._nominal[cid][pid].target:
                return false
            var net: float = maxf(0.0, row.P - row.S)
            if comparison != null:
                if row.N != net or row.net_requirement != net:
                    return false
                continue
            if row.has("comparison") or row.has("buy_qty"):
                return false
            if row.N != net or row.net_requirement != net or row.source_protection_target != maxf(row.T, net) \
                or row.acceptance_target != row.source_protection_target or row.replenishment_target != maxf(0.8 * row.T, net):
                return false
            if row.incoming_total != row.incoming_confirmed + row.incoming_provisional \
                or row.additional_need != maxf(0.0, row.replenishment_target - row.stock - row.incoming_total) \
                or row.exportable_surplus != maxf(0.0, row.stock - row.source_protection_target) \
                or row.buy_floor != floor(row.additional_need) or row.sell_floor != floor(row.exportable_surplus):
                return false
    if comparison != null:
        for cid in w.cities:
            for pid in w.products:
                if not comparison.valid(w, data, cid, pid, data[cid][pid], day):
                    return false
    return true


func _valid_actor(w, npc: Dictionary, live: Dictionary, day: int, stock: Dictionary,
        custody: Dictionary, next_job_id: int, next_order_id: int) -> bool:
    for field in ["id", "role", "cap", "home_province", "province_lock", "greedy", "risk", "explore"]:
        if npc.get(field) != live[field]:
            return false
    if not Trial.quantity_valid(npc.get("cash")) or not npc.get("enroute") is bool or not npc.get("cargo") is Dictionary or not stock.has(npc.get("city")):
        return false
    var used := 0
    for pid in npc.cargo:
        if not w.products.has(pid) or not Trial.integer_valid(npc.cargo[pid], 0, npc.cap):
            return false
        used += int(npc.cargo[pid]) * w.products[pid].size
    if used > npc.cap:
        return false
    var movement: Variant = npc.get("carrier_job", {})
    if not movement is Dictionary:
        return false
    if not npc.enroute:
        return movement.is_empty() and Trial.integer_valid(npc.get("arrival_day"), 0, day) and (npc.role == "profit" or used == 0)
    if not stock.has(npc.get("dest")) or not w._carrier_route_allowed(npc, npc.city, npc.dest):
        return false
    var days: int = w._route_days(npc.city, npc.dest)
    if not w._save.integer(npc.get("arrival_day"), day + 1):
        return false
    if npc.role == "profit":
        return movement.is_empty() and used > 0 and w._save.integer(npc.get("departure_day"), 0) \
            and npc.departure_day <= day and npc.arrival_day == npc.departure_day + days \
            and Trial.quantity_valid(npc.get("purchase_unit_price"))
    if not w._save.integer(movement.get("departure_day"), 0) or movement.departure_day > day \
        or npc.arrival_day != movement.departure_day + days or movement.get("arrival_day") != npc.arrival_day \
        or movement.get("source_city") != npc.city or movement.get("destination_city") != npc.dest or movement.get("days") != days:
        return false
    match movement.get("movement_kind"):
        "empty":
            return used == 0
        "mixed":
            if not w.MixedTransport.valid_movement(npc, movement, stock, w.products, w._save, true):
                return false
            for job in movement.jobs:
                if not _claim_job(job, custody, next_job_id):
                    return false
            return true
        "commission":
            return policy == "direct_v1" and _valid_direct_commission(w, npc, movement, stock, used, next_order_id) \
                and _claim_job(movement, custody, next_job_id)
    return false


func _valid_direct_commission(w, npc: Dictionary, job: Dictionary, stock: Dictionary,
        used: int, next_order_id: int) -> bool:
    # Direct escrow is keyed by actor and departure day, not a mixed movement ID.
    if job.has("movement_id") or job.has("hub") or job.has("jobs"):
        return false
    var pid: Variant = job.get("product_id")
    var qty: Variant = job.get("quantity")
    if not w.products.has(pid) or not stock[npc.city].has(pid) or not Trial.integer_valid(qty, 1, npc.cap):
        return false
    var size: int = w.products[pid].size
    if npc.cargo.get(pid) != qty or used != qty * size or job.get("capacity_used") != used \
        or not Trial.integer_valid(job.get("planned_qty"), int(qty), npc.cap / size):
        return false

    var origin: Variant = job.get("order_origin")
    if not origin in ["purchase", "sale"] or job.get("accepted_day") != job.departure_day \
        or not Trial.integer_valid(job.get("order_created_day"), 0, job.departure_day):
        return false
    var primary := "buy_order_id" if origin == "purchase" else "sell_order_id"
    if not job.has(primary):
        return false
    for field in ["buy_order_id", "sell_order_id"]:
        if job.has(field) and not Trial.integer_valid(job[field], 1, next_order_id - 1):
            return false
    if job.has("buy_order_id") and job.get("sell_order_id") == job.buy_order_id:
        return false

    var reward_city: String = npc.city if origin == "sale" else npc.dest
    if not Finance.valid_commercial_job(job) or job.goods_unit_price <= 0.0 \
        or job.get("goods_payer") != Finance.private_account(npc.dest) \
        or job.get("reward_payer") != Finance.private_account(reward_city):
        return false
    return job.reward == w.logistics_reward_base + qty * (w.logistics_reward_per_cap_day * size * job.days)


func _claim_job(job: Dictionary, custody: Dictionary, next_id: int) -> bool:
    var id: Variant = job.get("job_id")
    if not Trial.integer_valid(id, 1, next_id - 1) or custody.has(int(id)):
        return false
    custody[int(id)] = true
    return true


func restore(w, state: Dictionary) -> void:
    forecast = state.forecast
    w.traders.assign(state.actors)
    w._orders.restore(state.orders)
    w._next_order_job_id = state.next_job_id
    w._warehouse.book = state.warehouse
    w._relay_recovery = w.RelayRecovery.new()
    w._carrier_search.restore(state.search)
    w._carrier_efficiency.waits = state.waits
    phase = "complete"
    block_settlement_for_fixture = false
    events = []
    rejects = {}


static func write_json(state: Dictionary) -> String:
    return JSON.stringify(_encode(state), "", true)


static func read_json(source: String) -> Dictionary:
    var parser := JSON.new()
    if parser.parse(source) != OK:
        return {}
    var decoded: Variant = _decode(parser.data)
    return decoded if decoded is Dictionary else {}


static func _encode(value: Variant) -> Variant:
    if value is int:
        return {"$integer": str(value)}
    if value is Dictionary:
        var result := {}
        for key in value:
            result[key] = _encode(value[key])
        return result
    if value is Array:
        return value.map(_encode)
    return Trial._encode_floats(value)


static func _decode(value: Variant) -> Variant:
    if value is Dictionary:
        if value.has("$integer"):
            var digits: Variant = value["$integer"]
            return int(digits) if value.size() == 1 and digits is String and digits.is_valid_int() and str(int(digits)) == digits else null
        if value.has("$float64"):
            return Trial._decode_floats(value)
        var result := {}
        for key in value:
            result[key] = _decode(value[key])
        return result
    if value is Array:
        return value.map(_decode)
    return value
