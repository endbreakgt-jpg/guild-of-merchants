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
    ui._map.city_picked.emit("RE0002")
    assert(ui._confirm.disabled and ui._market_status.text == "未観測")
    ui._prepare_move()
    assert(not ui._move.disabled and ui._map._selected_route.size() == 2)
    var esc := InputEventAction.new()
    esc.action = "ui_cancel"
    esc.pressed = true
    ui._unhandled_key_input(esc)
    assert(ui._city == "RE0001" and ui._move.disabled and scene.market.revision == 0)
    print("layout OK")
    scene.free()
    quit()
