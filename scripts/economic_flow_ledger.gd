extends RefCounted

const PRODUCTION := ["base_capacity","base_produced","release","industry_output","industry_input","industry_required_full"]
const INFLOWS := ["imported","external_import","random_supply","emergency_supply","other_external_in"]
const DEMAND := ["household_demand","port_demand","total_demand","market_consumed","unmet","household_consumed","unregistered_demand"]
const BACKLOG := ["backlog_added","backlog_decay","backlog_absorbed","deferred_repaid","deferred_discarded"]
const TRANSFERS := ["npc_out","npc_in","water_out","water_in","player_buy","player_sell"]
const OTHER := ["water_loss","decay_loss","contract_delivered","stall_sold","stall_expired","travel_event_loss","other_external_out","external_export","debug_adjustment"]
const STOCK_FIELDS := ["market","buffer","npc","player","stall","warehouse"]
const MARKET_FIELDS := ["market","buffer","backlog"]
const ACCOUNT_FIELDS := ["funds","treasury","escrow"]
const ACCOUNT_FLOWS := ["npc_sale_tax","player_sale_tax","travel_income","escort_income","stall_tax","commission_reserved","other_actual_in","other_actual_out","reward_paid"]
const PUBLIC_SPENDING_FLOWS := ["public_admin", "public_maintenance", "public_discretionary"]
const ACTIVITY_FIELDS := ["local_consumption_value","industry_output_value","industry_input_value","commission_dispatch_value","commission_delivery_value","npc_purchase_value","npc_sale_value","player_purchase_value","player_sale_value","water_dispatch_value","water_received_value","import_value","port_demand_value","stall_sale_value","external_import_value_ref","external_export_value_ref"]
const CITY_FLOWS := PRODUCTION + INFLOWS + DEMAND + BACKLOG + TRANSFERS + OTHER
const WORLD_FLOWS := PRODUCTION + INFLOWS + DEMAND + BACKLOG + OTHER
const TABLE_PRODUCT := "product_balance_daily"
const TABLE_CITY := "city_product_flows_daily"
const TABLE_ACCOUNTS := "city_accounts_daily"
const TABLE_ACTIVITY := "city_activity_daily"

var opening := {}
var products := {}
var accounts := {}
var activity := {}
var product_totals := {}
var regional_totals := {}
var account_totals := {}
var max_residual := {}
var checkpoints := {}

func _columns(fields: Array) -> Array:
    var cols := []
    for field in fields:
        cols.append_array(["opening_" + field, "closing_" + field])
    return cols

func headers() -> Dictionary:
    return {
        TABLE_PRODUCT:",".join(["day","pid"] + _columns(STOCK_FIELDS) + WORLD_FLOWS + ["residual"]),
        TABLE_CITY:",".join(["day","city_id","province","pid","opening_registered","registered"] + _columns(MARKET_FIELDS) + CITY_FLOWS + ["market_residual","buffer_residual","backlog_residual","closing_mid"]),
        TABLE_ACCOUNTS:",".join(["day","city_id"] + _columns(ACCOUNT_FIELDS) + ACCOUNT_FLOWS + ["funds_residual","treasury_residual","escrow_residual"] + PUBLIC_SPENDING_FLOWS),
        TABLE_ACTIVITY:",".join(["day","city_id"] + ACTIVITY_FIELDS + ["industry_value_added_proxy"])
    }

func product(city: String, pid: String, field: String, amount: float) -> void:
    if amount == 0:
        return
    if not products.has(city):
        products[city] = {}
    if not products[city].has(pid):
        products[city][pid] = {}
    _add(products[city][pid],field,amount)

func account(city: String, field: String, amount: float) -> void:
    if not accounts.has(city):
        accounts[city] = {}
    _add(accounts[city],field,amount)

func value(city: String, field: String, amount: float) -> void:
    if not activity.has(city):
        activity[city] = {}
    _add(activity[city],field,amount)

func at_mid(w, city: String, pid: String, field: String, qty: float) -> void:
    if qty != 0 and w.products.has(pid) and w.price.has(city):
        value(city,field,qty*w.get_mid_price(city,pid))

func cargo_adjustment(city: String, before: Dictionary, after: Dictionary) -> void:
    for pid in _union(before,after):
        product(city,pid,"debug_adjustment",float(after.get(pid,0)) - float(before.get(pid,0)))

func _add(target: Dictionary, field: String, amount: float) -> void:
    target[field] = target.get(field,0.0) + amount

func _union(a: Dictionary, b: Dictionary) -> Dictionary:
    var keys := a.duplicate()
    keys.merge(b)
    return keys

func _sum(data: Dictionary, keys: Array) -> float:
    var result := 0.0
    for key in keys:
        result += data.get(key,0)
    return result

func _pair(before: Dictionary, after: Dictionary, keys: Array) -> Array:
    var out := []
    for key in keys:
        out.append(before.get(key,0))
        out.append(after.get(key,0))
    return out

func _values(row: Dictionary, keys: Array) -> Array:
    var out := []
    for key in keys:
        out.append(row.get(key,0))
    return out

func snapshot(w) -> Dictionary:
    var cities := {}
    var holdings := {}
    var balances := {}
    for pid in w.products:
        holdings[pid] = {}
    for city in w.cities:
        balances[city] = {"funds":w.cities[city].funds,"treasury":w.cities[city].get("treasury",0)}
        var markets: Dictionary = w.stock.get(city,{})
        var buffers: Dictionary = w._supply_sched.get(city,{})
        var debt: Dictionary = w.backlog.get(city,{})
        var records := {}
        for pid in _union(_union(markets,buffers),debt):
            records[pid] = {"registered":markets.has(pid),"market":markets.get(pid,{}).get("qty",0),
                "buffer":buffers.get(pid,{}).get("buf",0),"backlog":debt.get(pid,0)}
            if holdings.has(pid):
                _add(holdings[pid],"market",records[pid].market)
                _add(holdings[pid],"buffer",records[pid].buffer)
        cities[city] = records
        for pid in w.stalls.get(city,{}):
            if holdings.has(pid):
                _add(holdings[pid],"stall",w.stalls[city][pid].qty)
    for npc in w.traders:
        for pid in npc.cargo:
            if holdings.has(pid):
                _add(holdings[pid],"npc",npc.cargo[pid])
        var job: Dictionary = npc.get("carrier_job",{})
        if job.get("movement_kind") == "commission" and not job.has("settlement_model") and balances.has(job.commissioner_id):
            _add(balances[job.commissioner_id],"escrow",job.reserved_reward)
    for pid in w.player.get("cargo",{}):
        if holdings.has(pid):
            _add(holdings[pid],"player",w.player.cargo[pid])
    for entry in w._warehouse.book.entries.values():
        if entry.kind != "reservation":
            _add(holdings[entry.pid],"warehouse",entry.qty)
    return {"day":w.day,"cities":cities,"holdings":holdings,"balances":balances}

func _track_residual(field: String, residual: float) -> void:
    max_residual[field] = maxf(max_residual.get(field,0),absf(residual))

func _accumulate(buckets: Dictionary, id: String, flow: Dictionary, fields: Array, before: Dictionary = {}, after: Dictionary = {}, stocks: Array = []) -> void:
    if not buckets.has(id):
        buckets[id] = {}
        for field in stocks:
            buckets[id]["opening_" + field] = before.get(field,0)
    var bucket: Dictionary = buckets[id]
    for field in fields:
        _add(bucket,field,flow.get(field,0))
    for field in stocks:
        bucket["closing_" + field] = after.get(field,0)

func close_day(w, telemetry) -> void:
    var closing := snapshot(w)
    var world_flows := {}
    var regional := {}
    var regional_open := {}
    var regional_close := {}
    var regional_keys := CITY_FLOWS + ["market_residual","buffer_residual","backlog_residual"]
    for city in w.cities:
        var before: Dictionary = opening.cities[city]
        var after: Dictionary = closing.cities[city]
        var by_product: Dictionary = products.get(city,{})
        var province: String = w.cities[city].province
        for pid in _union(_union(before,after),by_product):
            var a: Dictionary = before.get(pid,{})
            var b: Dictionary = after.get(pid,{})
            var flow: Dictionary = by_product.get(pid,{})
            if not a.get("registered",false) and not b.get("registered",false) and flow.is_empty() and a == b:
                continue
            var market_change := _sum(flow,INFLOWS + ["release","industry_output","npc_in","water_in","player_sell"]) - _sum(flow,["industry_input","market_consumed","backlog_absorbed","npc_out","water_out","player_buy","external_export"])
            flow["market_residual"] = b.get("market",0) - a.get("market",0) - market_change
            flow["buffer_residual"] = b.get("buffer",0) - a.get("buffer",0) - flow.get("base_produced",0) + flow.get("release",0)
            flow["backlog_residual"] = b.get("backlog",0) - a.get("backlog",0) - flow.get("backlog_added",0) + _sum(flow,["backlog_decay","backlog_absorbed","deferred_repaid","deferred_discarded"])
            for field in ["market_residual","buffer_residual","backlog_residual"]:
                _track_residual(field,flow[field])
            var mid = null
            if b.get("registered",false) and w.products.has(pid):
                mid = w.get_mid_price(city,pid)
            telemetry.row(TABLE_CITY,[w.day,city,province,pid,a.get("registered",false),b.get("registered",false)] + _pair(a,b,MARKET_FIELDS) + _values(flow,regional_keys) + [mid])
            _accumulate(world_flows,pid,flow,WORLD_FLOWS)
            var region_id: String = province + "/" + pid
            _accumulate(regional,region_id,flow,regional_keys)
            if not regional_open.has(region_id):
                regional_open[region_id] = {}
                regional_close[region_id] = {}
            for field in MARKET_FIELDS:
                _add(regional_open[region_id],field,a.get(field,0))
                _add(regional_close[region_id],field,b.get(field,0))
        _close_account(telemetry,w.day,city,opening.balances[city],closing.balances[city])
    for id in regional:
        _accumulate(regional_totals,id,regional[id],regional_keys,regional_open[id],regional_close[id],MARKET_FIELDS)
    for pid in w.products:
        var a: Dictionary = opening.holdings[pid]
        var b: Dictionary = closing.holdings[pid]
        var flow: Dictionary = world_flows.get(pid,{})
        var net := _sum(flow,INFLOWS + ["base_produced","industry_output","debug_adjustment"]) - _sum(flow,["market_consumed","industry_input","backlog_absorbed"] + OTHER.slice(0,OTHER.size()-1))
        var residual := _sum(b,STOCK_FIELDS) - _sum(a,STOCK_FIELDS) - net
        _track_residual("product",residual)
        flow["residual"] = residual
        telemetry.row(TABLE_PRODUCT,[w.day,pid] + _pair(a,b,STOCK_FIELDS) + _values(flow,WORLD_FLOWS) + [residual])
        _accumulate(product_totals,pid,flow,WORLD_FLOWS + ["residual"],a,b,STOCK_FIELDS)
    var elapsed: int = telemetry.meta.days + 1
    if elapsed in [7,14,30,60,120,240,360]:
        checkpoints[str(elapsed)] = {"day":w.day,"products":product_totals.duplicate(true),
            "accounts":account_totals.duplicate(true),"regions":regional_totals.duplicate(true),"max_residual":max_residual.duplicate()}
    opening = closing
    products.clear()
    accounts.clear()
    activity.clear()

func _close_account(telemetry, day: int, city: String, before: Dictionary, after: Dictionary) -> void:
    var flow: Dictionary = accounts.get(city,{})
    var vals: Array = [day,city] + _pair(before,after,ACCOUNT_FIELDS) + _values(flow,ACCOUNT_FLOWS)
    var funds_net := _sum(flow,["npc_sale_tax","player_sale_tax","travel_income","escort_income","other_actual_in"]) - _sum(flow,["commission_reserved","other_actual_out"] + PUBLIC_SPENDING_FLOWS)
    var residuals := [after.funds - before.funds - funds_net,
        after.treasury - before.treasury - flow.get("stall_tax",0),
        after.get("escrow",0) - before.get("escrow",0) - flow.get("commission_reserved",0) + flow.get("reward_paid",0)]
    var names := ["funds_residual","treasury_residual","escrow_residual"]
    for i in names.size():
        _track_residual(names[i],residuals[i])
        flow[names[i]] = residuals[i]
    telemetry.row(TABLE_ACCOUNTS,vals + residuals + _values(flow,PUBLIC_SPENDING_FLOWS))
    var values: Dictionary = activity.get(city,{})
    values["industry_value_added_proxy"] = values.get("industry_output_value",0) - values.get("industry_input_value",0)
    telemetry.row(TABLE_ACTIVITY,[day,city] + _values(values,ACTIVITY_FIELDS + ["industry_value_added_proxy"]))
    flow.merge(values)
    _accumulate(account_totals,city,flow,ACCOUNT_FLOWS + PUBLIC_SPENDING_FLOWS + names + ACTIVITY_FIELDS + ["industry_value_added_proxy"],before,after,ACCOUNT_FIELDS)
    var total: Dictionary = account_totals[city]
    total["minimum_funds"] = minf(total.get("minimum_funds",before.funds),after.funds)
    if after.funds <= 0 and not total.has("first_zero_funds_day"):
        total["first_zero_funds_day"] = day

func report(unfinished: Dictionary) -> Dictionary:
    return {"products":product_totals,"regions":regional_totals,"cities":account_totals,
        "max_daily_absolute_residual":max_residual,"checkpoints":checkpoints,"unfinished_interval":unfinished}

func unfinished(w) -> Dictionary:
    var current := snapshot(w)
    return {"after_finalized_day":opening.day,"observed_day":w.day,"opening_holdings":opening.holdings,
        "current_holdings":current.holdings,"opening_accounts":opening.balances,"current_accounts":current.balances,
        "opening_markets":opening.cities,"current_markets":current.cities,
        "product_flows":products.duplicate(true),"account_flows":accounts.duplicate(true),"activity":activity.duplicate(true)}
