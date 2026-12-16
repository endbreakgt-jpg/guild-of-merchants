extends SceneTree


func _initialize():
    call_deferred("play")


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    var auto := "--mr5b2b=auto_v1"
    assert(scene._auto([auto],"relay_v1") == "invalid")
    scene.competition = "carrier_v1"
    assert(scene._auto([auto],"relay_v1") == "auto_v1")
    assert(scene._auto([auto],"") == "invalid")
    assert(scene._auto([auto,auto],"relay_v1") == "invalid")
    assert(scene._auto(["--mr5b2b"],"relay_v1") == "invalid")
    assert(scene._auto(["--mr5b2b=x"],"relay_v1") == "invalid")
    assert(scene._auto(["--mr5b2b=off"],"") == "off")
    assert(scene._auto([],"relay_v1") == "")
    assert(scene._relay(["--mr5b2a=relay_v1"],"rt01_v1","")=="invalid")
    assert(scene._relay(["--mr5b2a=relay_v1"],"","ale_v1")=="invalid")
    assert(scene._auto([auto],"invalid")=="invalid")
    scene.render = false
    root.add_child(scene)
    assert(scene.market != null and scene.market.auto_enabled and scene.market.relay != null)
    assert(not scene.market.auto_turn("NPC03") and not scene.market.auto_partner("NPC09"))
    assert(not scene.world.save_to_slot(1))
    var m = scene.market
    var path := ["RE0009","RE0008","RE0006","RE0002","RE0001","RE0003"]
    var travel := [0.0,0.0]
    var days := [0,0]
    for i in 5:
        var part := 0 if i<3 else 1
        var fare: Dictionary = m.route(path[i],path[i+1],30,["NPC03","NPC01"][part])
        assert(not fare.is_empty())
        travel[part] += fare.total
        days[part] += fare.days
    var empty: Dictionary = m.route("RE0001","RE0002",0,"NPC01")
    assert(days==[4,3] and empty.days==2 and m._actor("NPC01").city=="RE0001")
    assert(not m.relay.terms("buy",10,3,17.593,19.8,days,0.02).ok)
    print("Pilton example ",days," travel ",travel," rear empty ",empty)
    print("mode PASS ",randi())
    scene.free()
    quit()
