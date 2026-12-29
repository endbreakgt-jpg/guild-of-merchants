extends "res://others/tests/gom_c02c_mr1_purpose_stock_run.gd"

const Market = preload("res://scripts/economy_market_trial.gd")
const BUY := ["qty", "raw", "requested", "deficit", "lead_deficit", "lead_empty", "end_owned", "assigned",
    "free", "local", "arrivals", "first_short", "free_opening", "local_total", "trigger", "small_lot", "small_net", "eta", "reasons"]
const SOURCE := ["kind", "city", "lead", "distance", "adjacent_units", "remote_units", "blocked_units",
    "capacity_blocked_units", "reachable_sources", "units_by_source"]
const OBSERVATION := ["registered", "without_suppression_qty", "without_suppression_raw", "without_suppression_demand",
    "finance_limit", "alternative_sources_limit", "reference_trip_limit", "same_city_sale", "per_seller_limits"]
const INTENT := ["payer", "price", "window", "reason"]
const OPEN := ["id", "open_qty", "issued", "reserved", "delivered"]
const SELL := ["reachable_demand", "blocked_demand", "same_city_demand"]
const EVENT := ["kind", "id", "key", "qty", "issued", "reason"]


func settings() -> Dictionary:
    return SETTINGS.merged({"market_reconstruction_mode": "purpose_orders_v1"}, true)


func _mr1_digest(checkpoint: Dictionary) -> String:
    checkpoint.erase("purpose_orders")
    checkpoint.erase("order_fingerprint")
    checkpoint.schema = 3
    checkpoint.market_reconstruction_mode = "purpose_stock_v1"
    return Market.checkpoint_json(checkpoint).sha256_text()


func header_fields(_world: WorldScript, checkpoint: Dictionary) -> Dictionary:
    return {"scope": "mr2_purpose_orders", "order_schema": 1, "order_fingerprint": checkpoint.order_fingerprint,
        "opening_order_book": _compact_book(checkpoint.purpose_orders),
        "mr1_opening_digest": _mr1_digest(checkpoint.duplicate()),
        "order_columns": {"forecast": BUY, "source": SOURCE, "observation": OBSERVATION, "intent": INTENT,
            "open": OPEN, "sell": SELL, "events": EVENT}}


func footer_fields(world: WorldScript) -> Dictionary:
    return {"mr1_final_digest": _mr1_digest(world.make_market_trial_checkpoint())}


func detail_fields(report: Dictionary) -> Dictionary:
    var order: Dictionary = report.purpose_orders
    var buyers := {}
    for key in order.buy:
        var row: Dictionary = order.buy[key]
        buyers[key] = [_pack(row.forecast, BUY), _pack(row.source, SOURCE), _pack(row, OBSERVATION),
            _pack(row.intent, INTENT), row.get("multi_buyer_small_raw")]
    var sellers := {}
    for key in order.sell:
        sellers[key] = _pack(order.sell[key], SELL)
    var events := []
    for row in order.events:
        events.append(_pack(row, EVENT))
    return {"orders": {"buyers": buyers, "sellers": sellers, "budget": order.budget,
        "suppression": order.suppression, "book": _compact_book(order.book), "events": events}}


func _compact_book(book: Dictionary) -> Dictionary:
    var rows := {}
    for key in book.open:
        rows[key] = _pack(book.open[key], OPEN)
    return {"day": book.day, "next_order": book.next_order, "next_reservation": book.next_reservation,
        "reservations": book.reservations, "open": rows}


func _pack(row: Dictionary, columns: Array) -> Array:
    var result := []
    for column in columns:
        result.append(row.get(column))
    return result
