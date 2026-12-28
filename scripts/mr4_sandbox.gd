extends Node2D

var _launch_mode := "off"
@export_enum("off", "profit_v1", "carrier_v1") var competition: String:
    get:
        return _launch_mode
    set(value):
        if not is_inside_tree():
            _launch_mode = value

var _background := "off"
@export_enum("off", "background_v1") var background: String:
    get:
        return _background
    set(value):
        if not is_inside_tree():
            _background = value

var world: World
var ledger := preload("res://scripts/mr4_ledger.gd").new()
var render := true
var market
var startup_error := ""


func _factor(args: PackedStringArray) -> int:
    var factor := 0
    for arg in args:
        if arg == "--mr5bb-factor":
            return -1
        if arg.begins_with("--mr5bb-factor="):
            if factor != 0 or background != "background_v1" or competition != "carrier_v1":
                return -1
            factor = {"0.025":1, "0.05":2}.get(arg.trim_prefix("--mr5bb-factor="), -1)
    return factor if factor != 0 else 2


func _shock(args: PackedStringArray, factor: int) -> String:
    var mode := ""
    for arg in args:
        if arg == "--mr5bbb1" or arg.begins_with("--mr5bbb1="):
            if mode != "" or not arg in ["--mr5bbb1=off", "--mr5bbb1=rt01_v1"]:
                return "invalid"
            mode = arg.trim_prefix("--mr5bbb1=")
    if mode == "rt01_v1" and (factor != 1 or competition != "carrier_v1" or background != "background_v1"):
        return "invalid"
    return mode


func _ale(args: PackedStringArray, factor: int, road: String) -> String:
    var mode := ""
    for arg in args:
        if arg == "--mr5bbb2" or arg.begins_with("--mr5bbb2="):
            if mode != "" or not arg in ["--mr5bbb2=off", "--mr5bbb2=ale_v1"]:
                return "invalid"
            mode = arg.trim_prefix("--mr5bbb2=")
    if mode == "ale_v1" and (factor != 1 or competition != "carrier_v1" or background != "background_v1" or road == "rt01_v1"):
        return "invalid"
    return mode


func _relay(args: PackedStringArray, road: String, ale: String) -> String:
    var mode := ""
    for arg in args:
        if arg == "--mr5b2a" or arg.begins_with("--mr5b2a="):
            if mode != "" or not arg in ["--mr5b2a=off","--mr5b2a=relay_v1"]:
                return "invalid"
            mode = arg.trim_prefix("--mr5b2a=")
    if mode == "relay_v1" and (competition != "carrier_v1" or road == "rt01_v1" or ale == "ale_v1"):
        return "invalid"
    return mode


func _profit(args: PackedStringArray,auto: String) -> String:
    var mode := ""
    for arg in args:
        if arg.begins_with("--mr5b2c"):
            if mode != "" or not arg in ["--mr5b2c=off","--mr5b2c=guard_v1","--mr5b2c=floor_v1"]:
                return "invalid"
            mode = arg.get_slice("=",1)
    if mode in ["","off"]:
        return "off"
    if auto != "auto_v1" or competition != "carrier_v1":
        return "invalid"
    return mode


func _auto(args: PackedStringArray, relay: String) -> String:
    var mode := ""
    for arg in args:
        if arg == "--mr5b2b" or arg.begins_with("--mr5b2b="):
            if mode != "" or not arg in ["--mr5b2b=off","--mr5b2b=auto_v1"]:
                return "invalid"
            mode = arg.trim_prefix("--mr5b2b=")
    return "invalid" if mode == "auto_v1" and (relay != "relay_v1" or competition != "carrier_v1") else mode


func _position(args: PackedStringArray) -> String:
    var mode := ""
    for arg in args:
        if arg == "--mr5b2e1a2" or arg.begins_with("--mr5b2e1a2="):
            if mode != "" or not arg in ["--mr5b2e1a2=off", "--mr5b2e1a2=reposition_v1",
                    "--mr5b2e1a2=placement_v1", "--mr5b2e1a2=both_v1"]:
                return "invalid"
            mode = arg.get_slice("=", 1)
    if mode == "":
        return "off"
    return mode


func _ready() -> void:
    for option in OS.get_cmdline_user_args():
        if option.begins_with("--mr5a="):
            _launch_mode = option.trim_prefix("--mr5a=")
        if option.begins_with("--mr5bb="):
            _background = option.trim_prefix("--mr5bb=")
    if not competition in ["off", "profit_v1", "carrier_v1"]:
        startup_error = "unknown competition mode"
        $Status.text = startup_error
        return
    if background != "off" and (background != "background_v1" or competition != "carrier_v1"):
        startup_error = "invalid background mode"
        $Status.text = startup_error
        return
    var factor := _factor(OS.get_cmdline_user_args())
    if factor < 0:
        startup_error = "invalid background factor"
        $Status.text = startup_error
        return
    var shock := _shock(OS.get_cmdline_user_args(), factor)
    if shock == "invalid":
        startup_error = "invalid road shock"
        $Status.text = startup_error
        return
    var ale := _ale(OS.get_cmdline_user_args(), factor, shock)
    if ale == "invalid":
        startup_error = "invalid demand shock"
        $Status.text = startup_error
        return
    var relay := _relay(OS.get_cmdline_user_args(), shock, ale)
    if relay == "invalid":
        startup_error = "invalid relay mode"
        $Status.text = startup_error
        return
    var auto := _auto(OS.get_cmdline_user_args(), relay)
    if auto == "invalid":
        startup_error = "invalid relay autonomy mode"
        $Status.text = startup_error
        return
    var profit := _profit(OS.get_cmdline_user_args(),auto)
    if profit == "invalid":
        startup_error = "invalid carrier profit mode"
        $Status.text = startup_error
        return
    var position_mode := _position(OS.get_cmdline_user_args())
    if position_mode == "invalid" or (position_mode != "off" and (profit != "guard_v1" or factor != 1)):
        startup_error = "invalid carrier position mode"
        $Status.text = startup_error
        return
    var infra_cfg := preload("res://scripts/mr5b_infra_config.gd")
    var queue_cfg := preload("res://scripts/mr5b_infra_queue.gd")
    var freight := infra_cfg.mode(OS.get_cmdline_user_args())
    var queue_mode := queue_cfg.mode(OS.get_cmdline_user_args(), freight)
    var pay_mode := queue_cfg.payment_mode(OS.get_cmdline_user_args(), freight, queue_mode)
    var goods_mode := infra_cfg.goods_mode(OS.get_cmdline_user_args(), freight, queue_mode, pay_mode)
    var road_level_mode := infra_cfg.road_level_mode(OS.get_cmdline_user_args(), freight, queue_mode, pay_mode, goods_mode)
    var capacity_mode := infra_cfg.capacity_mode(OS.get_cmdline_user_args(), road_level_mode)
    if "invalid" in [capacity_mode, queue_mode, pay_mode, goods_mode, road_level_mode]:
        startup_error = "invalid infrastructure configuration"
        $Status.text = startup_error
        return
    if freight != "legacy" and (freight == "invalid" or competition != "carrier_v1" or background != "background_v1" \
            or factor != 1 or shock == "rt01_v1" or ale == "ale_v1" or relay != "relay_v1" \
            or auto != "auto_v1" or profit != "guard_v1" or position_mode != "reposition_v1"):
        startup_error = "invalid infrastructure configuration"
        $Status.text = startup_error
        return
    var candidate := World.new()
    candidate.name = "World"
    var selected := candidate.select_mr4_sandbox(self)
    if selected.ok:
        seed(40401)
        add_child(candidate)
        selected = candidate.economy_profile_status()
    if selected.ok:
        market = preload("res://scripts/mr4_trade.gd").new()
        if market.start(candidate, factor, shock == "rt01_v1", ale == "ale_v1", relay == "relay_v1", auto == "auto_v1", profit, position_mode, freight, goods_mode, road_level_mode):
            world = candidate
            $Status.hide()
            if render:
                world.world_updated.connect(_record)
                var ui := preload("res://scripts/mr4_view.gd").new()
                ui.world = world
                ui.name = "SandboxView"
                add_child(ui)
            return
    startup_error = selected.get("error", "invalid MR4 configuration")
    $Status.text = "MR-4 起動停止 " + startup_error
    market = null
    candidate.queue_free()


func _record() -> void:
    if market.revision > ledger.revision:
        ledger.record(market.revision, market.log_rows.back(), world)
