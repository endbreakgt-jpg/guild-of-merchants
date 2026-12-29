extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    var disabled_scene = SANDBOX.instantiate()
    disabled_scene.order_policy = "floor_v1"
    disabled_scene.contract_mode = "off"
    root.add_child(disabled_scene)
    var disabled_ui = disabled_scene.get_node("SandboxView")
    assert(disabled_ui._contracts_button == null and "契約・護衛" in disabled_ui._notice.text)
    disabled_scene.free()
    var scene = SANDBOX.instantiate()
    scene.order_policy = "floor_v1"
    scene.contract_mode = "procurement_v1"
    root.add_child(scene)
    var w: World = scene.world
    var ui = scene.get_node("SandboxView")
    var panel = ui._contracts_panel
    assert("現在地の「契約」から受諾" in ui._notice.text and "契約・護衛" not in ui._notice.text)
    assert(w.d3a_step_day().ok)
    await process_frame
    for i in range(3):
        ui._contracts_button.pressed.emit()
        assert(panel.visible and not ui._market_pane.visible and panel._tab.has_focus())
        var escape := InputEventKey.new()
        escape.keycode = KEY_ESCAPE
        escape.pressed = true
        root.push_input(escape, true)
        assert(not panel.visible and ui._market_pane.visible and ui._contracts_button.has_focus())
    ui._contracts_button.pressed.emit()
    assert(panel._items.item_count > 0)
    panel._items.item_selected.emit(0)
    assert("商品対価" in panel._details.text and "適格貨物" in panel._details.text and "税 0.000G" in panel._details.text)
    panel._prepare.pressed.emit()
    assert(not panel._confirm.disabled)
    assert(w.d3b_contract_history().is_empty())
    w.step_one_turn()
    panel._confirm.pressed.emit()
    assert("古く" in panel._feedback.text and w.d3b_contract_history().is_empty())
    panel._prepare.pressed.emit()
    panel._confirm.pressed.emit()
    assert(w.d3b_contract_history().size() == 1 and panel._tab.selected == 1)
    assert("受諾" in ui._contract_notice.text)
    panel._items.item_selected.emit(0)
    panel._destination.pressed.emit()
    assert(ui._map_mode and not panel.visible and ui._contracts_button.disabled)
    ui._map_switch.pressed.emit()
    ui._contracts_button.pressed.emit()
    panel._tab.select(1)
    panel._tab.item_selected.emit(1)
    panel._items.item_selected.emit(0)
    panel._prepare.pressed.emit()
    assert("返金" in panel._feedback.text and not panel._confirm.disabled)
    panel._confirm.pressed.emit()
    assert(w.d3b_contract_history()[0].status == "CANCELLED" and "取消" in ui._contract_notice.text)
    assert(w.d3a_depart(w.d3a_quote_move("RE0003")).ok)
    assert(not panel.visible and ui._contracts_button.disabled and w.d3b_contract_board().is_empty())
    scene.free()
    print("A-05 contract UI board/history, focus, stale, acceptance, map, cancellation and travel gate OK")
    quit()
