extends SceneTree

func _initialize() -> void:
    run.call_deferred()

func run() -> void:
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    var m = scene.market
    var ui = scene.get_node("SandboxView")
    for frame in 5:
        await process_frame
    print("viewport/view/background/map ", root.get_visible_rect(), ui.size, ui.get_child(0).size, ui._map_container.size)
    var buy = m.quote("RE0001/free/PR001/sell", 2)
    print(buy)
    assert(m.trade(buy))
    var trip = m.move_quote("RE0002")
    print(trip)
    assert(m.depart(trip))
    for day in 2:
        assert(not m.advance().is_empty())
    var sale = m.quote("RE0002/industry:RE0002:SAWMILL/PR001/buy", 2)
    print(sale)
    assert(m.trade(sale))
    print("cash ", scene.world.player.cash, " cargo ", m.lots)
    assert(scene.world.player.cash > 500 and m.used() == 0)
    scene.free()
    quit()
