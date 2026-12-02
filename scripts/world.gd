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
@export_enum("off", "observe_v1", "purchase_v1") var order_mode := "off":
    set(value):
        if value == "purchase_v1" and is_node_ready() and not _purchase_config_valid():
            push_error("purchase_v1 requires commissioned logistics and accounting or finite finance.")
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
        if not value and is_node_ready() and order_mode == "purchase_v1":
            push_error("Switch order_mode before disabling commissioned logistics.")
            return
        enable_commission_logistics = value
@export_range(0.0, 2.0) var commission_source_keep_ratio := 1.0
@export_range(0.0, 1.0) var logistics_target_fill_ratio := 0.8
@export_range(0.0, 100.0) var logistics_reward_base := 3.0
@export_range(0.0, 10.0) var logistics_reward_per_cap_day := 0.25
@export var logistics_allow_empty_move := true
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
var weekly_re