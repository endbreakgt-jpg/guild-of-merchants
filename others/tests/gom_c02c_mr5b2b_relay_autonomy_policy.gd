extends SceneTree
const Policy = preload("res://scripts/mr5b_relay_policy.gd")


func _initialize():
    var edge := {"days":2}
    var sell := {"side":"sell","purpose":"free","registered":true,"qty":10,"pid":"p","price":20.0,"id":1,"issued":119}
    var buy := {"side":"buy","purpose":"household","registered":true,"qty":10,"pid":"p","price":40.0,"id":2,"issued":118}
    var data := {"day":120,"first":"a","src":"s","adjacent":["h"],"sizes":{"p":3},
        "local":{"rows":{"s/p":sell}},"reports":{"d":{"rows":{"d/p":buy},"observed":119,"received":120,"source":"weekly"}},
        "actors":{"a":{"cap":30,"city":"s","graph":{"s":{"h":edge}}},
            "b":{"cap":30,"city":"r","graph":{"r":{"h":edge},"h":{"d":edge}}}},
        "depots":{"h":{"free":30,"rate":0.02}}}
    var before := data.duplicate(true)
    seed(40401)
    var expected := randi()
    seed(40401)
    var result := Policy.choose(data)
    assert(data==before and randi()==expected and result.candidates.size()==2)
    var c: Dictionary = result.candidates[0]
    assert(c.request.path==["s","h","d"] and c.request.reposition==["r","h"])
    assert(c.request.quantity==10 and c.eta==124 and c.storage_days==0)
    data.actors.b.graph.r.h = {"days":7}
    assert(Policy.choose(data).candidates[0].storage_days==5)
    data.actors.b.graph.r.h = {"days":8}
    assert(Policy.choose(data).candidates.is_empty())
    data.actors.b.graph.r.h = edge
    data.reports.d.observed = 106
    assert(Policy.choose(data).candidates.is_empty())
    data.reports.d.observed = 119
    data.reports.d.received = 121
    assert(Policy.choose(data).candidates.is_empty())
    data.reports.d.received = 120
    data.reports.d.source = "unknown"
    assert(Policy.choose(data).candidates.is_empty())
    data.reports.d.source = "weekly"
    data.reports.d.rows["d/p"].registered = false
    assert(Policy.choose(data).candidates.is_empty())
    data.reports.d.rows["d/p"].registered = true
    data.reports.d.rows["d/p"].qty = 0
    assert(Policy.choose(data).candidates.is_empty())
    print("policy PASS ",expected)
    quit()
