extends SceneTree

var scene
var ui
var m
var w
var states := []

func _initialize():
    run.call_deferred()

func snapshot():
    var core = w._market_trial
    var data = core.checkpoint(w.day, w.turn, w.stock, w.price, w._market_trial_funds())
    return [core.checkpoint_json(data).sha256_text(), w.player.duplicate(true), m.lots.duplicate(true), m.revision]

func commit(button):
    var prior = m.revision
    button.pressed.emit()
    assert(ui._busy and ui._notice.text.contains("処理中"))
    button.pressed.emit()
    while ui._busy:
        await process_frame
    assert(m.revision == prior + 1)
    states.append(snapshot())

func play(guided: bool):
    scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    ui = scene.get_node("SandboxView")
    w = scene.world
    m = scene.market
    states = [snapshot()]
    var guide = ui._guide
    if guided:
        guide.target.pressed.emit()
        assert(guide.step == 1 and ui._quantity.value == 2)
    else:
        guide.toggle.pressed.emit()
        ui._market.get_root().get_first_child().select(0)
        ui._quantity.value = 2
    assert(states[0] == snapshot())
    var stale = ui._quote
    await commit(ui._confirm)
    assert(not m.trade(stale) and ui._quote.remaining == 6)
    if guided:
        assert(guide.step == 2)
        guide.target.pressed.emit()
    else:
        ui._select_city("RE0002")
    ui._prepare.pressed.emit()
    assert(ui._move_quote.total == 4.56 or is_equal_approx(ui._move_quote.total, 4.56))
    await commit(ui._move)
    assert(ui._confirm.disabled and (not guided or guide.step == 3))
    for day in 2:
        await commit(ui._day)
    assert(ui._city == "RE0002" and not w.player.enroute)
    ui._cargo.item_selected.emit(0)
    assert(ui._direction.current_tab == 1)
    if guided:
        assert(guide.step == 4)
        guide.target.pressed.emit()
    else:
        for item in ui._market.get_root().get_children():
            if item.get_metadata(0) == guide.SALE:
                item.select(0)
        ui._quantity.value = 2
    assert(ui._quote.key == guide.SALE and ui._quote.quantity == 2)
    await commit(ui._confirm)
    assert(w.player.cash > 500 and m.used() == 0)
    if guided:
        assert(guide.step == 5)
        guide.toggle.pressed.emit()
    guide.toggle.pressed.emit()
    assert(guide.step == 6 and states.back() == snapshot())
    states.append(randi())
    scene.free()
    return states

func run():
    var on = await play(true)
    var off = await play(false)
    assert(on == off)
    print("guide OK next RNG ", on.back())
    quit()
