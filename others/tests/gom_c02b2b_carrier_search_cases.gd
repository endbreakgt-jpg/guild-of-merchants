extends SceneTree

const Search = preload("res://scripts/carrier_search.gd")

class Trace:
    var active := false

class Fixture:
    var day := 120
    var carrier_search_mode := "range_v1"
    var adj := {"A":["B","D"],"B":["A","C"],"C":["B"],"D":["A"]}
    var products := {"P":{"size":1}}
    var traders := []
    var offers := {}
    var denied := []
    var starts := []
    var allow_departure := true
    var _trace := Trace.new()
    var _relay_recovery = self
    func _carrier_route_allowed(_npc, a, b) -> bool:
        return b in adj[a] and [a,b] not in denied
    func _route_days(_a, _b) -> int:
        return 2
    func _calc_edge_travel_cost(_a, _b, _used) -> Dictionary:
        return {"total":4.0}
    func _best_commission(_npc, city, _incoming, eta) -> Dictionary:
        if not offers.has(city):
            return {}
        return {"destination_city":"A","score":offers[city] / float(eta+1),
            "jobs":[{"product_id":"P","quantity":1,"reward":3.0}]}
    func _cargo_used(_npc) -> int:
        return 0
    func assignment(_world, npc) -> Dictionary:
        return npc.get("assignment",{})
    func _depart_empty_carrier(npc, job) -> bool:
        if not allow_departure:
            return false
        starts.append(job.duplicate())
        job.departure_day = day
        npc.carrier_job = job
        npc.enroute = true
        npc.arrival_day = day + job.days
        npc.dest = job.destination_city
        npc.cash -= 4.0
        return true

func npc(id: String, city: String) -> Dictionary:
    return {"id":id,"city":city,"dest":"","enroute":false,"cargo":{},"role":"logistics","cash":20.0}

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    check_limits()
    check_range()
    await check_saves()
    print("C02b2b carrier search cases OK")
    quit()

func check_limits() -> void:
    var w := Fixture.new()
    var s := Search.new()
    var carrier := npc("1","A")
    var other := npc("2","D")
    var last := npc("3","B")
    w.traders = [carrier,other,last]
    w.offers = {"B":3.0}
    other.merge({"carrier_job":{"movement_kind":"empty"},"dest":"B","enroute":true},true)
    assert(s.occupancy(w,carrier,"B",false).count == 1)
    assert(s.occupancy(w,other,"B",false).count == 0)
    assert(s.occupancy(w,carrier,"B",false).waiting == 1)
    s.search(w,carrier,{})
    assert(w.starts.is_empty())
    w.carrier_search_mode = "overlap_v1"
    last.merge({"carrier_job":{"movement_kind":"empty"},"dest":"B","enroute":true},true)
    s.search(w,carrier,{})
    assert(w.starts.is_empty())
    last.carrier_job.movement_kind = "mixed"
    assert(s.occupancy(w,carrier,"B",false).incoming_loaded == 1)
    s.search(w,carrier,{})
    assert(w.starts.size() == 1 and w.starts[0].destination_city == "B")
    assert(s.intents.is_empty() and s.waits.is_empty())

func check_range() -> void:
    var w := Fixture.new()
    var s := Search.new()
    var carrier := npc("1","A")
    w.traders = [carrier]
    w.offers = {"C":3.0}
    for i in 6:
        w.day = 120+i
        s.search(w,carrier,{})
        s.search(w,carrier,{})
        assert(s.waits[carrier.id].days == i+1 and w.starts.is_empty())
    w.day += 1
    w.denied = [["B","C"]]
    s.search(w,carrier,{})
    assert(w.starts.is_empty() and s.intents.is_empty())
    w.denied = []
    w.allow_departure = false
    s.search(w,carrier,{})
    assert(w.starts.is_empty() and s.intents.is_empty() and carrier.cash == 20.0)
    w.allow_departure = true
    var quote: Dictionary = s.quote(w,carrier,"B","C",{})
    assert(quote.eta == 5 and quote.empty_cost == 8.0 and quote.reward < quote.empty_cost+quote.loaded_cost)
    s.search(w,carrier,{})
    assert(w.starts.size() == 1 and s.intents[carrier.id].target == "C" and carrier.cash == 16.0)
    assert(s.waits.is_empty())
    var competitor := npc("2","D")
    w.traders.append(competitor)
    assert(s.occupancy(w,competitor,"C",false).count == 0)
    assert(s.occupancy(w,competitor,"C",true).count == 1)
    assert(s.blocked(w,competitor,"C","target",true))
    w.carrier_search_mode = "combined_v1"
    assert(not s.blocked(w,competitor,"C","target",true))
    # An invalid intent cannot add a second count to a real destination.
    var original = s.intents[carrier.id].duplicate()
    carrier.dest = "C"
    s.intents[carrier.id].via = "C"
    assert(s.occupancy(w,competitor,"C",true).count == 1)
    s.intents[carrier.id] = original
    carrier.dest = "B"
    w.day += 2
    carrier.city = "B"
    carrier.enroute = false
    carrier.erase("carrier_job")
    s.after_turn(w,carrier)
    assert(s.intents.has(carrier.id))
    w.day += 1
    s.search(w,carrier,{})
    assert(w.starts.size() == 2 and w.starts.back().destination_city == "C" and s.intents.is_empty())
    assert(carrier.cash == 12.0)
    # Missing continuation, cooldown, and no immediate extra hop.
    carrier.city = "B"
    carrier.enroute = false
    carrier.erase("carrier_job")
    s.intents[carrier.id] = original
    w.offers = {"D":3.0}
    s.search(w,carrier,{})
    assert(s.intents.is_empty() and s.waits[carrier.id].days == 1 and w.starts.size() == 2)
    w.day += 1
    s.after_turn(w,carrier)
    w.day += 1
    assert(s.next_wait(carrier,w.day) == 1)
    w.offers = {"A":1.0,"D":20.0}
    s.waits[carrier.id] = {"days":6,"last_day":w.day-1}
    s.search(w,carrier,{})
    assert(w.starts.back().destination_city == "A" and s.intents.is_empty())

func check_saves() -> void:
    var configurable = load("res://scenes/world.tscn").instantiate()
    configurable.finance_mode = "accounting"
    configurable.order_mode = "mixed_v1"
    configurable.warehouse_mode = "basic_v1"
    configurable.enable_commission_logistics = false
    configurable.relay_mode = "relay_v2"
    configurable.carrier_search_mode = "combined_v1"
    assert(configurable.relay_mode == "off" and configurable.carrier_search_mode == "off")
    configurable.enable_commission_logistics = true
    configurable.relay_mode = "relay_v2"
    configurable.carrier_search_mode = "combined_v1"
    assert(configurable.carrier_search_mode == "combined_v1")
    configurable.free()
    var w = load("res://scenes/world.tscn").instantiate()
    assert(w.carrier_search_mode == "off" and w.game_version() == "0.4.0-dev.17")
    w.carrier_search_mode = "range_v1"
    assert(w.carrier_search_mode == "off")
    w.finance_mode = "finite"
    w.order_mode = "mixed_v1"
    w.warehouse_mode = "basic_v1"
    root.add_child(w)
    w.relay_mode = "relay_v2"
    await process_frame
    var slot := 51
    assert(w.save_to_slot(slot),w.save_message)
    w.carrier_search_mode = "range_v1"
    assert(w.load_from_slot(slot) and w.carrier_search_mode == "off",w.save_message)
    w.carrier_search_mode = "unknown"
    assert(w.carrier_search_mode == "off")
    w.carrier_search_mode = "range_v1"
    var actor: Dictionary = w.traders[0]
    actor.city = "RE0021"
    var start_day: int = w.day
    w._carrier_search.waits[actor.id] = {"days":6,"last_day":w.day}
    assert(w.save_to_slot(slot) and w.load_from_slot(slot),w.save_message)
    assert(w.carrier_search_mode == "range_v1" and w._carrier_search.waits[actor.id].days == 6)
    actor = w.traders[0]
    var days: int = w._route_days("RE0021","RE0020")
    assert(w._depart_empty_carrier(actor,{"movement_kind":"empty","source_city":actor.city,
        "destination_city":"RE0020","days":days}))
    w._carrier_search.waits.erase(actor.id)
    w._carrier_search.intents[actor.id] = {"source":"RE0021","via":"RE0020","target":"RE0016","first_day":start_day}
    assert(w.save_to_slot(slot) and w.load_from_slot(slot),w.save_message)
    actor = w.traders[0]
    assert(w._carrier_search.intents[actor.id].target == "RE0016" and actor.enroute)
    var corrupted: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(w._slot_path(slot)))
    corrupted.state.carrier_search.intents[actor.id].target = "missing"
    var file := FileAccess.open(w._slot_path(52),FileAccess.WRITE)
    file.store_string(JSON.stringify(corrupted,"",false,true))
    file.close()
    var original := state_digest(w)
    assert(not w.load_from_slot(52) and w.save_message.contains("物流探索"),w.save_message)
    assert(state_digest(w) == original and w._carrier_search.intents[actor.id].target == "RE0016" and actor.enroute)
    w.day = start_day + days
    assert(w._finish_carrier_leg(actor))
    assert(w.save_to_slot(slot) and w.load_from_slot(slot),w.save_message)
    actor = w.traders[0]
    assert(not actor.enroute and actor.city == "RE0020")
    assert(w._carrier_search.intents[actor.id].target == "RE0016")
    for fault in ["unknown_mode","profit","future","charged_wait"]:
        var invalid: Dictionary = w._make_save_payload().duplicate(true)
        match fault:
            "unknown_mode": invalid.meta.carrier_search_mode = "unknown"
            "profit":
                invalid.state.carrier_search.intents["NPC02"] = invalid.state.carrier_search.intents[actor.id]
            "future": invalid.state.carrier_search.intents[actor.id].first_day = w.day+1
            "charged_wait": invalid.meta.settings.empty_move = false
        assert(w._save.prepare(invalid,w._save_defaults,w._master,w.turns_per_day).is_empty(),fault)
    seed(40401)
    w.step_one_day()
    var expected := state_digest(w)
    var expected_rng := randi()
    assert(w.load_from_slot(slot),w.save_message)
    seed(40401)
    w.step_one_day()
    assert(state_digest(w) == expected and randi() == expected_rng)
    assert(w.load_from_slot(slot),w.save_message)
    actor = w.traders[0]
    assert(w._depart_empty_carrier(actor,{"movement_kind":"empty","source_city":"RE0020",
        "destination_city":"RE0016","days":w._route_days("RE0020","RE0016")}))
    w.relay_mode = "relay_v1"
    assert(w.carrier_search_mode == "off" and w._carrier_search.intents.is_empty() and actor.enroute)
    assert(not w._make_save_payload().state.has("carrier_search"))
    w.free()

func state_digest(w) -> String:
    var payload: Dictionary = w._make_save_payload()
    payload.meta.erase("saved_at")
    return JSON.stringify(payload,"",true,true).sha256_text()
