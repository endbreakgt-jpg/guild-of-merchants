extends SceneTree
const P = preload("res://scripts/mr5b_profit_policy.gd")
const R = preload("res://scripts/mr5b_relay.gd")

func _initialize():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "carrier_v1"
    var arg := "--mr5b2c=guard_v1"
    assert(scene._profit([],"")=="off" and scene._profit([arg],"")=="invalid")
    assert(scene._profit([arg],"auto_v1")=="guard_v1")
    for args in [[arg,arg],["--mr5b2c"],["--mr5b2c=x"]]:
        assert(scene._profit(PackedStringArray(args),"auto_v1")=="invalid")
    var jobs := [{"reward":3.0},{"reward":5.0}]
    assert(P.direct(jobs,8.0) and not P.direct(jobs,8.001))
    var price := R.terms("sell",1,3,18,22,[2,4],0.02)
    var offer := P.quote("guard_v1","sell",price,22,[4.5,6.0],[2,4],1)
    assert(offer.ok and offer.duration==[2,6] and offer.waiting==1)
    assert(not P.quote("guard_v1","sell",price,22,[1,6.01],[2,4],1).ok)
    var floor_price := P.quote("floor_v1","sell",price,22,[3.9425,7.885],[2,4],0)
    assert(is_equal_approx(floor_price.second,9.385) and is_equal_approx(floor_price.costs,14.185))
    assert(P.quote("floor_v1","buy",price,18+floor_price.costs,[3.9425,7.885],[2,4],0).ok)
    assert(not P.quote("floor_v1","buy",price,17.999+floor_price.costs,[3.9425,7.885],[2,4],0).ok)
    assert(not P.quote("floor_v1","sell",price,22,[4,22.385],[1,5],3).ok)
    scene.free()
    print("profit cases PASS")
    quit()
