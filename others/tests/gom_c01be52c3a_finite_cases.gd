extends SceneTree

const Finance = preload("res://scripts/finance_system.gd")
const TradeWindow = preload("res://ui/trade_window.gd")
const Pilton := "RE0003"
const Wool := "PR002"
const Berry := "PR004"

func _initialize() -> void:
    call_deferred("run")

func _world(mode: String = "finite"):
    var w = load("res://scenes/world.tscn").instantiate()
    for child in w.get_children():
        child.free()
    w.finance_mode = mode
    w.external_trade_mode = "external"
    w.external_trade_profile = "balanced_v1"
    root.add_child(w)
    return w

func _quotes(w) -> void:
    assert(Finance.affordable_quantity(11, 3, 2, 8) == 4)
    assert(Finance.affordable_quantity(3, 3, 0, 8) == 8)
    assert(Finance.affordable_quantity(2, 3, 0, 8) == 0)
    assert(Finance.affordable_quantity(INF, 0, 1, 8) == 0)
    assert(Finance.affordable_quantity(1, 0, -1, 8) == 0)
    assert(Finance.affordable_quantity(0.3, 0, 0.1, 8) == 3)
    assert(is_equal_approx(Finance.affordable_amount(10, 0, 4, 9), 2.5))
    var city := Finance.private_account(Pilton)
    var player := Finance.actor(w.player,true)
    w.city_private[Pilton] = 10.0
    var player_before: float = w.player.cash
    var public_before: float = w.cities[Pilton].funds
    var legs := [Finance.leg(city,player,8,"sale"),
        Finance.leg(city,Finance.public_account(Pilton),3,"tax")]
    assert(Finance.quote(w, legs).reason == "insufficient_funds")
    assert(not Finance.settle(w,legs) and w.player.cash == player_before)
    assert(w.city_private[Pilton] == 10.0 and w.cities[Pilton].funds == public_before)
    legs.append(Finance.leg(player,city,1,"reciprocal"))
    assert(not Finance.quote(w,legs).ok)
    legs.pop_back()
    w.city_private[Pilton] = 11.0
    assert(Finance.quote(w,legs).ok and w.city_private[Pilton] == 11.0)
    assert(Finance.settle(w,legs) and w.city_private[Pilton] == 0.0)
    assert(w.player.cash == player_before + 8 and w.cities[Pilton].funds == public_before + 3)
    assert(Finance.quote(w,[Finance.leg(Finance.private_account("invalid"),player,1,"test")]).reason == "invalid_account")
    w.city_private[Pilton] = -1.0
    assert(not Finance.quote(w,legs).ok and w.city_private[Pilton] == -1.0)
    w.city_private[Pilton] = 0.0

func _market(w) -> void:
    w.player.city = Pilton
    w.player.cargo[Berry] = 6
    w.cargo_lots[Berry] = [{"qty":6,"age":1}]
    assert(w._is_perishable(Berry))
    var event_qty := []
    w.player_trade_completed.connect(func(_kind,_city,_pid,qty): event_qty.append(qty))
    var bid: float = w.get_bid_price(Pilton,Berry)
    w.city_private[Pilton] = bid * 2.0
    var quote: Dictionary = w.quote_player_trade("sell", Berry)
    assert(quote.limit == 2 and quote.reason == "insufficient_funds")
    assert(not w.player_sell(Berry,3,quote) and not w.player_sell(Berry,0,quote))
    w.city_private[Pilton] += 0.01
    assert(not w.player_sell(Berry,2,quote))
    quote = w.quote_player_trade("sell", Berry)
    w.price[Pilton][Berry] = w.get_mid_price(Pilton,Berry) + 1.0
    assert(not w.player_sell(Berry,2,quote))
    assert(w.player.cargo[Berry] == 6 and event_qty.is_empty())
    bid = w.get_bid_price(Pilton,Berry)
    w.city_private[Pilton] = bid * 2.0
    quote = w.quote_player_trade("sell", Berry)
    var tax_before: float = w.cities[Pilton].funds
    var cash_before: float = w.player.cash
    var tax: float = bid * 2.0 * w.get_trade_tax_rate(Pilton)
    assert(w.player_sell(Berry,2,quote))
    assert(w.player.cargo[Berry] == 4 and w._lots_total(Berry) == 4 and event_qty == [2])
    assert(is_equal_approx(w.cities[Pilton].funds - tax_before,tax))
    assert(is_equal_approx(w.player.cash - cash_before,bid * 2.0 - tax))
    assert(not w.player_sell("missing",1) and not w.player_buy(Wool,0))
    w._ensure_stock_record(Pilton,Wool)
    w.stock[Pilton][Wool].qty = 5.0
    w.player.cash = w.get_ask_price(Pilton,Wool)
    quote = w.quote_player_trade("buy", Wool)
    assert(quote.limit == 1 and not w.player_buy(Wool,2,quote))
    w.stock[Pilton][Wool].qty = 6.0
    assert(not w.player_buy(Wool,1,quote))
    assert(w.player_buy(Wool,1,w.quote_player_trade("buy",Wool)))
    assert(w.stock[Pilton][Wool].qty == 5 and w.player.cash >= 0)

func _npc_and_save(w) -> void:
    var npc: Dictionary
    for t in w.traders:
        if t.role == "profit":
            npc = t
            break
    var id: String = npc.id
    var start: String = w.adj[Pilton][0]
    npc.city = start
    npc.enroute = true
    npc.dest = Pilton
    npc.cargo[Wool] = 5
    npc.arrival_day = w.day
    w._ensure_stock_record(Pilton,Wool)
    var bid: float = w.get_bid_price(Pilton,Wool)
    w.city_private[Pilton] = bid * 2.0
    var cash: float = npc.cash
    w._arrive_and_trade(npc)
    assert(not npc.enroute and npc.city == Pilton and npc.cargo[Wool] == 3)
    assert(is_equal_approx(npc.cash-cash,bid * 2.0 * (1.0-w.get_trade_tax_rate(Pilton))))
    assert(npc.unsold_since == w.day)
    w._plan_and_depart(npc,{"dest":start,"pid":Wool,"qty":1})
    assert(not npc.enroute and npc.cargo[Wool] == 3)
    assert(w.save_to_slot(1),w.save_message)
    var payload: Dictionary = w._make_save_payload().duplicate(true)
    payload.state.private_finance.positions[Pilton] = -1.0
    assert(w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day).is_empty())
    payload.meta.finance_mode = "accounting"
    assert(not w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day).is_empty())
    w.free()
    var restored = _world("legacy")
    assert(restored.load_from_slot(1),restored.save_message)
    assert(restored.finance_mode == "finite")
    for t in restored.traders:
        if t.id == id:
            assert(t.cargo[Wool] == 3 and not t.enroute)
            restored.city_private[Pilton] = 0.0
            restored._finite_npc_sale(t,"retry")
            assert(t.cargo[Wool] == 3)
            restored.day += 1
            restored.city_private[Pilton] = restored.get_bid_price(Pilton,Wool) * 3.0
            restored._finite_npc_sale(t,"retry")
            assert(t.cargo[Wool] == 0 and not t.has("unsold_since"))
    restored.free()

func _commission(w) -> void:
    var t: Dictionary = w.traders[0]
    assert(t.role == "logistics")
    var src: String = t.city
    var dst: String = w.adj[src][0]
    t.province_lock = false
    w._ensure_stock_record(src,Wool)
    w._ensure_stock_record(dst,Wool)
    w.stock[src][Wool].qty = 100.0
    w.stock[dst][Wool].qty = 0.0
    w.stock[dst][Wool].target = 10.0
    var price: float = w.get_mid_price(src,Wool)
    var days: int = w._route_days(src,dst)
    var unit_reward: float = w.logistics_reward_per_cap_day * w.products[Wool].size * days
    w.city_private[dst] = 0.0
    assert(w._commission_offer(t,src,dst,Wool,{},30,0,"test").is_empty())
    w.city_private[dst] = w.logistics_reward_base + 2.0 * (price + unit_reward)
    var offer: Dictionary = w._commission_offer(t,src,dst,Wool,{},30,0,"test")
    assert(offer.quantity == 2 and w._dispatch_commission(t,offer))
    assert(t.cargo[Wool] == 2 and is_zero_approx(w.city_private[dst]))
    assert(w.save_to_slot(2),w.save_message)
    assert(w.load_from_slot(2),w.save_message)
    t = w.traders[0]
    var escrow: Dictionary = t.carrier_job.duplicate()
    var source_cash: float = w.city_private[src]
    var npc_cash: float = t.cash
    assert(w._finish_carrier_leg(t) and not w._finish_carrier_leg(t))
    assert(is_equal_approx(w.city_private[src]-source_cash,escrow.goods_amount))
    assert(is_equal_approx(t.cash-npc_cash,escrow.reward))
    assert(w.city_private[dst] >= 0.0 and t.cargo[Wool] == 0)

func _trade_limits(w) -> void:
    var src: String = w.adj[Pilton][0]
    var routes: Array[Dictionary] = [{"from":src,"to":Pilton,"capacity":10.0,"keep_ratio":0.5,
        "allowed_set":{"*":true},"route_id":"fixture"}]
    w.water_routes = routes
    w._ensure_stock_record(src,Wool)
    w._ensure_stock_record(Pilton,Wool)
    for pid in w.products:
        for city in [src,Pilton]:
            if w.stock[city].has(pid):
                w.stock[city][pid].qty = w._target_eff(city,pid,w.stock[city][pid].target)
    w.stock[src][Wool].qty += 12.0
    w.stock[Pilton][Wool].qty = 0.0
    var price: float = w.get_mid_price(src,Wool)
    w.city_private[Pilton] = price * 0.75
    var before: float = w.stock[src][Wool].qty
    w._tick_water_logistics()
    assert(is_equal_approx(before-w.stock[src][Wool].qty,1.5))
    assert(is_equal_approx(w.stock[Pilton][Wool].qty,0.75))
    assert(is_zero_approx(w.city_private[Pilton]))
    assert(w._limit_external_import(Pilton,4,3.0) == 0)
    assert(w._limit_external_import(Pilton,4,0.0) == 4)
    w.city_private[Pilton] = 7.0
    assert(w._limit_external_import(Pilton,4,3.0) == 2)
    w.enable_stalls = true
    w.stall_base_rate = 100.0
    w.player.city = Pilton
    w.player.cargo[Wool] = 8
    assert(w.consign(Pilton,Wool,8,1.0,2))
    w.city_private[Pilton] = 0.0
    w._process_auto_sales()
    assert(w.stalls[Pilton][Wool].qty == 8 and w.stalls[Pilton][Wool].days_left == 1)
    w._process_auto_sales()
    assert(not w.stalls.has(Pilton))
    w.player.cargo[Wool] = 1
    w.player.cash = 0.0
    w.city_private[Pilton] = 100.0
    w.stall_fee_per_day = 100.0
    assert(w.consign(Pilton,Wool,1,1.0,1))
    w._process_auto_sales()
    assert(not w.stalls.has(Pilton) and w.city_private[Pilton] == 100.0 and w.player.cash == 0.0)
    w.player.cargo[Wool] = 1
    w.stall_fee_per_day = 1.0
    assert(w.consign(Pilton,Wool,1,1.0,1))
    w._process_auto_sales()
    assert(not w.stalls.has(Pilton) and w.city_private[Pilton] < 100.0 and w.player.cash > 0.0)

func _external_limits(w) -> void:
    var soap := "PR012"
    w.day = 130
    w.city_private[Pilton] = w.products[soap].base
    var before: float = w.stock[Pilton].get(soap,{}).get("qty",0.0)
    assert(w._external_trade.start_day(w.day))
    w._run_external_phase("import")
    assert(is_equal_approx(w.stock[Pilton][soap].qty-before,1.0))
    assert(is_zero_approx(w.city_private[Pilton]))
    for route in w._external_trade.route_daily(w.day):
        if route.route_id == "EX_PILTON":
            assert(route.import_used == 1 and route.import_left == 3)
    w._run_external_phase("export")

    # Force one legacy draw, with the same draw count at zero and partial funds.
    w.city_ports = {Pilton:{"port_level":3,"port_kind":"major","traffic_base":1.0}}
    w.port_import_base_prob = 1.0
    w.port_import_qty_min = 4
    w.port_import_qty_max = 4
    var items: Array[String] = [soap]
    w.port_import_products = items
    var unit_price: float = w.get_mid_price(Pilton,soap)
    before = w.stock[Pilton][soap].qty
    w.city_private[Pilton] = 0.0
    seed(197)
    w._tick_port_imports()
    var next_random := randi()
    assert(w.stock[Pilton][soap].qty == before)
    w.city_private[Pilton] = unit_price * 2.0
    seed(197)
    w._tick_port_imports()
    assert(randi() == next_random)
    assert(is_equal_approx(w.stock[Pilton][soap].qty-before,2.0))
    assert(is_zero_approx(w.city_private[Pilton]))

func _market_window(w) -> void:
    var window = TradeWindow.new()
    window.world = w
    w.add_child(window)
    w.player.city = Pilton
    w.player.cargo[Wool] = 4
    var bid: float = w.get_bid_price(Pilton,Wool)
    w.city_private[Pilton] = bid * 2.0
    window._show_page(window.MODE_MARKET)
    for i in window.m_product_list.item_count:
        if window.m_product_list.get_item_metadata(i) == Wool:
            window.m_product_list.select(i)
            window._on_product_selected(i)
            break
    assert(window.m_info.text.contains("最大売却可能: 2"))
    assert(window.m_info.text.contains("市場の買取余力不足"))
    window.m_qty_spin.value = 2
    w.city_private[Pilton] = bid
    window.m_sell_btn.pressed.emit()
    assert(w.player.cargo[Wool] == 4)
    assert(window.m_info.text.contains("最大売却可能: 1"))
    var dialog := false
    for child in window.get_children():
        if child is AcceptDialog and child.title == "取引条件が変わりました":
            dialog = true
            child.free()
    assert(dialog)
    window.m_qty_spin.value = 1
    window.m_sell_btn.pressed.emit()
    assert(w.player.cargo[Wool] == 3)
    for i in range(3):
        window.close_requested.emit()
        window.show()
        assert(window.page_menu.visible)
        window._show_page(window.MODE_MARKET)
        assert(window.page_market.visible)
    window.free()

func _trace_failure(w) -> void:
    var file := FileAccess.open("user://exports",FileAccess.WRITE)
    assert(file != null)
    file.close()
    assert(not w.start_economy_trace() and not w.get_economy_trace_status().error.is_empty())
    var initial_day: int = w.day
    w.step_one_day()
    assert(w.day == initial_day + 1)
    assert(DirAccess.remove_absolute("user://exports") == OK)

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://saves"):
        quit(1)
        return
    var w = _world()
    _market_window(w)
    w.free()
    w = _world()
    assert(w.game_version() == "0.4.0-dev.8" and w.day == 120)
    _quotes(w)
    _market(w)
    _trade_limits(w)
    _external_limits(w)
    _npc_and_save(w)
    w = _world()
    _commission(w)
    _trace_failure(w)
    w.free()
    print("FINITE_CASES_OK")
    quit()
