extends "res://others/tests/gom_c01b3ar2_purchase_cases.gd"

const Warehouse = preload("res://scripts/warehouse_system.gd")
const Finance = preload("res://scripts/finance_system.gd")

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    self_case()
    relay_case()
    trace_failure_case()
    print("WAREHOUSE CASES OK")
    quit()

func self_case() -> void:
    var w = _world("accounting")
    w.warehouse_mode = "basic_v1"
    assert(not Warehouse.master([{"city_id":"unknown","capacity":1,"rate":0.02}],w.cities).ok)
    assert(not Warehouse.master([{"city_id":w.player.city,"capacity":"1.2","rate":0.02}],w.cities).ok)
    var city: String = w.player.city
    var owner := Finance.actor(w.player,true)
    var npc: Dictionary = w.traders[0]
    var other := Finance.actor(npc)
    npc.city = city
    npc.cargo[Wool] = 2
    w.player.cargo[Wool] = 30
    w.player.cash = 5.0
    var saved := _snapshot(w)
    assert(w.warehouse_deposit(owner,city,Wool,30,10) == 0 and _snapshot(w) == saved)
    assert(w.get_warehouse_info("RE0019").capacity == 0)
    assert(w.warehouse_deposit(owner,"RE0019",Wool,1,1) == 0)
    w.player.cash = 10.0
    var initial_private: float = w.city_private[city]
    var id: int = w.warehouse_deposit(owner,city,Wool,30,10)
    assert(id > 0 and w.player.cash == 4.0)
    var second: int = w.warehouse_deposit(other,city,Wool,2,10)
    assert(second > 0 and w.get_warehouse_info(city).used == 32)
    assert(not w.warehouse_withdraw(other,id))
    assert(w.warehouse_withdraw(other,second))
    for elapsed in range(4):
        w.day += 1
        w._warehouse.tick(w)
    var current: Dictionary = w.get_warehouse_state()
    assert(is_equal_approx(current.entries[str(id)].paid,2.4))
    w._warehouse.tick(w)
    assert(w.get_warehouse_state() == current)
    var payload: Dictionary = w._make_save_payload()
    var cap: int = w._master.warehouses[city].capacity
    w._master.warehouses[city].capacity = 29
    assert(w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day).is_empty())
    w._master.warehouses[city].capacity = cap
    assert(w.save_to_slot(1),w.save_message)
    assert(w.load_from_slot(1),w.save_message)
    w._warehouse.tick(w)
    assert(w.get_warehouse_state() == current)
    w.warehouse_mode = "off"
    assert(w.warehouse_mode == "basic_v1" and w.get_warehouse_state() == current)
    w.player.cap = 20
    assert(not w.warehouse_withdraw(owner,id))
    w.player.cap = 40
    assert(w.warehouse_withdraw(owner,id))
    assert(is_equal_approx(w.player.cash,7.6))
    assert(is_equal_approx(w.city_private[city],initial_private+2.4))
    w.player.cargo["PR024"] = 4
    w.cargo_lots["PR024"] = [{"qty":2,"age":16},{"qty":2,"age":4}]
    var fish: int = w.warehouse_deposit(owner,city,"PR024",2,10)
    assert(fish > 0 and w.get_warehouse_state().entries[str(fish)].lots[0].age == 16)
    w.enable_player_decay = true
    w.day += 1
    w._warehouse.tick(w)
    assert(w.get_warehouse_state().entries[str(fish)].qty == 1)
    assert(w.warehouse_withdraw(owner,fish))
    assert(w.cargo_lots.PR024[0].age == 17 and w.cargo_lots.PR024[1].age == 4)
    w._warehouse.definitions[city].rate = 0.0
    var zero: int = w.warehouse_deposit(owner,city,Wool,1,1)
    assert(zero > 0 and w.get_warehouse_state().entries[str(zero)].held == 0)
    assert(w.warehouse_withdraw(owner,zero))
    payload = w._make_save_payload()
    payload.meta.master_revision = 4
    payload.meta.erase("warehouse_mode")
    payload.state.erase("warehouse_book")
    var old: Dictionary = w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day)
    assert(old.warehouse_mode == "off" and old.warehouse_book.entries.is_empty())
    w.free()

func relay_case() -> void:
    var w = _world()
    w.warehouse_mode = "basic_v1"
    w.order_mode = "mixed_v1"
    seed(40401)
    w.init_traders()
    w._weather_init_forecast()
    var receiver: Dictionary = w.traders.back()
    receiver.city = "RE0001"
    receiver.role = "logistics"
    receiver.province_lock = false
    receiver.cap = 0
    w.step_one_day()
    var npc: Dictionary = w.traders[0]
    var movement: Dictionary = npc.carrier_job
    var cargo: Dictionary = movement.jobs[0]
    var source: String = cargo.source_city
    var dst: String = cargo.destination_city
    var escrow := Finance.commercial_escrow(npc,cargo,"goods")
    var quantity: int = w._classified_incoming_cargo()[dst][cargo.product_id].confirmed
    var stock_before: Dictionary = w.stock.duplicate(true)
    var id: int = w.warehouse_park_commission(Finance.actor(npc),cargo.job_id,5)
    assert(id > 0 and w.stock == stock_before)
    assert(Finance.snapshot(w)[escrow] == cargo.goods_amount)
    assert(w._classified_incoming_cargo()[dst][cargo.product_id].confirmed == quantity)
    assert(not w.warehouse_handoff(Finance.private_account("RE0024"),Finance.actor(receiver),id))
    receiver.cap = 30
    assert(w.save_to_slot(2),w.save_message)
    var forged: Dictionary = w._make_save_payload()
    forged.state.warehouse_book.entries[str(id)].held = 200.0
    assert(w._save.prepare(forged,w._save_defaults,w._master,w.turns_per_day).is_empty())
    assert(w.load_from_slot(2),w.save_message)
    receiver = w.traders.back()
    assert(w.warehouse_handoff(cargo.reward_payer,Finance.actor(receiver),id))
    assert(w.get_warehouse_info(source).used == 0 and Finance.snapshot(w)[escrow] == cargo.goods_amount)
    assert(w._classified_incoming_cargo()[dst][cargo.product_id].confirmed == quantity)
    assert(w.save_to_slot(3) and w.load_from_slot(3),w.save_message)
    receiver = w.traders.back()
    w.day = receiver.arrival_day
    assert(w._finish_carrier_leg(receiver))
    assert(not Finance.snapshot(w).has(escrow) and not w._finish_carrier_leg(receiver))
    w.free()

func trace_failure_case() -> void:
    var off = _world()
    var failed = _world()
    for w in [off,failed]:
        w.warehouse_mode = "basic_v1"
        seed(40401)
        w.init_traders()
        w._weather_init_forecast()
        w.player.cargo[Wool] = 3
        assert(w.warehouse_deposit(Finance.actor(w.player,true),w.player.city,Wool,3,2) > 0)
    var blocker := FileAccess.open("user://exports", FileAccess.WRITE)
    assert(blocker != null)
    blocker.close()
    assert(not failed.start_economy_trace())
    seed(40402)
    off.step_one_day()
    var next_rng := randi()
    seed(40402)
    failed.step_one_day()
    assert(randi() == next_rng and _snapshot(off) == _snapshot(failed))
    off.free()
    failed.free()
    var legacy = _world("legacy")
    legacy.warehouse_mode = "basic_v1"
    assert(legacy.warehouse_mode == "off")
    legacy.free()
