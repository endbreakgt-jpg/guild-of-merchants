extends RefCounted

const Efficiency = preload("res://scripts/carrier_efficiency.gd")
const Finance = preload("res://scripts/finance_system.gd")
const Recirculation = preload("res://scripts/npc_recirculation.gd")

static func _quote(w, npc: Dictionary, src: String, dst: String, pid: String, physical: Dictionary,
        capacity: int, empty_days: int, budget: Dictionary, origin: String = "") -> Dictionary:
    var limit := mini(physical.quantity, floori(float(capacity) / physical.size))
    if limit < 1:
        return {}
    return w._dual_offer(npc, src, dst, pid, limit, physical.days, physical.size,
        physical.urgency, empty_days, "mixed_quote", origin, budget)

static func _charge(budget: Dictionary, offer: Dictionary) -> void:
    budget[offer.destination_city] -= offer.quoted_goods_price * offer.quantity
    var payer: String = offer.source_city if offer.order_origin == "sale" else offer.destination_city
    budget[payer] -= offer.reward

static func best(w, npc: Dictionary, src: String, incoming: Dictionary, empty_days: int, empty_cost: float = 0.0, waiting_days: int = 0) -> Dictionary:
    if w._cargo_used(npc) != 0:
        return {}
    var best_plan := {}
    var best_guarded := {}
    var old_score := -1.0
    var old_destination := ""
    var candidates := 0
    var assess: bool = w.carrier_efficiency_mode in Efficiency.PROFIT_MODES
    var guard: bool = empty_days == 0 and w.carrier_efficiency_mode in Efficiency.WAIT_MODES
    for dst in w.adj.get(src, []):
        if not w._carrier_route_allowed(npc, src, dst):
            continue
        var budget := {src:w.city_private[src], dst:w.city_private[dst]}
        var ranked: Array[Dictionary] = []
        for pid in w.products:
            var physical: Dictionary = w._commission_offer(npc, src, dst, pid, incoming, npc.cap,
                empty_days, "mixed_physical")
            if physical.is_empty():
                continue
            var initial := _quote(w, npc, src, dst, pid, physical, npc.cap, empty_days, budget)
            if not initial.is_empty():
                ranked.append({"pid":pid, "physical":physical, "score":initial.score,
                    "quantity":initial.quantity, "sequence":ranked.size()})
        ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
            if a.score == b.score:
                return a.sequence < b.sequence
            return a.score > b.score)
        var capacity: int = npc.cap
        var jobs: Array[Dictionary] = []
        var score := 0.0
        var capacity_limited := 0
        var budget_limited := 0
        for candidate in ranked:
            var quote := _quote(w, npc, src, dst, candidate.pid, candidate.physical, capacity, empty_days, budget)
            var capacity_limit := floori(float(capacity) / candidate.physical.size)
            var expected := mini(candidate.quantity, capacity_limit)
            capacity_limited += int(capacity_limit < candidate.quantity)
            budget_limited += int(quote.get("quantity", 0) < expected)
            if quote.is_empty():
                continue
            if guard:
                quote["urgency"] = candidate.physical.urgency
            capacity -= quote.quantity * candidate.physical.size
            _charge(budget, quote)
            jobs.append(quote)
            score += quote.score
        if w._trace.active and not ranked.is_empty():
            w._trace.row("mixed_plans", [w.day,npc.id,src,dst,empty_days,ranked.size(),
                jobs.size(),capacity_limited,budget_limited,score])
        if jobs.is_empty():
            continue
        if not assess and not guard:
            if score > best_plan.get("score", -1.0):
                best_plan = {"source_city":src,"destination_city":dst,"jobs":jobs,"score":score}
            continue
        var plan := {"source_city":src,"destination_city":dst,"jobs":jobs,"score":score}
        candidates += 1
        if score > old_score:
            old_score = score
            old_destination = dst
        Efficiency.evaluate(w,plan,npc.cap-capacity,empty_cost,waiting_days,guard)
        if plan.score > best_plan.get("score",-1.0):
            best_plan = plan
        if guard and not plan.efficiency.guards.is_empty() and plan.score > best_guarded.get("score",-1.0):
            best_guarded = plan
    if not best_plan.is_empty() and not best_guarded.is_empty() and best_plan.efficiency.guards.is_empty():
        best_plan["guarded_alternative"] = best_guarded
    Efficiency.log_plan(w,npc,best_plan,empty_days,candidates,old_destination)
    return best_plan

static func dispatch(w, npc: Dictionary, plan: Dictionary) -> bool:
    var src: String = npc.city
    var dst: String = plan.get("destination_city", "")
    if npc.enroute or npc.has("carrier_job") or w._cargo_used(npc) != 0 or src != plan.get("source_city"):
        return false
    var relay := plan.has("hub")
    var target: String = plan.get("hub", dst)
    if relay and (w.relay_mode == "off" or plan.get("jobs", []).size() != 1):
        return false
    if not w.cities.has(dst) or not w._carrier_route_allowed(npc, src, target) or not Finance.uses_private_finance(w.finance_mode):
        return false
    var budget := {src:w.city_private[src], dst:w.city_private[dst]}
    var capacity: int = npc.cap
    var incoming: Dictionary = w._classified_incoming_cargo()
    var days: int = maxi(1, w._route_days(src, target))
    var movement := {"movement_kind":"mixed", "movement_id":"%s@%d" % [npc.id,w.day],
        "npc_id":npc.id,"source_city":src,"destination_city":target,"days":days,
        "departure_day":w.day,"arrival_day":w.day+days,"jobs":[],"capacity_used":0}
    var reservation := {}
    var legs := []
    var contexts := []
    var allocations := []
    var priority := {}
    var seen := {}
    var next_id: int = w._next_order_job_id
    for old in plan.get("jobs", []):
        var pid: String = old.product_id
        if seen.has(pid) or not w.products.has(pid) or old.order_origin not in ["purchase","sale"]:
            return false
        seen[pid] = true
        var physical: Dictionary = w._commission_offer(npc,src,dst,pid,incoming,capacity,0,
            "mixed_physical",old.quantity)
        if physical.is_empty():
            continue
        var job := {}
        if relay:
            job = w.RelayTransport.quote(w,npc,target,dst,pid,incoming,old.quantity,old.order_origin)
        else:
            job = _quote(w,npc,src,dst,pid,physical,capacity,0,budget,old.order_origin)
        if job.is_empty() or job.origin_order_id != old.origin_order_id:
            continue
        if next_id >= 9007199254740991:
            return false
        var buy: Dictionary = w._orders.open_order(dst,pid,"buy")
        var sell: Dictionary = w._orders.open_order(src,pid,"sell")
        _charge(budget,job)
        job.merge({"movement_id":movement.movement_id,"departure_day":w.day,"accepted_day":w.day,
            "arrival_day":movement.arrival_day,"job_id":next_id,"planned_qty":old.quantity,
            "movement_kind":"commission","capacity_used":job.quantity * physical.size,
            "goods_unit_price":job.quoted_goods_price,"goods_amount":job.quoted_goods_price * job.quantity,
            "reserved_goods":0.0,"reserved_reward":0.0,"settlement_model":Finance.COMMERCIAL,
            "basic_reward":w.logistics_reward_base,
            "payer_type":"city_private","payer_id":dst,"commissioner_type":"city_private",
            "commissioner_id":src if job.order_origin == "sale" else dst})
        job.goods_payer = Finance.private_account(dst)
        job.reward_payer = Finance.private_account(job.commissioner_id)
        if not buy.is_empty():
            job.buy_order_id = buy.order_id
        if not sell.is_empty():
            job.sell_order_id = sell.order_id
        if w._trace.active and not relay:
            var guards := Efficiency.guarded_jobs(w,dst,[{"product_id":pid,"urgency":physical.urgency}])
            if not guards.is_empty():
                priority[next_id] = guards
        for key in ["origin_order_id","quoted_goods_price","score","headroom","rank"]:
            job.erase(key)
        if relay:
            reservation = w._warehouse._entry(w,target,pid,job.quantity,job.reward_payer,5)
            if reservation.is_empty():
                return false
            reservation.merge({"kind":"reservation","relay_job_id":next_id,"final_city":dst,"depositor":Finance.actor(npc),"owner":Finance.private_account(src)})
            movement.hub = target
            job.first_carrier = npc.id
            job.storage_id = reservation.id
            job.days = days
            legs.append(Finance.leg(job.reward_payer,Finance.storage_escrow(reservation),reservation.prepaid,"warehouse_prepay"))
            contexts.append([target,pid,job.quantity,Finance.storage_escrow(reservation)[1]])
        next_id += 1
        capacity -= job.capacity_used
        movement.jobs.append(job)
        allocations.append([buy.get("open_qty",0),sell.get("open_qty",0)])
        var goods := Finance.commercial_escrow(npc,job,"goods")
        var reward := Finance.commercial_escrow(npc,job,"reward")
        legs.append(Finance.leg(job.goods_payer,goods,job.goods_amount,"commission_goods_reserve"))
        legs.append(Finance.leg(job.reward_payer,reward,job.reward,"commission_reward_reserve"))
        contexts.append_array([[src,pid,job.quantity,goods[1]],[src,pid,job.quantity,reward[1]]])
    if movement.jobs.is_empty():
        return false
    movement.capacity_used = npc.cap - capacity
    movement.travel_cost = w._calc_edge_travel_cost(src,target,movement.capacity_used)
    var cash_before: float = npc.cash
    if not w._prepare_carrier_travel(npc,movement,movement.capacity_used,legs):
        return false
    while contexts.size() < legs.size():
        contexts.append([dst,"",0,movement.movement_id])
    if not w._real_settle(legs, [], {"npc_id":npc.id,"job":movement,"storage":reservation}, false, false):
        if w._trace.active:
            w._trace.mixed_movement(w,npc,movement,"reserve_failed")
        return false

    for job in movement.jobs:
        var pid: String = job.product_id
        w.stock[src][pid].qty -= job.quantity
        npc.cargo[pid] = job.quantity
        var assigned_buy: int = w._orders.allocate(dst,pid,"buy",job.quantity)
        var assigned_sell: int = w._orders.allocate(src,pid,"sell",job.quantity)
        if w._has_land_transport():
            w._land.record_allocation(job, assigned_buy, assigned_sell)
    if relay:
        w._warehouse._install(w,reservation)
    w._next_order_job_id = next_id
    w._start_carrier_leg(npc,movement)
    if w._trace.active:
        w._trace.finance.record(w,w._trace,legs,[],[],contexts)
        w._record_carrier_travel(npc,movement,cash_before)
        w._trace.mixed_movement(w,npc,movement,"depart")
        if relay:
            w._trace.relay_custody(w,movement.jobs[0],"reserve",npc.id,reservation.id)
        for i in range(movement.jobs.size()):
            var job: Dictionary = movement.jobs[i]
            w._trace.ledger.at_mid(w,src,job.product_id,"commission_dispatch_value",job.quantity)
            w._trace.mixed_freight(w,npc,job,"accepted",allocations[i])
            if priority.has(job.job_id):
                w._trace.row("carrier_efficiency_priority",[w.day,npc.id,job.job_id,src,dst,
                    job.product_id,job.quantity,job.capacity_used,"|".join(priority[job.job_id])])
        w._trace.row("mixed_rechecks",[w.day,npc.id,src,dst,plan.jobs.size(),movement.jobs.size()])
    for job in movement.jobs:
        w._update_price_for(src,job.product_id)
    return true

static func arrive(w, npc: Dictionary, movement: Dictionary) -> bool:
    if w.day < movement.arrival_day or not Finance.uses_private_finance(w.finance_mode):
        return false
    if not valid_movement(npc,movement,w.stock,w.products,w._save,w._has_land_transport()):
        return false
    var src: String = movement.source_city
    var dst: String = movement.destination_city
    if not dst in w.adj.get(src,[]) or movement.days != maxi(1,w._route_days(src,dst)):
        return false
    if movement.has("hub") and dst == movement.hub:
        return w.RelayTransport.unload(w,npc,movement)
    var legs := []
    var contexts := []
    if w._has_land_transport():
        for job in movement.jobs:
            if not w._land_can_receive(dst, job.product_id, job.quantity):
                return false
    for job in movement.jobs:
        var goods := Finance.commercial_escrow(npc,job,"goods")
        var reward := Finance.commercial_escrow(npc,job,"reward")
        legs.append(Finance.leg(goods,Finance.private_account(job.source_city),job.reserved_goods,"commission_goods_pay"))
        legs.append(Finance.leg(reward,Finance.actor(npc),job.reserved_reward,"commission_reward_pay"))
        contexts.append_array([[dst,job.product_id,job.quantity,goods[1]],[dst,job.product_id,job.quantity,reward[1]]])
    if not w._real_settle(legs,[],{},false,false):
        if w._trace.active:
            w._trace.mixed_movement(w,npc,movement,"delivery_failed")
        return false

    var nets := []
    for job in movement.jobs:
        var pid: String = job.product_id
        var before: float = w.stock[dst].get(pid, {}).get("qty", 0.0)
        if w._trace.active:
            w._trace.ledger.at_mid(w,dst,pid,"commission_delivery_value",job.quantity)
        w._add_stock_inflow(dst,pid,job.quantity)
        nets.append(w.stock[dst][pid].qty - before)
        npc.cargo[pid] = 0
        w._update_price_for(dst,pid)
    npc.city = dst
    npc.enroute = false
    npc.erase("carrier_job")
    if w._trace.active:
        w._trace.finance.record(w,w._trace,legs,[],[],contexts)
        w._trace.mixed_movement(w,npc,movement,"arrive")
        for i in range(movement.jobs.size()):
            w._trace.mixed_freight(w,npc,movement.jobs[i],"delivered",[],nets[i])
        if movement.has("hub"):
            w._trace.relay_custody(w,movement.jobs[0],"deliver",npc.id,movement.jobs[0].storage_id)
    return true

static func valid_movement(npc: Dictionary, movement: Dictionary, stock: Dictionary,
        products: Dictionary, check, allow_unregistered: bool = false) -> bool:
    if not npc.enroute or movement.get("movement_kind") != "mixed" or movement.get("npc_id") != npc.id:
        return false
    if movement.get("source_city") != npc.city or movement.get("destination_city") != npc.dest:
        return false
    if not check.integer(movement.get("departure_day"),0) or not check.integer(movement.get("days"),1):
        return false
    if movement.get("arrival_day") != npc.arrival_day or movement.departure_day + movement.days != npc.arrival_day:
        return false
    if not movement.get("jobs") is Array or movement.jobs.is_empty():
        return false
    var expected_id := "%s@%d" % [npc.id,movement.departure_day]
    var first: Variant = movement.jobs[0]
    if first is Dictionary and first.get("relayed") == true:
        if movement.jobs.size() != 1 or not check.integer(first.get("job_id"),1):
            return false
        expected_id = "relay:%d:%d" % [first.job_id,movement.departure_day]
    if movement.get("movement_id") != expected_id:
        return false
    var cost: Variant = movement.get("travel_cost")
    if not cost is Dictionary:
        return false
    for field in ["travel","toll","tax","total"]:
        if not check.number(cost.get(field)) or cost[field] < 0:
            return false
    if cost.get("days") != movement.days or not is_equal_approx(cost.total,cost.travel + cost.toll + cost.tax):
        return false
    if movement.has("recirculation_travel"):
        if not Recirculation.valid_cost(movement.recirculation_travel) or movement.recirculation_travel.quoted != cost.total:
            return false
    var seen_products := {}
    var seen_ids := {}
    var capacity := 0
    for item in movement.jobs:
        if not item is Dictionary or item.get("movement_kind") != "commission" or not Finance.valid_commercial_job(item):
            return false
        if not check.number(item.get("basic_reward")) or item.basic_reward < 0 or item.basic_reward > item.reward:
            return false
        var lane := ["source_city","destination_city"]
        if movement.has("hub"):
            if movement.jobs.size() != 1 or item.get("hub") != movement.hub or item.source_city == item.destination_city or movement.hub in [item.source_city,item.destination_city]:
                return false
            if not item.get("relayed",false) is bool or not item.get("first_carrier") is String or not check.number(item.get("storage_fee")) or item.storage_fee < 0:
                return false
            var second: bool = item.get("relayed",false)
            if not check.integer(item.get("storage_id"),1) or not check.number(item.get("first_reward")) or not check.number(item.get("second_reward")):
                return false
            if item.first_reward < 0 or item.second_reward < 0 or not is_equal_approx(item.reward,item.second_reward if second else item.first_reward+item.second_reward):
                return false
            if npc.city != (item.hub if second else item.source_city) or npc.dest != (item.destination_city if second else item.hub):
                return false
            if (item.get("first_carrier") == npc.id) == second:
                return false
            lane = []
        elif item.has("hub"):
            return false
        for key in lane + ["movement_id","departure_day","arrival_day","days"]:
            if item.get(key) != movement[key]:
                return false
        var pid: Variant = item.get("product_id")
        var id: Variant = item.get("job_id")
        if not products.has(pid) or seen_products.has(pid) or not check.integer(id,1) or seen_ids.has(int(id)):
            return false
        if item.get("order_origin") not in ["purchase","sale"] or not check.integer(item.get("quantity"),1):
            return false
        var reward_city: String = item.source_city if item.order_origin == "sale" else item.destination_city
        if item.get("goods_payer") != Finance.private_account(item.destination_city) or item.get("reward_payer") != Finance.private_account(reward_city):
            return false
        var primary := "sell_order_id" if item.order_origin == "sale" else "buy_order_id"
        if not check.integer(item.get(primary),1) or not check.integer(item.get("order_created_day"),0):
            return false
        if not check.integer(item.get("accepted_day"),0) or item.accepted_day > movement.departure_day                 or (item.accepted_day < movement.departure_day and item.get("relayed") != true) or item.order_created_day > item.accepted_day:
            return false
        if not stock.get(item.source_city,{}).has(pid) or (not allow_unregistered and not stock.get(item.destination_city,{}).has(pid)) or not stock.has(item.destination_city) or npc.cargo.get(pid) != item.quantity:
            return false
        if not check.integer(item.get("planned_qty"),int(item.quantity)) or item.get("capacity_used") != item.quantity * maxi(1,products[pid].size):
            return false
        capacity += int(item.capacity_used)
        seen_ids[int(id)] = true
        seen_products[pid] = true
    for pid in npc.cargo:
        if npc.cargo[pid] > 0 and not seen_products.has(pid):
            return false
    return capacity > 0 and capacity <= npc.cap and movement.get("capacity_used") == capacity
