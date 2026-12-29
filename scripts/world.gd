# === OFFICIAL CANVAS ===
# World.gd (res://scripts/world.gd)
# このキャンバスを唯一の最新版として使用します。重複キャンバスはアーカイブ対象。

extends Node2D
class_name World

signal day_advanced(day: int)
signal world_updated()
signal turn_advanced(turn: int, day: int)
signal supply_event(city_id: String, product_id: String, qty: int, mode: String, flavor: String)
signal weekly_report(province: String, payload: Dictionary)

# --- Player / contract integration signals ---
signal player_arrived(city_id: String)
signal player_trade_completed(action: String, city_id: String, product_id: String, qty: int)
signal contract_accepted(contract: Dictionary)
signal contract_resolved(contract: Dictionary, result: String)
signal reputation_changed(province: String, previous_value: float, current_value: float, applied_delta: float, reason: String)
signal city_unlocks_changed(city_ids: Array)

# --- Tutorial state / locks (TUT-STATE) ---
signal tutorial_state_changed(prev: String, cur: String)
signal tutorial_locks_changed(locks: Dictionary)
signal tutorial_progress_changed(key: String, value: Variant)

const TUT_STATE_NONE := "none"
const TUT_STATE_PROLOGUE := "prologue"
const TUT_STATE_TUT1 := "tut1"
const TUT_STATE_TUT2 := "tut2"
const TUT_STATE_TUT3 := "tut3"

const TUT_LOCK_TRADE := "trade"
const TUT_LOCK_MAP := "map"
const TUT_LOCK_MOVE := "move"
const TUT_LOCK_INV := "inv"
const TUT_LOCK_INFO := "info"
const TUT_LOCK_CONTRACT := "contract"
const TUT_LOCK_TRUST := "trust"
const TUT_LOCK_STEP := "step"
const TUT_LOCK_STEP_TURN := "step_turn"

var tutorial_state: String = TUT_STATE_NONE
# key -> reason(String).  存在する=ロック中
var tutorial_locks: Dictionary = {}
var tutorial_progress: Dictionary = {}

@export var data_dir: String = "res://data/"
@export var day_seconds: float = 0.5

# ターン制（1日は複数ターンで構成）
@export var turns_per_day: int = 2

# 価格ダイナミクス
@export var price_k: float = 0.25
@export var min_mult: float = 0.5
@export var max_mult: float = 2.0
# スプレッド設定（買値/売値の差）
@export var spread_base: float = 0.10   # 平常時スプレッド（±5% = 計10%）
@export var spread_k: float = 0.10      # 在庫不足で上乗せ
@export var min_spread: float = 0.04    # 下限
@export var max_spread: float = 0.30    # 上限
@export var enable_price_inertia: bool = true   # 価格の粘性（α追随）ON/OFF
@export var enable_external_signal: bool = true  # 周辺相場の遅延シグナル（β）ON/OFF

# 経済コスト
@export var travel_cost_per_day: float = 2.0     # 出発時に（日数×この額）
@export var trade_tax_rate: float = 0.03         # 売上税（販売都市の金庫へ）
@export var travel_tax_per_cap: float = 0.05     # 1容量あたりの通行税・関税ベース額（都市RANK係数を掛ける）

@export var events_daily_file: String = "events_daily.csv"   # 日時イベントテーブル（CSV）
@export var events_travel_file: String = "events_travel.csv" # 道中イベントテーブル（CSV）
@export var key_items_file: String = "key_items.csv"        # 大切なもの定義CSV

@export var enable_auto_supply: bool = false  # 旧パッシブ供給のON/OFF（デフォルトOFF）

# --- Ports / Water logistics ---
@export var enable_ports: bool = true
@export var city_ports_file: String = "city_ports.csv"
@export var water_routes_file: String = "water_routes.csv"
@export var port_categories_file: String = "port_categories.csv"

@export var enable_water_logistics: bool = true
@export var enable_port_imports: bool = true

# 港需要（消費上乗せ）と輸出ターゲット（目標在庫上乗せ）
@export var port_cons_coeff: Dictionary = {"bulk": 0.25, "food": 0.18, "materials": 0.12, "luxury": 0.06}
@export var port_export_coeff: Dictionary = {"bulk": 0.55, "food": 0.35, "materials": 0.25, "luxury": 0.10}
@export_range(0.0, 10.0, 0.05) var port_cons_scale: float = 1.0
@export_range(0.0, 10.0, 0.05) var port_export_scale: float = 1.0

# 輸入（MVP）：港に外来品が少量入る
@export var port_import_products: Array[String] = ["PR033", "PR034", "PR035", "PR032"]
@export_range(0.0, 1.0, 0.01) var port_import_base_prob: float = 0.20
@export var port_import_qty_min: int = 1
@export var port_import_qty_max: int = 3
@export var port_import_only_major: bool = true

@export var port_log: bool = false
@export var logistics_priority_products: Array[String] = ["PR014", "PR015", "PR032", "PR033", "PR034", "PR035"]
@export_range(0.0, 1.0, 0.05) var logistics_min_fractional_lot: float = 0.35
@export_range(1.0, 5.0, 0.1) var logistics_priority_score_mult: float = 1.60
@export_range(0.0, 1.0, 0.05) var logistics_source_keep_ratio: float = 0.80
@export_range(1, 4, 1) var logistics_relay_hops: int = 2
@export var logistics_enable_priority_relief: bool = true
@export_range(0.0, 1.0, 0.05) var logistics_priority_relief_min_shortage: float = 0.55
@export_range(0.0, 100.0, 0.5) var logistics_priority_relief_max_loss: float = 12.0
@export var logistics_unlock_cross_province: bool = true

# --- 噂コスト/真実度（Inspectorで即変更可） ---
@export var rumor_cost_free: int = 0
@export var rumor_cost_nearby: int = 50
@export var rumor_cost_target: int = 100
@export_range(0.0, 1.0, 0.01) var rumor_acc_free: float = 0.80
@export_range(0.0, 1.0, 0.01) var rumor_acc_nearby: float = 0.90
@export_range(0.0, 1.0, 0.01) var rumor_acc_target: float = 0.98

@export var use_event_dice: bool = true             # イベントダイスを使う（HUDが可視化→解決を呼ぶ）
@export var enable_travel_events: bool = true      # 移動イベント専用（経済テスト時はシーン側でOFF）
@export var daily_event_prob: float = 0.40

@export var weekly_report_interval_days: int = 7
@export var weekly_report_on_morning: bool = true
@export var weekly_report_top_n: int = 3          # 日次イベントの発生確率（0..1）
@export var weekly_include_world: bool = true

var _last_roll_kind: String = ""
var _last_roll_value: int = 0

# === Rank / Consumption / Tax (2025-10 spec update) ===

@export var consume_rules_file: String = "product_consume_rule.csv"   # 消費ルール（商品ごと）

@export var rank_tax_k: float = 0.02                                  # 税率のランク補正： (rank-5)*k を乗算係数に
@export var rank_consume_k: float = 0.10                               # 予備：乗算式の傾き（未使用。テーブル優先）
@export var rank_ratio_file: String = "rank_ratio.csv"
const RankTableScript: Script = preload("res://ui/rank_table.gd")
var rank_table: RankTable = RankTableScript.new()
@export var rank_consume_multipliers: Array = [                        # RANK→消費倍率（index=rank、1..10）
    0.0,   # dummy (0)
    0.55,  # 1: 村
    0.65,  # 2
    0.78,  # 3
    0.90,  # 4
    1.00,  # 5: 基準
    1.15,  # 6
    1.30,  # 7
    1.50,  # 8
    1.70,  # 9
    2.00   # 10: 大都市
]

func _rank_travel_mult(rank: int) -> float:
    var r: int = clamp(rank, 1, 10)
    if rank_travel_multipliers.size() > r:
        return float(rank_travel_multipliers[r])
    # 足りない場合のフォールバック（とりあえず1.0＝補正なし）
    return 1.0


@export var rank_travel_multipliers: Array = [                  # RANK→旅費・関税の係数（index=rank、1..10）
    0.0,   # dummy (0)
    0.85,  # 1: 村（かなり安い）
    0.90,  # 2
    0.95,  # 3
    1.00,  # 4: やや安い
    1.05,  # 5: 標準クラス
    1.10,  # 6
    1.15,  # 7
    1.20,  # 8
    1.25,  # 9
    1.30   # 10: ハイランク都市（港・大都市）
]


@export var category_base_consume: Dictionary = {  # category→日次ベース（RANK5時の基準）
    "staple": 0.80,   # 主食（小麦/豆/パン等）
    "food":   0.60,   # 食料（魚/チーズ等）
    "drink":  0.50,   # 飲料（エール/ワイン等）
    "textile":0.22,   # 繊維（羊毛/麻等）
    "material":0.15,  # 材料（木材/革/石鹸等）
    "luxury": 0.08,   # 嗜好品
    "general":0.20    # その他
}
@export var consume_base_override: Dictionary = {} # pid→ベース値の上書き（あれば最優先）
const OrderSystem = preload("res://scripts/order_system.gd")
var _orders := OrderSystem.new()
var _next_order_job_id := 1
const WarehouseSystem = preload("res://scripts/warehouse_system.gd")
const RelayTransport = preload("res://scripts/relay_transport.gd")
const RelayRecovery = preload("res://scripts/relay_recovery.gd")
var _relay_recovery := RelayRecovery.new()
var _relay_mode := "off"
const CarrierSearch = preload("res://scripts/carrier_search.gd")
var _carrier_search := CarrierSearch.new()
var _carrier_search_mode := "off"
@export_enum("off", "overlap_v1", "range_v1", "combined_v1") var carrier_search_mode: String:
    get:
        return _carrier_search_mode
    set(value):
        if value not in CarrierSearch.MODES:
            return
        if value != "off" and (relay_mode != "relay_v2" or warehouse_mode != "basic_v1"
                or order_mode != "mixed_v1" or not _purchase_config_valid()):
            return
        if _carrier_search_mode != value:
            _reset_carrier_search("mode_change")
            _carrier_search_mode = value

func _reset_carrier_search(reason: String) -> void:
    if not _carrier_search.intents.is_empty():
        for npc in traders:
            _carrier_search.clear_intent(self,npc,reason)
    _carrier_search.reset()


const CarrierEfficiency = preload("res://scripts/carrier_efficiency.gd")
var _carrier_efficiency := CarrierEfficiency.new()
var _carrier_efficiency_mode := "off"
@export_enum("off","profit_v1","wait_v1","combined_v1") var carrier_efficiency_mode: String:
    get:
        return _carrier_efficiency_mode
    set(value):
        if value not in CarrierEfficiency.MODES:
            return
        if value != "off" and (relay_mode != "relay_v2" or warehouse_mode != "basic_v1"
                or order_mode != "mixed_v1" or not _purchase_config_valid()):
            return
        if _carrier_efficiency_mode != value:
            if not _carrier_efficiency.waits.is_empty():
                for npc in traders:
                    _carrier_efficiency.clear(self,npc,"mode_change")
            _carrier_efficiency.waits.clear()
            _carrier_efficiency_mode = value

@export_enum("off", "relay_v1", "relay_v2") var relay_mode: String:
    get:
        return _relay_mode
    set(value):
        if value in ["relay_v1","relay_v2"] and warehouse_mode == "basic_v1" and order_mode == "mixed_v1" and _purchase_config_valid():
            if _relay_mode == "relay_v2" and value == "relay_v1":
                _relay_recovery.clear_all(self)
            _relay_mode = value
            if value != "relay_v2":
                carrier_search_mode = "off"
                carrier_efficiency_mode = "off"
        elif value == "off" and not _has_relay_jobs():
            _relay_mode = value
            carrier_search_mode = "off"
            carrier_efficiency_mode = "off"

func _has_relay_jobs() -> bool:
    for actor in traders:
        if actor.get("carrier_job", {}).has("hub"):
            return true
    for entry in _warehouse.book.entries.values():
        if entry.has("relay_job_id"):
            return true
    return false

var _warehouse := WarehouseSystem.new()
@export_enum("off", "basic_v1") var warehouse_mode := "off":
    set(value):
        if value == "off" and _relay_mode != "off":
            return
        if value not in ["off","basic_v1"]:
            return
        if value == "off" and not _warehouse.book.entries.is_empty():
            push_error("営業倉庫に保管中の記録があります")
            return
        if value == "basic_v1" and is_node_ready() and not Finance.uses_private_finance(finance_mode):
            push_error("営業倉庫には民間会計が必要です")
            return
        warehouse_mode = value

func get_warehouse_state() -> Dictionary:
    return _warehouse.book.duplicate(true)

func get_warehouse_info(city: String) -> Dictionary:
    var cfg: Dictionary = _warehouse.definitions.get(city,{"capacity":0,"rate":0.0}).duplicate()
    cfg.reserved = _warehouse.reserved(city)
    cfg.used = _warehouse.used(city)
    return cfg

func warehouse_deposit(owner: Array, city: String, pid: String, quantity: int, days: int) -> int:
    if _is_market_trial():
        return -1
    var result: int = _warehouse.deposit(self,owner,city,pid,quantity,days)
    if not result and _trace.active:
        _trace.row("warehouse_rejections",[day,"deposit",str(owner),_warehouse.rejection])
    return result

func warehouse_withdraw(owner: Array, id: int) -> bool:
    if _is_market_trial():
        return false
    var result: bool = _warehouse.withdraw(self,owner,id)
    if not result and _trace.active:
        _trace.row("warehouse_rejections",[day,"withdraw",str(owner),_warehouse.rejection])
    return result

func warehouse_park_commission(carrier: Array, job_id: int, days: int) -> int:
    if _is_market_trial():
        return false
    var result: int = _warehouse.park(self,carrier,job_id,days)
    if not result and _trace.active:
        _trace.row("warehouse_rejections",[day,"park",str(carrier),_warehouse.rejection])
    return result

func warehouse_handoff(authorizer: Array, receiver: Array, id: int) -> bool:
    if _is_market_trial() and (not _has_land_transport() or _land.phase != "running"):
        return false
    var result: bool = _warehouse.handoff(self,authorizer,receiver,id)
    if not result and _trace.active:
        _trace.row("warehouse_rejections",[day,"handoff",str(authorizer),_warehouse.rejection])
    return result

const MixedTransport = preload("res://scripts/mixed_transport.gd")
@export_enum("off", "observe_v1", "purchase_v1", "dual_v1", "mixed_v1") var order_mode := "off":
    set(value):
        if value != "mixed_v1" and _relay_mode != "off":
            return
        if value in OrderSystem.DISPATCH_MODES and is_node_ready() and not _purchase_config_valid():
            push_error("Order-driven dispatch requires commissioned logistics and accounting or finite finance.")
            return
        if value in OrderSystem.MODES:
            if value == "off" and order_mode != value:
                var empty := OrderSystem.EMPTY.duplicate(true)
                var previous := _orders.snapshot()
                empty.next_id = previous.next_id
                empty.last_day = previous.last_day
                _orders.restore(empty)
            order_mode = value

func _purchase_config_valid() -> bool:
    return enable_commission_logistics and Finance.uses_private_finance(finance_mode)

func get_order_state() -> Dictionary:
    return _orders.snapshot()

const DemandSystem = preload("res://scripts/demand_system.gd")
@export_enum("L", "P", "D", "B") var demand_mode: String = "B"
var _demand := DemandSystem.new()

func _uses_household_model() -> bool:
    return demand_mode == DemandSystem.HOUSEHOLD or demand_mode == DemandSystem.DEFERRED

func demand_save_model() -> String:
    return "deferred_v1" if demand_mode == DemandSystem.DEFERRED else "legacy"

var consume_rules: Dictionary = {}                 # pid→{consume_model, period_days, base?}
var _consume_period_cache: Dictionary = {}         # pid→period（最適化）

# --- Industries (lightweight, story-friendly) ---
@export var enable_industries: bool = true
@export var industries_file: String = "industries.csv"
@export_range(0.0, 3.0, 0.05) var industry_level_bonus: float = 0.25
@export var industry_log: bool = false
@export_range(0.0, 1.0, 0.05) var industry_log_util_threshold: float = 0.50

# city_id -> Array[{industry_id,name,enabled,out_pid,out_per_day,inputs{pid:ratio},level,last_util,last_out}]
var industries_by_city: Dictionary = {}

@export var pay_toll_on_depart: bool = true      # 出発時に通行料を支払う（両端都市に折半）
@export_enum("legacy", "demand_v1") var logistics_demand_mode: String = "legacy":
    set(value):
        logistics_demand_mode = value if value in DemandSystem.LOGISTICS_MODES else "legacy"
@export var logistics_demand_days: float = DemandSystem.DEFAULT_LOGISTICS_DAYS:
    set(value):
        logistics_demand_days = value if DemandSystem.valid_logistics_days(value) else DemandSystem.DEFAULT_LOGISTICS_DAYS

var _household_observations := {}
var _household_observation_day := -1
# Populated lazily during the NPC phase. Physical stock and incoming cargo are always live.
var _logistics_industry_by_city := {}
var _reuse_logistics_industry := false

@export var enable_commission_logistics := true:
    set(value):
        if not value and is_node_ready() and order_mode in OrderSystem.DISPATCH_MODES:
            push_error("Switch order_mode before disabling commissioned logistics.")
            return
        enable_commission_logistics = value
        if not value:
            carrier_efficiency_mode = "off"
@export_range(0.0, 2.0) var commission_source_keep_ratio := 1.0
@export_range(0.0, 1.0) var logistics_target_fill_ratio := 0.8
@export_range(0.0, 100.0) var logistics_reward_base := 3.0
@export_range(0.0, 10.0) var logistics_reward_per_cap_day := 0.25
@export var logistics_allow_empty_move := true:
    set(value):
        if not value and _carrier_search_mode != "off":
            _reset_carrier_search("empty_disabled")
        logistics_allow_empty_move = value
@export var logistics_depart_same_day := true
@export_range(0.0, 10000.0) var commission_city_initial_funds_per_rank := 100.0
@export var depart_same_day: bool = false      # 到着日に再出発しない（方針）

# ヒストリ＆速度
@export var history_days: int = 60               # 価格の記録日数
var _speed_mult: float = 1.0                     # 速度倍率（1x/2x/4x）

var day: int = 0


# 当日内の現在ターン（0..turns_per_day-1）
var turn: int = 0
# データ
var products: Dictionary = {}         # pid -> {"name": String, "base": float, "size": int}
var cities: Dictionary = {}           # cid -> {"name": String, "province": String, "note": String, "funds": float}
var routes: Array[Dictionary] = []    # [{"from": String, "to": String, "days": int, "toll": float}]
var adj: Dictionary = {}              # cid -> Array[String]
var stock: Dictionary = {}            # city_id -> pid -> {"qty": float, "target": float, "prod": float, "cons": float}
var price: Dictionary = {}            # city_id -> pid -> float
var history: Dictionary = {}          # city_id -> pid -> Array[float]
var traders: Array[Dictionary] = []   # list of traders

# --- Port / Water Logistics (MVP) ---
var city_ports: Dictionary = {}              # city_id -> {port_level, port_kind, zone, traffic_base}
var port_category_by_pid: Dictionary = {}    # pid -> "bulk"/"food"/"materials"/"luxury"
var water_routes: Array[Dictionary] = []      # {route_id, from, to, capacity, keep_ratio, fee, allowed_set}

# --- Key Items definitions (key_id -> row Dictionary) ---
var key_items: Dictionary = {}

# --- Debug test inventory (runtime only) ---
var debug_test_inventory_active: bool = false
var _debug_capacity_exempt_cargo: Dictionary = {}  # pid -> exempt qty
var _debug_test_inventory_snapshot: Dictionary = {}

# === Reputation / Trust ===
@export_range(0.0, 100.0, 0.1) var rep_global: float = 0.0
var rep_by_province: Dictionary = {}
var rep_by_city: Dictionary = {}  # 将来拡張用（現状は未使用）
# --- dynamics & logs (added) ---
@export var year_days: int = 360                     # 供給の季節サイクル長（ゲーム内日数）
# 供給ルール（A案：スタンダード）
var supply_rules: Dictionary = {
    # 季節・バーストを薄め頻度で多品目に拡張（A案：控えめ、長期テスト向け）
    "PR03": {"mode":"seasonal_burst", "p_base":0.010, "qty_min":6,  "qty_max":14, "amp":0.5},  # 魚介：豊漁期
    "PR05": {"mode":"seasonal_burst", "p_base":0.006, "qty_min":4,  "qty_max":12, "amp":0.6},  # 香辛料：季節便
    "PR10": {"mode":"burst",          "p_base":0.003, "qty_min":1,  "qty_max":2},              # 宝飾：希少
    "PR11": {"mode":"burst",          "p_base":0.008, "qty_min":4,  "qty_max":10},             # 油：隊商入荷
    "PR12": {"mode":"seasonal_burst", "p_base":0.008, "qty_min":3,  "qty_max":8,  "amp":0.4}, # チーズ：季節差
    "PR13": {"mode":"seasonal_burst", "p_base":0.010, "qty_min":5,  "qty_max":12, "amp":0.5}, # ワイン：収穫期
    "PR14": {"mode":"seasonal_burst", "p_base":0.006, "qty_min":6,  "qty_max":14, "amp":0.5}, # 羊毛：剪毛期
    "PR15": {"mode":"burst",          "p_base":0.007, "qty_min":4,  "qty_max":10},             # 皮革：ロット入荷
    "PR16": {"mode":"burst",          "p_base":0.006, "qty_min":2,  "qty_max":6},              # 染料：小ロット
    "PR17": {"mode":"seasonal_burst", "p_base":0.009, "qty_min":4,  "qty_max":10, "amp":0.5}, # 茶：季節便
    "PR18": {"mode":"burst",          "p_base":0.007, "qty_min":5,  "qty_max":12}              # 紙：束入荷
}


var shortage_alpha: float = 0.3              # 不足EMAの係数 (0..1)
var event_log_max: int = 200                 # 行動共有用に直近200件を保持
var _shortage_ema: Dictionary = {}           # city_id -> pid -> EMA(shortage)
var event_log: Array[String] = []            # 直近イベントログ
var _events_daily: Array[Dictionary] = []    # 日時イベントテーブル
var _events_travel: Array[Dictionary] = []   # 道中イベントテーブル
var _effects_active: Array[Dictionary] = []  # 効果レイヤ（kind, target_city, target_pid, price_mult, tax_delta, remain, src_id）

# 週報（Weekly Reports）
var intel_provinces: Array[String] = []
var weekly_reports: Array[Dictionary] = []
var _market_weekly_intel_by_prov: Dictionary = {}
var _last_snapshot_by_prov: Dictionary = {}   # prov -> {day, rows}
var _prev_snapshot_by_prov: Dictionary = {}   # ★追加：prov -> {day, rows}（一週前の「先週」）

# 供給イベント頻度コントロール（クールダウン＆上限）
@export var supply_cooldown_min_days: int = 12      # 直近イベントからこの日数は発生しない
@export var supply_cooldown_ramp_days: int = 12     # クール明けの確率を徐々に戻す日数
@export var supply_daily_cap: int = 3               # 1日に起きる供給イベントの最大件数（世界全体）
@export var supply_skip_when_above_ratio: float = 1.4  # 在庫/目標がこの比率以上ならスキップ（豊富すぎる時は入荷しない）
var _last_supply_day: Dictionary = {}               # city_id -> pid -> last_day

# --- Emergency supply (破綻回避用の安全柵) ---
@export var enable_emergency_supply: bool = false
@export var emergency_supply_min_days: int = 5
@export var emergency_supply_ratio_threshold: float = 0.15
@export var emergency_supply_qty_ratio: float = 0.08
@export var emergency_supply_daily_cap: int = 2
@export var emergency_supply_cooldown_days: int = 10
@export var emergency_supply_min_target: float = 6.0
@export var emergency_supply_categories: Array[String] = ["staple","food","drink","textile","material"]

var _emergency_shortage_streak: Dictionary = {}  # city_id -> pid -> int
var _emergency_last_day: Dictionary = {}         # city_id -> pid -> int

# --- Debug / Stats & Seasonal gates ---
@export var supply_debug_boost_enable: bool = true
@export var supply_debug_boost: float = 1.35                 # デバッグ時の発火確率ブースト
@export var log_each_supply_event: bool = true              # 1件ごとのログ出力を抑制（デフォルトOFF）
@export var log_daily_supply_count: bool = true              # 日次件数のみログ出力

@export var log_event_dice: bool = true                    # イベントダイスのデバッグ出力（ON/OFF）
@export var log_event_dice_verbose: bool = false           # さらに詳細（重み一覧など）

# ルート危険度と護衛による重み補正（道中イベント用）
@export var travel_bad_weight_per_hazard: float = 0.6      # 危険度1.0で悪イベント重み +60%
@export var travel_bad_weight_per_escort: float = -0.4     # 護衛Lv1で悪イベント重み -40%
@export var travel_good_weight_per_hazard: float = -0.2    # 危険度で良イベントはやや減
@export var travel_good_weight_per_escort: float = 0.3     # 護衛で良イベントはやや増
@export_range(0, 50, 1) var travel_roll_shift_max: int = 20
@export var escort_enabled: bool = true
@export_range(0, 3, 1) var escort_level_max: int = 3
@export_range(0.0, 10.0, 0.1) var escort_cost_per_day_lv1: float = 0.6
@export_range(0.0, 10.0, 0.1) var escort_cost_per_day_lv2: float = 1.2
@export_range(0.0, 10.0, 0.1) var escort_cost_per_day_lv3: float = 2.0
@export_range(0.0, 1.0, 0.01) var escort_bandit_layer_reduction_per_level: float = 0.15
@export var escort_templates_csv_path: String = "res://data/escort_templates.csv"
@export var escort_offer_count_tier1: int = 2
@export var escort_offer_count_tier2: int = 3
@export var escort_offer_count_tier3: int = 4
@export var escort_offer_count_tier4: int = 5
@export var escort_offer_cache_enabled: bool = true
var escort_templates: Array[Dictionary] = []
var escort_offers_by_city: Dictionary = {}
var escort_offer_seed_salt: String = "escort_offer_v01"
@export var convoy_condition_enabled: bool = true
@export_range(1, 100, 1) var convoy_condition_max: int = 100
@export_range(0, 10, 1) var convoy_wear_base: int = 1
@export_range(0.0, 2.0, 0.05) var convoy_wear_k_terrain: float = 0.60
@export_range(0.0, 2.0, 0.05) var convoy_wear_k_water: float = 0.20
@export_range(0.0, 2.0, 0.05) var convoy_wear_k_weather: float = 0.30
@export var convoy_delay_enabled: bool = true
@export_range(0.0, 0.25, 0.001) var convoy_delay_prob_40_69: float = 0.015
@export_range(0.0, 0.25, 0.001) var convoy_delay_prob_20_39: float = 0.040
@export_range(0.0, 0.25, 0.001) var convoy_delay_prob_0_19: float = 0.080
@export_range(0, 3, 1) var convoy_delay_days_40_69: int = 1
@export_range(0, 3, 1) var convoy_delay_days_20_39: int = 1
@export_range(0, 5, 1) var convoy_delay_days_0_19: int = 2
@export var route_hazard_map: Dictionary = {}
@export var hazard_layer_weights: Dictionary = {"bandit":1.0,"terrain":0.8,"weather":0.8,"water":0.9,"politics":0.7}

# --- Travel Dice (d100) ---
@export_range(0, 20, 1) var travel_good_width_base: int = 5
@export_range(1, 5, 1) var travel_great_max_roll: int = 2
@export_range(1, 100, 1) var travel_fixed_misc_roll: int = 98
@export_range(1, 100, 1) var travel_fixed_bad_roll: int = 99
@export_range(1, 100, 1) var travel_fixed_worst_roll: int = 100

# --- Weather ---
const WEATHER_SUNNY: int = 0
const WEATHER_CLOUDY: int = 1
const WEATHER_RAIN: int = 2
const WEATHER_STORM: int = 3

@export var weather_system_enabled: bool = true
@export_range(3, 14, 1) var weather_forecast_days: int = 7
@export_range(0.0, 0.2, 0.001) var weather_storm_chance: float = 0.02  # 雨のうち2%は嵐

var _weather_forecast_start_day: int = 0
var _weather_forecast: Array[Dictionary] = []  # {day:int, state:int, severity:int, known:bool}

var route_hazard_layers: Dictionary = {}    # key -> {kind:value}
var route_hazard_deltas: Dictionary = {}    # key -> {kind: Array[Dictionary]}
var route_id_to_key: Dictionary = {}        # "RT01" -> "RE0001-RE0002"
               # 例: { "RE0004-RE0005": 0.6, "RE0002-RE0003": 0.2 }

# 月別・季節別の係数（枠組み）
@export var monthly_supply_mult: Array = [
    0.85, # 1月（冬：やや少なめ）
    0.85, # 2月（冬）
    1.00, # 3月（春）
    1.00, # 4月（春）
    1.00, # 5月（春）
    1.00, # 6月（夏）
    1.00, # 7月（夏）
    1.00, # 8月（夏）
    1.25, # 9月（秋：やや多め）
    1.25, # 10月（秋）
    1.25, # 11月（秋）
    0.85  # 12月（冬）
]
@export var season_supply_mult: Dictionary = {
    "spring": 1.00,
    "summer": 1.00,
    "autumn": 1.10,
    "winter": 0.92
}

# --- Contracts: settings / state ---
@export var contracts_enabled: bool = true
@export var contracts_offer_min: int = 3
@export var contracts_offer_max: int = 5
@export var contracts_active_limit: int = 3
@export var contracts_deadline_min: int = 8
@export var contracts_deadline_max: int = 20
@export var contracts_reward_k: float = 0.25
@export var contracts_rep_success_default: float = 1.0
@export var contracts_rep_failure_default: float = -1.0

var _contracts_rarity_weights := {
    "common": 55.0, "uncommon": 28.0, "rare": 12.0, "epic": 5.0
}

var _contract_offers: Dictionary = {}   # city_id -> Array[Dictionary]
var _contracts_active: Array[Dictionary] = []
var _contracts_next_id: int = 1
var _contracts_last_month_key: String = ""
var _contracts_last_sweep_day: int = -1


# === Weekly Report / Delayed mode switches ===
@export var weekly_report_delayed_mode: bool = true           # ← 遅延モードON/OFF（デフォ OFF）
@export var weekly_report_delayed_include_live: bool = true    # ← 遅延時に“現在値のプレビュー”も併記

# 未充足需要（バックログ）: city_id -> pid -> float
var backlog: Dictionary = {}

# バックログ吸収のON/OFF（ON推奨）
@export var use_backlog_absorption: bool = true

# 価格弾力性（ε）: カテゴリごと。cons = base * pow(mid/base, -ε)
@export var elasticity_by_category: Dictionary = {
    "staple": 0.3,   # 小麦・豆などの主食は鈍い
    "food":   0.4,
    "drink":  0.5,
    "textile":0.6,
    "material":0.4,
    "luxury": 1.0,   # 嗜好品は効きが強い
    "general":0.5
}

@export var supply_min_batch: float = 1.0       # 最小放出ロット（整数化前の閾値）
@export var supply_max_batch: float = 6.0       # 1回の最大放出量（市場へのドカ出し抑制）
@export var supply_cooldown_days: int = 2       # 最低クールダウン（日）
@export var supply_cooldown_jitter: int = 2     # クールダウンに乗る±揺らぎ（日）0なら固定
@export var supply_use_poisson: bool = false    # trueなら指数分布の間隔（上級）
var _supply_sched: Dictionary = {}   # city_id -> pid -> { "buf":float, "next":int, "cool":int, "phase":int }


# 価格更新時に「目標在庫」にバックログを何割足すか（1.0=全量）
@export var backlog_target_weight: float = 1.0

# === Backlog 吸収・蒸発の調整 ===
@export var backlog_absorb_rate: float = 0.50      # 入荷(added)のうち、即時にバックログへ回す比率（0〜1）
@export var backlog_absorb_daily_cap: float = 3.0  # バックログ即時吸収の1日上限（都市×品目）。0で上限なし
@export var backlog_decay_rate: float = 0.03       # バックログの日次自然減（3%/日）。0で減衰なし


# 目標在庫の自動補正（CSV target<=1 のとき、ランク別 safety_days × 平常消費 で補う）
@export var auto_target_fill_enable: bool = true


# デバッグ用カウンタ
var supply_count_today: int = 0
var supply_count_total: int = 0
var supply_count_by_month: Dictionary = {}   # "YYYY-MM" -> int
var supply_count_by_city: Dictionary = {}    # city_id -> int
var supply_count_by_pid: Dictionary = {}     # pid -> int
var _price_reason_today: Dictionary = {}     # city_id -> pid -> reason（最新再計算）
var _price_reason_last_day: int = -1
var _price_reason_day_end: Dictionary = {}   # city_id -> pid -> reason（日次確定）
var _price_reason_day_end_day: int = -1


var _loader: CsvLoader
var _timer: Timer
var _paused: bool = false

const LandTrial = preload("res://scripts/economy_land_trial.gd")
var _land: LandTrial
var _land_stepping := false

const MarketTrial = preload("res://scripts/economy_market_trial.gd")
var _market_trial: MarketTrial
var _market_trial_options: Dictionary = {}
var _market_trial_pending: Dictionary = {}
var _market_trial_error := ""
var _economy_profile_locked := false
const D3A_SCENE := "res://scenes/d3a_sandbox.tscn"
const D3A_CONTROLLER := "res://scripts/d3a_sandbox.gd"
var _d3a_owner: Node
var _d3a_day_active := false
var _d3a_stop_reason := ""
var _d3a_action_revision := 0
const PlayerContracts = preload("res://scripts/player_contract_system.gd")
var _player_contracts: PlayerContracts
var _d3b_day_notices: Array = []
var _d3a_intel := preload("res://scripts/d3a_market_intel.gd").new()



# -------- utils --------
func _num(x) -> float:
    var s: String = str(x)
    s = s.replace(" ", "").replace("，", "").replace(",", "")
    s = s.replace("．", ".").replace("－", "-")
    var fw := "０１２３４５６７８９"
    for i in range(10):
        s = s.replace(fw.substr(i, 1), str(i))
    s = s.strip_edges()
    if s == "":
        return 0.0
    if s.is_valid_float():
        return s.to_float()
    if s.is_valid_int():
        return float(s.to_int())
    var acc := ""
    for ch in s:
        if "0123456789.-".find(ch) != -1:
            acc += ch
    return acc.to_float() if acc != "" else 0.0

# -------- lifecycle --------
func _ready() -> void:
    _economy_profile_locked = true
    if _is_market_trial():
        _ready_market_trial()
        return
    if order_mode in OrderSystem.DISPATCH_MODES and not _purchase_config_valid():
        push_error("Order-driven dispatch requires commissioned logistics and accounting or finite finance.")
        order_mode = "off"
    randomize()
    _loader = CsvLoader.new()
    add_child(_loader)
    load_data()
    var warehouse_file := data_dir + "warehouses.csv"
    var warehouse_rows := _loader.load_csv_dicts(warehouse_file) if FileAccess.file_exists(warehouse_file) else []
    var depot := WarehouseSystem.master(warehouse_rows,cities)
    if not depot.ok:
        push_error("営業倉庫マスターが不正です")
    _warehouse.definitions = depot.get("definitions",{})
    if warehouse_mode == "basic_v1" and (not depot.ok or not Finance.uses_private_finance(finance_mode)):
        push_error("営業倉庫には有効なマスターと民間会計が必要です")
        warehouse_mode = "off"
    # _load_ports_and_water_routes() # load_data() 内でも呼ばれるため重複を避ける
    _normalize_targets_after_load()
    _init_reputation()
    build_graph()
    update_prices()
    init_traders()
    init_player()

    _timer = Timer.new()
    _timer.wait_time = day_seconds
    _timer.one_shot = false
    _timer.autostart = false
    add_child(_timer)
    _timer.timeout.connect(_on_day_tick)
    set_speed(1.0)

    _paused = true
    _log("World ready. Cities=%d, Products=%d, Routes=%d" % [cities.size(), products.size(), routes.size()])
    day = _calc_day_index_for_start(start_month, start_dom)

    # 天気の先読みは day 確定後に初期化する
    _weather_init_forecast()
    _capture_save_defaults()

    world_updated.emit()

# D-1 has an explicit entry point for a bare headless World. The normal scene
# continues to start on the legacy path, including child Story/UI initialization.
func select_economy_profile(profile: String, options: Dictionary = {}) -> Dictionary:
    if _economy_profile_locked or is_inside_tree() or _d3a_owner != null or _mr4_owner != null:
        return MarketTrial.failure("the economy profile is locked after entering the tree")
    if profile == "legacy" and options.is_empty():
        _market_trial_options = {}
        return {"ok": true}
    if profile != MarketTrial.PROFILE:
        return MarketTrial.failure("unknown economy profile or options")
    if DisplayServer.get_name() != "headless" or get_child_count() != 0:
        return MarketTrial.failure("D-1 requires a bare headless World")
    return _configure_market_trial(options)


var _mr4_owner: Node


func _mr4_scene(scene: Node) -> bool:
    return is_instance_valid(scene) and scene.is_inside_tree() and scene.get_parent() == scene.get_tree().root \
        and scene.scene_file_path == "res://scenes/mr4_sandbox.tscn" and scene.get_script() != null \
        and scene.get_script().resource_path == "res://scripts/mr4_sandbox.gd"


func select_mr4_sandbox(scene: Node) -> Dictionary:
    if _economy_profile_locked or is_inside_tree() or _is_market_trial() or get_child_count() or not _mr4_scene(scene):
        return MarketTrial.failure("MR4 requires a dedicated owner")
    finance_mode = "finite"
    external_trade_mode = "off"
    var result := _configure_market_trial({"start_day": 119, "price_policy": "local_v1",
        "market_reconstruction_mode": MarketTrial.Local.MODE})
    if result.ok:
        _mr4_owner = scene
        enable_stalls = false
        enable_fairs = false
    return result


func select_d3a_sandbox(scene: Node, policy: String, contract_mode: String = "off") -> Dictionary:
    if _economy_profile_locked or is_inside_tree() or _is_market_trial() or get_child_count() != 0:
        return MarketTrial.failure("sandbox configuration is only available for an unconfigured World")
    if not _d3a_scene_valid(scene) or not policy in ["floor_v1", "reorder_lot_v1"] or not contract_mode in PlayerContracts.MODES:
        return MarketTrial.failure("invalid sandbox scene, order policy or contract mode")
    finance_mode = "finite"
    external_trade_mode = "off"
    enable_external_signal = false
    enable_travel_events = false
    use_event_dice = false
    weekly_report_delayed_mode = true
    weekly_report_delayed_include_live = false
    var selected := _configure_market_trial({"start_day": 119, "land_seed": 40401,
        "price_policy": "local_v1", "land_policy": "mixed_relay_v1",
        "order_quantity_policy": policy, "arrival_policy": "policy_default"})
    if selected.ok:
        _d3a_owner = scene
        if contract_mode == "procurement_v1":
            _player_contracts = PlayerContracts.new()
    return selected


func _d3a_scene_valid(scene: Node) -> bool:
    return is_instance_valid(scene) and scene.is_inside_tree() and scene.get_parent() == scene.get_tree().root \
        and scene.scene_file_path == D3A_SCENE and scene.get_script() != null \
        and scene.get_script().resource_path == D3A_CONTROLLER


func is_d3a_sandbox() -> bool:
    return is_instance_valid(_d3a_owner)


func _configure_market_trial(options: Dictionary) -> Dictionary:
    var defaults := {"start_day": _calc_day_index_for_start(start_month, start_dom), "reserve": "standard",
        "schedule": "phased_v1", "price_policy": MarketTrial.MarketPrice.FIXED, "land_policy": "off",
        "carrier_cost_policy": "paid_v1", "land_seed": 40401, "order_quantity_policy": "floor_v1",
        "arrival_policy": "policy_default", "master_dir": "res://data/economy_v1/",
        "household_dir": "res://data/economy_v1/household/", "service_dir": "res://data/economy_v1/"}
    for key in options:
        if key == "market_reconstruction_mode":
            var mode: Variant = options[key]
            if not mode is String or not mode in ["off", MarketTrial.PurposeStock.MODE, MarketTrial.OrderDemand.MODE, MarketTrial.Regional.MODE, MarketTrial.Local.MODE]:
                return MarketTrial.failure("unknown market_reconstruction_mode")
            if mode != "off":
                defaults[key] = mode
            # Explicit off keeps the existing options and fingerprints.
            continue
        if not defaults.has(key):
            return MarketTrial.failure("unknown D-1 option: " + str(key))
        defaults[key] = options[key]
    if not MarketTrial.integer_valid(defaults.start_day, 0, 9007199254740989):
        return MarketTrial.failure("invalid trial start day")
    if not defaults.reserve is String or not MarketTrial.DAYS_BY_STOCK.has(defaults.reserve):
        return MarketTrial.failure("unknown trial reserve policy")
    if not defaults.schedule is String or not defaults.schedule in ["phased_v1", "synchronized_v1"]:
        return MarketTrial.failure("unknown trial maintenance schedule")
    if not defaults.price_policy is String or not MarketTrial.MarketPrice.POLICIES.has(defaults.price_policy):
        return MarketTrial.failure("unknown trial price policy")
    if not defaults.land_policy is String or not defaults.land_policy in LandTrial.POLICIES:
        return MarketTrial.failure("invalid land policy")
    if not defaults.carrier_cost_policy is String or not defaults.carrier_cost_policy in LandTrial.COST:
        return MarketTrial.failure("invalid carrier cost policy")
    if not MarketTrial.integer_valid(defaults.land_seed, 0, 9007199254740991):
        return MarketTrial.failure("invalid land seed")
    defaults.land_seed = int(defaults.land_seed)
    var transports: bool = defaults.land_policy in ["direct_v1", "mixed_relay_v1"]
    if not defaults.order_quantity_policy is String or not defaults.order_quantity_policy in LandTrial.Comparison.POLICIES \
        or not defaults.arrival_policy is String or not defaults.arrival_policy in LandTrial.Comparison.ARRIVALS:
        return MarketTrial.failure("invalid quantity/arrival policy")
    if (defaults.order_quantity_policy != "floor_v1" and (not transports or defaults.start_day > 9007199254730991)) \
        or (defaults.arrival_policy == "legacy_total" and defaults.order_quantity_policy != "reorder_lot_v1"):
        return MarketTrial.failure("quantity/arrival policy is incompatible with the land trial")
    if (defaults.land_policy != "off" and (defaults.price_policy != "local_v1" or finance_mode != "finite")) or (not transports and defaults.carrier_cost_policy != "paid_v1"):
        return MarketTrial.failure("land profiles require local_v1/finite and a compatible cost policy")
    if transports and (not enable_commission_logistics or not logistics_unlock_cross_province):
        return MarketTrial.failure("land transport requires the existing carrier fleet")
    for key in ["master_dir", "household_dir", "service_dir"]:
        if not defaults[key] is String or defaults[key].is_empty():
            return MarketTrial.failure("invalid D-1 data directory: " + key)
    if not _market_trial_modes_valid():
        return MarketTrial.failure("D-1 requires external/warehouse/order/relay/carrier/recirculation/public-spending off and legacy or finite finance")
    if defaults.has("market_reconstruction_mode") and (defaults.land_policy != "off" \
            or defaults.price_policy != "local_v1" or finance_mode != "finite" \
            or defaults.order_quantity_policy != "floor_v1" or defaults.arrival_policy != "policy_default"):
        return MarketTrial.failure("purpose_stock_v1 requires standalone finite/local_v1/floor_v1/policy_default")
    if defaults.get("market_reconstruction_mode") in [MarketTrial.OrderDemand.MODE, MarketTrial.Regional.MODE, MarketTrial.Local.MODE] \
            and defaults.start_day > MarketTrial.OrderDemand.MAX_DAY - MarketTrial.OrderDemand.POLICY.small_days:
        return MarketTrial.failure("purpose order forecast date out of range")
    defaults.start_day = int(defaults.start_day)
    _market_trial_options = defaults
    return {"ok": true}


func _is_market_trial() -> bool:
    return not _market_trial_options.is_empty()


func _is_purpose_stock_trial() -> bool:
    return _market_trial_options.has("market_reconstruction_mode")


func _market_trial_modes_valid() -> bool:
    if _is_purpose_stock_trial() and _market_trial != null:
        if finance_mode != "finite" or enable_water_logistics \
                or enable_travel_events or use_event_dice or enable_player_decay or enable_external_signal:
            return false
    if _land != null:
        return finance_mode == "finite" and external_trade_mode == "off" and npc_recirculation_mode == "off" \
            and public_spending_mode == "off" and _land.profile_signature == _land.signature(self)
    return (finance_mode in ["legacy", "finite"] and external_trade_mode == "off" and order_mode == "off"
        and warehouse_mode == "off" and relay_mode == "off" and carrier_search_mode == "off"
        and carrier_efficiency_mode == "off" and npc_recirculation_mode == "off" and public_spending_mode == "off")


func economy_profile_status() -> Dictionary:
    if not _is_market_trial():
        return {"ok": true, "profile": "legacy"}
    return {"ok": _market_trial != null, "profile": MarketTrial.PROFILE, "error": _market_trial_error}


func _ready_market_trial() -> void:
    _paused = true
    var sandbox_context := is_d3a_sandbox() and get_parent() == _d3a_owner and _d3a_scene_valid(_d3a_owner)
    var mr4 := _mr4_owner != null and get_parent() == _mr4_owner and _mr4_scene(_mr4_owner)
    var trial_context := mr4 or _mr4_owner == null and not is_d3a_sandbox() and DisplayServer.get_name() == "headless"
    if _is_purpose_stock_trial() and (not trial_context or finance_mode != "finite"):
        _market_trial_error = "purpose_stock_v1 requires a bare headless World with finite finance"
        return
    if get_child_count() != 0 or not (sandbox_context or trial_context) or not _market_trial_modes_valid():
        _market_trial_error = "D-1 is only available in a bare headless World with supported modes"
        return
    if _market_trial_options.land_policy != "off" and (finance_mode != "finite" or not enable_commission_logistics
        or private_funds_per_rank != 1000.0 or commission_city_initial_funds_per_rank != 100.0
        or logistics_reward_base != 3.0 or logistics_reward_per_cap_day != 0.25):
        _market_trial_error = "land trials require finite S0 and the approved opening funds"
        return
    var geography := _read_market_trial_geography()
    if not geography.ok:
        _market_trial_error = geography.error
        return
    var public := {}
    var private := {}
    if not MarketTrial.quantity_valid(private_funds_per_rank) or not MarketTrial.quantity_valid(commission_city_initial_funds_per_rank):
        _market_trial_error = "invalid D-1 funds configuration"
        return
    for cid in geography.cities:
        var legacy_rank: int = geography.cities[cid].rank
        public[cid] = legacy_rank * commission_city_initial_funds_per_rank if enable_commission_logistics else 0.0
        if finance_mode == "finite":
            private[cid] = legacy_rank * private_funds_per_rank
            if not MarketTrial.quantity_valid(private[cid]):
                _market_trial_error = "invalid D-1 initial private funds"
                return
        if not MarketTrial.quantity_valid(public[cid]):
            _market_trial_error = "invalid D-1 initial public funds"
            return
    var funds := {"public": public, "private": private, "treasury": {}, "player": 500.0}
    var trial := MarketTrial.new()
    var regional_costs := {}
    if _market_trial_options.get("market_reconstruction_mode") in [MarketTrial.Regional.MODE, MarketTrial.Local.MODE]:
        regional_costs = {"travel_per_day": travel_cost_per_day, "tax_per_capacity": travel_tax_per_cap,
            "pay_toll": pay_toll_on_depart, "sale_tax": trade_tax_rate, "rank_tax_k": rank_tax_k,
            "rank_multipliers": rank_travel_multipliers}
    var prepared := trial.initialize(_market_trial_options, geography, funds, regional_costs)
    if not prepared.ok:
        _market_trial_error = prepared.error
        if not prepared.get("errors", []).is_empty():
            _market_trial_error += ": " + str(prepared.errors[0])
        return
    var canonical := trial.get_catalog()
    if canonical.cities.size() != geography.cities.size():
        _market_trial_error = "World and economy catalog city sets differ"
        return
    for cid in geography.cities:
        var city: Dictionary = geography.cities[cid]
        var definition: Dictionary = canonical.cities[cid]
        if city.rank != definition.legacy_rank or city.name != definition.name or city.province != definition.province:
            _market_trial_error = "World and economy catalog city definitions differ: " + cid
            return
        city["legacy_rank"] = city.rank
        city.rank = definition.rank_candidate
        city.funds = public[cid]
    cities = geography.cities
    routes.assign(geography.routes)
    adj = geography.adj
    for route in routes:
        route_id_to_key[route.route_id] = _route_key(route.from, route.to)
    city_ports = geography.ports
    _warehouse.definitions = geography.warehouses
    if _is_purpose_stock_trial():
        enable_water_logistics = false
        enable_travel_events = false
        use_event_dice = false
        enable_player_decay = false
        enable_external_signal = false
    products = prepared.products
    stock = prepared.stock
    price = prepared.price
    city_private = private
    if finance_mode == "finite":
        finance_initialization = {"reason": "new_game", "coefficient": private_funds_per_rank}
    init_player()
    day = _market_trial_options.start_day
    turn = 0
    _market_trial = trial
    if _market_trial_options.land_policy != "off":
        _land = LandTrial.new()
        if _market_trial_options.land_policy in ["direct_v1", "mixed_relay_v1"]:
            order_mode = "dual_v1" if _market_trial_options.land_policy == "direct_v1" else "mixed_v1"
            if order_mode == "mixed_v1":
                warehouse_mode = "basic_v1"
                relay_mode = "relay_v2"
                carrier_search_mode = "overlap_v1"
                carrier_efficiency_mode = "wait_v1"
            _init_trader_fleet()
            _master.capture(stock, price, {}, {}, cities, products, {}, adj, {})
            _master.warehouses = _warehouse.definitions.duplicate(true)
            for cid in adj:
                _master.route_days[cid] = {}
                for dst in adj[cid]:
                    _master.route_days[cid][dst] = _route_days(cid, dst)
        _land.configure(self, _market_trial_options)
    if is_d3a_sandbox():
        _d3a_intel.visit(self)
    if _player_contracts != null:
        _player_contracts.configure(self)
    world_updated.emit()


func _read_market_trial_geography() -> Dictionary:
    var reader := CsvLoader.new()
    var city_rows := reader.load_csv_dicts(data_dir + "cities.csv")
    var route_rows := reader.load_csv_dicts(data_dir + "routes.csv")
    var port_rows := reader.load_csv_dicts(data_dir + city_ports_file)
    var warehouse_rows := reader.load_csv_dicts(data_dir + "warehouses.csv")
    reader.free()
    if city_rows.is_empty() or route_rows.is_empty() or port_rows.is_empty() or warehouse_rows.is_empty():
        return MarketTrial.failure("missing trial geography")
    var map := {"ok": true, "cities": {}, "routes": [], "ports": {}, "adj": {}}
    for row in city_rows:
        var cid: String = row.city_id
        if cid.is_empty() or map.cities.has(cid):
            return MarketTrial.failure("duplicate or blank city: " + cid)
        map.cities[cid] = {"name": row.name, "province": row.province,
            "note": row.get("note", ""), "rank": int(_num(row.CityRANK))}
        map.adj[cid] = []
    var route_ids := {}
    for row in route_rows:
        var a: String = row.from
        var b: String = row.to
        if not map.cities.has(a) or not map.cities.has(b) or route_ids.has(row.route_id) or a == b:
            return MarketTrial.failure("invalid trial road: " + str(row.route_id))
        route_ids[row.route_id] = true
        map.routes.append({"route_id": row.route_id, "from": a, "to": b, "days": int(_num(row.days)), "toll": _num(row.toll)})
        if b not in map.adj[a]:
            map.adj[a].append(b)
            map.adj[b].append(a)
    for row in port_rows:
        var cid: String = row.city_id
        if not map.cities.has(cid) or map.ports.has(cid):
            return MarketTrial.failure("invalid trial port: " + cid)
        map.ports[cid] = {"port_level": clampi(int(_num(row.port_level)), 0, 5), "port_kind": row.port_kind,
            "zone": row.zone, "traffic_base": _num(row.traffic_base), "notes": row.get("notes", "")}
    var warehouse := WarehouseSystem.master(warehouse_rows, map.cities)
    if not warehouse.ok:
        return MarketTrial.failure("invalid trial warehouse definitions")
    map["warehouses"] = warehouse.definitions
    return map


func get_market_purpose_orders() -> Dictionary:
    return {} if _market_trial == null else _market_trial.purpose_order_snapshot()


func get_market_purpose_stock(cid: String, pid: String) -> Dictionary:
    return {} if _market_trial == null else _market_trial.purpose_view(cid, pid)


func get_market_external_stock(cid: String, pid: String) -> Dictionary:
    return {} if _market_trial == null else _market_trial.external_view(cid, pid)


func get_market_trial_nominal() -> Dictionary:
    return _market_trial.get_nominal() if _market_trial != null else {}


func get_market_trial_catalog() -> Dictionary:
    return _market_trial.get_catalog() if _market_trial != null else {}


func get_market_trial_price_info(cid: String, pid: String) -> Dictionary:
    if _market_trial == null or not cities.has(cid) or not products.has(pid):
        return {}
    var info := _market_trial.price_info(cid, pid, day, products[pid].base, get_mid_price(cid, pid), stock[cid].get(pid, {}))
    if _has_land_transport() and info.registered:
        info.local_target_reference_only = true
    return info


func get_market_trial_price_history(cid: String, pid: String) -> Dictionary:
    return {} if _market_trial == null else _market_trial.price_history(cid, pid)


func get_market_trial_regional_structure() -> Dictionary:
    return {} if _market_trial == null else _market_trial.regional_structure()


func get_market_trial_regional_margins() -> Dictionary:
    return {} if _market_trial == null else _market_trial.regional_margins()


func get_market_trial_regional_offers() -> Dictionary:
    return {} if _market_trial == null else _market_trial.regional_offers()


func get_market_trial_price_parameters() -> Dictionary:
    return {} if _market_trial == null else _market_trial.price_parameters()


func _has_land_transport() -> bool:
    return _land != null and _land.transports()


func _land_can_receive(cid: String, pid: String, added: float) -> bool:
    return added > 0.0 and stock.has(cid) and products.has(pid) and MarketTrial.quantity_valid(
        stock[cid].get(pid, {}).get("qty", 0.0) + added)


func step_land_trial_day(candidate_day: Variant, level: String = "core", fail_at: String = "") -> Dictionary:
    if is_d3a_sandbox() and not _d3a_day_active:
        return MarketTrial.failure("use the D-3a day entry point")
    if _land == null or _land.phase != "complete" or _land_stepping or not _market_trial_modes_valid():
        return MarketTrial.failure("land trial is unavailable or requires checkpoint restore")
    if not level in LandTrial.LEVELS or turn != 0 or not MarketTrial.integer_valid(candidate_day, day + 1, day + 1):
        return MarketTrial.failure("invalid land step")
    var current_funds := LandTrial.total(LandTrial.funds(self))
    if absf(current_funds - (94700.0 if _has_land_transport() else 92900.0)) > MarketTrial.EPSILON:
        return MarketTrial.failure("invalid opening land funds")
    var core_failure := "" if fail_at.begins_with("land_") else fail_at
    if fail_at.begins_with("land_") and not fail_at in ["land_after_core", "land_settlement"]:
        return MarketTrial.failure("unknown land failure injection point")
    var core := _market_trial.prepare(int(candidate_day), stock, price, _market_trial_funds(), {}, level != "off", core_failure)
    if not core.ok:
        return core
    if fail_at == "commit":
        return MarketTrial.failure("injected failure before core commit")
    _land_stepping = true
    _land.phase = "running"
    _land.level = level
    _land.events = []
    _land.rejects = {}
    _land.reject_samples = 0
    _adopt_market_day(core)
    _land.event_day = day
    var expired := _player_contracts.expire(self) if _player_contracts != null and fail_at != "land_after_core" else {"ok": true}
    _d3b_day_notices = expired.get("receipts", [])
    var opening_arrivals := _land.arrivals(self) if level != "off" else []
    var mass := d3a_quantities() if is_d3a_sandbox() else LandTrial.quantities(self)
    var opening := LandTrial.funds(self)
    var projection := {} if fail_at == "land_after_core" or not expired.ok else _land.project(self)
    var completed: bool = projection.get("ok", false)
    if completed:
        _orders.evaluate(self, _land.forecast)
        completed = fail_at != "land_settlement" and (not _has_land_transport() or _run_land_actors())
    completed = completed and is_finite(LandTrial.total(LandTrial.funds(self))) \
        and absf(current_funds - LandTrial.total(LandTrial.funds(self))) <= MarketTrial.EPSILON \
        and LandTrial.same_mass(mass, d3a_quantities() if is_d3a_sandbox() else LandTrial.quantities(self))
    _land.phase = "complete" if completed else "failed"
    if not completed:
        _land_stepping = false
        return expired if not expired.ok else MarketTrial.failure("land phase stopped after core; restore the preceding completed day")
    var result := {"ok": true, "day": day, "phase": "after_land_commit", "funds": LandTrial.funds(self)}
    if level != "off":
        result.merge({"core": core.report, "forecast": _land.forecast.duplicate(true), "orders": _orders.snapshot(),
            "actors": traders.duplicate(true), "warehouse": _warehouse.book.duplicate(true),
            "events": _land.events, "rejects": _land.rejects, "funds_before_land": opening,
            "arrivals_before": opening_arrivals, "arrivals": _land.arrivals(self), "market_final": _land.markets(self)})
    if not is_d3a_sandbox():
        world_updated.emit()
    _land_stepping = false
    return result


func _run_land_actors() -> bool:
    if relay_mode != "off":
        _warehouse.tick(self, true)
        _relay_recovery.prune(self)
    for actor in traders:
        var arrived: bool = actor.enroute and actor.arrival_day <= day
        var carrier: bool = actor.role == "logistics"
        var prior: Dictionary = actor.get("carrier_job", {}).duplicate(true)
        var kind: String = prior.get("movement_kind", "")
        var redepart := logistics_depart_same_day if carrier else depart_same_day
        var searching: bool = carrier and carrier_search_mode != "off"
        if actor.enroute or not _relay_recovery.assignment(self, actor).is_empty():
            _carrier_efficiency.clear(self, actor, "location_or_existing_work")
        if searching:
            _carrier_search.before_turn(self, actor)
            if actor.enroute and (not arrived or not redepart):
                _carrier_search.waits.erase(actor.id)
        if arrived:
            if carrier:
                if not _finish_carrier_leg(actor):
                    return false
                _land.event("carrier_arrive", {"actor": actor.id, "movement": prior})
                if kind == "empty" and relay_mode == "relay_v2":
                    _relay_recovery.arrive(self, actor)
            else:
                _arrive_and_trade(actor)
                _land.event("profit_arrive", {"actor": actor.id, "city": actor.city})
        if actor.enroute:
            continue
        if carrier and (redepart or not arrived):
            _plan_carrier_day(actor, not arrived or kind != "empty")
            if searching:
                _carrier_search.after_turn(self, actor)
        elif not carrier:
            if not arrived and _cargo_used(actor) > 0:
                _finite_npc_sale(actor, "retry")
            if _cargo_used(actor) == 0 and (redepart or not arrived):
                _plan_and_depart(actor, _best_trade_profit_from(actor.city, actor))
    if warehouse_mode == "basic_v1":
        _warehouse.tick(self)
        for entry in _warehouse.book.entries.values():
            if entry.kind == "relay" and entry.has("relay_job_id"):
                RelayTransport.record_wait(self, entry, _relay_recovery.reason(self, entry))
    return true


func _market_trial_funds() -> Dictionary:
    var public := {}
    var treasury := {}
    for cid in cities:
        public[cid] = cities[cid].funds
        if cities[cid].has("treasury"):
            treasury[cid] = cities[cid].treasury
    return {"public": public, "private": city_private, "treasury": treasury, "player": player.get("cash", 0.0)}


func prepare_market_trial_day(candidate_day: Variant, incoming: Dictionary = {}, detail: bool = true,
    fail_at: String = "", regional_closed_roads: Variant = null) -> Dictionary:
    _market_trial_pending = {}
    if _mr4_owner != null or _land != null or _market_trial == null or not _market_trial_modes_valid():
        return MarketTrial.failure("standalone market preparation is unavailable")
    if not MarketTrial.integer_valid(candidate_day, day + 1, day + 1) or turn != 0:
        return MarketTrial.failure("expected the next D-1 day at turn zero")
    var funding := _market_trial_funds()
    var prepared := _market_trial.prepare(int(candidate_day), stock, price, funding, incoming, detail, fail_at, regional_closed_roads)
    if not prepared.ok:
        return prepared
    var ticket := RefCounted.new()
    _market_trial_pending = {"ticket": ticket, "candidate": prepared, "before_stock": stock.duplicate(true),
        "before_price": price.duplicate(true), "before_funds": funding.duplicate(true), "day": day, "fail_at": fail_at}
    if _is_purpose_stock_trial():
        _market_trial_pending["before_purpose"] = _market_trial.purpose_snapshot()
        _market_trial_pending["before_purpose_orders"] = _market_trial.purpose_order_snapshot()
    if _market_trial_options.get("market_reconstruction_mode") in [MarketTrial.Regional.MODE, MarketTrial.Local.MODE]:
        _market_trial_pending["before_regional"] = _market_trial.regional_signature()
    return {"ok": true, "ticket": ticket}


func commit_market_trial_day(ticket: RefCounted) -> Dictionary:
    if _market_trial_pending.is_empty() or ticket != _market_trial_pending.ticket:
        return MarketTrial.failure("foreign, stale or already committed D-1 candidate")
    var pending := _market_trial_pending
    _market_trial_pending = {}
    if not _market_trial_modes_valid() or day != pending.day or turn != 0 or stock != pending.before_stock or price != pending.before_price or _market_trial_funds() != pending.before_funds:
        return MarketTrial.failure("D-1 state changed after preparation")
    if pending.has("before_purpose") and not _market_trial.purpose_unchanged(pending.before_purpose):
        return MarketTrial.failure("purpose stock changed after preparation")
    if pending.has("before_purpose_orders") and not _market_trial.purpose_orders_unchanged(pending.before_purpose_orders):
        return MarketTrial.failure("purpose orders changed after preparation")
    if pending.has("before_regional") and _market_trial.regional_signature() != pending.before_regional:
        return MarketTrial.failure("regional state changed after preparation")
    if pending.fail_at == "commit":
        return MarketTrial.failure("injected failure before commit")
    var candidate: Dictionary = pending.candidate
    _adopt_market_day(candidate)
    world_updated.emit()
    return candidate.report


func _adopt_market_day(candidate: Dictionary) -> void:
    stock = candidate.stock
    if candidate.has("price"):
        price = candidate.price
    _market_trial.adopt(candidate)
    day = candidate.report.day
    turn = 0


func step_market_trial_day(candidate_day: Variant, incoming: Dictionary = {}, detail: bool = true,
    fail_at: String = "") -> Dictionary:
    if _land != null:
        if not incoming.is_empty():
            return MarketTrial.failure("land trials use physical arrivals")
        return step_land_trial_day(candidate_day, "core" if detail else "off", fail_at)
    var prepared := prepare_market_trial_day(candidate_day, incoming, detail, fail_at)
    if not prepared.ok:
        return prepared
    return commit_market_trial_day(prepared.ticket)


func make_market_trial_checkpoint() -> Dictionary:
    if _mr4_owner != null or _market_trial == null:
        return {}
    if _land != null:
        return _land.checkpoint(self) if _land.phase == "complete" else {}
    return _market_trial.checkpoint(day, turn, stock, price, _market_trial_funds())


func make_market_trial_checkpoint_json() -> String:
    var state := make_market_trial_checkpoint()
    if state.is_empty():
        return ""
    return LandTrial.write_json(state) if _land != null else MarketTrial.checkpoint_json(state)


func restore_market_trial_checkpoint_json(source: String) -> Dictionary:
    var state := LandTrial.read_json(source) if _land != null else MarketTrial.read_checkpoint_json(source, _is_purpose_stock_trial())
    return restore_market_trial_checkpoint(state)


func restore_market_trial_checkpoint(state: Dictionary) -> Dictionary:
    if _mr4_owner != null or is_d3a_sandbox():
        return MarketTrial.failure("sandbox cannot restore a trial checkpoint")
    if _market_trial == null or not _market_trial_modes_valid():
        return MarketTrial.failure("D-1 market trial is unavailable")
    if _land_stepping:
        return MarketTrial.failure("land day is active")
    var candidate := _market_trial.prepare_restore(state) if _land == null else _land.prepare_restore(self, state)
    if not candidate.ok:
        return candidate
    _market_trial_pending = {}
    stock = candidate.stock
    price = candidate.price
    city_private = candidate.funds.private
    for cid in cities:
        cities[cid].funds = candidate.funds.public[cid]
        cities[cid].erase("treasury")
        if candidate.funds.treasury.has(cid):
            cities[cid].treasury = candidate.funds.treasury[cid]
    player.cash = candidate.funds.player
    _market_trial.adopt(candidate)
    day = candidate.day
    turn = 0
    if _land != null:
        _land.restore(self, candidate.land)
    world_updated.emit()
    return {"ok": true}


func set_speed(m: float) -> void:
    _speed_mult = clamp(m, 0.25, 8.0)
    if _timer:
        _timer.wait_time = day_seconds / _speed_mult

func _on_day_tick() -> void:
    if _paused:
        return
    step_one_turn()



const Finance = preload("res://scripts/finance_system.gd")
const NpcRecirculation = preload("res://scripts/npc_recirculation.gd")
const PublicSpending = preload("res://scripts/public_spending_system.gd")
@export_enum("off", "basic", "maintenance", "extended") var public_spending_mode: String = "off"
@export var public_spending_period := 7
@export var public_admin_per_rank := 1.0
@export var public_road_per_neighbor := 0.25
@export var public_port_per_level := 0.5
@export var public_extra_rate := 0.05
@export var public_extra_cap := 20.0
@export var public_reserve_per_rank := 50.0
var _public_spending := PublicSpending.DEFAULTS.duplicate()
var _public_last_spending_day := -1
var _public_ports := {}

func effective_public_spending_mode() -> String:
    return _public_spending.mode if Finance.uses_private_finance(finance_mode) else "off"

func _initialize_public_spending() -> void:
    var settings := {"mode":public_spending_mode, "period":public_spending_period,
        "admin_per_rank":public_admin_per_rank, "road_per_neighbor":public_road_per_neighbor,
        "port_per_level":public_port_per_level, "extra_rate":public_extra_rate,
        "extra_cap":public_extra_cap, "reserve_per_rank":public_reserve_per_rank}
    if not PublicSpending.valid_settings(settings):
        push_warning("公共支出の設定が不正です。既定値（off）を使用します。")
        settings = PublicSpending.DEFAULTS.duplicate()
    _restore_public_spending(settings, -1)

func _restore_public_spending(settings: Dictionary, last_day: int) -> void:
    _public_spending = settings
    _public_last_spending_day = last_day
    public_spending_mode = settings.mode
    public_spending_period = int(settings.period)
    public_admin_per_rank = settings.admin_per_rank
    public_road_per_neighbor = settings.road_per_neighbor
    public_port_per_level = settings.port_per_level
    public_extra_rate = settings.extra_rate
    public_extra_cap = settings.extra_cap
    public_reserve_per_rank = settings.reserve_per_rank

func _pay_public_spending() -> void:
    if effective_public_spending_mode() == "off" or day <= _public_last_spending_day:
        return
    if day % int(_public_spending.period) != 0:
        return
    _public_last_spending_day = day
    PublicSpending.run_cycle(self, _public_spending, _public_ports)
@export_enum("off", "travel", "basic", "extended") var npc_recirculation_mode: String = "off"
@export var npc_stay_cost := 1.0
@export var npc_extra_period := 7
@export var npc_extra_threshold := 500.0
@export var npc_extra_rate := 0.02
@export var npc_extra_cap := 20.0
var _npc_recirculation := NpcRecirculation.DEFAULTS.duplicate()
var _npc_last_stay_day := -1

func effective_npc_recirculation_mode() -> String:
    return _npc_recirculation.mode if Finance.uses_private_finance(finance_mode) else "off"

func _initialize_npc_recirculation() -> void:
    var settings := {"mode":npc_recirculation_mode, "stay_cost":npc_stay_cost,
        "extra_period":npc_extra_period, "extra_threshold":npc_extra_threshold,
        "extra_rate":npc_extra_rate, "extra_cap":npc_extra_cap}
    if not NpcRecirculation.valid_settings(settings):
        push_warning("NPC還流設定が不正です。既定値（off）を使用します。")
        settings = NpcRecirculation.DEFAULTS.duplicate()
    _restore_npc_recirculation(settings, -1)

func _restore_npc_recirculation(settings: Dictionary, last_stay_day: int) -> void:
    _npc_recirculation = settings
    _npc_last_stay_day = last_stay_day
    npc_recirculation_mode = settings.mode
    npc_stay_cost = settings.stay_cost
    npc_extra_period = int(settings.extra_period)
    npc_extra_threshold = settings.extra_threshold
    npc_extra_rate = settings.extra_rate
    npc_extra_cap = settings.extra_cap

func _pay_npc_daily_services() -> void:
    if effective_npc_recirculation_mode() not in ["basic", "extended"] or day <= _npc_last_stay_day:
        return
    _npc_last_stay_day = day
    NpcRecirculation.stay(self, _npc_recirculation)
var _finance_mode := "legacy"
@export_enum("legacy", "accounting", "finite") var finance_mode: String:
    get:
        return _finance_mode
    set(value):
        if not is_node_ready() and value in Finance.MODES:
            _finance_mode = value
            if not Finance.uses_private_finance(value):
                carrier_efficiency_mode = "off"
@export var private_funds_per_rank := 1000.0
var city_private := {}

func _initialize_private_finance(coefficient: float) -> bool:
    if not is_finite(coefficient) or coefficient < 0.0:
        return false
    var positions := {}
    for city in cities:
        var initial_balance := Finance.initial_position(cities[city].rank, coefficient)
        if not is_finite(initial_balance):
            return false
        positions[city] = initial_balance
    city_private = positions
    private_funds_per_rank = coefficient
    return true

# Explicit experiment transition. Existing public escrow stays attached to its job.
func begin_private_finance_experiment(coefficient: float = 1000.0) -> bool:
    if finance_mode != "legacy" or not _save_boundary_safe():
        return false
    if not _initialize_private_finance(coefficient):
        return false
    # Close the legacy trace against its legacy opening balances.
    var positions := city_private
    city_private = {}
    _trace.finish("finance_migration", self)
    city_private = positions
    _finance_mode = "accounting"
    finance_initialization = {"reason":"explicit_experiment", "day":day,
        "initial_total":positions.values().reduce(func(total, value): return total + value, 0.0)}
    _log("民間会計を明示初期化: %.2f G (rank × %.2f)" % [finance_initialization.initial_total, coefficient])
    return true

var finance_initialization := {}

func _real_settle(legs: Array, context: Array, staged: Dictionary = {}, stall_loss: bool = false,
        record: bool = true) -> bool:
    if _has_land_transport() and _land.block_settlement_for_fixture:
        return false
    if not Finance.settle(self, legs, staged, finance_mode == "accounting", stall_loss):
        return false
    if _has_land_transport():
        _land.event("settlement", {"legs": legs, "context": context})
    if record and _trace.active:
        _trace.finance.record(self, _trace, legs, context)
    return true

func _finite_diagnostic(activity: String, stage: String, payer: Array, city: String, pid: String,
        requested: float, affordable: float, executed: float, unit_price: float, fixed: float,
        context: String = "", reason: String = "") -> void:
    if not _trace.active or (reason.is_empty() and affordable >= requested):
        return
    _trace.row("finance_finite_limits", [day,activity,stage,payer[0],payer[1],city,pid,
        requested,affordable,executed,unit_price,fixed,context,
        reason if not reason.is_empty() else "insufficient_funds"])

func _trade_payment(city: String, reason: String) -> Array:
    return Finance.market_account(city, reason, finance_mode)

func _travel_legs(payer: Array, dst: String, edge: Dictionary, reason: String) -> Array:
    return [Finance.leg(payer, Finance.private_account(dst), edge.travel, reason + "_service"),
        Finance.leg(payer, Finance.public_account(dst), edge.tax, reason + "_tax"),
        Finance.leg(payer, Finance.public_account(dst), edge.toll, reason + "_toll")]

func _settle(writes: Array, legs: Array, context: Array = [],
        v2_shift: Array = [], opening_escrow: Array = []) -> bool:
    if not Finance.apply(writes, legs, finance_mode != "finite", self, opening_escrow):
        push_error("Invalid finance transaction")
        return false
    if _trace.active and not legs.is_empty():
        _trace.finance.record(self, _trace, legs, context, v2_shift)
    return true

func _market_finance(seller: Dictionary, city: String, pid: String, qty: float, gross: float, tax: float) -> bool:
    var legs := _market_sale_legs(seller, city, gross, tax)
    if Finance.uses_private_finance(finance_mode):
        return _real_settle(legs, [city, pid, qty])
    return _settle([Finance.write(seller, "cash", gross - tax),
        Finance.write(cities[city], "funds", tax)], legs, [city, pid, qty])

func _market_sale_legs(seller: Dictionary, city: String, gross: float, tax: float) -> Array:
    var market := _trade_payment(city, "market")
    return [Finance.leg(market, Finance.actor(seller, is_same(seller, player)), gross - tax, "market_sale"),
        Finance.leg(market, Finance.public_account(city), tax, "market_tax")]

func _actor_boundary_payment(actor: Dictionary, city: String, reason: String, cost: float, context: Array = []) -> bool:
    var metadata := context if not context.is_empty() else [city]
    var legs := [Finance.leg(Finance.actor(actor, is_same(actor, player)), _trade_payment(city, reason), cost, reason)]
    if Finance.uses_private_finance(finance_mode):
        return _real_settle(legs, metadata)
    return _settle([Finance.write(actor, "cash", -cost, true)], legs, metadata)

# UI owns presentation and day advancement. Keep the charge inside World.
func pay_maintenance(cost: float) -> bool:
    if _mr4_owner != null or is_d3a_sandbox():
        return false
    return cost >= 0.0 and float(player.get("cash", 0.0)) >= cost and _actor_boundary_payment(player, player.city, "maintenance", cost)

func pay_rumor(cost: float) -> bool:
    if _mr4_owner != null or is_d3a_sandbox():
        return false
    return cost >= 0.0 and float(player.get("cash", 0.0)) >= cost and _actor_boundary_payment(player, player.city, "information", cost)

const EconomyTelemetry = preload("res://scripts/economy_telemetry.gd")
var _trace := EconomyTelemetry.new()
var _day_in_progress := false

func trace_boundary_safe() -> bool:
    if _day_in_progress or player.get("enroute", false):
        return false
    var hud = get_node_or_null("GameHUD")
    return hud == null or not hud.trace_ui_busy()

func start_economy_trace(include_product_daily: bool = true) -> bool:
    if _is_market_trial():
        return false
    if _trace.active or not trace_boundary_safe():
        return false
    _trace = EconomyTelemetry.new()
    var hud = get_node_or_null("GameHUD")
    if hud != null:
        _trace.recording_failed.connect(hud.show_trace_error)
    return _trace.start(self, include_product_daily)

func stop_economy_trace() -> bool:
    if not _trace.active or not trace_boundary_safe():
        return false
    _trace.finish("stopped", self)
    return _trace.error.is_empty()

func reset_economy_trace(include_product_daily: bool = true) -> bool:
    if not trace_boundary_safe():
        return false
    _trace.finish("reset", self)
    return start_economy_trace(include_product_daily)

func get_economy_trace_status() -> Dictionary:
    return {"active":_trace.active,"path":_trace.path,"error":_trace.error,"start_day":_trace.meta.get("start_day",0),"days":_trace.meta.get("days",0)}

func export_economy_trace_summary() -> String:
    if _day_in_progress:
        return ""
    return _trace.summary(self)

func _exit_tree() -> void:
    _trace.finish("exit", self)

func step_one_turn() -> void:
    if is_d3a_sandbox():
        if not _d3a_ready_for_action():
            return
        if turn + 1 >= maxi(1, turns_per_day):
            d3a_step_day()
        else:
            turn += 1
            turn_advanced.emit(turn, day)
            world_updated.emit()
        return
    if _is_market_trial():
        return
    # 1ターン進める。最終ターンの次は日付を進める。
    turn += 1
    if turn < max(1, turns_per_day):
        turn_advanced.emit(turn, day)
        world_updated.emit()
        return
    # ターンが規定数に達したので翌日に進める
    turn = 0
    step_one_day()
func step_one_day() -> void:
    if is_d3a_sandbox():
        d3a_step_day()
        return
    if _is_market_trial():
        return
    turn = 0
    _day_in_progress = true
    # 日付を進め、イベント→（Dice可視化ならHUDへ委譲）→日次処理
    day += 1
    _effects_tick_down()
    _tick_weather_daily()
    if weekly_report_on_morning and ((day - 1) % max(1, weekly_report_interval_days) == 0):
        _generate_weekly_reports()
    if use_event_dice:
        # HUD 側で可視ダイス→resolve→finalize_day() を呼ぶ
        day_advanced.emit(day)
        return
    # 旧式（可視ダイスなし）: World 内で即ロール→解決→日次処理
    _roll_daily_event()
    _roll_travel_event_for_player()
    finalize_day()

func _decay_backlog_daily() -> void:
    if backlog_decay_rate <= 0.0:
        return
    for cid in backlog.keys():
        var d: Dictionary = backlog[cid]
        for pid in d.keys():
            var cur: float = float(d[pid])
            if cur > 0.0:
                var dec: float = cur * backlog_decay_rate
                d[pid] = max(0.0, cur - dec)
                if _trace.active:
                    _trace.ledger.product(cid,pid,"backlog_decay",cur - d[pid])
        backlog[cid] = d

const ExternalTradeSystem = preload("res://scripts/external_trade_system.gd")
@export_enum("legacy", "off", "external") var external_trade_mode: String = "legacy"
var _external_profile := ExternalTradeSystem.DEFAULT_PROFILE
@export_enum("test_v1", "balanced_v1") var external_trade_profile: String:
    get:
        return _external_profile
    set(value):
        if not is_node_ready() and value in ExternalTradeSystem.PROFILES:
            _external_profile = value
var _external_trade := ExternalTradeSystem.new()
var _external_profiles := {}
var _external_csv_hashes := {}

func set_external_route_multiplier(route_id: String, multiplier: float) -> bool:
    if _is_purpose_stock_trial():
        return false
    if _day_in_progress:
        return false
    return _external_trade.set_multiplier(route_id,multiplier)

func _external_transfer(city: String, pid: String, direction: String, quantity: int,
        unit_price: float, market: String, route: String) -> bool:
    if _is_purpose_stock_trial():
        return false
    if not cities.has(city) or not products.has(pid) or quantity <= 0 or direction not in ["import", "export"]:
        return false
    if finance_mode == "finite" and (not is_finite(unit_price) or unit_price < 0.0):
        return false
    if direction == "export" and float(stock.get(city, {}).get(pid, {}).get("qty", 0.0)) < quantity:
        return false
    if Finance.uses_private_finance(finance_mode) and not _settle_external_trade(city, pid, direction, quantity, unit_price, market, route):
        return false
    if direction == "import":
        _ensure_stock_record_smart(city,pid)
        _add_stock_inflow(city,pid,quantity)
    else:
        stock[city][pid].qty -= quantity
    return true

func _run_external_phase(direction: String) -> void:
    var observer := Callable()
    if _trace.active:
        observer = _observe_external_trade
    var limiter := Callable()
    if finance_mode == "finite":
        limiter = _limit_external_import
    _external_trade.run_phase(day,direction,stock,_external_transfer,observer,limiter)

func _limit_external_import(city: String, quantity: int, unit_price: float) -> int:
    return Finance.affordable_quantity(Finance.available(self, Finance.private_account(city)), 0.0, unit_price, quantity)

func _observe_external_trade(trade: Dictionary) -> void:
    _trace.external_trade(trade, self)
    if finance_mode == "finite" and trade.has("finance_requested"):
        _finite_diagnostic("external_import", "execution", Finance.private_account(trade.city_id),
            trade.city_id, trade.pid, trade.finance_requested, trade.affordable, trade.executed,
            trade.unit_price_ref, 0.0, trade.route_id,
            "settlement_failed" if trade.status == "settlement_failed" else "")

func _settle_external_trade(city: String, pid: String, direction: String, quantity: int,
        unit_price: float, market: String, route: String) -> bool:
    var local := Finance.private_account(city)
    var outside := Finance.account("external", market)
    var payer := local if direction == "import" else outside
    var receiver := outside if direction == "import" else local
    return _real_settle([Finance.leg(payer, receiver, quantity * unit_price, "external_" + direction)],
        [city, pid, quantity, route])

func finalize_day() -> void:
    if _is_market_trial():
        return
    # 生産/消費 → 産業 → 供給 → 価格 → 市・屋台 → NPC → プレイヤー到着 → 劣化 → 通知
    _day_in_progress = true
    if _trace.active and day != _trace.meta.last_day + 1:
        _trace.fail("日付が連続していません: Day %d" % day)
    if demand_mode != DemandSystem.DEFERRED:
        _decay_backlog_daily()
    var scheduled := {}
    if _uses_household_model():
        scheduled = _prepare_household_day()

    _household_observations.clear()
    _household_observation_day = day

    # --- Pass A: 需要計算 & 基礎供給（バッチ放出） ---
    for city_id_any in stock.keys():
        var city_id: String = String(city_id_any)
        for pid_any in stock[city_id].keys():
            var pid: String = String(pid_any)
            var rec: Dictionary = stock[city_id][pid] as Dictionary

            # 需要（Elasticity を含む基礎関数で算出）
            var demand: float = scheduled[city_id][pid].today if _uses_household_model() else _consumption_for_today(city_id, pid)
            rec["cons"] = demand

            # 生産の取り込み: バッファへ積み、条件成立時だけ市場に出す
            var base_prod_today: float = float(rec.get("prod", 0.0))
            _enqueue_prod(city_id, pid, base_prod_today)
            _try_release_batches(city_id, pid)

            stock[city_id][pid] = rec

    # --- Pass A2: 港への輸入（工房より前） ---
    if external_trade_mode == "legacy":
        _tick_port_imports()
    elif external_trade_mode == "external" and _external_trade.start_day(day):
        _run_external_phase("import")

    # --- Pass B: 産業（原料→製品） ---
    _tick_industries()

    # --- Pass B2: Water logistics ---
    _tick_water_logistics()

    # --- Pass C: 当日の販売（市場在庫から需要ぶんだけ減る） & backlog ---
    if _uses_household_model():
        _settle_household_day(scheduled)
    else:
        _settle_legacy_demand()

    if external_trade_mode == "external":
        _run_external_phase("export")
        if _trace.active:
            _trace.external_routes(_external_trade.route_daily(day))

    # 追加: ランダム供給（既存機能）
    if enable_auto_supply:
        _apply_supply_events()

    # 追加: 欠品救済（安全柵。デフォルトOFF）
    _tick_emergency_supply()

    update_prices()

    if enable_fairs:
        _tick_fairs()
    if enable_stalls:
        _process_auto_sales()

    if order_mode != "off":
        _orders.evaluate(self)

    if relay_mode != "off":
        _warehouse.tick(self, true)
    if relay_mode == "relay_v2":
        _relay_recovery.prune(self)

    # 日初に滞在中のNPCのみ。今日到着するNPCはまだ移動中。
    _pay_npc_daily_services()
    _reuse_logistics_industry = enable_commission_logistics and (order_mode in OrderSystem.DISPATCH_MODES or logistics_demand_mode == "demand_v1")
    # NPC商人の到着＆出発
    for t in traders:
        var just_arrived: bool = bool(t.get("enroute", false)) and int(t.get("arrival_day", 0)) <= day
        var carrier: bool = enable_commission_logistics and t.role == "logistics"
        var previous_kind: String = t.get("carrier_job", {}).get("movement_kind", "")
        var can_redepart := depart_same_day
        if carrier and previous_kind != "":
            can_redepart = logistics_depart_same_day
        if carrier and _carrier_efficiency.waits.has(t.id):
            if _carrier_efficiency.waits[t.id].city != t.city or t.enroute or t.has("carrier_job") \
                    or _cargo_used(t) != 0 or not _relay_recovery.assignment(self,t).is_empty():
                _carrier_efficiency.clear(self,t,"location_or_existing_work")
        var searching := carrier and carrier_search_mode != "off"
        if searching:
            _carrier_search.before_turn(self,t)
            if (t.enroute and not just_arrived) or (just_arrived and not can_redepart):
                _carrier_search.waits.erase(t.id)
        if just_arrived:
            if _trace.active:
                if previous_kind != "mixed":
                    _trace.flag(t,"arrived",true)
                if not can_redepart:
                    _trace.flag(t,"decision","arrival_cooldown")
                    _trace.reject(t,"day","ARRIVAL_COOLDOWN")
            if t.has("carrier_job"):
                if not _finish_carrier_leg(t):
                    if t.carrier_job.has("hub") and t.dest == t.carrier_job.hub:
                        var entry: Dictionary = _warehouse.book.entries.get(str(t.carrier_job.jobs[0].storage_id),{})
                        if not entry.is_empty():
                            RelayTransport.record_wait(self,entry,"unload_pending")
                    if searching:
                        _carrier_search.waits.erase(t.id)
                    continue
                if relay_mode == "relay_v2" and previous_kind == "empty":
                    _relay_recovery.arrive(self,t)
            else:
                _arrive_and_trade(t)

        if finance_mode == "finite" and not t.enroute and not carrier and _cargo_used(t) > 0:
            if not just_arrived:
                _finite_npc_sale(t, "retry")
            if _cargo_used(t) > 0:
                continue
        if not bool(t.get("enroute", false)) and (can_redepart or not just_arrived):
            if carrier:
                _plan_carrier_day(t, not just_arrived or previous_kind != "empty")
                if searching:
                    _carrier_search.after_turn(self,t)
                continue
            var city_id3: String = String(t.get("city", ""))
            if city_id3 != "":
                var plan: Dictionary = _best_trade_from(city_id3, t)
                if _trace.active:
                    _trace.flag(t,"decision","selected" if plan.get("qty",0) > 0 else "no_candidate")
                _plan_and_depart(t, plan)

    _reuse_logistics_industry = false
    _logistics_industry_by_city.clear()

    _tick_player_convoy_condition_on_travel_day()
    if bool(player.get("enroute", false)) and int(player.get("arrival_day", 0)) <= day:
        _player_arrive()

    if enable_player_decay:
        _apply_player_decay()

    # 当日すべての価格再計算が終わった時点の確定スナップショットを保存
    _snapshot_price_reason_day_end()

    _pay_public_spending()
    if warehouse_mode == "basic_v1" and not _warehouse.book.entries.is_empty():
        _warehouse.tick(self)
        if relay_mode != "off":
            for entry in _warehouse.book.entries.values():
                if entry.kind == "relay" and entry.has("relay_job_id"):
                    if relay_mode == "relay_v2":
                        RelayTransport.record_wait(self,entry,_relay_recovery.reason(self,entry))
                    elif entry.unpaid > 0:
                        RelayTransport.record_wait(self,entry,"storage_funds")
                    elif entry.get("wait_day",-1) != day:
                        RelayTransport.record_wait(self,entry,"awaiting_carrier")
    if _trace.active and not _warehouse.book.entries.is_empty():
        for city in _warehouse.definitions:
            _trace.row("warehouse_daily",[day,city,_warehouse.definitions[city].capacity,_warehouse.used(city),_warehouse.reserved(city)])

    if _trace.active:
        _trace.close_day(self)
    _day_in_progress = false
    day_advanced.emit(day)
    world_updated.emit()
    _log_day_summary()
    if log_daily_supply_count:
        _log_supply_daily_count()


func _settle_legacy_demand() -> void:
    for city_id_any2 in stock.keys():
        var city_id2: String = String(city_id_any2)
        for pid_any2 in stock[city_id2].keys():
            var pid2: String = String(pid_any2)
            var demand2: float = float(stock[city_id2][pid2].get("cons", 0.0))

            var have: float = float(stock[city_id2][pid2].get("qty", 0.0))
            var sold: float = min(have, demand2)
            have -= sold
            stock[city_id2][pid2]["qty"] = have

            var household: float = _household_observations.get(city_id2, {}).get(pid2, {}).get("today", 0.0)
            # L combines household and port use in one removal. Attribute proportionally for diagnosis.
            var consumed := sold * clampf(household / demand2, 0.0, 1.0) if demand2 > 0.0 else 0.0
            _observe_household(city_id2, pid2, household, consumed)
            var unmet: float = max(0.0, demand2 - sold)
            if _trace.active:
                _trace.ledger.product(city_id2,pid2,"total_demand",demand2)
                _trace.ledger.product(city_id2,pid2,"market_consumed",sold)
                _trace.ledger.product(city_id2,pid2,"unmet",unmet)
                if demand_mode == DemandSystem.PORT_OFF:
                    _trace.ledger.product(city_id2,pid2,"household_consumed",sold)
                _trace.ledger.at_mid(self,city_id2,pid2,"local_consumption_value",sold)
            if use_backlog_absorption and unmet > 0.0:
                _ensure_backlog_record(city_id2, pid2)
                backlog[city_id2][pid2] = float(backlog[city_id2].get(pid2, 0.0)) + unmet
                if _trace.active:
                    _trace.ledger.product(city_id2,pid2,"backlog_added",unmet)

func pause() -> void:
    _paused = true
    if _timer:
        _timer.stop()

func resume() -> void:
    if _is_market_trial():
        return
    _paused = false
    if _timer:
        _timer.start()

func is_paused() -> bool:
    return _paused

# 日の進行度（0.0〜1.0）

# --- UI / System message helper ---
func send_system_message(msg: String) -> void:
    # UI側から呼ぶための公開口。Story側の _world_message と同じ挙動。
    _world_message(msg)

func place_player_for_story(city_id: String) -> bool:
    if _is_market_trial():
        return false
    # Chapter/setup transition only. This deliberately bypasses the normal
    # arrival pipeline so contracts, fees, time, weather, and arrival signals
    # are not processed.
    if city_id == "" or not cities.has(city_id):
        push_warning("World: story placement city not found: %s" % city_id)
        return false

    _ensure_player_integrity()
    player["city"] = city_id
    player["enroute"] = false
    player["dest"] = ""
    player["arrival_day"] = 0
    player["last_arrival_day"] = -999
    player["escort_level"] = 0
    player["escort_offers"] = []
    _log("[STORY] player placed at %s without arrival processing" % city_id)
    world_updated.emit()
    return true

# --- Tutorial API ---
func get_tutorial_state() -> String:
    return tutorial_state

func set_tutorial_state(state: String, apply_profile: bool = false, log_reason: String = "") -> void:
    if is_d3a_sandbox():
        return
    if _is_market_trial():
        return
    var prev := tutorial_state
    tutorial_state = state
    if apply_profile:
        apply_tutorial_profile(state)
    if log_reason != "":
        _log("[TUT] state %s -> %s (%s)" % [prev, tutorial_state, log_reason])
    else:
        _log("[TUT] state %s -> %s" % [prev, tutorial_state])
    tutorial_state_changed.emit(prev, tutorial_state)
    # UIが状態変化を拾えるように（MenuPanel が world_updated に繋いでいる）
    world_updated.emit()

func get_tutorial_locks() -> Dictionary:
    return tutorial_locks.duplicate(true)

func get_tutorial_progress(key: String, default_value: Variant = null) -> Variant:
    return tutorial_progress.get(key, default_value)

func set_tutorial_progress(key: String, value: Variant) -> void:
    if key == "":
        return
    if tutorial_progress.has(key) and tutorial_progress.get(key) == value:
        return
    tutorial_progress[key] = value
    tutorial_progress_changed.emit(key, value)
    world_updated.emit()

func clear_tutorial_progress(key: String = "") -> void:
    if key == "":
        if tutorial_progress.is_empty():
            return
        tutorial_progress.clear()
        tutorial_progress_changed.emit("", null)
        world_updated.emit()
        return
    if not tutorial_progress.has(key):
        return
    tutorial_progress.erase(key)
    tutorial_progress_changed.emit(key, null)
    world_updated.emit()

func is_tutorial_locked(key: String) -> bool:
    return tutorial_locks.has(key)

func get_tutorial_lock_reason(key: String) -> String:
    if not tutorial_locks.has(key):
        return ""
    return String(tutorial_locks.get(key, ""))

func set_tutorial_lock(key: String, locked: bool, reason: String = "") -> void:
    var changed := false
    if locked:
        if not tutorial_locks.has(key) or String(tutorial_locks.get(key, "")) != reason:
            tutorial_locks[key] = reason
            changed = true
    else:
        if tutorial_locks.has(key):
            tutorial_locks.erase(key)
            changed = true
    if changed:
        var flag := "OFF"
        if locked:
            flag = "ON"
        _log("[TUT] lock %s=%s" % [key, flag])
        tutorial_locks_changed.emit(get_tutorial_locks())
        world_updated.emit()
func clear_tutorial_locks() -> void:
    if tutorial_locks.is_empty():
        return
    tutorial_locks.clear()
    _log("[TUT] locks cleared")
    tutorial_locks_changed.emit(get_tutorial_locks())
    world_updated.emit()

func apply_tutorial_profile(state: String) -> void:
    if is_d3a_sandbox():
        return
    if _is_market_trial():
        return
    # 状態に応じた“デフォルトロック”を適用（必要になったら拡張）
    # ここは台本に合わせて随時調整していく前提。
    clear_tutorial_locks()
    match state:
        TUT_STATE_PROLOGUE:
            # プロローグ中は操作させない（誤操作で台本が破綻しないように）
            set_tutorial_lock(TUT_LOCK_TRADE, true, "プロローグ中はまだ取引できません。")
            set_tutorial_lock(TUT_LOCK_MAP, true, "プロローグ中はまだ地図を開けません。")
            set_tutorial_lock(TUT_LOCK_MOVE, true, "プロローグ中はまだ移動できません。")
            set_tutorial_lock(TUT_LOCK_INV, true, "プロローグ中はまだ所持品を確認できません。")
            set_tutorial_lock(TUT_LOCK_INFO, true, "プロローグ中はまだ情報を確認できません。")
            set_tutorial_lock(TUT_LOCK_CONTRACT, true, "プロローグ中はまだ契約を確認できません。")
            set_tutorial_lock(TUT_LOCK_TRUST, true, "プロローグ中はまだ信用を確認できません。")
            set_tutorial_lock(TUT_LOCK_STEP, true, "プロローグ中は時間を進められません。")
            set_tutorial_lock(TUT_LOCK_STEP_TURN, true, "プロローグ中は時間を進められません。")
        _:
            pass

func get_day_progress() -> float:
    if _paused or _timer == null or _timer.wait_time <= 0.0:
        return 0.0
    var tl: float = _timer.time_left
    var wt: float = _timer.wait_time
    var prog: float = 1.0 - (tl / wt)
    return clamp(prog, 0.0, 1.0)

func _ensure_player_convoy_state() -> void:
    if not player.has("convoy_condition"):
        player["convoy_condition"] = convoy_condition_max
    if not player.has("convoy_upgrade"):
        player["convoy_upgrade"] = 0

func get_convoy_condition() -> int:
    _ensure_player_convoy_state()
    return int(player.get("convoy_condition", convoy_condition_max))

func get_convoy_upgrade_level() -> int:
    _ensure_player_convoy_state()
    return int(player.get("convoy_upgrade", 0))

func set_convoy_upgrade_level(level: int) -> void:
    _ensure_player_convoy_state()
    player["convoy_upgrade"] = clampi(level, 0, 10)
    world_updated.emit()

func repair_convoy(amount: int) -> void:
    _ensure_player_convoy_state()
    var cur: int = get_convoy_condition()
    player["convoy_condition"] = clampi(cur + amount, 0, convoy_condition_max)
    world_updated.emit()

func _convoy_condition_tier(cond: int) -> int:
    if cond >= 70:
        return 0
    if cond >= 40:
        return 1
    if cond >= 20:
        return 2
    return 3

func _player_current_route_key_for_hazard() -> String:
    if player.has("route_key"):
        return String(player.get("route_key", ""))

    if player.has("route_id"):
        var rid: String = String(player.get("route_id", ""))
        if route_id_to_key.has(rid):
            return String(route_id_to_key[rid])

    if player.has("route_keys") and player.has("route_i"):
        var arr_any = player.get("route_keys", [])
        var idx: int = int(player.get("route_i", 0))
        if arr_any is Array and idx >= 0 and idx < (arr_any as Array).size():
            return String((arr_any as Array)[idx])

    var fkeys := ["from", "city_from", "src", "src_city", "city_src"]
    var tkeys := ["to", "city_to", "dst", "dst_city", "city_dst"]
    for fk in fkeys:
        if player.has(fk):
            for tk in tkeys:
                if player.has(tk):
                    return "%s-%s" % [String(player.get(fk, "")), String(player.get(tk, ""))]

    var c := String(player.get("city", ""))
    var d := String(player.get("dest", ""))
    if c != "" and d != "":
        return _route_key(c, d)
    return ""

func _convoy_route_layer10(kind: String) -> int:
    var key: String = _player_current_route_key_for_hazard()
    if key == "":
        return 0
    var layers: Dictionary = route_hazard_layers.get(key, {}) as Dictionary
    var v: float = float(layers.get(kind, 0.0))
    return clampi(int(round(v * 10.0)), 0, 10)

func _convoy_weather10_exposure() -> int:
    var exposure10: int = _convoy_route_layer10("weather")
    if exposure10 <= 0:
        return 0

    var wt: Dictionary = get_weather_today()
    var sev: int = clampi(int(wt.get("severity", 0)), 0, 10)
    var eff: float = (float(exposure10) / 10.0) * float(sev)
    return clampi(int(round(eff)), 0, 10)

func _convoy_delay_prob(cond: int) -> float:
    var tier: int = _convoy_condition_tier(cond)
    if tier == 0:
        return 0.0
    if tier == 1:
        return convoy_delay_prob_40_69
    if tier == 2:
        return convoy_delay_prob_20_39
    return convoy_delay_prob_0_19

func _convoy_delay_days(cond: int) -> int:
    var tier: int = _convoy_condition_tier(cond)
    if tier == 0:
        return 0
    if tier == 1:
        return convoy_delay_days_40_69
    if tier == 2:
        return convoy_delay_days_20_39
    return convoy_delay_days_0_19

func _tick_player_convoy_condition_on_travel_day() -> void:
    if not convoy_condition_enabled:
        return
    if not bool(player.get("enroute", false)):
        return

    _ensure_player_convoy_state()

    var terrain10: int = _convoy_route_layer10("terrain")
    var water10: int = _convoy_route_layer10("water")
    var weather10: int = _convoy_weather10_exposure()

    var upgrade: int = get_convoy_upgrade_level()
    var mult: float = pow(0.85, float(upgrade))

    var wear: float = float(convoy_wear_base)
    wear += ceil(float(terrain10) * convoy_wear_k_terrain)
    wear += ceil(float(water10) * convoy_wear_k_water)
    wear += ceil(float(weather10) * convoy_wear_k_weather)
    wear *= mult

    var dec: int = max(1, int(round(wear)))
    var cur: int = get_convoy_condition()
    var next: int = clampi(cur - dec, 0, convoy_condition_max)
    player["convoy_condition"] = next

    if convoy_delay_enabled:
        var p: float = _convoy_delay_prob(next)
        if p > 0.0 and randf() < p:
            var delay: int = _convoy_delay_days(next)
            if delay > 0:
                var ad: int = int(player.get("arrival_day", day))
                if ad <= day:
                    _world_message("到着直前に荷車が軋んだが、なんとか持ちこたえた。")
                else:
                    player["arrival_day"] = ad + delay
                    _world_message("荷車の整備に手間取り、到着が%d日遅れた。" % delay)

func _apply_convoy_condition_to_layers(layers: Dictionary) -> Dictionary:
    if not convoy_condition_enabled:
        return layers

    _ensure_player_convoy_state()
    var cond: int = get_convoy_condition()
    var tier: int = _convoy_condition_tier(cond)

    var add: float = 0.0
    if tier == 1:
        add = 0.10
    elif tier == 2:
        add = 0.20
    elif tier == 3:
        add = 0.30

    if add <= 0.0:
        return layers

    var out: Dictionary = layers.duplicate(true)
    for k in ["terrain", "water", "weather"]:
        out[k] = clamp(float(out.get(k, 0.0)) + add, 0.0, 1.0)
    return out

func _dice_tier_from_roll(roll: int) -> String:
    # 1..100 を tier にマップ
    var r: int = clamp(roll, 1, 100)
    if r == 1:
        return "marvelous"
    elif r <= 5:
        return "great"
    elif r <= 15:
        return "good"
    elif r <= 85:
        return "normal"
    elif r <= 95:
        return "bad"
    elif r <= 99:
        return "worst"
    else:
        return "critical"

func _weather_state_name_ja(state: int) -> String:
    match state:
        WEATHER_SUNNY:
            return "晴れ"
        WEATHER_CLOUDY:
            return "曇り"
        WEATHER_RAIN:
            return "雨"
        WEATHER_STORM:
            return "嵐"
        _:
            return "不明"

func _weather_group_from_month(month: int) -> int:
    # 0: 3-6 / 1: 7-10 / 2: 11-2
    var m: int = clampi(month, 1, 12)
    if m >= 3 and m <= 6:
        return 0
    if m >= 7 and m <= 10:
        return 1
    return 2

func _weather_roll_severity_for_state(state: int) -> int:
    match state:
        WEATHER_SUNNY:
            return randi_range(0, 2)
        WEATHER_CLOUDY:
            return randi_range(3, 5)
        WEATHER_RAIN:
            return randi_range(6, 9)
        WEATHER_STORM:
            return 10
        _:
            return 0

func _weather_next_base_state(from_state: int, month: int) -> int:
    # STORM は RAIN として扱う
    var s: int = from_state
    if s == WEATHER_STORM:
        s = WEATHER_RAIN

    var g: int = _weather_group_from_month(month)
    var roll: int = randi_range(1, 100)

    # 係数（ユーザー提示の表を仮採用）
    if s == WEATHER_SUNNY:
        var p_rain: int = 0
        var p_cloud: int = 0
        if g == 0:
            p_rain = 10
            p_cloud = 20
        elif g == 1:
            p_rain = 12
            p_cloud = 22
        else:
            p_rain = 15
            p_cloud = 25

        if roll <= p_rain:
            return WEATHER_RAIN
        if roll <= p_rain + p_cloud:
            return WEATHER_CLOUDY
        return WEATHER_SUNNY

    if s == WEATHER_CLOUDY:
        var p_sun: int = 0
        var p_rain2: int = 0
        if g == 0:
            p_sun = 20
            p_rain2 = 25
        elif g == 1:
            p_sun = 22
            p_rain2 = 30
        else:
            p_sun = 25
            p_rain2 = 35

        if roll <= p_sun:
            return WEATHER_SUNNY
        if roll <= p_sun + p_rain2:
            return WEATHER_RAIN
        return WEATHER_CLOUDY

    # RAIN
    var p_sun2: int = 0
    var p_cloud2: int = 0
    if g == 0:
        p_sun2 = 35
        p_cloud2 = 35
    elif g == 1:
        p_sun2 = 30
        p_cloud2 = 32
    else:
        p_sun2 = 25
        p_cloud2 = 30

    if roll <= p_sun2:
        return WEATHER_SUNNY
    if roll <= p_sun2 + p_cloud2:
        return WEATHER_CLOUDY
    return WEATHER_RAIN

func _weather_apply_storm_if_needed(state: int) -> int:
    if state == WEATHER_RAIN and randf() < weather_storm_chance:
        return WEATHER_STORM
    return state

func _weather_pick_initial_state(month: int) -> int:
    # 遷移表から概算した長期比率（目安）
    # 3-6: 晴46/曇35/雨19
    # 7-10: 晴43/曇33/雨24
    # 11-2: 晴38/曇31/雨30
    var g: int = _weather_group_from_month(month)
    var w_sun: int = 0
    var w_cloud: int = 0
    if g == 0:
        w_sun = 46
        w_cloud = 35
    elif g == 1:
        w_sun = 43
        w_cloud = 33
    else:
        w_sun = 38
        w_cloud = 31

    var r: int = randi_range(1, 100)
    if r <= w_sun:
        return WEATHER_SUNNY
    if r <= w_sun + w_cloud:
        return WEATHER_CLOUDY
    return _weather_apply_storm_if_needed(WEATHER_RAIN)

func _weather_make_entry(day_idx: int, state: int, known: bool) -> Dictionary:
    var sev: int = _weather_roll_severity_for_state(state)
    return {"day": day_idx, "state": state, "severity": sev, "known": known}

func _weather_init_forecast() -> void:
    if not weather_system_enabled:
        _weather_forecast_start_day = day
        _weather_forecast = []
        return

    _weather_forecast_start_day = day
    _weather_forecast = []

    var cal0 := get_calendar(day)
    var st0: int = _weather_pick_initial_state(int(cal0.get("month", 1)))
    _weather_forecast.append(_weather_make_entry(day, st0, true))

    while _weather_forecast.size() < max(1, weather_forecast_days):
        var last: Dictionary = _weather_forecast[_weather_forecast.size() - 1]
        var prev_state: int = int(last.get("state", WEATHER_SUNNY))
        var next_day: int = int(last.get("day", day)) + 1
        var cal := get_calendar(next_day)
        var next_state: int = _weather_next_base_state(prev_state, int(cal.get("month", 1)))
        next_state = _weather_apply_storm_if_needed(next_state)
        _weather_forecast.append(_weather_make_entry(next_day, next_state, false))

func _weather_ensure_forecast() -> void:
    if not weather_system_enabled:
        return

    if _weather_forecast.is_empty():
        _weather_init_forecast()
        return

    # 何らかのズレがあれば作り直す（セーブ互換やday飛び対策）
    if int(_weather_forecast[0].get("day", day)) != _weather_forecast_start_day:
        _weather_forecast_start_day = int(_weather_forecast[0].get("day", day))

    if day < _weather_forecast_start_day:
        _weather_init_forecast()
        return

    # dayまで進める（通常は1日ずつだが、ロードやワープ対策）
    while _weather_forecast_start_day < day:
        _weather_shift_one_day()

    # 先読みが足りなければ補充
    while _weather_forecast.size() < max(1, weather_forecast_days):
        _weather_append_next_day()

func _weather_shift_one_day() -> void:
    if _weather_forecast.is_empty():
        _weather_forecast_start_day = day
        return
    _weather_forecast.pop_front()
    _weather_forecast_start_day += 1
    _weather_append_next_day()

func _weather_append_next_day() -> void:
    if _weather_forecast.is_empty():
        _weather_forecast.append(_weather_make_entry(_weather_forecast_start_day, WEATHER_SUNNY, true))
        return
    var last: Dictionary = _weather_forecast[_weather_forecast.size() - 1]
    var prev_state: int = int(last.get("state", WEATHER_SUNNY))
    var next_day: int = int(last.get("day", _weather_forecast_start_day)) + 1
    var cal := get_calendar(next_day)
    var next_state: int = _weather_next_base_state(prev_state, int(cal.get("month", 1)))
    next_state = _weather_apply_storm_if_needed(next_state)
    _weather_forecast.append(_weather_make_entry(next_day, next_state, false))

func get_weather_today() -> Dictionary:
    _weather_ensure_forecast()
    if _weather_forecast.is_empty():
        return {"day": day, "state": WEATHER_SUNNY, "severity": 0, "known": true, "name_ja": "晴れ"}
    var e: Dictionary = (_weather_forecast[0] as Dictionary).duplicate(true)
    var s: int = int(e.get("state", WEATHER_SUNNY))
    e["name_ja"] = _weather_state_name_ja(s)
    return e

func get_weather_forecast(max_days: int = 7, only_known: bool = false) -> Array[Dictionary]:
    _weather_ensure_forecast()
    var out: Array[Dictionary] = []
    var n: int = min(max(1, max_days), _weather_forecast.size())
    for i in range(n):
        var e: Dictionary = (_weather_forecast[i] as Dictionary).duplicate(true)
        if only_known and not bool(e.get("known", false)):
            continue
        e["name_ja"] = _weather_state_name_ja(int(e.get("state", WEATHER_SUNNY)))
        out.append(e)
    return out

func reveal_weather_forecast(days_ahead: int) -> void:
    _weather_ensure_forecast()
    var n: int = min(_weather_forecast.size(), max(1, days_ahead + 1))
    for i in range(n):
        var e: Dictionary = _weather_forecast[i]
        e["known"] = true
        _weather_forecast[i] = e

func _weather_recompute_from_index(idx: int) -> void:
    # idx の日（idx自身）は保持し、以降を再抽選する
    if idx < 0:
        idx = 0
    if idx >= _weather_forecast.size():
        return

    for i in range(idx + 1, _weather_forecast.size()):
        var prev: Dictionary = _weather_forecast[i - 1]
        var prev_state: int = int(prev.get("state", WEATHER_SUNNY))
        var d: int = int(_weather_forecast_start_day) + i
        var cal := get_calendar(d)
        var next_state: int = _weather_next_base_state(prev_state, int(cal.get("month", 1)))
        next_state = _weather_apply_storm_if_needed(next_state)

        var known: bool = bool((_weather_forecast[i] as Dictionary).get("known", false))
        _weather_forecast[i] = _weather_make_entry(d, next_state, known)

func override_weather_day_offset(day_offset: int, state: int, severity: int = -1, known: bool = true, recompute_future: bool = true) -> void:
    _weather_ensure_forecast()
    if day_offset < 0:
        day_offset = 0

    # 先読み範囲外なら伸ばす（最低限、指定日まで）
    while _weather_forecast.size() <= day_offset:
        _weather_append_next_day()

    var d: int = _weather_forecast_start_day + day_offset
    var st: int = clampi(state, WEATHER_SUNNY, WEATHER_STORM)
    var sev: int = severity
    if sev < 0:
        sev = _weather_roll_severity_for_state(st)
    sev = clampi(sev, 0, 10)

    _weather_forecast[day_offset] = {"day": d, "state": st, "severity": sev, "known": known}

    if recompute_future:
        _weather_recompute_from_index(day_offset)

func _tick_weather_daily() -> void:
    if not weather_system_enabled:
        return
    _weather_ensure_forecast()

func _layer_score10(layers: Dictionary, key: String) -> int:
    return int(round(clamp(float(layers.get(key, 0.0)), 0.0, 1.0) * 10.0))

func _effective_weather_layer(layers: Dictionary) -> float:
    if not weather_system_enabled:
        return 0.0
    var exposure: float = clamp(float(layers.get("weather", 0.0)), 0.0, 1.0)
    var wt := get_weather_today()
    var sev_i: int = int(wt.get("severity", 0))
    var sev: float = clamp(float(sev_i) / 10.0, 0.0, 1.0)
    return exposure * sev

func _travel_good_width() -> int:
    return clamp(travel_good_width_base, 0, 40)

func _travel_bad_width_from_layers(layers: Dictionary) -> int:
    var s: int = 0
    s += _layer_score10(layers, "water")
    s += _layer_score10(layers, "bandit")
    s += _layer_score10(layers, "terrain")
    s += _layer_score10(layers, "weather")
    return s

func _travel_tier_from_roll_and_layers(roll: int, layers: Dictionary) -> String:
    var r: int = clamp(roll, 1, 100)
    var g_width: int = _travel_good_width()
    var good_max: int = travel_great_max_roll + g_width

    if r <= travel_great_max_roll:
        return "great"
    if r <= good_max:
        return "good"
    if r == travel_fixed_misc_roll:
        return "misc"
    if r == travel_fixed_bad_roll:
        return "bad"
    if r == travel_fixed_worst_roll:
        return "worst"

    var b: int = _travel_bad_width_from_layers(layers)
    var bad_cap: int = 97 - good_max
    if bad_cap < 0:
        bad_cap = 0
    b = clamp(b, 0, bad_cap)

    var bad_min: int = 98 - b
    if r >= bad_min and r <= 97:
        return "bad"
    return "normal"


# ---- Event Dice API (d100 可視化前提) ----
func begin_roll(kind: String) -> int:
    var roll: int = randi_range(1, 100)
    _last_roll_kind = kind
    _last_roll_value = roll
    if log_event_dice:
        _dice_debug("BeginRoll kind=%s roll=%02d" % [kind, roll])
    return roll

func resolve_daily_with_roll(roll: int) -> void:
    if _is_purpose_stock_trial():
        return
    var tier: String = _dice_tier_from_roll(roll)
    if tier == "normal":
        _world_message("今日は特に何も起こらなかった。")
        return
    var ev: Dictionary = _pick_daily_event_for_tier(tier)
    if ev.is_empty():
        # フォールバック（旧テーブル互換）
        ev = _pick_daily_event()
    if ev.is_empty():
        _world_message("今日は特に何も起こらなかった。")
        return
    _apply_daily_event(ev)

func resolve_travel_with_roll(roll: int, _q: float = -1.0) -> void:
    if not enable_travel_events:
        return
    if not bool(player.get("enroute", false)):
        return

    var origin := String(player.get("city", ""))
    var dest := String(player.get("dest", ""))
    var key := _route_key(origin, dest)

    var layers: Dictionary = _get_current_route_layers(key)
    layers["weather"] = _effective_weather_layer(layers)

    var escort_level: int = int(player.get("escort_level", 0))
    layers = _apply_escort_to_layers(layers, escort_level)
    layers = _apply_convoy_condition_to_layers(layers)

    var hazard_strength: float = _hazard_strength_for_travel_dice(layers)
    layers["misc"] = clamp(0.15 + (1.0 - hazard_strength) * 0.25, 0.15, 0.40)

    var tier: String = _travel_tier_from_roll_and_layers(roll, layers)

    if log_event_dice_verbose:
        var s: int = _travel_bad_width_from_layers(layers)
        var wt := get_weather_today()
        _dice_debug("TravelDiceV2: roll=%02d tier=%s S=%d weather=%s(%d) escort=%d convoy=%d" % [
            roll, tier, s, String(wt.get("name_ja","?")), int(wt.get("severity",0)),
            escort_level, get_convoy_condition()
        ])

    if tier == "normal":
        return

    var ev: Dictionary = _pick_travel_event_for_tier_layers(tier, layers)
    if ev.is_empty():
        if tier == "great":
            ev = _pick_travel_event_for_tier_layers("good", layers)
        elif tier == "worst":
            ev = _pick_travel_event_for_tier_layers("bad", layers)
        elif tier == "misc":
            ev = _pick_travel_event_for_tier_layers("bad", layers)

    if ev.is_empty():
        return

    _apply_travel_outcome(ev)

# ---- Effects / Message helpers ----
func _effects_tick_down() -> void:
    var next: Array[Dictionary] = []
    for e_any in _effects_active:
        var e: Dictionary = e_any
        var remain := int(e.get("remain", 0)) - 1
        if remain > 0:
            e["remain"] = remain
            next.append(e)
    _effects_active = next

func _price_mult_for(c: String, pid: String) -> float:
    var m: float = 1.0
    for e_any in _effects_active:
        var e: Dictionary = e_any
        if String(e.get("kind","")) != "price_mult":
            continue
        var tc := String(e.get("target_city","*"))
        var tp := String(e.get("target_pid","*"))
        if (tc == "*" or tc == c) and (tp == "*" or tp == pid):
            m *= float(e.get("price_mult", 1.0))
    return m




# ---- Rumor API (情報コマンド用) ----
# 噂エントリの例:
# { "id":"rumor_xxx", "kind":"price_mult", "target_city":"RE0001", "target_pid":"PR03", "value":1.15, "duration":7, "flavor_ja":"Durtonで魚が値上がりしている。（一定期間買値上昇）" }
# { "id":"rumor_y",   "kind":"stock_burst", "target_city":"RE0003", "target_pid":"PR01", "qty":8, "flavor_ja":"Piltonで小麦が多く入荷している。（在庫上昇）" }
func generate_rumors(current_city: String, count: int = 3) -> Array[Dictionary]:
    if _mr4_owner != null or is_d3a_sandbox():
        return []
    var res: Array[Dictionary] = []
    if products.is_empty() or cities.is_empty():
        return res
    var cids: Array = []
    for __id in cities.keys():
        var __s := String(__id)
        if is_city_unlocked(__s): cids.append(__s)
        cids.shuffle()
    var pids: Array = products.keys()
    pids.shuffle()
    for i in range(max(1, count)):
        # city: 現在地を優先、次点でランダム
        var cid: String = current_city if current_city != "" else String(cids[i % cids.size()])
        # product: 当該都市に在庫レコードがあればそれを優先
        var pid: String = ""
        if stock.has(cid):
            var keys: Array = (stock[cid] as Dictionary).keys()
            if keys.size() > 0:
                pid = String(keys[randi() % keys.size()])
        if pid == "":
            pid = String(pids[i % pids.size()])
        # effect type
        var kind_roll: int = randi_range(0, 2)
        if kind_roll == 0:
            # 買い・売りともに上昇（中間価格倍率）
            var mult: float = 1.10 + randf() * 0.15 # 1.10〜1.25
            var dur: int = 5 + randi() % 8         # 5〜12日
            var rumor := {
                "id": "rumor_price_%02d" % i,
                "kind": "price_mult",
                "target_city": cid,
                "target_pid": pid,
                "value": mult,
                "duration": dur,
                "flavor_ja": _format_rumor_price(cid, pid, mult, dur)
            }
            res.append(rumor)
        elif kind_roll == 1:
            # 在庫が増える
            var qty: int = 4 + randi() % 12       # +4〜+15
            var rumor2 := {
                "id": "rumor_stock_%02d" % i,
                "kind": "stock_burst",
                "target_city": cid,
                "target_pid": pid,
                "qty": qty,
                "flavor_ja": _format_rumor_stock(cid, pid, qty)
            }
            res.append(rumor2)
        else:
            # 嗜好・流行（価格上昇の別表現）
            var mult2: float = 1.10 + randf() * 0.20 # 1.10〜1.30
            var dur2: int = 6 + randi() % 10        # 6〜15日
            var rumor3 := {
                "id": "rumor_trend_%02d" % i,
                "kind": "price_mult",
                "target_city": cid,
                "target_pid": pid,
                "value": mult2,
                "duration": dur2,
                "flavor_ja": _format_rumor_trend(cid, pid, mult2, dur2)
            }
            res.append(rumor3)
    return res

func apply_rumor(r: Dictionary, truth_prob: float = 1.0, _false_mode: String = "none") -> void:
    if _is_purpose_stock_trial():
        return
    if _mr4_owner != null or is_d3a_sandbox():
        return
    if randf() > clamp(truth_prob, 0.0, 1.0):
        var msgf := String(r.get("flavor_ja", "噂")) + "…は誤報だった。"
        _world_message(msgf)
        supply_event.emit(String(r.get("target_city","")), String(r.get("target_pid","")), 0, "rumor_false", msgf)
        world_updated.emit()
        return

    var kind := String(r.get("kind", ""))
    if kind == "price_mult":
        var e := {
            "kind":"price_mult",
            "target_city": String(r.get("target_city","*")),
            "target_pid": String(r.get("target_pid","*")),
            "price_mult": float(r.get("value", 1.0)),
            "remain": int(r.get("duration", 7)),
            "src_id": String(r.get("id","rumor"))
        }
        _effects_active.append(e)
        var cid := String(r.get("target_city",""))
        var pid := String(r.get("target_pid",""))
        var msg := String(r.get("flavor_ja", ""))
        if msg != "": _world_message(msg)
        update_prices()
        supply_event.emit(cid, pid, 0, "rumor", msg)
        world_updated.emit()
    elif kind == "stock_burst":
        var cid2 := String(r.get("target_city",""))
        var pid2 := String(r.get("target_pid",""))
        var qty := int(r.get("qty", 0))
        if cid2 != "" and pid2 != "" and qty > 0:
            _ensure_stock_record(cid2, pid2)
            if _trace.active:
                _trace.ledger.product(cid2,pid2,"other_external_in",qty)
            _add_stock_inflow(cid2, pid2, float(qty))
            update_prices()
            var msg2 := String(r.get("flavor_ja", ""))
            if msg2 != "": _world_message(msg2)
            supply_event.emit(cid2, pid2, qty, "rumor", msg2)
            world_updated.emit()

func _format_rumor_price(cid: String, pid: String, _mult: float, days: int) -> String:
    var cname: String = String(cities.get(cid, {}).get("name", cid))
    var pname: String = get_product_name(pid)
    return "%sで%sが値上がりしている。（%d日間 価格上昇）" % [cname, pname, days]

func _format_rumor_stock(cid: String, pid: String, q: int) -> String:
    var cname: String = String(cities.get(cid, {}).get("name", cid))
    var pname: String = get_product_name(pid)
    return "%sで%sが多く入荷している。（在庫 +%d）" % [cname, pname, q]

func _format_rumor_trend(cid: String, pid: String, _mult: float, days: int) -> String:
    var cname: String = String(cities.get(cid, {}).get("name", cid))
    var pname: String = get_product_name(pid)
    return "%sで%sが流行している。（%d日間 価格上昇）" % [cname, pname, days]

# --- Unlock フラグ（暫定：空なら全都市解放扱い） ---
var unlocked_city_ids: Array = []  # Array[String]
func is_city_unlocked(cid: String) -> bool:
    if unlocked_city_ids.is_empty():
        return true
    return unlocked_city_ids.has(cid)

func set_unlocked_city_ids(city_ids: Array) -> void:
    var normalized: Array[String] = []
    for city_id_any in city_ids:
        var city_id := String(city_id_any)
        if city_id == "" or not cities.has(city_id):
            continue
        if not normalized.has(city_id):
            normalized.append(city_id)
    unlocked_city_ids = normalized
    city_unlocks_changed.emit(unlocked_city_ids.duplicate())
    world_updated.emit()

func unlock_city(city_id: String) -> bool:
    if city_id == "" or not cities.has(city_id):
        return false
    if unlocked_city_ids.is_empty() or unlocked_city_ids.has(city_id):
        return false
    unlocked_city_ids.append(city_id)
    city_unlocks_changed.emit(unlocked_city_ids.duplicate())
    world_updated.emit()
    return true

# --- Rank/Consumption helpers ---
func _rank_consume_mult(rank: int) -> float:
    var r: int = clamp(rank, 1, 10)
    if rank_table and rank_table.has_data:
        return rank_table.get_cons_mult(r, rank_consume_multipliers[r])
    if rank_consume_multipliers.size() >= 11:
        return float(rank_consume_multipliers[r])
    return 1.0 + rank_consume_k * float(r - 5)



func _consume_base_for(pid: String) -> float:
    if consume_base_override.has(pid):
        return float(consume_base_override[pid])
    var cat := String(product_category.get(pid, "general"))
    return float(category_base_consume.get(cat, category_base_consume.get("general", 0.2)))

func _average_household(cid: String, pid: String) -> float:
    var rank := int(cities[cid].get("rank",5))
    var base := _consume_base_for(pid)
    var rank_factor := _rank_consume_mult(rank)
    if _uses_household_model():
        return _demand.daily_average(cid,pid,base,rank_factor,_master.stock.get(cid,{}).has(pid))
    return base * rank_factor

func _household_today(cid: String, pid: String, average: float) -> float:
    var elasticity: float = 0.0
    var mid: float = 1.0
    var base_price: float = 1.0
    if elasticity_by_category != null:
        elasticity = float(elasticity_by_category.get(product_category.get(pid,"general"),0.0))
    if elasticity != 0.0 and products.has(pid):
        base_price = float(products[pid].get("base",1.0))
        mid = get_mid_price(cid,pid)
    else:
        elasticity = 0.0
    var period := 1
    var rule: Dictionary = consume_rules.get(pid,{})
    if String(rule.get("consume_model","per_day")).to_lower() == "periodic":
        period = maxi(1,int(_consume_period_cache.get(pid,rule.get("period_days",5))))
    return _demand.household_today(average,elasticity,mid,base_price,period,day)

func _consumption_for_today(cid: String, pid: String) -> float:
    var household := _household_today(cid,pid,_average_household(cid,pid))
    if _household_observation_day == day:
        _observe_household(cid, pid, household, 0.0)
    var port_demand := _port_consume_bonus(cid,pid)
    if _trace.active:
        _trace.ledger.product(cid,pid,"household_demand",household)
        _trace.ledger.product(cid,pid,"port_demand",port_demand)
        _trace.ledger.at_mid(self,cid,pid,"port_demand_value",port_demand)
    return household + port_demand

func _prepare_household_day() -> Dictionary:
    var scheduled := {}
    for cid in cities:
        var live: Dictionary = stock[cid]
        var keys := live.duplicate()
        keys.merge(_master.stock.get(cid,{}))
        keys.merge(_demand.city_overrides.get(cid,{}))
        keys.merge(backlog.get(cid,{}))
        var demands := {}
        for pid in keys:
            var average := _average_household(cid,pid)
            var today := _household_today(cid,pid,average)
            var entry := {"today":today}
            if demand_mode == DemandSystem.DEFERRED:
                var old_balance: float = backlog.get(cid,{}).get(pid,0.0)
                var opening := _demand.prepare_deferral(pid,old_balance,average,use_backlog_absorption)
                entry["opening"] = opening
                _set_deferred_balance(cid,pid,opening.available)
                if _trace.active:
                    _trace.ledger.product(cid,pid,"backlog_decay",opening.decay)
                    _trace.ledger.product(cid,pid,"deferred_discarded",opening.discarded)
            demands[pid] = entry
            if _trace.active:
                _trace.ledger.product(cid,pid,"household_demand",today)
                if not live.has(pid):
                    _trace.ledger.product(cid,pid,"unregistered_demand",today)
        scheduled[cid] = demands
    return scheduled

func _observe_household(cid: String, pid: String, amount: float, consumed: float) -> void:
    if not _household_observations.has(cid):
        _household_observations[cid] = {}
    _household_observations[cid][pid] = {"today":amount, "consumed":consumed}

func _set_deferred_balance(cid: String, pid: String, balance: float) -> void:
    if balance > 0.0 or backlog.get(cid,{}).has(pid):
        _ensure_backlog_record(cid,pid)
        backlog[cid][pid] = balance

func _settle_household_day(scheduled: Dictionary) -> void:
    for cid in scheduled:
        var markets: Dictionary = stock[cid]
        for pid in scheduled[cid]:
            var entry: Dictionary = scheduled[cid][pid]
            var record: Dictionary = markets.get(pid,{})
            var have: float = record.get("qty",0.0)
            var sold := minf(have,entry.today)
            _observe_household(cid, pid, entry.today, sold)
            var unmet: float = entry.today - sold
            var repaid := 0.0
            if demand_mode == DemandSystem.DEFERRED:
                var result := _demand.settle_deferral(entry.opening,have-sold,unmet)
                repaid = result.repaid
                _set_deferred_balance(cid,pid,result.balance)
                if _trace.active:
                    _trace.ledger.product(cid,pid,"backlog_added",result.accrued)
                    _trace.ledger.product(cid,pid,"deferred_repaid",repaid)
                    _trace.ledger.product(cid,pid,"deferred_discarded",result.discarded)
            elif use_backlog_absorption and unmet > 0.0:
                _ensure_backlog_record(cid,pid)
                backlog[cid][pid] += unmet
                if _trace.active:
                    _trace.ledger.product(cid,pid,"backlog_added",unmet)
            if not record.is_empty():
                record.qty = have - sold - repaid
                record.cons = entry.today
            if _trace.active:
                _trace.ledger.product(cid,pid,"total_demand",entry.today)
                _trace.ledger.product(cid,pid,"market_consumed",sold+repaid)
                _trace.ledger.product(cid,pid,"household_consumed",sold)
                _trace.ledger.product(cid,pid,"unmet",unmet)
                _trace.ledger.at_mid(self,cid,pid,"local_consumption_value",sold+repaid)

# --- Industries helpers ---
func _parse_industry_inputs(s: String) -> Dictionary:
    # "PR001:2;PR014:1" -> {"PR001":2.0, "PR014":1.0}
    var out: Dictionary = {}
    var t: String = s.strip_edges()
    if t == "":
        return out

    var parts: PackedStringArray = t.split(";", false)
    for part_any in parts:
        var part: String = String(part_any).strip_edges()
        if part == "":
            continue

        var kv: PackedStringArray = part.split(":", false)
        if kv.size() < 2:
            continue

        var pid: String = String(kv[0]).strip_edges()
        if pid == "":
            continue

        var q: float = float(_num(kv[1]))
        if q <= 0.0:
            continue

        out[pid] = q

    return out


func _tick_industries() -> void:
    if not enable_industries:
        return
    if industries_by_city == null or industries_by_city.is_empty():
        return

    var city_ids: Array = industries_by_city.keys()
    for cid_any in city_ids:
        var cid: String = String(cid_any)
        var arr: Array = industries_by_city.get(cid, []) as Array
        if arr.is_empty():
            continue

        for i in range(arr.size()):
            var ind: Dictionary = arr[i] as Dictionary
            var out_pid: String = String(ind.get("out_pid", ""))
            var desire_out := DemandSystem.workshop_capacity(ind, industry_level_bonus)
            if desire_out <= 0.0:
                continue

            var inputs: Dictionary = ind.get("inputs", {}) as Dictionary
            var cap_out: float = desire_out

            # Cap by available inputs.
            for in_pid_any in inputs.keys():
                var in_pid: String = String(in_pid_any)
                var ratio: float = float(inputs.get(in_pid_any, 0.0))
                if ratio <= 0.0:
                    continue

                _ensure_stock_record(cid, in_pid)
                var avail: float = float(stock[cid][in_pid].get("qty", 0.0))
                cap_out = min(cap_out, avail / ratio)

            var actual_out: float = clamp(cap_out, 0.0, desire_out)

            # Status (for UI/story use).
            ind["last_out"] = actual_out
            if desire_out > 0.0:
                ind["last_util"] = actual_out / desire_out
            else:
                ind["last_util"] = 0.0

            if _trace.active:
                _trace.industry(day,cid,ind,desire_out,actual_out)
            if actual_out <= 0.0:
                if _trace.active:
                    for p in inputs:
                        _trace.input_used(day,cid,ind,p,inputs[p]*desire_out,stock[cid][p].qty,0)
                arr[i] = ind
                continue

            # Consume inputs from market stock.
            for in_pid_any2 in inputs.keys():
                var in_pid2: String = String(in_pid_any2)
                var ratio2: float = float(inputs.get(in_pid_any2, 0.0))
                if ratio2 <= 0.0:
                    continue

                _ensure_stock_record(cid, in_pid2)
                var need: float = ratio2 * actual_out
                var have: float = float(stock[cid][in_pid2].get("qty", 0.0))
                if _trace.active:
                    _trace.input_used(day,cid,ind,in_pid2,ratio2*desire_out,have,need)
                if _trace.active:
                    _trace.ledger.at_mid(self,cid,in_pid2,"industry_input_value",minf(have,need))
                stock[cid][in_pid2]["qty"] = max(0.0, have - need)

            # Output supply as inflow (absorbs backlog immediately).
            _ensure_stock_record(cid, out_pid)
            if _trace.active:
                _trace.ledger.product(cid,out_pid,"industry_output",actual_out)
                _trace.ledger.at_mid(self,cid,out_pid,"industry_output_value",actual_out)
            _add_stock_inflow(cid, out_pid, actual_out)

            if industry_log and float(ind.get("last_util", 1.0)) < industry_log_util_threshold:
                var msg := "%sの%sが原料不足で稼働低下（%d%%）" % [
                    String(cities.get(cid, {}).get("name", cid)),
                    String(ind.get("name", ind.get("industry_id", "工房"))),
                    int(round(float(ind.get("last_util", 0.0)) * 100.0))
                ]
                _log(msg)

            arr[i] = ind

        industries_by_city[cid] = arr


func get_city_industries(cid: String) -> Array:
    # For UI/story use: return deep copy.
    if industries_by_city.has(cid):
        return (industries_by_city[cid] as Array).duplicate(true)
    return []

# 都市別税率（RANK反映）
func get_trade_tax_rate(city_id: String = "") -> float:
    var r: float = trade_tax_rate
    for e_any in _effects_active:
        var e: Dictionary = e_any
        if String(e.get("kind","")) == "tax_offset":
            r += float(e.get("tax_delta", 0.0))
    r = clamp(r, 0.0, 0.5)
    if city_id != "":
        var rank := int(cities.get(city_id, {}).get("rank", 5))
        var mult := 1.0 + rank_tax_k * float(rank - 5)
        r = clamp(r * mult, 0.0, 0.5)
    return r

func _rank_prod_bonus(rank: int) -> float:
    var r : int = clamp(rank, 1, 10)
    if rank_table and rank_table.has_data:
        return rank_table.get_prod_bonus(r, 0.0) # 小数(0.25=+25%)
    return 0.0

func _rank_safety_days(rank: int) -> float:
    var r : int = clamp(rank, 1, 10)
    if rank_table and rank_table.has_data:
        return rank_table.get_safety_days(r, 10.0)
    return 10.0



func _pick_daily_event() -> Dictionary:
    # 現行テーブルから weight>0 の中から "none" を除外して抽選
    var total: float = 0.0
    for r_any in _events_daily:
        if String(r_any.get("kind","none")) == "none":
            continue
        total += float(r_any.get("weight", 0.0))
    if total <= 0.0:
        return {}
    var pick := randf() * total
    var acc := 0.0
    for r_any2 in _events_daily:
        if String(r_any2.get("kind","none")) == "none":
            continue
        acc += float(r_any2.get("weight", 0.0))
        if pick <= acc:
            return r_any2
    return {}

func _apply_daily_event(chosen: Dictionary) -> void:
    var kind := String(chosen.get("kind","none"))
    if kind == "none":
        var msg := String(chosen.get("flavor_ja", ""))
        if msg != "": _world_message(msg)
        return
    if kind == "price_mult":
        var e := {
            "kind":"price_mult",
            "target_city": String(chosen.get("target_city","*")),
            "target_pid": String(chosen.get("target_pid","*")),
            "price_mult": float(chosen.get("value", 1.0)),
            "remain": int(chosen.get("duration", 1)),
            "src_id": String(chosen.get("id",""))
        }
        _effects_active.append(e)
    elif kind == "tax_offset":
        var e2 := {
            "kind":"tax_offset",
            "tax_delta": float(chosen.get("value", 0.0)),
            "remain": int(chosen.get("duration", 1)),
            "src_id": String(chosen.get("id",""))
        }
        _effects_active.append(e2)
    var msg2 := String(chosen.get("flavor_ja", ""))
    if msg2 != "": _world_message(msg2)

func _pick_travel_event_outcome() -> Dictionary:
    # ひとまず既存の events_travel.csv から "none" を除外して抽選
    var total: float = 0.0
    for r_any in _events_travel:
        if String(r_any.get("kind","none")) == "none":
            continue
        total += float(r_any.get("weight", 0.0))
    if total <= 0.0:
        return {}
    var pick := randf() * total
    var acc := 0.0
    for r_any2 in _events_travel:
        if String(r_any2.get("kind","none")) == "none":
            continue
        acc += float(r_any2.get("weight", 0.0))
        if pick <= acc:
            return r_any2
    return {}

func _apply_travel_outcome(chosen: Dictionary) -> void:
    var kind := String(chosen.get("kind","none"))
    var val := float(chosen.get("value", 0.0))
    if kind == "days_delta":
        var delta := int(round(val))
        if delta != 0:
            var base_arrive: int = int(player.get("arrival_day_base", player.get("arrival_day", day)))
            var arrive: int = int(max(day + 1, base_arrive + delta))
            player["arrival_day"] = arrive
    elif kind == "cargo_loss_pct":
        var ratio: float = clamp(float(val), 0.0, 1.0)
        var cargo: Dictionary = player.get("cargo", {}) as Dictionary
        for pid in cargo.keys():
            var have := int(cargo[pid])
            var loss := int(floor(float(have) * ratio))
            if loss > 0:
                if _is_perishable(pid):
                    _lots_take(pid, loss)
                    cargo[pid] = int(_lots_total(pid))
                else:
                    cargo[pid] = max(0, have - loss)
                if _trace.active:
                    _trace.ledger.product(player.get("city",""),pid,"travel_event_loss",have - int(cargo[pid]))
        player["cargo"] = cargo
    var msg := String(chosen.get("flavor_ja", ""))
    if msg != "":
        _world_message(msg)
func _roll_daily_event() -> void:
    # use_event_dice=OFF のときは日次イベントを発生させない
    if not use_event_dice:
        return
    if _events_daily.size() == 0:
        return
    # 重み付き（NONEを含む）
    var total_w := 0.0
    for r_any in _events_daily:
        total_w += float(r_any.get("weight", 0))
    if total_w <= 0.0:
        return
    if log_event_dice_verbose:
        _dice_debug("DailyDice: total_w=%.3f entries=%d" % [total_w, _events_daily.size()])
    var pick := randf() * total_w
    var chosen: Dictionary = {}
    var acc := 0.0
    for r_any in _events_daily:
        acc += float(r_any.get("weight", 0))
        if pick <= acc:
            chosen = r_any
            break
    var kind := String(chosen.get("kind","none"))
    _dice_debug("DailyDice: pick=%.3f kind=%s id=%s" % [pick, kind, String(chosen.get("id",""))])
    if kind == "none":
        var msg := String(chosen.get("flavor_ja", ""))
        if msg != "": _world_message(msg)
        return
    if kind == "price_mult":
        var e := {
            "kind":"price_mult",
            "target_city": String(chosen.get("target_city","*")),
            "target_pid": String(chosen.get("target_pid","*")),
            "price_mult": float(chosen.get("value", 1.0)),
            "remain": int(chosen.get("duration", 1)),
            "src_id": String(chosen.get("id",""))
        }
        _effects_active.append(e)
    elif kind == "tax_offset":
        var e2 := {
            "kind":"tax_offset",
            "tax_delta": float(chosen.get("value", 0.0)),
            "remain": int(chosen.get("duration", 1)),
            "src_id": String(chosen.get("id",""))
        }
        _effects_active.append(e2)
    var msg2 := String(chosen.get("flavor_ja", ""))
    if msg2 != "": _world_message(msg2)


func _roll_travel_event_for_player() -> void:
    if not enable_travel_events:
        return
    if _events_travel.size() == 0:
        return
    if not bool(player.get("enroute", false)):
        return
    var origin := String(player.get("city", ""))
    var dest := String(player.get("dest", ""))
    var hazard := _route_hazard(origin, dest)
    var escort := int(player.get("escort_level", 0))

    # 1日1回、重み付き（NONE含む）— 危険度/護衛で良悪の重みを調整
    var total_w := 0.0
    var weights: Array[float] = []
    for r_any in _events_travel:
        var w := float(r_any.get("weight", 0.0))
        var sev := _classify_travel_row(r_any)   # -1=良, 0=無, +1=悪
        if sev > 0:
            w *= max(0.0, 1.0 + hazard * travel_bad_weight_per_hazard + float(escort) * travel_bad_weight_per_escort)
        elif sev < 0:
            w *= max(0.0, 1.0 + hazard * travel_good_weight_per_hazard + float(escort) * travel_good_weight_per_escort)
        weights.append(w)
        total_w += w
    if total_w <= 0.0:
        return

    if log_event_dice_verbose:
        _dice_debug("TravelDice: origin=%s dest=%s hazard=%.2f escort=%d total_w=%.3f" % [origin, dest, hazard, escort, total_w])

    var pick := randf() * total_w
    var chosen: Dictionary = {}
    var acc := 0.0
    var idx := 0
    for r_any in _events_travel:
        acc += float(weights[idx])
        if pick <= acc:
            chosen = r_any
            break
        idx += 1

    var kind := String(chosen.get("kind","none"))
    var val := float(chosen.get("value", 0))

    _dice_debug("TravelDice: pick=%.3f kind=%s id=%s val=%.3f (hazard=%.2f escort=%d)" % [pick, kind, String(chosen.get("id","")), val, hazard, escort])

    if kind == "none":
        return
    if kind == "days_delta":
        var delta := int(round(val))
        if delta != 0:
            var base_arrive: int = int(player.get("arrival_day_base", player.get("arrival_day", day)))
            var arrive: int = int(max(day + 1, base_arrive + delta))
            player["arrival_day"] = arrive
        var msg2 := String(chosen.get("flavor_ja", ""))
        if msg2 != "": _world_message(msg2)
    elif kind == "cargo_loss_pct":
        var ratio: float = clamp(float(val), 0.0, 1.0)
        var cargo: Dictionary = player.get("cargo", {}) as Dictionary
        for pid in cargo.keys():
            var have := int(cargo[pid])
            var loss := int(floor(float(have) * ratio))
            if loss > 0:
                if _is_perishable(pid):
                    _lots_take(pid, loss)
                    cargo[pid] = int(_lots_total(pid))
                else:
                    cargo[pid] = max(0, have - loss)
                if _trace.active:
                    _trace.ledger.product(player.get("city",""),pid,"travel_event_loss",have - int(cargo[pid]))
        player["cargo"] = cargo
        var msg3 := String(chosen.get("flavor_ja", ""))
        if msg3 != "": _world_message(msg3)


# ---- スプレッドと価格API ----
func _spread_for(c: String, pid: String) -> float:
    var sp: float = spread_base
    if stock.has(c) and stock[c].has(pid):
        var rec: Dictionary = stock[c][pid]
        var base_target: float = max(1.0, float(rec.get("target", 1.0)))
        var target_eff: float = max(1.0, _target_eff(c, pid, base_target))
        var qty: float = max(0.0, float(rec.get("qty", 0.0)))
        var s: float = max(0.0, 1.0 - (qty / target_eff))
        if _shortage_ema.has(c) and (_shortage_ema[c] as Dictionary).has(pid):
            s = float((_shortage_ema[c] as Dictionary)[pid])
        sp += spread_k * s
    return clamp(sp, min_spread, max_spread)


func get_mid_price(c: String, pid: String) -> float:
    if _is_market_trial():
        if not cities.has(c) or not products.has(pid):
            return 0.0
        return float(price[c].get(pid, products[pid].base))
    return float(price[c].get(pid, products[pid]["base"]))

func get_ask_price(c: String, pid: String) -> float:
    var mid: float = get_mid_price(c, pid)
    if _is_market_trial():
        return mid if _market_trial == null else _market_trial.price_quote(c, pid, mid, true)
    var sp: float = _spread_for(c, pid)
    return max(1.0, mid * (1.0 + sp * 0.5))

func get_bid_price(c: String, pid: String) -> float:
    var mid: float = get_mid_price(c, pid)
    if _is_market_trial():
        return mid if _market_trial == null else _market_trial.price_quote(c, pid, mid, false)
    var sp: float = _spread_for(c, pid)
    return max(1.0, mid * (1.0 - sp * 0.5))

# --- 補助API：UIやデバッグ用（商品増加に対応しやすく） ---
func get_product_ids() -> Array:
    var ids: Array = products.keys()
    ids.sort()
    return ids

func get_product_name(pid: String) -> String:
    if products.has(pid):
        return String(products[pid].get("name", pid))
    return pid


func load_escort_templates() -> void:
    escort_templates.clear()
    escort_offers_by_city.clear()

    var rows: Array[Dictionary] = []
    if _loader != null:
        rows = _loader.load_csv_dicts(escort_templates_csv_path, true, ",")

    for row_any in rows:
        var row: Dictionary = row_any.duplicate(true)

        row["escort_id"] = String(row.get("escort_id", "")).strip_edges()
        row["name_ja"] = String(row.get("name_ja", "護衛")).strip_edges()
        row["rank"] = String(row.get("rank", "common")).strip_edges()
        row["base_fee"] = float(row.get("base_fee", 0.0))
        row["bandit_reduce"] = float(row.get("bandit_reduce", 0.0))
        row["trait_type"] = String(row.get("trait_type", "none")).strip_edges()
        row["trait_value"] = float(row.get("trait_value", 0.0))
        row["trait_text"] = String(row.get("trait_text", "")).strip_edges()
        row["province_tags"] = String(row.get("province_tags", "all")).strip_edges()
        row["city_tier_min"] = int(row.get("city_tier_min", 1))
        row["weight"] = maxf(0.0, float(row.get("weight", 1.0)))
        row["desc_ja"] = String(row.get("desc_ja", "")).strip_edges()

        if String(row.get("escort_id", "")) == "":
            continue

        escort_templates.append(row)

    if escort_templates.is_empty():
        push_warning("escort_templates.csv loaded 0 rows: %s" % escort_templates_csv_path)


func load_data() -> void:
    if _is_market_trial():
        return
    _trace.finish("new_game", self)
    _initialize_npc_recirculation()
    _initialize_public_spending()
    _day_in_progress = false
    # products
    var prod_rows: Array[Dictionary] = _loader.load_csv_dicts(data_dir + "products.csv")
    for row_any in prod_rows:
        var row: Dictionary = row_any
        var pid: String = String(row.get("product_id", ""))
        if pid == "":
            continue
        var pname: String = String(row.get("name_ja", row.get("name_jp", row.get("name", ""))))
        var base_val: float = _num(row.get("base_price", 0))
        var carry_val: int = int(_num(row.get("carry_size", row.get("carrySize", row.get("size", 1)))))
        
        products[pid] = {"name": pname, "base": base_val, "size": carry_val}
        # decay/category (optional columns)
        if product_category == null: product_category = {}
        if product_decay_cfg == null: product_decay_cfg = {}
        var cat := String(row.get("category", "general")).to_lower()
        var rate := float(_num(row.get("decay_rate", player_decay_default_rate)))
        var grace := int(_num(row.get("decay_grace_days", player_decay_grace_default)))
        product_category[pid] = cat
        product_decay_cfg[pid] = {"rate": rate, "grace": grace}


    # cities
    var city_rows: Array[Dictionary] = _loader.load_csv_dicts(data_dir + "cities.csv")
    for row_any2 in city_rows:
        var row2: Dictionary = row_any2
        var cid: String = String(row2.get("city_id", ""))
        if cid == "":
            continue
        cities[cid] = {
            "name": String(row2.get("name_ja", row2.get("name_jp", row2.get("name", "")))),
            "province": String(row2.get("province", "")),
            "note": String(row2.get("note", "")),
            "funds": 0.0
        ,
            "rank": int(_num(row2.get("CityRANK", row2.get("rank", 3))))
        }

        if enable_commission_logistics:
            cities[cid].funds = cities[cid].rank * commission_city_initial_funds_per_rank

    city_private.clear()
    finance_initialization.clear()
    if Finance.uses_private_finance(finance_mode):
        if not _initialize_private_finance(private_funds_per_rank):
            push_warning("民間資金の初期係数が不正です。比較用既定値1000を使用します。")
            _initialize_private_finance(1000.0)
        finance_initialization = {"reason":"new_game", "coefficient":private_funds_per_rank}

    # routes
    routes.clear()
    var route_rows: Array[Dictionary] = _loader.load_csv_dicts(data_dir + "routes.csv")
    for rr_any in route_rows:
        var rr: Dictionary = rr_any
        routes.append({
            "route_id": String(rr.get("route_id", "")),
            "from": String(rr.get("from", "")),
            "to": String(rr.get("to", "")),
            "days": int(_num(rr.get("days", 1))),
            "toll": float(_num(rr.get("toll", 0.0)))

        })
        var _rid := String(rr.get("route_id", ""))
        if _rid != "":
            route_id_to_key[_rid] = _route_key(String(rr.get("from","")), String(rr.get("to","")))



    # route hazards (optional CSV)
    var rh_path := data_dir + "route_hazards.csv"
    if FileAccess.file_exists(rh_path):
        var rh_rows: Array[Dictionary] = _loader.load_csv_dicts(rh_path)
        route_hazard_layers.clear()
        for rh_any in rh_rows:
            var rdh: Dictionary = rh_any
            var rid: String = String(rdh.get("route_id", ""))
            var key2: String = ""
            if rid != "":
                key2 = _route_key_from_route_id(rid)
            if key2 == "":
                var fa := String(rdh.get("from", ""))
                var tb := String(rdh.get("to", ""))
                if fa != "" and tb != "":
                    key2 = _route_key(fa, tb)
            if key2 == "":
                continue
            var layers: Dictionary = {}
            for k in hazard_layer_weights.keys():
                layers[k] = clamp(float(_num(rdh.get(k, 0.0))), 0.0, 1.0)
            route_hazard_layers[key2] = layers
        # Build base hazard map from layers
        route_hazard_map.clear()
        for r in routes:
            var key3 := _route_key(String(r["from"]), String(r["to"]))
            var bl: Dictionary = route_hazard_layers.get(key3, {})
            route_hazard_map[key3] = _combine_hazard_layers(bl)

    _demand.load_rules(_loader,data_dir,data_dir + consume_rules_file,cities,products)

    # --- 消費ルール読込（pidごと） ---
    consume_rules.clear()
    _consume_period_cache.clear()
    var cr_path := data_dir + consume_rules_file
    if FileAccess.file_exists(cr_path):
        var cr_rows: Array[Dictionary] = _loader.load_csv_dicts(cr_path)
        for cr_any in cr_rows:
            var cr: Dictionary = cr_any
            var pidc: String = String(cr.get("product_id",""))
            if pidc == "": continue
            var model: String = String(cr.get("consume_model", "per_day")).to_lower()
            var pd: int = int(_num(cr.get("period_days", cr.get("period", 1))))
            var base_override: float = float(_num(cr.get("base_per_day", 0.0)))
            consume_rules[pidc] = {"consume_model": model, "period_days": max(1, pd)}
            if base_override > 0.0:
                consume_base_override[pidc] = base_override
            _consume_period_cache[pidc] = max(1, pd)
        _load_rank_ratio()
        # stock/price
        stock.clear()

    price.clear()
    history.clear()
    for cid in cities.keys():
        stock[cid] = {}
        price[cid] = {}
        history[cid] = {}
    stock = _master.read_stock(_loader, data_dir + "city_stock.csv", cities.keys(), _num)
    for cid in stock:
        if not price.has(cid):
            price[cid] = {}
            history[cid] = {}

    industries_by_city.clear()
    var ind_path := data_dir + industries_file
    if FileAccess.file_exists(ind_path):
        var definitions := _master.read_industries(_loader, ind_path, cities, _num, _parse_industry_inputs)
        for entry in definitions.entries:
            var city: String = entry.city
            var workshop: Dictionary = entry.industry
            if not industries_by_city.has(city):
                industries_by_city[city] = []
            industries_by_city[city].append(workshop)
            if workshop.out_pid != "":
                _ensure_stock_record(city, workshop.out_pid)
            for pid in workshop.inputs:
                _ensure_stock_record(city, pid)
        _log("Industries: loaded=%d (%s)" % [definitions.rows_read, ind_path])

    # --- イベントテーブル読込（無ければ空配列） ---
    _events_daily = _loader.load_csv_dicts(data_dir + events_daily_file)
    _events_travel = _loader.load_csv_dicts(data_dir + events_travel_file)

    # --- 大切なもの（Key Items）定義 ---
    key_items.clear()
    var ki_path := data_dir + key_items_file
    if FileAccess.file_exists(ki_path):
        var ki_rows: Array[Dictionary] = _loader.load_csv_dicts(ki_path)
        for ki_any in ki_rows:
            var ki: Dictionary = ki_any
            var kid: String = String(ki.get("key_id", ki.get("id", "")))
            if kid == "":
                continue
            key_items[kid] = ki
    _log("KeyItems: defs=%d (%s)" % [key_items.size(), ki_path])

    # --- Ports / Water logistics ---
    _load_ports_and_water_routes()
    var external_ports := city_ports
    if not enable_ports:
        external_ports = _master.read_external_ports(_loader,data_dir + city_ports_file,_num)
    _public_ports = external_ports.duplicate(true)
    _configure_external_profiles(external_ports)

    load_escort_templates()

func _configure_external_profiles(ports: Dictionary) -> void:
    _external_profiles.clear()
    _master.external_route_ids.clear()
    _external_csv_hashes.clear()
    for profile in ExternalTradeSystem.PROFILES:
        var system := ExternalTradeSystem.new()
        system.configure(_master.read_external_trade(_loader,data_dir,profile),cities,products,ports,profile)
        _external_profiles[profile] = system
        _master.external_route_ids[profile] = system.routes.duplicate()
        var folder := data_dir.path_join("external_trade").path_join(profile)
        var hashes := {}
        for file_name in ["external_markets.csv","external_trade_routes.csv","external_trade_goods.csv","external_market_limits.csv"]:
            var path := folder.path_join(file_name)
            if FileAccess.file_exists(path):
                hashes[file_name] = FileAccess.get_sha256(path)
        _external_csv_hashes[profile] = hashes
    _external_trade = _external_profiles[external_trade_profile]

func _load_ports_and_water_routes() -> void:
    port_category_by_pid.clear()
    city_ports.clear()
    water_routes.clear()

    # --- Debug: 実際に参照しているパスと存在有無を必ず出す（Debugビルドのみ） ---
    var pc_path_dbg: String = data_dir + port_categories_file
    var cp_path_dbg: String = data_dir + city_ports_file
    var wr_path_dbg: String = data_dir + water_routes_file

    var pc_exists_dbg: bool = FileAccess.file_exists(pc_path_dbg)
    var cp_exists_dbg: bool = FileAccess.file_exists(cp_path_dbg)
    var wr_exists_dbg: bool = FileAccess.file_exists(wr_path_dbg)

    if OS.is_debug_build():
        _log("PortsDebug(pre): enable_ports=%s enable_water_logistics=%s enable_port_imports=%s port_log=%s" % [
            str(enable_ports), str(enable_water_logistics), str(enable_port_imports), str(port_log)
        ])
        _log("PortsDebug(pre): port_categories_file='%s' path='%s' exists=%s" % [
            port_categories_file, pc_path_dbg, str(pc_exists_dbg)
        ])
        _log("PortsDebug(pre): city_ports_file='%s' path='%s' exists=%s" % [
            city_ports_file, cp_path_dbg, str(cp_exists_dbg)
        ])
        _log("PortsDebug(pre): water_routes_file='%s' path='%s' exists=%s" % [
            water_routes_file, wr_path_dbg, str(wr_exists_dbg)
        ])

    if not enable_ports:
        return

    # port categories: product_id -> port_category
    var pc_path: String = data_dir + port_categories_file
    if FileAccess.file_exists(pc_path):
        var pc_rows: Array = _loader.load_csv_dicts(pc_path)
        for r_any in pc_rows:
            var r: Dictionary = r_any as Dictionary
            var pid: String = String(r.get("product_id", "")).strip_edges()
            if pid == "":
                continue
            var cat: String = String(r.get("port_category", "")).strip_edges()
            if cat == "":
                continue
            port_category_by_pid[pid] = cat

    # city_ports
    var cp_path: String = data_dir + city_ports_file
    if FileAccess.file_exists(cp_path):
        var cp_rows: Array = _loader.load_csv_dicts(cp_path)
        for r2_any in cp_rows:
            var r2: Dictionary = r2_any as Dictionary
            var cid: String = String(r2.get("city_id", "")).strip_edges()
            if cid == "" or not cities.has(cid):
                continue
            var lvl: int = int(_num(r2.get("port_level", 1)))
            lvl = clamp(lvl, 0, 5)
            var kind: String = String(r2.get("port_kind", "minor")).strip_edges()
            if kind == "":
                kind = "minor"
            var zone: String = String(r2.get("zone", "")).strip_edges()
            var traffic: float = float(_num(r2.get("traffic_base", 1.0)))
            if traffic <= 0.0:
                traffic = 1.0

            city_ports[cid] = {
                "port_level": lvl,
                "port_kind": kind,
                "zone": zone,
                "traffic_base": traffic,
            }

    # water routes
    var wr_path: String = data_dir + water_routes_file
    if FileAccess.file_exists(wr_path):
        var wr_rows: Array = _loader.load_csv_dicts(wr_path)
        for r3_any in wr_rows:
            var r3: Dictionary = r3_any as Dictionary

            # enabled列がある場合だけ見る（無ければ1扱い）
            var enabled_i: int = int(_num(r3.get("enabled", 1)))
            if enabled_i == 0:
                continue

            var a: String = String(r3.get("from_city", r3.get("from", ""))).strip_edges()
            var b: String = String(r3.get("to_city", r3.get("to", ""))).strip_edges()
            if a == "" or b == "":
                continue
            if not cities.has(a) or not cities.has(b):
                continue

            var route_id: String = String(r3.get("route_id", r3.get("id", ""))).strip_edges()
            if route_id == "":
                route_id = "%s-%s" % [a, b]

            var days: int = max(1, int(_num(r3.get("days", 1))))

            # 新: capacity / 旧: cap_per_day
            var cap: float = float(_num(r3.get("capacity", r3.get("cap_per_day", 10.0))))
            if cap <= 0.0:
                cap = 10.0

            # keep_ratio（新） / keep（旧）
            var keep_ratio: float = float(_num(r3.get("keep_ratio", r3.get("keep", 0.80))))
            keep_ratio = clamp(keep_ratio, 0.0, 1.0)

            var fee: float = float(_num(r3.get("fee", 0.0)))

            # allowed_categories（新） / allowed（旧）
            var allowed_raw: String = String(r3.get("allowed_categories", r3.get("allowed", "bulk"))).strip_edges()
            var allowed_set: Dictionary = _parse_allowed_categories(allowed_raw)

            water_routes.append({
                "route_id": route_id,
                "from": a,
                "to": b,
                "days": days,            # 将来用（現行tickでは未使用）
                "capacity": cap,         # ★ _tick_water_logistics が参照するキー
                "keep_ratio": keep_ratio,
                "fee": fee,
                "allowed_set": allowed_set,
            })

    if OS.is_debug_build():
        _log("PortsDebug(post): port_categories=%d ports=%d water_routes=%d" % [
            int(port_category_by_pid.size()), int(city_ports.size()), int(water_routes.size())
        ])

    if port_log:
        _log("Ports loaded: ports=%d routes=%d (ports=%s water=%s import=%s)" % [
            city_ports.size(), water_routes.size(), str(enable_ports), str(enable_water_logistics), str(enable_port_imports)
        ])

func _load_port_logistics_data() -> void:
    # legacy alias
    _load_ports_and_water_routes()


func _parse_allowed_categories(txt: String) -> Dictionary:
    var d: Dictionary = {}
    var s := txt.strip_edges()
    if s == "":
        d["*"] = true
        return d

    var normalized := s.replace("|", ";").replace(",", ";")
    var parts: PackedStringArray = normalized.split(";", false)
    for p in parts:
        var k := String(p).strip_edges().to_lower()
        if k != "":
            d[k] = true
    return d


func _is_port_city(cid: String) -> bool:
    if not enable_ports:
        return false
    if not city_ports.has(cid):
        return false
    return int((city_ports[cid] as Dictionary).get("port_level", 0)) > 0


func _port_category_for(pid: String) -> String:
    if port_category_by_pid.has(pid):
        return String(port_category_by_pid[pid])

    # フォールバック（port_categories.csv が無い場合）
    var cat: String = String(product_category.get(pid, "general")).to_lower()
    if cat == "staple":
        return "bulk"
    if cat == "food" or cat == "drink":
        return "food"
    if cat == "luxury":
        return "luxury"
    if cat == "materials" or cat == "material" or cat == "textile" or cat == "craft":
        return "materials"
    return ""


func _port_consume_bonus(cid: String, pid: String) -> float:
    if demand_mode != DemandSystem.LEGACY or not _is_port_city(cid):
        return 0.0

    var info: Dictionary = city_ports[cid] as Dictionary
    var lvl: int = int(info.get("port_level", 0))
    if lvl <= 0:
        return 0.0

    var pcat: String = _port_category_for(pid)
    var coeff: float = float(port_cons_coeff.get(pcat, 0.0))
    if coeff <= 0.0:
        return 0.0

    var traffic: float = float(info.get("traffic_base", 0.0))
    return _demand.port_amount(traffic,lvl,coeff,port_cons_scale)


func _target_eff(cid: String, pid: String, base_target: float) -> float:
    var t: float = max(1.0, base_target)

    if demand_mode != DemandSystem.LEGACY or not _is_port_city(cid):
        return t

    var info: Dictionary = city_ports[cid] as Dictionary
    var lvl: int = int(info.get("port_level", 0))
    if lvl <= 0:
        return t

    var pcat: String = _port_category_for(pid)
    var coeff: float = float(port_export_coeff.get(pcat, 0.0))
    if coeff <= 0.0:
        return t

    var traffic: float = float(info.get("traffic_base", 0.0))
    t += _demand.port_amount(traffic,lvl,coeff,port_export_scale)
    return t


func _ensure_stock_record_smart(c: String, pid: String) -> void:
    _ensure_stock_record(c, pid)

    # target が薄い時は自動補完（ロード後と同様のロジック）
    if not auto_target_fill_enable:
        return

    var t0: float = float(stock[c][pid].get("target", 0.0))
    if t0 > 1.0:
        return

    var rk: int = int(cities.get(c, {}).get("rank", 5))
    var days: float = _rank_safety_days(rk)
    var base: float = _consume_base_for(pid)
    var per_day: float = base * _rank_consume_mult(rk)
    stock[c][pid]["target"] = max(1.0, per_day * days)
    if not _master.stock.get(c, {}).has(pid):
        if not _smart_stock_targets.has(c):
            _smart_stock_targets[c] = {}
        _smart_stock_targets[c][pid] = true


func _tick_port_imports() -> void:
    if not enable_ports or not enable_port_imports:
        return
    if port_import_products.is_empty():
        return

    for cid in city_ports.keys():
        var info: Dictionary = city_ports[cid] as Dictionary
        var lvl: int = int(info.get("port_level", 0))
        if lvl <= 0:
            continue

        if port_import_only_major:
            var pk: String = String(info.get("port_kind", "")).to_lower()
            if pk != "major" and lvl < 3:
                continue

        var traffic: float = float(info.get("traffic_base", 0.0))
        var prob: float = clamp(port_import_base_prob * max(0.0, traffic), 0.0, 1.0)
        if randf() >= prob:
            continue

        var pid: String = String(port_import_products[randi() % port_import_products.size()])
        if not products.has(pid):
            continue

        var qmin: int = min(port_import_qty_min, port_import_qty_max)
        var qmax: int = max(port_import_qty_min, port_import_qty_max)
        var qty: int = randi_range(qmin, qmax)
        qty = max(1, qty)

        var requested := qty
        var unit_price := 0.0
        if finance_mode == "finite":
            unit_price = get_mid_price(cid, pid)
            qty = _limit_external_import(cid, qty, unit_price)
        var settled := qty > 0
        if settled and Finance.uses_private_finance(finance_mode):
            settled = _settle_external_trade(cid, pid, "import", qty,
                unit_price if finance_mode == "finite" else get_mid_price(cid, pid), "legacy", "")
        if finance_mode == "finite":
            _finite_diagnostic("legacy_import", "execution", Finance.private_account(cid),
                cid, pid, requested, qty, qty if settled else 0, unit_price, 0.0, "",
                "settlement_failed" if qty > 0 and not settled else "")
        if not settled:
            continue
        _ensure_stock_record_smart(cid, pid)
        var before_import: float = stock[cid][pid].qty if _trace.active else 0.0
        if _trace.active:
            _trace.ledger.at_mid(self,cid,pid,"import_value",qty)
            _trace.finance.value_transfer(self, _trace, Finance.account("city_private", cid),
                Finance.account("external", "legacy"), "legacy_import", get_mid_price(cid, pid), [cid, pid, qty])
        _add_stock_inflow(cid, pid, float(qty))

        if _trace.active:
            _trace.imported(day,cid,pid,qty,stock[cid][pid].qty-before_import)
        if port_log:
            var cname := String(cities.get(cid, {}).get("name", cid))
            var pname := get_product_name(pid)
            _log("PortImport: %s %s +%d" % [cname, pname, qty])


# --- Legacy wrappers used by existing callers ---
func _port_level(cid: String) -> int:
    if city_ports.has(cid):
        return int((city_ports[cid] as Dictionary).get("port_level", 0))
    return 0


func _port_traffic(cid: String) -> float:
    if city_ports.has(cid):
        return max(0.0, float((city_ports[cid] as Dictionary).get("traffic_base", 0.0)))
    return 0.0


func _port_category(pid: String) -> String:
    return _port_category_for(pid)


func _cons_port_for(cid: String, pid: String) -> float:
    return _port_consume_bonus(cid, pid)


func _export_target_for(cid: String, pid: String) -> float:
    return max(0.0, _target_eff(cid, pid, 1.0) - 1.0)


func _target_eff_for(cid: String, pid: String, base_target: float) -> float:
    return _target_eff(cid, pid, base_target)


func _tick_water_logistics() -> void:
    if _is_purpose_stock_trial():
        return
    if not enable_ports or not enable_water_logistics:
        return
    if water_routes.is_empty():
        return

    var pids: Array = products.keys()
    pids.shuffle()

    for wr_any in water_routes:
        var wr: Dictionary = wr_any
        var a: String = String(wr.get("from", ""))
        var b: String = String(wr.get("to", ""))
        if a == "" or b == "":
            continue

        var cap_left: float = float(wr.get("capacity", 0.0))
        if cap_left <= 0.0:
            continue

        var keep_ratio: float = float(wr.get("keep_ratio", 1.0))
        var allowed_set: Dictionary = wr.get("allowed_set", {}) as Dictionary

        for pid_any in pids:
            if cap_left <= 0.0:
                break

            var pid: String = String(pid_any)
            var pcat: String = _port_category_for(pid)
            if not (allowed_set.has("*") or allowed_set.has(pcat)):
                continue

            if not stock.has(a) or not stock.has(b):
                continue

            # delta = qty - target_eff
            var qa := 0.0
            var ta := 1.0
            if (stock[a] as Dictionary).has(pid):
                qa = float(stock[a][pid].get("qty", 0.0))
                ta = _target_eff(a, pid, float(stock[a][pid].get("target", 1.0)))
            var qb := 0.0
            var tb := 1.0
            if (stock[b] as Dictionary).has(pid):
                qb = float(stock[b][pid].get("qty", 0.0))
                tb = _target_eff(b, pid, float(stock[b][pid].get("target", 1.0)))

            var da := qa - ta
            var db := qb - tb

            var src := ""
            var dst := ""
            var surplus := 0.0
            var deficit := 0.0

            if da > 0.0 and db < 0.0:
                src = a
                dst = b
                surplus = da
                deficit = -db
            elif db > 0.0 and da < 0.0:
                src = b
                dst = a
                surplus = db
                deficit = -da
            else:
                continue

            var ship: float = min(surplus, deficit)
            ship = min(ship, cap_left)
            if ship <= 0.0:
                continue

            var src_have: float = float(stock[src][pid].get("qty", 0.0))
            ship = min(ship, src_have)
            if ship <= 0.0:
                continue
            var requested := ship
            var unit_price := 0.0
            if Finance.uses_private_finance(finance_mode):
                unit_price = get_mid_price(src, pid)
            if finance_mode == "finite":
                if not is_finite(unit_price) or unit_price < 0.0 or not is_finite(keep_ratio) or keep_ratio < 0.0:
                    _finite_diagnostic("water", "execution", Finance.private_account(dst),
                        dst, pid, requested, 0, 0, unit_price, 0.0, wr.route_id, "invalid_price_or_loss")
                    continue
                ship = Finance.affordable_amount(Finance.available(self, Finance.private_account(dst)),
                    0.0, unit_price * keep_ratio, ship)
            var received: float = ship * keep_ratio
            var settled := ship > 0.0
            if settled and Finance.uses_private_finance(finance_mode):
                var movement := Finance.leg(Finance.private_account(dst), Finance.private_account(src),
                    received * unit_price, "water_goods")
                settled = _real_settle([movement], [src, pid, received, wr.route_id])
            if finance_mode == "finite":
                _finite_diagnostic("water", "execution", Finance.private_account(dst),
                    dst, pid, requested, ship, ship if settled else 0.0, unit_price * keep_ratio,
                    0.0, wr.route_id, "settlement_failed" if ship > 0.0 and not settled else "")
            if not settled:
                continue
            _ensure_stock_record_smart(src, pid)
            _ensure_stock_record_smart(dst, pid)

            if _trace.active:
                _trace.ledger.at_mid(self,src,pid,"water_dispatch_value",ship)
                _trace.ledger.at_mid(self,dst,pid,"water_received_value",ship * keep_ratio)
                _trace.finance.value_transfer(self, _trace, Finance.account("city_private", dst),
                    Finance.account("city_private", src), "water_goods", get_mid_price(src, pid),
                    [src, pid, ship * keep_ratio, wr.route_id])
            stock[src][pid]["qty"] = max(0.0, src_have - ship)
            stock[dst][pid]["qty"] = float(stock[dst][pid].get("qty", 0.0)) + received
            if _trace.active:
                _trace.shipment(day,wr.route_id,src,dst,pid,ship,received,keep_ratio)

            cap_left -= ship

            if port_log and ship >= 1.0:
                var sname := String(cities.get(src, {}).get("name", src))
                var dname := String(cities.get(dst, {}).get("name", dst))
                _log("WaterShip: %s -> %s %s %.1f (keep=%.2f)" % [sname, dname, get_product_name(pid), ship, keep_ratio])

        if _trace.active:
            var capacity: float = wr.capacity
            var status := "no_surplus_deficit_pair"
            if cap_left <= 0:
                status = "capacity_used"
            elif cap_left < capacity:
                status = "shipped"
            _trace.water(day,wr.route_id,capacity,cap_left,status)

func _init_reputation() -> void:
    # 0〜100に正規化
    rep_global = clamp(rep_global, 0.0, 100.0)

    if rep_by_province == null:
        rep_by_province = {}
    if rep_by_city == null:
        rep_by_city = {}

    for province_any in rep_by_province.keys():
        var province_id := String(province_any)
        rep_by_province[province_id] = clamp(
            float(rep_by_province.get(province_id, 0.0)),
            0.0,
            100.0
        )

    # 都市一覧からプロヴィンス名を拾って rep_by_province を初期化
    # 既に値が入っているキーはそのまま温存し、新しいプロヴィンスだけ 0.0 で追加する。
    for cid in cities.keys():
        var info: Dictionary = cities.get(cid, {})
        var prov := String(info.get("province", ""))
        if prov == "":
            continue
        if not rep_by_province.has(prov):
            rep_by_province[prov] = 0.0

func get_city_province_id(city_id: String) -> String:
    if city_id == "" or not cities.has(city_id):
        return ""
    var city_info: Dictionary = cities.get(city_id, {}) as Dictionary
    return String(city_info.get("province", ""))

func get_province_reputation(province: String) -> float:
    if province == "":
        return 0.0
    return float(rep_by_province.get(province, 0.0))

func change_province_reputation(province: String, delta: float, reason: String = "") -> float:
    if province == "" or is_zero_approx(delta):
        return 0.0

    if not rep_by_province.has(province):
        rep_by_province[province] = 0.0

    var previous_value: float = float(rep_by_province.get(province, 0.0))
    var current_value: float = clamp(previous_value + delta, 0.0, 100.0)
    var applied_delta: float = current_value - previous_value
    if is_zero_approx(applied_delta):
        return 0.0

    rep_by_province[province] = current_value
    reputation_changed.emit(province, previous_value, current_value, applied_delta, reason)
    world_updated.emit()
    return applied_delta


func build_graph() -> void:
    adj.clear()
    for cid in cities.keys():
        adj[cid] = []
    for r in routes:
        var a: String = String(r["from"])
        var b: String = String(r["to"])
        if not adj.has(a): adj[a] = []
        if not adj.has(b): adj[b] = []
        var la: Array = adj[a]; if not la.has(b): la.append(b)
        var lb: Array = adj[b]; if not lb.has(a): lb.append(a)

func _clear_price_reason_today() -> void:
    _price_reason_today.clear()
    _price_reason_last_day = day

func _clear_price_reason_day_end() -> void:
    _price_reason_day_end.clear()
    _price_reason_day_end_day = -1

func _ensure_price_reason_cell(city_id: String, pid: String) -> Dictionary:
    if not _price_reason_today.has(city_id):
        _price_reason_today[city_id] = {}
    var by_pid_val = _price_reason_today.get(city_id)
    var by_pid: Dictionary = by_pid_val if by_pid_val is Dictionary else {}
    if not by_pid.has(pid):
        by_pid[pid] = {}
    _price_reason_today[city_id] = by_pid
    var cell_val = by_pid.get(pid)
    if cell_val is Dictionary:
        return cell_val
    by_pid[pid] = {}
    return by_pid[pid]

func _price_reason_from_store(store: Dictionary, city_id: String, pid: String) -> Dictionary:
    if city_id == "" or pid == "":
        return {}
    if store.has(city_id):
        var by_pid_val = store.get(city_id)
        if by_pid_val is Dictionary:
            var by_pid: Dictionary = by_pid_val
            var cell_val = by_pid.get(pid)
            if cell_val is Dictionary:
                return (cell_val as Dictionary).duplicate(true)
    return {}

func _snapshot_price_reason_day_end() -> void:
    _price_reason_day_end = _price_reason_today.duplicate(true)
    _price_reason_day_end_day = day

func _record_price_reason(city_id: String, pid: String, payload: Dictionary) -> void:
    if _price_reason_last_day != day:
        _clear_price_reason_today()
    var cell: Dictionary = _ensure_price_reason_cell(city_id, pid)
    for key_any in payload.keys():
        var key: String = String(key_any)
        cell[key] = payload[key_any]

func debug_get_price_reason(city_id: String, pid: String) -> Dictionary:
    return _price_reason_from_store(_price_reason_today, city_id, pid)

func debug_get_price_reason_day_end(city_id: String, pid: String) -> Dictionary:
    return _price_reason_from_store(_price_reason_day_end, city_id, pid)

func debug_get_price_reason_day_end_day() -> int:
    return _price_reason_day_end_day

func update_prices() -> void:
    if _is_market_trial():
        return
    _clear_price_reason_today()
    for c_any in cities.keys():
        var c: String = String(c_any)
        for pid_any in products.keys():
            _update_price_for(c, String(pid_any))

func init_traders() -> void:
    if _is_market_trial():
        return
    _init_trader_fleet()
    _load_trader_fair_calendar()


func _init_trader_fleet() -> void:
    _carrier_search.reset()
    _carrier_efficiency.waits.clear()
    traders.clear()

    # --- Traits (unified params; behavior differs by role) ---
    var traits_profit: Dictionary = {"greedy": 0.8, "risk": 0.6, "explore": 0.25}
    var traits_logistics: Dictionary = {"greedy": 0.2, "risk": 0.3, "explore": 0.10}

    # --- Spawn plan (固定初期位置) ---
    var spawns: Array[Dictionary] = [
        {"id": "NPC01", "city": "RE0001", "role": "logistics"},
        {"id": "NPC02", "city": "RE0002", "role": "profit"},
        {"id": "NPC03", "city": "RE0009", "role": "logistics"},
        {"id": "NPC04", "city": "RE0010", "role": "profit"},
        {"id": "NPC05", "city": "RE0016", "role": "logistics"},
        {"id": "NPC06", "city": "RE0017", "role": "profit"},
        {"id": "NPC07", "city": "RE0020", "role": "logistics"},
        {"id": "NPC08", "city": "RE0023", "role": "logistics"},
        {"id": "NPC09", "city": "RE0012", "role": "logistics"},
    ]

    for s_any in spawns:
        var s: Dictionary = s_any
        var cid: String = String(s.get("city", "RE0001")).strip_edges()
        if cid == "" or not cities.has(cid):
            cid = "RE0001"

        var role: String = String(s.get("role", "profit")).strip_edges()
        if role == "":
            role = "profit"

        var traits: Dictionary = traits_profit
        if role == "logistics":
            traits = traits_logistics

        var prov: String = String(cities.get(cid, {}).get("province", ""))

        var t: Dictionary = {}
        t["id"] = String(s.get("id", "NPC??"))
        t["city"] = cid
        t["cash"] = 200.0
        t["cap"] = 30
        t["cargo"] = {}
        t["enroute"] = false
        t["dest"] = ""
        t["arrival_day"] = 0

        # role / province lock
        t["role"] = role
        t["home_province"] = prov
        var lock_by_province := true
        if role == "logistics" and logistics_unlock_cross_province:
            lock_by_province = false
        t["province_lock"] = lock_by_province

        # traits (kept for noise / thresholds)
        t["greedy"] = float(traits.get("greedy", 0.7))
        t["risk"] = float(traits.get("risk", 0.5))
        t["explore"] = float(traits.get("explore", 0.2))

        traders.append(t)


func _load_trader_fair_calendar() -> void:
    # Load fair calendar from CSV if present
    var cal_path := data_dir + "calendar_events.csv"
    if FileAccess.file_exists(cal_path):
        var cal_rows: Array[Dictionary] = _loader.load_csv_dicts(cal_path)
        fair_schedule = {}
        for r_any in cal_rows:
            var r: Dictionary = r_any
            var kind := String(r.get("type", r.get("kind", "")))
            if kind != "" and kind != "fair":
                continue
            var cid2 := String(r.get("city_id", ""))
            if cid2 == "":
                continue
            var start := int(_num(r.get("start_day", r.get("start", 0))))
            var duration := int(_num(r.get("duration", 1)))
            var fee := float(_num(r.get("fee", 0.0)))
            var boost := float(_num(r.get("crowd_factor", r.get("boost", 1.0))))
            if not fair_schedule.has(cid2):
                fair_schedule[cid2] = []
            (fair_schedule[cid2] as Array).append({"start": start, "duration": duration, "fee": fee, "boost": boost})

# -------- trading / travel --------
func _arrive_and_trade(t: Dictionary) -> void:
    if finance_mode == "finite":
        t.city = t.dest
        t.enroute = false
        _finite_npc_sale(t, "arrival")
        return
    if finance_mode == "accounting":
        _accounting_npc_arrival(t)
        return
    # 到着処理：売却のみ（仕入れは出発計画で行う）
    t["enroute"] = false
    t["city"] = t["dest"]

    for pid in (t["cargo"] as Dictionary).keys():
        var qty: float = float(t["cargo"][pid])
        if qty <= 0.0:
            continue
        _ensure_stock_record(String(t["city"]), String(pid))
        _add_stock_inflow(String(t["city"]), String(pid), float(qty))
        _update_price_for(String(t["city"]), String(pid))
        var gross: float = qty * get_bid_price(t["city"], pid)
        var tax: float = gross * get_trade_tax_rate(String(t["city"]))
        if _trace.active:
            _trace.sell(day,t,pid,qty,gross,tax)
        var revenue: float = gross - tax
        _market_finance(t, t.city, pid, qty, gross, tax)
        t["cargo"][pid] = 0
        _log("%s sold %s x%d @%.1f in %s (+%.1f, tax %.1f)" % [t["id"], pid, int(qty), get_bid_price(t["city"], pid), t["city"], revenue, tax])


# NPC sale pricing reads the market after inflow. Stage the touched city slices
# and defer telemetry until the entire cargo sale has settled.
func _accounting_npc_arrival(t: Dictionary) -> void:
    var dst: String = t.dest
    if not cities.has(dst):
        return
    var prior_reason_day := _price_reason_last_day
    var reasons_before := {}
    if prior_reason_day != day:
        reasons_before = _price_reason_today.duplicate()
    var tables := [stock, backlog, price, history, _shortage_ema, _price_reason_today]
    var previous := []
    for table in tables:
        previous.append(table.get(dst))
        table[dst] = table.get(dst, {}).duplicate(true)
    var legs := []
    var contexts := []
    var sales := []
    for pid in t.cargo:
        var qty: float = t.cargo[pid]
        if qty <= 0:
            continue
        _ensure_stock_record(dst, pid)
        var absorbed := _backlog_absorb_on_inflow(dst, pid, qty)
        stock[dst][pid].qty = float(stock[dst][pid].qty) + maxf(0.0, qty - absorbed)
        _update_price_for(dst, pid)
        var gross := qty * get_bid_price(dst, pid)
        var tax := gross * get_trade_tax_rate(dst)
        var sale_legs := _market_sale_legs(t, dst, gross, tax)
        legs.append_array(sale_legs)
        contexts.append_array([[dst, pid, qty], [dst, pid, qty]])
        sales.append([pid, qty, gross, tax, absorbed])
    if not Finance.settle(self, legs):
        for i in tables.size():
            if previous[i] == null:
                tables[i].erase(dst)
            else:
                tables[i][dst] = previous[i]
        if prior_reason_day != day:
            _price_reason_today.clear()
            _price_reason_today.merge(reasons_before)
        _price_reason_last_day = prior_reason_day
        return
    if _trace.active:
        _trace.finance.record(self, _trace, legs, [], [], contexts)
    t.city = dst
    t.enroute = false
    for sale in sales:
        var pid: String = sale[0]
        t.cargo[pid] = 0
        if _trace.active:
            _trace.ledger.product(dst, pid, "backlog_absorbed", sale[4])
            _trace.sell(day, t, pid, sale[1], sale[2], sale[3])
        _log("%s sold %s x%d @%.1f in %s (+%.1f, tax %.1f)" % [
            t.id, pid, int(sale[1]), sale[2] / sale[1], dst, sale[2] - sale[3], sale[3]])

# Finite sales use pre-inflow bids and share the buyer's opening funds across cargo.
func _finite_npc_sale(t: Dictionary, stage: String) -> void:
    var city: String = t.city
    var market := Finance.private_account(city)
    var remaining := Finance.available(self, market)
    var sales := []
    var observed := []
    var legs := []
    var contexts := []
    var ids: Array = t.cargo.keys()
    ids.sort()
    for pid in ids:
        var requested := int(t.cargo[pid])
        if requested <= 0 or not products.has(pid) or not price.has(city):
            continue
        var bid := get_bid_price(city, pid)
        if _has_land_transport():
            requested = mini(requested, _land.acceptance(self, city, pid))
            if not _land_can_receive(city, pid, requested):
                continue
        var qty := Finance.affordable_quantity(remaining, 0.0, bid, requested)
        var gross := qty * bid
        var tax := gross * get_trade_tax_rate(city)
        observed.append([pid, requested, qty, bid])
        if qty <= 0:
            continue
        remaining = maxf(0.0, remaining - gross)
        legs.append_array(_market_sale_legs(t, city, gross, tax))
        contexts.append_array([[city, pid, qty], [city, pid, qty]])
        sales.append([pid, qty, gross, tax])
    var matched := Finance.quote(self, legs)
    var settled: bool = matched.ok and _real_settle(legs, [], {}, false, false)
    if settled:
        if _trace.active:
            _trace.finance.record(self, _trace, legs, [], [], contexts)
        for sale in sales:
            var pid: String = sale[0]
            t.cargo[pid] -= sale[1]
            if not _has_land_transport():
                _ensure_stock_record(city, pid)
            else:
                _land.event("profit_sale", {"actor": t.id, "city": city, "product": pid, "qty": sale[1], "gross": sale[2], "tax": sale[3]})
            _add_stock_inflow(city, pid, float(sale[1]))
            _update_price_for(city, pid)
            if _trace.active:
                _trace.sell(day, t, pid, sale[1], sale[2], sale[3], t.cargo[pid], stage)
            _log("%s sold %s x%d in %s (+%.1f, tax %.1f)" % [
                t.id, pid, sale[1], city, sale[2] - sale[3], sale[3]])
    var cargo_left := _cargo_used(t)
    if cargo_left > 0 and not t.has("unsold_since"):
        t.unsold_since = day
    if cargo_left == 0:
        t.erase("unsold_since")
    if _trace.active:
        for row in observed:
            _finite_diagnostic("npc_sale", stage, market, city, row[0], row[1], row[2],
                row[2] if settled else 0, row[3], 0.0, t.id,
                "" if settled else matched.get("reason", "settlement_failed"))
        if cargo_left > 0:
            _trace.row("finance_npc_unsold_daily", [day,t.id,city,stage,cargo_left,
                day - int(t.get("unsold_since",day))])

func _plan_and_depart(t: Dictionary, plan: Dictionary) -> void:
    if plan.is_empty():
        return

    var city: String = String(t.get("city", ""))
    var dest: String = String(plan.get("dest", ""))
    var pid: String = String(plan.get("pid", ""))
    var qty: int = int(plan.get("qty", 0))

    if city == "" or dest == "" or pid == "" or qty <= 0:
        if _trace.active and plan.get("qty",0) > 0:
            _trace.reject(t,"execution","INVALID_PLAN")
        return
    if not adj.has(city) or not (dest in (adj[city] as Array)):
        if _trace.active:
            _trace.reject(t,"execution","NO_ROUTE")
        return

    if finance_mode == "finite" and (t.enroute or not products.has(pid)
            or not stock.get(city, {}).has(pid) or not t.has("cargo") or _cargo_used(t) > 0):
        return
    if not t.has("cargo"):
        t["cargo"] = {}

    var cash_now: float = float(t.get("cash", 0.0))

    if _has_land_transport():
        qty = mini(qty, _land.acceptance(self, dest, pid))
    # 在庫・容量側の上限
    _ensure_stock_record(city, pid)
    var avail: int = int(floor(float(stock[city][pid]["qty"])))
    var unit_size: int = int(products[pid].get("size", 1))
    var cap_free: int = max(0, int(t.get("cap", 0)) - _cargo_used(t))
    var max_by_cap: int = cap_free / max(1, unit_size)
    qty = max(0, min(qty, avail, max_by_cap))
    if qty <= 0:
        if _trace.active:
            _trace.reject(t,"execution","NO_SURPLUS" if avail <= 0 else "NO_CAPACITY")
        return

    var ask_price: float = get_ask_price(city, pid)
    var requested := qty
    var destination_bid := 0.0
    if finance_mode == "finite":
        destination_bid = get_bid_price(dest, pid)
        qty = Finance.affordable_quantity(Finance.available(self, Finance.private_account(dest)), 0.0, destination_bid, qty)
        if qty == 0:
            _finite_diagnostic("npc_departure", "execution", Finance.private_account(dest),
                dest, pid, requested, 0, 0, destination_bid, 0.0, t.id)
            return
    var destination_limit := qty

    # 候補数量で「購入＋移動コスト」を払えるか確認して調整
    var cap_used_after: int = _cargo_used(t) + qty * unit_size
    var edge_cost: Dictionary = _calc_edge_travel_cost(city, dest, cap_used_after)
    var travel_total: float = float(edge_cost.get("total", 0.0))

    var max_by_cash: int = int(floor((cash_now - travel_total) / max(1.0, ask_price)))
    qty = max(0, min(qty, max_by_cash))
    if qty <= 0:
        if _trace.active:
            _trace.reject(t,"execution","NO_CASH")
        return

    # 最終チェック（安全側にもう一度計算）
    cap_used_after = _cargo_used(t) + qty * unit_size
    edge_cost = _calc_edge_travel_cost(city, dest, cap_used_after)
    travel_total = float(edge_cost.get("total", 0.0))

    if cash_now < float(qty) * ask_price + travel_total:
        if _trace.active:
            _trace.reject(t,"execution","NO_CASH")
        return

    # 実際の取引
    var purchase_cost: float = float(qty) * ask_price
    if Finance.uses_private_finance(finance_mode):
        var payer := Finance.actor(t)
        var legs := [Finance.leg(payer, Finance.private_account(city), purchase_cost, "market_purchase")]
        legs.append_array(_travel_legs(payer, dest, edge_cost, "npc_travel"))
        if not _real_settle(legs, [city, pid, qty, dest]):
            return
    if finance_mode == "finite":
        _finite_diagnostic("npc_departure", "execution", Finance.private_account(dest),
            dest, pid, requested, destination_limit, qty, destination_bid, 0.0, t.id)
    stock[city][pid]["qty"] = float(stock[city][pid]["qty"]) - float(qty)
    if finance_mode == "legacy":
        _actor_boundary_payment(t, city, "market_purchase", purchase_cost, [city, pid, qty])
    t["cargo"][pid] = int(t["cargo"].get(pid, 0)) + qty
    _update_price_for(city, pid)

    var days_cost: int = int(edge_cost.get("days", _route_days(city, dest)))
    t["dest"] = dest
    t["arrival_day"] = day + days_cost
    t["enroute"] = true
    if _has_land_transport():
        t["departure_day"] = day
        t["purchase_unit_price"] = ask_price
        _land.event("profit_depart", {"actor": t.id, "src": city, "dst": dest, "product": pid,
            "qty": qty, "departure_day": day, "arrival_day": t.arrival_day, "ask": ask_price, "travel": edge_cost})


    # 旅費支払い＋到着都市へ反映
    if finance_mode == "legacy" and travel_total > 0.0:
        var travel_cash := maxf(0.0, float(t.cash) - travel_total)
        var writes := [[t, "cash", travel_cash, false]]
        var receiver := Finance.boundary(dest, "travel")
        if cities.has(dest):
            receiver = Finance.public_account(dest)
            writes.append(Finance.write(cities[dest], "funds", travel_total, true))
        _settle(writes, [Finance.leg(Finance.actor(t), receiver, travel_total, "npc_travel")], [city, pid, qty, dest])

    if _trace.active:
        if Finance.uses_private_finance(finance_mode):
            edge_cost["public_total"] = edge_cost.tax + edge_cost.toll
        _trace.depart(day,t,plan,qty,purchase_cost,edge_cost)
    _log("%s depart %s -> %s carrying %s x%d (profit≈%.1f)" % [
        t.get("id", "?"),
        city,
        dest,
        pid,
        qty,
        float(plan.get("profit", 0.0))
    ])


# Commissioned carriers move goods already owned by their client.
func _carrier_route_allowed(t: Dictionary, src: String, dst: String) -> bool:
    if not dst in adj.get(src, []):
        return false
    var home: String = t.get("home_province", "")
    return not t.get("province_lock", false) or home.is_empty() or cities[dst].province == home

func _incoming_cargo() -> Dictionary:
    var incoming := {}
    for other in traders:
        if not other.enroute:
            continue
        var destination: String = other.dest
        var movement: Dictionary = other.get("carrier_job", {})
        if movement.has("hub"):
            destination = movement.jobs[0].destination_city
        if not incoming.has(destination):
            incoming[destination] = {}
        var scheduled: Dictionary = incoming[destination]
        for pid in other.cargo:
            scheduled[pid] = scheduled.get(pid, 0) + int(other.cargo[pid])
    for e in _warehouse.book.entries.values():
        if e.kind == "relay":
            if not incoming.has(e.job.destination_city):
                incoming[e.job.destination_city] = {}
            var scheduled: Dictionary = incoming[e.job.destination_city]
            scheduled[e.pid] = scheduled.get(e.pid,0) + e.qty
    return incoming

func _classified_incoming_cargo() -> Dictionary:
    var incoming := {}
    for actor in traders:
        if not actor.enroute:
            continue
        var job: Dictionary = actor.get("carrier_job", {})
        var destination: String = actor.dest
        var movement: Dictionary = actor.get("carrier_job", {})
        if movement.has("hub"):
            destination = movement.jobs[0].destination_city
        if not incoming.has(destination):
            incoming[destination] = {}
        var scheduled: Dictionary = incoming[destination]
        var mixed_confirmed := {}
        if job.get("movement_kind") == "mixed":
            for item in job.jobs:
                mixed_confirmed[item.product_id] = item.quantity
        for pid in actor.cargo:
            var qty := int(actor.cargo[pid])
            if qty <= 0:
                continue
            var confirmed := mini(qty, mixed_confirmed.get(pid, 0))
            if job.get("movement_kind") == "commission" and job.get("destination_city") == actor.dest and job.get("product_id") == pid:
                confirmed = clampi(int(job.get("quantity", 0)), 0, qty)
            if not scheduled.has(pid):
                scheduled[pid] = {"confirmed":0, "provisional":0}
            scheduled[pid].confirmed += confirmed
            scheduled[pid].provisional += qty - confirmed
    for e in _warehouse.book.entries.values():
        if e.kind != "relay":
            continue
        var dest: String = e.job.destination_city
        if not incoming.has(dest):
            incoming[dest] = {}
        if not incoming[dest].has(e.pid):
            incoming[dest][e.pid] = {"confirmed":0,"provisional":0}
        incoming[dest][e.pid].confirmed += e.qty
    if _land != null and _land.comparison != null and _land.comparison.reorders():
        for arrival in _land.arrivals(self):
            LandTrial.Comparison.add_arrival(incoming, arrival)
    if _player_contracts != null:
        _player_contracts.include_reservations(incoming, _land.comparison != null and _land.comparison.reorders())
    return incoming

func _commission_incoming() -> Dictionary:
    if order_mode in OrderSystem.DISPATCH_MODES or logistics_demand_mode == "demand_v1":
        return _classified_incoming_cargo()
    return _incoming_cargo()

func _city_industry_demand(cid: String) -> Dictionary:
    return _demand.industry_totals(industries_by_city.get(cid, []), enable_industries, industry_level_bonus)

func _planning_industry_demand(cid: String) -> Dictionary:
    if not _reuse_logistics_industry:
        return _city_industry_demand(cid)
    if not _logistics_industry_by_city.has(cid):
        _logistics_industry_by_city[cid] = _city_industry_demand(cid)
    return _logistics_industry_by_city[cid]

func _logistics_living_average(cid: String, pid: String, registered: bool) -> float:
    if not registered and not _uses_household_model():
        return 0.0
    return _average_household(cid, pid)

func _logistics_base_supply(cid: String, pid: String, base_production: float, month: int) -> float:
    if base_production <= 0.0:
        return 0.0
    var daily := maxf(0.0, base_production * _prod_month_multiplier(pid, month))
    var schedule: Dictionary = _supply_sched.get(cid, {}).get(pid, {})
    var gap := maxi(1, int(schedule.get("cool", supply_cooldown_days)))
    if supply_use_poisson:
        gap *= 2
    # Estimate ongoing market supply from production, limited by batch throughput.
    return minf(daily, maxf(0.0, supply_max_batch) / float(gap))

func _logistics_projection(cid: String, pid: String, industry: Dictionary, month: int) -> Dictionary:
    if _has_land_transport() and _land.forecast.has(cid):
        return _land.forecast[cid].get(pid, {})
    var market: Dictionary = stock.get(cid, {}).get(pid, {})
    var living := _logistics_living_average(cid, pid, not market.is_empty())
    var raw_input: float = industry.get("max_input", 0.0)
    var base_supply := _logistics_base_supply(cid, pid, market.get("prod", 0.0), month)
    var workshop_supply: float = industry.get("output_forecast", 0.0)
    var market_target := 0.0
    if not market.is_empty():
        market_target = _target_eff(cid, pid, market.target)
    var result := _demand.logistics_targets(living, raw_input, base_supply + workshop_supply,
        logistics_demand_days, market_target, logistics_target_fill_ratio, commission_source_keep_ratio)
    result.merge({"registered":not market.is_empty(), "household_daily_average":living,
        "industry_max_input":raw_input, "base_supply_forecast":base_supply,
        "workshop_supply_forecast":workshop_supply, "market_target":market_target})
    return result

# Prospective demand is available for any known city/product pair, including unregistered markets.
# Today's actual household use becomes available after consumption, until the next simulated day/load.
func get_logistics_demand(cid: String, pid: String) -> Dictionary:
    if not cities.has(cid) or not products.has(pid):
        return {}
    if _land != null and _land.comparison != null and _land.forecast.has(cid):
        return _land.basis(self, cid, pid, _classified_incoming_cargo())
    var by_product := _city_industry_demand(cid)
    var incoming := _classified_incoming_cargo()
    return _logistics_demand_snapshot(cid, pid, by_product.get(pid, {}),
        incoming.get(cid, {}).get(pid, {}), int(get_calendar().month))

func _logistics_demand_snapshot(cid: String, pid: String, industry: Dictionary,
        arrivals: Dictionary, month: int) -> Dictionary:
    var result := _logistics_projection(cid, pid, industry, month)
    var market: Dictionary = stock.get(cid, {}).get(pid, {})
    var stock_qty: float = market.get("qty", 0.0)
    var confirmed: int = arrivals.get("confirmed", 0)
    var provisional: int = arrivals.get("provisional", 0)
    var observed: Dictionary = {}
    if _household_observation_day == day:
        observed = _household_observations.get(cid, {}).get(pid, {})
    var actual_input: float = industry.get("actual_input", 0.0)
    var today: float = observed.get("today", 0.0)
    if observed.is_empty():
        today = _household_today(cid, pid, result.household_daily_average)
    result.merge({
        "household_today":today,
        "household_consumed":observed.get("consumed", 0.0),
        "household_observed":not observed.is_empty(),
        "deferred_balance":backlog.get(cid, {}).get(pid, 0.0),
        "industry_actual_input":actual_input,
        "industry_unmet":maxf(0.0, result.industry_max_input - actual_input),
        "workshop_max_output":industry.get("max_output", 0.0),
        "workshop_actual_output":industry.get("actual_output", 0.0),
        "base_production_today":maxf(0.0, float(market.get("prod", 0.0)) * _prod_month_multiplier(pid, month)),
        "household_requirement":_demand.horizon_quantity(result.household_daily_average, logistics_demand_days),
        "industry_requirement":_demand.horizon_quantity(result.industry_max_input, logistics_demand_days),
        "supply_forecast":_demand.horizon_quantity(result.base_supply_forecast + result.workshop_supply_forecast, logistics_demand_days),
        "stock":stock_qty, "incoming_confirmed":confirmed, "incoming_provisional":provisional,
        "incoming_total":confirmed + provisional,
        "additional_need":maxf(0.0, result.replenishment_target - stock_qty - confirmed - provisional),
        "exportable_surplus":maxf(0.0, stock_qty - result.source_protection_target)
    })
    return result

func _commission_reject(t: Dictionary, stage: String, reason: String, src: String) -> Dictionary:
    if _has_land_transport():
        _land.reject(reason, {"actor": t.id, "src": src, "stage": stage})
    if _trace.active:
        _trace.reject(t, stage, reason)
        if reason == "NO_COMMISSION_FUNDS":
            _trace.flow(src, "funds_rejections", 1)
            if stage == "commission":
                _trace.flag(t, "funds_limited", true)
    return {}

func _commission_offer(t: Dictionary, src: String, dst: String, pid: String, incoming: Dictionary, free: int, empty_days: int, stage: String, limit: int = 2147483647, selected_origin: String = "") -> Dictionary:
    if _has_land_transport():
        if not stock[src].has(pid) or t.cargo.get(pid, 0) != 0:
            return _commission_reject(t, stage, "NO_SOURCE_OR_CONFLICT", src)
        var source: Dictionary = _land.basis(self, src, pid, incoming)
        var destination: Dictionary = _land.basis(self, dst, pid, incoming)
        var size := maxi(1, int(products[pid].size))
        var days := maxi(1, _route_days(src, dst))
        var qty: int = mini(limit, mini(floori(float(free) / size), mini(source.sell_floor, int(destination.get("buy_qty", destination.buy_floor)))))
        if qty < 1:
            return _commission_reject(t, stage, "NO_INTEGER_SURPLUS_OR_NEED", src)
        if dst in adj.get(src, []) and _land.cost == "paid_v1":
            while qty > 0 and _calc_edge_travel_cost(src, dst, qty * size).total > t.cash:
                qty -= 1
            if qty == 0:
                return _commission_reject(t, stage, "CARRIER_TRAVEL_FUNDS", src)
        var urgency: float = destination.additional_need / destination.replenishment_target
        if stage == "mixed_physical":
            return {"quantity": qty, "days": days, "size": size, "urgency": urgency}
        return _dual_offer(t, src, dst, pid, qty, days, size, urgency, empty_days, stage, selected_origin)
    if not stock[src].has(pid):
        return _commission_reject(t, stage, "NO_SOURCE_RECORD", src)
    if not stock[dst].has(pid):
        return _commission_reject(t, stage, "NO_DEST_RECORD", src)
    var purchase := order_mode == "purchase_v1"
    var dual := order_mode in ["dual_v1", "mixed_v1"]
    var order := {}
    if purchase:
        order = _orders.open_order(dst, pid, "buy")
        if t.cargo.get(pid, 0) != 0:
            return _commission_reject(t, stage, "ORDER_CARGO_CONFLICT", src)
        if order.is_empty() and not _trace.active:
            return {}
    if dual and t.cargo.get(pid, 0) != 0:
        return _commission_reject(t, stage, "ORDER_CARGO_CONFLICT", src)
    var origin: Dictionary = stock[src][pid]
    var market: Dictionary = stock[dst][pid]
    var surplus: float
    var goal: float
    var need: float
    if purchase or dual or logistics_demand_mode == "demand_v1":
        var month: int = get_calendar().month
        var source := _logistics_projection(src, pid, _planning_industry_demand(src).get(pid, {}), month)
        surplus = origin.qty - source.source_protection_target
        if surplus <= 0:
            return _commission_reject(t, stage, "NO_SURPLUS", src)
        var destination := _logistics_projection(dst, pid, _planning_industry_demand(dst).get(pid, {}), month)
        var arrivals: Dictionary = incoming.get(dst, {}).get(pid, {})
        goal = destination.replenishment_target
        need = goal - market.qty - arrivals.get("confirmed", 0) - arrivals.get("provisional", 0)
    else:
        surplus = origin.qty - _target_eff(src, pid, origin.target) * commission_source_keep_ratio
        if surplus <= 0:
            return _commission_reject(t, stage, "NO_SURPLUS", src)
        goal = _target_eff(dst, pid, market.target) * logistics_target_fill_ratio
        need = goal - market.qty - incoming.get(dst, {}).get(pid, 0)
    if need <= 0:
        return _commission_reject(t, stage, "NO_DEMAND", src)
    var size := maxi(1, int(products[pid].size))
    var capacity := floori(float(free) / size)
    if capacity < 1:
        return _commission_reject(t, stage, "NO_CAPACITY", src)
    var qty := mini(limit, mini(capacity, floori(minf(surplus, need))))
    if qty < 1:
        return _commission_reject(t, stage, "LOT_TOO_SMALL", src)
    if dual:
        var route_days := maxi(1, _route_days(src, dst))
        var urgency := clampf(need / maxf(goal, 0.000001), 0, 1)
        if stage == "mixed_physical":
            return {"quantity":qty, "days":route_days, "size":size, "urgency":urgency}
        return _dual_offer(t, src, dst, pid, qty, route_days, size, urgency, empty_days, stage, selected_origin)
    if purchase:
        var open_qty: int = order.get("open_qty", 0)
        if _trace.active and stage != "commission_execution" and qty > open_qty:
            _trace.purchase_gap(day, src, dst, pid, floori(need), order, qty)
        if open_qty == 0:
            return _commission_reject(t, stage, "NO_OPEN_PURCHASE_ORDER", src)
        qty = mini(qty, open_qty)
    var days := maxi(1, _route_days(src, dst))
    var unit_reward := logistics_reward_per_cap_day * size * days
    if finance_mode == "legacy":
        var available: float = cities[src].funds - logistics_reward_base
        if available < 0 or (unit_reward > 0 and available < unit_reward):
            return _commission_reject(t, stage, "NO_COMMISSION_FUNDS", src)
        if unit_reward > 0 and qty * unit_reward > available:
            qty = floori(available / unit_reward)
    var requested := qty
    var unit_price := 0.0
    if finance_mode == "finite":
        var payer := Finance.private_account(dst)
        unit_price = get_mid_price(src, pid)
        qty = Finance.affordable_quantity(Finance.available(self, payer), logistics_reward_base, unit_price + unit_reward, qty)
        if stage != "commission_execution" or qty == 0:
            _finite_diagnostic("commission", stage, payer, dst, pid, requested, qty, 0,
                unit_price + unit_reward, logistics_reward_base, t.id)
        if qty == 0:
            return _commission_reject(t, stage, "NO_COMMISSION_FUNDS", src)
    if _trace.active:
        _trace.commission_candidate(t.id, stage, pid, qty, qty * size)
    var score := clampf(need / maxf(goal, 0.000001), 0, 1) * qty / (days + empty_days)
    var result := {"source_city":src, "destination_city":dst, "product_id":pid, "quantity":qty,
        "days":days, "reward":logistics_reward_base + qty * unit_reward, "score":score}
    if finance_mode == "finite":
        result.merge({"requested_qty":requested, "quoted_goods_price":unit_price,
            "unit_reward":unit_reward})
    if purchase:
        result.buy_order_id = order.order_id
        result.order_created_day = order.created_day
    return result

func _dual_offer(t: Dictionary, src: String, dst: String, pid: String, physical: int,
        days: int, size: int, urgency: float, empty_days: int, stage: String, selected_origin: String, budget: Dictionary = {}) -> Dictionary:
    var buy := _orders.open_order(dst, pid, "buy")
    var sell := _orders.open_order(src, pid, "sell")
    var price_per_unit := get_mid_price(src, pid)
    var reward_per_unit := logistics_reward_per_cap_day * size * days
    var fixed := logistics_reward_base
    if not is_finite(price_per_unit) or price_per_unit < 0.0 or not is_finite(reward_per_unit) or reward_per_unit < 0.0 or not is_finite(fixed) or fixed < 0.0:
        return _commission_reject(t, stage, "ORDER_INVALID_PRICE", src)
    var buyer := Finance.private_account(dst)
    var seller := Finance.private_account(src)
    var buy_limit := mini(physical, buy.get("open_qty", 0))
    var sale_limit := mini(physical, sell.get("open_qty", 0))
    if selected_origin == "purchase":
        sale_limit = 0
    elif selected_origin == "sale":
        buy_limit = 0

    var purchase_qty := buy_limit
    var sale_qty := sale_limit
    var buy_total_limited := false
    var buyer_goods_limited := false
    var seller_reward_limited := false
    if finance_mode == "finite":
        var buyer_cash: float = Finance.available(self, buyer) if budget.is_empty() else budget[dst]
        purchase_qty = Finance.affordable_quantity(buyer_cash, fixed, price_per_unit + reward_per_unit, buy_limit)
        var goods_qty := Finance.affordable_quantity(buyer_cash, 0.0, price_per_unit, sale_limit)
        var seller_cash: float = Finance.available(self, seller) if budget.is_empty() else budget[src]
        var reward_qty := Finance.affordable_quantity(seller_cash, fixed, reward_per_unit, sale_limit)
        sale_qty = mini(goods_qty, reward_qty)
        buy_total_limited = purchase_qty < buy_limit
        buyer_goods_limited = goods_qty < sale_limit
        seller_reward_limited = reward_qty < sale_limit
    var sale_margin_rejected := sale_qty > 0 and price_per_unit * sale_qty <= fixed + reward_per_unit * sale_qty
    if sale_margin_rejected:
        sale_qty = 0

    # For this exact lane the common score factor is positive, so quantity
    # orders the scores. Other lanes retain the existing score/scan order.
    var use_sale := sale_qty > purchase_qty
    var decision := "quantity"
    if purchase_qty == sale_qty and purchase_qty > 0:
        var reward := fixed + reward_per_unit * sale_qty
        var buy_room := (float(budget.get(dst, city_private[dst])) - price_per_unit * purchase_qty - reward) / maxi(1, cities[dst].rank)
        var sell_room := (float(budget.get(src, city_private[src])) - reward) / maxi(1, cities[src].rank)
        use_sale = sell_room > buy_room
        decision = "purchase_tie" if sell_room == buy_room else "headroom"

    var qty := sale_qty if use_sale else purchase_qty
    var order_origin := "sale" if use_sale else "purchase"
    if _trace.active and stage in ["commission", "empty_search"]:
        _trace.dual_candidate(day, t.id, src, dst, pid, stage, [purchase_qty, sale_qty,
            order_origin if qty > 0 else "", decision, int(buy_total_limited), int(buyer_goods_limited),
            int(seller_reward_limited), int(sale_margin_rejected)])
    if qty == 0:
        return _commission_reject(t, stage, "NO_OPEN_ORDER_OFFER", src)
    if _trace.active and not stage.begins_with("mixed"):
        _trace.commission_candidate(t.id, stage, pid, qty, qty * size)
    var order := sell if use_sale else buy
    return {"source_city":src, "destination_city":dst, "product_id":pid, "quantity":qty,
        "days":days, "reward":fixed + qty * reward_per_unit, "score":urgency * qty / (days + empty_days),
        "order_origin":order_origin, "order_created_day":order.created_day,
        "origin_order_id":order.order_id, "quoted_goods_price":price_per_unit}

func _best_commission(t: Dictionary, src: String, incoming: Dictionary, empty_days: int,
        empty_cost: float = 0.0, waiting_days: int = 0) -> Dictionary:
    if order_mode == "mixed_v1":
        return MixedTransport.best(self, t, src, incoming, empty_days, empty_cost, waiting_days)
    var best := {}
    var stage := "commission" if empty_days == 0 else "empty_search"
    var free := int(t.cap) - _cargo_used(t)
    for dst in adj.get(src, []):
        if not _carrier_route_allowed(t, src, dst):
            _commission_reject(t, stage, "PROVINCE_LOCK", src)
            continue
        for pid in products:
            var offer := _commission_offer(t, src, dst, pid, incoming, free, empty_days, stage)
            if not offer.is_empty() and offer.score > best.get("score", -1):
                best = offer
    return best

func _start_carrier_leg(t: Dictionary, job: Dictionary) -> void:
    if carrier_efficiency_mode in CarrierEfficiency.WAIT_MODES:
        _carrier_efficiency.clear(self,t,"departure")
    job.departure_day = day
    job.arrival_day = day + int(job.days)
    t.carrier_job = job
    t.dest = job.destination_city
    t.arrival_day = job.arrival_day
    t.enroute = true
    if _has_land_transport():
        _land.event("carrier_depart", {"actor": t.id, "movement": job})
    if _trace.active and job.movement_kind != "mixed":
        _trace.carrier_depart(t, job, _calc_edge_travel_cost(job.source_city, t.dest, _cargo_used(t)))

func _dispatch_commission(t: Dictionary, plan: Dictionary) -> bool:
    if order_mode == "mixed_v1":
        return MixedTransport.dispatch(self, t, plan)
    var src: String = t.city
    var dst: String = plan.destination_city
    if t.enroute or t.has("carrier_job") or src != plan.source_city or not _carrier_route_allowed(t, src, dst):
        return false
    var selected_origin: String = plan.get("order_origin", "")
    if order_mode == "dual_v1":
        if selected_origin not in ["purchase", "sale"]:
            return false
    elif not selected_origin.is_empty():
        return false
    var job := _commission_offer(t, src, dst, plan.product_id, _commission_incoming(),
        int(t.cap) - _cargo_used(t), 0, "commission_execution", plan.quantity, selected_origin)
    if job.is_empty():
        return false
    var buy := {}
    var sell := {}
    if order_mode in OrderSystem.DISPATCH_MODES:
        var id_field := "origin_order_id" if order_mode == "dual_v1" else "buy_order_id"
        if job[id_field] != plan.get(id_field) or _next_order_job_id >= 9007199254740991:
            return false
        buy = _orders.open_order(dst, job.product_id, "buy")
        sell = _orders.open_order(src, job.product_id, "sell")
        job.job_id = _next_order_job_id
        job.order_origin = job.get("order_origin", "purchase")
        job.erase("origin_order_id")
        job.accepted_day = day
        job.goods_payer = Finance.private_account(dst)
        job.reward_payer = Finance.private_account(src if job.order_origin == "sale" else dst)
        if not buy.is_empty():
            job.buy_order_id = buy.order_id
        if not sell.is_empty():
            job.sell_order_id = sell.order_id
    job.movement_kind = "commission"
    job.commissioner_type = "city"
    job.commissioner_id = src
    job.departure_day = day
    job.reserved_reward = job.reward
    job.planned_qty = plan.quantity
    job.capacity_used = job.quantity * maxi(1, int(products[job.product_id].size))
    var cash_before: float = t.cash
    var escrow := Finance.escrow(t, job)
    if Finance.uses_private_finance(finance_mode):
        var reserved_ok := _reserve_commercial_delivery(t, job)
        if finance_mode == "finite" and order_mode != "dual_v1":
            _finite_diagnostic("commission", "commission_execution", Finance.private_account(dst),
                dst, job.product_id, job.requested_qty, job.quantity, job.quantity if reserved_ok else 0,
                job.quoted_goods_price + job.unit_reward, logistics_reward_base, t.id,
                "" if reserved_ok else "settlement_failed")
            for field in ["requested_qty", "quoted_goods_price", "unit_reward"]:
                job.erase(field)
        if order_mode == "dual_v1":
            job.erase("quoted_goods_price")
        if not reserved_ok:
            if job.has("job_id") and _trace.active:
                _trace.purchase_event(self, t, job, "reserve_failed", buy.get("open_qty", 0), buy.get("open_qty", 0), 0, 0.0, null, sell.get("open_qty", 0))
            return false
    else:
        var shift := []
        if _trace.active:
            shift = Finance.leg(Finance.private_account(dst), Finance.public_account(src),
                job.reward, "commission_payer_shift")
        if not _settle([Finance.write(cities[src], "funds", -job.reward)],
                [Finance.leg(Finance.public_account(src), escrow, job.reward, "commission_reserve")],
                [src, job.product_id, job.quantity, escrow[1]], shift, escrow):
            return false
    if _trace.active:
        _trace.ledger.at_mid(self,src,job.product_id,"commission_dispatch_value",job.quantity)
        if finance_mode == "legacy":
            _trace.finance.commission_start(self, escrow, job)
    stock[src][job.product_id].qty -= job.quantity
    t.cargo[job.product_id] = int(t.cargo.get(job.product_id, 0)) + int(job.quantity)
    var sell_assigned := 0
    var buy_assigned := 0
    if job.has("job_id"):
        buy_assigned = _orders.allocate(dst, job.product_id, "buy", job.quantity)
        sell_assigned = _orders.allocate(src, job.product_id, "sell", job.quantity)
        if _has_land_transport():
            _land.record_allocation(job, buy_assigned, sell_assigned)
        _next_order_job_id += 1
    _start_carrier_leg(t, job)
    _record_carrier_travel(t, job, cash_before)
    _update_price_for(src, job.product_id)
    if job.has("job_id") and _trace.active:
        var buy_before: int = buy.get("open_qty", 0)
        _trace.purchase_event(self, t, job, "accepted", buy_before, buy_before - buy_assigned,
            sell_assigned, 0.0, null, sell.get("open_qty", 0))
    return true

func _reserve_commercial_delivery(t: Dictionary, job: Dictionary) -> bool:
    job.settlement_model = Finance.COMMERCIAL
    job.payer_type = "city_private"
    job.payer_id = job.destination_city
    job.commissioner_type = job.payer_type
    var reward_payer: Array = job.get("reward_payer", Finance.private_account(job.payer_id))
    job.commissioner_id = reward_payer[1]
    job.goods_unit_price = job.get("quoted_goods_price", get_mid_price(job.source_city, job.product_id))
    job.goods_amount = job.goods_unit_price * job.quantity
    job.reserved_goods = 0.0
    job.reserved_reward = 0.0
    if job.goods_unit_price < 0.0 or job.reward < 0.0:
        return false
    var payer := Finance.private_account(job.payer_id)
    var goods := Finance.commercial_escrow(t, job, "goods")
    var reward := Finance.commercial_escrow(t, job, "reward")
    var legs := [Finance.leg(payer, goods, job.goods_amount, "commission_goods_reserve"),
        Finance.leg(reward_payer, reward, job.reward, "commission_reward_reserve")]
    if not _prepare_carrier_travel(t, job, _cargo_used(t) + job.capacity_used, legs):
        return false
    if not _real_settle(legs, [job.source_city, job.product_id, job.quantity, goods[1]],
            {"npc_id":t.id, "job":job}):
        return false
    return true

func _prepare_carrier_travel(t: Dictionary, job: Dictionary, used: int, legs: Array) -> bool:
    if not _has_land_transport() and effective_npc_recirculation_mode() == "off":
        return true
    var dst: String = job.destination_city
    var edge: Dictionary = job.travel_cost if job.has("travel_cost") else _calc_edge_travel_cost(job.source_city, dst, used)
    if _has_land_transport() and _land.cost == "paid_v1" and t.cash < edge.total:
        _land.reject("CARRIER_TRAVEL_FUNDS")
        return false
    var payment := NpcRecirculation.travel_payment(t,
        _travel_legs(Finance.actor(t), dst, edge, "carrier_travel"), edge.total)
    if payment.is_empty():
        return false
    legs.append_array(payment.legs)
    payment.erase("legs")
    job["recirculation_travel"] = payment
    return true

func _record_carrier_travel(t: Dictionary, job: Dictionary, cash_before: float) -> void:
    if _trace.active and job.has("recirculation_travel"):
        _trace.npc_recirculation_payment(day, t, job.destination_city, job.movement_kind,
            "%s@%d" % [t.id, job.departure_day], job.recirculation_travel, cash_before)

func _depart_empty_carrier(t: Dictionary, job: Dictionary) -> bool:
    if t.enroute or t.has("carrier_job"):
        return false
    var cash_before: float = t.cash
    var legs := []
    if not _prepare_carrier_travel(t, job, _cargo_used(t), legs):
        return false
    if not legs.is_empty() and not _real_settle(legs, [job.destination_city, "", 0, "%s@%d" % [t.id, day]]):
        return false
    _start_carrier_leg(t, job)
    _record_carrier_travel(t, job, cash_before)
    return true

func _plan_carrier_day(t: Dictionary, allow_empty: bool) -> void:
    if relay_mode == "relay_v2" and _cargo_used(t) == 0:
        _plan_recovering_carrier(t,allow_empty)
        return
    if relay_mode == "relay_v1" and _cargo_used(t) == 0:
        for entry in RelayTransport.waiting(self,t,false):
            if warehouse_handoff(entry.payer,Finance.actor(t),entry.id):
                return
            RelayTransport.record_wait(self,entry,_warehouse.rejection)
    var incoming := _commission_incoming()
    var offer := _best_commission(t, t.city, incoming, 0)
    if offer.is_empty() and relay_mode == "relay_v1":
        offer = RelayTransport.best(self, t, incoming)
    var loaded := not offer.is_empty() and _dispatch_commission(t, offer)
    if _trace.active:
        _trace.carrier_decision(t, day, loaded)
    if loaded or not allow_empty or not logistics_allow_empty_move or _cargo_used(t) > 0:
        return
    var occupied := {}
    for other in traders:
        if other.enroute and other.get("carrier_job", {}).get("movement_kind", "") == "empty":
            occupied[other.dest] = true
    if relay_mode == "relay_v1":
        for entry in RelayTransport.waiting(self,t,true):
            if occupied.has(entry.city):
                continue
            if _depart_empty_carrier(t,{"movement_kind":"empty","source_city":t.city,"destination_city":entry.city,"days":_route_days(t.city,entry.city),"score":1}):
                return
            RelayTransport.record_wait(self,entry,"reposition_failed")
    var best := {}
    for next in adj.get(t.city, []):
        if occupied.has(next) or not _carrier_route_allowed(t, t.city, next):
            continue
        var days := maxi(1, _route_days(t.city, next))
        var opportunity := _best_commission(t, next, incoming, days)
        if not opportunity.is_empty() and opportunity.score > best.get("score", -1):
            best = {"movement_kind":"empty", "source_city":t.city, "destination_city":next,
                "days":days, "score":opportunity.score}
    if not best.is_empty():
        _depart_empty_carrier(t, best)

func _plan_recovering_carrier(t: Dictionary, allow_empty: bool) -> void:
    if _relay_recovery.pickup(self,t):
        return
    var can_reposition := allow_empty and logistics_allow_empty_move
    var occupied := {}
    if can_reposition:
        for other in traders:
            if other.enroute and other.get("carrier_job",{}).get("movement_kind","") == "empty":
                occupied[other.dest] = true
    var assigned := _relay_recovery.assignment(self,t)
    if not assigned.is_empty():
        # Preserve the assignment over the ordinary empty-arrival cooldown.
        if not can_reposition:
            return
        if _relay_recovery.send(self,t,occupied,false,true):
            return
        _relay_recovery.clear(self,assigned,"no_departure")
    if can_reposition and _relay_recovery.send(self,t,occupied,true,false):
        return
    var incoming := _commission_incoming()
    var direct := _best_commission(t,t.city,incoming,0)
    var hold := false
    if carrier_efficiency_mode in CarrierEfficiency.WAIT_MODES:
        hold = _carrier_efficiency.decision(self,t,direct) == "hold"
        if hold and direct.has("guarded_alternative"):
            direct = direct.guarded_alternative
            hold = false
            _carrier_efficiency.event(self,t,"guarded_alternative",direct)
    if not hold and not direct.is_empty() and _dispatch_commission(t,direct):
        _relay_recovery.direct_selected(self,t)
        if _trace.active:
            _trace.carrier_decision(t,day,true)
        return
    if can_reposition and _relay_recovery.send(self,t,occupied,false,false):
        return
    if hold:
        _carrier_efficiency.hold(self,t,direct)
        _carrier_search.clear_intent(self,t,"consolidation_wait")
        if _trace.active:
            _trace.flag(t,"decision","consolidation_wait")
        return
    var relay := RelayTransport.best(self,t,incoming)
    var loaded := not relay.is_empty() and _dispatch_commission(t,relay)
    if _trace.active:
        _trace.carrier_decision(t,day,loaded)
    if loaded or not can_reposition:
        return
    if carrier_search_mode != "off":
        _carrier_search.search(self,t,incoming)
        return
    var best := {}
    for next in adj.get(t.city,[]):
        if occupied.has(next) or not _carrier_route_allowed(t,t.city,next):
            continue
        var days := maxi(1,_route_days(t.city,next))
        var cost := 0.0
        if carrier_efficiency_mode in CarrierEfficiency.PROFIT_MODES:
            cost = _calc_edge_travel_cost(t.city,next,0).total
        var opportunity := _best_commission(t,next,incoming,days,cost)
        if not opportunity.is_empty() and opportunity.score > best.get("score",-1):
            best = {"movement_kind":"empty","source_city":t.city,"destination_city":next,"days":days,"score":opportunity.score}
    if not best.is_empty():
        _depart_empty_carrier(t,best)

func _finish_carrier_leg(t: Dictionary) -> bool:
    if not t.enroute or not t.has("carrier_job"):
        return false
    var job: Dictionary = t.carrier_job
    if job.get("movement_kind") == "mixed":
        return MixedTransport.arrive(self, t, job)
    var dst: String = t.dest
    if not cities.has(dst) or job.get("destination_city") != dst:
        push_error("Invalid carrier destination: " + str(t.id))
        return false
    var net := 0.0
    var need_at_delivery: Variant = null
    if job.get("movement_kind") == "commission":
        var pid: String = job.get("product_id", "")
        var qty := int(job.get("quantity", 0))
        var reserved := float(job.get("reserved_reward", -1))
        var src: String = job.get("source_city", "")
        if (not _land_can_receive(dst, pid, qty) if _has_land_transport() else not stock[dst].has(pid)) or not cities.has(src) or src != t.city or qty < 1 or job.get("quantity") != qty or t.cargo.get(pid, 0) != qty:
            return false
        var escrow := Finance.escrow(t, job)
        if job.has("settlement_model"):
            if not Finance.uses_private_finance(finance_mode) or not Finance.valid_commercial_job(job):
                return false
            var goods := Finance.commercial_escrow(t, job, "goods")
            var reward := Finance.commercial_escrow(t, job, "reward")
            var legs := [Finance.leg(goods, Finance.private_account(src), job.reserved_goods, "commission_goods_pay"),
                Finance.leg(reward, Finance.actor(t), reserved, "commission_reward_pay")]
            var completed := job.duplicate()
            if not _real_settle(legs, [dst, pid, qty, goods[1]]):
                if _trace.active and job.has("job_id"):
                    _trace.purchase_event(self, t, job, "delivery_failed")
                return false
            job = completed
        else:
            if not is_finite(reserved) or reserved < 0 or reserved != job.get("reward") or job.get("commissioner_id") != src or job.get("commissioner_type") != "city":
                return false
            if not _settle([Finance.write(t, "cash", reserved)],
                    [Finance.leg(escrow, Finance.actor(t), reserved, "commission_pay")],
                    [dst, pid, qty, escrow[1]]):
                return false
        var before: float = stock[dst].get(pid, {}).get("qty", 0.0)
        if _trace.active and job.has("job_id"):
            var demand := get_logistics_demand(dst, pid)
            need_at_delivery = maxf(0.0, demand.replenishment_target - before - demand.incoming_total + qty)
        if _trace.active:
            _trace.ledger.at_mid(self,dst,pid,"commission_delivery_value",qty)
        _add_stock_inflow(dst, pid, qty)
        net = stock[dst][pid].qty - before
        t.cargo[pid] = 0
        if _trace.active and finance_mode == "legacy":
            _trace.finance.commission_end(self, _trace, escrow, job)
        _update_price_for(dst, pid)
    elif job.get("movement_kind") != "empty":
        push_error("Invalid carrier leg: " + str(t.id))
        return false
    t.city = dst
    t.enroute = false
    t.erase("carrier_job")
    if _trace.active:
        _trace.carrier_arrive(t, job, day, net)
        if job.has("job_id"):
            _trace.purchase_event(self, t, job, "delivered", 0, 0, 0, net, need_at_delivery)
    return true

func _best_trade_from(city: String, t: Dictionary) -> Dictionary:
    # role switch
    var role: String = String(t.get("role", "profit"))
    if role == "logistics":
        return _best_trade_logistics_from(city, t)
    return _best_trade_profit_from(city, t)


func _best_trade_profit_from(city: String, t: Dictionary) -> Dictionary:
    var best: Dictionary = {"dest": "", "pid": "", "qty": 0, "profit": -1e20}
    if not adj.has(city):
        if _trace.active:
            _trace.reject(t,"route","NO_ROUTE")
        return best

    var cap_free: int = max(0, int(t.get("cap", 0)) - _cargo_used(t))

    var home_prov: String = String(t.get("home_province", ""))
    var lock_prov: bool = bool(t.get("province_lock", false)) and home_prov != ""

    var observing := _land != null and _land.comparison != null and _land.level != "off"
    for nb_any in (adj[city] as Array):
        var nb: String = String(nb_any)

        if lock_prov and String(cities.get(nb, {}).get("province", "")) != home_prov:
            if _trace.active:
                _trace.reject(t,"route","PROVINCE_LOCK")
            if observing:
                _land.reject("PROFIT_REGION", {"actor": t.id, "src": city, "dst": nb, "stage": "route"})
            continue

        var days: int = _route_days(city, nb)
        var travel: float = travel_cost_per_day * float(days)
        var toll: float = (float(_route_toll(city, nb)) if pay_toll_on_depart else 0.0)

        for pid_any in products.keys():
            var pid: String = String(pid_any)

            if not stock.has(city) or not stock[city].has(pid):
                if _trace.active:
                    _trace.reject(t,"candidate","NO_SOURCE_RECORD")
                if observing:
                    _land.reject("PROFIT_NO_SOURCE", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                continue

            var ask: float = get_ask_price(city, pid)
            var bid: float = get_bid_price(nb, pid)
            var unit_gain: float = bid - ask
            if unit_gain <= 0.0:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_PROFIT")
                if observing:
                    _land.reject("PROFIT_PRICE_GAP", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                continue

            var unit_size: int = int(products[pid].get("size", 1))
            var max_by_cap: int = cap_free / max(1, unit_size)
            var avail: int = int(floor(float(stock[city][pid]["qty"])))
            var max_by_cash: int = int(floor(float(t.get("cash", 0.0)) / max(1.0, ask)))
            var q: int = max(0, min(avail, max_by_cap, max_by_cash))
            if q <= 0:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_SURPLUS" if avail <= 0 else ("NO_CAPACITY" if max_by_cap <= 0 else "NO_CASH"))
                if observing:
                    _land.reject("PROFIT_STOCK" if avail <= 0 else ("PROFIT_CAPACITY" if max_by_cap <= 0 else "PROFIT_BUY_FUNDS"), {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                continue

            if finance_mode == "finite":
                var market := Finance.private_account(nb)
                var payable := Finance.affordable_quantity(Finance.available(self, market), 0.0, bid, q)
                _finite_diagnostic("npc_departure", "candidate", market, nb, pid, q, payable, 0, bid, 0.0, t.id)
                q = payable
                if q == 0:
                    if observing:
                        _land.reject("PROFIT_CITY_FUNDS", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                    continue
            var profit: float = unit_gain * float(q) - (travel + toll)

            if _has_land_transport():
                q = mini(q, _land.acceptance(self, nb, pid))
                if observing and q <= 0:
                    _land.reject("PROFIT_ACCEPTANCE", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                var has_acceptance := q > 0
                while q > 0 and q * ask + _calc_edge_travel_cost(city, nb, q * unit_size).total > t.cash:
                    q -= 1
                if q <= 0:
                    if observing and has_acceptance:
                        _land.reject("PROFIT_TRAVEL_BUDGET", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                    continue
                profit = (bid * (1.0 - get_trade_tax_rate(nb)) - ask) * q - _calc_edge_travel_cost(city, nb, q * unit_size).total
                if profit <= 0.0:
                    if observing:
                        _land.reject("PROFIT_COST", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                    continue

            # 強欲度に応じた最低相対利幅（2%～10%）を要求
            var min_rel: float = 0.02 + 0.08 * float(t.get("greedy", 0.7))
            if (unit_gain / max(1.0, ask)) < min_rel:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_PROFIT")
                if observing:
                    _land.reject("PROFIT_MARGIN", {"actor": t.id, "src": city, "dst": nb, "product": pid, "stage": "candidate"})
                continue

            if profit > float(best.get("profit", -1e20)):
                best = {"dest": nb, "pid": pid, "qty": q, "profit": profit, "days": days, "travel": travel, "toll": toll}

    return best

func _best_trade_logistics_from(city: String, t: Dictionary) -> Dictionary:
    # 生活物資の不足解消を優先（ただし unit_gain>0 を要求して赤字化を避ける）
    var best: Dictionary = {"dest": "", "pid": "", "qty": 0, "profit": -1e20}
    var best_score: float = -1e20

    if not adj.has(city):
        if _trace.active:
            _trace.reject(t,"route","NO_ROUTE")
        return best

    var cap_free: int = max(0, int(t.get("cap", 0)) - _cargo_used(t))

    var home_prov: String = String(t.get("home_province", ""))
    var lock_prov: bool = bool(t.get("province_lock", false)) and home_prov != ""

    for nb_any in (adj[city] as Array):
        var nb: String = String(nb_any)

        if lock_prov and String(cities.get(nb, {}).get("province", "")) != home_prov:
            if _trace.active:
                _trace.reject(t,"route","PROVINCE_LOCK")
            continue

        var days: int = _route_days(city, nb)
        var travel: float = travel_cost_per_day * float(days)
        var toll: float = (float(_route_toll(city, nb)) if pay_toll_on_depart else 0.0)

        for pid_any in products.keys():
            var pid: String = String(pid_any)

            if not _is_logistics_pid(pid):
                if _trace.active:
                    _trace.reject(t,"candidate","INELIGIBLE_PRODUCT")
                continue
            if not stock.has(city) or not stock[city].has(pid):
                if _trace.active:
                    _trace.reject(t,"candidate","NO_SOURCE_RECORD")
                continue
            if not stock.has(nb) or not stock[nb].has(pid):
                if _trace.active:
                    _trace.reject(t,"candidate","NO_DEST_RECORD")
                continue

            var ask: float = get_ask_price(city, pid)

            var src_rec: Dictionary = stock[city][pid] as Dictionary
            var dst_rec: Dictionary = stock[nb][pid] as Dictionary

            var base_t_src: float = max(1.0, float(src_rec.get("target", 1.0)))
            var base_t_dst: float = max(1.0, float(dst_rec.get("target", 1.0)))
            var t_src: float = max(1.0, _target_eff(city, pid, base_t_src))
            var t_dst: float = max(1.0, _target_eff(nb, pid, base_t_dst))
            var q_src: float = max(0.0, float(src_rec.get("qty", 0.0)))
            var q_dst: float = max(0.0, float(dst_rec.get("qty", 0.0)))

            # 出発地を枯らしすぎない（targetの一定比率は残す）
            var keep_ratio: float = clamp(logistics_source_keep_ratio, 0.0, 1.0)
            var surplus: float = q_src - t_src * keep_ratio
            if surplus <= 0.0:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_SURPLUS")
                continue

            var need: float = t_dst - q_dst
            if need <= 0.0:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_DEMAND")
                continue

            var unit_size: int = int(products[pid].get("size", 1))
            var max_by_cap: int = cap_free / max(1, unit_size)
            var flow_cap: float = min(float(max_by_cap), surplus, need)
            var q: int = int(floor(flow_cap))
            if q <= 0 and flow_cap >= logistics_min_fractional_lot:
                q = 1
            if q <= 0:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_CAPACITY" if max_by_cap <= 0 else "LOT_TOO_SMALL")
                continue

            var max_by_cash: int = int(floor(float(t.get("cash", 0.0)) / max(1.0, ask)))
            q = min(q, max_by_cash)
            if q <= 0:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_CASH")
                continue

            var shortage: float = clamp(1.0 - (q_dst / t_dst), 0.0, 1.0)
            var is_priority: bool = _is_logistics_priority_pid(pid)

            var direct_bid: float = get_bid_price(nb, pid)
            var relay_hops: int = max(1, logistics_relay_hops)
            var relay_bid: float = _best_relay_bid(nb, pid, relay_hops, home_prov, lock_prov)
            var expected_bid: float = max(direct_bid, relay_bid)
            var unit_gain: float = expected_bid - ask

            var profit: float = unit_gain * float(q) - (travel + toll)
            if profit < 0.0:
                var allow_relief: bool = (
                    logistics_enable_priority_relief
                    and is_priority
                    and shortage >= logistics_priority_relief_min_shortage
                    and absf(profit) <= logistics_priority_relief_max_loss
                )
                if not allow_relief:
                    if _trace.active:
                        _trace.reject(t,"candidate","NO_PROFIT")
                    continue
            elif unit_gain <= 0.0 and not is_priority:
                if _trace.active:
                    _trace.reject(t,"candidate","NO_PROFIT")
                continue

            # 目的：不足（shortage）×搬入量 を最大化（距離は軽くペナルティ）
            var score: float = shortage * float(q) - 0.10 * float(days)
            if is_priority:
                score *= logistics_priority_score_mult
            if relay_bid > direct_bid:
                # 中継先での捌きやすさが高い品目を優先しやすくする
                score += 0.05 * (relay_bid - direct_bid)

            if score > best_score:
                best_score = score
                best = {
                    "dest": nb,
                    "pid": pid,
                    "qty": q,
                    "profit": profit,
                    "score": score,
                    "shortage": shortage,
                    "days": days,
                    "travel": travel,
                    "toll": toll,
                }

    return best

func _best_relay_bid(origin: String, pid: String, max_hops: int, home_prov: String, lock_prov: bool) -> float:
    var hops: int = clamp(max_hops, 1, 4)
    var best: float = get_bid_price(origin, pid)
    var visited: Dictionary = {origin: true}
    var frontier: Array = [origin]

    for _depth in range(hops):
        var next_frontier: Array = []
        for c_any in frontier:
            var c: String = String(c_any)
            if not adj.has(c):
                continue
            for nb_any in (adj[c] as Array):
                var nb: String = String(nb_any)
                if visited.has(nb):
                    continue
                if lock_prov and String(cities.get(nb, {}).get("province", "")) != home_prov:
                    continue

                visited[nb] = true
                next_frontier.append(nb)
                var bid: float = get_bid_price(nb, pid)
                if bid > best:
                    best = bid
        frontier = next_frontier
        if frontier.is_empty():
            break

    return best

func _is_logistics_priority_pid(pid: String) -> bool:
    for p_any in logistics_priority_products:
        if String(p_any) == pid:
            return true
    return false

func _is_logistics_pid(pid: String) -> bool:
    var cat: String = String(product_category.get(pid, "general")).to_lower()
    if cat == "luxury":
        return _is_logistics_priority_pid(pid)
    return true


# -------- helpers --------

# 供給イベントのフレーバーテキスト生成（UIでダイアログ/トーストに使う想定）
func _format_supply_flavor(cid: String, pid: String, q: int, mode: String) -> String:
    var cname: String = String(cities.get(cid, {}).get("name", cid))
    var pname: String = get_product_name(pid)
    if pid == "PR03":
        return "%sで%sが大漁のようです。（+%d）" % [cname, pname, q]
    if mode.find("seasonal") != -1:
        return "%sでは季節の恵みで%sの入荷が増えています。（+%d）" % [cname, pname, q]
    return "%sに%sの入荷があったようです。（+%d）" % [cname, pname, q]

# 供給イベントの実行（確率・クール・上限・季節補正・デバッグカウント）
func _apply_supply_events() -> void:
    if supply_rules.is_empty():
        return

    var events_today: int = 0

    var city_ids: Array = cities.keys()
    city_ids.shuffle()
    var pids: Array = supply_rules.keys()
    pids.shuffle()

    for cid in city_ids:
        for pid in pids:
            if events_today >= supply_daily_cap:
                return

            var r: Dictionary = supply_rules[pid]
            var mode: String = String(r.get("mode", "burst"))
            var p: float = float(r.get("p_base", 0.0))
            if p <= 0.0:
                continue

            # 季節sin（季節系のみ）
            if mode.find("seasonal") != -1:
                var denom: int = max(1, year_days)
                var phase: float = float(hash(cid) % denom) / float(denom)
                var season: float = 0.5 + 0.5 * sin(TAU * (float(day) / float(denom) + phase))
                p *= 1.0 + float(r.get("amp", 0.0)) * ((season - 0.5) * 2.0)

            # 月/季節係数（UIの暦に合わせた枠組み）
            var cal := get_calendar()
            var month_now: int = int(cal.get("month", 1))
            p *= _month_supply_multiplier(month_now) * _season_supply_multiplier(month_now)

            # デバッグ時の全体ブースト
            if supply_debug_boost_enable:
                p *= max(0.0, supply_debug_boost)

            # 在庫が豊富すぎればスキップ
            if supply_skip_when_above_ratio > 0.0 and stock.has(cid) and (stock[cid] as Dictionary).has(pid):
                var rd: Dictionary = stock[cid][pid]
                var target: float = max(1.0, float(rd.get("target", 1.0)))
                var qty: float = max(0.0, float(rd.get("qty", 0.0)))
                if qty / target >= supply_skip_when_above_ratio:
                    continue

            # クールダウン（ハード）
            var cd_min: int = int(r.get("cooldown", supply_cooldown_min_days))
            var last_d: int = -1000000
            if _last_supply_day.has(cid):
                var m: Dictionary = _last_supply_day[cid] as Dictionary
                last_d = int(m.get(pid, last_d))
            var days_since: int = day - last_d
            if days_since < cd_min:
                continue

            # クール明けの確率ランプ（ソフト）
            var ramp: float = 1.0
            if supply_cooldown_ramp_days > 0:
                ramp = clamp(float(days_since - cd_min) / float(supply_cooldown_ramp_days), 0.05, 1.0)
            var peff: float = p * ramp

            if randf() < peff:
                var qmin: int = int(r.get("qty_min", 1))
                var qmax: int = int(r.get("qty_max", qmin))
                var q: int = randi_range(min(qmin, qmax), max(qmin, qmax))

                _ensure_stock_record(cid, pid)
                if _trace.active:
                    _trace.ledger.product(cid,pid,"random_supply",q)
                _add_stock_inflow(cid, pid, float(q))
                _update_price_for(cid, pid)

                var flavor: String = _format_supply_flavor(cid, pid, q, mode)
                push_event(flavor)
                supply_event.emit(cid, pid, q, mode, flavor)
                if log_each_supply_event:
                    _log("SupplyEvent: %s %s +%d" % [cid, pid, q])

                if not _last_supply_day.has(cid):
                    _last_supply_day[cid] = {}
                (_last_supply_day[cid] as Dictionary)[pid] = day

                # カウント更新
                supply_count_today += 1
                supply_count_total += 1
                var cal2 := get_calendar()
                var month_now2: int = int(cal2.get("month", 1))
                var key := "%04d-%02d" % [int(cal2.get("year", 1)), month_now2]
                supply_count_by_month[key] = int(supply_count_by_month.get(key, 0)) + 1
                supply_count_by_city[cid] = int(supply_count_by_city.get(cid, 0)) + 1
                supply_count_by_pid[pid] = int(supply_count_by_pid.get(pid, 0)) + 1

                events_today += 1

func _emergency_get_streak(cid: String, pid: String) -> int:
    if _emergency_shortage_streak.has(cid):
        return int((_emergency_shortage_streak[cid] as Dictionary).get(pid, 0))
    return 0

func _emergency_set_streak(cid: String, pid: String, v: int) -> void:
    if not _emergency_shortage_streak.has(cid):
        _emergency_shortage_streak[cid] = {}
    (_emergency_shortage_streak[cid] as Dictionary)[pid] = max(0, v)

func _emergency_get_last(cid: String, pid: String) -> int:
    if _emergency_last_day.has(cid):
        return int((_emergency_last_day[cid] as Dictionary).get(pid, -1000000))
    return -1000000

func _emergency_set_last(cid: String, pid: String, d: int) -> void:
    if not _emergency_last_day.has(cid):
        _emergency_last_day[cid] = {}
    (_emergency_last_day[cid] as Dictionary)[pid] = d

func _is_emergency_pid(pid: String) -> bool:
    var cat: String = String(product_category.get(pid, "general")).to_lower()
    if cat == "luxury":
        return false
    for c_any in emergency_supply_categories:
        var c: String = String(c_any).to_lower()
        if c == cat:
            return true
    return false

func _format_emergency_supply_flavor(cid: String, pid: String, q: int) -> String:
    var cname: String = String(cities.get(cid, {}).get("name", cid))
    var pname: String = get_product_name(pid)
    return "%sに救援の隊商が到着し、%sが補充された。（+%d）" % [cname, pname, q]

func _tick_emergency_supply() -> void:
    if not enable_emergency_supply:
        return
    if emergency_supply_daily_cap <= 0:
        return

    var events_today: int = 0

    for cid_any in stock.keys():
        if events_today >= emergency_supply_daily_cap:
            return

        var cid: String = String(cid_any)
        var by_pid: Dictionary = stock[cid] as Dictionary

        for pid_any in by_pid.keys():
            if events_today >= emergency_supply_daily_cap:
                return

            var pid: String = String(pid_any)
            if not _is_emergency_pid(pid):
                continue

            var rec: Dictionary = by_pid[pid] as Dictionary

            var raw_target: float = max(1.0, float(rec.get("target", 1.0)))
            var target_eff: float = max(1.0, _target_eff(cid, pid, raw_target))

            var virt_target: float = target_eff
            if use_backlog_absorption and backlog.has(cid):
                var bd: Dictionary = backlog[cid] as Dictionary
                if bd.has(pid):
                    virt_target += backlog_target_weight * max(0.0, float(bd[pid]))

            virt_target = max(1.0, virt_target)
            if virt_target < emergency_supply_min_target:
                _emergency_set_streak(cid, pid, 0)
                continue

            var qty: float = max(0.0, float(rec.get("qty", 0.0)))
            var ratio: float = qty / virt_target

            var streak: int = _emergency_get_streak(cid, pid)
            if ratio < emergency_supply_ratio_threshold:
                streak += 1
            else:
                streak = 0
            _emergency_set_streak(cid, pid, streak)

            if streak < emergency_supply_min_days:
                continue

            var last_d: int = _emergency_get_last(cid, pid)
            if (day - last_d) < emergency_supply_cooldown_days:
                continue

            var add_f: float = virt_target * clamp(emergency_supply_qty_ratio, 0.0, 0.50)
            var q: int = int(max(1.0, ceil(add_f)))

            _ensure_stock_record_smart(cid, pid)
            if _trace.active:
                _trace.ledger.product(cid,pid,"emergency_supply",q)
            _add_stock_inflow(cid, pid, float(q))

            var flavor: String = _format_emergency_supply_flavor(cid, pid, q)
            push_event(flavor)
            supply_event.emit(cid, pid, q, "emergency", flavor)

            if log_each_supply_event:
                _log("EmergencySupply: %s %s +%d (streak=%d ratio=%.2f)" % [cid, pid, q, streak, ratio])

            _emergency_set_last(cid, pid, day)
            _emergency_set_streak(cid, pid, 0)
            events_today += 1

func _cheapest_ratio_pid(city_id: String) -> String:
    var best_pid: String = ""
    var best_ratio: float = 1e20
    for pid in products.keys():
        var p: float = float(price[city_id].get(pid, products[pid]["base"]))
        var base: float = float(products[pid]["base"])
        var ratio: float = p / max(0.0001, base)
        if stock[city_id].has(pid) and float(stock[city_id][pid]["qty"]) > 0.0 and ratio < best_ratio:
            best_ratio = ratio
            best_pid = String(pid)
    return best_pid

func _first_positive_pid(t: Dictionary) -> String:
    for pid in (t["cargo"] as Dictionary).keys():
        if int(t["cargo"][pid]) > 0:
            return String(pid)
    return ""

func _best_neighbor_for_product(city_id: String, pid: String, t: Dictionary = {}) -> String:
    var best: String = ""
    var best_score: float = -1e20
    var explore: float = float(t.get("explore", 0.0)) if t.size() > 0 else 0.0
    for nb in (adj[city_id] as Array):
        var current: float = float(price[city_id][pid])
        var nextp: float = float(price[nb][pid])
        var delta: float = nextp - current
        var toll: float = float(_route_toll(city_id, nb))
        var noise: float = (randf() - 0.5) * explore  # 探索性：小さなランダム要素
        var score: float = (delta - toll) + noise
        if score > best_score:
            best_score = score
            best = String(nb)
    return best

func _route_days(a: String, b: String) -> int:
    for r in routes:
        if (String(r["from"]) == a and String(r["to"]) == b) or (String(r["from"]) == b and String(r["to"]) == a):
            return int(r["days"])
    return 1

func _route_toll(a: String, b: String) -> float:
    for r in routes:
        if (String(r["from"]) == a and String(r["to"]) == b) or (String(r["from"]) == b and String(r["to"]) == a):
            return float(r.get("toll", 0.0))
    return 0.0
func _get_mid_with_lag(c: String, pid: String, lag_days: int) -> float:
    # ヒストリからlag_daysだけ遅れたミッドを取得（無ければ現在値/基準）
    if history.has(c) and (history[c] as Dictionary).has(pid):
        var arr: Array = history[c][pid]
        if arr.size() > 0:
            var idx: int = max(0, arr.size() - 1 - max(lag_days, 0))
            return float(arr[idx])
    return float(price.get(c, {}).get(pid, float(products.get(pid, {}).get("base", 1.0))))

func _best_neighbor_mid_with_delay_minus_cost(c: String, pid: String) -> float:
    # 近隣都市の「遅延ミッド − 通行料」の最大値を返す（見つからなければ自都市の現在値）
    var best: float = float(price.get(c, {}).get(pid, float(products.get(pid, {}).get("base", 1.0))))
    if not adj.has(c):
        return best
    for nb_any in (adj[c] as Array):
        var nb: String = String(nb_any)
        var d: int = _route_days(c, nb)
        var toll: float = _route_toll(c, nb)
        var mid_delayed: float = _get_mid_with_lag(nb, pid, d)
        var val: float = mid_delayed - toll
        if val > best:
            best = val
    return best

func _alpha_for(pid: String) -> float:
    var cat: String = String(products.get(pid, {}).get("category", "other")).to_lower()
    match cat:
        "fresh":
            return 0.40
        "grain", "food":
            return 0.15
        "cloth", "textile":
            return 0.08
        "spice", "dye":
            return 0.05
        "metal", "ore":
            return 0.03
        _:
            return 0.10

func _beta_for(pid: String) -> float:
    var cat: String = String(products.get(pid, {}).get("category", "other")).to_lower()
    match cat:
        "fresh":
            return 0.30
        "grain", "food":
            return 0.40
        "cloth", "textile":
            return 0.40
        "spice", "dye":
            return 0.50
        "metal", "ore":
            return 0.60
        _:
            return 0.40
func _update_price_for(c: String, pid: String) -> void:
    if _has_land_transport() or not products.has(pid):
        return
    if not price.has(c):
        price[c] = {}

    var base: float = float(products[pid].get("base", 0.0))
    var eff_mult: float = _price_mult_for(c, pid)
    var local_target_mid: float = max(1.0, base * eff_mult)
    var s_for_spread: float = 0.0

    var qty: float = 0.0
    var target: float = 1.0
    var diff: float = 0.0
    var mult_stock: float = 1.0
    var prod_per_day: float = 0.0
    var cons_per_day: float = 0.0
    var base_target: float = 1.0
    var target_eff: float = 1.0
    var backlog_amt: float = 0.0
    var export_target: float = 0.0
    var cons_port: float = 0.0

    var rec: Variant = null
    if stock.has(c):
        rec = (stock[c] as Dictionary).get(pid, null)
    if rec != null:
        var rd: Dictionary = rec
        base_target = max(1.0, float(rd.get("target", 1.0)))
        target_eff = max(1.0, _target_eff(c, pid, base_target))
        if use_backlog_absorption and backlog.has(c):
            var bd: Dictionary = backlog[c] as Dictionary
            backlog_amt = max(0.0, float(bd.get(pid, 0.0)))
        target = max(1.0, target_eff + backlog_target_weight * backlog_amt)

        qty = max(0.0, float(rd.get("qty", 0.0)))
        diff = target - qty
        mult_stock = clamp(1.0 + price_k * (diff / target), min_mult, max_mult)
        local_target_mid = max(1.0, base * mult_stock * eff_mult)
        s_for_spread = max(0.0, 1.0 - (qty / target))
        prod_per_day = float(rd.get("prod", 0.0))
        cons_per_day = float(rd.get("cons", 0.0))
        export_target = _export_target_for(c, pid)
        cons_port = _cons_port_for(c, pid)

    # external signal + inertia
    var prev_mid: float = float(price.get(c, {}).get(pid, local_target_mid))
    var neighbor_mid: float = local_target_mid
    var external_delta: float = 0.0
    var beta_used: float = 0.0
    var target_mid_after_external: float = local_target_mid
    if enable_external_signal:
        neighbor_mid = _best_neighbor_mid_with_delay_minus_cost(c, pid)
        external_delta = neighbor_mid - local_target_mid
        beta_used = _beta_for(pid)
        target_mid_after_external = max(1.0, local_target_mid + beta_used * external_delta)

    var alpha_used: float = 1.0
    if enable_price_inertia:
        alpha_used = clamp(_alpha_for(pid), 0.0, 1.0)
        price[c][pid] = prev_mid + (target_mid_after_external - prev_mid) * alpha_used
    else:
        price[c][pid] = target_mid_after_external

    _update_shortage_ema(c, pid, s_for_spread)

    # history append for delayed references
    if not history.has(c):
        history[c] = {}
    var arr: Array = history[c].get(pid, [])
    arr.append(price[c][pid])
    if arr.size() > history_days:
        arr.pop_front()
    history[c][pid] = arr

    var shortage_ema_val: float = s_for_spread
    if _shortage_ema.has(c):
        var se_city_val = _shortage_ema.get(c)
        if se_city_val is Dictionary:
            var se_city: Dictionary = se_city_val
            shortage_ema_val = float(se_city.get(pid, shortage_ema_val))

    var reason := {
        "day": day,
        "base_price": base,
        "qty": qty,
        "target": target,
        "diff": diff,
        "mult_stock": mult_stock,
        "effect_mult": eff_mult,
        "local_target_mid": local_target_mid,
        "neighbor_mid": neighbor_mid,
        "external_delta": external_delta,
        "beta_used": beta_used,
        "target_mid_after_external": target_mid_after_external,
        "prev_mid": prev_mid,
        "alpha_used": alpha_used,
        "mid_price": float(price[c][pid]),
        "shortage_now": s_for_spread,
        "shortage_ema": shortage_ema_val,
        "prod_per_day": prod_per_day,
        "cons_per_day": cons_per_day,
        "base_target": base_target,
        "target_eff": target_eff,
        "backlog": backlog_amt,
        "effective_target": target,
        "export_target": export_target,
        "cons_port": cons_port,
    }

    if rec != null:
        var rd2: Dictionary = rec
        if rd2.has("water_in"):
            reason["water_in"] = float(rd2.get("water_in", 0.0))
        if rd2.has("water_out"):
            reason["water_out"] = float(rd2.get("water_out", 0.0))
        if rd2.has("industry_in"):
            reason["industry_in"] = float(rd2.get("industry_in", 0.0))
        if rd2.has("industry_out"):
            reason["industry_out"] = float(rd2.get("industry_out", 0.0))
        if rd2.has("emergency_supply"):
            reason["emergency_supply"] = float(rd2.get("emergency_supply", 0.0))
        if rd2.has("effective_target"):
            reason["effective_target"] = float(rd2.get("effective_target", reason.get("effective_target", 0.0)))
        if rd2.has("target_eff"):
            reason["target_eff"] = float(rd2.get("target_eff", reason.get("target_eff", 0.0)))
        if rd2.has("export_target"):
            reason["export_target"] = float(rd2.get("export_target", reason.get("export_target", 0.0)))
        if rd2.has("cons_port"):
            reason["cons_port"] = float(rd2.get("cons_port", reason.get("cons_port", 0.0)))
        if rd2.has("backlog"):
            reason["backlog"] = float(rd2.get("backlog", reason.get("backlog", 0.0)))

    _record_price_reason(c, pid, reason)
func _ensure_stock_record(c: String, pid: String) -> void:
    if not stock.has(c):
        stock[c] = {}
    if not (stock[c] as Dictionary).has(pid):
        stock[c][pid] = {
            "qty": 0.0,
            "target": 1.0,
            "prod": 0.0,
            "cons": 0.0,
        }

func _update_shortage_ema(c: String, pid: String, s: float) -> void:
    if not _shortage_ema.has(c):
        _shortage_ema[c] = {}
    var d: Dictionary = _shortage_ema[c] as Dictionary
    var prev: float = float(d.get(pid, s))
    d[pid] = prev + (s - prev) * clamp(shortage_alpha, 0.0, 1.0)


func _cargo_used_raw(t: Dictionary) -> int:
    var total: int = 0

    # cargo が無い/型が違う場合でも落とさない
    var cargo_any: Variant = t.get("cargo", null)
    if cargo_any == null:
        t["cargo"] = {}
        return 0
    if not (cargo_any is Dictionary):
        t["cargo"] = {}
        return 0

    var cargo: Dictionary = cargo_any as Dictionary
    for pid in cargo.keys():
        var qty: int = int(cargo.get(pid, 0))
        if qty <= 0:
            continue

        var size: int = 1
        if products.has(pid):
            size = int(products[pid].get("size", 1))
        total += qty * size
    return total


func _cargo_used(t: Dictionary) -> int:
    var total: int = 0

    var cargo_any: Variant = t.get("cargo", null)
    if cargo_any == null:
        t["cargo"] = {}
        return 0
    if not (cargo_any is Dictionary):
        t["cargo"] = {}
        return 0

    var apply_debug_exemption: bool = false
    if OS.is_debug_build() and debug_test_inventory_active:
        apply_debug_exemption = String(t.get("id", "")) == String(player.get("id", "YOU"))

    var cargo: Dictionary = cargo_any as Dictionary
    for pid_any in cargo.keys():
        var pid: String = String(pid_any)
        var qty: int = int(cargo.get(pid_any, 0))
        if qty <= 0:
            continue

        var counted_qty: int = qty
        if apply_debug_exemption:
            var exempt_qty: int = max(0, int(_debug_capacity_exempt_cargo.get(pid, 0)))
            counted_qty = max(0, qty - min(qty, exempt_qty))

        var size: int = 1
        if products.has(pid):
            size = int(products[pid].get("size", 1))
        total += counted_qty * max(1, size)
    return total


func debug_test_inventory_begin() -> bool:
    if _is_market_trial():
        return false
    if not OS.is_debug_build():
        return false
    if debug_test_inventory_active:
        return true

    _ensure_player_integrity()
    _debug_test_inventory_snapshot = {
        "cargo": (player.get("cargo", {}) as Dictionary).duplicate(true),
        "key_items": (player.get("key_items", {}) as Dictionary).duplicate(true),
        "cargo_lots": cargo_lots.duplicate(true),
        "cap": int(player.get("cap", 40)),
    }
    _debug_capacity_exempt_cargo.clear()
    debug_test_inventory_active = true
    _world_message("[TEST] テスト所持品モードを開始しました。")
    world_updated.emit()
    return true


func debug_test_inventory_restore() -> bool:
    if not OS.is_debug_build() or not debug_test_inventory_active:
        return false
    if _debug_test_inventory_snapshot.is_empty():
        return false

    if _trace.active:
        _trace.ledger.cargo_adjustment(player.get("city",""),player.get("cargo",{}),_debug_test_inventory_snapshot.get("cargo",{}))
    player["cargo"] = (_debug_test_inventory_snapshot.get("cargo", {}) as Dictionary).duplicate(true)
    player["key_items"] = (_debug_test_inventory_snapshot.get("key_items", {}) as Dictionary).duplicate(true)
    cargo_lots = (_debug_test_inventory_snapshot.get("cargo_lots", {}) as Dictionary).duplicate(true)
    player["cap"] = int(_debug_test_inventory_snapshot.get("cap", player.get("cap", 40)))

    _debug_capacity_exempt_cargo.clear()
    _debug_test_inventory_snapshot.clear()
    debug_test_inventory_active = false
    _world_message("[TEST] テスト開始時の所持品へ復元しました。")
    world_updated.emit()
    return true


func debug_test_inventory_end_keep() -> bool:
    if not OS.is_debug_build() or not debug_test_inventory_active:
        return false
    _debug_capacity_exempt_cargo.clear()
    _debug_test_inventory_snapshot.clear()
    debug_test_inventory_active = false
    _world_message("[TEST] テスト所持品を保持してモードを終了しました。")
    world_updated.emit()
    return true


func _debug_test_baseline_cargo_qty(pid: String) -> int:
    if _debug_test_inventory_snapshot.is_empty():
        return 0
    var baseline: Dictionary = _debug_test_inventory_snapshot.get("cargo", {}) as Dictionary
    return max(0, int(baseline.get(pid, 0)))


func debug_set_player_cargo(pid: String, target_qty: int, capacity_exempt: bool = true) -> bool:
    if not OS.is_debug_build() or not products.has(pid):
        return false
    if not debug_test_inventory_begin():
        return false

    target_qty = clampi(target_qty, 0, 999999)
    if _trace.active:
        _trace.ledger.product(player.get("city",""),pid,"debug_adjustment",target_qty - int(player.get("cargo",{}).get(pid,0)))
    var cargo: Dictionary = player.get("cargo", {}) as Dictionary
    if target_qty > 0:
        cargo[pid] = target_qty
    else:
        cargo.erase(pid)
    player["cargo"] = cargo

    if _is_perishable(pid):
        if target_qty > 0:
            cargo_lots[pid] = [{"qty": target_qty, "age": 0}]
        else:
            cargo_lots.erase(pid)
    elif cargo_lots.has(pid):
        cargo_lots.erase(pid)

    if capacity_exempt and target_qty > 0:
        var baseline_qty: int = _debug_test_baseline_cargo_qty(pid)
        var exempt_qty: int = max(0, target_qty - baseline_qty)
        if exempt_qty > 0:
            _debug_capacity_exempt_cargo[pid] = exempt_qty
        else:
            _debug_capacity_exempt_cargo.erase(pid)
    else:
        _debug_capacity_exempt_cargo.erase(pid)

    _world_message("[TEST] %s の所持数を %d に設定しました%s。" % [
        get_product_name(pid),
        target_qty,
        "（積載除外）" if capacity_exempt else "",
    ])
    world_updated.emit()
    return true


func debug_adjust_player_cargo(pid: String, delta: int, capacity_exempt: bool = true) -> bool:
    if not OS.is_debug_build() or not products.has(pid):
        return false
    var cargo: Dictionary = player.get("cargo", {}) as Dictionary
    var current_qty: int = int(cargo.get(pid, 0))
    return debug_set_player_cargo(pid, current_qty + delta, capacity_exempt)


func debug_set_player_key_item(id: String, target_qty: int) -> bool:
    if not OS.is_debug_build() or not key_items.has(id):
        return false
    if not debug_test_inventory_begin():
        return false

    var def: Dictionary = key_items.get(id, {}) as Dictionary
    var max_stack: int = int(def.get("max_stack", 99))
    if int(def.get("unique", 0)) == 1 or max_stack <= 0:
        max_stack = 1
    target_qty = clampi(target_qty, 0, max_stack)

    var inv: Dictionary = player.get("key_items", {}) as Dictionary
    if target_qty > 0:
        inv[id] = target_qty
    else:
        inv.erase(id)
    player["key_items"] = inv

    var item_name: String = String(def.get("name_ja", def.get("name", id)))
    _world_message("[TEST] %s の所持数を %d に設定しました（自動効果なし）。" % [item_name, target_qty])
    world_updated.emit()
    return true


func debug_fill_active_contract_cargo() -> int:
    if not OS.is_debug_build():
        return 0
    if not debug_test_inventory_begin():
        return 0

    var added_total: int = 0
    var required_by_product: Dictionary = {}
    var active_contracts: Array = contracts_get_active(false)
    for contract_any in active_contracts:
        if not (contract_any is Dictionary):
            continue
        var contract: Dictionary = contract_any as Dictionary
        if String(contract.get("kind", "")) != "deliver":
            continue
        var pid: String = String(contract.get("pid", ""))
        var need: int = max(0, int(contract.get("qty", 0)))
        if pid == "" or need <= 0 or not products.has(pid):
            continue

        required_by_product[pid] = int(required_by_product.get(pid, 0)) + need

    for pid_any in required_by_product.keys():
        var pid: String = String(pid_any)
        var need: int = max(0, int(required_by_product.get(pid, 0)))
        var have: int = int((player.get("cargo", {}) as Dictionary).get(pid, 0))
        if _is_perishable(pid):
            have = _lots_total(pid)
        var missing: int = max(0, need - have)
        if missing <= 0:
            continue
        if debug_adjust_player_cargo(pid, missing, true):
            added_total += missing

    _world_message("[TEST] 受注中契約の不足品を合計 %d 個補充しました。" % added_total)
    world_updated.emit()
    return added_total


func debug_get_test_inventory_status() -> Dictionary:
    var exempt_units: int = 0
    var cargo: Dictionary = player.get("cargo", {}) as Dictionary
    for pid_any in _debug_capacity_exempt_cargo.keys():
        var pid: String = String(pid_any)
        var qty: int = max(0, int(_debug_capacity_exempt_cargo.get(pid, 0)))
        qty = min(qty, max(0, int(cargo.get(pid, 0))))
        var size: int = 1
        if products.has(pid):
            size = max(1, int(products[pid].get("size", 1)))
        exempt_units += qty * size
    return {
        "active": debug_test_inventory_active,
        "used_raw": _cargo_used_raw(player),
        "used_effective": _cargo_used(player),
        "capacity": int(player.get("cap", 0)),
        "exempt_units": exempt_units,
    }

# -------- logging --------
func _log_day_summary() -> void:
    var s: String = "Day %d | Prices:" % day
    for c in cities.keys():
        s += "\n  %s:" % String(c)
        for pid in products.keys():
            s += " %s=%.1f" % [String(pid), float(price[c].get(pid, products[pid]["base"]))]
    print(s)

func _world_message(txt: String) -> void:
    if txt == "":
        return
    # 受け渡しID（都市名/商品名など）をローカライズしてから通知
    if has_method("humanize_ids"):
        txt = humanize_ids(txt)
    _log(txt)
    push_event(txt)

    # UI側で「システムメッセージ」として扱えるよう mode を system に統一
    supply_event.emit("", "", 0, "system", txt)

func _log(m: String) -> void:
    print(m)

func _log_supply_daily_count() -> void:
    var cal := get_calendar()
    var month_now: int = int(cal.get("month", 1))
    var key := "%04d-%02d" % [int(cal.get("year", 1)), month_now]
    _log("SupplyCount: Day %d -> %d events (Month %s total %d)" % [day, supply_count_today, key, int(supply_count_by_month.get(key, 0))])

func push_event(m: String) -> void:
    var message := m.strip_edges()
    if message == "":
        return
    if has_method("humanize_ids"):
        message = humanize_ids(message)

    var turn_now := int(turn) + 1
    var turn_max: int = max(1, int(turns_per_day))
    var entry := "[%s / Day %d / T%d/%d] %s" % [
        format_date(),
        int(day),
        turn_now,
        turn_max,
        message,
    ]
    event_log.append(entry)
    if event_log.size() > event_log_max:
        event_log.pop_front()

# -------- Player --------
var player: Dictionary = {}

func init_player() -> void:
    player = {
        "id": "YOU",
        "city": "RE0001",
        "cash": 500.0,
        "cap": 40,
        "cargo": {},
        "key_items": {},
        "enroute": false,
        "dest": "",
        "arrival_day": 0,
        "escort_offers": [],
    }
    player["escort_level"] = int(player.get("escort_level", 0))
    player["last_arrival_day"] = -999

func _ensure_player_integrity() -> void:
    # セーブデータ互換や初期化順のズレで、必須キーが欠けた場合の保険
    if player.is_empty():
        init_player()
        return

    if not player.has("id"):
        player["id"] = "YOU"

    if not player.has("city"):
        player["city"] = "RE0001"

    if not player.has("cash"):
        player["cash"] = 0.0

    if not player.has("cap"):
        player["cap"] = 40

    if not player.has("cargo") or not (player.get("cargo") is Dictionary):
        player["cargo"] = {}

    if not player.has("key_items") or not (player.get("key_items") is Dictionary):
        player["key_items"] = {}

    if not player.has("enroute"):
        player["enroute"] = false

    if not player.has("dest"):
        player["dest"] = ""

    if not player.has("arrival_day"):
        player["arrival_day"] = 0

    if not player.has("escort_level"):
        player["escort_level"] = 0

    if not player.has("escort_offers") or not (player.get("escort_offers") is Array):
        player["escort_offers"] = []

    player["escort_level"] = int(player.get("escort_level", 0))

    if not player.has("last_arrival_day"):
        player["last_arrival_day"] = -999

func _effective_escort_level_max() -> int:
    if not escort_enabled:
        return 0
    if escort_level_max <= 0:
        return 3
    return escort_level_max

func _normalize_escort_level(level: int) -> int:
    if not escort_enabled:
        return 0
    return clampi(level, 0, _effective_escort_level_max())


func _split_tags_semicolon(raw: String) -> PackedStringArray:
    var out: PackedStringArray = []
    for part_any in raw.split(";"):
        var s: String = String(part_any).strip_edges().to_lower()
        if s != "":
            out.append(s)
    return out


func _city_rank_to_escort_tier(rank: int) -> int:
    if rank <= 3:
        return 1
    if rank <= 5:
        return 2
    if rank <= 7:
        return 3
    return 4


func _get_city_tier_int(city_id: String) -> int:
    if not cities.has(city_id):
        return 1

    var c: Dictionary = cities[city_id]
    var has_explicit_tier: bool = c.has("tier") or c.has("city_tier")
    var raw: Variant = c.get("tier", c.get("city_tier", c.get("rank", 1)))

    if raw is int:
        if has_explicit_tier:
            return clampi(int(raw), 1, 4)
        return _city_rank_to_escort_tier(int(raw))

    if raw is float:
        if has_explicit_tier:
            return clampi(int(raw), 1, 4)
        return _city_rank_to_escort_tier(int(raw))

    var s: String = String(raw).strip_edges().to_lower()
    if s.is_valid_int():
        var n: int = int(s)
        if has_explicit_tier:
            return clampi(n, 1, 4)
        return _city_rank_to_escort_tier(n)

    match s:
        "village", "small", "small_town", "town", "t1":
            return 1
        "mid", "middle", "medium", "city", "t2":
            return 2
        "large", "big", "major", "large_city", "t3":
            return 3
        "capital", "metropolis", "hub", "t4":
            return 4
        _:
            return 1


func _get_city_escort_offer_count(city_id: String) -> int:
    var tier: int = _get_city_tier_int(city_id)
    match tier:
        1:
            return escort_offer_count_tier1
        2:
            return escort_offer_count_tier2
        3:
            return escort_offer_count_tier3
        _:
            return escort_offer_count_tier4


func _get_city_escort_region_tags(city_id: String) -> PackedStringArray:
    var tags: PackedStringArray = ["all"]

    if not cities.has(city_id):
        return tags

    var c: Dictionary = cities[city_id]
    var province: String = String(c.get("province", c.get("province_id", ""))).strip_edges().to_lower()
    var city_name: String = String(c.get("name", "")).strip_edges().to_lower()
    var note: String = String(c.get("note", "")).strip_edges().to_lower()

    if province != "":
        tags.append(province)

    var is_coastal: bool = false
    if c.has("coastal") and bool(c.get("coastal", false)):
        is_coastal = true
    elif c.has("is_coastal") and bool(c.get("is_coastal", false)):
        is_coastal = true
    elif _port_level(city_id) > 0:
        is_coastal = true
    elif note.find("港") != -1 or note.find("湾") != -1:
        is_coastal = true

    if is_coastal:
        tags.append("coastal")
        tags.append("port")
    else:
        tags.append("inland")

    if city_name.find("high") != -1 or city_name.find("moor") != -1 or note.find("高地") != -1 or note.find("山") != -1:
        tags.append("highland")

    if city_name.find("marsh") != -1 or city_name.find("bog") != -1 or city_name.find("swamp") != -1 or note.find("沼") != -1:
        tags.append("marsh")

    var unique := {}
    for t_any in tags:
        unique[String(t_any)] = true

    var out: PackedStringArray = []
    for k_any in unique.keys():
        out.append(String(k_any))
    return out


func _escort_template_matches_city(tpl: Dictionary, city_id: String) -> bool:
    var tier_need: int = int(tpl.get("city_tier_min", 1))
    if _get_city_tier_int(city_id) < tier_need:
        return false

    var city_tags: PackedStringArray = _get_city_escort_region_tags(city_id)
    var city_set := {}
    for t_any in city_tags:
        city_set[String(t_any)] = true

    var raw_tags: String = String(tpl.get("province_tags", "all"))
    var tpl_tags: PackedStringArray = _split_tags_semicolon(raw_tags)
    if tpl_tags.is_empty():
        return true

    for t_any in tpl_tags:
        var t: String = String(t_any)
        if t == "all":
            return true
        if city_set.has(t):
            return true

    return false


func _make_escort_offer_seed(city_id: String) -> int:
    var base: String = "%s|%s|%d" % [escort_offer_seed_salt, city_id, int(day)]
    return int(hash(base))


func _pick_weighted_escort_template(pool: Array[Dictionary], rng: RandomNumberGenerator) -> Dictionary:
    var total_weight: float = 0.0
    for tpl_any in pool:
        var tpl: Dictionary = tpl_any
        total_weight += maxf(0.0, float(tpl.get("weight", 1.0)))

    if total_weight <= 0.0:
        if pool.is_empty():
            return {}
        return pool[rng.randi_range(0, pool.size() - 1)]

    var roll: float = rng.randf_range(0.0, total_weight)
    var acc: float = 0.0
    for tpl_any in pool:
        var tpl: Dictionary = tpl_any
        acc += maxf(0.0, float(tpl.get("weight", 1.0)))
        if roll <= acc:
            return tpl

    return pool.back()


func _build_escort_offer_from_template(tpl: Dictionary, city_id: String) -> Dictionary:
    var offer: Dictionary = {}
    offer["offer_id"] = "%s@%s@%d" % [String(tpl.get("escort_id", "")), city_id, int(day)]
    offer["escort_id"] = String(tpl.get("escort_id", ""))
    offer["name_ja"] = String(tpl.get("name_ja", "護衛"))
    offer["rank"] = String(tpl.get("rank", "common"))
    offer["base_fee"] = float(tpl.get("base_fee", 0.0))
    offer["bandit_reduce"] = float(tpl.get("bandit_reduce", 0.0))
    offer["trait_type"] = String(tpl.get("trait_type", "none"))
    offer["trait_value"] = float(tpl.get("trait_value", 0.0))
    offer["trait_text"] = String(tpl.get("trait_text", ""))
    offer["desc_ja"] = String(tpl.get("desc_ja", ""))
    offer["city_id"] = city_id
    return offer


func _duplicate_escort_offer_array(source: Array) -> Array[Dictionary]:
    var out: Array[Dictionary] = []
    for offer_any in source:
        if offer_any is Dictionary:
            out.append((offer_any as Dictionary).duplicate(true))
    return out


func get_escort_label(level: int) -> String:
    var lv: int = _normalize_escort_level(level)
    match lv:
        1:
            return "軽護衛"
        2:
            return "中護衛"
        3:
            return "重護衛"
        _:
            return "護衛なし"

func get_escort_cost(level: int, days: int) -> float:
    var lv: int = _normalize_escort_level(level)
    var d: int = max(0, days)
    var per_day: float = 0.0

    match lv:
        1:
            per_day = escort_cost_per_day_lv1
        2:
            per_day = escort_cost_per_day_lv2
        3:
            per_day = escort_cost_per_day_lv3
        _:
            per_day = 0.0

    return per_day * float(d)

func get_escort_bandit_reduction(level: int) -> float:
    var lv: int = _normalize_escort_level(level)
    return min(1.0, float(lv) * escort_bandit_layer_reduction_per_level)

func get_escort_offer_rows(days: int) -> Array[Dictionary]:
    var rows: Array[Dictionary] = []
    var max_level: int = _effective_escort_level_max()

    for lv in range(0, max_level + 1):
        rows.append({
            "level": lv,
            "label": get_escort_label(lv),
            "days": days,
            "cost": get_escort_cost(lv, days),
            "bandit_reduction": get_escort_bandit_reduction(lv),
        })

    return rows


func clear_escort_offer_cache(city_id: String = "") -> void:
    if city_id == "":
        escort_offers_by_city.clear()
        return
    escort_offers_by_city.erase(city_id)


func generate_escort_offers_for_city(city_id: String) -> Array[Dictionary]:
    if _mr4_owner != null:
        return []
    if city_id == "":
        return []

    if escort_offer_cache_enabled and escort_offers_by_city.has(city_id):
        return _duplicate_escort_offer_array(escort_offers_by_city.get(city_id, []) as Array)

    var pool: Array[Dictionary] = []
    for tpl_any in escort_templates:
        var tpl: Dictionary = tpl_any
        if _escort_template_matches_city(tpl, city_id):
            pool.append(tpl)

    if pool.is_empty():
        return []

    var want_count: int = _get_city_escort_offer_count(city_id)
    want_count = mini(want_count, pool.size())

    var rng := RandomNumberGenerator.new()
    rng.seed = _make_escort_offer_seed(city_id)

    var remain: Array[Dictionary] = pool.duplicate(true)
    var out: Array[Dictionary] = []

    while out.size() < want_count and not remain.is_empty():
        var picked: Dictionary = _pick_weighted_escort_template(remain, rng)
        if picked.is_empty():
            break

        out.append(_build_escort_offer_from_template(picked, city_id))

        var picked_id: String = String(picked.get("escort_id", ""))
        var next_remain: Array[Dictionary] = []
        for tpl_any in remain:
            var tpl: Dictionary = tpl_any
            if String(tpl.get("escort_id", "")) != picked_id:
                next_remain.append(tpl)
        remain = next_remain

    if escort_offer_cache_enabled:
        escort_offers_by_city[city_id] = out.duplicate(true)

    return _duplicate_escort_offer_array(out)


func get_current_city_escort_offers() -> Array[Dictionary]:
    var city_id: String = String(player.get("city", ""))
    return generate_escort_offers_for_city(city_id)


func get_escort_offer_count_for_city(city_id: String) -> int:
    return _get_city_escort_offer_count(city_id)


func get_escort_level_from_offer_count(count: int) -> int:
    return _normalize_escort_level(count)


func get_escort_total_base_fee_from_offers(selected_offers: Array) -> float:
    var total: float = 0.0
    for offer_any in selected_offers:
        if not (offer_any is Dictionary):
            continue
        var offer: Dictionary = offer_any
        total += maxf(0.0, float(offer.get("base_fee", 0.0)))
    return total


func apply_escort_offer_selection(selected_offers: Array) -> bool:
    if _mr4_owner != null or is_d3a_sandbox():
        return false
    _ensure_player_integrity()

    var copied: Array = []
    for offer_any in selected_offers:
        if offer_any is Dictionary:
            copied.append((offer_any as Dictionary).duplicate(true))

    var hire_fee: float = get_escort_total_base_fee_from_offers(copied)
    if float(player.get("cash", 0.0)) < hire_fee:
        return false

    if Finance.uses_private_finance(finance_mode) and hire_fee > 0.0:
        if not _actor_boundary_payment(player, player.city, "escort_hire", hire_fee):
            return false
    player["escort_offers"] = copied
    if finance_mode == "legacy" and hire_fee > 0.0:
        var city_id: String = String(player.get("city", ""))
        var writes := [Finance.write(player, "cash", -hire_fee, true)]
        var receiver := Finance.boundary(city_id, "escort_hire")
        if cities.has(city_id):
            receiver = Finance.public_account(city_id)
            writes.append(Finance.write(cities[city_id], "funds", hire_fee, true))
            if _trace.active:
                _trace.ledger.account(city_id,"escort_income",hire_fee)
        _settle(writes, [Finance.leg(Finance.actor(player, true), receiver, hire_fee, "escort_hire")], [city_id])

    world_updated.emit()
    return true


func get_player_escort_offers() -> Array[Dictionary]:
    _ensure_player_integrity()
    return _duplicate_escort_offer_array(player.get("escort_offers", []) as Array)


func _player_arrive() -> void:
    player["enroute"] = false
    player["city"] = player["dest"]
    player["last_arrival_day"] = day
    player["arrival_day_base"] = 0
    player["escort_level"] = 0
    player["escort_offers"] = []
    generate_escort_offers_for_city(String(player.get("city", "")))
    var city_id := String(player.get("city", ""))
    _world_message("%sに到着した。" % get_city_name(city_id))
    contracts_try_auto_deliver_at(city_id)
    player_arrived.emit(city_id)
    world_updated.emit()

# ARRIVED_TODAY は列挙値の互換性のために予約値として残す。
enum MoveErr { OK, ARRIVED_TODAY, NOT_ADJACENT, LACK_CASH }

func _d3a_ready_for_action() -> bool:
    return is_d3a_sandbox() and _land != null and _land.phase == "complete" \
        and not _d3a_day_active and _d3a_stop_reason.is_empty() and _market_trial_modes_valid()


func d3a_stop_reason() -> String:
    return _d3a_stop_reason


func d3a_step_day(level: String = "off", fail_at: String = "") -> Dictionary:
    if not _d3a_ready_for_action():
        return MarketTrial.failure("sandboxが停止中です。再起動してください")
    turn = 0
    _d3a_day_active = true
    var result := step_land_trial_day(day + 1, level, fail_at)
    if not result.ok:
        _d3a_stop_reason = str(result.error) + "。sandboxを再起動してください"
        _d3a_day_active = false
        world_updated.emit()
        return MarketTrial.failure(_d3a_stop_reason)
    var arrived: bool = player.enroute and player.arrival_day == day
    if arrived:
        player.city = player.dest
        player.dest = ""
        player.enroute = false
        player.last_arrival_day = day
        player.arrival_day_base = 0
        if _player_contracts != null:
            _d3b_day_notices.append_array(_player_contracts.deliver_at_arrival(self))
        _d3a_intel.visit(self)
        _world_message("%sに到着した。" % get_city_name(player.city))
    _d3a_intel.completed_day(self)
    if _player_contracts != null:
        _player_contracts.update_boards(self)
        for notice in _d3b_day_notices:
            _d3b_publish_resolution(notice)
        if level != "off":
            result["sandbox_final_funds"] = LandTrial.funds(self)
            result["sandbox_contract_schema"] = PlayerContracts.SCHEMA
    if arrived:
        player_arrived.emit(player.city)
    day_advanced.emit(day)
    _d3a_day_active = false
    world_updated.emit()
    return result


func d3b_contract_board() -> Array:
    if _player_contracts == null or not _d3a_ready_for_action() or player.enroute:
        return []
    var offers := []
    for offer in _player_contracts.board(player.city):
        offers.append(_player_contracts.view_with_eligibility(self, offer))
    return offers


func d3b_contract_quote(id: Variant) -> Dictionary:
    if _player_contracts == null or not _d3a_ready_for_action() or player.enroute:
        return MarketTrial.failure("この状態では契約できません")
    return _player_contracts.quote_accept(self, id)


func d3b_contract_accept(id: Variant, quote: Dictionary) -> Dictionary:
    if _player_contracts == null or not _d3a_ready_for_action() or player.enroute:
        return MarketTrial.failure("この状態では契約できません")
    var result := _player_contracts.accept(self, id, quote)
    if result.ok:
        _d3a_action_revision += 1
        _world_message("契約 %d を受諾しました" % id)
        world_updated.emit()
    return result


func d3b_contract_history() -> Array:
    if _player_contracts == null or not _d3a_ready_for_action() or player.enroute:
        return []
    return _player_contracts.active_and_history(self)


func d3b_contract_cancel_quote(id: Variant) -> Dictionary:
    if _player_contracts == null or not _d3a_ready_for_action() or player.enroute:
        return MarketTrial.failure("この状態では契約を取り消せません")
    return _player_contracts.quote_cancel(self, id)


func d3b_contract_cancel(id: Variant, quote: Dictionary) -> Dictionary:
    if _player_contracts == null or not _d3a_ready_for_action() or player.enroute:
        return MarketTrial.failure("この状態では契約を取り消せません")
    var result := _player_contracts.cancel(self, id, quote)
    if result.ok:
        _d3b_publish_resolution(result.receipt)
        world_updated.emit()
    return result


func d3b_contract_checkpoint() -> Dictionary:
    if _player_contracts == null or _d3a_day_active or _land.phase != "complete" or not _d3a_stop_reason.is_empty():
        return {}
    return {"schema": PlayerContracts.SCHEMA, "economy": make_market_trial_checkpoint(),
        "contracts": _player_contracts.snapshot(), "funds": LandTrial.funds(self),
        "player": player.duplicate(true), "credit": rep_by_province.duplicate(),
        "action_revision": _d3a_action_revision}


func _d3b_publish_resolution(receipt: Dictionary) -> void:
    _d3a_action_revision += 1
    if receipt.credit_delta != 0.0:
        reputation_changed.emit(receipt.province, receipt.old_credit, receipt.credit, receipt.credit_delta, receipt.event)
    var label: String = {"DONE": "納品完了", "EXPIRED": "期限切れ", "CANCELLED": "取消"}[receipt.status]
    _world_message("契約 %d / %s / %s 信用 %+.3f" % [receipt.id, label, receipt.province, receipt.credit_delta])


func _settle_player_contract(legs: Array, staged: Dictionary = {}) -> bool:
    return _player_contracts != null and not _land.block_settlement_for_fixture \
        and Finance.settle(self, legs, staged, false)


func d3a_market_observation(city: String) -> Dictionary:
    if not is_d3a_sandbox() or _land == null:
        return {"status": "unavailable"}
    return _d3a_intel.market(self, city)


func d3a_quote_move(dest: String) -> Dictionary:
    if not _d3a_ready_for_action() or player.enroute:
        return MarketTrial.failure("移動を開始できる状態ではありません")
    var src: String = player.city
    if not cities.has(dest) or not adj.get(src, []).has(dest) or _route_days(src, dest) <= 0:
        return MarketTrial.failure("隣接する陸路を1区間選択してください")
    var used := _cargo_used(player)
    var edge := _calc_edge_travel_cost(src, dest, used)
    var available := Finance.available(self, Finance.actor(player, true))
    if used > int(player.cap) or not MarketTrial.quantity_valid(edge.total):
        return MarketTrial.failure("積載または旅費が不正です")
    if available < edge.total:
        return MarketTrial.failure("旅費が不足しています")
    return {"ok": true, "src": src, "dest": dest, "day": day, "turn": turn,
        "revision": _d3a_action_revision, "used": used, "available": available,
        "need": edge.total, "days": edge.days, "breakdown": edge}


func d3a_depart(quote: Dictionary) -> Dictionary:
    var current := d3a_quote_move(str(quote.get("dest", "")))
    if not current.ok:
        return current
    if quote != current:
        return MarketTrial.failure("見積が古くなりました。旅費を見積り直してください")
    var legs := _travel_legs(Finance.actor(player, true), current.dest, current.breakdown, "player_travel")
    if not _real_settle(legs, [current.src, "", 0, current.dest]):
        return MarketTrial.failure("旅費決済が成立しません")
    _d3a_intel.visit(self)
    player.dest = current.dest
    player.departure_day = day
    player.arrival_day = day + current.days
    player.arrival_day_base = player.arrival_day
    player.enroute = true
    _d3a_action_revision += 1
    _world_message("%sへ出発した。" % get_city_name(current.dest))
    world_updated.emit()
    return {"ok": true, "legs": legs, "arrival_day": player.arrival_day}


func can_player_move_to(dest: String, escort_level: int = 0) -> Dictionary:
    if is_d3a_sandbox():
        return d3a_quote_move(dest) if escort_level == 0 else MarketTrial.failure("護衛は対象外")
    if _is_market_trial():
        return {"ok": false, "reason": "D-1試験プロファイルでは移動できません"}
    var a: String = String(player.get("city", ""))
    if not adj.has(a) or not (dest in (adj[a] as Array)):
        return {"ok": false, "err": MoveErr.NOT_ADJACENT}
    var cap_used: int = _cargo_used(player)
    var breakdown: Dictionary = _calc_edge_travel_cost(a, dest, cap_used)
    var days: int = int(breakdown.get("days", 1))
    var escort_lv: int = _normalize_escort_level(escort_level)
    var escort_cost: float = get_escort_cost(escort_lv, days)
    var total_cost: float = float(breakdown.get("total", 0.0)) + escort_cost
    if float(player.get("cash", 0.0)) < total_cost:
        return {
            "ok": false,
            "err": MoveErr.LACK_CASH,
            "need": total_cost,
            "days": days,
            "escort_level": escort_lv,
            "escort_cost": escort_cost,
            "breakdown": breakdown
        }
    return {
        "ok": true,
        "need": total_cost,
        "days": days,
        "escort_level": escort_lv,
        "escort_cost": escort_cost,
        "breakdown": breakdown
    }

func player_move(dest: String, escort_level: int = 0) -> bool:
    if is_d3a_sandbox():
        return escort_level == 0 and d3a_depart(d3a_quote_move(dest)).ok
    if _is_market_trial():
        return false
    # 1ステップ移動も player_move_via に統一して扱う
    if bool(player.get("enroute", false)):
        return false

    var a: String = String(player.get("city", ""))
    if a == "" or dest == "":
        return false
    if not adj.has(a) or not (dest in (adj[a] as Array)):
        return false

    var path: Array[String] = [a, dest]
    return player_move_via(dest, path, escort_level)


# ---- Path & multi-hop travel (new) ----
func path_exists(a: String, b: String) -> bool:
    if a == b:
        return true
    if not adj.has(a) or not adj.has(b):
        return false
    var q: Array[String] = []
    var visited: Dictionary = {}
    q.append(a); visited[a] = true
    while q.size() > 0:
        var cur: Variant = q.pop_front()
        if String(cur) == b:
            return true
        for nb_any in adj.get(String(cur), []):
            var nb := String(nb_any)
            if not visited.has(nb):
                visited[nb] = true
                q.append(nb)
    return false

func _travel_tax_multiplier_for_city(city_id: String) -> float:
    # 大切なもの key_items.csv の効果による「通行税・関税」倍率
    var mult: float = 1.0
    if player == null:
        return mult
    var inv_any: Variant = player.get("key_items", {})
    if typeof(inv_any) != TYPE_DICTIONARY:
        return mult
    var inv: Dictionary = inv_any as Dictionary
    if inv.is_empty() or key_items.is_empty():
        return mult

    var province: String = ""
    if cities.has(city_id):
        province = String(cities[city_id].get("province", ""))

    for kid_any in inv.keys():
        var kid: String = String(kid_any)
        var count: int = int(inv.get(kid, 0))
        if count <= 0:
            continue
        if not key_items.has(kid):
            continue

        var def: Dictionary = key_items[kid] as Dictionary
        var effect_type: String = String(def.get("effect_type", "")).to_lower()
        if effect_type != "travel_tax_mult":
            continue

        var target: String = String(def.get("effect_target", ""))
        if target != "" and target != city_id and target != province:
            continue

        var value: float = float(_num(def.get("effect_value", 1.0)))
        if value <= 0.0:
            continue

        for i in range(count):
            mult *= value
    return mult

func _calc_edge_travel_cost(u: String, v: String, cap_used: int) -> Dictionary:
    # u→v を移動するときのコストをまとめて計算するヘルパー
    var days: int = _route_days(u, v)
    if days <= 0:
        days = 1

    var rank: int = 5
    if cities.has(v):
        rank = int(cities[v].get("rank", 5))
    var rank_mult: float = _rank_travel_mult(rank)

    # 宿代・馬の餌代みたいな「日数ベースのコスト」をRANKで重くする
    var travel: float = travel_cost_per_day * float(days) * rank_mult

    # 積載容量ベースの通行税・関税（価格ではなく容量）
    var cap_u: int = max(0, cap_used)
    var tax: float = travel_tax_per_cap * float(cap_u) * rank_mult
    var tax_mult: float = _travel_tax_multiplier_for_city(v)
    tax *= tax_mult

    # 既存のルート固有tollもまだ生かしておく
    var toll: float = 0.0
    if pay_toll_on_depart:
        toll = float(_route_toll(u, v))

    var total: float = travel + tax + toll

    return {
        "days": days,
        "travel": travel,
        "tax": tax,
        "toll": toll,
        "total": total,
        "rank_mult": rank_mult,
        "tax_mult": tax_mult,
    }


func _edge_cost(u: String, v: String, weight_type: String) -> float:
    var d: int = _route_days(u, v)
    var t: float = _route_toll(u, v)
    var travel: float = travel_cost_per_day * float(d)
    match weight_type:
        "cheapest":
            return travel + (t if pay_toll_on_depart else 0.0)
        "safest":
            var h: float = _route_hazard(u, v)
            var hazard_coef: float = 1.0
            return float(d) * (1.0 + hazard_coef * h)
        _:
            return float(d)

func compute_path(a: String, b: String, weight_type: String = "fastest") -> Dictionary:
    # Dijkstra
    if not path_exists(a, b):
        return {}
    var dist: Dictionary = {}
    var prev: Dictionary = {}
    var unvisited: Array[String] = []
    for k in adj.keys():
        var id := String(k)
        dist[id] = INF
        unvisited.append(id)
    dist[a] = 0.0

    while unvisited.size() > 0:
        # find u with smallest dist
        var best_idx: int = 0
        var best_val: float = 1e30
        for i in range(unvisited.size()):
            var cid := unvisited[i]
            var dv: float = float(dist.get(cid, 1e30))
            if dv < best_val:
                best_val = dv; best_idx = i
        var u: Variant = unvisited.pop_at(best_idx)
        if u == b:
            break
        for v_any in adj.get(u, []):
            var v := String(v_any)
            var alt: float = float(dist.get(u, 1e30)) + _edge_cost(u, v, weight_type)
            if alt < float(dist.get(v, 1e30)):
                dist[v] = alt
                prev[v] = u

    if not prev.has(b) and a != b:
        return {}

    # Build path from a to b
    var path: Array[String] = []
    var cur := b
    path.append(cur)
    while prev.has(cur):
        cur = String(prev[cur])
        path.append(cur)
    path.reverse()

    # Aggregate stats
    var days: int = 0
    var toll: float = 0.0
    var hazard_sum: float = 0.0
    var edges: int = 0
    for i in range(path.size() - 1):
        var u2 := path[i]
        var v2 := path[i + 1]
        days += _route_days(u2, v2)
        toll += _route_toll(u2, v2)
        hazard_sum += _route_hazard(u2, v2)
        edges += 1
    var travel_cost_total: float = travel_cost_per_day * float(days)
    return {
        "path": path,
        "days": days,
        "toll": (toll if pay_toll_on_depart else 0.0),
        "travel_cost": travel_cost_total,
        "hazard": (hazard_sum / float(max(1, edges))),
        "score": float(dist.get(b, float(days)))
    }

func player_move_via(dest: String, path: Array[String], escort_level: int = 0) -> bool:
    if is_d3a_sandbox():
        return path == [player.city, dest] and player_move(dest, escort_level)
    if _is_market_trial():
        return false
    if bool(player.get("enroute", false)):
        return false
    if path.size() < 2:
        return false
    if String(path.front()) != String(player.get("city", "")) or String(path.back()) != dest:
        return false

    var escort_lv: int = _normalize_escort_level(escort_level)

    # 現在の積載量をもとに、各辺のコストを集計
    var cap_used: int = _cargo_used(player)

    var days_total: int = 0
    var total_cost: float = 0.0
    var per_city_cost: Dictionary = {}  # city_id -> float
    var travel_legs := []
    var public_travel := {}

    for i in range(path.size() - 1):
        var u := String(path[i])
        var v := String(path[i + 1])

        var edge_cost: Dictionary = _calc_edge_travel_cost(u, v, cap_used)
        var d_edge: int = int(edge_cost.get("days", 0))
        var c_edge: float = float(edge_cost.get("total", 0.0))

        days_total += d_edge
        total_cost += c_edge
        per_city_cost[v] = float(per_city_cost.get(v, 0.0)) + c_edge
        if Finance.uses_private_finance(finance_mode):
            travel_legs.append_array(_travel_legs(Finance.actor(player, true), v, edge_cost, "player_travel"))
            public_travel[v] = public_travel.get(v, 0.0) + edge_cost.tax + edge_cost.toll

    if days_total <= 0:
        return false

    var escort_cost: float = get_escort_cost(escort_lv, days_total)
    total_cost += escort_cost

    if float(player.get("cash", 0.0)) < total_cost:
        return false

    var src := String(player.get("city", ""))
    if Finance.uses_private_finance(finance_mode):
        travel_legs.append(Finance.leg(Finance.actor(player, true), Finance.private_account(src),
            escort_cost, "escort_travel"))
        if not _real_settle(travel_legs, [src, "", 0, dest]):
            return false
        if _trace.active:
            for cid in public_travel:
                _trace.ledger.account(cid, "travel_income", public_travel[cid])
    else:
        # 各ステップの到着側へ旅費を配分し、追加護衛費は未管理相手へ支払う。
        var writes := [Finance.write(player, "cash", -total_cost)]
        var legs := [Finance.leg(Finance.actor(player, true), Finance.boundary(src, "escort_travel"), escort_cost, "escort_travel")]
        for cid in per_city_cost:
            var receiver := Finance.boundary(cid, "travel")
            if cities.has(cid):
                receiver = Finance.public_account(cid)
                writes.append(Finance.write(cities[cid], "funds", per_city_cost[cid], true))
            legs.append(Finance.leg(Finance.actor(player, true), receiver, per_city_cost[cid], "player_travel"))
        if not _settle(writes, legs, [src, "", 0, dest]):
            return false
        if _trace.active:
            for cid in per_city_cost:
                if cities.has(cid):
                    _trace.ledger.account(cid,"travel_income",per_city_cost[cid])

    clear_escort_offer_cache(src)

    # 出発
    player["escort_level"] = escort_lv
    player["dest"] = dest
    player["arrival_day"] = day + days_total
    player["arrival_day_base"] = int(player["arrival_day"])
    player["enroute"] = true
    world_updated.emit()
    return true


func d3a_quantities() -> Dictionary:
    var quantities := LandTrial.quantities(self)
    for pid in player.cargo:
        quantities[pid] = quantities.get(pid, 0.0) + player.cargo[pid]
    return quantities


func _d3a_trade_quote(direction: String, pid: String) -> Dictionary:
    if not _d3a_ready_for_action() or player.enroute:
        return MarketTrial.failure("移動中または停止中は売買できません")
    if not direction in ["buy", "sell"] or not products.has(pid):
        return MarketTrial.failure("取引方向または商品が対象外です")
    var city: String = player.city
    var market: Dictionary = stock[city].get(pid, {})
    var registered := not market.is_empty()
    var selling := direction == "sell"
    var current_stock: float = market.get("qty", 0.0)
    var carry: int = player.cargo.get(pid, 0)
    var reserved_in_market := 0 # D-2 removes entrusted goods at pickup; relay reservations are warehouse space.
    var present := maxi(0, floori(current_stock) - reserved_in_market)
    var room := maxi(0, int(player.cap) - _cargo_used(player))
    var capacity := floori(float(room) / int(products[pid].size))
    var acceptance := 0
    var basis: Dictionary = {}
    if selling:
        if not _land.forecast.get(city, {}).has(pid):
            return MarketTrial.failure("有効な受入予測がありません。最初の完了日まで待機してください")
        basis = _land.basis(self, city, pid, _classified_incoming_cargo())
        acceptance = _land.acceptance(self, city, pid)
    elif not registered:
        return MarketTrial.failure("市場未登録のため購入できません")
    var price_unit := get_bid_price(city, pid) if selling else get_ask_price(city, pid)
    if not MarketTrial.quantity_valid(price_unit) or price_unit <= 0.0:
        return MarketTrial.failure("有効な相場がありません")
    var rate := get_trade_tax_rate(city) if selling else 0.0
    var payer := Finance.private_account(city) if selling else Finance.actor(player, true)
    var funds := Finance.available(self, payer)
    var physical := mini(carry, acceptance) if selling else mini(present, capacity)
    var limit := Finance.affordable_quantity(funds, 0.0, price_unit, physical)
    var reason := ""
    if limit == 0:
        if selling:
            reason = "貨物がありません" if carry == 0 else ("市場の受入枠がありません" if acceptance == 0 else "都市民間資金が不足しています")
        else:
            reason = "販売できる現物がありません" if present == 0 else ("積載枠がありません" if capacity == 0 else "所持金が不足しています")
    var gross := price_unit * limit
    return {"ok": true, "direction": direction, "city": city, "pid": pid, "day": day, "turn": turn,
        "revision": _d3a_action_revision, "registered": registered, "limit": limit, "physical": physical,
        "qty_market": current_stock, "present": present, "reserved_in_market": reserved_in_market,
        "capacity_limit": capacity, "carry": carry, "acceptance": acceptance if selling else null,
        "acceptance_target": basis.get("acceptance_target"), "confirmed": basis.get("incoming_confirmed"),
        "provisional": basis.get("incoming_provisional"), "unit_price": price_unit,
        "tax_rate": rate, "funds": funds, "gross": gross, "tax": gross * rate, "net": gross * (1.0 - rate),
        "reason": reason}


func d3a_trade(direction: String, pid: String, quantity: Variant, quote: Dictionary) -> Dictionary:
    var current := _d3a_trade_quote(direction, pid)
    if not current.ok:
        return current
    if current != quote:
        return MarketTrial.failure("見積が古くなりました。売買条件を取得し直してください")
    if not quantity is int or quantity <= 0 or quantity > current.limit:
        return MarketTrial.failure(str(current.reason) if not current.reason.is_empty() else "数量は見積上限以内の正の整数にしてください")
    var qty: int = quantity
    var city: String = current.city
    var selling := direction == "sell"
    var next_stock: float = current.qty_market + (qty if selling else -qty)
    var next_carry: int = current.carry + (-qty if selling else qty)
    if not MarketTrial.quantity_valid(next_stock) or next_carry < 0:
        return MarketTrial.failure("取引後の数量が不正です")
    var provenance := {}
    if _player_contracts != null:
        provenance = _player_contracts.remove_cargo(self, pid, qty) if selling else _player_contracts.purchase_cargo(self, pid, qty, city)
        if provenance.is_empty():
            return MarketTrial.failure("貨物の取得都市を確認できません")
    var gross: float = current.unit_price * qty
    var tax: float = gross * current.tax_rate
    var legs := _market_sale_legs(player, city, gross, tax) if selling else [
        Finance.leg(Finance.actor(player, true), Finance.private_account(city), gross, "market_purchase")]
    if not _real_settle(legs, [city, pid, qty]):
        return MarketTrial.failure("売買決済が成立しません")
    # All remaining updates act on validated native dictionaries and catalog rows.
    if next_carry == 0:
        player.cargo.erase(pid)
    else:
        player.cargo[pid] = next_carry
    if _player_contracts != null:
        _player_contracts.commit_origins(pid, provenance)
    if current.registered:
        stock[city][pid].qty = next_stock
    else:
        _market_trial.register_market(city, pid, next_stock, stock, price)
    _d3a_action_revision += 1
    _world_message("%s %s %d個" % ["売却" if selling else "購入", get_product_name(pid), qty])
    player_trade_completed.emit(direction, city, pid, qty)
    world_updated.emit()
    return {"ok": true, "gross": gross, "tax": tax, "net": gross - tax, "qty": qty, "legs": legs}


func quote_player_trade(direction: String, pid: String) -> Dictionary:
    if is_d3a_sandbox():
        return _d3a_trade_quote(direction, pid)
    if _is_market_trial():
        return {"ok": false, "reason": "D-1試験プロファイルでは売買できません"}
    var city: String = player.get("city", "")
    if player.get("enroute", false) or not cities.has(city) or not products.has(pid) or direction not in ["buy", "sell"]:
        return {}
    var market_qty: float = stock.get(city, {}).get(pid, {}).get("qty", 0.0)
    var carry: int = player.cargo.get(pid, 0)
    var sell := direction == "sell"
    var unit_price := get_bid_price(city,pid) if sell else get_ask_price(city,pid)
    if not is_finite(unit_price) or unit_price < 0.0 or not is_finite(get_mid_price(city,pid)):
        return {}
    var free := maxi(0, int(player.cap) - _cargo_used(player))
    var size := maxi(1, int(products[pid].size))
    var physical := mini(maxi(0, floori(market_qty)), floori(float(free) / size))
    if sell:
        physical = carry
    if carry > 0 and _is_perishable(pid) and (not cargo_lots.has(pid) or _lots_total(pid) != carry):
        return {}
    var payer := Finance.private_account(city) if sell else Finance.actor(player, true)
    var funds := Finance.available(self, payer)
    var limit := Finance.affordable_quantity(funds, 0.0, unit_price, physical)
    return {"direction":direction,"city":city,"pid":pid,"day":day,"turn":turn,
        "limit":limit,"physical":physical,"qty_market":market_qty,"carry":carry,
        "unit_price":unit_price,"tax_rate":get_trade_tax_rate(city),"funds":funds,
        "reason":"insufficient_funds" if limit < physical else ""}

func _check_finite_player_trade(direction: String, pid: String, qty: int, quoted: Dictionary) -> bool:
    var current := quote_player_trade(direction, pid)
    if current.is_empty() or qty <= 0:
        return false
    var payer := Finance.private_account(current.city) if direction == "sell" else Finance.actor(player, true)
    var reason := ""
    if not quoted.is_empty() and quoted != current:
        reason = "stale_quote"
    elif qty > current.limit:
        reason = "insufficient_funds" if qty <= current.physical else "insufficient_goods_or_capacity"
    if not reason.is_empty():
        _finite_diagnostic("player_" + direction, "execution", payer, current.city, pid,
            qty, current.limit, 0, current.unit_price, 0.0, "", reason)
        return false
    return true

func player_buy(pid: String, qty: int, quoted: Dictionary = {}) -> bool:
    if is_d3a_sandbox():
        return d3a_trade("buy", pid, qty, quoted).ok
    if _is_market_trial():
        return false
    if finance_mode == "finite" and not _check_finite_player_trade("buy",pid,qty,quoted):
        return false
    if bool(player.get("enroute", false)):
        return false
    var city: String = String(player.get("city", ""))
    if not stock.has(city) or not stock[city].has(pid):
        return false
    var price_u: float = get_ask_price(city, pid)
    var avail: float = float(stock[city][pid]["qty"])
    if finance_mode != "finite":
        qty = clamp(qty, 1, int(avail))
        var unit_size: int = int(products[pid].get("size", 1))
        var free_cap: int = max(0, int(player["cap"]) - _cargo_used(player))
        var max_by_cap: int = free_cap / max(1, unit_size)
        qty = min(qty, max_by_cap)
        var can_spend: float = float(player["cash"]) / price_u
        qty = min(qty, int(floor(can_spend)))
    if qty <= 0:
        return false
    if not _actor_boundary_payment(player, city, "market_purchase", float(qty) * price_u, [city, pid, qty]):
        return false
    stock[city][pid]["qty"] = float(stock[city][pid]["qty"]) - float(qty)
    player["cargo"][pid] = int(player["cargo"].get(pid, 0)) + qty
    if _trace.active:
        _trace.ledger.product(city,pid,"player_buy",qty)
        _trace.ledger.value(city,"player_purchase_value",qty * price_u)
    _lots_add(pid, qty)
    _update_price_for(city, pid)
    player_trade_completed.emit("buy", city, pid, qty)
    world_updated.emit()
    return true

func player_sell(pid: String, qty: int, quoted: Dictionary = {}) -> bool:
    if is_d3a_sandbox():
        return d3a_trade("sell", pid, qty, quoted).ok
    if _is_market_trial():
        return false
    if finance_mode == "finite" and not _check_finite_player_trade("sell",pid,qty,quoted):
        return false
    if bool(player.get("enroute", false)):
        return false
    var have: int = int(player["cargo"].get(pid, 0))
    qty = clamp(qty, 1, have)
    if qty <= 0:
        return false

    var city: String = String(player.get("city", ""))

    # 1) 売却単価は在庫反映の前に確定（スリッページを過度にしない）
    var unit_price: float = get_bid_price(city, pid)
    var gross: float = float(qty) * unit_price
    var tax: float = gross * get_trade_tax_rate(city)
    if not _market_finance(player, city, pid, qty, gross, tax):
        return false

    # 2) プレイヤーの手持ちから控除（生鮮はロット整合）
    if _is_perishable(pid):
        _lots_take(pid, qty)
        player["cargo"][pid] = int(_lots_total(pid))
    else:
        player["cargo"][pid] = have - qty

    # 3) 市場側は「流入」として処理（不足分は即時消費＝backlog 吸収）
    _ensure_stock_record(city, pid)
    _add_stock_inflow(city, pid, float(qty))

    # 4) 価格更新・通知
    if _trace.active:
        _trace.ledger.product(city,pid,"player_sell",qty)
        _trace.ledger.value(city,"player_sale_value",gross)
        _trace.ledger.account(city,"player_sale_tax",tax)
    _update_price_for(city, pid)
    player_trade_completed.emit("sell", city, pid, qty)
    world_updated.emit()
    return true


# === Calendar constants ===
@export var DAYS_PER_MONTH: int = 30
@export var MONTHS_PER_YEAR: int = 12
var DAYS_PER_YEAR: int = DAYS_PER_MONTH * MONTHS_PER_YEAR

@export var start_month: int = 5          # 初期開始「月」（1..12）
@export var start_dom:   int = 1          # 初期開始「日」（1..DAYS_PER_MONTH）

func _calc_day_index_for_start(month: int, dom: int) -> int:
    var m: int = clampi(month, 1, MONTHS_PER_YEAR)
    var d: int = clampi(dom, 1, DAYS_PER_MONTH)
    # 年は常に1年目開始想定：Day0＝1/1
    return (m - 1) * DAYS_PER_MONTH + (d - 1)

# day は従来どおり「通算日」。0スタート想定（Day 0 ＝ 1年1月1日）
func get_calendar(day_idx: int = -1) -> Dictionary:
    var d: int = (day if day_idx < 0 else day_idx)
    var y: int = floori(float(d) / float(DAYS_PER_YEAR)) + 1
    var m: int = floori(float(d % DAYS_PER_YEAR) / float(DAYS_PER_MONTH)) + 1
    var dm: int = (d % DAYS_PER_MONTH) + 1
    return {"year": y, "month": m, "day": dm}

func format_date(day_idx: int = -1) -> String:
    var c := get_calendar(day_idx)
    return "%d年%02d月%02d日" % [int(c.get("year", 0)), int(c.get("month", 0)), int(c.get("day", 0))]

# 月→係数
func _month_supply_multiplier(month: int) -> float:
    if monthly_supply_mult.size() >= 12 and month >= 1 and month <= 12:
        return float(monthly_supply_mult[month - 1])
    return 1.0

# 月→季節タグ
func _season_of_month(m: int) -> String:
    if m == 12 or m == 1 or m == 2: return "winter"
    if m >= 3 and m <= 5: return "spring"
    if m >= 6 and m <= 8: return "summer"
    return "autumn"

# 季節→係数
func _season_supply_multiplier(month: int) -> float:
    var tag := _season_of_month(month)
    return float(season_supply_mult.get(tag, 1.0))

# 品目×月の生産係数（1.0=平常）。月は1..12
func _prod_month_multiplier(pid: String, month: int) -> float:
    var m : float = clamp(month, 1, 12)

    # 例）要件：
    # - 小麦（PR003）：5–9月に生産大（1.8）、それ以外は備蓄程度（0.15）
    # - タラ（PR005）：冬（12–2月）に漁が立つ（1.6）、他は控えめ（0.6）
    var table := {
        "PR003": [0.05, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0, 0.2, 0.15, 0.1],
        "PR005": [1.0, 1.0, 0.60, 0.60, 0.50, 0.40, 0.50, 0.60, 0.60, 0.60, 0.60, 1.0],
    }

    if table.has(pid):
        var arr: Array = table[pid]
        return float(arr[m - 1])

    # それ以外は平常
    return 1.0


# ==== Config / State ====
@export var enable_stalls := false
@export var enable_fairs := false
@export var enable_player_decay: bool = true
@export var log_decay_debug: bool = false  # プレイヤー在庫の劣化ログ（デバッグ）
@export var perishable_categories := ["fish","meat","food"]
@export var player_decay_default_rate: float = 0.20
@export var player_decay_grace_default: int = 0
var product_category := {}
var product_decay_cfg := {}
var cargo_lots := {}            # pid -> [ {"qty": int, "age": int}, ... ]

@export var stall_commission := 0.06      # 委託手数料（売上の%）
@export var stall_fee_per_day := 0.5      # 屋台/場所代（日額）
@export var stall_base_rate := 1.0        # 基準販売速度（不足=1で1個/日が目安）

var player_home_city: String = "RE0001"

# 委託在庫: {city: {pid: {"qty":int,"price_mult":float,"days_left":int,"boost":float}}}
var stalls: Dictionary = {}

# 定期市スケジュールと開催中ブースト
var fair_schedule := {
    "RE0003": [ {"start":30,"duration":3,"fee":5.0,"boost":2.0} ],
}
var fair_active := {}  # {city: {"days_left":int,"boost":float}}

signal stall_sold(city_id: String, product_id: String, qty: int, unit_price: float, gross: float, tax: float, commission: float, fee: float)
signal player_decay_event(pid: String, lost_qty: int, flavor: String)
func consign(city: String, pid: String, qty: int, price_mult := 1.0, days := 10, boost := 1.0) -> bool:
    if _is_market_trial():
        return false
    if not enable_stalls or qty <= 0:
        return false
    if finance_mode == "finite":
        if not cities.has(city) or not products.has(pid) or days <= 0 or not is_finite(price_mult) or price_mult < 0.0 or not is_finite(boost) or boost < 0.0:
            return false
        if _is_perishable(pid) and (not cargo_lots.has(pid) or _lots_total(pid) != player.cargo.get(pid,0)):
            return false
    var cargo := player.get("cargo", {}) as Dictionary
    var have := int(cargo.get(pid, 0))
    qty = min(qty, have)
    if qty <= 0: return false
    if _is_perishable(pid):
        _lots_take(pid, qty)
        cargo[pid] = int(_lots_total(pid))
    else:
        cargo[pid] = have - qty  # 手持ちから引く

    if not stalls.has(city): stalls[city] = {}
    var c := stalls[city] as Dictionary
    if not c.has(pid):
        c[pid] = {"qty":0, "price_mult":price_mult, "days_left":days, "boost":boost}
    var s := c[pid] as Dictionary
    s["qty"] = int(s["qty"]) + qty
    s["price_mult"] = float(price_mult)
    s["days_left"] = max(int(s["days_left"]), int(days))
    s["boost"] = max(float(s["boost"]), float(boost))
    return true

func join_fair(city: String) -> bool:
    if _mr4_owner != null or is_d3a_sandbox():
        return false
    if not enable_fairs: return false
    var entries := fair_schedule.get(city, []) as Array
    for e in entries:
        if int(e["start"]) == day:  # 当日参加
            var fee := float(e["fee"])
            var cash := float(player.get("cash", 0.0))
            if cash < fee: return false
            if not _actor_boundary_payment(player, city, "fair_fee", fee):
                return false
            fair_active[city] = {"days_left": int(e["duration"]), "boost": float(e["boost"])}
            _log("FairJoin: %s fee=%.1f" % [city, fee])
            return true
    return false

# ==== Day tick hooks ====
func _tick_fairs() -> void:
    if fair_active.is_empty(): return
    for city in fair_active.keys():
        fair_active[city]["days_left"] = int(fair_active[city]["days_left"]) - 1
    for city in fair_active.keys():
        if int(fair_active[city]["days_left"]) <= 0:
            fair_active.erase(city)



func _process_auto_sales() -> void:
    if not enable_stalls or stalls.is_empty(): return
    for city in stalls.keys():
        var by_pid: Dictionary = stalls[city] as Dictionary
        for pid in by_pid.keys():
            var s: Dictionary = by_pid[pid] as Dictionary
            var q: int = int(s["qty"])
            if q <= 0: continue

            var st: Dictionary = stock.get(city, {}).get(pid, {}) as Dictionary
            var target: float = max(1.0, float(st.get("target", 1)))
            var cur: float = float(st.get("stock_qty", st.get("qty", 0)))
            var shortage: float = clamp(1.0 - cur / target, 0.0, 1.2)

            var boost: float = float(s["boost"])
            if fair_active.has(city):
                boost *= float((fair_active[city] as Dictionary).get("boost", 1.0))

            var base_rate: float = float(stall_base_rate) * (0.3 + shortage) * boost
            var sell: int = clampi(roundi(base_rate * (0.7 + randf() * 0.6)), 0, q)
            var unit_price: float = min(get_ask_price(city, pid), get_bid_price(city, pid) * float(s["price_mult"]))

            var requested := sell
            var city_limit := sell
            if finance_mode == "finite" and sell > 0:
                var market := Finance.private_account(city)
                if not is_finite(unit_price) or unit_price < 0.0 or not is_finite(stall_fee_per_day) or stall_fee_per_day < 0.0 or not is_finite(stall_commission) or stall_commission < 0.0:
                    s["days_left"] = int(s["days_left"]) - 1
                    _finite_diagnostic("stall", "execution", market, city, pid, sell, 0, 0,
                        unit_price, stall_fee_per_day, "", "invalid_cost")
                    continue
                city_limit = Finance.affordable_quantity(Finance.available(self, market), 0.0, unit_price, sell)
                sell = city_limit
                var net_unit := unit_price * (1.0 - get_trade_tax_rate(city) - stall_commission)
                if net_unit < 0.0:
                    sell = Finance.affordable_quantity(float(player.cash), stall_fee_per_day, -net_unit, sell)
                elif float(player.cash) + sell * net_unit + Finance.ROUNDING_TOLERANCE < stall_fee_per_day:
                    sell = 0
                if sell == 0:
                    _finite_stall_diagnostics(city, pid, requested, city_limit, sell, 0, unit_price)
            if sell <= 0 or finance_mode == "legacy" or finance_mode == "finite":
                s["days_left"] = int(s["days_left"]) - 1
            if sell <= 0: continue

            var gross: float = unit_price * float(sell)
            var tax: float = gross * get_trade_tax_rate(city)
            var commission: float = gross * stall_commission
            var fee: float = stall_fee_per_day
            var market := _trade_payment(city, "stall_buyer")
            var legs := [
                Finance.leg(market, Finance.actor(player, true), gross - tax, "stall_sale"),
                Finance.leg(market, Finance.public_account(city, "treasury"), tax, "stall_tax"),
                Finance.leg(Finance.actor(player, true), _trade_payment(city, "stall_commission"), commission, "stall_commission"),
                Finance.leg(Finance.actor(player, true), _trade_payment(city, "stall_fee"), fee, "stall_fee")]
            if Finance.uses_private_finance(finance_mode):
                var settled := _real_settle(legs, [city, pid, sell], {}, true)
                if finance_mode == "finite":
                    _finite_stall_diagnostics(city, pid, requested, city_limit, sell,
                        sell if settled else 0, unit_price, "" if settled else "settlement_failed")
                if not settled:
                    continue
                if finance_mode != "finite":
                    s["days_left"] = int(s["days_left"]) - 1
            elif not _settle([Finance.write(cities[city], "treasury", tax, true),
                    Finance.write(player, "cash", gross - tax - commission - fee, true)], legs, [city, pid, sell]):
                continue

            s["qty"] = q - sell
            if _trace.active:
                _trace.ledger.product(city,pid,"stall_sold",sell)
                _trace.ledger.value(city,"stall_sale_value",gross)
                _trace.ledger.account(city,"stall_tax",tax)
            stall_sold.emit(city, pid, sell, unit_price, gross, tax, commission, fee)
            _log("StallSold: %s %s x%d @%.1f (net %.1f)" % [city, pid, sell, unit_price, gross - tax - commission - fee])

        for k in by_pid.keys():
            var ss: Dictionary = by_pid[k] as Dictionary
            if int(ss["qty"]) <= 0 or int(ss["days_left"]) <= 0:
                if _trace.active:
                    _trace.ledger.product(city,k,"stall_expired",maxi(0,int(ss.qty)))
                by_pid.erase(k)
    for c in stalls.keys():
        if (stalls[c] as Dictionary).is_empty():
            stalls.erase(c)


func _finite_stall_diagnostics(city: String, pid: String, requested: int, city_limit: int,
        payable: int, executed: int, unit_price: float, reason: String = "") -> void:
    if city_limit < requested:
        _finite_diagnostic("stall", "execution", Finance.private_account(city), city, pid,
            requested, city_limit, executed, unit_price, 0.0)
    if payable < city_limit or not reason.is_empty():
        _finite_diagnostic("stall", "execution", Finance.actor(player, true), city, pid,
            city_limit, payable, executed, unit_price, stall_fee_per_day, "", reason)

# step_one_day() の末尾あたりに呼び出し
# _apply_supply_events(day) の後あたりが分かりやすいです
#   if enable_fairs: _tick_fairs()
#   if enable_stalls: _process_auto_sales()

func _is_perishable(pid: String) -> bool:
    if _has_land_transport():
        return products.get(pid, {}).get("decay_review") == "H"
    var cat: String = String(product_category.get(pid, "general"))
    var cfg: Dictionary = product_decay_cfg.get(pid, {}) as Dictionary
    var decay_on: bool = float(cfg.get("rate", 0.0)) > 0.0
    return decay_on or (cat in perishable_categories)

func _lots_add(pid: String, qty: int) -> void:
    if qty <= 0: return
    if not _is_perishable(pid): return
    if not cargo_lots.has(pid): cargo_lots[pid] = []
    var arr: Array = cargo_lots[pid] as Array
    arr.append({"qty": int(qty), "age": 0})
    cargo_lots[pid] = arr

func _lots_take(pid: String, qty: int) -> int:
    if qty <= 0: return 0
    if not cargo_lots.has(pid): return 0
    var arr: Array = cargo_lots[pid] as Array
    var remain: int = int(qty)
    var i: int = 0
    while i < arr.size() and remain > 0:
        var lot: Dictionary = arr[i]
        var take: int = min(int(lot.get("qty", 0)), remain)
        lot["qty"] = int(lot.get("qty", 0)) - take
        remain -= take
        if int(lot["qty"]) <= 0:
            arr.remove_at(i)
        else:
            arr[i] = lot
            i += 1
    cargo_lots[pid] = arr
    return qty - remain

func _lots_total(pid: String) -> int:
    if not cargo_lots.has(pid): return int(player.get("cargo", {}).get(pid, 0))
    var s: int = 0
    for lot in cargo_lots[pid]:
        s += int((lot as Dictionary).get("qty", 0))
    return s

func _apply_player_decay() -> void:
     # プレイヤー在庫の劣化処理（ロット単位）
     # ・ロット年齢を進め、猶予(grace)日を超えたら rate で減衰
     # ・商品ごとの合計が 0 になった場合のみ通知シグナルを発火
     for pid in cargo_lots.keys():
         if not _is_perishable(pid):
             continue
         var cfg: Dictionary = product_decay_cfg.get(pid, {"rate": player_decay_default_rate, "grace": player_decay_grace_default})
         var rate: float = float(cfg.get("rate", 0.0))
         var grace: int = int(cfg.get("grace", 0))
         if rate <= 0.0:
             continue

         var before_total: int = _lots_total(pid)
         var lots: Array = cargo_lots.get(pid, [])
         var i := 0
         while i < lots.size():
             var lot: Dictionary = lots[i]
             lot["age"] = int(lot.get("age", 0)) + 1
             var qty0: int = int(lot.get("qty", 0))
             if int(lot["age"]) > grace and qty0 > 0:
                 var q1 := WarehouseSystem.fresh_quantity(qty0, lot.age, rate, grace)
                 if log_decay_debug and q1 != qty0:
                     _log("Decay %s: age %d qty %d -> %d" % [pid, int(lot["age"]), qty0, q1])
                 lot["qty"] = q1
             if int(lot.get("qty", 0)) <= 0:
                 lots.remove_at(i)
             else:
                 lots[i] = lot
                 i += 1

         cargo_lots[pid] = lots
         var after_total: int = _lots_total(pid)
         if _trace.active:
             _trace.ledger.product(player.get("city",""),pid,"decay_loss",int(player.get("cargo",{}).get(pid,0)) - after_total)
         if after_total > 0:
             player["cargo"][pid] = after_total
         else:
             # 0 になった：消失通知（その日の合計ロスは before_total）
             if (player.get("cargo", {}) as Dictionary).has(pid):
                 (player["cargo"] as Dictionary).erase(pid)
             if before_total > 0:
                 var pname: String = get_product_name(pid)
                 var flavor: String = "%sは劣化して全て失われました。（-%d）" % [pname, before_total]
                 push_event(flavor)
                 if has_signal("player_decay_event"):
                     player_decay_event.emit(pid, before_total, flavor)
                 if log_decay_debug:
                     _log("PlayerDecay: %s lost %d (now 0)" % [pid, before_total])


# === Helper: name lookup & ID humanizing ===
func get_city_name(cid: String) -> String:
    return String(cities.get(cid, {}).get("name", cid))

func humanize_ids(msg: String) -> String:
    return _humanize_ids_in_text(msg)

func _humanize_ids_in_text(msg: String) -> String:
    var out := String(msg)
    for cid in cities.keys():
        out = out.replace(String(cid), get_city_name(String(cid)))
    for pid in products.keys():
        out = out.replace(String(pid), get_product_name(String(pid)))
    return out

# === Helper: route hazard & dice debug ===
func _route_key(a: String, b: String) -> String:
    var arr := [String(a), String(b)]
    arr.sort()
    return "%s-%s" % [arr[0], arr[1]]

# === Route hazard layering (CSV + dynamics) ===
func _route_key_from_route_id(route_id: String) -> String:
    return String(route_id_to_key.get(route_id, ""))

func _combine_hazard_layers(layers: Dictionary) -> float:
    var num: float = 0.0
    var den: float = 0.0
    for k in hazard_layer_weights.keys():
        var w := float(hazard_layer_weights.get(k, 1.0))
        var v: float = clamp(float(layers.get(k, 0.0)), 0.0, 1.0)
        num += v * w
        den += w
    if den <= 0.0:
        return 0.0
    return clamp(num / den, 0.0, 1.0)

func _collect_dyn_layers(key: String) -> Dictionary:
    var out: Dictionary = {}
    if not route_hazard_deltas.has(key):
        return out
    var byk: Dictionary = route_hazard_deltas[key]
    for k in byk.keys():
        var sum := 0.0
        var arr: Array = byk[k]
        var keep: Array = []
        for e in arr:
            var until_day: int = int(e.get("until", 0))
            if until_day > day:
                sum += float(e.get("val", 0.0))
                keep.append(e)
        byk[k] = keep
        out[k] = sum
    route_hazard_deltas[key] = byk
    return out

func _current_hazard_for_key(key: String) -> float:
    var base_layers: Dictionary = route_hazard_layers.get(key, {})
    var dyn_layers: Dictionary = _collect_dyn_layers(key)
    var merged: Dictionary = {}
    for k in hazard_layer_weights.keys():
        merged[k] = clamp(float(base_layers.get(k, 0.0)) + float(dyn_layers.get(k, 0.0)), 0.0, 1.0)
    return _combine_hazard_layers(merged)

func _get_current_route_layers(key: String) -> Dictionary:
    var base_layers: Dictionary = route_hazard_layers.get(key, {})
    var dyn_layers: Dictionary = _collect_dyn_layers(key)
    var merged: Dictionary = {}
    for k in hazard_layer_weights.keys():
        var v: float = float(base_layers.get(k, 0.0)) + float(dyn_layers.get(k, 0.0))
        merged[k] = clamp(v, 0.0, 1.0)
    return merged

func _apply_escort_to_layers(layers: Dictionary, escort_level: int) -> Dictionary:
    var out: Dictionary = layers.duplicate(true)
    if escort_level > 0:
        var b: float = float(out.get("bandit", 0.0))
        b = max(0.0, b - float(escort_level) * escort_bandit_layer_reduction_per_level)
        out["bandit"] = b
    return out

func _hazard_strength_for_travel_dice(layers: Dictionary) -> float:
    var h: float = 0.0
    for k in hazard_layer_weights.keys():
        h = max(h, float(layers.get(k, 0.0)))
    return clamp(h, 0.0, 1.0)

func _normalize_travel_tier(tier: String) -> String:
    var t := tier.to_lower()
    if t == "marvelous" or t == "great":
        return "good"
    if t == "critical":
        return "worst"
    return t

func set_route_layer_by_id(route_id: String, kind: String, value: float) -> void:
    var key := _route_key_from_route_id(route_id)
    if key == "":
        return
    var d: Dictionary = route_hazard_layers.get(key, {})
    d[kind] = clamp(float(value), 0.0, 1.0)
    route_hazard_layers[key] = d
    route_hazard_map[key] = _combine_hazard_layers(d)
    world_updated.emit()

func add_route_layer_delta_by_id(route_id: String, kind: String, delta: float, duration_days: int) -> void:
    var key := _route_key_from_route_id(route_id)
    if key == "":
        return
    if not route_hazard_deltas.has(key):
        route_hazard_deltas[key] = {}
    var arr: Array = route_hazard_deltas[key].get(kind, [])
    arr.append({"val": float(delta), "until": day + max(1, int(duration_days))})
    route_hazard_deltas[key][kind] = arr
    world_updated.emit()

func _route_hazard(a: String, b: String) -> float:
    var key := _route_key(a, b)
    if route_hazard_layers.size() > 0 or route_hazard_deltas.size() > 0:
        return _current_hazard_for_key(key)
    return float(route_hazard_map.get(key, 0.0))

func _dice_debug(msg: String) -> void:
    if log_event_dice:
        _log(msg)

func _classify_travel_row(r: Dictionary) -> int:
    var kind := String(r.get("kind", "none"))
    var val := float(r.get("value", 0.0))
    if kind == "none":
        return 0
    if kind == "days_delta":
        if val > 0.0: return 1   # 遅延（悪）
        if val < 0.0: return -1  # 短縮（良）
        return 0
    if kind == "cargo_loss_pct":
        if val > 0.0: return 1   # 損失（悪）
        if val < 0.0: return -1  # 回収（良）
        return 0
    return 0


# ==== Save / Load ==========================================================

func _slot_path(slot: int) -> String:
    return "user://saves/slot%02d.json" % slot

const SaveManager = preload("res://scripts/save_manager.gd")
const MasterData = preload("res://scripts/master_data.gd")
var _save := SaveManager.new()
var _master := MasterData.new()
var _save_defaults := {}
var _smart_stock_targets := {}
var save_message := ""
var last_demand_migration := {}

func _capture_save_defaults() -> void:
    var automatic_targets := {}
    if auto_target_fill_enable:
        for cid in cities:
            automatic_targets[cid] = {}
            var rank: int = cities[cid].rank
            var multiplier := _rank_consume_mult(rank)
            var safety_days := _rank_safety_days(rank)
            for pid in products:
                automatic_targets[cid][pid] = maxf(1.0, _consume_base_for(pid) * multiplier * safety_days)
    _master.capture(stock, price, history, industries_by_city, cities, products, key_items, adj, automatic_targets)
    _master.warehouses = _warehouse.definitions.duplicate(true)
    for pid in products:
        if _is_perishable(pid):
            _master.perishables[pid] = product_decay_cfg.get(pid,{}).get("rate",player_decay_default_rate)
    for src in adj:
        _master.route_days[src] = {}
        for dst in adj[src]:
            _master.route_days[src][dst] = maxi(1,_route_days(src,dst))
    _save_defaults = _extract_save_state().duplicate(true)

func _save_boundary_safe() -> bool:
    if _is_market_trial():
        return false
    if _day_in_progress or player.get("enroute", false) or debug_test_inventory_active:
        return false
    var hud = get_node_or_null("GameHUD")
    var story = get_node_or_null("Story")
    var dialog = get_node_or_null("Dialog")
    var dialog_player = get_node_or_null("DialogPlayer")
    return (hud == null or not hud.save_ui_busy()) and (story == null or not story.save_busy()) and (dialog == null or not dialog.is_dialog_mode) and (dialog_player == null or not dialog_player.save_busy())

func get_slot_summary(slot: int) -> Dictionary:
    if _is_market_trial():
        return {"exists": false, "status": "unsupported", "backup_available": false}
    var path := _slot_path(slot)
    var reader := SaveManager.new()
    var backup := not reader.read(path + ".bak").is_empty()
    if not FileAccess.file_exists(path):
        return {"exists":false,"status":"empty","backup_available":backup}
    var data := reader.read(path)
    if data.is_empty() or reader.prepare(data, _save_defaults, _master, maxi(1,turns_per_day)).is_empty():
        var status := "corrupt"
        if reader.error.begins_with("未対応"):
            status = "unsupported"
        return {"exists":true,"status":status,"backup_available":backup,"error":reader.error}
    var meta: Dictionary = data.meta
    return {"exists":true,"status":"valid","backup_available":backup,"date":meta.get("date",""),
        "day":meta.get("day",0),"city":meta.get("player_city",""),"cash":meta.get("player_cash",0)}

func save_to_slot(slot: int) -> bool:
    if not _save_boundary_safe():
        save_message = "現在の進行中は保存できません。会話・移動・待機やTEST INVを終了してください。"
        return false
    var ok := _save.write(_slot_path(slot), _make_save_payload(), _save_defaults, _master, maxi(1,turns_per_day))
    save_message = "保存しました。" if ok else _save.error
    return ok

func load_from_slot(slot: int, backup: bool = false) -> bool:
    if not _save_boundary_safe():
        save_message = "現在の進行中は読み込めません。会話・移動・待機やTEST INVを終了してください。"
        return false
    var path := _slot_path(slot)
    if backup:
        path += ".bak"
    var data := _save.read(path)
    var candidate := {}
    if not data.is_empty():
        candidate = _save.prepare(data, _save_defaults, _master, maxi(1,turns_per_day))
    if not candidate.is_empty() and candidate.order_mode in OrderSystem.DISPATCH_MODES and not enable_commission_logistics:
        _save.error = "購入注文モードには委託物流が必要です"
        candidate = {}
    if candidate.is_empty():
        save_message = _save.error
        if not backup and FileAccess.file_exists(_slot_path(slot) + ".bak"):
            save_message += "\nバックアップは読込確認画面から選択できます。"
        return false
    if not _save.migrate_demand(candidate,data.meta.get("demand_model","legacy"),demand_save_model()):
        save_message = _save.error
        return false
    var saved_trade_mode: String = data.meta.get("external_trade_mode","legacy")
    if saved_trade_mode != external_trade_mode:
        if not _save.notice.is_empty():
            _save.notice += "\n"
        _save.notice += "MAP外交易モードをセーブ設定へ復元しました（%s → %s）。" % [external_trade_mode,saved_trade_mode]
    if candidate.finance.mode != finance_mode:
        if not _save.notice.is_empty():
            _save.notice += "\n"
        _save.notice += "資金モードをセーブ設定へ復元: %s → %s" % [finance_mode, candidate.finance.mode]
    _trace.finish("load", self)
    _finance_mode = candidate.finance.mode
    _relay_mode = "off"
    _carrier_search_mode = "off"
    _carrier_search.reset()
    _carrier_efficiency_mode = "off"
    _carrier_efficiency.waits.clear()
    _relay_recovery = RelayRecovery.new()
    _warehouse.book = candidate.warehouse_book.duplicate(true)
    warehouse_mode = candidate.warehouse_mode
    private_funds_per_rank = candidate.finance.coefficient
    city_private = candidate.finance.positions
    finance_initialization = candidate.finance.initialization
    _restore_npc_recirculation(candidate.recirculation, candidate.last_stay_day)
    _restore_public_spending(candidate.public_spending, candidate.last_spending_day)
    external_trade_mode = saved_trade_mode
    _external_profile = candidate.external_trade_profile
    _external_trade = _external_profiles[_external_profile]
    _external_trade.restore_runtime(candidate.trade.multipliers,int(candidate.trade.last_trade_day))
    order_mode = candidate.order_mode
    relay_mode = candidate.relay_mode
    _orders.restore(candidate.order_book)
    _next_order_job_id = candidate.next_order_job_id
    logistics_demand_mode = candidate.logistics_demand_mode
    logistics_demand_days = candidate.logistics_demand_days
    _apply_save_payload(candidate)
    carrier_search_mode = candidate.carrier_search_mode
    if logistics_allow_empty_move:
        _carrier_search.restore(candidate.carrier_search)
    carrier_efficiency_mode = candidate.carrier_efficiency_mode
    _carrier_efficiency.waits = candidate.carrier_efficiency_waits.duplicate(true)
    last_demand_migration = _save.demand_migration.duplicate()
    pause()
    set_speed(1.0)
    var hud = get_node_or_null("GameHUD")
    if hud != null:
        hud.sync_after_save_load()
    save_message = "バックアップを読み込みました。" if backup else "読み込みました。"
    if not _save.notice.is_empty():
        save_message += "\n" + _save.notice
        _log(_save.notice)
    world_updated.emit()
    return true

func _make_save_payload() -> Dictionary:
    var meta: Dictionary = {
        "ver": SaveManager.VERSION,
        "master_revision": MasterData.REVISION,
        "game_version": game_version(),
        "demand_model": demand_save_model(),
        "demand_mode": demand_mode,
        "logistics_demand_mode": logistics_demand_mode,
        "logistics_demand_days": logistics_demand_days,
        "external_trade_mode": external_trade_mode,
        "external_trade_profile": external_trade_profile,
        "settings": {"commission":enable_commission_logistics,"empty_move":logistics_allow_empty_move,
            "same_day":logistics_depart_same_day,"turns_per_day":turns_per_day},
        "date": (format_date() if has_method("format_date") else "Day %d" % day),
        "day": day,
        "player_city": String(player.get("city","")),
        "player_cash": float(player.get("cash",0.0)),
        "saved_at": Time.get_datetime_string_from_system(),
    }
    var payload := _save.pack(meta,_extract_save_state())
    if relay_mode != "off":
        meta["relay_mode"] = relay_mode
    if carrier_search_mode != "off":
        meta["carrier_search_mode"] = carrier_search_mode
        payload.state["carrier_search"] = _carrier_search.snapshot()
    if carrier_efficiency_mode != "off":
        meta["carrier_efficiency_mode"] = carrier_efficiency_mode
        if not _carrier_efficiency.waits.is_empty():
            payload.state["carrier_efficiency_waits"] = _carrier_efficiency.waits.duplicate(true)
    meta["warehouse_mode"] = warehouse_mode
    payload.state["warehouse_book"] = get_warehouse_state()
    meta["order_mode"] = order_mode
    payload.state["order_book"] = get_order_state()
    if _next_order_job_id != 1:
        payload.state["next_order_job_id"] = _next_order_job_id
    meta["finance_mode"] = finance_mode
    meta["npc_recirculation"] = _npc_recirculation.duplicate()
    meta["public_spending"] = _public_spending.duplicate()
    payload.state["public_last_spending_day"] = _public_last_spending_day
    payload.state["npc_last_stay_day"] = _npc_last_stay_day
    if Finance.uses_private_finance(finance_mode):
        meta["finance_model"] = Finance.PRIVATE_MODEL
        payload.state["private_finance"] = {"positions":city_private,
            "coefficient":private_funds_per_rank, "initialization":finance_initialization}
    payload.state["external_trade"] = {"multipliers":_external_trade.multipliers,
        "last_trade_day":_external_trade.last_trade_day}
    return payload

func _extract_save_state() -> Dictionary:
    var city_treasury := {}
    var city_funds := {}
    for cid in cities:
        city_funds[cid] = cities[cid].funds
        if cities[cid].has("treasury"):
            city_treasury[cid] = cities[cid].treasury
    var story = get_node_or_null("Story")
    return {
        "turn": turn,
        "history": history,
        "backlog": backlog,
        "_supply_sched": _supply_sched,
        "_last_supply_day": _last_supply_day,
        "_price_reason_today": _price_reason_today,
        "_price_reason_last_day": _price_reason_last_day,
        "_price_reason_day_end": _price_reason_day_end,
        "_price_reason_day_end_day": _price_reason_day_end_day,
        "_smart_stock_targets": _smart_stock_targets,
        "stalls": stalls,
        "fair_active": fair_active,
        "route_hazard_deltas": route_hazard_deltas,
        "_contracts_last_sweep_day": _contracts_last_sweep_day,
        "intel_provinces": intel_provinces,
        "weekly_reports": weekly_reports,
        "city_treasury": city_treasury,
        "industries": _master.extract_industries(industries_by_city),
        "story": story.save_progress() if story != null else {"prologue_done":false,"prologue_step":0,"ctx_place":"","current_story_id":""},
        "traders": traders,
        "city_funds": city_funds,
        "day": day,
        "player": player,
        "cargo_lots": cargo_lots,
        "price": price,
        "stock": _master.extract_stock(stock),
        "_shortage_ema": _shortage_ema,
        "_effects_active": _effects_active,

        # 受信済みの市場情報と、次回週報の生成に必要な観測履歴。
        "weekly_market_intel": _market_weekly_intel_by_prov,
        "weekly_last_snapshot_by_prov": _last_snapshot_by_prov,
        "weekly_prev_snapshot_by_prov": _prev_snapshot_by_prov,

        # 天候（先読み）
        "_weather": {
            "start_day": _weather_forecast_start_day,
            "forecast": _weather_forecast
        },

        # --- emergency supply ---
        "_emergency_shortage_streak": _emergency_shortage_streak,
        "_emergency_last_day": _emergency_last_day,

        "supply_count_today": (supply_count_today if "supply_count_today" in self else 0),
        "supply_count_total": (supply_count_total if "supply_count_total" in self else 0),
        "supply_count_by_month": (supply_count_by_month if "supply_count_by_month" in self else {}),
        "supply_count_by_city": (supply_count_by_city if "supply_count_by_city" in self else {}),
        "supply_count_by_pid": (supply_count_by_pid if "supply_count_by_pid" in self else {}),
        "event_log": (event_log if "event_log" in self else []),

        # --- reputation / unlocks ---
        "reputation": {
            "global": rep_global,
            "by_province": rep_by_province,
            "by_city": rep_by_city,
        },
        "unlocks": {
            "city_ids": unlocked_city_ids,
        },

        # --- tutorial ---
        "tutorial": {
            "state": tutorial_state,
            "locks": tutorial_locks,
            "progress": tutorial_progress,
        },

        # --- contracts ---
        "contracts": {
            "offers": _contract_offers,
            "active": _contracts_active,
            "next_id": _contracts_next_id,
            "last_month": _contracts_last_month_key
        },
    }


func _apply_save_payload(data: Dictionary) -> void:
    # テスト所持品の積載除外と復元スナップショットはランタイム専用。
    debug_test_inventory_active = false
    _debug_capacity_exempt_cargo.clear()
    _debug_test_inventory_snapshot.clear()

    var state: Dictionary = (data.get("state", {}) as Dictionary)
    for cid in cities:
        cities[cid].funds = float(state.city_funds[cid])
        cities[cid].erase("treasury")
        if state.city_treasury.has(cid):
            cities[cid].treasury = float(state.city_treasury[cid])
    traders.assign(state.traders)
    day = state.day
    _household_observations.clear()
    _household_observation_day = -1
    _logistics_industry_by_city.clear()
    industries_by_city = state.industries
    escort_offers_by_city.clear()
    _last_roll_kind = ""
    _last_roll_value = 0
    turn = state.turn
    history = state.history
    backlog = state.backlog
    _supply_sched = state._supply_sched
    _last_supply_day = state._last_supply_day
    _price_reason_today = state._price_reason_today
    _price_reason_last_day = state._price_reason_last_day
    _price_reason_day_end = state._price_reason_day_end
    _price_reason_day_end_day = state._price_reason_day_end_day
    _smart_stock_targets = state._smart_stock_targets
    stalls = state.stalls
    fair_active = state.fair_active
    route_hazard_deltas = state.route_hazard_deltas
    _contracts_last_sweep_day = state._contracts_last_sweep_day
    intel_provinces.assign(state.intel_provinces)
    weekly_reports.assign(state.weekly_reports)
    _effects_active.assign(state._effects_active)
    supply_count_today = state.supply_count_today
    supply_count_total = state.supply_count_total
    supply_count_by_month = state.supply_count_by_month
    supply_count_by_city = state.supply_count_by_city
    supply_count_by_pid = state.supply_count_by_pid
    var old_tutorial := tutorial_state

    # 旧セーブでは空から開始し、直前のプレイ状態を持ち越さない。
    _market_weekly_intel_by_prov = state.get("weekly_market_intel", {}) as Dictionary
    _last_snapshot_by_prov = state.get("weekly_last_snapshot_by_prov", {}) as Dictionary
    _prev_snapshot_by_prov = state.get("weekly_prev_snapshot_by_prov", {}) as Dictionary

    if state.has("player"):
        player = state.get("player") as Dictionary

    # ★ここでセーブ互換や不足キーを補完
    _ensure_player_integrity()

    cargo_lots.clear()
    if state.has("cargo_lots") and state.get("cargo_lots") is Dictionary:
        cargo_lots = (state.get("cargo_lots") as Dictionary).duplicate(true)
    else:
        # 旧セーブ互換: 生鮮品の所持数から年齢0のロットを再構成する。
        var loaded_cargo := player.get("cargo", {}) as Dictionary
        for pid_any in loaded_cargo.keys():
            var pid: String = String(pid_any)
            var qty: int = max(0, int(loaded_cargo.get(pid_any, 0)))
            if qty > 0 and _is_perishable(pid):
                cargo_lots[pid] = [{"qty": qty, "age": 0}]

    price = state.price
    stock = state.stock
    _shortage_ema = state._shortage_ema
    event_log.assign(state.event_log.slice(maxi(0,state.event_log.size() - event_log_max)))

    var legacy_weather_sev: int = -1
    if state.has("_weather_severity_today"):
        legacy_weather_sev = int(state.get("_weather_severity_today", -1))

    # 天候（互換）
    _weather_forecast_start_day = day
    _weather_forecast = []
    if state.has("_weather"):
        var w: Dictionary = state.get("_weather") as Dictionary
        _weather_forecast_start_day = int(w.get("start_day", day))
        var saved_forecast: Array = w.get("forecast", []) as Array
        for forecast_any in saved_forecast:
            if forecast_any is Dictionary:
                _weather_forecast.append((forecast_any as Dictionary).duplicate(true))
    if _weather_forecast.is_empty():
        _weather_init_forecast()

    # 旧セーブ（_weather_severity_todayのみ）を軽く救済
    if state._weather.is_empty() and legacy_weather_sev >= 0:
        var legacy_sev: int = clampi(legacy_weather_sev, 0, 10)
        var legacy_state: int = WEATHER_SUNNY
        if legacy_sev >= 10:
            legacy_state = WEATHER_STORM
        elif legacy_sev >= 6:
            legacy_state = WEATHER_RAIN
        elif legacy_sev >= 3:
            legacy_state = WEATHER_CLOUDY
        override_weather_day_offset(0, legacy_state, legacy_sev, true, true)

    _emergency_shortage_streak = state._emergency_shortage_streak
    _emergency_last_day = state._emergency_last_day
    rep_global = float(state.reputation.global)
    rep_by_province = state.reputation.by_province
    rep_by_city = state.reputation.by_city
    _init_reputation()
    unlocked_city_ids = state.unlocks.city_ids

    tutorial_state = state.tutorial.state
    tutorial_locks = state.tutorial.locks
    tutorial_progress = state.tutorial.progress
    _contract_offers = state.contracts.offers
    _contracts_active.assign(state.contracts.active)
    _contracts_next_id = int(state.contracts.next_id)
    _contracts_last_month_key = state.contracts.last_month

    var story = get_node_or_null("Story")
    if story != null:
        story.restore_progress(state.story)
    city_unlocks_changed.emit(unlocked_city_ids.duplicate())
    tutorial_state_changed.emit(old_tutorial, tutorial_state)
    tutorial_locks_changed.emit(get_tutorial_locks())


func _pick_daily_event_for_tier(tier: String) -> Dictionary:
    var total: float = 0.0
    for r in _events_daily:
        var row_tier: String = String(r.get("tier", "")).to_lower()
        if row_tier != tier:
            continue
        total += float(r.get("weight", 0.0))
    if total <= 0.0:
        return {}
    var pick := randf() * total
    var acc := 0.0
    for r2 in _events_daily:
        var tr2: String = String(r2.get("tier", "")).to_lower()
        if tr2 != tier:
            continue
        acc += float(r2.get("weight", 0.0))
        if pick <= acc:
            return r2
    return {}

func _pick_travel_event_for_tier_layers(tier: String, layers: Dictionary) -> Dictionary:
    var pools: Dictionary = {} # layer -> Array[Dictionary]
    for r_any in _events_travel:
        var r: Dictionary = r_any
        var row_tier: String = String(r.get("tier", "")).to_lower()
        if row_tier != tier:
            continue
        var layer: String = String(r.get("layer", "")).to_lower()
        if layer == "":
            layer = "misc"
        if not pools.has(layer):
            pools[layer] = []
        (pools[layer] as Array).append(r)

    var layer_keys: Array[String] = []
    var layer_weights: Array[float] = []
    var total_layer: float = 0.0
    for lk_any in pools.keys():
        var lk: String = String(lk_any)
        var lv: float = float(layers.get(lk, 0.0))
        if lv <= 0.0:
            continue
        layer_keys.append(lk)
        layer_weights.append(lv)
        total_layer += lv

    if total_layer <= 0.0:
        return {}

    var pick_layer: float = randf() * total_layer
    var acc_layer: float = 0.0
    var chosen_layer: String = layer_keys[0]
    for i in range(layer_keys.size()):
        acc_layer += layer_weights[i]
        if pick_layer <= acc_layer:
            chosen_layer = layer_keys[i]
            break

    var arr: Array = pools.get(chosen_layer, [])
    if arr.size() <= 0:
        return {}

    var total: float = 0.0
    for r2_any in arr:
        total += float((r2_any as Dictionary).get("weight", 0.0))

    if total <= 0.0:
        return arr[randi() % arr.size()] as Dictionary

    var pick: float = randf() * total
    var acc: float = 0.0
    for r3_any in arr:
        acc += float((r3_any as Dictionary).get("weight", 0.0))
        if pick <= acc:
            return r3_any as Dictionary

    return arr[arr.size() - 1] as Dictionary


# ---- Weekly Report (価格スナップショット) ----
func _get_current_province() -> String:
    var cid: String = String(player.get("city", ""))
    if cid == "":
        return ""
    return String(cities.get(cid, {}).get("province", ""))
func _get_intel_provinces() -> Array[String]:
    var res: Array[String] = []
    if not intel_provinces.is_empty():
        for p_any in intel_provinces:
            var p := String(p_any)
            if p != "" and not res.has(p):
                res.append(p)
    else:
        var cur := _get_current_province()
        if cur != "" and not res.has(cur):
            res.append(cur)
    if weekly_include_world and not res.has("World (ALL)"):
        res.append("World (ALL)")
    return res
func _city_province(cid: String) -> String:
    return String(cities.get(cid, {}).get("province", ""))

# プレイヤーに可視なプロヴィンス
func _provinces_visible_to_player() -> Array[String]:
    var provs: Array[String] = []
    var cur := String(player.get("city", ""))
    if cur != "" and cities.has(cur):
        var pv := _city_province(cur)
        if pv != "":
            provs.append(pv)
    for p_any in intel_provinces:
        var p := String(p_any)
        if p != "" and not provs.has(p):
            provs.append(p)
    return provs

# ルートごとの最良商品
func _best_product_for_route(a: String, b: String) -> Dictionary:
    var best: Dictionary = {}
    var best_gain: float = -1e20
    
    for pid in products.keys():
        if not stock.has(a) or not (stock[a] as Dictionary).has(pid):
            continue
        
        var ask: float = get_ask_price(a, String(pid))
        var bid: float = get_bid_price(b, String(pid))
        
        if ask <= 0.0:
            continue
        
        var gain_abs: float = bid - ask
        var gain_pct: float = gain_abs / ask
        
        if gain_pct > 0.0 and gain_pct > best_gain:
            best_gain = gain_pct
            best = {
                "pid": String(pid),
                "ask": ask,
                "bid": bid,
                "gain_abs": gain_abs,
                "gain_pct": gain_pct
            }
    
    return best

func _top_onehop_arbitrage_in_prov(prov: String, top_n: int = 3) -> Array[Dictionary]:
    var suggestions: Array[Dictionary] = []
    var treat_all := (prov == "World (ALL)" or prov == "*" or prov == "")
    
    for r in routes:
        var a := String(r["from"])
        var b := String(r["to"])
        
        if not treat_all and (_city_province(a) != prov or _city_province(b) != prov):
            continue
        
        var days := int(r.get("days", _route_days(a, b)))
        var toll := float(r.get("toll", _route_toll(a, b)))
        
        # A→B
        var ba := _best_product_for_route(a, b)
        if not ba.is_empty():
            suggestions.append({
                "from": a,
                "to": b,
                "days": days,
                "toll": toll,
                "pid": String(ba.get("pid", "")),
                "gain_pct": float(ba.get("gain_pct", 0.0)),
                "gain_abs": float(ba.get("gain_abs", 0.0))
            })
        
        # B→A
        var bb := _best_product_for_route(b, a)
        if not bb.is_empty():
            suggestions.append({
                "from": b,
                "to": a,
                "days": days,
                "toll": toll,
                "pid": String(bb.get("pid", "")),
                "gain_pct": float(bb.get("gain_pct", 0.0)),
                "gain_abs": float(bb.get("gain_abs", 0.0))
            })
    
    # 利幅%降順ソート
    suggestions.sort_custom(func(a, b): return float(a["gain_pct"]) > float(b["gain_pct"]))
    
    # TOP-Nのみ返却
    var out: Array[Dictionary] = []
    for i in range(min(top_n, suggestions.size())):
        out.append(suggestions[i])
    
    return out

# --- Weekly report helpers (MVP++) ---
# プロヴィンス内の都市リスト
func _cities_in_province(prov: String) -> Array[String]:
    if prov == "World (ALL)":
        var all: Array[String] = []
        for k in cities.keys():
            all.append(String(k))
        return all
    
    var result: Array[String] = []
    for k in cities.keys():
        var cid := String(k)
        if String(cities.get(cid, {}).get("province", "")) == prov:
            result.append(cid)
    return result

# 価格スナップショット取得
func _snapshot_prices_for(prov: String) -> Dictionary:
    # key="cid:pid" -> {mid, cid, pid}
    var rows: Dictionary = {}
    var cids := _cities_in_province(prov)
    
    for cid in cids:
        if not price.has(cid):
            continue
        
        var pm: Dictionary = price[cid]
        for pid in pm.keys():
            var mid := float(pm[pid])
            var key := "%s:%s" % [cid, String(pid)]
            rows[key] = {
                "mid": mid,
                "cid": cid,
                "pid": String(pid)
            }
    
    return {"day": day, "rows": rows}

func _generate_weekly_reports() -> void:
    var provs := _get_intel_provinces()
    for p in provs:
        var prov := String(p)

        var cur := _make_price_snapshot_for_province(prov)
        var prev: Dictionary = _last_snapshot_by_prov.get(prov, {})
        var payload: Dictionary = {"day": day, "province": prov, "top_n": weekly_report_top_n}

        # ---- 遅延週報（ライブデータは使わない） ----
        if weekly_report_delayed_mode:
            if prev.is_empty():
                var text := "[週報（遅延）] %s （Day %d）
初回スナップショットを記録しました。来週から観測データが届きます。" % [prov, day]
                payload["text"] = text
                payload["delayed"] = true
                payload["basis_allowed"] = false
            else:
                payload["delayed"] = true
                payload["basis_allowed"] = true
                payload["obs_day"] = int(prev.get("day", day - 7))
                # basis用データは観測週のスナップショット（先週）
                var __rows_prev__: Array = prev.get("rows", [])
                var __rows_obs__: Array = []
                for __r_any__ in __rows_prev__:
                    var __r__: Dictionary = __r_any__
                    var __copy__ := __r__.duplicate(true)
                    __copy__["mid_obs"] = float(__r__.get("mid", 0.0))
                    __copy__["qty_obs"] = float(__r__.get("qty", 0.0))
                    __copy__["target_obs"] = float(__r__.get("target", 1.0))
                    __rows_obs__.append(__copy__)
                payload["rows_delayed"] = __rows_obs__
                var __watch_obs__ := _compute_watchlist_from_rows(prev.get("rows", []), weekly_report_top_n)
                payload["watch_scarcity"] = __watch_obs__.get("scarcity", [])
                payload["watch_surplus"]  = __watch_obs__.get("surplus", [])
                # 値上がり/値下がりは観測週の差分 prev2 -> prev で作る
                var prev2: Dictionary = _prev_snapshot_by_prov.get(prov, {})
                if not prev2.is_empty():
                    var diffs_obs: Array[Dictionary] = _compute_weekly_changes(prev2, prev)
                    var ups := diffs_obs.duplicate()
                    ups.sort_custom(func(a, b): return float(a["pct"]) > float(b["pct"]))
                    var dns := diffs_obs.duplicate()
                    dns.sort_custom(func(a, b): return float(a["pct"]) < float(b["pct"]))
                    var n2: int = min(weekly_report_top_n, diffs_obs.size())

                    var rise_arr: Array[Dictionary] = []
                    var fall_arr: Array[Dictionary] = []

                    for i in range(min(n2, ups.size())):
                        var e: Dictionary = ups[i]
                        var cid := String(e.get("city",""))
                        var pid := String(e.get("pid",""))
                        rise_arr.append({
                            "city": cid,
                            "city_name": String(cities.get(cid, {}).get("name", cid)),
                            "pid": pid,
                            "product_name": get_product_name(pid),
                            "pct": float(e.get("pct", 0.0)),
                            "mid": float(e.get("mid", 0.0))
                        })
                    for j in range(min(n2, dns.size())):
                        var e2: Dictionary = dns[j]
                        var cid2 := String(e2.get("city",""))
                        var pid2 := String(e2.get("pid",""))
                        fall_arr.append({
                            "city": cid2,
                            "city_name": String(cities.get(cid2, {}).get("name", cid2)),
                            "pid": pid2,
                            "product_name": get_product_name(pid2),
                            "pct": float(e2.get("pct", 0.0)),
                            "mid": float(e2.get("mid", 0.0))
                        })
                    payload["rise"] = rise_arr
                    payload["fall"] = fall_arr

                # 見出しはHUD側で生成するため簡易文言のみ
                payload["text"] = "[週報（遅延）] %s  観測Day %d / 受信Day %d" % [prov, int(payload["obs_day"]), day]
        else:
            # ---- 非遅延（通常）週報 ----
            if prev.is_empty():
                var text2 := "[週報] %s （Day %d）
初回スナップショットを記録しました。来週から増減が表示されます。" % [prov, day]
                payload["text"] = text2
                payload["basis_allowed"] = true  # ← 初週でも Basis は閲覧可に統一
                if cur.has("rows"):
                    payload["rows"] = cur["rows"]
                    var __watch_first__ := _compute_watchlist_from_rows(cur.get("rows", []), weekly_report_top_n)
                    payload["watch_scarcity"] = __watch_first__.get("scarcity", [])
                    payload["watch_surplus"]  = __watch_first__.get("surplus", [])
            else:
                # 上下トップ（prev→cur の率変化）
                var diffs: Array[Dictionary] = _compute_weekly_changes(prev, cur)
                var ups := diffs.duplicate()
                ups.sort_custom(func(a, b): return float(a["pct"]) > float(b["pct"]))
                var dns := diffs.duplicate()
                dns.sort_custom(func(a, b): return float(a["pct"]) < float(b["pct"]))
                var n2: int = min(weekly_report_top_n, diffs.size())

                var rise_arr: Array[Dictionary] = []
                var fall_arr: Array[Dictionary] = []
                for i in range(min(n2, ups.size())):
                    var e: Dictionary = ups[i]
                    var cid := String(e.get("city",""))
                    var pid := String(e.get("pid",""))
                    rise_arr.append({
                        "city": cid,
                        "city_name": String(cities.get(cid, {}).get("name", cid)),
                        "pid": pid,
                        "product_name": get_product_name(pid),
                        "pct": float(e.get("pct", 0.0)),
                        "mid": float(e.get("mid", 0.0))
                    })
                for j in range(min(n2, dns.size())):
                    var e2: Dictionary = dns[j]
                    var cid2 := String(e2.get("city",""))
                    var pid2 := String(e2.get("pid",""))
                    fall_arr.append({
                        "city": cid2,
                        "city_name": String(cities.get(cid2, {}).get("name", cid2)),
                        "pid": pid2,
                        "product_name": get_product_name(pid2),
                        "pct": float(e2.get("pct", 0.0)),
                        "mid": float(e2.get("mid", 0.0))
                    })

                var text3 := _make_weekly_summary_text(prov, prev, cur)
                payload["text"] = text3
                payload["basis_allowed"] = true
                if cur.has("rows"):
                    payload["rows"] = cur["rows"]
                payload["rise"] = rise_arr
                payload["fall"] = fall_arr
                # 追加:
                var __watch_now__ := _compute_watchlist_from_rows(cur.get("rows", []), weekly_report_top_n)
                payload["watch_scarcity"] = __watch_now__.get("scarcity", [])
                payload["watch_surplus"]  = __watch_now__.get("surplus", [])

        # スナップショット更新
        if not prev.is_empty():
            _prev_snapshot_by_prov[prov] = prev
        _last_snapshot_by_prov[prov] = cur
        _capture_weekly_market_intel(prov, payload)
        weekly_report.emit(prov, payload)

func _capture_weekly_market_intel(prov: String, payload: Dictionary) -> void:
    if prov == "" or prov == "World (ALL)":
        return

    # 受信した週報の観測値のみを保存する。現在の世界価格は参照しない。
    # 遅延週報の初回通知は価格行を持たないため、保存済み情報を変更しない。
    var rows: Array = payload.get("rows_delayed", payload.get("rows", []))
    var mids_by_product: Dictionary = {}
    var bids_by_product: Dictionary = {}
    for row_any in rows:
        if not row_any is Dictionary:
            continue
        var row: Dictionary = row_any
        if not bool(row.get("has_stock", false)):
            continue
        var city_id: String = String(row.get("city", ""))
        var pid: String = String(row.get("pid", ""))
        var mid: float = float(row.get("mid", 0.0))
        if city_id == "" or pid == "" or mid <= 0.0 or not is_finite(mid):
            continue
        if _city_province(city_id) != prov:
            continue

        if not mids_by_product.has(pid):
            mids_by_product[pid] = {}
        var mids_by_city: Dictionary = mids_by_product[pid]
        if not mids_by_city.has(city_id):
            mids_by_city[city_id] = mid

        # 売値は週報スナップショットのbid。推定利益専用で中値とは混同しない。
        var observed_bid: float = float(row.get("bid", 0.0))
        if observed_bid <= 0.0 or not is_finite(observed_bid):
            continue
        if not bids_by_product.has(pid):
            bids_by_product[pid] = {}
        var bids_by_city: Dictionary = bids_by_product[pid]
        if not bids_by_city.has(city_id):
            bids_by_city[city_id] = observed_bid

    var averages: Dictionary = {}
    for pid in mids_by_product:
        var mids_by_city: Dictionary = mids_by_product[pid]
        var total: float = 0.0
        for mid in mids_by_city.values():
            total += float(mid)
        averages[pid] = total / float(mids_by_city.size())

    if averages.is_empty():
        if payload.has("rows_delayed") or payload.has("rows"):
            _market_weekly_intel_by_prov.erase(prov)
        return

    _market_weekly_intel_by_prov[prov] = {
        "observed_day": int(payload.get("obs_day", day)),
        "received_day": day,
        "avg_mid_by_pid": averages,
        "bid_by_pid_by_city": bids_by_product,
    }


# 利益プレビュー用: 受信済み週報の都市別売値だけを返す。
# 地域比較用プルダウンの選択には依存せず、取得済みの全地域を参照する。
func get_weekly_market_city_bids(pid: String) -> Array[Dictionary]:
    var destinations: Array[Dictionary] = []
    if pid == "":
        return destinations

    for prov_any in _market_weekly_intel_by_prov.keys():
        var prov: String = String(prov_any)
        if prov == "" or prov == "World (ALL)":
            continue

        var record: Dictionary = _market_weekly_intel_by_prov.get(prov, {})
        var by_product: Dictionary = record.get("bid_by_pid_by_city", {})
        var by_city: Dictionary = by_product.get(pid, {})
        for city_any in by_city.keys():
            var city_id: String = String(city_any)
            if not cities.has(city_id) or _city_province(city_id) != prov:
                continue
            var observed_bid: float = float(by_city[city_any])
            if observed_bid <= 0.0 or not is_finite(observed_bid):
                continue
            destinations.append({
                "city": city_id,
                "province": prov,
                "bid": observed_bid,
                "observed_day": int(record.get("observed_day", 0)),
                "received_day": int(record.get("received_day", 0)),
            })

    return destinations


func get_weekly_market_regions() -> Array[String]:
    var regions: Array[String] = []
    for prov in _market_weekly_intel_by_prov:
        regions.append(String(prov))
    regions.sort()
    return regions


func get_weekly_market_average(prov: String, pid: String) -> Dictionary:
    var record: Dictionary = _market_weekly_intel_by_prov.get(prov, {})
    var averages: Dictionary = record.get("avg_mid_by_pid", {})
    if not averages.has(pid):
        return {}
    return {
        "average_mid": float(averages[pid]),
        "observed_day": int(record["observed_day"]),
        "received_day": int(record["received_day"]),
    }


func _make_weekly_summary_text(title: String, prev: Dictionary, cur: Dictionary) -> String:
    # prev / cur は _make_price_snapshot_for_province() の戻り値
    # 既存UIの体裁に揃える：
    #  - 見出し
    #  - 値上がりTOP
    #  - 値下がりTOP
    #  - 逼迫ウォッチTOP（在庫率・EMA・スプレッドを表示）
    var top_n: int = int(weekly_report_top_n)

    # 価格増減（先週→今週）
    var diffs: Array[Dictionary] = _compute_weekly_changes(prev, cur) # pct降順
    var rise_n: float = min(top_n, diffs.size())

    # ヘッダ
    var sb := PackedStringArray()
    sb.append("[週報] %s  (Day %d)" % [title, int(cur.get("day", day))])

    # 値上がりTOP
    sb.append("")
    sb.append("値上がりTOP:")
    for i in range(rise_n):
        var e: Dictionary = diffs[i]
        var cid := String(e.get("city", ""))
        var pid := String(e.get("pid", ""))
        var cname := String(cities.get(cid, {}).get("name", cid))
        var pname := get_product_name(pid)
        var pct := float(e.get("pct", 0.0)) * 100.0
        var mid_now := float(e.get("mid", 0.0))
        sb.append("%s / %s： %+0.1f%%  (mid=%0.1f)" % [cname, pname, pct, mid_now])

    # 値下がりTOP
    sb.append("")
    sb.append("値下がりTOP:")
    var fall_n: float = min(top_n, diffs.size())
    for i in range(fall_n):
        var e2: Dictionary = diffs[diffs.size() - 1 - i]
        var cid2 := String(e2.get("city", ""))
        var pid2 := String(e2.get("pid", ""))
        var cname2 := String(cities.get(cid2, {}).get("name", cid2))
        var pname2 := get_product_name(pid2)
        var pct2 := float(e2.get("pct", 0.0)) * 100.0
        var mid_now2 := float(e2.get("mid", 0.0))
        sb.append("%s / %s： %+0.1f%%  (mid=%0.1f)" % [cname2, pname2, pct2, mid_now2])

    # 逼迫ウォッチTOP（在庫率・ShortageEMA・Spread）
    sb.append("")
    sb.append("逼迫ウォッチTOP:")
    var watch: Dictionary = _compute_watchlist(title, top_n)
    var scarce: Array[Dictionary] = watch.get("scarcity", []) as Array[Dictionary]
    for z in scarce:
        var z_c := String(z.get("city_name", z.get("city", "")))
        var z_p := String(z.get("product_name", z.get("pid", "")))
        var ratio_pct : float = clamp(float(z.get("ratio", 0.0)) * 100.0, 0.0, 999.0)
        var ema := float(z.get("shortage", 0.0))
        var sp : float = clamp(float(z.get("spread", 0.0)) * 100.0, 0.0, 999.0)
        sb.append("%s / %s： 在庫率 %0.0f%%, ShortageEMA %0.2f, Spread ±%0.0f%%" % [z_c, z_p, ratio_pct, ema, sp])

    return "\n".join(sb)


func _compute_watchlist(prov: String, top_n: int = 3) -> Dictionary:
    var scarcity: Array[Dictionary] = []
    var surplus: Array[Dictionary] = []
    var treat_all: bool = (prov == "World (ALL)")
    for c_id in cities.keys():
        var city: Dictionary = cities[c_id] as Dictionary
        if not treat_all and String(city.get("province","")) != prov:
            continue
        if not stock.has(c_id):
            continue
        var sdict: Dictionary = stock[c_id] as Dictionary
        for pid_any in sdict.keys():
            var pid: String = String(pid_any)
            var rec: Dictionary = sdict[pid] as Dictionary
            var target: float = max(1.0, float(rec.get("target", 1.0)))
            var qty: float = max(0.0, float(rec.get("qty", 0.0)))
            var ratio: float = 0.0
            if target > 0.0:
                ratio = qty / target
            var sp: float = _spread_for(c_id, pid)
            var s_lvl: float = max(0.0, 1.0 - ratio)
            if _shortage_ema.has(c_id) and (_shortage_ema[c_id] as Dictionary).has(pid):
                s_lvl = float((_shortage_ema[c_id] as Dictionary)[pid])
            var scarcity_score: float = (1.0 - min(1.0, ratio)) * s_lvl * sp
            var over: float = max(0.0, ratio - 1.0)
            var surplus_score: float = over * max(0.0, (max_spread - sp))
            if scarcity_score > 0.0:
                scarcity.append({
                    "city": c_id,
                    "city_name": String(city.get("name", c_id)),
                    "pid": pid,
                    "product_name": get_product_name(pid),
                    "score": scarcity_score,
                    "ratio": ratio,
                    "shortage": s_lvl,
                    "spread": sp
                })
            if surplus_score > 0.0:
                surplus.append({
                    "city": c_id,
                    "city_name": String(city.get("name", c_id)),
                    "pid": pid,
                    "product_name": get_product_name(pid),
                    "score": surplus_score,
                    "ratio": ratio,
                    "shortage": s_lvl,
                    "spread": sp
                })
    scarcity.sort_custom(func(a,b): return float(a.get("score",0.0)) > float(b.get("score",0.0)))
    surplus.sort_custom(func(a,b): return float(a.get("score",0.0)) > float(b.get("score",0.0)))
    if scarcity.size() > top_n: scarcity.resize(top_n)
    if surplus.size() > top_n: surplus.resize(top_n)
    return {"scarcity": scarcity, "surplus": surplus}

# 関数置換: _make_price_snapshot_for_province(prov: String) -> Dictionary
# 変更点: has_stock を付ける
func _make_price_snapshot_for_province(prov: String) -> Dictionary:
    var rows: Array[Dictionary] = []
    var cids := _cities_in_province(prov)
    for c_any in cids:
        var c_id := String(c_any)
        if not price.has(c_id):
            continue
        var pm: Dictionary = price[c_id]
        for p_any in pm.keys():
            var pid := String(p_any)
            var m: float = float(pm[pid])
            var b: float = get_bid_price(c_id, pid)
            var a: float = get_ask_price(c_id, pid)

            var q: float = 0.0
            var t: float = 1.0
            var se: float = 0.0
            var has_rec: bool = false
            if stock.has(c_id) and (stock[c_id] as Dictionary).has(pid):
                has_rec = true
                var rec: Dictionary = stock[c_id][pid]
                q = float(rec.get("qty", 0.0))
                t = float(rec.get("target", 1.0))
            if _shortage_ema.has(c_id) and (_shortage_ema[c_id] as Dictionary).has(pid):
                se = float((_shortage_ema[c_id] as Dictionary).get(pid, 0.0))
            var sp: float = _spread_for(c_id, pid)

            rows.append({
                "city": c_id,
                "city_name": String(cities.get(c_id, {}).get("name", c_id)),
                "pid": pid,
                "product_name": get_product_name(pid),
                "mid": m, "bid": b, "ask": a,
                "qty": q, "target": t,
                "shortage_ema": se, "spread": sp,
                "has_stock": has_rec   # ← 追加
            })
    return {"day": day, "province": prov, "rows": rows}


func _compute_weekly_changes(prev: Dictionary, cur: Dictionary) -> Array[Dictionary]:
    var diffs: Array[Dictionary] = []
    var cur_map := {}
    for r in cur.get("rows", []):
        cur_map["%s|%s" % [r["city"], r["pid"]]] = r
    for r0 in prev.get("rows", []):
        var key := "%s|%s" % [r0["city"], r0["pid"]]
        if cur_map.has(key):
            var r1: Dictionary = cur_map[key] as Dictionary
            var m0 := float(r0.get("mid", 0.0))
            var m1 := float(r1.get("mid", 0.0))
            if m0 <= 0.0:
                continue
            var pct := (m1 - m0) / m0
            diffs.append({"city": String(r1["city"]), "pid": String(r1["pid"]), "pct": pct, "mid": m1})
    diffs.sort_custom(func(a,b): return float(a["pct"]) > float(b["pct"]))
    return diffs

# ---- Weekly Report (Delayed Mode) ----
# 観測（先週のスナップショット）を今週配信するテキストを生成。
# 併せて“現在値プレビュー”も付与（開発・検証用）
# 観測(prev)を今週配信。上昇/下落は prev2→prev の差分。
# 戻り値: {"text": String, "rows_delayed": Array, "routes": Array}
func _build_weekly_report_text_delayed(prov: String, prev: Dictionary, cur: Dictionary, top_n: int) -> Dictionary:
    # prev: 観測週（1週前）のスナップショット
    # cur : 現在週（受信側）のスナップショット
    # 返り値は HUD 側が新形式として直接描画できるよう rise/fall/rows_delayed 等を含める
    var prev2: Dictionary = _prev_snapshot_by_prov.get(prov, {})
    var basis_allowed: bool = (not prev2.is_empty())
    var sb := PackedStringArray()

    var day_obs: int = int(prev.get("day", 0))
    var day_recv: int = day
    sb.append("[週報（遅延）] %s  観測: Day %d / 受信: Day %d" % [prov, day_obs, day_recv])
    if weekly_report_delayed_include_live:
        sb.append("（注）観測時点の在庫・価格。括弧内は現在値プレビュー）")
    sb.append("")

    # ========== 値上がり/値下がり（観測週の差分：prev2 -> prev） ==========
    var rise: Array[Dictionary] = []
    var fall: Array[Dictionary] = []
    if not prev2.is_empty():
        var diffs_obs: Array[Dictionary] = _compute_weekly_changes(prev2, prev) # pct 降順
        var n: float = min(top_n, diffs_obs.size())

        # 値上がりTOP
        sb.append("値上がりTOP:")
        for i in range(n):
            var e: Dictionary = diffs_obs[i]
            var cid: String = String(e.get("city",""))
            var pid: String = String(e.get("pid",""))
            var cname: String = String(cities.get(cid, {}).get("name", cid))
            var pname: String = get_product_name(pid)
            var pct: float = float(e.get("pct", 0.0)) * 100.0
            var mid_obs: float = float(e.get("mid", 0.0))
            var line: String = "%s / %s： %+0.1f%%  (mid=%.1f)" % [cname, pname, pct, mid_obs]
            if weekly_report_delayed_include_live and price.has(cid) and (price[cid] as Dictionary).has(pid):
                var live_mid: float = float(price[cid][pid])
                line += "  [live:%.1f]" % live_mid
            sb.append(line)
            rise.append({
                "city": cid, "city_name": cname,
                "pid": pid, "product_name": pname,
                "pct": float(e.get("pct", 0.0)),
                "mid": mid_obs
            })

        # 値下がりTOP
        sb.append("")
        sb.append("値下がりTOP:")
        for i in range(n):
            var e2: Dictionary = diffs_obs[diffs_obs.size() - 1 - i]
            var cid2: String = String(e2.get("city",""))
            var pid2: String = String(e2.get("pid",""))
            var cname2: String = String(cities.get(cid2, {}).get("name", cid2))
            var pname2: String = get_product_name(pid2)
            var pct2: float = float(e2.get("pct", 0.0)) * 100.0
            var mid_obs2: float = float(e2.get("mid", 0.0))
            var line2: String = "%s / %s： %+0.1f%%  (mid=%.1f)" % [cname2, pname2, pct2, mid_obs2]
            if weekly_report_delayed_include_live and price.has(cid2) and (price[cid2] as Dictionary).has(pid2):
                var live_mid2: float = float(price[cid2][pid2])
                line2 += "  [live:%.1f]" % live_mid2
            sb.append(line2)
            fall.append({
                "city": cid2, "city_name": cname2,
                "pid": pid2, "product_name": pname2,
                "pct": float(e2.get("pct", 0.0)),
                "mid": mid_obs2
            })

    # ========== 返却（HUDの新形式に対応） ==========
    var out: Dictionary = {}
    out["text"] = "\n".join(sb)
    out["obs_day"] = day_obs
    out["rise"] = rise
    out["fall"] = fall
    out["top_n"] = max(1, int(top_n))
    
    # enrich rows with names for HUD fallback rendering
    var __rows_delayed_src: Array[Dictionary] = (prev.get("rows", []) as Array)
    var __rows_delayed_src_enriched: Array[Dictionary] = []
    for __r_any in __rows_delayed_src:
        var __r: Dictionary = __r_any
        var __cid := String(__r.get("city",""))
        var __pid := String(__r.get("pid",""))
        var __row_copy := __r.duplicate(true)
        __row_copy["city_name"] = String(cities.get(__cid, {}).get("name", __cid))
        __row_copy["product_name"] = get_product_name(__pid)
        __rows_delayed_src_enriched.append(__row_copy)
    out["rows_delayed"] = __rows_delayed_src_enriched
    if weekly_report_delayed_include_live:
        var __rows_live_src: Array[Dictionary] = (cur.get("rows", []) as Array)
        var __rows_live_src_enriched: Array[Dictionary] = []
        for __r_any2 in __rows_live_src:
            var __r2: Dictionary = __r_any2
            var __cid2 := String(__r2.get("city",""))
            var __pid2 := String(__r2.get("pid",""))
            var __row_copy2 := __r2.duplicate(true)
            __row_copy2["city_name"] = String(cities.get(__cid2, {}).get("name", __cid2))
            __row_copy2["product_name"] = get_product_name(__pid2)
            __rows_live_src_enriched.append(__row_copy2)
        out["rows_live"] = __rows_live_src_enriched
    out["basis_allowed"] = basis_allowed
    return out

# === Watchlist computation from rows (shared by delayed/normal weekly) ===
func _compute_watchlist_from_rows(rows: Array, top_n: int=3) -> Dictionary:
    var scarcity: Array[Dictionary] = []
    var surplus: Array[Dictionary] = []

    for any_r in rows:
        var r: Dictionary = any_r
        var cid := String(r.get("city",""))
        var pid := String(r.get("pid",""))

        var q: float = 0.0
        if r.has("qty"):
            q = float(r.get("qty", 0.0))
        else:
            q = float(r.get("qty_obs", 0.0))

        var t: float = 1.0
        if r.has("target"):
            t = float(r.get("target", 1.0))
        else:
            t = float(r.get("target_obs", 1.0))

        var ratio : float = q / max(1.0, t)
        var sp := float(r.get("spread", 0.0))
        var ema := float(r.get("shortage_ema", -1.0))

        var base := {
            "city": cid,
            "city_name": String(cities.get(cid, {}).get("name", cid)),
            "pid": pid,
            "product_name": get_product_name(pid),
            "ratio": ratio,
            "spread": sp,
            "shortage": ema
        }

        var shortage_score : float = max(0.0, 1.0 - ratio) * max(0.0, sp)
        var surplus_score : float = max(0.0, ratio - 1.0) * max(0.0, 1.0 - sp)

        if shortage_score > 0.0:
            var a := base.duplicate()
            a["score"] = shortage_score
            scarcity.append(a)

        if surplus_score > 0.0:
            var b := base.duplicate()
            b["score"] = surplus_score
            surplus.append(b)

    scarcity.sort_custom(func(a, b): return float(a["score"]) > float(b["score"]))
    surplus.sort_custom(func(a, b): return float(a["score"]) > float(b["score"]))

    var nscar: int = int(min(top_n, scarcity.size()))
    var nsurp: int = int(min(top_n, surplus.size()))
    return {"scarcity": scarcity.slice(0, nscar), "surplus": surplus.slice(0, nsurp)}


func _load_rank_ratio() -> void:
    var rr_path: String = data_dir + rank_ratio_file
    if FileAccess.file_exists(rr_path):
        var rr_rows: Array[Dictionary] = _loader.load_csv_dicts(rr_path)
        rank_table.from_rows(rr_rows)


# === Debug helpers for Watchlist ===

# 1) UI描画だけを確認（世界状態は変更しない）
func debug_emit_watch_test(prov: String = "", delayed: bool=false) -> void:
    var prov_id := prov
    if prov_id == "":
        # 何も指定が無ければ最初の都市の属する地方を使う
        for k in cities.keys():
            var cid := String(k)
            prov_id = String(cities.get(cid, {}).get("province", ""))
            if prov_id != "":
                break

    var cids: Array = []
    for k2 in cities.keys():
        cids.append(String(k2))
        if cids.size() >= 3:
            break

    var pids: Array = []
    for k3 in products.keys():
        pids.append(String(k3))
        if pids.size() >= 3:
            break

    if cids.size() == 0 or pids.size() == 0:
        return

    var payload: Dictionary = {
        "day": day,
        "province": prov_id,
        "delayed": delayed,
        "basis_allowed": false
    }
    if delayed:
        payload["obs_day"] = max(0, day - 1)

    payload["watch_scarcity"] = [
        {
            "city": cids[0],
            "city_name": String(cities.get(cids[0], {}).get("name", cids[0])),
            "pid": pids[0],
            "product_name": get_product_name(pids[0]),
            "score": 0.50,
            "ratio": 0.20
        }
    ]

    payload["watch_surplus"] = [
        {
            "city": cids[min(1, cids.size()-1)],
            "city_name": String(cities.get(cids[min(1, cids.size()-1)], {}).get("name", cids[min(1, cids.size()-1)])),
            "pid": pids[min(1, pids.size()-1)],
            "product_name": get_product_name(pids[min(1, pids.size()-1)]),
            "score": 0.65,
            "ratio": 1.60
        },
        {
            "city": cids[min(2, cids.size()-1)],
            "city_name": String(cities.get(cids[min(2, cids.size()-1)], {}).get("name", cids[min(2, cids.size()-1)])),
            "pid": pids[min(2, pids.size()-1)],
            "product_name": get_product_name(pids[min(2, pids.size()-1)]),
            "score": 0.30,
            "ratio": 1.20
        }
    ]

    weekly_report.emit(prov_id, payload)


# 2) 現在のスナップショットを元に watch_* を計算して発火（副作用なし）
#    kind: "surplus" | "scarcity"
func debug_watch_from_current(prov: String = "", kind: String = "surplus", delayed: bool=false) -> void:
    var prov_id := prov
    if prov_id == "":
        for k in cities.keys():
            var cid := String(k)
            prov_id = String(cities.get(cid, {}).get("province", ""))
            if prov_id != "":
                break

    var cur := _make_price_snapshot_for_province(prov_id)
    var rows := (cur.get("rows", []) as Array).duplicate(true)
    if rows.size() == 0:
        return

    # 1件だけ意図的に在庫率を上下させる（世界状態は変えない）
    var r0: Dictionary = rows[0]
    var tgt := float(r0.get("target", 1.0))
    if tgt <= 0.0:
        tgt = 1.0
    if kind == "surplus":
        r0["qty"] = tgt * 1.60
    else:
        r0["qty"] = tgt * 0.20
    rows[0] = r0

    var w := _compute_watchlist_from_rows(rows, weekly_report_top_n)
    var payload: Dictionary = {
        "day": day,
        "province": prov_id,
        "delayed": delayed,
        "basis_allowed": true,
        "watch_scarcity": w.get("scarcity", []),
        "watch_surplus": w.get("surplus", [])
    }
    if delayed:
        payload["obs_day"] = max(0, day - 1)

    weekly_report.emit(prov_id, payload)

# --- 追加: ヘルパ関数（ファイル末尾などに追加してください） ---

func _ensure_backlog_record(cid: String, pid: String) -> void:
    if not backlog.has(cid):
        backlog[cid] = {}
    var d: Dictionary = backlog[cid]
    if not d.has(pid):
        d[pid] = 0.0
    backlog[cid] = d

func _backlog_absorb_on_inflow(cid: String, pid: String, added: float) -> float:
    # 入荷(added)のうち、未充足需要(backlog)に即時に飲まれる分を返す（部分吸収＋上限）
    if demand_mode == DemandSystem.DEFERRED or not use_backlog_absorption:
        return 0.0

    _ensure_backlog_record(cid, pid)
    var need: float = float(backlog[cid][pid])
    if need <= 0.0 or added <= 0.0:
        return 0.0

    var rate: float = clamp(backlog_absorb_rate, 0.0, 1.0)
    var allow: float = added * rate

    var cap: float = max(0.0, backlog_absorb_daily_cap)
    if cap > 0.0:
        allow = min(allow, cap)

    var used: float = min(allow, need)
    backlog[cid][pid] = max(0.0, need - used)
    return used


func _add_stock_inflow(cid: String, pid: String, added: float) -> void:
    if _has_land_transport() and _land.phase == "running":
        if stock[cid].has(pid):
            stock[cid][pid].qty += added
        else:
            _market_trial.register_market(cid, pid, added, stock, price)
            _land.event("market_register", {"city": cid, "product": pid, "qty": added})
        _land.event("market_inflow", {"city": cid, "product": pid, "qty": added})
        return
    if _is_market_trial():
        return
    # 市場に「在庫として」乗る前に backlog を吸収し、残りだけを qty へ加算
    _ensure_stock_record(cid, pid)
    var used_immediate: float = _backlog_absorb_on_inflow(cid, pid, added)
    if _trace.active:
        _trace.ledger.product(cid,pid,"backlog_absorbed",used_immediate)
    var remain: float = max(0.0, added - used_immediate)
    stock[cid][pid]["qty"] = float(stock[cid][pid]["qty"]) + remain

func _normalize_targets_after_load() -> void:
    # CSV の target_stock が 1 以下なら、自動で補う（ランク別 safety_days × 平常消費）
    if not auto_target_fill_enable:
        return
    for cid in stock.keys():
        var rk: int = int(cities.get(cid, {}).get("rank", 5))
        var days: float = _rank_safety_days(rk)
        for pid in stock[cid].keys():
            var t0: float = float(stock[cid][pid].get("target", 0.0))
            if t0 <= 1.0:
                var base: float = _consume_base_for(pid)
                var per_day: float = base * _rank_consume_mult(rk)
                stock[cid][pid]["target"] = max(1.0, per_day * days)

func _contracts_month_key() -> String:
    var c := get_calendar()
    return "%04d-%02d" % [int(c.get("year",1)), int(c.get("month",1))]

func _contracts_rng(seed_key: String) -> RandomNumberGenerator:
    var rng := RandomNumberGenerator.new()
    rng.seed = int(abs(hash(seed_key)))
    return rng

func _contracts_city_rank(cid: String) -> int:
    var rk: int = 1
    if cities.has(cid):
        var city_data: Dictionary = cities[cid] as Dictionary
        var raw_rank: Variant = city_data.get("CityRANK", city_data.get("rank", 1))
        if raw_rank is int:
            rk = int(raw_rank)
        elif raw_rank is float:
            rk = floori(float(raw_rank))
        else:
            rk = String(raw_rank).to_int()
    if rk < 1:
        rk = 1
    return rk

func _contracts_offers_count(cid: String) -> int:
    var rk := _contracts_city_rank(cid)
    var base := 2 + int(floor(float(rk) / 3.0))
    if base < contracts_offer_min: base = contracts_offer_min
    if base > contracts_offer_max: base = contracts_offer_max
    return base

func _contracts_is_active(contract: Dictionary) -> bool:
    var state := String(contract.get("state", ""))
    return state == "active" or state == "accepted"

func _contracts_active_count() -> int:
    var count := 0
    for contract_any in _contracts_active:
        var contract: Dictionary = contract_any
        if _contracts_is_active(contract):
            count += 1
    return count

func _contracts_reputation_province(contract: Dictionary) -> String:
    var province := String(contract.get("issuer_province", contract.get("rep_province", "")))
    if province != "":
        return province
    return get_city_province_id(String(contract.get("from", "")))

func _contracts_reputation_delta(contract: Dictionary, result: String) -> float:
    if result == "done":
        return float(contract.get("rep_success", contracts_rep_success_default))
    if result == "expired" or result == "failed":
        return float(contract.get("rep_failure", contracts_rep_failure_default))
    return 0.0

func _contracts_apply_result(index: int, result: String, emit_result_message: bool = true,
        delivery_finance: Dictionary = {}) -> Dictionary:
    if index < 0 or index >= _contracts_active.size():
        return {}
    if result != "done" and result != "expired" and result != "failed":
        return {}

    var contract: Dictionary = _contracts_active[index]
    if not _contracts_is_active(contract):
        return {}

    contract["state"] = result
    contract["resolved_day"] = day
    if result == "done":
        contract["done_day"] = day
    elif result == "expired":
        contract["expired_day"] = day
    else:
        contract["failed_day"] = day

    var province := _contracts_reputation_province(contract)
    var requested_delta := _contracts_reputation_delta(contract, result)
    contract["rep_province"] = province
    contract["rep_delta_requested"] = requested_delta
    _contracts_active[index] = contract

    if _trace.active and not delivery_finance.is_empty():
        var city: String = delivery_finance.city
        var leg := Finance.leg(Finance.boundary(city, "contract_client"), Finance.actor(player, true),
            delivery_finance.reward, "contract_reward")
        _trace.finance.record(self, _trace, [leg],
            [city, delivery_finance.pid, delivery_finance.qty, str(contract.get("id", ""))])

    var applied_delta := change_province_reputation(
        province,
        requested_delta,
        "contract:%s:%s" % [str(contract.get("id", "")), result]
    )
    contract["rep_delta_applied"] = applied_delta
    _contracts_active[index] = contract

    if emit_result_message and not is_zero_approx(applied_delta):
        _world_message("%sの信用 %+0.1f（現在 %.1f）" % [
            province,
            applied_delta,
            get_province_reputation(province)
        ])

    contract_resolved.emit(contract.duplicate(true), result)
    world_updated.emit()
    return contract.duplicate(true)

func _contracts_pick_rarity(rng: RandomNumberGenerator) -> String:
    var keys := _contracts_rarity_weights.keys()
    var total := 0.0
    for k in keys: total += float(_contracts_rarity_weights[k])
    var pick := rng.randf() * total
    var acc := 0.0
    for k in keys:
        acc += float(_contracts_rarity_weights[k])
        if pick <= acc:
            return String(k)
    return "common"

func _contracts_make_offer_for_city(cid: String, rng: RandomNumberGenerator) -> Dictionary:
    # 目的地は自都市以外からランダム（v1は単純化）
    var cids := cities.keys()
    if cids.size() <= 1:
        return {}
    var dst := cid
    var guard := 0
    while dst == cid and guard < 16:
        dst = String(cids[rng.randi() % cids.size()])
        guard += 1

    # 需要が高い商品（shortage_emaが大きい）を優先して選ぶ
    var best_pid := ""
    var best_score := -1.0
    for pid_any in products.keys():
        var pid := String(pid_any)
        var s: float = 0.0
        if _shortage_ema.has(dst) and (_shortage_ema[dst] as Dictionary).has(pid):
            s = float((_shortage_ema[dst] as Dictionary).get(pid, 0.0))
        else:
            # 在庫/目標からの不足比（簡易）
            if stock.has(dst) and (stock[dst] as Dictionary).has(pid):
                var rec: Dictionary = stock[dst][pid]
                var target : float = max(1.0, float(rec.get("target", 1.0)))
                var stock_qty: float = max(0.0, float(rec.get("qty", 0.0)))
                s = max(0.0, 1.0 - (stock_qty / target))
        if s > best_score:
            best_score = s
            best_pid = pid
    if best_pid == "":
        best_pid = String(products.keys()[rng.randi() % products.size()])

    # 量・期限・報酬（レア度でスケール）
    var rarity := _contracts_pick_rarity(rng)
    var size_u := int(products[best_pid].get("size", 1))
    var base_qty := 4 + rng.randi_range(0, 6)         # 4〜10
    var offer_qty: int = base_qty * max(1, size_u)    # 担ぎ単位に寄せる簡易策
    if rarity == "uncommon": offer_qty = max(1, roundi(float(offer_qty) * 1.25))
    elif rarity == "rare":   offer_qty = max(1, roundi(float(offer_qty) * 1.6))
    elif rarity == "epic":   offer_qty = max(1, roundi(float(offer_qty) * 2.2))

    var deadline := day + rng.randi_range(contracts_deadline_min, contracts_deadline_max)

    # 市場買い取り価格をベースに報酬を算出（目的地の不足を反映）
    var unit_bid := get_bid_price(dst, best_pid)
    var reward := float(offer_qty) * unit_bid * contracts_reward_k
    if rarity == "uncommon": reward *= 1.2
    elif rarity == "rare":   reward *= 1.5
    elif rarity == "epic":   reward *= 2.0

    var offer_id := _contracts_next_id
    _contracts_next_id += 1
    return {
        "id": offer_id,
        "kind": "deliver",
        "from": cid,
        "to": dst,
        "pid": best_pid,
        "qty": offer_qty,
        "deadline": deadline,
        "rarity": rarity,
        "reward": reward,
        "issuer_province": get_city_province_id(cid),
        "rep_success": contracts_rep_success_default,
        "rep_failure": contracts_rep_failure_default,
    }

func _contracts_generate_monthly_offers() -> void:
    if not contracts_enabled:
        return
    var mkey := _contracts_month_key()
    if _contracts_last_month_key == mkey:
        return
    _contract_offers = {}
    # 都市ごとに生成
    for cid_any in cities.keys():
        var cid := String(cid_any)
        var arr: Array[Dictionary] = []
        var rng := _contracts_rng("%s|%s" % [mkey, cid])
        var n := _contracts_offers_count(cid)
        for i in range(n):
            var offer := _contracts_make_offer_for_city(cid, rng)
            if offer.size() > 0:
                arr.append(offer)
        _contract_offers[cid] = arr
    _contracts_last_month_key = mkey

# 受注済み契約を返す（履歴含めたい場合は引数で制御）
func contracts_get_active(include_history: bool = false) -> Array:
    if _contracts_active == null:
        return []
    # 期限切れ→failed への更新を反映
    if has_method("_contracts_sweep_expired"):
        _contracts_sweep_expired()
    var out: Array = []
    for any in _contracts_active:
        var c: Dictionary = any
        if include_history:
            out.append(c)
        else:
            if _contracts_is_active(c):
                out.append(c)
    return out


func contracts_can_accept() -> bool:
    if _is_market_trial():
        return false
    return _contracts_active_count() < contracts_active_limit


func _contracts_debug_auto_delivery(
    contract: Dictionary,
    city_id: String,
    result: String,
    have: int = 0,
    lot_total: int = 0,
    need: int = 0,
    deadline_i: int = 0
) -> void:
    if not OS.is_debug_build():
        return

    # Dictionary値は整数やnullを含み得るため、Stringコンストラクタではなく
    # Variantを安全に文字列化できるstr()を使う。
    var contract_id := str(contract.get("id", "-"))
    var state := str(contract.get("state", "-"))
    var kind := str(contract.get("kind", "-"))
    var destination := str(contract.get("to", "-"))
    var pid := str(contract.get("pid", "-"))
    var message := "[AUTO納品] result=%s id=%s state=%s kind=%s arrival=%s dest=%s pid=%s have=%d lots=%d need=%d day=%d deadline=%d" % [
        result,
        contract_id,
        state,
        kind,
        city_id,
        destination,
        pid,
        have,
        lot_total,
        need,
        int(day),
        deadline_i,
    ]
    _log(message)
    push_event(message)


func contracts_try_auto_deliver_at(city_id: String) -> void:
    if _is_purpose_stock_trial():
        return
    if is_d3a_sandbox():
        return
    if _contracts_active.is_empty():
        _contracts_debug_auto_delivery({}, city_id, "no_contracts")
        return
    var cargo: Dictionary = player.get("cargo", {}) as Dictionary
    var changed := false
    var active_found := false

    for i in range(_contracts_active.size()):
        var ct: Dictionary = _contracts_active[i]

        if not _contracts_is_active(ct):
            continue
        active_found = true

        var pid := String(ct.get("pid",""))
        var need := int(ct.get("qty",0))
        var have := int(cargo.get(pid, 0))
        var lot_total := 0
        if pid != "" and _is_perishable(pid):
            lot_total = _lots_total(pid)

        # 互換: deadline_day / deadline どちらでも
        var deadline_i := int(ct.get("deadline", day))
        if ct.has("deadline_day"):
            deadline_i = int(ct.get("deadline_day"))

        # Deliver型のみ（将来の型追加を見越して厳格に）
        if String(ct.get("kind","")) != "deliver":
            _contracts_debug_auto_delivery(ct, city_id, "unsupported_kind", have, lot_total, need, deadline_i)
            continue
        if String(ct.get("to","")) != city_id:
            _contracts_debug_auto_delivery(ct, city_id, "destination_mismatch", have, lot_total, need, deadline_i)
            continue

        if day > deadline_i:
            _contracts_debug_auto_delivery(ct, city_id, "expired", have, lot_total, need, deadline_i)
            continue

        # 在庫チェック：既存仕様（生鮮→lots、非生鮮→cargo）
        var ok := false
        if _is_perishable(pid):
            ok = (lot_total >= need)
        else:
            ok = (have >= need)
        if not ok:
            var shortage_result := "cargo_shortage"
            if _is_perishable(pid):
                shortage_result = "perishable_lot_shortage"
            _contracts_debug_auto_delivery(ct, city_id, shortage_result, have, lot_total, need, deadline_i)
            continue

        # 引き渡し
        # 互換: reward_cash があれば優先。無ければ reward。
        var reward := float(ct.get("reward", 0.0))
        if ct.has("reward_cash"):
            reward = float(ct.get("reward_cash"))

        # 契約確定に失敗した場合に引き渡しだけが残らないよう、復元用状態を保持する。
        var cash_before := float(player.get("cash", 0.0))
        var cargo_before := cargo.duplicate(true)
        var cargo_lots_before := cargo_lots.duplicate(true)

        if _is_perishable(pid):
            _lots_take(pid, need)
            cargo[pid] = int(_lots_total(pid))
        else:
            cargo[pid] = have - need

        player["cargo"] = cargo
        var paid: bool
        if Finance.uses_private_finance(finance_mode):
            var reward_leg := Finance.leg(Finance.boundary(city_id, "contract_client"),
                Finance.actor(player, true), reward, "contract_reward")
            paid = _real_settle([reward_leg], [], {}, false, false)
        else:
            paid = _settle([Finance.write(player, "cash", reward, true)], [])
        if not paid:
            cargo = cargo_before
            cargo_lots = cargo_lots_before
            player["cargo"] = cargo
            continue

        # 契約状態を先にdoneへ確定し、通知・診断の失敗で再納品されない順序にする。
        var resolved := _contracts_apply_result(i, "done", false,
            {"city":city_id, "pid":pid, "qty":need, "reward":reward})
        if resolved.is_empty():
            cargo = cargo_before
            cargo_lots = cargo_lots_before
            player["cargo"] = cargo
            _settle([[player, "cash", cash_before, true]], [])
            _contracts_debug_auto_delivery(ct, city_id, "resolve_failed_rolled_back", have, lot_total, need, deadline_i)
            continue

        if _trace.active:
            _trace.ledger.product(city_id,pid,"contract_delivered",have - int(cargo.get(pid,0)))
        changed = true
        _world_message("契約達成: %s を %s に %d個 納品した。" % [
            get_product_name(pid), get_city_name(city_id), need
        ])
        var province := String(resolved.get("rep_province", ""))
        var rep_delta := float(resolved.get("rep_delta_applied", 0.0))
        var result_message := "報酬 %.0fG" % reward
        if province != "":
            result_message += "／%sの信用 %+0.1f（現在 %.1f）" % [
                province,
                rep_delta,
                get_province_reputation(province),
            ]
        _world_message(result_message)
        _contracts_debug_auto_delivery(resolved, city_id, "delivered", have, lot_total, need, deadline_i)

    if not active_found:
        _contracts_debug_auto_delivery({}, city_id, "no_active_contracts")

    if changed:
        player["cargo"] = cargo
        world_updated.emit()

func _contracts_sweep_expired() -> void:
    if _contracts_last_sweep_day == day:
        return
    _contracts_last_sweep_day = day

    var changed := false
    for i in range(_contracts_active.size()):
        var ct: Dictionary = _contracts_active[i]
        if not _contracts_is_active(ct):
            continue

        # 互換: deadline / deadline_day 両対応
        var dl := int(ct.get("deadline", day))
        if ct.has("deadline_day"):
            dl = int(ct.get("deadline_day"))

        if day > dl:
            var pid := String(ct.get("pid",""))
            var qty := int(ct.get("qty",0))
            var to_id := String(ct.get("to",""))
            _world_message("契約失効: %s×%d を %s へ納品（期限切れ）" % [
                get_product_name(pid), qty, get_city_name(to_id)
            ])
            var resolved := _contracts_apply_result(i, "expired")
            if not resolved.is_empty():
                changed = true

    if changed:
        world_updated.emit()


func contracts_accept(offer_id: int) -> bool:
    if _is_market_trial():
        return false

    if not contracts_can_accept():
        return false
    _contracts_generate_monthly_offers()
    # 所在都市から検索（プレイヤー都市のみ受諾できる前提）
    var here := String(player.get("city",""))
    if not _contract_offers.has(here):
        return false
    var arr: Array = _contract_offers[here]
    var found := -1
    var off: Dictionary = {}
    for i in range(arr.size()):
        var o: Dictionary = arr[i]
        if int(o.get("id", -1)) == offer_id:
            found = i
            off = o
            break
    if found < 0:
        return false
    arr.remove_at(found)
    _contract_offers[here] = arr
    off["accepted_day"] = day
    off["state"] = "active"
    _contracts_active.append(off)
    _world_message("契約を受諾: %s を %s に %d 個 (期限 %s)" % [
        get_product_name(String(off.get("pid",""))),
        String(off.get("to","")),
        int(off.get("qty",0)),
        format_date(int(off.get("deadline", day)))
    ])
    contract_accepted.emit(off.duplicate(true))
    world_updated.emit()
    return true

func contracts_get_offers_for(city_id: String) -> Array:
    if _is_market_trial():
        return []
    if not contracts_enabled:
        return []
    _contracts_generate_monthly_offers()
    if not _contract_offers.has(city_id):
        return []
    _contracts_sweep_expired()
    return _contract_offers[city_id]

func _ensure_supply_sched(cid: String, pid: String) -> void:
    if not _supply_sched.has(cid):
        _supply_sched[cid] = {}
    if not _supply_sched[cid].has(pid):
        var day_seed: int = int(hash(cid + ":" + pid)) & 0x7fffffff
        var phase: int = day_seed % 7  # 都市×品目の曜日的位相（0〜6）

        var cool_base: int = max(1, int(supply_cooldown_days))
        var jitter: int = 0
        if int(supply_cooldown_jitter) != 0:
            var span: int = 2 * int(supply_cooldown_jitter) + 1
            var r: int = int(day_seed % span)  # 0..span-1
            jitter = r - int(supply_cooldown_jitter)  # -jitter..+jitter

        var cool: int = max(1, cool_base + jitter)

        _supply_sched[cid][pid] = {
            "buf": 0.0,
            "next": _day_serial() + phase,
            "cool": cool,
            "phase": phase
        }

# 暦から単調増加の“日通し番号”を作る（_day_index不在環境向け）
func _day_serial() -> int:
    var cal: Dictionary = get_calendar()
    var y: int = int(cal.get("year", 1))
    var m: int = int(cal.get("month", 1))
    var d: int = int(cal.get("day", 1))
    # 31日固定の簡易直列化：年*372 + (月-1)*31 + 日
    return y * 372 + (m - 1) * 31 + d


func _enqueue_prod(cid: String, pid: String, base_prod_today: float) -> void:
    _ensure_supply_sched(cid, pid)
    var cal: Dictionary = get_calendar()
    var m: int = int(cal.get("month", 1))
    var prod_today: float = base_prod_today * _prod_month_multiplier(pid, m)
    if _trace.active:
        _trace.ledger.product(cid,pid,"base_capacity",base_prod_today)
        _trace.ledger.product(cid,pid,"base_produced",maxf(0,prod_today))
    if prod_today <= 0.0:
        return
    var s: Dictionary = _supply_sched[cid][pid]
    var buf: float = float(s.get("buf", 0.0))
    buf += prod_today
    s["buf"] = buf
    _supply_sched[cid][pid] = s


func _try_release_batches(cid: String, pid: String) -> void:
    _ensure_supply_sched(cid, pid)
    var s: Dictionary = _supply_sched[cid][pid]
    var today: int = _day_serial()

    var next_check: int = int(s.get("next", today))
    if today < next_check:
        return

    var buf: float = float(s.get("buf", 0.0))
    if buf < float(supply_min_batch):
        # 閾値未満：次のチェック日だけ更新
        var cool: int = int(s.get("cool", max(1, int(supply_cooldown_days))))
        s["next"] = today + cool
        _supply_sched[cid][pid] = s
        return

    # 放出量決定（ロット化）
    var release: float = floor(buf)
    release = clamp(release, float(supply_min_batch), float(supply_max_batch))

    if release > 0.0:
        if _trace.active:
            _trace.ledger.product(cid,pid,"release",release)
        _add_stock_inflow(cid, pid, release)
        buf -= release

    # 次回チェック日
    var cool2: int = int(s.get("cool", max(1, int(supply_cooldown_days))))
    if supply_use_poisson:
        var base_gap: int = max(1, cool2)
        # 簡易ゆらぎ：today, cid, pidから擬似乱数を作る
        var seed_str: String = str(today) + ":" + cid + ":" + pid
        var jitter_raw: int = int(hash(seed_str)) & 0x7fffffff
        var jitter: int = int(jitter_raw % (base_gap + 1))
        s["next"] = today + base_gap + jitter
    else:
        s["next"] = today + cool2

    s["buf"] = buf
    _supply_sched[cid][pid] = s

# === Key Items（大切なもの）API =====================================

func give_key_item(id: String, count: int = 1, show_message: bool = true) -> bool:
    if _mr4_owner != null or is_d3a_sandbox():
        return false
    if id == "":
        return false
    if count <= 0:
        return false
    if player == null:
        return false

    if not player.has("key_items") or typeof(player.get("key_items")) != TYPE_DICTIONARY:
        player["key_items"] = {}

    var inv: Dictionary = player.get("key_items", {}) as Dictionary

    var def: Dictionary = {}
    if key_items.has(id):
        def = key_items[id] as Dictionary

    var is_unique: bool = int(def.get("unique", 0)) == 1
    var max_stack: int = int(def.get("max_stack", 99))
    if is_unique or max_stack <= 0:
        max_stack = 1

    var cur: int = int(inv.get(id, 0))
    if cur >= max_stack:
        return false

    var add: int = min(count, max_stack - cur)
    inv[id] = cur + add
    player["key_items"] = inv

    if show_message:
        var name_str: String = id
        if not def.is_empty():
            name_str = String(def.get("name_ja", def.get("name", id)))
        var msg: String = ""
        if add <= 1:
            msg = "%sを手に入れた。" % name_str
        else:
            msg = "%s×%dを手に入れた。" % [name_str, add]
        _world_message(msg)

    var auto_apply: bool = int(def.get("auto_apply", 0)) == 1
    if auto_apply:
        _apply_key_item_effect(def, add)

    world_updated.emit()
    return true


func _csv_escape(s: String) -> String:
    var t := s
    if t.find("\"") != -1:
        t = t.replace("\"", "\"\"")
    var need_quote := false
    if t.find(",") != -1:
        need_quote = true
    if t.find("\n") != -1:
        need_quote = true
    if t.find("\r") != -1:
        need_quote = true
    if need_quote:
        return "\"" + t + "\""
    return t


func _safe_filename_component(s: String) -> String:
    var t := s
    t = t.replace(":", "-")
    t = t.replace("/", "-")
    t = t.replace("\\", "-")
    t = t.replace(" ", "_")
    t = t.replace("\t", "_")
    return t


func _ensure_user_dir(dir_path: String) -> bool:
    if dir_path == "":
        return false
    DirAccess.make_dir_recursive_absolute(dir_path)
    var da := DirAccess.open(dir_path)
    if da == null:
        return false
    return true


func _globalize_user_path(user_path: String) -> String:
    if user_path.begins_with("user://"):
        return ProjectSettings.globalize_path(user_path)
    return user_path


func _is_active_stock_record(rec: Dictionary) -> bool:
    if float(rec.get("qty", 0.0)) != 0.0:
        return true
    if float(rec.get("target", 0.0)) != 0.0:
        return true
    if float(rec.get("prod", 0.0)) != 0.0:
        return true
    if float(rec.get("cons", 0.0)) != 0.0:
        return true
    return false


static func game_version() -> String:
    return str(ProjectSettings.get_setting("application/config/version",""))

func build_action_log_text() -> String:
    var lines: Array[String] = []
    var city_id := String(player.get("city", ""))
    var location := get_city_name(city_id)
    if bool(player.get("enroute", false)):
        var dest_id := String(player.get("dest", ""))
        location += " → " + get_city_name(dest_id)

    lines.append("Guild of Merchants 行動ログ")
    lines.append("出力日時: %s" % Time.get_datetime_string_from_system())
    lines.append("ゲーム内日時: %s / Day %d / T%d/%d" % [
        format_date(),
        int(day),
        int(turn) + 1,
        max(1, int(turns_per_day)),
    ])
    lines.append("現在地: %s" % location)
    lines.append("所持金: %.1f" % float(player.get("cash", 0.0)))
    lines.append("積載量: %d/%d" % [_cargo_used(player), int(player.get("cap", 0))])
    lines.append("総合信用: %.1f" % float(rep_global))
    lines.append("記録件数: %d/%d" % [event_log.size(), event_log_max])
    lines.append("")
    lines.append("--- 古い順 ---")

    if event_log.is_empty():
        lines.append("（記録はまだありません）")
    else:
        for entry in event_log:
            lines.append(String(entry))

    return "\n".join(lines) + "\n"


func export_action_log_txt(tag: String = "action_log") -> String:
    var dir_path := "user://exports"
    if not _ensure_user_dir(dir_path):
        return ""

    var ts := _safe_filename_component(Time.get_datetime_string_from_system().replace("T", "_"))
    var fname := "%s_day%04d_%s.txt" % [tag, int(day), ts]
    var path := dir_path + "/" + fname

    var f := FileAccess.open(path, FileAccess.WRITE)
    if f == null:
        return ""

    f.store_string("Game version: %s\n" % game_version() + build_action_log_text())
    f.flush()
    return _globalize_user_path(path)


func build_economy_snapshot_csv(include_inactive: bool = false) -> String:
    var lines: Array[String] = []
    lines.append("day,city_id,city_name,province,rank,is_port,port_level,product_id,product_name,category,qty,target,target_eff,delta,ratio,prod_per_day,cons_per_day,mid_price,bid_price,ask_price,game_version")

    var cids: Array = cities.keys()
    cids.sort()

    for cid_any in cids:
        var cid: String = String(cid_any)
        if not stock.has(cid):
            continue
        var city_row: Dictionary = cities.get(cid, {}) as Dictionary
        var city_name: String = String(city_row.get("name", cid))
        var province: String = String(city_row.get("province", ""))
        var rank: int = int(city_row.get("rank", 3))

        var is_port: int = 0
        var port_level: int = 0
        if city_ports.has(cid):
            is_port = 1
            var pr: Dictionary = city_ports.get(cid, {}) as Dictionary
            port_level = int(pr.get("port_level", 0))

        var recs: Dictionary = stock[cid] as Dictionary
        var pids: Array = recs.keys()
        pids.sort()

        for pid_any in pids:
            var pid: String = String(pid_any)
            var rec: Dictionary = recs.get(pid, {}) as Dictionary
            if not include_inactive and not _is_active_stock_record(rec):
                continue

            var qty: float = max(0.0, float(rec.get("qty", 0.0)))
            var target_base: float = max(1.0, float(rec.get("target", 1.0)))
            var target_eff: float = max(1.0, _target_eff(cid, pid, target_base))
            var delta: float = qty - target_eff
            var ratio: float = 0.0
            if target_eff > 0.0:
                ratio = qty / target_eff

            var prod_per_day: float = float(rec.get("prod", 0.0))
            var cons_per_day: float = float(rec.get("cons", 0.0))

            var pname: String = get_product_name(pid)
            var cat: String = "general"
            if product_category != null and product_category.has(pid):
                cat = String(product_category.get(pid, "general"))

            var mid: float = 0.0
            if products.has(pid):
                mid = float((products.get(pid, {}) as Dictionary).get("base", 0.0))
            if price.has(cid):
                var pc: Dictionary = price[cid] as Dictionary
                if pc.has(pid):
                    mid = float(pc.get(pid, mid))

            var sp: float = _spread_for(cid, pid)
            var ask: float = max(1.0, mid * (1.0 + sp * 0.5))
            var bid: float = max(1.0, mid * (1.0 - sp * 0.5))

            var row := [
                str(day),
                _csv_escape(cid),
                _csv_escape(city_name),
                _csv_escape(province),
                str(rank),
                str(is_port),
                str(port_level),
                _csv_escape(pid),
                _csv_escape(pname),
                _csv_escape(cat),
                ("%.2f" % qty),
                ("%.2f" % target_base),
                ("%.2f" % target_eff),
                ("%.2f" % delta),
                ("%.3f" % ratio),
                ("%.3f" % prod_per_day),
                ("%.3f" % cons_per_day),
                ("%.2f" % mid),
                ("%.2f" % bid),
                ("%.2f" % ask),
            ]
            row.append(_csv_escape(game_version()))
            lines.append(",".join(row))

    return "\n".join(lines)


func export_economy_snapshot_csv(tag: String = "eco", include_inactive: bool = false) -> String:
    var dir_path := "user://exports"
    if not _ensure_user_dir(dir_path):
        return ""

    var ts := _safe_filename_component(Time.get_datetime_string_from_system().replace("T", "_"))
    var fname := "%s_day%04d_%s.csv" % [tag, int(day), ts]
    var path := dir_path + "/" + fname

    var f := FileAccess.open(path, FileAccess.WRITE)
    if f == null:
        return ""

    f.store_string(build_economy_snapshot_csv(include_inactive))
    f.flush()
    return _globalize_user_path(path)


func build_economy_report_text(top_n: int = 5) -> String:
    var lines: Array[String] = []
    lines.append("Economy Report | Day %d" % int(day))
    lines.append("Cities=%d  Products=%d  Ports=%d" % [cities.size(), products.size(), city_ports.size()])
    lines.append("")

    var pid_set: Dictionary = {}
    for cid_any in stock.keys():
        var recs: Dictionary = stock[cid_any] as Dictionary
        for pid_any in recs.keys():
            pid_set[String(pid_any)] = true
    var pids: Array = pid_set.keys()
    pids.sort()

    for pid_any in pids:
        var pid: String = String(pid_any)
        if not products.has(pid):
            continue

        var rows: Array[Dictionary] = []
        var min_ratio: float = 999.0
        var max_ratio: float = 0.0
        var min_ask: float = 999999.0
        var max_ask: float = 0.0

        for cid_any2 in stock.keys():
            var cid: String = String(cid_any2)
            var recs2: Dictionary = stock[cid] as Dictionary
            if not recs2.has(pid):
                continue

            var rec: Dictionary = recs2.get(pid, {}) as Dictionary
            var qty: float = max(0.0, float(rec.get("qty", 0.0)))
            var target_base: float = max(1.0, float(rec.get("target", 1.0)))
            var target_eff: float = max(1.0, _target_eff(cid, pid, target_base))
            var ratio: float = 0.0
            if target_eff > 0.0:
                ratio = qty / target_eff

            var mid: float = float((products[pid] as Dictionary).get("base", 0.0))
            if price.has(cid):
                var pc: Dictionary = price[cid] as Dictionary
                if pc.has(pid):
                    mid = float(pc.get(pid, mid))

            var sp: float = _spread_for(cid, pid)
            var ask: float = max(1.0, mid * (1.0 + sp * 0.5))

            min_ratio = min(min_ratio, ratio)
            max_ratio = max(max_ratio, ratio)
            min_ask = min(min_ask, ask)
            max_ask = max(max_ask, ask)

            rows.append({
                "cid": cid,
                "qty": qty,
                "target_eff": target_eff,
                "ratio": ratio,
                "ask": ask,
                "delta": qty - target_eff,
            })

        if rows.is_empty():
            continue

        if min_ratio > 0.95 and max_ratio < 1.05:
            continue

        var pname: String = String((products[pid] as Dictionary).get("name", pid))
        lines.append("[%s] %s | ratio %.2f..%.2f | ask %.1f..%.1f" % [pid, pname, min_ratio, max_ratio, min_ask, max_ask])

        var shortage := rows.duplicate()
        shortage.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
            return float(a.get("ratio", 0.0)) < float(b.get("ratio", 0.0))
        )

        var surplus := rows.duplicate()
        surplus.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
            return float(a.get("ratio", 0.0)) > float(b.get("ratio", 0.0))
        )

        lines.append("  shortage:")
        var lim1: int = min(top_n, shortage.size())
        for i in range(lim1):
            var r: Dictionary = shortage[i]
            var cid: String = String(r.get("cid", ""))
            var cname: String = String((cities.get(cid, {}) as Dictionary).get("name", cid))
            lines.append("    - %s (%.2f) qty %.1f / %.1f ask %.1f" % [cname, float(r.get("ratio", 0.0)), float(r.get("qty", 0.0)), float(r.get("target_eff", 0.0)), float(r.get("ask", 0.0))])

        lines.append("  surplus:")
        var lim2: int = min(top_n, surplus.size())
        for j in range(lim2):
            var r2: Dictionary = surplus[j]
            var cid2: String = String(r2.get("cid", ""))
            var cname2: String = String((cities.get(cid2, {}) as Dictionary).get("name", cid2))
            lines.append("    - %s (%.2f) qty %.1f / %.1f ask %.1f" % [cname2, float(r2.get("ratio", 0.0)), float(r2.get("qty", 0.0)), float(r2.get("target_eff", 0.0)), float(r2.get("ask", 0.0))])

        lines.append("")

    if lines.size() <= 3:
        lines.append("(No notable imbalance yet)")

    return "\n".join(lines)


func export_economy_report_txt(tag: String = "eco_report", top_n: int = 5) -> String:
    var dir_path := "user://exports"
    if not _ensure_user_dir(dir_path):
        return ""

    var ts := _safe_filename_component(Time.get_datetime_string_from_system().replace("T", "_"))
    var fname := "%s_day%04d_%s.txt" % [tag, int(day), ts]
    var path := dir_path + "/" + fname

    var f := FileAccess.open(path, FileAccess.WRITE)
    if f == null:
        return ""

    f.store_string("Game version: %s\n" % game_version() + build_economy_report_text(top_n))
    f.flush()
    return _globalize_user_path(path)

func _apply_key_item_effect(def: Dictionary, qty_added: int) -> void:
    if def.is_empty() or player == null:
        return

    var effect_type: String = String(def.get("effect_type", "")).to_lower()
    var target: String = String(def.get("effect_target", ""))
    var value_f: float = float(_num(def.get("effect_value", 0.0)))

    match effect_type:
        "cap_add", "cargo_cap_add":
            var delta: int = int(round(value_f)) * max(1, qty_added)
            if delta != 0:
                player["cap"] = int(player.get("cap", 0)) + delta
                _world_message("積載量が%d増えた。" % delta)

        "travel_tax_mult":
            # パッシブ効果。ゲーム中に毎回見せる必要はないのでデバッグログのみ。
            if target != "" and value_f > 0.0:
                var pct: int = int(round(value_f * 100.0))
                var msg: String = "%sでの通行税が %d%% になった。" % [target, pct]
                if has_method("humanize_ids"):
                    msg = humanize_ids(msg)
                _log(msg)

        _:
            pass


func has_key_item(id: String) -> bool:
    if player == null:
        return false
    var inv := player.get("key_items", {}) as Dictionary
    return int(inv.get(id, 0)) > 0

func remove_key_item(id: String, count: int = 1) -> void:
    if _mr4_owner != null:
        return
    # クエスト消費型のキーアイテム用（使わないものは呼ばなくてよい）
    if count <= 0:
        return
    if player == null:
        return

    var inv := player.get("key_items", {}) as Dictionary
    if not inv.has(id):
        return

    var cur: int = int(inv.get(id, 0))
    cur -= count
    if cur > 0:
        inv[id] = cur
    else:
        inv.erase(id)
    player["key_items"] = inv
