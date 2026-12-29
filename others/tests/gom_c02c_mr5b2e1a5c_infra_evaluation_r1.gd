extends SceneTree

const Infra = preload("res://scripts/mr5b_infra.gd")
const Fixture = preload("res://others/tests/gom_c02c_mr5b2e1a5a_infra_transport.gd")


func _initialize():
    call_deferred("run")


func run():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    var m = scene.market
    var b = m.background
    assert(b is Infra and b.goods_filter.size()==8)
    var keys := []
    var previous := {}
    for pid in b.goods_filter:
        var key := "RE0016/household/%s/buy" % pid
        keys.append(key)
        previous[key] = 7
    var other := "RE0013/industry:RE0013:TANNERY/PR010/buy"
    assert(not b.goods_filter.has("PR010"))
    assert(b._supplied(m).is_empty())
    m.relay._parents[84] = {"job_id":84,"buy":other}
    m.relay._events.append({"event":"deliver","day":m.w.day,"id":84})
    var reset = b._supplied(m)
    assert(reset.size()==1 and reset.has(other))
    for key in keys:
        assert(Infra.Plan.age(previous,key,reset)==8)
    for i in keys.size():
        var id := 85+i
        m.relay._parents[id] = {"job_id":id,"buy":keys[i]}
        m.relay._events.append({"event":"deliver","day":m.w.day,"id":id})
        reset = b._supplied(m)
        assert(reset.size()==i+2)
        for j in keys.size():
            var expected := 8
            if j<=i:
                expected = 0
            assert(Infra.Plan.age(previous,keys[j],reset)==expected)
    for key in ["RE0015/household/PR053/buy","RE0016/industry:RE0016:IRON/PR053/buy"]:
        previous[key] = 7
        assert(Infra.Plan.age(previous,key,reset)==8)
    var helper := Fixture.new()
    var before = helper.snapshot(m)
    m.relay._parents.erase(84)
    assert(b._supplied(m)==null)
    assert(not b.process(m,false) and helper.snapshot(m)==before)
    m.relay._parents["84"] = {"job_id":84,"buy":other}
    assert(b._supplied(m)==null)
    helper.free()
    scene.free()
    print("R1 PASS")
    quit()
