extends RefCounted

# File handles and counters only. A journey is retained until its observed arrival.
signal recording_failed(message: String)

const FlowLedger = preload("res://scripts/economic_flow_ledger.gd")
var ledger := FlowLedger.new()
const FinanceLedger = preload("res://scripts/finance_ledger.gd")
const Finance = preload("res://scripts/finance_system.gd")
var finance := FinanceLedger.new()
var final_unfinished := {}

const EXTERNAL_FIELDS := ["day","market_id","route_id","city_id","mode","direction","pid","scheduled",
    "requested","executed","unit_size","capacity_used","capacity_left","shared_limit_left","unit_price_ref","value_ref","status","limit_reasons","capacity_before","market_limit","market_before","reserve_ratio","exportable_before"]
const EXTERNAL_ROUTE_FIELDS := ["day","market_id","route_id","city_id","mode","scheduled","enabled","multiplier",
    "capacity","effective_capacity","capacity_used","capacity_left","import_effective_capacity","import_used","import_left",
    "export_effective_capacity","export_used","export_left"]
const LOGISTICS_FIELDS := [
    "registered", "household_daily_average", "household_today",
    "household_consumed", "household_observed", "deferred_balance",
    "industry_max_input", "industry_actual_input", "industry_unmet",
    "workshop_max_output", "workshop_actual_output", "base_production_today",
    "base_supply_forecast", "workshop_supply_forecast", "household_requirement",
    "industry_requirement", "supply_forecast", "net_requirement",
    "market_target", "replenishment_target", "source_protection_target",
    "stock", "incoming_confirmed", "incoming_provisional",
    "additional_need", "exportable_surplus",
]
const HEADERS = {
    "commission_candidates_daily": "day,npc_id,stage,pid,count,quantity_sum,capacity_sum",
    "finance_finite_limits": "day,activity,stage,payer_type,payer_id,city_id,pid,requested,affordable,executed,unit_price,fixed_cost,context,reason",
    "finance_npc_unsold_daily": "day,npc_id,city_id,stage,cargo_capacity,days_unsold",
    "finance_public_spending_daily": "day,city_id,mode,rank,road_degree,port_level,kind,quoted,paid,unpaid,funds_before,funds_after,private_before,private_after,reserve_target,status",
    "finance_npc_recirculation_daily": "day,npc_id,role,city_id,kind,job_id,quoted_cost,paid,waived,cash_before,cash_after,reward,net_quote,net_paid,status,private_paid,public_paid",
    "npc_deliveries": "delivery_id,phase,day,npc_id,commissioner_type,commissioner_id,src,dst,pid,planned_qty,actual_qty,capacity_used,days,reward_reserved,reward_paid,reference_travel_cost,reference_toll,reference_tax,reference_total,delivered_qty,backlog_absorbed,net_stock_delta,status,settlement_model,payer_id,goods_unit_price,goods_reserved,goods_paid",
    "npc_empty_moves": "move_id,phase,day,npc_id,src,dst,days,reference_cost,followup_delivery,status",
    "city_funds_daily": "day,city_id,funds,reward_spent,reserved_balance,rejected_candidates,unassigned_funds_days",
    "npc_daily": "day,npc_id,role,city_id,dest_id,enroute,departed,arrived,cash,cargo_used,capacity,decision_result,executed_result,movement_kind,depart_kind,arrive_kind",
    "npc_rejections": "day,npc_id,role,stage,reason,count",
    "npc_trades": "trade_id,phase,day,npc_id,role,src,dst,pid,planned_qty,actual_qty,planned_profit,purchase_cost,travel_cost,toll,travel_tax,travel_total,sale_gross,sale_tax,net_profit,status",
    "water_daily": "day,route_id,capacity,shipped,received,lost,utilization,status",
    "water_shipments": "day,route_id,src,dst,pid,shipped,received,lost,keep_ratio",
    "port_imports": "day,city_id,pid,gross_qty,absorbed_qty,net_stock_delta",
    "industry_daily": "day,city_id,industry_id,out_pid,desired_out,actual_out,utilization",
    "industry_inputs": "day,city_id,industry_id,pid,required_at_full,available_before,consumed,shortage_at_full,available_ratio,actual_fill_ratio,limiting_input",
    "city_daily": "day,city_id,buyable_count,player_qty,background_qty,stockout_count,backlog,npc_in,npc_out,water_in,water_out",
    "product_daily": "day,city_id,pid,qty,target,target_eff,mid,bid,ask,backlog,trade_scope"
}
var active := false
var detail := true
var path := ""
var error := ""
var meta := {}
var files := {}
var scopes := {}
var totals := {}
var journeys := {}
var flags := {}
var rejects := {}
var commission_candidates := {}
var purchase_gaps := {}
var purchase_morning := {}
var purchase_morning_day := -1
var flows := {}
var sequence := 0

func fail(message: String) -> void:
    error = message
    active = false
    files.clear()
    meta["end_reason"] = "incomplete"
    meta["error"] = message
    push_warning(message)
    recording_failed.emit(message)
    if not path.is_empty() and DirAccess.dir_exists_absolute(path):
        var marker := FileAccess.open(path + "/incomplete.txt", FileAccess.WRITE)
        if marker:
            marker.store_line(message)

func report_file(name_: String, value: Dictionary) -> void:
    var target := path.path_join(name_ + ".txt")
    var temporary := target + ".tmp"
    var f := FileAccess.open(temporary, FileAccess.WRITE)
    if f:
        f.store_string(JSON.stringify(value, "  ", true, true))
        f.flush()
        var ok := f.get_error() == OK
        f.close()
        if ok and DirAccess.rename_absolute(temporary,target) == OK:
            return
    fail("書き込み失敗: " + target)


func start(w, detailed: bool) -> bool:
    detail = detailed
    var stamp := Time.get_datetime_string_from_system().replace(":", "-")
    var base := "user://exports/economy_trace_" + stamp
    var suffix := 1
    if DirAccess.make_dir_recursive_absolute("user://exports") != OK:
        fail("exports フォルダを作成できません")
        return false
    while true:
        var candidate := base + "_" + str(suffix)
        if DirAccess.make_dir_absolute(candidate) == OK:
            path = candidate
            break
        if not DirAccess.dir_exists_absolute(candidate):
            fail("フォルダ作成失敗: " + candidate)
            return false
        suffix += 1
    active = true
    var industry_count := 0
    for group in w.industries_by_city.values():
        industry_count += group.size()
    meta = {"schema_version":21,"session_id":path.get_file(),"start_time":stamp,"start_day":w.day,"last_day":w.day,"days":0,"detail":detail,"end_reason":"open","error":"","sha":"unknown","seed":"unknown","cities":w.cities.size(),"products":w.products.size(),"npcs":w.traders.size(),"industries":industry_count,"routes":w.water_routes.size(),"ports":w.enable_ports,"water":w.enable_water_logistics,"imports":w.enable_port_imports,"event_dice":w.use_event_dice,"travel_events":w.enable_travel_events}
    meta["game_version"] = w.game_version()
    meta["finance_mode"] = w.finance_mode
    meta["public_spending"] = w._public_spending.duplicate()
    meta["effective_public_spending"] = w.effective_public_spending_mode()
    meta["npc_recirculation"] = w._npc_recirculation.duplicate()
    meta["effective_npc_recirculation"] = w.effective_npc_recirculation_mode()
    meta["finance_shadow_applicable"] = w.finance_mode == "legacy"
    meta["private_funds_per_rank"] = w.private_funds_per_rank
    meta["finance_initialization"] = w.finance_initialization.duplicate()
    meta["external_trade_mode"] = w.external_trade_mode
    meta["external_trade_profile"] = w.external_trade_profile
    meta["external_csv_sha256"] = w._external_csv_hashes[w.external_trade_profile].duplicate()
    meta["master_revision"] = w._master.REVISION
    meta["external_configuration_errors"] = w._external_trade.errors.duplicate()
    meta["order_mode"] = w.order_mode
    meta["effective_purchase_demand"] = "demand_v1" if w.order_mode in ["purchase_v1", "dual_v1", "mixed_v1"] else ""
    purchase_gaps.clear()
    purchase_morning.clear()
    purchase_morning_day = -1
    meta["order_observation"] = "after_stalls_before_npc_services"
    meta["order_quote_scope"] = "registered pairs; max single quote; adjacent eligible fleet nominal capacity; remote shortest days only; NPC location, cargo, availability and pickup not tested"
    meta["order_budget_scope"] = "opening private balance; finite only guarantees a bounded money model; missing private account quotes zero"
    meta["logistics_demand_mode"] = w.logistics_demand_mode
    meta["logistics_demand_days"] = w.logistics_demand_days
    meta["demand_mode"] = w.demand_mode
    meta["demand_model"] = w.demand_save_model()
    meta["demand_migration"] = w.last_demand_migration.duplicate()
    meta["demand_configuration_errors"] = w._demand.configuration_errors.duplicate()
    for key in ["enable_commission_logistics","commission_source_keep_ratio","logistics_target_fill_ratio","logistics_reward_base","logistics_reward_per_cap_day","logistics_allow_empty_move","logistics_depart_same_day","commission_city_initial_funds_per_rank"]:
        meta[key] = w.get(key)
    var initial_funds := {}
    for c in w.cities:
        initial_funds[c] = w.cities[c].funds
        totals["funds/"+c] = {"initial":initial_funds[c],"minimum":initial_funds[c],"final":initial_funds[c],"initial_reserved":0}
    for r in w._loader.load_csv_dicts(w.data_dir + "products.csv"):
        scopes[r.product_id] = r.get("trade_scope","player")
    var headers := HEADERS.duplicate()
    headers["orders_daily"] = preload("res://scripts/order_system.gd").HEADER
    headers["purchase_jobs"] = "day,event,job_id,buy_id,sell_id,npc,source,destination,pid,quantity,created,accepted,arrival,goods,goods_unit_price,reward,goods_city,reward_city,escrow,open_before,open_after,sell_assigned,net_market,need_without_job"
    headers["dual_jobs"] = headers["purchase_jobs"] + ",origin,sell_open_before,sell_open_after"
    headers["dual_candidates"] = "day,npc,source,destination,pid,stage,buy_qty,sale_qty,chosen,decision,buy_total_limited,buyer_goods_limited,seller_reward_limited,sale_margin_rejected"
    headers["purchase_gaps"] = "day,source,destination,pid,kind,latest_need,morning_qty,open_qty,latest_physical_qty"
    headers["mixed_plans"] = "day,npc,source,destination,empty_days,initial,retained,capacity_limited,budget_limited,score"
    headers["mixed_rechecks"] = "day,npc,source,destination,planned_jobs,retained_jobs"
    headers["mixed_movements"] = "day,phase,movement_id,npc,source,destination,departure,arrival,jobs,capacity_used,npc_capacity,travel_quote,travel_paid"
    headers["mixed_jobs"] = "day,phase,movement_id,job_id,npc,source,destination,pid,origin,buy_id,sell_id,created,accepted,arrival,planned_qty,qty,capacity_used,goods,reward,goods_city,reward_city,escrow,buy_before,sell_before,market_net,basic_reward"
    headers["warehouse_events"] = "day,event,id,city,kind,pid,qty,size,owner_type,owner_id,payer_type,payer_id,job,final_city,until,prepaid,held,paid,unpaid,charged,refund,phase,depositor,receiver"
    headers["warehouse_rejections"] = "day,operation,actor,reason"
    headers["relay_candidates"] = "day,npc,source,hub,destination,pid,origin,qty,days,first_reward,second_reward,storage_fee"
    headers["relay_custody"] = "day,phase,job,storage_id,npc,first_carrier,source,hub,destination,pid,origin,qty,capacity_used,goods,first_reward,second_reward,storage_fee,remaining_reward"
    headers["relay_estimates"] = "day,npc,source,hub,destination,pid,origin,qty,eta,wait,score"
    headers["relay_recovery"] = "day,job,hub,npc,event,detail,waiting_days"
    headers["relay_quote_accepted"] = "day,job,eta,wait"
    headers["relay_wait"] = "day,job,hub,reason,consecutive_days,waiting_days"
    headers["warehouse_daily"] = "day,city,capacity,used,reserved"
    headers["carrier_search"] = "day,npc,city,wait,adjacent_candidates,remote_paths,via,target,delivery,eta,score,units,reward,empty_quote,loaded_quote,result,quoted_order_ids"
    headers["carrier_search_blocks"] = "day,npc,city,stage,blocked_city,count,empty,intents,waiting,incoming_loaded"
    headers["carrier_search_intents"] = "day,npc,event,reason,source,via,target,first_day"
    headers["carrier_efficiency_plans"] = "day,npc,city,source,destination,empty_days,candidates,old_destination,products,units,slots,reward,loaded_quote,empty_quote,stay_quote,base_score,factor,score"
    headers["carrier_efficiency_wait"] = "day,npc,city,event,first_day,count,destination,slots,margin,guards,orders,products"
    headers["carrier_efficiency_priority"] = "day,npc,job,source,destination,product,qty,slots,guards"
    meta["carrier_efficiency_mode"] = w.carrier_efficiency_mode
    meta["carrier_search_mode"] = w.carrier_search_mode
    meta["relay_mode"] = w.relay_mode
    meta["warehouse_mode"] = w.warehouse_mode
    headers.merge(ledger.headers())
    headers.merge(FinanceLedger.HEADERS)
    headers["external_trade_daily"] = ",".join(EXTERNAL_FIELDS)
    headers["external_route_daily"] = ",".join(EXTERNAL_ROUTE_FIELDS)
    if detail:
        headers["logistics_demand_daily"] = ",".join(
            ["day", "city_id", "pid"] + LOGISTICS_FIELDS + ["base_released_today"])
    for table in headers:
        if table == "product_daily" and not detail:
            continue
        var f := FileAccess.open(path + "/" + table + ".csv", FileAccess.WRITE)
        if not f:
            fail("CSV作成失敗: " + table)
            return false
        files[table] = f
        f.store_line(headers[table])
    for t in w.traders:
        totals["npc/" + t.id] = {"start_cash":t.cash,"min_cash":t.cash,"cash":t.cash}
        if t.enroute and t.has("carrier_job"):
            var job: Dictionary = t.carrier_job
            if job.get("movement_kind") == "mixed":
                mixed_movement(w,t,job,"opening")
                for item in job.jobs:
                    mixed_freight(w,t,item,"opening")
                continue
            if job.has("job_id"):
                purchase_event(w, t, job, "opening")
            carrier_legs[t.id] = job.duplicate()
            partial_legs[t.id] = true
            if job.movement_kind == "commission" and not job.has("settlement_model"):
                add("funds/"+job.source_city,"initial_reserved",job.reserved_reward)
        elif t.enroute:
            for pid in t.cargo:
                if t.cargo[pid] > 0:
                    var j := journey(t, t.city, t.dest, pid)
                    journeys[t.id + "/" + pid] = j
    ledger.opening = ledger.snapshot(w)
    finance.start(w)
    report_file("baseline", {"day":w.day,"stock":w.stock,"traders":w.traders,"backlog":w.backlog,"city_funds":initial_funds,"economic_flows":ledger.opening})
    if active:
        report_file("session",meta)
    return active

func purchase_event(w, t: Dictionary, job: Dictionary, event: String, before: int = 0,
        after: int = 0, sell_assigned: int = 0, net: float = 0.0, need: Variant = null,
        sell_before: int = 0) -> void:
    var columns := [w.day, event, job.job_id, job.get("buy_order_id", ""), job.get("sell_order_id", ""),
        t.id, job.source_city, job.destination_city, job.product_id, job.quantity,
        job.order_created_day, job.accepted_day, job.get("arrival_day", job.departure_day + job.days),
        job.goods_amount, job.goods_unit_price, job.reward, job.goods_payer[1], job.reward_payer[1],
        Finance.commercial_escrow(t, job, "goods")[1], before, after, sell_assigned, net, need]
    if job.order_origin == "purchase":
        row("purchase_jobs", columns)
    columns.append_array([job.order_origin, sell_before, sell_before - sell_assigned])
    row("dual_jobs", columns)

func relay_custody(w, job: Dictionary, phase: String, npc: String, storage_id: int) -> void:
    if phase == "reserve" and job.has("expected_wait"):
        row("relay_quote_accepted",[w.day,job.job_id,job.expected_arrival,job.expected_wait])
    row("relay_custody",[w.day,phase,job.job_id,storage_id,npc,job.first_carrier,job.source_city,job.hub,
        job.destination_city,job.product_id,job.order_origin,job.quantity,job.capacity_used,job.goods_amount,
        job.first_reward,job.second_reward,job.storage_fee,job.reserved_reward if phase != "deliver" else 0.0])

func mixed_movement(w, npc: Dictionary, movement: Dictionary, phase: String) -> void:
    row("mixed_movements",[w.day,phase,movement.movement_id,npc.id,movement.source_city,movement.destination_city,
        movement.departure_day,movement.arrival_day,movement.jobs.size(),movement.capacity_used,npc.cap,
        movement.travel_cost.total,movement.get("recirculation_travel",{}).get("paid",0.0)])
    if phase == "depart":
        flag(npc,"departed",true)
        flag(npc,"depart_kind","mixed")
        flag(npc,"execution","mixed")
    elif phase == "arrive":
        flag(npc,"arrived",true)
        flag(npc,"arrive_kind","mixed")

func mixed_freight(w, npc: Dictionary, job: Dictionary, phase: String, before: Array = [], net: Variant = null, record_market: bool = true) -> void:
    row("mixed_jobs",[w.day,phase,job.movement_id,job.job_id,npc.id,job.source_city,job.destination_city,
        job.product_id,job.order_origin,job.get("buy_order_id"),job.get("sell_order_id"),job.order_created_day,
        job.accepted_day,job.arrival_day,job.planned_qty,job.quantity,job.capacity_used,job.goods_amount,job.reward,
        job.goods_payer[1],job.reward_payer[1],Finance.commercial_escrow(npc,job,"goods")[1],
        before[0] if not before.is_empty() else null,before[1] if not before.is_empty() else null,
        net,job.basic_reward])
    if record_market and phase in ["accepted","delivered"]:
        var city: String = job.source_city if phase == "accepted" else job.destination_city
        var key := "npc_out" if phase == "accepted" else "npc_in"
        ledger.product(city,job.product_id,key,job.quantity)
        flow(city,key,job.quantity)

func dual_candidate(on_day: int, npc: String, src: String, dst: String, pid: String,
        stage: String, result: Array) -> void:
    var columns := [on_day, npc, src, dst, pid, stage]
    columns.append_array(result)
    row("dual_candidates", columns)

func observe_purchase_open(on_day: int, city: String, pid: String, desired: int) -> void:
    if purchase_morning_day != on_day:
        purchase_morning_day = on_day
        purchase_morning.clear()
    purchase_morning[city + "/" + pid] = desired

func purchase_gap(on_day: int, src: String, dst: String, pid: String, need: int,
        order: Dictionary, qty: int) -> void:
    var key := "%s/%s/%s" % [src, dst, pid]
    if purchase_gaps.get(key) == on_day:
        return
    purchase_gaps[key] = on_day
    var desired: int = order.get("desired_qty", 0)
    if purchase_morning_day == on_day:
        desired = purchase_morning.get(dst + "/" + pid, desired)
    var kind := "unissued" if desired == 0 else "open_cap"
    if desired > 0 and order.is_empty():
        kind = "fully_allocated"
    row("purchase_gaps", [on_day, src, dst, pid, kind,
        need, desired, order.get("open_qty", 0), qty])

func row(table: String, values: Array) -> void:
    if not active:
        return
    var cells := PackedStringArray()
    for v in values:
        cells.append(str(v) if v != null else "")
    files[table].store_csv_line(cells)

func add(group: String, field: String, value: float) -> void:
    if not totals.has(group):
        totals[group] = {}
    totals[group][field] = totals[group].get(field,0.0) + value

func flow(c: String, field: String, q: float) -> void:
    var k := c + "/" + field
    flows[k] = flows.get(k,0.0) + q

func flag(t: Dictionary, field: String, value) -> void:
    if not flags.has(t.id):
        flags[t.id] = {}
    flags[t.id][field] = value

func reject(t: Dictionary, stage: String, reason: String) -> void:
    var k: String = "/".join([t.id,t.role,stage,reason])
    rejects[k] = rejects.get(k,0) + 1
    add("reject/" + stage,reason,1)
    if stage == "execution":
        flag(t,"execution",reason)

func journey(t, src, dst, pid) -> Dictionary:
    sequence += 1
    return {"id":sequence,"npc":t.id,"role":t.role,"src":src,"dst":dst,"pid":pid}

func trade_row(j, phase, day, qty, gross, tax, profit, status) -> void:
    row("npc_trades",[j.id,phase,day,j.npc,j.role,j.src,j.dst,j.pid,j.get("planned"),qty,j.get("estimate"),j.get("purchase"),j.get("travel"),j.get("toll"),j.get("tax"),j.get("total"),gross,tax,profit,status])

func depart(day, t, plan, qty, purchase, cost) -> void:
    ledger.product(t.city,plan.pid,"npc_out",qty)
    ledger.value(t.city,"npc_purchase_value",purchase)
    ledger.account(t.dest,"travel_income",cost.get("public_total",cost.total))
    var j := journey(t,t.city,t.dest,plan.pid)
    j.merge({"planned":plan.qty,"estimate":plan.profit,"purchase":purchase,"travel":cost.travel,"toll":cost.toll,"tax":cost.tax,"total":cost.total})
    journeys[t.id + "/" + plan.pid] = j
    trade_row(j,"depart",day,qty,null,null,null,"open")
    flag(t,"departed",true)
    flag(t,"execution","departed")
    flow(t.city,"npc_out",qty)
    add("npc_out/" + j.src + "/" + j.dst,j.pid,qty)

func sell(day, t, pid, qty, gross, tax, unsold: int = 0, stage: String = "arrive") -> void:
    ledger.product(t.city,pid,"npc_in",qty)
    ledger.value(t.city,"npc_sale_value",gross)
    ledger.account(t.city,"npc_sale_tax",tax)
    var key: String = t.id + "/" + pid
    var j: Dictionary = journeys.get(key,{})
    if j.is_empty():
        j = journey(t,"",t.city,pid)
    var profit = null
    var status := "partial"
    if j.has("purchase"):
        var net: float = float(j.get("net_sales",0.0)) + gross - tax
        if unsold > 0:
            j.net_sales = net
        else:
            profit = net - j.purchase - j.total
            status = "complete"
            add("trade","planned_profit",j.estimate)
            add("trade","net_profit",profit)
    trade_row(j,"retry" if stage == "retry" else "arrive",day,qty,gross,tax,profit,status)
    add("trade",status,1)
    add("npc_in/" + j.src + "/" + j.dst,pid,qty)
    flow(t.city,"npc_in",qty)
    if unsold == 0:
        journeys.erase(key)

func shipment(day, route, src, dst, pid, q, received, keep) -> void:
    ledger.product(src,pid,"water_out",q)
    ledger.product(dst,pid,"water_in",received)
    ledger.product(src,pid,"water_loss",q-received)
    row("water_shipments",[day,route,src,dst,pid,q,received,q-received,keep])
    flow(src,"water_out",q)
    flow(dst,"water_in",received)
    flow(route,"received",received)
    add("water/" + src + "/" + dst,pid,q)

func water(day, route, capacity, left, status) -> void:
    var q: float = capacity-left
    var received: float = flows.get(route+"/received",0)
    row("water_daily",[day,route,capacity,q,received,q-received,q/capacity,status])
    add("route/"+route,"capacity",capacity)
    add("route/"+route,"shipped",q)
    add("route/"+route,"lost",q-received)

func imported(day,c,p,q,net) -> void:
    ledger.product(c,p,"imported",q)
    row("port_imports",[day,c,p,q,q-net,net])
    add("imports/"+c+"/"+p,"gross",q)
    add("imports/"+c+"/"+p,"absorbed",q-net)

func industry(day,c,ind,desired,actual) -> void:
    row("industry_daily",[day,c,ind.industry_id,ind.out_pid,desired,actual,ind.last_util])
    add("industry/"+c+"/"+ind.industry_id,"utilization_sum",ind.last_util)
    add("industry/"+c+"/"+ind.industry_id,"days",1)

func input_used(day,c,ind,p,required,available,used) -> void:
    ledger.product(c,p,"industry_required_full",required)
    ledger.product(c,p,"industry_input",minf(available,used))
    var shortage := maxf(0,required-available)
    var available_ratio := clampf(available / required, 0.0, 1.0) if required > 0.0 else 1.0
    var used_ratio := clampf(used / required, 0.0, 1.0) if required > 0.0 else 1.0
    var limiting := available_ratio < 1.0 and is_equal_approx(available_ratio, ind.last_util)
    row("industry_inputs",[day,c,ind.industry_id,p,required,available,used,shortage,
        available_ratio,used_ratio,limiting])
    if shortage > 0:
        add("input/"+c+"/"+ind.industry_id+"/"+p,"short_days",1)
        add("input/"+c+"/"+ind.industry_id+"/"+p,"short_qty",shortage)

var carrier_legs := {}
var partial_legs := {}
var waiting_followup := {}

func _carrier_row(tid, job, phase, day, status, cost = {}, net = null, success = null) -> void:
    var arriving: bool = phase == "arrive"
    var departing: bool = phase == "depart"
    var id := "%s-%d" % [tid, job.departure_day]
    if job.movement_kind == "empty":
        row("npc_empty_moves", [id,phase,day,tid,job.source_city,job.destination_city,job.days,cost.get("total"),success,status])
        return
    var absorbed = null
    if arriving:
        absorbed = job.quantity - net
    row("npc_deliveries", [id,phase,day,tid,job.commissioner_type,job.commissioner_id,
        job.source_city,job.destination_city,job.product_id,job.planned_qty,job.quantity,
        job.capacity_used,job.days,job.reserved_reward if departing else null,
        job.reserved_reward if arriving else null,cost.get("travel"),cost.get("toll"),
        cost.get("tax"),cost.get("total"),job.quantity if arriving else null,absorbed,net,status,
        job.get("settlement_model","legacy"), job.commissioner_id, job.get("goods_unit_price"),
        job.get("reserved_goods") if departing else null, job.get("reserved_goods") if arriving else null])

func npc_recirculation_payment(day: int, npc: Dictionary, city: String, kind: String,
        job_id: String, cost: Dictionary, cash_before, status: String = "settled") -> void:
    var waived: float = cost.quoted - cost.paid if status == "settled" else 0.0
    var cash_after = npc.cash if cash_before != null else null
    row("finance_npc_recirculation_daily", [day,npc.id,npc.role,city,kind,job_id,cost.quoted,
        cost.paid,waived,cash_before,cash_after,null,null,null,status,cost.private_paid,cost.public_paid])
    if status != "settled":
        return
    if kind in ["commission", "empty", "mixed"]:
        ledger.account(city, "travel_income", cost.public_paid)
    for group in ["npc/"+npc.id, "role/"+npc.role, "recirculation/city/"+city]:
        add(group,kind+"_quoted",cost.quoted)
        add(group,kind+"_paid",cost.paid)
        add(group,kind+"_waived",waived)
        add(group,"recirculation_private",cost.private_paid)
        add(group,"recirculation_public",cost.public_paid)
        if waived > 0.0:
            add(group,kind+"_shortages",1)
            if not totals[group].has("recirculation_first_shortage_day"):
                totals[group]["recirculation_first_shortage_day"] = day

func public_spending_cycle(day: int, city: String, mode: String, rank: int, roads: int, level: int,
        reserve: float, entries: Array, funds: Variant, private_balance: Variant, settled: bool) -> void:
    var group: String = "public_spending/" + city
    var shortage := false
    for item in entries:
        var kind: String = item[0]
        var quote = item[1] if is_finite(item[1]) else null
        var paid: float = item[2] if settled else 0.0
        var unpaid = quote - paid if settled else null
        var status := "rejected"
        if settled:
            status = "shortage" if unpaid > 0.0 else "settled"
            shortage = shortage or unpaid > 0.0
            ledger.account(city, kind, paid)
            add(group, kind + "_quoted", quote)
            add(group, kind + "_paid", paid)
            add(group, kind + "_unpaid", unpaid)
        row("finance_public_spending_daily", [day,city,mode,rank,roads,level,kind,quote,paid,unpaid,
            funds,funds-paid if settled else funds,private_balance,
            private_balance+paid if settled else private_balance,reserve,status])
        if settled:
            funds -= paid
            private_balance += paid
    if not settled:
        add(group, "rejected_cycles", 1)
        return
    add(group, "cycles", 1)
    var info: Dictionary = totals[group]
    var streak: int = info.get("shortage_streak", 0) + 1 if shortage else 0
    info["shortage_streak"] = streak
    info["max_shortage_streak"] = maxi(info.get("max_shortage_streak", 0), streak)
    if shortage:
        add(group, "shortage_cycles", 1)
        if not info.has("first_shortage_day"):
            info["first_shortage_day"] = day

func carrier_depart(t: Dictionary, job: Dictionary, cost: Dictionary) -> void:
    carrier_legs[t.id] = job.duplicate()
    carrier_legs[t.id]["recirculation_quote_ref"] = cost.total
    if not job.has("recirculation_travel"):
        var reference := {"quoted":cost.total,"paid":0.0,"private_paid":0.0,"public_paid":0.0}
        npc_recirculation_payment(job.departure_day, t, job.destination_city, job.movement_kind,
            "%s@%d" % [t.id,job.departure_day], reference, null, "reference_only")
    _carrier_row(t.id,job,"depart",job.departure_day,"open",cost)
    flag(t,"departed",true)
    flag(t,"depart_kind",job.movement_kind)
    flag(t,"execution",job.movement_kind)
    add("carrier/"+t.id,job.movement_kind+"_departures",1)
    if job.movement_kind == "commission":
        ledger.product(job.source_city,job.product_id,"npc_out",job.quantity)
        if not job.has("settlement_model"):
            ledger.account(job.source_city,"commission_reserved",job.reward)
            flow(job.source_city,"reward_spent",job.reward)
            add("funds/"+job.source_city,"spent",job.reward)
        flow(job.source_city,"npc_out",job.quantity)
        add("carrier_out/"+job.source_city+"/"+job.destination_city,job.product_id,job.quantity)

func carrier_arrive(t: Dictionary, job: Dictionary, day: int, net: float) -> void:
    var status := "partial" if partial_legs.has(t.id) else "complete"
    partial_legs.erase(t.id)
    _carrier_row(t.id,job,"arrive",day,status,{},net)
    var departure: Dictionary = carrier_legs.get(t.id, {})
    carrier_legs.erase(t.id)
    flag(t,"arrive_kind",job.movement_kind)
    if job.movement_kind == "empty":
        waiting_followup[t.id] = job.duplicate()
    else:
        var booked: Dictionary = job.get("recirculation_travel", {})
        var quote = booked.get("quoted", departure.get("recirculation_quote_ref"))
        var net_quote = job.reward - quote if quote != null else null
        var net_paid: float = job.reward - booked.get("paid", 0.0)
        row("finance_npc_recirculation_daily", [day,t.id,t.role,job.destination_city,"commission_arrival",
            "%s@%d" % [t.id,job.departure_day],null,null,null,null,null,job.reward,net_quote,net_paid,status,null,null])
        for group in ["npc/"+t.id, "role/"+t.role]:
            add(group,"recirculation_rewards",job.reward)
            add(group,"commission_net_paid",net_paid)
            if net_quote != null:
                add(group,"commission_net_quote",net_quote)
                add(group,"commission_quoted_jobs",1)
                add(group,"commission_quote_loss_jobs",int(net_quote < 0.0))
        ledger.product(job.destination_city,job.product_id,"npc_in",job.quantity)
        if not job.has("settlement_model"):
            ledger.account(job.source_city,"reward_paid",job.reward)
            add("funds/"+job.source_city,"paid",job.reward)
        flow(job.destination_city,"npc_in",job.quantity)
        add("carrier/"+t.id,"reward_paid",job.reward)
        add("carrier_in/"+job.source_city+"/"+job.destination_city,job.product_id,job.quantity)

func carrier_decision(t: Dictionary, day: int, loaded: bool) -> void:
    flag(t,"decision","selected" if loaded else "no_commission")
    if not loaded and flags[t.id].get("funds_limited",false):
        flow(t.city,"unassigned_funds_days",1)
    if waiting_followup.has(t.id):
        _carrier_row(t.id,waiting_followup[t.id],"decision",day,"assessed",{},null,loaded)
        waiting_followup.erase(t.id)
        add("carrier/"+t.id,"empty_assessed",1)
        add("carrier/"+t.id,"empty_success",int(loaded))

func _record_city_funds(w, c, reserved: float) -> void:
    var funds: float = w.cities[c].funds
    var account: Dictionary = totals["funds/"+c]
    account.minimum = minf(account.minimum,funds)
    account.final = funds
    account.reserved = reserved
    if funds <= 0 and not account.has("first_zero_day"):
        account.first_zero_day = w.day
    var rejects_today: int = flows.get(c+"/funds_rejections",0)
    var unassigned: int = flows.get(c+"/unassigned_funds_days",0)
    if rejects_today > 0 and not account.has("first_funds_rejection_day"):
        account.first_funds_rejection_day = w.day
    add("funds/"+c,"rejected_candidates",rejects_today)
    add("funds/"+c,"unassigned_funds_days",unassigned)
    row("city_funds_daily",[w.day,c,funds,flows.get(c+"/reward_spent",0),reserved,rejects_today,unassigned])

func commission_candidate(npc_id: String, stage: String, pid: String, quantity: int, capacity: int) -> void:
    var key := "%s/%s/%s" % [npc_id, stage, pid]
    if not commission_candidates.has(key):
        commission_candidates[key] = [0, 0, 0]
    var totals_for_key: Array = commission_candidates[key]
    totals_for_key[0] += 1
    totals_for_key[1] += quantity
    totals_for_key[2] += capacity

func _logistics_day(w) -> void:
    var incoming: Dictionary = w._classified_incoming_cargo()
    var month: int = w.get_calendar().month
    for city in w.cities:
        var industry: Dictionary = w._city_industry_demand(city)
        var arrivals: Dictionary = incoming.get(city, {})
        var keys: Dictionary = w.stock[city].duplicate()
        keys.merge(industry)
        keys.merge(arrivals)
        keys.merge(w._demand.city_overrides.get(city, {}))
        keys.merge(w.backlog.get(city, {}))
        for pid in keys:
            if not w.products.has(pid):
                continue
            var snapshot: Dictionary = w._logistics_demand_snapshot(city, pid,
                industry.get(pid, {}), arrivals.get(pid, {}), month)
            var values := [w.day, city, pid]
            for field in LOGISTICS_FIELDS:
                values.append(snapshot[field])
            values.append(ledger.products.get(city, {}).get(pid, {}).get("release", 0.0))
            row("logistics_demand_daily", values)

func close_day(w) -> void:
    if detail:
        _logistics_day(w)
    for key in commission_candidates:
        var values: Array = [w.day]
        values.append_array(key.split("/"))
        values.append_array(commission_candidates[key])
        row("commission_candidates_daily", values)
    commission_candidates.clear()
    ledger.close_day(w,self)
    finance.close_day(w,self)
    for k in rejects:
        var cols: Array = [w.day]
        cols.append_array(k.split("/"))
        cols.append(rejects[k])
        row("npc_rejections",cols)
    var reserved := {}
    for t in w.traders:
        var f: Dictionary = flags.get(t.id,{})
        var departed: bool = f.get("departed",false)
        var arrived: bool = f.get("arrived",false)
        var kind: String = t.get("carrier_job",{}).get("movement_kind","trade" if t.enroute else "stay")
        if kind == "commission":
            var job: Dictionary = t.carrier_job
            if not job.has("settlement_model"):
                reserved[job.source_city] = reserved.get(job.source_city,0.0) + job.reserved_reward
        row("npc_daily",[w.day,t.id,t.role,t.city,t.dest,t.enroute,departed,arrived,t.cash,w._cargo_used(t.duplicate()),t.cap,f.get("decision","enroute"),f.get("execution","none"),kind,f.get("depart_kind","trade" if departed else ""),f.get("arrive_kind","trade" if arrived else "")])
        var key: String = "npc/"+t.id
        totals[key].cash = t.cash
        totals[key].min_cash = minf(totals[key].min_cash,t.cash)
        for group in [key,"role/"+t.role]:
            add(group,"observations",1)
            add(group,"departures",int(departed))
            add(group,"arrivals",int(arrived))
            add(group,"moving",int(t.enroute))
            add(group,"staying",int(not t.enroute))
    for c in w.cities:
        _record_city_funds(w,c,reserved.get(c,0.0))
        var count := 0
        var qty := 0
        var empty := 0
        var background := 0.0
        var backlog := 0.0
        for p in w.stock[c]:
            var r: Dictionary = w.stock[c][p]
            var debt: float = w.backlog.get(c,{}).get(p,0)
            backlog += debt
            var scope: String = scopes.get(p,"player")
            if scope == "player":
                var available := floori(r.qty)
                count += int(available >= 1)
                qty += available
                empty += int(available < 1)
            else:
                background += r.qty
            if detail:
                row("product_daily",[w.day,c,p,r.qty,r.target,w._target_eff(c,p,r.target),w.get_mid_price(c,p),w.get_bid_price(c,p),w.get_ask_price(c,p),debt,scope])
        row("city_daily",[w.day,c,count,qty,background,empty,backlog,flows.get(c+"/npc_in",0),flows.get(c+"/npc_out",0),flows.get(c+"/water_in",0),flows.get(c+"/water_out",0)])
        var market := {"buyable":count,"qty":qty,"stockouts":empty,"backlog":backlog}
        if not totals.has("city_first/"+c):
            totals["city_first/"+c] = market
        totals["city_last/"+c] = market
    flags.clear()
    flows.clear()
    rejects.clear()
    for table in files:
        files[table].flush()
        if files[table].get_error() != OK or files[table].get_length() != files[table].get_position():
            fail("CSV書き込み失敗: "+table)
            return
    meta.last_day = w.day
    meta.days += 1
    report_file("session",meta)

func summary(w = null) -> String:
    if path.is_empty() or not error.is_empty():
        return ""
    var unfinished := final_unfinished
    var finance_pending: Dictionary = finance.final_pending
    if active and w != null:
        unfinished = ledger.unfinished(w)
        finance_pending = finance.unfinished(w)
    report_file("summary",{"session":meta,"totals":totals,"pending":journeys.values(),"pending_carriers":carrier_legs,"awaiting_empty_decision":waiting_followup,"economic_flows":ledger.report(unfinished),"finance":finance.report(finance_pending)})
    return ProjectSettings.globalize_path(path+"/summary.txt") if error.is_empty() else ""

func finish(reason: String, w = null) -> void:
    if not active:
        return
    if w != null:
        for t in w.traders:
            var job: Dictionary = t.get("carrier_job", {})
            if job.get("movement_kind") == "mixed":
                mixed_movement(w,t,job,"pending")
                for item in job.jobs:
                    mixed_freight(w,t,item,"pending")
            if job.has("job_id"):
                purchase_event(w, t, job, "pending")
    for tid in carrier_legs:
        _carrier_row(tid,carrier_legs[tid],"end",meta.last_day,"pending")
    for tid in waiting_followup:
        _carrier_row(tid,waiting_followup[tid],"end",meta.last_day,"awaiting_decision")
    for j in journeys.values():
        trade_row(j,"end",meta.last_day,null,null,null,null,"pending")
    for table in files:
        files[table].flush()
        if files[table].get_error() != OK or files[table].get_length() != files[table].get_position():
            fail("CSV書き込み失敗: "+table)
            return
    meta.end_reason = reason
    report_file("session",meta)
    if w != null:
        final_unfinished = ledger.unfinished(w)
        finance.final_pending = finance.unfinished(w)
    summary()
    active = false
    files.clear()


func external_trade(event: Dictionary, w) -> void:
    var city := Finance.account("city_private", event.city_id)
    var market := Finance.account("external", event.market_id)
    var context := [event.city_id, event.pid, event.executed, event.route_id]
    if event.direction == "import":
        finance.value_transfer(w, self, city, market, "external_import", event.unit_price_ref, context)
    else:
        finance.value_transfer(w, self, market, city, "external_export", event.unit_price_ref, context)
    row("external_trade_daily",_external_columns(event,EXTERNAL_FIELDS))
    var field := "external_import" if event.direction == "import" else "external_export"
    ledger.product(event.city_id,event.pid,field,event.executed)
    ledger.value(event.city_id,field+"_value_ref",event.value_ref)
    add("external/"+event.route_id,event.direction+"_qty",event.executed)
    add("external/"+event.route_id,event.direction+"_value_ref",event.value_ref)
    add("external/"+event.route_id,"status_"+event.status,1)

func external_routes(routes: Array[Dictionary]) -> void:
    for route in routes:
        row("external_route_daily",_external_columns(route,EXTERNAL_ROUTE_FIELDS))
        if route.scheduled and route.enabled:
            add("external/"+route.route_id,"scheduled_capacity",route.effective_capacity)
            add("external/"+route.route_id,"capacity_used",route.capacity_used)

func _external_columns(values: Dictionary, fields: Array) -> Array:
    var cells := []
    for field in fields:
        cells.append(values.get(field))
    return cells
