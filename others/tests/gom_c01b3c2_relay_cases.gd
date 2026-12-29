extends "res://others/tests/gom_c01b3ar2_purchase_cases.gd"

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    shipment("finite","purchase",false)
    shipment("accounting","sale",true)
    print("RELAY CASES OK")
    quit()

func shipment(mode: String, origin: String, delay: bool) -> void:
    var w = _world(mode)
    var a := "RE0001"
    var b := "RE0003"
    var c := "RE0007"
    var first: Dictionary = w.traders[0]
    var second: Dictionary = w.traders[1]
    first.city = a
    first.province_lock = false
    second.role = "logistics"
    second.city = b
    second.province_lock = false
    w.order_mode = "mixed_v1"
    w.warehouse_mode = "basic_v1"
    w.relay_mode = "relay_v1"
    assert(w.relay_mode == "relay_v1")
    for city in [a,b,c]:
        w._ensure_stock_record(city,Wool)
        w.city_private[city] = 10000
    w.stock[a][Wool].qty = 500
    w.stock[c][Wool].qty = 0
    w.stock[c][Wool].target = 100
    w._orders.evaluate(w)
    var quote: Dictionary = w.RelayTransport.quote(w,first,b,c,Wool,w._commission_incoming(),5,origin)
    assert(not quote.is_empty())
    var plan := {"source_city":a,"destination_city":c,"hub":b,"jobs":[quote]}
    var hub_stock: float = w.stock[b][Wool].qty
    var capacity: int = w._warehouse.definitions[b].capacity
    w._warehouse.definitions[b].capacity = 0
    var before := _snapshot(w)
    assert(not w._dispatch_commission(first,plan) and _snapshot(w) == before)
    w._warehouse.definitions[b].capacity = capacity
    w.city_private[c] = 0
    before = _snapshot(w)
    assert(not w._dispatch_commission(first,plan) and _snapshot(w) == before)
    w.city_private[c] = 10000
    assert(not w.RelayTransport.best(w,first,w._commission_incoming()).is_empty())
    var first_cash: float = first.cash
    var second_cash: float = second.cash
    assert(w._dispatch_commission(first,plan))
    w.relay_mode = "off"
    assert(w.relay_mode == "relay_v1")
    assert(w.get_warehouse_info(b).reserved == quote.quantity and w.get_warehouse_info(b).used == 0)
    assert(w.get_logistics_demand(c,Wool).incoming_confirmed == quote.quantity)
    var invalid: Dictionary = w._make_save_payload().duplicate(true)
    invalid.state.warehouse_book.entries.clear()
    assert(w._save.prepare(invalid,w._save_defaults,w._master,w.turns_per_day).is_empty())
    assert(w.save_to_slot(1) and w.load_from_slot(1), w.save_message)
    first = w.traders[0]
    w.day = first.arrival_day
    assert(w._finish_carrier_leg(first))
    assert(is_equal_approx(first.cash,first_cash+quote.first_reward))
    assert(w.get_warehouse_info(b).reserved == 0 and w.get_warehouse_info(b).used == quote.quantity)
    assert(w.get_logistics_demand(c,Wool).incoming_confirmed == quote.quantity)
    assert(w.save_to_slot(1) and w.load_from_slot(1), w.save_message)
    second = w.traders[1]
    if delay:
        var entry: Dictionary = w._warehouse.book.entries.values()[0]
        var payer: String = entry.payer[1]
        var reserve_goods: float = entry.job.reserved_goods
        w.city_private[payer] = 0
        for elapsed in range(6):
            w.day += 1
            w._warehouse.tick(w)
        assert(entry.unpaid > 0 and entry.job.reserved_goods == reserve_goods)
        var stuck := _snapshot(w)
        assert(not w.warehouse_handoff(entry.payer,w.Finance.actor(second),entry.id))
        assert(_snapshot(w) == stuck)
        w.city_private[payer] = 100
    w._plan_carrier_day(second,false)
    assert(second.enroute and second.dest == c)
    assert(w.save_to_slot(1) and w.load_from_slot(1), w.save_message)
    second = w.traders[1]
    w.day = second.arrival_day
    assert(w._finish_carrier_leg(second))
    assert(w.get_logistics_demand(c,Wool).incoming_confirmed == 0 and w.stock[c][Wool].qty == quote.quantity)
    assert(w.stock[b][Wool].qty == hub_stock)
    assert(is_equal_approx(second.cash,second_cash+quote.second_reward))
    w.free()
