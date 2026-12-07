extends SceneTree

const Efficiency = preload("res://scripts/carrier_efficiency.gd")
const Mixed = preload("res://scripts/mixed_transport.gd")

class Trace:
    var active := false

class Fixture:
    var day := 120
    var carrier_efficiency_mode := "combined_v1"
    var adj := {"A":["B","C"]}
    var products := {"P":{"size":1}}
    var city_private := {"A":100.0,"B":100.0,"C":100.0}
    var _trace := Trace.new()
    var _orders = self
    var _npc_recirculation := {"stay_cost":1.0}
    var services := "extended"
    var urgencies := {"B":0.5,"C":0.5}
    var age := 0
    var fresh := false
    var household := false
    var workshop := false

    func effective_npc_recirculation_mode() -> String:
        return services
    func _cargo_used(_npc) -> int:
        return 0
    func _carrier_route_allowed(_npc, _source, _target) -> bool:
        return true
    func _commission_offer(_npc, _src, dst, _pid, _incoming, _cap, _eta, _stage) -> Dictionary:
        return {"quantity":1,"days":1,"size":1,"urgency":urgencies[dst]}
    func _dual_offer(_npc, src, dst, _pid, _qty, _days, _size, urgency, _eta, _stage, _origin, _budget) -> Dictionary:
        return {"source_city":src,"destination_city":dst,"product_id":"P","quantity":1,
            "score":urgency*(1.1 if dst=="B" else 1.0),"reward":3.0,"order_origin":"sale",
            "origin_order_id":1,"quoted_goods_price":10.0}
    func _calc_edge_travel_cost(_src, dst, _used) -> Dictionary:
        return {"total":8.0 if dst == "B" else 3.0}
    func _planning_industry_demand(_dst) -> Dictionary:
        return {}
    func _logistics_projection(_dst, _pid, _industry, _month) -> Dictionary:
        return {"household_daily_average":int(household),"industry_max_input":int(workshop)}
    func get_calendar() -> Dictionary:
        return {"month":5}
    func _is_perishable(_pid) -> bool:
        return fresh
    func open_order(_dst, _pid, _kind) -> Dictionary:
        return {"open_qty":1,"created_day":day-age}

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    var fixture := Fixture.new()
    var npc := {"id":"NPC01","city":"A","cap":30}
    assert(Efficiency.factor(0.0,9.0) == 0.5 and Efficiency.factor(9.0,0.0) == 1.5)
    assert(Efficiency.factor(9.0,9.0) == 1.0)
    fixture.carrier_efficiency_mode = "off"
    assert(Mixed.best(fixture,npc,"A",{},0).destination_city == "B")
    fixture.carrier_efficiency_mode = "profit_v1"
    var new_choice := Mixed.best(fixture,npc,"A",{},0)
    assert(new_choice.destination_city == "C" and new_choice.efficiency.factor == 1.0)
    assert(Mixed.best(fixture,npc,"A",{},5,4.0,1).efficiency.stay == 1.0)
    fixture.services = "travel"
    assert(Mixed.best(fixture,npc,"A",{},5,4.0,1).efficiency.stay == 0.0)
    fixture.carrier_efficiency_mode = "wait_v1"
    fixture.workshop = true
    fixture.urgencies = {"B":0.81,"C":0.799}
    assert(Mixed.best(fixture,npc,"A",{},0).efficiency.guards == ["P:workshop"])
    fixture.household = true
    fixture.urgencies = {"B":0.799,"C":0.8}
    var alternative := Mixed.best(fixture,npc,"A",{},0)
    assert(alternative.destination_city == "B" and alternative.efficiency.guards.is_empty())
    assert(alternative.guarded_alternative.efficiency.guards == ["P:household","P:workshop"])
    fixture.age = 7
    fixture.fresh = true
    assert(Mixed.best(fixture,npc,"A",{},0).efficiency.guards == ["P:perishable","P:aged_buy"])
    fixture.age = 6
    fixture.fresh = false
    var e := Efficiency.new()
    var plan := Mixed.best(fixture,npc,"A",{},0)
    assert(e.decision(fixture,npc,plan) == "hold")
    e.hold(fixture,npc,plan)
    e.hold(fixture,npc,plan)
    assert(e.waits[npc.id].count == 1)
    fixture.day += 1
    assert(e.decision(fixture,npc,{}) == "none" and e.waits[npc.id].count == 1)
    assert(e.decision(fixture,npc,plan) == "hold")
    e.hold(fixture,npc,plan)
    assert(e.waits[npc.id].count == 2)
    fixture.day += 1
    assert(e.decision(fixture,npc,plan) == "depart")
    e.clear(fixture,npc,"departure")
    assert(e.waits.is_empty())
    e.hold(fixture,npc,plan)
    fixture.day += 2
    assert(e.decision(fixture,npc,plan) == "depart")
    plan.efficiency.slots = 6
    assert(e.decision(fixture,npc,plan) == "depart")
    await saves()
    print("C02b2c carrier efficiency cases OK")
    quit()

func saves() -> void:
    var configuring = load("res://scenes/world.tscn").instantiate()
    configuring.finance_mode = "accounting"
    configuring.order_mode = "mixed_v1"
    configuring.warehouse_mode = "basic_v1"
    configuring.relay_mode = "relay_v2"
    configuring.carrier_efficiency_mode = "profit_v1"
    assert(configuring.carrier_efficiency_mode == "profit_v1")
    configuring.finance_mode = "legacy"
    assert(configuring.carrier_efficiency_mode == "off")
    configuring.finance_mode = "accounting"
    configuring.carrier_efficiency_mode = "profit_v1"
    configuring.enable_commission_logistics = false
    assert(configuring.carrier_efficiency_mode == "off")
    configuring.free()
    var w = load("res://scenes/world.tscn").instantiate()
    assert(w.game_version() == "0.4.0-dev.18" and w.carrier_efficiency_mode == "off")
    w.carrier_efficiency_mode = "wait_v1"
    assert(w.carrier_efficiency_mode == "off")
    w.finance_mode = "finite"
    w.order_mode = "mixed_v1"
    w.warehouse_mode = "basic_v1"
    root.add_child(w)
    w.relay_mode = "relay_v2"
    await process_frame
    assert(w.save_to_slot(56))
    w.carrier_efficiency_mode = "combined_v1"
    assert(w.load_from_slot(56) and w.carrier_efficiency_mode == "off")
    w.carrier_efficiency_mode = "wait_v1"
    w.carrier_efficiency_mode = "unknown"
    assert(w.carrier_efficiency_mode == "wait_v1")
    var actor: Dictionary = w.traders[0]
    for count in [1,2]:
        w._carrier_efficiency.waits[actor.id] = {"city":actor.city,"count":count,"last_day":w.day,"first_day":w.day+1-count}
        assert(w.save_to_slot(56) and w.load_from_slot(56),w.save_message)
        assert(w._carrier_efficiency.waits[actor.id].count == count)
        actor = w.traders[0]
    for defect in ["mode","age","count","role","actor","moving"]:
        var bad: Dictionary = w._make_save_payload().duplicate(true)
        var waits: Dictionary = bad.state.carrier_efficiency_waits
        match defect:
            "mode": bad.meta.carrier_efficiency_mode = "unknown"
            "age": waits[actor.id].last_day = w.day+1
            "count": waits[actor.id].count = 3
            "role":
                var profit: Dictionary = w.traders[1]
                waits[profit.id] = waits[actor.id].duplicate()
                waits[profit.id].city = profit.city
            "actor": waits["missing"] = waits[actor.id].duplicate()
            "moving":
                bad.state.npc.traders[0].enroute = true
                bad.state.npc.traders[0].dest = w.adj[actor.city][0]
                bad.state.npc.traders[0].arrival_day = w.day + 1
        assert(w._save.prepare(bad,w._save_defaults,w._master,w.turns_per_day).is_empty(),defect)
    var broken: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(w._slot_path(56)))
    broken.state.carrier_efficiency_waits[actor.id].city = "invalid"
    var file := FileAccess.open(w._slot_path(57),FileAccess.WRITE)
    file.store_string(JSON.stringify(broken,"",false,true))
    file.close()
    var before := digest(w)
    assert(not w.load_from_slot(57) and w.save_message.contains("混載待機"))
    assert(digest(w) == before)
    seed(40401)
    w.step_one_day()
    var next := digest(w)
    var roll := randi()
    assert(w.load_from_slot(56))
    seed(40401)
    w.step_one_day()
    assert(digest(w) == next and randi() == roll)
    assert(w.load_from_slot(56))
    actor = w.traders[0]
    var target: String = w.adj[actor.city][0]
    assert(w._depart_empty_carrier(actor,{"movement_kind":"empty","source_city":actor.city,
        "destination_city":target,"days":w._route_days(actor.city,target)}))
    assert(w._carrier_efficiency.waits.is_empty())
    w.relay_mode = "relay_v1"
    assert(w.carrier_efficiency_mode == "off" and actor.enroute)
    w.free()

func digest(w) -> String:
    var p: Dictionary = w._make_save_payload()
    p.meta.erase("saved_at")
    return JSON.stringify(p,"",true,true).sha256_text()
