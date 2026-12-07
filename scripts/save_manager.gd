extends RefCounted

const OrderSystem = preload("res://scripts/order_system.gd")
const VERSION := 3
const CarrierEfficiency = preload("res://scripts/carrier_efficiency.gd")
const CarrierSearch = preload("res://scripts/carrier_search.gd")
const DemandSystem = preload("res://scripts/demand_system.gd")
const WarehouseSystem = preload("res://scripts/warehouse_system.gd")
const MixedTransport = preload("res://scripts/mixed_transport.gd")
const Finance = preload("res://scripts/finance_system.gd")
const NpcRecirculation = preload("res://scripts/npc_recirculation.gd")
const PublicSpending = preload("res://scripts/public_spending_system.gd")
const ExternalTradeSystem = preload("res://scripts/external_trade_system.gd")
const GROUPS := {
    "clock":["day","turn"],
    "player":["player","cargo_lots"],
    "economy":["stock","price","history","backlog","_shortage_ema","_supply_sched","_last_supply_day",
        "_price_reason_today","_price_reason_last_day","_price_reason_day_end","_price_reason_day_end_day",
        "_smart_stock_targets","industries","stalls","fair_active"],
    "cities":["city_funds","city_treasury"],
    "npc":["traders"],
    "world_events":["_effects_active","route_hazard_deltas","_weather","_emergency_shortage_streak","_emergency_last_day"],
    "progress":["reputation","unlocks","tutorial","contracts","_contracts_last_sweep_day","story"],
    "intel":["weekly_market_intel","weekly_last_snapshot_by_prov","weekly_prev_snapshot_by_prov","intel_provinces","weekly_reports"],
    "statistics":["supply_count_today","supply_count_total","supply_count_by_month","supply_count_by_city","supply_count_by_pid","event_log"]
}
var error := ""
var notice := ""
var demand_migration := {}

func pack(meta: Dictionary, flat: Dictionary) -> Dictionary:
    var state := {}
    for group in GROUPS:
        state[group] = {}
        for key in GROUPS[group]:
            state[group][key] = flat[key]
    return {"meta":meta,"state":state}

func fail(message: String) -> Dictionary:
    error = message
    return {}

func read(path: String) -> Dictionary:
    error = ""
    var file := FileAccess.open(path, FileAccess.READ)
    if not file:
        return fail("セーブを開けません")
    var parser := JSON.new()
    if parser.parse(file.get_as_text()) != OK or not parser.data is Dictionary:
        return fail("JSONが破損しています")
    var data: Dictionary = parser.data
    if not data.get("meta") is Dictionary or not data.get("state") is Dictionary:
        return fail("セーブの形式が不正です")
    for key in ["date","player_city","saved_at"]:
        if data.meta.has(key) and not data.meta[key] is String:
            return fail("スロット情報が不正です: " + key)
    if not number(data.meta.get("player_cash",0)) or not integer(data.meta.get("day",0),0):
        return fail("スロットの数値が不正です")
    var model = data.meta.get("demand_model","legacy")
    if model not in ["legacy","deferred_v1"]:
        return fail("未対応の需要モデルです")
    if data.meta.get("external_trade_mode","legacy") not in ExternalTradeSystem.MODES:
        return fail("未対応のMAP外交易モードです")
    if data.meta.get("external_trade_profile",ExternalTradeSystem.DEFAULT_PROFILE) not in ExternalTradeSystem.PROFILES:
        return fail("未対応のMAP外交易プロファイルです")
    var version = data.meta.get("ver")
    if not number(version) or (version != 2 and version != VERSION):
        return fail("未対応のセーブバージョンです")
    if version == VERSION:
        if not integer(data.meta.get("master_revision"), 1):
            return fail("マスターリビジョンが不正です")
        for group in GROUPS:
            if not data.state.get(group) is Dictionary:
                return fail("保存領域の欠落: " + group)
            for key in GROUPS[group]:
                if not data.state[group].has(key):
                    return fail("保存項目の欠落: " + key)
    if version == VERSION:
        var encoded_numbers = data.get("number_bits")
        if not encoded_numbers is String:
            return fail("数値精度データがありません")
        var numbers = Marshalls.base64_to_variant(encoded_numbers, false)
        var cursor := [0]
        if not numbers is Array or not restore_numbers(data.state,numbers,cursor) or cursor[0] != numbers.size():
            return fail("数値精度データが一致しません")
    if not finite_tree(data):
        return fail("数値が有限ではありません")
    return data

func write(path: String, payload: Dictionary, defaults: Dictionary, master, turns: int) -> bool:
    if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK:
        fail("保存フォルダを作成できません")
        return false
    var temp := path + ".tmp"
    var file := FileAccess.open(temp, FileAccess.WRITE)
    if not file:
        fail("一時ファイルを開けません")
        return false
    var numbers: Array = []
    collect_numbers(payload.state,numbers)
    payload["number_bits"] = Marshalls.variant_to_base64(numbers,false)
    var encoded := JSON.stringify(payload, "", false, true)
    file.store_string(encoded)
    file.flush()
    var written := file.get_error() == OK and file.get_length() == encoded.to_utf8_buffer().size()
    file.close()
    var verified := read(temp)
    if not written or verified.is_empty() or prepare(verified, defaults, master, turns).is_empty():
        fail("一時ファイルの検証に失敗しました: " + error)
        return false
    var previous := read(path)
    if not previous.is_empty() and not prepare(previous, defaults, master, turns).is_empty():
        var staging := path + ".bak.tmp"
        if DirAccess.copy_absolute(path, staging) != OK or DirAccess.rename_absolute(staging, path + ".bak") != OK:
            fail("バックアップを保全できません")
            return false
    if DirAccess.rename_absolute(temp, path) != OK:
        fail("セーブを置換できません。元ファイルまたはバックアップを確認してください")
        return false
    error = ""
    notice = ""
    return true

func number(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value))

func integer(value: Variant, minimum: int) -> bool:
    return number(value) and floor(float(value)) == float(value) and value >= minimum and value < 9007199254740992.0

# Godot 4.3's JSON reader rounds some doubles even with full_precision.
# Keep JSON values readable and also preserve each numeric leaf's Variant bits.
func collect_numbers(container: Variant, numbers: Array) -> void:
    var keys: Array = container.keys() if container is Dictionary else range(container.size())
    for key in keys:
        var value = container[key]
        if value is int or value is float:
            numbers.append(value)
        elif value is Dictionary or value is Array:
            collect_numbers(value,numbers)

func restore_numbers(container: Variant, numbers: Array, cursor: Array) -> bool:
    var keys: Array = container.keys() if container is Dictionary else range(container.size())
    for key in keys:
        var value = container[key]
        if value is int or value is float:
            if cursor[0] >= numbers.size():
                return false
            var exact = numbers[cursor[0]]
            if not number(exact) or absf(float(exact) - float(value)) > maxf(1e-12, absf(float(exact)) * 1e-12):
                return false
            container[key] = exact
            cursor[0] += 1
        elif (value is Dictionary or value is Array) and not restore_numbers(value,numbers,cursor):
            return false
    return true

func finite_tree(value: Variant) -> bool:
    if value is float:
        return is_finite(value)
    if value is Dictionary:
        for item in value.values():
            if not finite_tree(item):
                return false
    if value is Array:
        for item in value:
            if not finite_tree(item):
                return false
    return true

func prepare(data: Dictionary, defaults: Dictionary, master, turns: int) -> Dictionary:
    notice = ""
    error = ""
    var logistics_mode: Variant = data.meta.get("logistics_demand_mode", "legacy")
    var logistics_days: Variant = data.meta.get("logistics_demand_days", DemandSystem.DEFAULT_LOGISTICS_DAYS)
    if logistics_mode not in DemandSystem.LOGISTICS_MODES:
        return fail("未対応の物流需要モードです")
    if not DemandSystem.valid_logistics_days(logistics_days):
        return fail("物流需要の確保期間が不正です")
    var old: bool = data.meta.ver == 2
    var state := defaults.duplicate(true)
    if old:
        if not data.state.has("day") or not data.state.has("player") or not data.state.has("stock"):
            return fail("旧セーブの必須状態がありません")
        for key in state:
            if data.state.has(key):
                state[key] = data.state[key]
        for key in ["_price_reason_today","_price_reason_day_end"]:
            if not data.state.has(key):
                state[key] = {}
        for key in ["_price_reason_last_day","_price_reason_day_end_day"]:
            if not data.state.has(key):
                state[key] = -1
        notice = "ver.2から移行しました。未保存の状態は初期値で補完しました。"
    else:
        for group in GROUPS:
            for key in GROUPS[group]:
                state[key] = data.state[group][key]
        if data.meta.master_revision != master.REVISION:
            notice = "最新マスターと保存済み状態を合成しました。"
    for key in defaults:
        var expected: int = typeof(defaults[key])
        if expected == TYPE_INT:
            if not integer(state[key], -999999999):
                return fail("整数項目が不正です: " + key)
            state[key] = int(state[key])
        elif typeof(state[key]) != expected:
            return fail("型が不正です: " + key)
    if not integer(state.day, 0) or not integer(state.turn, 0) or state.turn >= turns:
        return fail("日付またはターンが不正です")
    var finance := prepare_finance(data, master, old)
    if finance.is_empty() or not valid_state(state, master, old, finance.mode):
        return {}
    state.stock = master.merge_stock(state.stock, state._smart_stock_targets)
    state.price = master.merge_market_values(state.price, master.price)
    if old and not data.state.has("history"):
        state.history = {}
    # Only newly introduced markets need a history seed.
    var saved_stock: Dictionary = data.state.stock if old else data.state.economy.stock
    for city in master.stock:
        if not state.history.has(city):
            state.history[city] = {}
        for pid in master.stock[city]:
            if not saved_stock.get(city, {}).has(pid) and master.history[city].has(pid):
                state.history[city][pid] = master.history[city][pid].duplicate()
    state.industries = master.merge_industries(state.industries)
    var funds: Dictionary = master.funds.duplicate()
    funds.merge(state.city_funds, true)
    state.city_funds = funds
    if old and not data.state.has("cargo_lots"):
        state.erase("cargo_lots") # Existing perishable cargo compatibility, applied only after validation.
    if old and not data.state.has("_weather"):
        state._weather = {}
        state["_weather_severity_today"] = int(data.state.get("_weather_severity_today", -1)) if number(data.state.get("_weather_severity_today")) else -1
    if old and not data.state.has("story"):
        var tutorial: String = state.tutorial.get("state", "")
        var completed := tutorial in ["tut1","tut2","tut3"]
        state.story = {"prologue_done":completed,"prologue_step":4 if completed else 0,"ctx_place":"","current_story_id":""}
    var trade = data.state.get("external_trade",{"multipliers":{},"last_trade_day":-1})
    if not old and data.meta.master_revision >= 3 and (not data.state.has("external_trade") or not data.meta.has("external_trade_mode")):
        return fail("MAP外交易の保存状態がありません")
    if not trade is Dictionary or not trade.get("multipliers") is Dictionary or not integer(trade.get("last_trade_day"),-1) or trade.last_trade_day > state.day:
        return fail("MAP外交易の保存状態が不正です")
    var profile = data.meta.get("external_trade_profile",ExternalTradeSystem.DEFAULT_PROFILE)
    if profile not in ExternalTradeSystem.PROFILES or not master.external_route_ids.has(profile):
        return fail("未対応のMAP外交易プロファイルです")
    if not old and data.meta.master_revision >= 4 and not data.meta.has("external_trade_profile"):
        return fail("MAP外交易プロファイルが保存されていません")
    for route in trade.multipliers:
        var multiplier = trade.multipliers[route]
        if not master.external_route_ids[profile].has(route):
            return fail("保存されたMAP外接続が現行マスターにありません: " + str(route))
        if not number(multiplier) or multiplier < 0.0 or multiplier > 1.0:
            return fail("保存されたMAP外接続の稼働率が不正です: " + str(route))
    if data.meta.has("npc_recirculation") != data.state.has("npc_last_stay_day"):
        return fail("NPC還流の保存状態が欠落しています")
    var settings = data.meta.get("npc_recirculation", NpcRecirculation.DEFAULTS)
    var last_stay_day = data.state.get("npc_last_stay_day", -1)
    if not NpcRecirculation.valid_settings(settings) or not integer(last_stay_day, -1) or last_stay_day > state.day:
        return fail("NPC還流の設定または日次処理日が不正です")
    if data.meta.has("public_spending") != data.state.has("public_last_spending_day"):
        return fail("公共支出の保存状態が欠落しています")
    var spending = data.meta.get("public_spending", PublicSpending.DEFAULTS)
    var last_spending_day = data.state.get("public_last_spending_day", -1)
    if not PublicSpending.valid_settings(spending) or not integer(last_spending_day, -1) or last_spending_day > state.day:
        return fail("公共支出設定または最終処理日が不正です")
    var order_mode: Variant = data.meta.get("order_mode", "off")
    var book: Variant = data.state.get("order_book", OrderSystem.EMPTY)
    if data.meta.has("order_mode") != data.state.has("order_book") or not OrderSystem.valid(order_mode, book, state.day, master, self):
        return fail("注文管理モードまたは注文台帳が不正です")
    var order_settings: Variant = data.meta.get("settings")
    if order_mode in OrderSystem.DISPATCH_MODES and (not Finance.uses_private_finance(finance.mode)
            or not order_settings is Dictionary or order_settings.get("commission") != true):
        return fail("購入注文モードには委託物流と民間会計が必要です")
    var next_job: Variant = data.state.get("next_order_job_id", 1)
    var warehouse_mode: Variant = data.meta.get("warehouse_mode","off")
    var warehouse_book: Variant = data.state.get("warehouse_book",WarehouseSystem.EMPTY)
    if data.meta.has("warehouse_mode") != data.state.has("warehouse_book") or not WarehouseSystem.valid(warehouse_book,warehouse_mode,state,master,self):
        return fail("営業倉庫の保存状態が不正です")
    if warehouse_mode == "basic_v1" and not Finance.uses_private_finance(finance.mode):
        return fail("営業倉庫には民間会計が必要です")
    var relay_mode: Variant = data.meta.get("relay_mode", "off")
    if relay_mode not in ["off", "relay_v1", "relay_v2"] or (relay_mode != "off" and (warehouse_mode != "basic_v1" or order_mode != "mixed_v1")):
        return fail("中継輸送モードまたは依存設定が不正です")
    var reserved := {}
    var assigned_ids := {}
    var carrier_ids := {}
    for npc in state.traders:
        carrier_ids[npc.id] = npc
    for npc in state.traders:
        var movement: Dictionary = npc.get("carrier_job",{})
        if not movement.has("hub"):
            continue
        if relay_mode == "off" or movement.get("movement_kind") != "mixed" or movement.get("jobs",[]).size() != 1:
            return fail("中継輸送のモードが不正です")
        var freight: Dictionary = movement.jobs[0]
        if assigned_ids.has(int(freight.storage_id)) or npc.role != "logistics" or carrier_ids.get(freight.get("first_carrier"), {}).get("role") != "logistics":
            return fail("中継担当または予約IDが不正です")
        assigned_ids[int(freight.storage_id)] = true
        if not valid_relay_route(freight,master):
            return fail("中継経路が不正です")
        if freight.storage_id >= warehouse_book.next_id:
            return fail("中継予約ID連番が不正です")
        if freight.get("relayed",false):
            if warehouse_book.entries.has(str(int(freight.storage_id))):
                return fail("出庫済みの中継予約が残っています")
            continue
        var key := str(int(freight.storage_id))
        var entry: Dictionary = warehouse_book.entries.get(key,{})
        if reserved.has(key) or entry.get("kind") != "reservation" or entry.relay_job_id != freight.job_id or entry.qty != freight.quantity or entry.pid != freight.product_id or entry.final_city != freight.destination_city or entry.city != movement.hub or entry.depositor != Finance.actor(npc) or entry.owner != Finance.private_account(freight.source_city) or entry.payer != freight.reward_payer or entry.day != freight.accepted_day or not is_equal_approx(entry.prepaid,freight.storage_fee):
            return fail("中継予約と貨物が一致しません")
        reserved[key] = true
    var recovery_owners := {}
    for key in warehouse_book.entries:
        var entry: Dictionary = warehouse_book.entries[key]
        if entry.kind == "reservation" and not reserved.has(key):
            return fail("対応する輸送業務がない中継予約です")
        if entry.kind == "relay" and entry.has("relay_job_id") and (relay_mode == "off" or carrier_ids.get(entry.depositor[1], {}).get("role") != "logistics" or not valid_relay_route(entry.job,master)):
            return fail("中継保管の経路が不正です")
        if entry.has("recovery"):
            if relay_mode != "relay_v2" or entry.kind != "relay" or not entry.has("relay_job_id"):
                return fail("中継回収の保管状態が不正です")
            var assignment: Variant = entry.recovery
            if not assignment is Dictionary or not assignment.get("npc") is String or recovery_owners.has(assignment.npc):
                return fail("中継回収の担当割当が不正です")
            var assignee: Dictionary = carrier_ids.get(assignment.npc,{})
            if assignee.is_empty() or assignee.role != "logistics" or assignee.id == entry.job.first_carrier or assignee.cap < entry.job.capacity_used:
                return fail("中継回収の担当資格が不正です")
            if not integer(assignment.get("assigned_day"),int(entry.day)) or not integer(assignment.get("progress_day"),int(assignment.assigned_day)) or assignment.progress_day > state.day:
                return fail("中継回収の進展日が不正です")
            var leg: Dictionary = assignee.get("carrier_job",{})
            if assignee.enroute and (leg.get("movement_kind") != "empty" or leg.get("departure_day") != assignment.progress_day
                    or master.route_days.get(assignee.city,{}).get(assignee.dest) != leg.get("days")):
                return fail("中継回収の移動区間が不正です")
            if not assignee.enroute and not leg.is_empty():
                return fail("中継回収と別業務が重複しています")
            var origin: String = assignee.dest if assignee.enroute else assignee.city
            if not valid_recovery_path(master,assignee,origin,entry.city,entry.job.destination_city):
                return fail("中継回収の到達経路が不正です")
            for qty in assignee.cargo.values():
                if qty != 0:
                    return fail("中継回収の回送に積荷があります")
            recovery_owners[assignee.id] = true
    var search_mode: Variant = data.meta.get("carrier_search_mode","off")
    var search: Variant = data.state.get("carrier_search",{"waits":{},"intents":{}})
    if search_mode not in CarrierSearch.MODES or data.meta.has("carrier_search_mode") != data.state.has("carrier_search") \
            or (search_mode != "off" and relay_mode != "relay_v2") \
            or not CarrierSearch.valid_state(search,search_mode,carrier_ids,recovery_owners,master,state.day,self):
        return fail("物流探索モードまたは保存状態が不正です")
    if search_mode != "off" and order_settings.get("empty_move") != true \
            and (not search.waits.is_empty() or not search.intents.is_empty()):
        return fail("空荷回送を無効にした保存に物流探索状態が残っています")
    var efficiency_mode: Variant = data.meta.get("carrier_efficiency_mode","off")
    var efficiency_waits: Variant = data.state.get("carrier_efficiency_waits",{})
    if efficiency_mode not in CarrierEfficiency.MODES or (efficiency_mode != "off" and relay_mode != "relay_v2") \
            or not CarrierEfficiency.valid_state(efficiency_waits,efficiency_mode,carrier_ids,recovery_owners,search.intents,state.day,self):
        return fail("物流採算・混載待機の保存状態が不正です")
    var roster := state.duplicate()
    roster.traders = state.traders.duplicate()
    for entry in warehouse_book.entries.values():
        if entry.kind == "relay":
            roster.traders.append(WarehouseSystem.parked_carrier(entry))
    if not integer(next_job, 1) or not valid_order_jobs(roster, book, int(next_job), master):
        return fail("購入注文の輸送業務または業務ID連番が不正です")
    return {"carrier_efficiency_mode":efficiency_mode,"carrier_efficiency_waits":efficiency_waits,
        "carrier_search_mode":search_mode,"carrier_search":search,
        "relay_mode":relay_mode,"warehouse_mode":warehouse_mode,"warehouse_book":warehouse_book,"next_order_job_id":int(next_job), "order_mode":order_mode, "order_book":book, "state":state, "trade":trade, "finance":finance, "external_trade_profile":profile,
        "logistics_demand_mode":logistics_mode, "logistics_demand_days":float(logistics_days),
        "recirculation":settings.duplicate(), "last_stay_day":int(last_stay_day),
        "public_spending":spending.duplicate(), "last_spending_day":int(last_spending_day)}

func prepare_finance(data: Dictionary, master, old: bool) -> Dictionary:
    var mode = data.meta.get("finance_mode", "legacy")
    if mode not in Finance.MODES or (old and mode != "legacy"):
        return fail("未対応の資金モードです")
    if mode == "legacy":
        if data.state.has("private_finance") or data.meta.has("finance_model"):
            return fail("旧資金モードに民間会計の保存状態があります")
        return {"mode":mode, "coefficient":1000.0, "positions":{}, "initialization":{}}
    if data.meta.get("finance_model") != Finance.PRIVATE_MODEL:
        return fail("未対応の民間資金モデルです")
    var book = data.state.get("private_finance")
    if not book is Dictionary or not book.get("positions") is Dictionary or not book.get("initialization") is Dictionary:
        return fail("民間資金の保存状態がありません")
    var coefficient = book.get("coefficient")
    if not number(coefficient) or coefficient < 0.0:
        return fail("民間資金の初期係数が不正です")
    var positions: Dictionary = book.positions.duplicate()
    # city_funds is the saved city roster. A missing private position for one
    # of those cities is corruption, while a newly introduced city needs a seed.
    var saved_funds = data.state.cities.city_funds
    if not saved_funds is Dictionary or positions.size() != saved_funds.size():
        return fail("民間資金と保存済み都市の一覧が一致しません")
    for city in positions:
        if not saved_funds.has(city) or not master.city_ranks.has(city) or not number(positions[city]) or (mode == "finite" and positions[city] < 0.0):
            return fail("民間資金の保存値が不正です: " + str(city))
    for city in master.city_ranks:
        if positions.has(city):
            continue
        var position := Finance.initial_position(master.city_ranks[city], coefficient)
        if not is_finite(position):
            return fail("追加都市の民間資金初期値が不正です: " + city)
        positions[city] = position
        notice += "\n追加都市の民間資金を初期化: %s %.2f G" % [city, position]
    return {"mode":mode, "coefficient":float(coefficient),
        "positions":positions, "initialization":book.initialization}

func valid_state(s: Dictionary, m, old: bool, finance_mode: String = "legacy") -> bool:
    if finance_mode == "finite":
        var balances: Array = [s.player.get("cash")]
        for field in ["city_funds", "city_treasury"]:
            if not s.get(field) is Dictionary:
                return false
            balances.append_array(s[field].values())
        for npc in s.traders:
            if not npc is Dictionary:
                return false
            balances.append(npc.get("cash"))
        if not balances.all(func(value): return number(value) and value >= 0.0):
            fail("有限資金の保存残高が不正です")
            return false
    for table in ["stock","price","history","backlog","_shortage_ema","_supply_sched","_last_supply_day","_smart_stock_targets"]:
        for city in s[table]:
            if not m.funds.has(city) or not s[table][city] is Dictionary:
                fail("都市IDまたは市場形式が不正です: " + str(city))
                return false
            for pid in s[table][city]:
                var record = s[table][city][pid]
                var valid: bool = m.products.has(pid)
                match table:
                    "stock":
                        valid = valid and record is Dictionary and number(record.get("qty")) and record.qty >= 0 and number(record.get("cons",0 if old else null))
                    "history":
                        valid = valid and record is Array and record.all(number)
                    "_supply_sched":
                        valid = valid and record is Dictionary and number(record.get("buf")) and integer(record.get("next"),0) and integer(record.get("cool"),1) and integer(record.get("phase"),0)
                    "_smart_stock_targets":
                        valid = valid and record is bool
                    _:
                        valid = valid and number(record)
                if not valid:
                    fail("商品IDまたは市場状態が不正です: %s/%s/%s" % [table,city,pid])
                    return false
    for table in ["city_funds","city_treasury"]:
        for city in s[table]:
            if not m.funds.has(city) or not number(s[table][city]):
                fail("都市会計が不正です: " + str(city))
                return false
    if not valid_actor(s.player, m, true, old):
        return false
    if s.player.get("enroute", false):
        fail("移動中のプレイヤーを再開できないセーブです")
        return false
    var ids := {}
    for npc in s.traders:
        if not npc is Dictionary:
            fail("NPCデータの形式が不正です")
            return false
        if not valid_actor(npc,m,false,false):
            return false
        if ids.has(npc.id):
            fail("NPC IDが重複しています")
            return false
        ids[npc.id] = true
        if npc.enroute and not npc.dest in m.routes.get(npc.city, []):
            fail("輸送経路が現行マスターにありません: " + npc.id)
            return false
        if finance_mode == "finite" and npc.has("unsold_since"):
            if npc.enroute or not integer(npc.unsold_since,0) or npc.unsold_since > s.day or not npc.cargo.values().any(func(q): return q > 0):
                fail("NPC残貨の滞留日が不正です: " + npc.id)
                return false
        if npc.has("carrier_job") and not valid_job(npc, s.stock, finance_mode, m.products):
            fail("輸送中の業務・積荷・確保報酬が不正です: " + npc.id)
            return false
    for pid in s.cargo_lots:
        var lots = s.cargo_lots[pid]
        if not m.products.has(pid) or not lots is Array or not lots.all(func(v): return v is Dictionary and integer(v.get("qty"),0) and integer(v.get("age"),0)):
            fail("生鮮品ロットが不正です: " + str(pid))
            return false
    if not valid_auxiliary(s,m):
        fail("屋台・定期市・経路効果・工房・供給統計が不正です")
        return false
    if not valid_progress(s,m,old):
        return false
    for key in ["_effects_active","weekly_reports"]:
        if not s[key].all(func(v): return v is Dictionary):
            fail("配列の形式が不正です: " + key)
            return false
    for key in ["intel_provinces","event_log"]:
        if not s[key].all(func(v): return v is String):
            fail("配列の形式が不正です: " + key)
            return false
    if not (old and s._weather.is_empty()):
        if not integer(s._weather.get("start_day"),0) or not s._weather.get("forecast") is Array:
            fail("天候状態が不正です")
            return false
        var forecast_day: int = int(s._weather.start_day)
        for weather in s._weather.forecast:
            if not weather is Dictionary or weather.get("day") != forecast_day or not integer(weather.get("state"),0) or not integer(weather.get("severity"),0) or not weather.get("known") is bool:
                fail("天候予報に不連続または不正な項目があります")
                return false
            forecast_day += 1
    return true

func valid_actor(actor: Dictionary, m, player: bool, old: bool) -> bool:
    if not m.funds.has(actor.get("city")) or not actor.get("id","YOU" if old else null) is String or not number(actor.get("cash")) or not integer(actor.get("cap",40 if old else null),0) or not actor.get("enroute",false if old else null) is bool:
        fail("人物の基本状態が不正です")
        return false
    if actor.get("enroute",false) and (not m.funds.has(actor.get("dest")) or not integer(actor.get("arrival_day"),0)):
        fail("人物の移動状態が不正です")
        return false
    if not player and actor.get("role") not in ["profit","logistics"]:
        fail("NPCの役割が不正です")
        return false
    var cargo = actor.get("cargo",{} if old else null)
    if not valid_quantities(cargo,m.products) or (player and not valid_quantities(actor.get("key_items",{} if old else null),m.key_items)):
        fail("所持品・積荷に未登録IDまたは不正な数量があります")
        return false
    for pid in cargo:
        cargo[pid] = int(cargo[pid])
    for key in ["cap","arrival_day","escort_level","last_arrival_day"]:
        if actor.has(key):
            if not integer(actor[key], -999999999):
                fail("人物の整数項目が不正です: " + key)
                return false
            actor[key] = int(actor[key])
    return true

func valid_quantities(values: Variant, definitions: Dictionary) -> bool:
    if not values is Dictionary:
        return false
    for key in values:
        if not definitions.has(key) or not integer(values[key],0):
            return false
    return true

func valid_recovery_path(master, npc: Dictionary, origin: String, hub: String, destination: String) -> bool:
    var province: String = npc.get("home_province","") if npc.get("province_lock",false) else ""
    if not province.is_empty() and (master.city_provinces.get(destination) != province
            or (npc.enroute and master.city_provinces.get(npc.dest) != province)):
        return false
    var pending := [origin]
    var visited := {origin:true}
    while not pending.is_empty():
        var city: String = pending.pop_back()
        if city == hub:
            return true
        for neighbor in master.route_days.get(city,{}):
            if not visited.has(neighbor) and (province.is_empty() or master.city_provinces.get(neighbor) == province):
                visited[neighbor] = true
                pending.append(neighbor)
    return false

func valid_relay_route(job: Dictionary, master) -> bool:
    var a: Variant = job.get("source_city")
    var b: Variant = job.get("hub")
    var c: Variant = job.get("destination_city")
    if not a is String or not b is String or not c is String:
        return false
    var first: int = master.route_days.get(a,{}).get(b,0)
    var second: int = master.route_days.get(b,{}).get(c,0)
    if a == c or first <= 0 or second <= 0 or master.route_days.get(a,{}).has(c) or master.warehouses.get(b,{}).get("capacity",0) <= 0 or float(master.perishables.get(job.product_id,0.0)) > 0.0:
        return false
    if job.has("expected_wait") != job.has("expected_arrival"):
        return false
    if job.has("expected_wait") and (not integer(job.expected_wait,0) or job.expected_wait > 7
            or not integer(job.expected_arrival,0) or job.expected_wait != maxi(0,int(job.expected_arrival)-first)):
        return false
    if not number(job.get("reward_rate")) or job.reward_rate < 0:
        return false
    return is_equal_approx(job.first_reward, job.basic_reward + job.reward_rate * job.capacity_used * first) \
        and is_equal_approx(job.second_reward, job.basic_reward + job.reward_rate * job.capacity_used * second)

func valid_order_jobs(state: Dictionary, book: Dictionary, next_job: int, master) -> bool:
    var ids := {}
    var live_orders := {}
    for o in book.orders.values():
        live_orders[int(o.order_id)] = o
    for npc in state.traders:
        var movement: Dictionary = npc.get("carrier_job", {})
        if movement.get("movement_kind") == "mixed" and movement.days != master.route_days.get(npc.city,{}).get(npc.dest):
            return false
        for job in Finance.commercial_jobs(movement):
            var linked := false
            for field in ["job_id", "order_origin", "buy_order_id", "sell_order_id", "accepted_day", "order_created_day", "goods_payer", "reward_payer"]:
                linked = linked or job.has(field)
            if not linked:
                continue
            var origin: Variant = job.get("order_origin")
            if origin not in ["purchase", "sale"] or job.get("movement_kind") != "commission" or not Finance.valid_commercial_job(job):
                return false
            var id: Variant = job.get("job_id")
            if not integer(id, 1) or id >= next_job or ids.has(int(id)):
                return false
            ids[int(id)] = true
            if not integer(job.get("order_created_day"), 0):
                return false
            if not integer(job.get("accepted_day"), 0) or (job.accepted_day > job.departure_day or (job.accepted_day < job.departure_day and job.get("relayed") != true)) or job.departure_day > state.day or job.order_created_day > job.accepted_day:
                return false
            var pid: String = job.product_id
            var payer := Finance.private_account(job.destination_city)
            var reward_payer := Finance.private_account(job.source_city) if origin == "sale" else payer
            if job.get("goods_payer") != payer or job.get("reward_payer") != reward_payer or not state.stock.get(job.source_city, {}).has(pid):
                return false
            if job.quantity > job.planned_qty or job.capacity_used != job.quantity * maxi(1, master.products[pid].size) or job.capacity_used > npc.cap:
                return false
            if job.get("buy_order_id") == job.get("sell_order_id"):
                return false
            for side in ["buy", "sell"]:
                var field: String = side + "_order_id"
                var primary: bool = (side == "buy" and origin == "purchase") or (side == "sell" and origin == "sale")
                if not job.has(field) and not primary:
                    continue
                var order_id: Variant = job.get(field)
                if not integer(order_id, 1) or order_id >= book.next_id:
                    return false
                var current: Dictionary = live_orders.get(int(order_id), {})
                var order_city: String = job.destination_city if side == "buy" else job.source_city
                if not current.is_empty() and (current.order_type != side or current.city_id != order_city
                        or current.product_id != pid or (primary and current.created_day != job.order_created_day)
                        or current.created_day > job.accepted_day):
                    return false
    return true

func valid_job(npc: Dictionary, stock: Dictionary, finance_mode: String = "legacy", products: Dictionary = {}) -> bool:
    var job = npc.carrier_job
    if not job is Dictionary or not npc.enroute or job.get("source_city") != npc.city or job.get("destination_city") != npc.dest:
        return false
    if not integer(job.get("departure_day"),0) or not integer(job.get("days"),1) or job.get("arrival_day") != npc.arrival_day or job.departure_day + job.days != npc.arrival_day:
        return false
    if job.has("recirculation_travel") and (not Finance.uses_private_finance(finance_mode) or not NpcRecirculation.valid_cost(job.recirculation_travel)):
        return false
    if job.get("movement_kind") == "mixed":
        return Finance.uses_private_finance(finance_mode) and MixedTransport.valid_movement(npc,job,stock,products,self)
    if job.has("movement_id") or job.has("jobs"):
        return false
    if job.get("movement_kind") == "empty":
        return not job.has("settlement_model") and npc.cargo.values().all(func(q): return q == 0)
    if job.get("movement_kind") != "commission":
        return false
    if job.has("settlement_model"):
        if not Finance.uses_private_finance(finance_mode) or not Finance.valid_commercial_job(job):
            return false
    else:
        if job.get("commissioner_id") != npc.city or job.get("commissioner_type") != "city":
            return false
        for field in ["payer_type", "payer_id", "goods_unit_price", "goods_amount", "reserved_goods"]:
            if job.has(field):
                return false
    var pid = job.get("product_id")
    return stock.get(npc.dest,{}).has(pid) and integer(job.get("quantity"),1) and npc.cargo.get(pid) == job.quantity and number(job.get("reserved_reward")) and job.reserved_reward >= 0 and job.get("reward") == job.reserved_reward and integer(job.get("planned_qty"),1) and integer(job.get("capacity_used"),1)

func valid_progress(s: Dictionary, m, old: bool) -> bool:
    var rep: Dictionary = s.reputation
    if not number(rep.get("global")) or not rep.get("by_city") is Dictionary or not rep.get("by_province") is Dictionary:
        fail("信用状態が不正です")
        return false
    if not s.unlocks.get("city_ids") is Array or not s.unlocks.city_ids.all(func(v): return m.funds.has(v)):
        fail("都市解放状態が不正です")
        return false
    if not s.tutorial.get("state") is String or not s.tutorial.get("locks") is Dictionary or not s.tutorial.get("progress") is Dictionary:
        fail("チュートリアル状態が不正です")
        return false
    var c: Dictionary = s.contracts
    if not c.get("offers") is Dictionary or not c.get("active") is Array or not integer(c.get("next_id"),1) or not c.get("last_month") is String:
        fail("契約状態が不正です")
        return false
    for city in c.offers:
        if not m.funds.has(city):
            fail("依頼の掲示都市が現行マスターにありません")
            return false
    var lists: Array = c.offers.values()
    lists.append(c.active)
    for list in lists:
        if not list is Array:
            fail("契約一覧が不正です")
            return false
        for item in list:
            if not item is Dictionary or not m.products.has(item.get("pid")) or not m.funds.has(item.get("from")) or not m.funds.has(item.get("to")):
                fail("契約に未登録の都市・商品があります")
                return false
            for key in ["id","qty","deadline"]:
                if not integer(item.get(key),0):
                    fail("契約の数値が不正です: " + key)
                    return false
            if not number(item.get("reward")):
                fail("契約報酬が不正です")
                return false
    var story: Dictionary = s.story
    if not old and (not story.get("prologue_done") is bool or not integer(story.get("prologue_step"),0) or not story.get("ctx_place") is String or story.get("current_story_id") != ""):
        fail("物語の章境界が不正です")
        return false
    return true

func valid_auxiliary(s: Dictionary, m) -> bool:
    for city in s.stalls:
        if not m.funds.has(city) or not s.stalls[city] is Dictionary:
            return false
        for pid in s.stalls[city]:
            var r = s.stalls[city][pid]
            if not m.products.has(pid) or not r is Dictionary or not integer(r.get("qty"),0) or not integer(r.get("days_left"),0) or not number(r.get("price_mult")) or not number(r.get("boost")):
                return false
    for city in s.fair_active:
        var fair = s.fair_active[city]
        if not m.funds.has(city) or not fair is Dictionary or not integer(fair.get("days_left"),0) or not number(fair.get("boost")):
            return false
    for key in s.route_hazard_deltas:
        if not m.route_keys.has(key) or not s.route_hazard_deltas[key] is Dictionary:
            return false
        for modifiers in s.route_hazard_deltas[key].values():
            if not modifiers is Array or not modifiers.all(func(v): return v is Dictionary and integer(v.get("until"),0) and number(v.get("val"))):
                return false
    for city in s.industries:
        if not m.funds.has(city) or not s.industries[city] is Dictionary:
            return false
        for id in s.industries[city]:
            var workshop = s.industries[city][id]
            if not m.industry_ids.get(city, {}).has(id) or not workshop is Dictionary or not number(workshop.get("last_util")) or not number(workshop.get("last_out")):
                return false
    for key in ["supply_count_by_month","supply_count_by_city","supply_count_by_pid"]:
        for item in s[key]:
            if not integer(s[key][item],0):
                return false
            s[key][item] = int(s[key][item])
    return true

# Transform only a validated candidate, never the live world or the source file.
func migrate_demand(candidate: Dictionary, previous: String, current: String) -> bool:
    demand_migration = {}
    if previous == current:
        return true
    if current == "legacy":
        fail("延期需要のセーブはBで読み込んでください。比較用に別スロットを使用してください。")
        return false
    var quantity := 0.0
    var affected := 0
    for city in candidate.state.backlog.values():
        for balance in city.values():
            if balance != 0:
                affected += 1
                quantity += float(balance)
    demand_migration = {"source":previous,"destination":current,"discarded_units":quantity,
        "affected_markets":affected,"reason":"legacy_household_and_port_demand"}
    candidate.state.backlog = {}
    if not notice.is_empty():
        notice += "\n"
    notice += "旧方式のバックログを初期化しました（%d市場、%.6f個）。生活需要と港湾需要を区別できないためです。" % [affected,quantity]
    return true
