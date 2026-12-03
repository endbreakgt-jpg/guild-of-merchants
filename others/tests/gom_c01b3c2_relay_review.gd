extends "res://others/tests/gom_c01b3c2_relay_cases.gd"

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    shipment("finite","purchase",false)
    shipment("accounting","sale",true)
    custody_and_fees()
    trace_failure()
    print("RELAY REVIEW OK")
    quit()

func custody_and_fees() -> void:
    var w = _world()
    w.relay_mode = "relay_v1"
    assert(w.relay_mode == "off")
    w.warehouse_mode = "basic_v1"
    w.order_mode = "mixed_v1"
    w.relay_mode = "relay_v1"
    w.npc_recirculation_mode = "extended"
    w._initialize_npc_recirculation()
    var a := "RE0001"
    var b := "RE0003"
    var c := "RE0007"
    var first: Dictionary = w.traders[0]
    var second: Dictionary = w.traders[1]
    first.city = a
    first.province_lock = false
    second.city = b
    second.province_lock = false
    second.role = "logistics"
    second.cash = 100.0
    for city in [a,b,c]:
        w._ensure_stock_record(city,Wool)
    w.stock[a][Wool].qty = 500.0
    w.stock[c][Wool].qty = 0.0
    w.stock[c][Wool].target = 100.0
    w._orders.evaluate(w)
    var no_hub := first.duplicate(true)
    no_hub.city = "RE0018"
    var before := _snapshot(w)
    assert(w.RelayTransport.quote(w,no_hub,"RE0019","RE0020",Wool,{},5,"purchase").is_empty())
    assert(_snapshot(w) == before)
    var offer: Dictionary = w.RelayTransport.quote(w,first,b,c,Wool,{},5,"purchase")
    assert(not offer.is_empty())
    var plan := {"source_city":a,"destination_city":c,"hub":b,"jobs":[offer]}
    var cap: int = w._warehouse.definitions[b].capacity
    w._warehouse.definitions[b].capacity = 1
    second.cargo[Wool] = 1
    var owner: Array = w.Finance.actor(second)
    var item: int = w.warehouse_deposit(owner,b,Wool,1,1)
    assert(item > 0 and w.get_warehouse_info(b).used == 1)
    before = _snapshot(w)
    assert(not w._dispatch_commission(first,plan) and _snapshot(w) == before)
    assert(w.warehouse_withdraw(owner,item))
    second.cargo[Wool] = 0
    w._warehouse.definitions[b].capacity = cap
    assert(w._dispatch_commission(first,plan))
    var job: Dictionary = first.carrier_job.jobs[0]
    var id: int = job.storage_id
    var entry: Dictionary = w._warehouse.book.entries[str(id)]
    var held: float = entry.held
    var first_cash: float = first.cash
    w.day = first.arrival_day
    w._warehouse.tick(w)
    assert(entry.held == held and entry.charged == 0.0)
    # A failed arrival keeps the original carrier and reservation in place.
    entry.qty += 1
    before = _snapshot(w)
    assert(not w._finish_carrier_leg(first) and _snapshot(w) == before)
    entry.qty -= 1
    assert(w.save_to_slot(2) and w.load_from_slot(2),w.save_message)
    first = w.traders[0]
    second = w.traders[1]
    assert(w._finish_carrier_leg(first))
    assert(is_equal_approx(first.cash,first_cash+offer.first_reward))
    assert(w.get_logistics_demand(c,Wool).incoming_confirmed == offer.quantity)
    assert(w.get_logistics_demand(b,Wool).incoming_confirmed == 0)
    assert(not w._finish_carrier_leg(first))
    entry = w._warehouse.book.entries[str(id)]
    before = _snapshot(w)
    assert(not w.warehouse_handoff(entry.payer,w.Finance.actor(first),id))
    assert(_snapshot(w) == before)
    var second_cash: float = second.cash
    var travel: float = entry.travel_cost.total
    assert(w.warehouse_handoff(entry.payer,w.Finance.actor(second),id))
    assert(is_equal_approx(second_cash-second.cash,travel))
    assert(w.get_warehouse_info(b).used == 0 and w.get_warehouse_info(b).reserved == 0)
    w.day = second.arrival_day
    assert(w._finish_carrier_leg(second))
    assert(is_equal_approx(second.cash,second_cash-travel+offer.second_reward))
    assert(not w._finish_carrier_leg(second))
    w.free()

func trace_failure() -> void:
    var worlds := []
    for _i in range(2):
        seed(40401)
        var w = _world()
        w.warehouse_mode = "basic_v1"
        w.order_mode = "mixed_v1"
        w.relay_mode = "relay_v1"
        seed(40401)
        w.init_traders()
        w._weather_init_forecast()
        worlds.append(w)
    var blocker := FileAccess.open("user://exports",FileAccess.WRITE)
    assert(blocker != null)
    blocker.close()
    assert(not worlds[1].start_economy_trace())
    seed(40530)
    worlds[0].step_one_day()
    var expected := randi()
    seed(40530)
    worlds[1].step_one_day()
    assert(randi() == expected and _snapshot(worlds[0]) == _snapshot(worlds[1]))
    for w in worlds:
        w.free()
