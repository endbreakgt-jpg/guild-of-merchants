extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"

var notices := 0
var arrivals := 0


func play():
    root.size = Vector2i(1280,720)
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    var option := "--mr5bbb1=rt01_v1"
    assert(scene._shock([option],1) == "invalid")
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    assert(scene._shock([option],2) == "invalid")
    assert(scene._shock([option,option],1) == "invalid")
    assert(scene._shock(["--mr5bbb1=x"],1) == "invalid")
    root.add_child(scene)
    w = scene.world
    m = scene.market
    var ui = scene.get_node("SandboxView")
    var master := JSON.stringify([w.routes,w.adj,m.areas])
    w.world_updated.connect(func(): notices += 1)
    w.player_arrived.connect(func(_c): arrivals += 1)
    var stale := {}
    for i in 4:
        await process_frame
    while w.day < 145:
        if w.day in [133,143]:
            var target = m.closure_for(w.day+1)
            var original := digest()
            var graph := road_state().duplicate(true)
            for failure in ["price","forecast","orders","offer"]:
                var res = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),
                    {},false,failure,target,false,{},true)
                assert(not res.ok and original == digest() and graph == road_state())
            for invalid in [["RT01","RT01"],["unknown"]]:
                assert(not m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),
                    {},false,"",invalid,false,{},true).ok)
                assert(original == digest() and graph == road_state())
        if w.day == 133:
            stale = m.move_quote("RE0002")
            assert(m.depart(stale))
            for i in 3:
                await process_frame
        var blocked: bool = w.day >= 134 and w.day < 144
        assert(ui._guide.message.text.contains("RT01 本日通行不可") == blocked)
        for id in ["YOU","NPC01","NPC02"]:
            for pair in [["RE0001","RE0002"],["RE0002","RE0001"]]:
                assert(m.route(pair[0],pair[1],0,id).is_empty() == blocked)
        assert(not m.route("RE0001","RE0004",0).is_empty())
        assert(not m.route("RE0004","RE0002",0).is_empty())
        if w.day in [134,144]:
            var local := {"purpose":m.core._purpose.fork()}
            var full := {"purpose":m.core._purpose.fork()}
            var q := {"city":"RE0001","affected":["RE0001","RE0002","RE0004"]}
            assert(m._replan(local,q) and m._replan(full,q,true))
            assert(local.scans == 3 and full.scans == 24)
            for key in ["book","offers","external","closed"]:
                assert(local[key] == full[key], key)
            assert(local.purpose.rows == full.purpose.rows)
            # Unprojected cities have no deferred cache entry in the local path.
            for city in w.cities:
                assert(local.deferred.get(city,{}) == full.deferred.get(city,{}), city)
        if blocked:
            assert(m.background.select_jobs(m,{"RT01":1}).is_empty())
            assert(m.dispatch._offer(m,{"id":"NPC01","city":"RE0001"},{"dest":"RE0002","cart":[]},[]).is_empty())
        if w.day >= 135:
            assert(arrivals == 1 and w.player.city == "RE0002")
            assert(m.move_quote("RE0001").is_empty() == blocked)
            var enabled := false
            for j in range(1,ui._neighbors.item_count):
                if ui._neighbors.get_item_metadata(j) == "RE0001":
                    enabled = true
            assert(enabled != blocked)
            var before := digest()
            assert(not m.depart(stale) and before == digest())
        var t: int = w.day
        var n := notices
        ui._day.pressed.emit()
        ui._day.pressed.emit()
        while ui._busy:
            await process_frame
        assert(w.day == t+1 and notices == n+1 and m.ready())
        assert(master == JSON.stringify([w.routes,w.adj,m.areas]))
    assert(not w.save_to_slot(1))
    print("UI PASS ",w.day," ",randi())
    scene.free()
    quit()
