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
    meta = {"schema_version":14,"session_id":path.get_file(),"start_time":stamp,"start_day":w.day,"last_day":w.day,"days":0,"detail":detail,"end_reason":"open","error":"","sha":"unknown","seed":"unknown","cities":w.cities.size(),"products":w.products.size(),"npcs":w.traders.size(),"industries":industry_count,"routes":w.water_routes.size(),"ports":w.enable_ports,"water":w.enable_water_logistics,"imports":w.enable_port_imports,"event_dice":w.use_event_dice,"travel_events":w.enable_travel_events}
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
    meta["effective_purchase_demand"] = "demand_v1" if w.order_mode == "purchase_v1" else ""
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
    headers["purchase_gaps"] = "day,source,destination,pid,kind,latest_need,morning_qty,open_qty,latest_physical_qty"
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
        after: int = 0, sell_assigned: int = 0, net: float = 0.0, need: Variant = null) -> void:
    row("purchase_jobs", [w.day, event, job.job_id, job.buy_order_id, job.get("sell_order_id", ""),
        t.id, job.source_city, job.destination_city, job.product_id, job.quantity,
        job.order_created_day, job.accepted_day, job.get("arrival_day", job.departure_day + job.days),
        job.goods_amount, job.goods_unit_price, job.reward, job.goods_payer[1], job.reward_payer[1],
        Finance.commercial_escrow(t, job, "goods")[1], before, after, sell_assigned, net, need])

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
    add