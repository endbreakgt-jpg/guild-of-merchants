extends "res://others/tests/gom_c01b3c2_relay_cases.gd"

const A := "RE0001"
const B := "RE0003"
const C := "RE0007"
const REMOTE := "RE0004"

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    quote_and_recover()
    accounting_quote()
    failed_recovery()
    resume_v1_shipment()
    trace_failure_v2()
    print("RECOVERY CASES OK")
    quit()

func setup(mode: String):
    var w = _world(mode)
    w.relay_mode = "relay_v2"
    assert(w.relay_mode == "off")
    w.warehouse_mode = "basic_v1"
    w.order_mode = "mixed_v1"
    w.relay_mode = "relay_v2"
    assert(w.relay_mode == "relay_v2")
    w.logistics_allow_empty_move = true
    w.npc_recirculation_mode = "extended"
    w._initialize_npc_recirculation()
    for npc in w.traders:
        npc.role = "profit"
        npc.province_lock = false
    var first: Dictionary = w.traders[0]
    first.city = A
    first.role = "logistics"
    var second: Dictionary = w.traders[1]
    second.city = C
    second.role = "logistics"
    second.cap = 2
    second.cash = 100.0
    for city in [A,B,C]:
        w._ensure_stock_record(city,Wool)
    w.stock[A][Wool].qty = 500
    w.stock[C][Wool].qty = 0
    w.stock[C][Wool].target = 100
    w._orders.evaluate(w)
    return w

func quote_and_recover() -> void:
    var w = setup("finite")
    var first: Dictionary = w.traders[0]
    var second: Dictionary = w.traders[1]
    var before := _snapshot(w)
    seed(40401)
    var want := randi()
    seed(40401)
    var offer: Dictionary = w.RelayTransport.quote(w,first,B,C,Wool,{},10,"purchase")
    assert(offer.quantity == 2 and offer.expected_wait == 0 and offer.expected_arrival == 1)
    assert(_snapshot(w) == before and randi() == want)
    var purchase := {"score":1,"headroom":1,"origin":"purchase"}
    var sale := {"score":1,"headroom":1,"origin":"sale"}
    assert(w.RelayTransport.prefer_origin(purchase,sale).origin == "purchase")
    sale.headroom = 2
    assert(w.RelayTransport.prefer_origin(purchase,sale).origin == "sale")
    second.enroute = true
    second.dest = B
    second.arrival_day = w.day + 8
    second.carrier_job = {"movement_kind":"empty"}
    w.logistics_depart_same_day = true
    var approach: Array = w._relay_recovery.approaches(w,first,B,C,1)
    assert(approach[0].wait == 7)
    second.arrival_day += 1
    assert(w._relay_recovery.approaches(w,first,B,C,1).is_empty())
    second.enroute = false
    second.dest = ""
    second.erase("carrier_job")
    var plan := {"source_city":A,"destination_city":C,"hub":B,"jobs":[offer]}
    second.cap = 0
    before = _snapshot(w)
    assert(not w._dispatch_commission(first,plan) and _snapshot(w) == before)
    second.cap = 2
    assert(w._dispatch_commission(first,plan))
    w.day = first.arrival_day
    assert(w._finish_carrier_leg(first))
    var entry: Dictionary = w._warehouse.book.entries.values()[0]
    var escrow := _confirmed(w)
    second.city = REMOTE
    w.day += 6
    w._warehouse.tick(w,true)
    assert(not w._relay_recovery.send(w,second,{},false,false))
    assert(w._relay_recovery.reason(w,entry) == "carrier_distant")
    w.day += 1
    w._warehouse.tick(w,true)
    assert(w._relay_recovery.send(w,second,{},false,false))
    assert(second.dest == A and entry.recovery.npc == second.id)
    assert(_confirmed(w) == escrow)
    w.relay_mode = "off"
    assert(w.relay_mode == "relay_v2")
    assert(w.save_to_slot(3) and w.load_from_slot(3),w.save_message)
    second = w.traders[1]
    entry = w._warehouse.book.entries.values()[0]
    var bad: Dictionary = w._make_save_payload().duplicate(true)
    bad.state.warehouse_book.entries[str(entry.id)].recovery.npc = w.traders[0].id
    assert(w._save.prepare(bad,w._save_defaults,w._master,w.turns_per_day).is_empty())
    w.relay_mode = "relay_v1"
    assert(not entry.has("recovery") and second.enroute and second.dest == A)
    w.relay_mode = "relay_v2"
    w.day = second.arrival_day
    assert(w._finish_carrier_leg(second))
    assert(w._relay_recovery.send(w,second,{},false,false))
    w.day = second.arrival_day
    assert(w._finish_carrier_leg(second))
    w._relay_recovery.arrive(w,second)
    w._warehouse.tick(w,true)
    assert(w._relay_recovery.pickup(w,second))
    assert(second.dest == C and w._warehouse.book.entries.is_empty() and _confirmed(w) == escrow)
    w.day = second.arrival_day
    assert(w._finish_carrier_leg(second) and _confirmed(w) == 0)
    w.free()

func _confirmed(w) -> int:
    return int(w.get_logistics_demand(C,Wool).incoming_confirmed)

func accounting_quote() -> void:
    var w = setup("accounting")
    var first: Dictionary = w.traders[0]
    w.city_private[C] = 0.1
    var offer: Dictionary = w.RelayTransport.quote(w,first,B,C,Wool,{},10,"purchase")
    assert(offer.quantity == 1 and offer.storage_fee == 0.1)
    var plan := {"source_city":A,"destination_city":C,"hub":B,"jobs":[offer]}
    w.city_private[C] = 0.09
    var before := _snapshot(w)
    assert(not w._dispatch_commission(first,plan) and _snapshot(w) == before)
    w.city_private[C] = 0.1
    assert(w._dispatch_commission(first,plan) and w.city_private[C] < 0.0)
    w.free()

func failed_recovery() -> void:
    var w = setup("finite")
    var first: Dictionary = w.traders[0]
    var second: Dictionary = w.traders[1]
    var third: Dictionary = w.traders[2]
    var offer: Dictionary = w.RelayTransport.quote(w,first,B,C,Wool,{},2,"purchase")
    var plan := {"source_city":A,"destination_city":C,"hub":B,"jobs":[offer]}
    assert(w._dispatch_commission(first,plan))
    w.day = first.arrival_day
    assert(w._finish_carrier_leg(first))
    var entry: Dictionary = w._warehouse.book.entries.values()[0]
    second.city = A
    second.cash = NAN
    third.city = A
    third.role = "logistics"
    third.cash = 100.0
    w.day += 14
    w._warehouse.tick(w,true)
    var before := _snapshot(w)
    assert(not w._relay_recovery.send(w,second,{},true,false))
    assert(_snapshot(w) == before and not entry.has("recovery"))
    second.cash = 100.0
    assert(not w._relay_recovery.send(w,second,{},true,false))
    assert(w._relay_recovery.send(w,third,{},true,false))
    assert(entry.recovery.npc == third.id and not w._relay_recovery.send(w,second,{},true,false))
    w.day += 7
    w._relay_recovery.prune(w)
    assert(entry.has("recovery"))
    assert(w._finish_carrier_leg(third))
    w._relay_recovery.arrive(w,third)
    w.day += 7
    w._relay_recovery.prune(w)
    assert(not entry.has("recovery"))
    assert(_confirmed(w) == offer.quantity)
    w.free()

func trace_failure_v2() -> void:
    var worlds := []
    for _i in range(2):
        var w = _world()
        w.warehouse_mode = "basic_v1"
        w.order_mode = "mixed_v1"
        w.relay_mode = "relay_v2"
        seed(40401)
        w.init_traders()
        w._weather_init_forecast()
        worlds.append(w)
    var blocker := FileAccess.open("user://exports",FileAccess.WRITE)
    assert(blocker != null)
    blocker.close()
    assert(not worlds[1].start_economy_trace())
    seed(40531)
    worlds[0].step_one_day()
    var expected := randi()
    seed(40531)
    worlds[1].step_one_day()
    assert(randi() == expected and _snapshot(worlds[0]) == _snapshot(worlds[1]))
    for w in worlds:
        w.free()

func resume_v1_shipment() -> void:
    var w = setup("finite")
    w.relay_mode = "relay_v1"
    var first: Dictionary = w.traders[0]
    var receiver: Dictionary = w.traders[1]
    receiver.city = B
    var quote: Dictionary = w.RelayTransport.quote(w,first,B,C,Wool,{},2,"purchase")
    assert(not quote.has("expected_wait") and w._dispatch_commission(first,
        {"source_city":A,"destination_city":C,"hub":B,"jobs":[quote]}))
    w.day = first.arrival_day
    assert(w._finish_carrier_leg(first))
    assert(w.save_to_slot(4) and w.load_from_slot(4),w.save_message)
    var stored: Dictionary = w.get_warehouse_state()
    assert(w.relay_mode == "relay_v1" and not stored.entries.values()[0].job.has("expected_wait"))
    w.relay_mode = "relay_v2"
    assert(w.get_warehouse_state() == stored)
    receiver = w.traders[1]
    assert(w._relay_recovery.pickup(w,receiver))
    assert(receiver.dest == C and _confirmed(w) == quote.quantity)
    w.day = receiver.arrival_day
    assert(w._finish_carrier_leg(receiver) and _confirmed(w) == 0)
    w.free()
