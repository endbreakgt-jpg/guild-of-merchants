extends RefCounted

const OrderSystem = preload("res://scripts/order_system.gd")
const VERSION := 3
const DemandSystem = preload("res://scripts/demand_system.gd")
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
    if order_mode == "purchase_v1" and (not Finance.uses_private_finance(finance.mode)
            or not order_settings is Dictionary or order_settings.get("commission") != true):
        return fail("購入注文モードには委託物流と民間会計が必要です")
    var next_job: Variant = data.state.get("next_order_job_id", 1)
    if not integer(next_job, 1) or not valid_order_jobs(state, book, int(next_job), master):
        return fail("購入注文の輸送業務または業務ID連番が不正です")
    return {"next_order_job_id":int(next_job), "order_mode":order_mode, "order_book":book, "state":state, "trade":trade, "finance":finance, "external_trade_profile":profile,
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
        return {"mode":mode, "coefficient":1000.0, "po