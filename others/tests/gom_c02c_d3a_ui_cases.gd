extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")
const PRODUCT := "PR001"


func _initialize() -> void:
    call_deferred("_run")


func _market_row(market: ItemList, pid: String) -> int:
    for index in range(market.item_count):
        if market.get_item_metadata(index) == pid:
            return index
    assert(false, "The market must list " + pid)
    return -1


func _run() -> void:
    var scene = SANDBOX.instantiate()
    root.add_child(scene)
    var w: World = scene.world
    var ui = scene.get_node("SandboxView")
    assert(ui._map.base_map != null, "The sandbox must show the existing map")
    assert(w.d3a_market_observation("RE0002").status == "unobserved")
    await process_frame
    for cycle in range(3):
        ui._map_switch.pressed.emit()
        assert(ui._map_mode and ui._confirm.disabled)
        ui._map_switch.pressed.emit()
        assert(not ui._map_mode)
    ui._map_switch.pressed.emit()
    var mouse := InputEventMouseButton.new()
    mouse.pressed = true
    mouse.button_index = MOUSE_BUTTON_LEFT
    mouse.position = ui._map._tex_to_screen(ui._map.city_positions.RE0002)
    ui._map.get_viewport().push_input(mouse, true)
    assert(ui._city == "RE0002", "Click the existing MAP to browse the remote market")
    var esc := InputEventKey.new()
    esc.pressed = true
    esc.keycode = KEY_ESCAPE
    root.push_input(esc, true)
    assert(not ui._map_mode and ui._map_switch.has_focus())
    ui._select_city("RE0002")
    assert(ui._market.item_count == 0 and ui._confirm.disabled)
    assert("未取得" in ui._market_status.text)
    ui._select_city("RE0001")
    var index := _market_row(ui._market, PRODUCT)
    ui._market.item_selected.emit(index)
    assert(not ui._confirm.disabled)
    assert("容量 8/個" in ui._market.get_item_text(index))
    assert("選択 1個で 8（+8） / 取引後の積載 8/40" in ui._quote_details.text)
    ui._quantity.value = 2
    assert("容量 8/個 / 選択 2個で 16（+16） / 取引後の積載 16/40" in ui._quote_details.text)
    assert(w.player.cargo.is_empty())
    ui._confirm.pressed.emit()
    assert(w.player.cargo[PRODUCT] == 2 and "積載 16/40" in ui._title.text)
    assert("容量 8/個" in ui._cargo.get_item_text(0))
    assert("取引成立" in ui._notice.text)
    assert(w.d3a_step_day().ok)

    # Force a local acceptance window, then restore stock plus the unit actually sold.
    var stock: Dictionary = w.stock.RE0001[PRODUCT]
    var opening_stock: float = stock.qty
    stock.qty = 0.9
    ui._cargo.item_selected.emit(0)
    assert(not ui._confirm.disabled)
    ui._quantity.value = 2
    assert("容量 8/個 / 選択 2個で 16（-16） / 取引後の積載 0/40" in ui._quote_details.text)
    ui._quantity.value = 1
    assert("選択 1個で 8（-8） / 取引後の積載 8/40" in ui._quote_details.text)
    assert(w.player.cargo[PRODUCT] == 2)
    ui._confirm.pressed.emit()
    assert(w.player.cargo[PRODUCT] == 1 and "積載 8/40" in ui._title.text)
    stock.qty = opening_stock + 1.0
    assert(w.d3a_market_observation("RE0002").status == "first_report_pending")
    var original: float = w.price.RE0002[PRODUCT]
    w.price.RE0002[PRODUCT] = 1234.0
    var fingerprint := w.make_market_trial_checkpoint_json()
    seed(9)
    var expected_rng := randi()
    seed(9)
    ui._select_city("RE0002")
    assert(ui._market.item_count == 0 and "1234" not in ui._market_status.text)
    assert(w.d3a_market_observation("RE0002").status == "first_report_pending")
    assert(randi() == expected_rng and w.make_market_trial_checkpoint_json() == fingerprint)
    w.price.RE0002[PRODUCT] = original
    var known_day120: Dictionary = w._d3a_intel._pending.RE0003.rows["PR003"].duplicate()
    ui._prepare.pressed.emit()
    assert(not ui._move.disabled)
    ui._move.pressed.emit()
    assert(w.player.enroute and ui._confirm.disabled)
    assert(w.d3a_step_day().ok and w.d3a_step_day().ok)
    assert(w.player.city == "RE0002" and ui._map._pick_origin == "RE0002")
    assert(w.d3a_market_observation("RE0002").source == "local")
    assert(w.player_move("RE0001"))
    while w.day < 127:
        assert(w.d3a_step_day().ok)
    var visited := w.d3a_market_observation("RE0002")
    assert(visited.source == "visit" and visited.observed_day == 122)
    var weekly := w.d3a_market_observation("RE0003")
    assert(weekly.source == "weekly" and weekly.observed_day == 120 and weekly.received_day == 127 and weekly.age == 7)
    assert(weekly.rows["PR003"] == known_day120)
    weekly.rows["PR003"].bid = -1234
    assert(w.d3a_market_observation("RE0003").rows["PR003"] == known_day120)
    ui._select_city("RE0003")
    assert("観測 Day 120 / 受信 Day 127 / 経過 7日" in ui._market_status.text)
    var remote_index := _market_row(ui._market, "PR003")
    assert("容量 %d/個" % w.products.PR003.size in ui._market.get_item_text(remote_index))
    ui._market.item_selected.emit(remote_index)
    assert(ui._confirm.disabled and ui._quote.is_empty())
    assert("取引後の積載" not in ui._quote_details.text)
    scene.free()
    print("A-04 scene input, capacity previews, remote isolation, visit precedence and weekly lag OK")
    quit()
