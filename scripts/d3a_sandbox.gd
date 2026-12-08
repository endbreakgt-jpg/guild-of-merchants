extends Node2D
## Explicit entry point. Do not instantiate the legacy Story, HUD or debugger.

@onready var status: Label = $Status

var world: World
var order_policy := ""
var startup_error := ""


func _ready() -> void:
    var policy := order_policy if not order_policy.is_empty() else "floor_v1"
    var options := OS.get_cmdline_user_args()
    if order_policy.is_empty() and not options.is_empty():
        if options.size() != 1 or not options[0].begins_with("--order-policy="):
            _fail("指定できる引数は --order-policy=floor_v1 または reorder_lot_v1 です")
            return
        policy = options[0].trim_prefix("--order-policy=")
    var candidate := World.new()
    candidate.name = "World"
    var selected := candidate.select_d3a_sandbox(self, policy)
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
    status.hide()
    var ui := preload("res://scripts/d3a_sandbox_view.gd").new()
    ui.name = "SandboxView"
    ui.world = world
    add_child(ui)


func _fail(reason: String) -> void:
    startup_error = reason
    status.text = "D-3a sandbox 起動停止: " + reason
    push_error(status.text)
