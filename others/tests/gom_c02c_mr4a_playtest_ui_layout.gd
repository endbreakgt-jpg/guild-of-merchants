extends SceneTree

func _initialize():
    run.call_deferred()

func run():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    var ui = scene.get_node("SandboxView")
    for resolution in [Vector2i(1280, 720), Vector2i(1920, 1080), Vector2i(1024, 768), Vector2i(1600, 720)]:
        root.size = resolution
        for frame in 8:
            await process_frame
        print(resolution, " logical ", ui.size, " content ", ui._body.size, " map ", ui._map_container.size, " market ", ui._market.size)
        assert(ui.size == root.get_visible_rect().size and ui.get_child(0).size == ui.size)
        assert(ui._body.size.x <= ui.size.x and ui._body.size.y <= ui.size.y)
        assert(ui._map_container.get_child(0).size == Vector2i(ui._map_container.size))
        for button in [ui._confirm, ui._move, ui._day, ui._maximum]:
            assert(ui.get_global_rect().encloses(button.get_global_rect()))
    ui._market.get_root().get_first_child().select(0)
    ui._maximum.pressed.emit()
    assert(ui._quantity.value == 5 and not ui._confirm.disabled)
    ui._direction.current_tab = 1
    assert(ui._confirm.disabled and ui._quote.is_empty())
    ui._market.get_root().get_first_child().select(0)
    assert(ui._confirm.disabled and ui._quote_details.text.contains("不足"))
    assert(ui._map.base_map != null)
    var mouse := InputEventMouseButton.new()
    mouse.pressed = true
    mouse.button_index = MOUSE_BUTTON_LEFT
    mouse.position = ui._map._tex_to_screen(ui._map.city_positions.RE0002)
    assert(ui._map.get_viewport_rect().has_point(mouse.position))
    ui._map.get_viewport().push_input(mouse, true)
    assert(ui._confirm.disabled and ui._market_status.text == "未観測")
    ui._prepare_move()
    assert(not ui._move.disabled and ui._map._selected_route.size() == 2)
    var esc := InputEventKey.new()
    esc.keycode = KEY_ESCAPE
    esc.pressed = true
    root.push_input(esc, true)
    assert(ui._city == "RE0001" and ui._move.disabled and scene.market.revision == 0)
    ui._direction.current_tab = 0
    ui._guide.target.pressed.emit()
    ui._maximum.pressed.emit()
    ui._market.get_root().get_child(1).select(0)
    assert(ui._quantity.value == 1 and ui._quantity.get_line_edit().text == "1")
    ui._day.pressed.emit()
    while ui._busy:
        await process_frame
    assert(ui._guide.step == 6 and scene.world.day == 120)
    assert(scene.market.advance(false, "orders").is_empty())
    ui._refresh()
    assert(ui._day.disabled and ui._confirm.disabled and ui._notice.text.contains("停止"))
    scene.free()
    scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    ui = scene.get_node("SandboxView")
    ui._market.get_root().get_child(1).select(0)
    assert(ui._quote.pid != "PR001" and not ui._confirm.disabled)
    ui._confirm.pressed.emit()
    while ui._busy:
        await process_frame
    assert(ui._guide.step == 6 and scene.market.revision == 1)
    print("layout OK")
    scene.free()
    quit()
