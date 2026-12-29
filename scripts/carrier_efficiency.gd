extends RefCounted

const MODES := ["off","profit_v1","wait_v1","combined_v1"]
const PROFIT_MODES := ["profit_v1","combined_v1"]
const WAIT_MODES := ["wait_v1","combined_v1"]
const MAX_DAYS := 2

var waits := {}

static func factor(reward: float, cost: float) -> float:
    return 1.0 + 0.5 * clampf((reward-cost) / maxf(1.0,maxf(reward,cost)), -1.0, 1.0)

static func stay_quote(w, future_days: int) -> float:
    return w._npc_recirculation.stay_cost * future_days if future_days > 0 and w.effective_npc_recirculation_mode() in ["basic","extended"] else 0.0

static func guarded_jobs(w, dst: String, jobs: Array) -> Array:
    var industry: Dictionary = w._planning_industry_demand(dst)
    var result := []
    for job in jobs:
        var pid: String = job.product_id
        var flags := PackedStringArray()
        if w._is_perishable(pid):
            flags.append("perishable")
        if job.urgency >= 0.8:
            var projection: Dictionary = w._logistics_projection(dst,pid,industry.get(pid,{}),int(w.get_calendar().month))
            if projection.household_daily_average > 0:
                flags.append("household")
            if projection.industry_max_input > 0:
                flags.append("workshop")
        var order: Dictionary = w._orders.open_order(dst,pid,"buy")
        if order.get("open_qty",0) > 0 and w.day-int(order.created_day) >= 7:
            flags.append("aged_buy")
        for reason in flags:
            result.append(pid + ":" + reason)
    return result

static func evaluate(w, plan: Dictionary, slots: int, empty_cost: float, waiting_days: int, guard: bool) -> void:
    var reward := 0.0
    var units := 0
    for job in plan.jobs:
        reward += job.reward
        units += job.quantity
    var loaded: float = w._calc_edge_travel_cost(plan.source_city,plan.destination_city,slots).total
    var stay := stay_quote(w,waiting_days)
    var total := loaded+empty_cost+stay
    var multiplier := factor(reward,total) if w.carrier_efficiency_mode in PROFIT_MODES else 1.0
    plan.efficiency = {"slots":slots,"units":units,"reward":reward,"loaded":loaded,"empty":empty_cost,
        "stay":stay,"margin":reward-total,"old_score":plan.score,"factor":multiplier,
        "guards":guarded_jobs(w,plan.destination_city,plan.jobs) if guard else []}
    plan.score *= multiplier

static func log_plan(w, npc: Dictionary, plan: Dictionary, empty_days: int, count: int, old_destination: String) -> void:
    if not w._trace.active or plan.is_empty() or not plan.has("efficiency"):
        return
    var e: Dictionary = plan.efficiency
    w._trace.row("carrier_efficiency_plans",[w.day,npc.id,npc.city,plan.source_city,plan.destination_city,
        empty_days,count,old_destination,plan.jobs.size(),e.units,e.slots,e.reward,e.loaded,e.empty,e.stay,
        e.old_score,e.factor,plan.score])

func event(w, npc: Dictionary, action: String, plan: Dictionary = {}) -> void:
    if w._has_land_transport():
        w._land.event("carrier_wait", {"actor": npc.id, "city": npc.city, "action": action,
            "state": waits.get(npc.id, {}), "dst": plan.get("destination_city"), "estimate": plan.get("efficiency")})
    if not w._trace.active:
        return
    var state: Dictionary = waits.get(npc.id,{})
    var e: Dictionary = plan.get("efficiency",{})
    var ids := PackedStringArray()
    var products := PackedStringArray()
    for job in plan.get("jobs",[]):
        ids.append(str(job.origin_order_id))
        products.append(job.product_id)
    w._trace.row("carrier_efficiency_wait",[w.day,npc.id,npc.city,action,state.get("first_day",""),
        state.get("count",0),plan.get("destination_city",""),e.get("slots",0),e.get("margin",0),
        "|".join(e.get("guards",[]))," ".join(ids)," ".join(products)])

func clear(w, npc: Dictionary, reason: String) -> void:
    if waits.has(npc.id):
        event(w,npc,reason)
        waits.erase(npc.id)

func decision(w, npc: Dictionary, plan: Dictionary) -> String:
    if plan.is_empty():
        if waits.has(npc.id):
            event(w,npc,"no_candidate")
        return "none"
    var e: Dictionary = plan.efficiency
    if not e.guards.is_empty():
        event(w,npc,"exception",plan)
        return "depart"
    if e.slots >= 6 or e.margin >= 0:
        if waits.has(npc.id):
            event(w,npc,"better_capacity" if e.slots >= 6 else "nonnegative",plan)
        return "depart"
    var state: Dictionary = waits.get(npc.id,{})
    if state.get("city") == npc.city and (int(state.count) >= MAX_DAYS or w.day-int(state.first_day) >= MAX_DAYS) and state.last_day != w.day:
        event(w,npc,"limit",plan)
        return "depart"
    return "hold"

func hold(w, npc: Dictionary, plan: Dictionary) -> void:
    var previous: Dictionary = waits.get(npc.id,{})
    if previous.get("last_day") == w.day:
        return
    var first: int = previous.get("first_day",w.day)
    waits[npc.id] = {"city":npc.city,"first_day":first,"last_day":w.day,"count":int(previous.get("count",0))+1}
    event(w,npc,"hold",plan)

static func valid_state(book: Variant, mode: String, actors: Dictionary, recovery: Dictionary,
        search_intents: Dictionary, day: int, check) -> bool:
    if not book is Dictionary or (mode not in WAIT_MODES and not book.is_empty()):
        return false
    for id in book:
        var npc: Dictionary = actors.get(id,{})
        var wait: Variant = book[id]
        if npc.get("role") != "logistics" or npc.enroute or npc.has("carrier_job") or recovery.has(id) or search_intents.has(id):
            return false
        if not wait is Dictionary or wait.size() != 4 or not wait.get("city") is String or wait.city != npc.city:
            return false
        if not check.integer(wait.get("first_day"),0) or not check.integer(wait.get("last_day"),int(wait.first_day)) \
                or not check.integer(wait.get("count"),1) or wait.count > MAX_DAYS or wait.last_day > day \
                or wait.last_day - wait.first_day != wait.count - 1:
            return false
        for quantity in npc.cargo.values():
            if quantity != 0:
                return false
    return true
