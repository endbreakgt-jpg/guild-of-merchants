extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
var output: FileAccess
var routes := {}

func write(w, event: String, fields: Dictionary) -> void:
    if output == null:
        output = FileAccess.open(OS.get_environment("GOM_CARRIER_OBSERVATIONS"), FileAccess.WRITE)
        assert(output != null)
    fields.merge({"day":w.day,"event":event})
    output.store_line(JSON.stringify(fields, "", true, true))
    output.flush()

func sample(day: int) -> bool:
    return day % 7 == 0 or day in [121,210,480,661,750,751,840,1471,1560]

func actor(t: Dictionary) -> Dictionary:
    var movement: Dictionary = t.get("carrier_job",{})
    return {"id":t.id,"city":t.city,"destination":t.get("dest",""),"arrival":t.get("arrival_day",0),
        "enroute":t.enroute,"cash":t.cash,"cargo":t.cargo,"kind":movement.get("movement_kind",""),
        "departure":movement.get("departure_day",0),"cap":t.cap,"lock":t.get("province_lock",false),
        "home":t.get("home_province","")}

func turn(w, t: Dictionary, arrived: bool, redepart: bool, previous: String) -> void:
    var local := []
    var arriving := []
    var occupancy := []
    for other in w.traders:
        if other.role != "logistics" or other.id == t.id:
            continue
        if not other.enroute and other.city == t.city:
            local.append(other.id)
        if other.enroute:
            if other.dest == t.city:
                arriving.append(other.id)
            if other.get("carrier_job",{}).get("movement_kind","") == "empty":
                occupancy.append([other.id,other.dest])
    write(w,"turn",{"npc":actor(t),"arrived":arrived,"redepart":redepart,"previous":previous,
        "local":local,"arriving":arriving,"occupied":occupancy,
        "assigned":w._relay_recovery.assignment(w,t).get("relay_job_id","")})

func quote(w, line: Dictionary, limit: int, budget: Dictionary, empty_days: int, free_money: bool) -> Dictionary:
    var buy_qty := mini(limit,line.buy.get("open_qty",0))
    var sale_qty := mini(limit,line.sell.get("open_qty",0))
    if not free_money:
        buy_qty = Finance.affordable_quantity(budget[line.dst],w.logistics_reward_base,line.price+line.unit,buy_qty)
        sale_qty = mini(Finance.affordable_quantity(budget[line.dst],0.0,line.price,sale_qty),
            Finance.affordable_quantity(budget[line.src],w.logistics_reward_base,line.unit,sale_qty))
    var sale_margin := float(w.logistics_reward_base) + sale_qty * float(line.unit)
    if sale_qty > 0 and line.price * sale_qty <= sale_margin:
        sale_qty = 0
    var sale := sale_qty > buy_qty
    if sale_qty == buy_qty and sale_qty > 0:
        var buying_room: float = (budget[line.dst] - line.price * buy_qty - sale_margin) / maxi(1,w.cities[line.dst].rank)
        var selling_room: float = (budget[line.src] - sale_margin) / maxi(1,w.cities[line.src].rank)
        sale = selling_room > buying_room
    var qty := sale_qty if sale else buy_qty
    if qty == 0:
        return {}
    return {"product_id":line.pid,"quantity":qty,"reward":w.logistics_reward_base + qty * line.unit,
        "score":line.urgency * qty / float(line.days + empty_days),"size":line.size,
        "origin_order_id":line.sell.order_id if sale else line.buy.order_id,
        "order_origin":"sale" if sale else "purchase","quoted_goods_price":line.price}

func projection(w, cache: Dictionary, city: String, pid: String) -> Dictionary:
    if not cache.has(city):
        cache[city] = {"industry":w._city_industry_demand(city),"products":{}}
    var local: Dictionary = cache[city]
    if not local.products.has(pid):
        local.products[pid] = w._logistics_projection(city,pid,local.industry.get(pid,{}),int(w.get_calendar().month))
    return local.products[pid]

func profile(w, npc: Dictionary, src: String, incoming: Dictionary, empty_days: int, cache: Dictionary) -> Dictionary:
    var best := {}
    var counts := {"market":0,"surplus":0,"demand":0,"lot_capacity":0,"region":0,
        "open":0,"funds_only":0,"sale_margin":0,"single":0,"shared_budget_or_capacity":0}
    for dst in w.adj.get(src,[]):
        if not w._carrier_route_allowed(npc,src,dst):
            counts.region += 1
            continue
        var budget := {src:w.city_private[src],dst:w.city_private[dst]}
        var ranked: Array[Dictionary] = []
        var days := maxi(1,w._route_days(src,dst))
        for pid in w.products:
            if not w.stock[src].has(pid) or not w.stock[dst].has(pid):
                counts.market += 1
                continue
            var surplus: float = w.stock[src][pid].qty - projection(w,cache,src,pid).source_protection_target
            if surplus <= 0:
                counts.surplus += 1
                continue
            var goal: float = projection(w,cache,dst,pid).replenishment_target
            var inbound: Dictionary = incoming.get(dst,{}).get(pid,{})
            var need: float = goal - w.stock[dst][pid].qty - inbound.get("confirmed",0) - inbound.get("provisional",0)
            if need <= 0:
                counts.demand += 1
                continue
            var size := maxi(1,w.products[pid].size)
            var limit := mini(floori(float(npc.cap)/size),floori(minf(need,surplus)))
            if limit < 1:
                counts.lot_capacity += 1
                continue
            var buy: Dictionary = w._orders.open_order(dst,pid,"buy")
            var sell: Dictionary = w._orders.open_order(src,pid,"sell")
            if buy.get("open_qty",0) == 0 and sell.get("open_qty",0) == 0:
                counts.open += 1
                continue
            var line := {"buy":buy,"sell":sell,"pid":pid,"src":src,"dst":dst,"days":days,"size":size,
                "price":w.get_mid_price(src,pid),"unit":w.logistics_reward_per_cap_day * size * days,
                "urgency":clampf(need / maxf(goal,0.000001),0,1),"limit":limit}
            var one := quote(w,line,limit,budget,empty_days,false)
            if one.is_empty():
                if quote(w,line,limit,budget,empty_days,true).is_empty():
                    counts.sale_margin += 1
                else:
                    counts.funds_only += 1
                continue
            counts.single += 1
            ranked.append({"line":line,"first":one,"seq":ranked.size()})
        ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
            if a.first.score == b.first.score:
                return a.seq < b.seq
            return a.first.score > b.first.score)
        var free: int = npc.cap
        var jobs := []
        var score := 0.0
        var units := 0
        var rewards := 0.0
        for item in ranked:
            var line: Dictionary = item.line
            var limit := mini(line.limit,floori(float(free)/line.size))
            var accepted := quote(w,line,limit,budget,empty_days,false)
            if accepted.get("quantity",0) < item.first.quantity:
                counts.shared_budget_or_capacity += 1
            if accepted.is_empty():
                continue
            jobs.append(accepted)
            score += accepted.score
            units += accepted.quantity
            rewards += accepted.reward
            free -= accepted.quantity * line.size
            budget[dst] -= accepted.quantity * line.price
            budget[src if accepted.order_origin == "sale" else dst] -= accepted.reward
        if not jobs.is_empty() and score > best.get("score",-1.0):
            best = {"src":src,"dst":dst,"jobs":jobs,"score":score,"units":units,"slots":npc.cap-free,
                "rewards":rewards,"loaded_cost":w._calc_edge_travel_cost(src,dst,npc.cap-free).total}
    return {"best":best,"counts":counts}

func direct(w, t: Dictionary, actual: Dictionary, incoming: Dictionary) -> Dictionary:
    if not sample(w.day):
        return {}
    var reference := profile(w,t,t.city,incoming,0,{})
    var predicted: Dictionary = reference.best
    var actual_jobs: Array = actual.get("jobs",[])
    var expected_jobs: Array = predicted.get("jobs",[])
    assert(actual.get("destination_city","") == predicted.get("dst",""))
    assert(absf(actual.get("score",0.0)-predicted.get("score",0.0)) < 0.000001)
    assert(actual_jobs.size() == expected_jobs.size())
    for i in actual_jobs.size():
        for field in ["product_id","quantity","origin_order_id","order_origin","quoted_goods_price","reward"]:
            assert(actual_jobs[i][field] == expected_jobs[i][field])
    write(w,"direct",{"npc":t.id,"city":t.city,"profile":reference})
    return predicted

func accepted(w, t: Dictionary, before: Dictionary) -> void:
    if before.is_empty():
        return
    var competitors := []
    var incoming: Dictionary = w._commission_incoming()
    var cache := {}
    var passed := false
    for other in w.traders:
        if other.id == t.id:
            passed = true
            continue
        if passed and other.role == "logistics" and other.city == t.city and not other.enroute and w._cargo_used(other) == 0:
            if other.cap == t.cap and other.get("province_lock",false) == t.get("province_lock",false) and not other.get("province_lock",false):
                var after := profile(w,other,t.city,incoming,0,cache)
                competitors.append({"npc":other.id,"after":after.best})
    if not competitors.is_empty():
        write(w,"competition",{"npc":t.id,"city":t.city,"before":before,"later":competitors,
            "movement":t.carrier_job})

func empty_search(w, t: Dictionary, occupied: Dictionary, incoming: Dictionary, best: Dictionary) -> void:
    if not sample(w.day):
        return
    var blocked := {}
    var cache := {}
    for city in w.adj.get(t.city,[]):
        if occupied.has(city) and w._carrier_route_allowed(t,t.city,city):
            var result := profile(w,t,city,incoming,maxi(1,w._route_days(t.city,city)),cache)
            if not result.best.is_empty():
                blocked[city] = result.best
    write(w,"search",{"npc":t.id,"city":t.city,"blocked":blocked,"plan":best})

func paths(w, t: Dictionary) -> Dictionary:
    var key := [t.city,t.home_province if t.get("province_lock",false) else ""]
    if routes.has(key):
        return routes[key]
    var candidates := [[0,0,t.city,0.0]]
    var seen := {}
    while not candidates.is_empty():
        candidates.sort()
        var entry: Array = candidates.pop_front()
        var city: String = entry[2]
        if seen.has(city):
            continue
        seen[city] = entry
        for other in w.adj.get(city,[]):
            if not seen.has(other) and w._carrier_route_allowed(t,city,other):
                var cost: Dictionary = w._calc_edge_travel_cost(city,other,0)
                candidates.append([entry[0]+maxi(1,w._route_days(city,other)),entry[1]+1,other,entry[3]+cost.total])
    routes[key] = seen
    return seen

func close_day(w) -> void:
    var actors := []
    var assignments := {}
    for t in w.traders:
        if t.role == "logistics":
            actors.append(actor(t))
            var entry: Dictionary = w._relay_recovery.assignment(w,t)
            if not entry.is_empty():
                assignments[t.id] = entry.relay_job_id
    write(w,"close",{"actors":actors,"assignments":assignments})
    if not sample(w.day):
        return
    var incoming: Dictionary = w._commission_incoming()
    var cache := {}
    var profiles := {}
    for t in w.traders:
        if t.role != "logistics" or t.enroute or w._cargo_used(t) > 0 or t.has("carrier_job"):
            continue
        var distances := paths(w,t)
        var candidates := []
        for city in distances:
            var path: Array = distances[city]
            var journey_days: int = path[0] + maxi(0,path[1]-1)
            var key := [city,journey_days,t.cap,t.home_province if t.get("province_lock",false) else ""]
            if not profiles.has(key):
                profiles[key] = profile(w,t,city,incoming,journey_days,cache)
            var result: Dictionary = profiles[key]
            candidates.append({"city":city,"days":path[0],"hops":path[1],"cooldown":maxi(0,path[1]-1),
                "empty_cost":path[3],"profile":result})
        write(w,"coverage",{"npc":t.id,"city":t.city,"cash":t.cash,"candidates":candidates,
            "assigned":assignments.get(t.id,"")})
