extends "res://others/tests/gom_c02c_mr1_purpose_stock_run.gd"

const MARKET := preload("res://scripts/economy_market_trial.gd")
const OFFERS := ["order_id", "quantity", "price", "reference", "reference_fallback",
    "lead_deficit", "lead_requested", "urgency", "discount", "reason"]
const ORDER := ["id", "open_qty", "issued", "updated", "reserved", "delivered", "payer", "price", "raw", "lead", "window"]
const EVENTS := ["kind", "id", "key", "qty", "issued", "reason"]


func settings() -> Dictionary:
    return SETTINGS.merged({"market_reconstruction_mode": MARKET.Regional.MODE}, true)


func _measure(world: WorldScript, count: int, detail: bool, path: String, source: String) -> void:
    var output := FileAccess.open(path, FileAccess.WRITE)
    assert(output != null)
    var start := world.make_market_trial_checkpoint()
    var header := {"scope": "mr3_regional_price", "observation_schema": 1, "days": count, "start_day": START,
        "seed": 40401, "detail": detail, "source": source, "engine": Engine.get_version_info().string,
        "settings": world._market_trial_options, "price_parameters": world.get_market_trial_price_parameters(),
        "stock": start.stock, "price": start.price, "funds": start.funds,
        "nominal": world.get_market_trial_nominal(), "master": start.fingerprint,
        "geography": JSON.stringify([world.cities, world.routes, world.city_ports, world._warehouse.definitions], "", true, true).sha256_text(),
        "priority": start.purpose_fingerprint, "order_fingerprint": start.order_fingerprint,
        "offer_fingerprint": start.offer_fingerprint, "checkpoint_schema": start.schema,
        "opening_digest": world.make_market_trial_checkpoint_json().sha256_text()}
    if detail:
        header.merge({"structure": world.get_market_trial_regional_structure(), "margins": world.get_market_trial_regional_margins(),
            "opening_book": _book(start.purpose_orders),
            "columns": {"flows": FLOW_COLUMNS, "balances": STOCK_COLUMNS, "offer": OFFERS, "order": ORDER, "events": EVENTS}})
    write(output, header)
    var started := Time.get_ticks_usec()
    for date in range(START + 1, START + count + 1):
        var frame := world.step_market_trial_day(date, {}, detail)
        if not frame.ok:
            push_error("MR-3 Day %d: %s" % [date, frame.error])
            output.close()
            quit(1)
            return
        var row := {"day": date, "funds": world._market_trial_funds()}
        if count < 120:
            row["digest"] = world.make_market_trial_checkpoint_json().sha256_text()
        if detail:
            row.merge(_observations(frame))
        write(output, row)
    var footer := {"complete": true, "day": world.day, "rng": randi(), "funds": world._market_trial_funds(),
        "final_digest": world.make_market_trial_checkpoint_json().sha256_text(),
        "elapsed_usec": Time.get_ticks_usec() - started}
    write(output, footer)
    assert(output.get_error() == OK)
    output.close()
    print("MR-3 measure complete ", count, " days")


func _observations(frame: Dictionary) -> Dictionary:
    var orders: Dictionary = frame.purpose_orders
    var events := []
    var open := {}
    for key in frame.regional_offers:
        var detail: Dictionary = orders.buy.get(key, {})
        var quote := _pack(frame.regional_offers[key], OFFERS)
        if not detail.is_empty():
            quote.append_array([detail.forecast.small_lot, detail.source.kind, detail.source.city,
                detail.source.distance, detail.without_suppression_qty, detail.finance_limit])
        open[key] = quote
    for event in orders.events:
        events.append(_pack(event, EVENTS))
    var control := 0
    for row in orders.buy.values():
        control += int(row.without_suppression_qty > 0)
    return {"flows": _columns(frame.flows, FLOW_COLUMNS), "balances": _columns(frame.purpose.balances, STOCK_COLUMNS),
        "household_desired": frame.household.desired_quantities, "household_repayment": frame.household.repayment_quantities,
        "substitutions": frame.household.substitutions, "max_residual": frame.max_residual,
        "book": _book(orders.book), "offers": open, "events": events, "budget": orders.budget,
        "without_suppression_open": control, "structure": frame.regional_structure}


func _book(book: Dictionary) -> Dictionary:
    var open := {}
    for key in book.open:
        open[key] = _pack(book.open[key], ORDER)
    return {"open": open, "next_order": book.next_order, "next_reservation": book.next_reservation,
        "reservations": book.reservations, "day": book.day}


func _pack(row: Dictionary, cols: Array) -> Array:
    var values := []
    for key in cols:
        values.append(row.get(key))
    return values
