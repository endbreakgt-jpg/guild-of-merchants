extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const STORAGE_DAYS := 5

static func eligible(w, npc: Dictionary, a: String, b: String, c: String) -> bool:
    if npc.get("role") != "logistics" or a == c or c in w.adj.get(a, []) or not w._carrier_route_allowed(npc, a, b):
        return false
    if c not in w.adj.get(b, []) or w._warehouse.definitions.get(b, {}).get("capacity", 0) <= 0:
        return false
    for other in w.traders:
        if other.id != npc.id and other.role == "logistics" and w._carrier_route_allowed(other, b, c):
            return true
    return false

static func quote(w, npc: Dictionary, b: String, c: String, pid: String, incoming: Dictionary, limit: int, origin: String) -> Dictionary:
    var a: String = npc.city
    var improved: bool = w.relay_mode == "relay_v2"
    var decays: bool = w._is_perishable(pid) and (not improved
        or float(w.product_decay_cfg.get(pid,{}).get("rate",w.player_decay_default_rate)) > 0.0)
    if decays or not eligible(w, npc, a, b, c):
        return {}
    var cfg: Dictionary = w.get_warehouse_info(b)
    var free := mini(npc.cap, cfg.capacity - cfg.used - cfg.reserved)
    var physical: Dictionary = w._commission_offer(npc, a, c, pid, incoming, free, 0, "mixed_physical", limit)
    if physical.is_empty():
        return {}
    var first: int = w._route_days(a, b)
    var second: int = w._route_days(b, c)
    var payer := c if origin == "purchase" else a
    var price: float = w.get_mid_price(a, pid)
    var storage: float = physical.size * STORAGE_DAYS * cfg.rate
    var variable: float = physical.size * (first + second) * w.logistics_reward_per_cap_day
    var fixed: float = w.logistics_reward_base * 2
    if improved:
        return quote_recovery(w,npc,b,c,pid,physical,origin,first,second,price,storage,variable,fixed)
    var unit := storage + variable
    if origin == "purchase":
        unit += price
    var qty := Finance.affordable_quantity(w.city_private[payer], fixed, unit, physical.quantity)
    if origin == "sale":
        qty = mini(qty, Finance.affordable_quantity(w.city_private[c], 0, price, qty))
    if qty <= 0:
        return {}
    var result: Dictionary = w._dual_offer(npc, a, c, pid, qty, first + second, physical.size, physical.urgency, 0, "mixed_quote", origin)
    if result.is_empty():
        return {}
    qty = result.quantity
    result.reward += w.logistics_reward_base
    result.first_reward = w.logistics_reward_base + qty * physical.size * first * w.logistics_reward_per_cap_day
    result.second_reward = w.logistics_reward_base + qty * physical.size * second * w.logistics_reward_per_cap_day
    result.storage_fee = qty * storage
    if origin == "sale" and qty * price <= result.reward + result.storage_fee:
        return {}
    result.hub = b
    result.reward_rate = w.logistics_reward_per_cap_day
    result.cost = result.reward + result.storage_fee
    result.tie = [b, c, pid, result.origin_order_id]
    return result

static func quote_recovery(w, npc: Dictionary, hub: String, dest: String, pid: String,
        physical: Dictionary, origin: String, first: int, second: int, price: float,
        storage: float, variable: float, fixed: float) -> Dictionary:
    var city: String = npc.city
    var purchase := origin == "purchase"
    var payer := dest if purchase else city
    var order: Dictionary = w._orders.open_order(dest if purchase else city,pid,"buy" if purchase else "sell")
    if order.is_empty() or not is_finite(price) or price < 0.0:
        return {}
    var limit := mini(physical.quantity,order.open_qty)
    if w.finance_mode == "finite":
        limit = Finance.affordable_quantity(w.city_private[payer],fixed,
            storage+variable+(price if purchase else 0.0),limit)
        if not purchase:
            limit = Finance.affordable_quantity(w.city_private[dest],0.0,price,limit)
    elif storage > 0.0:
        limit = Finance.affordable_quantity(maxf(0.0,w.city_private[payer]),0.0,storage,limit)
    if limit <= 0:
        return {}
    var winner := {}
    for approach in w._relay_recovery.approaches(w,npc,hub,dest,first):
        var qty := mini(limit,floori(float(approach.capacity) / physical.size))
        if qty <= 0:
            continue
        var reward1: float = w.logistics_reward_base + qty*physical.size*first*w.logistics_reward_per_cap_day
        var reward2: float = w.logistics_reward_base + qty*physical.size*second*w.logistics_reward_per_cap_day
        var fee := qty*storage
        var cost := reward1+reward2+fee
        if not purchase and qty*price <= cost:
            continue
        var estimated: int = first+second+approach.wait
        var score: float = physical.urgency*qty/maxi(1,estimated)
        var key := [-score,estimated,cost,approach.eta,approach.npc]
        if not winner.is_empty() and not key < winner.rank:
            continue
        winner = {"source_city":city,"destination_city":dest,"product_id":pid,"quantity":qty,
            "days":estimated,"reward":reward1+reward2,"score":score,"order_origin":origin,
            "order_created_day":order.created_day,"origin_order_id":order.order_id,"quoted_goods_price":price,
            "first_reward":reward1,"second_reward":reward2,"storage_fee":fee,"hub":hub,
            "reward_rate":w.logistics_reward_per_cap_day,"cost":cost,"tie":[hub,dest,pid,order.order_id],
            "expected_arrival":approach.eta,"expected_wait":approach.wait,"rank":key,
            "headroom":(float(w.city_private[payer])-cost-(qty*price if purchase else 0.0))/maxi(1,w.cities[payer].rank)}
    return winner

static func prefer_origin(purchase: Dictionary, sale: Dictionary) -> Dictionary:
    if purchase.is_empty():
        return sale
    if sale.is_empty() or purchase.score > sale.score or (purchase.score == sale.score and purchase.headroom >= sale.headroom):
        return purchase
    return sale

static func best(w, npc: Dictionary, incoming: Dictionary) -> Dictionary:
    if npc.enroute or npc.has("carrier_job") or w._cargo_used(npc) != 0:
        return {}
    var winner := {}
    for hub in w.adj.get(npc.city, []):
        for dest in w.adj.get(hub, []):
            if not eligible(w, npc, npc.city, hub, dest):
                continue
            for pid in w.products:
                if w.relay_mode == "relay_v2":
                    var purchase := {}
                    var sale := {}
                    if not w._orders.open_order(dest,pid,"buy").is_empty():
                        purchase = quote(w,npc,hub,dest,pid,incoming,2147483647,"purchase")
                    if not w._orders.open_order(npc.city,pid,"sell").is_empty():
                        sale = quote(w,npc,hub,dest,pid,incoming,2147483647,"sale")
                    for offer in [purchase,sale]:
                        if not offer.is_empty() and w._trace.active:
                            w._trace.row("relay_estimates",[w.day,npc.id,npc.city,hub,dest,pid,offer.order_origin,
                                offer.quantity,offer.expected_arrival,offer.expected_wait,offer.score])
                    var chosen := prefer_origin(purchase,sale)
                    if not chosen.is_empty() and (winner.is_empty()
                            or [-chosen.score,chosen.days,chosen.cost,chosen.tie] < [-winner.score,winner.days,winner.cost,winner.tie]):
                        winner = chosen
                    continue
                for origin in ["purchase", "sale"]:
                    var side := "buy" if origin == "purchase" else "sell"
                    if w._orders.open_order(dest if side == "buy" else npc.city, pid, side).is_empty():
                        continue
                    var offer := quote(w, npc, hub, dest, pid, incoming, 2147483647, origin)
                    if offer.is_empty():
                        continue
                    if w._trace.active:
                        w._trace.row("relay_candidates",[w.day,npc.id,npc.city,hub,dest,pid,origin,offer.quantity,offer.days,offer.first_reward,offer.second_reward,offer.storage_fee])
                    if winner.is_empty() or [-offer.score, offer.days, offer.cost, offer.tie] < [-winner.score, winner.days, winner.cost, winner.tie]:
                        winner = offer
    if winner.is_empty():
        return {}
    return {"source_city":npc.city, "destination_city":winner.destination_city, "hub":winner.hub, "jobs":[winner], "score":winner.score}

static func unload(w, npc: Dictionary, movement: Dictionary) -> bool:
    var job: Dictionary = movement.jobs[0]
    var entry: Dictionary = w._warehouse.book.entries.get(str(job.storage_id), {})
    if entry.get("kind") != "reservation" or entry.relay_job_id != job.job_id or entry.qty != job.quantity:
        return false
    var legs := [Finance.leg(Finance.commercial_escrow(npc,job,"reward"),Finance.actor(npc),job.first_reward,"commission_reward_pay")]
    if not w._real_settle(legs,[entry.city,entry.pid,entry.qty,Finance.commercial_escrow(npc,job,"reward")[1]]):
        return false
    job.reward = job.reserved_reward
    if w._trace.active:
        w._trace.mixed_movement(w,npc,movement,"arrive")
    entry.kind = "relay"
    entry.day = w.day
    entry.last_day = w.day
    entry.until = w.day + entry.days
    entry.job = job
    entry.travel_cost = w._calc_edge_travel_cost(entry.city,job.destination_city,job.capacity_used)
    npc.cargo[entry.pid] = 0
    npc.city = entry.city
    npc.dest = ""
    npc.enroute = false
    npc.erase("carrier_job")
    w._warehouse._event(w,entry,"relay_unload",entry.qty)
    if w._trace.active:
        w._trace.relay_custody(w,job,"unload",npc.id,entry.id)
    return true

static func waiting(w, npc: Dictionary, nearby: bool) -> Array:
    var candidates := []
    for e in w._warehouse.book.entries.values():
        if e.kind != "relay" or not e.has("relay_job_id") or e.job.first_carrier == npc.id or npc.cap < e.job.capacity_used:
            continue
        if nearby:
            if not w._carrier_route_allowed(npc,npc.city,e.city):
                continue
        elif npc.city != e.city:
            continue
        if w._carrier_route_allowed(npc,e.city,e.job.destination_city):
            candidates.append(e)
    candidates.sort_custom(func(a,b): return [a.day,a.relay_job_id] < [b.day,b.relay_job_id])
    return candidates

static func record_wait(w, entry: Dictionary, reason: String) -> void:
    if entry.get("wait_day",-1) == w.day and entry.get("wait_reason","") == reason:
        return
    var consecutive := 1
    if entry.get("wait_day",-1) == w.day - 1 and entry.get("wait_reason","") == reason:
        consecutive += int(entry.get("wait_days",0))
    entry.wait_reason = reason
    entry.wait_day = w.day
    entry.wait_days = consecutive
    if w._has_land_transport():
        w._land.event("relay_wait", {"job_id": entry.relay_job_id, "city": entry.city, "reason": reason,
            "days": consecutive, "depot_age": w.day - entry.day})
    if w._trace.active:
        w._trace.row("relay_wait",[w.day,entry.relay_job_id,entry.city,reason,consecutive,w.day-entry.day])
