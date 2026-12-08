extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")
const PRODUCT := "PR001"
const CITY := "RE0001"


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    for policy in ["floor_v1", "reorder_lot_v1"]:
        var scene = SANDBOX.instantiate()
        scene.order_policy = policy
        root.add_child(scene)
        var w: World = scene.world
        assert(not w.quote_player_trade("sell", PRODUCT).ok)
        assert(not w.quote_player_trade("buy", "PR081").ok)
        assert(not w.quote_player_trade("buy", "PR999").ok)
        assert(w.d3a_step_day().ok)
        var hits := []
        w.player_trade_completed.connect(func(action, city, pid, qty): hits.append([action, city, pid, qty]))
        var stock: Dictionary = w.stock[CITY][PRODUCT]
        var history := w.get_market_trial_price_history(CITY, PRODUCT)
        var initial_bid := w.get_bid_price(CITY, PRODUCT)
        var original: float = stock.qty
        stock.qty = 0.9
        assert(w.quote_player_trade("buy", PRODUCT).limit == 0)
        stock.qty = 1.0
        assert(w.quote_player_trade("buy", PRODUCT).limit == 1)
        stock.qty = original
        var before := w.make_market_trial_checkpoint_json()
        var opening_mass := w.d3a_quantities()
        var buy := w.quote_player_trade("buy", PRODUCT)
        assert(buy.ok and buy.limit >= 2 and buy.capacity_limit == 5)
        assert(w.make_market_trial_checkpoint_json() == before)
        assert(not w.d3a_trade("buy", PRODUCT, 1.5, buy).ok)
        assert(not w.d3a_trade("buy", PRODUCT, 0, buy).ok)
        assert(not w.d3a_trade("buy", PRODUCT, 6, buy).ok)
        w._land.block_settlement_for_fixture = true
        assert(not w.player_buy(PRODUCT, 1, buy) and hits.is_empty())
        w._land.block_settlement_for_fixture = false
        assert(w.make_market_trial_checkpoint_json() == before)
        var cash: float = w.player.cash
        var private_before: float = w.city_private[CITY]
        assert(w.player_buy(PRODUCT, 2, buy) and not w.player_buy(PRODUCT, 1, buy))
        assert(w.player.cargo[PRODUCT] == 2 and is_equal_approx(w.player.cash, cash - 2 * buy.unit_price))
        assert(is_equal_approx(w.city_private[CITY], private_before + 2 * buy.unit_price))
        assert(w.LandTrial.same_mass(opening_mass, w.d3a_quantities()))
        assert(w.get_bid_price(CITY, PRODUCT) == initial_bid)
        assert(w.get_market_trial_price_history(CITY, PRODUCT) == history)

        # Receipt boundary fixture, then retain cash/stock invariants across the sale.
        stock.qty = 0.9
        var sale := w.quote_player_trade("sell", PRODUCT)
        assert(sale.limit == 2 and sale.unit_price == initial_bid)
        assert(sale.acceptance == w._land.acceptance(w, CITY, PRODUCT))
        var sale_mass := w.d3a_quantities()
        private_before = w.city_private[CITY]
        var public_before: float = w.cities[CITY].funds
        var receipt := w.d3a_trade("sell", PRODUCT, 1, sale)
        assert(receipt.ok and is_equal_approx(stock.qty, 1.9))
        assert(is_equal_approx(w.city_private[CITY], private_before - receipt.gross))
        assert(is_equal_approx(w.cities[CITY].funds, public_before + receipt.tax))
        assert(w.LandTrial.same_mass(sale_mass, w.d3a_quantities()))
        assert(w.get_market_trial_price_history(CITY, PRODUCT) == history and hits.size() == 2)
        var restored_private: float = w.city_private[CITY]
        w.city_private[CITY] = sale.unit_price * (1.0 - sale.tax_rate) # net is insufficient to pay gross.
        assert(w.quote_player_trade("sell", PRODUCT).limit == 0)
        w.city_private[CITY] = restored_private
        var actors := w.traders.duplicate(true)
        var carrier: Dictionary = w.traders[0]
        var merchant: Dictionary = w.traders[1]
        carrier.merge({"enroute": true, "dest": CITY, "arrival_day": w.day + 1, "cargo": {PRODUCT: 2},
            "carrier_job": {"movement_kind": "commission", "destination_city": CITY, "source_city": "RE0002",
                "product_id": PRODUCT, "quantity": 2, "job_id": 9999}}, true)
        merchant.merge({"enroute": true, "dest": CITY, "arrival_day": w.day + 1, "cargo": {PRODUCT: 1}}, true)
        var receipts := w.quote_player_trade("sell", PRODUCT)
        assert(receipts.confirmed >= 2 and receipts.provisional >= 1)
        assert(receipts.acceptance == floori(maxf(0.0, receipts.acceptance_target - stock.qty - receipts.confirmed - receipts.provisional)))
        w.traders.assign(actors)


        # Unregistered, but with a positive valid forecast and physically owned cargo.
        var unknown := ""
        for pid in w.products:
            if not w.stock[CITY].has(pid):
                unknown = pid
                break
        assert(not unknown.is_empty() and not w.quote_player_trade("buy", unknown).ok)
        w._land.forecast[CITY][unknown].acceptance_target = 4.0
        w.player.cargo[unknown] = 1
        var offer := w.quote_player_trade("sell", unknown)
        assert(offer.ok and offer.limit == 1 and not w.stock[CITY].has(unknown))
        w._land.block_settlement_for_fixture = true
        assert(not w.player_sell(unknown, 1, offer) and not w.stock[CITY].has(unknown))
        w._land.block_settlement_for_fixture = false
        assert(w.player_sell(unknown, 1, offer))
        assert(w.stock[CITY][unknown].qty == 1 and w.get_mid_price(CITY, unknown) == w.products[unknown].base)
        assert(absf(w.LandTrial.total(w.LandTrial.funds(w)) - 94700.0) < 0.000001)
        scene.free()
    print("A-03 both policies: integer trade, stale, finance, conservation and registration OK")
    quit()
