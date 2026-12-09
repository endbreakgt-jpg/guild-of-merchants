extends Node2D
## Explicit entry point. Do not instantiate the legacy Story, HUD or debugger.

@onready var status: Label = $Status

var world: World
var order_policy := ""
var contract_mode := ""
var startup_error := ""


func _ready() -> void:
    var policy := order_policy if not order_policy.is_empty() else "floor_v1"
    # Existing scene-based runners inject the order policy and keep contracts off.
    var contracts := contract_mode if not contract_mode.is_empty() else ("procurement_v1" if order_policy.is_empty() else "off")
    if order_policy.is_empty() and contract_mode.is_empty():
        var seen := {}
        for option in OS.get_cmdline_user_args():
            var key := option.get_slice("=", 0)
            if seen.has(key) or option.get_slice_count("=") != 2 or not key in ["--order-policy", "--contract-mode"]:
                _fail("引数は --order-policy=floor_v1|reorder_lot_v1 と --contract-mode=off|procurement_v1")
                return
            seen[key] = true
            if key == "--order-policy":
                policy = option.get_slice("=", 1)
            else:
                contracts = option.get_slice("=", 1)
    var candidate := World.new()
    candidate.name = "World"
    var selected := candidate.select_d3a_sandbox(self, policy, contracts)
    if not selected.ok:
        candidate.free()
        _fail(str(selected.error))
        return
    seed(40401)
    add_child(candidate)
    var check := candidate.economy_profile_status()
    if not check.ok:
        candidate.queue_free()
        _fail(str(check.error))
        return
    world = candidate
    order_policy = policy
    contract_mode = contracts
    status.hide()
    var ui := preload("res://scripts/d3a_sandbox_view.gd").new()
    ui.name = "SandboxView"
    ui.world = world
    add_child(ui)


func _fail(reason: String) -> void:
    startup_error = reason
    status.text = "D-3a sandbox 起動停止: " + reason
    push_error(status.text)
