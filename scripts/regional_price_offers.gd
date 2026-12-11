extends RefCounted

const Regional := preload("res://scripts/regional_price.gd")
const MAX_DISCOUNT := 0.15
const MAX_PREMIUM := 0.10
const POLICY := {"sell_discount": MAX_DISCOUNT, "buy_premium": MAX_PREMIUM}


static func discount(surplus: float, production: float, window: int) -> float:
    if production <= 0.0 or window <= 0:
        return 0.0
    return MAX_DISCOUNT * clampf(surplus / (production * window) - 1.0, 0.0, 1.0)


static func urgency(deficit: float, requested: float) -> float:
    return clampf(deficit / requested, 0.0, 1.0) if requested > 0.0 else 0.0


static func build(book: Dictionary, regional: Regional, leads: Dictionary, windows: Dictionary) -> Dictionary:
    var offers := {}
    for key in book.open:
        var order: Dictionary = book.open[key]
        var basis := regional.quote_basis(order.city, order.pid)
        if basis.is_empty():
            return {}
        var reference: float = basis.reference
        var row := {"order_id": order.id, "day": book.day, "quantity": order.open_qty,
            "side": order.side, "payer": order.payer.duplicate(), "reason": order.reason,
            "reference": reference, "reference_fallback": basis.reference_fallback}
        if order.side == "sell":
            var cut := discount(order.raw, basis.supply, windows.get(order.pid, 0))
            row.merge({"discount": cut, "price": reference * (1.0 - cut)})
        else:
            var lead: Array = leads.get(key, [])
            if lead.size() != 2 or not Regional.Routes.finite_amount(lead[0]) or not Regional.Routes.finite_amount(lead[1]) \
                    or lead[0] > lead[1] + Regional.EPSILON:
                return {}
            var pressure := urgency(lead[0], lead[1])
            row.merge({"lead_deficit": lead[0], "lead_requested": lead[1], "urgency": pressure,
                "price": reference * (1.0 + MAX_PREMIUM * pressure)})
        if not Regional.Routes.finite_amount(row.price, Regional.EPSILON):
            return {}
        offers[key] = row
    return offers

static func material_margins(regional: Regional, recipes: Dictionary, offers: Dictionary = {}) -> Dictionary:
    var rows := {}
    for key in recipes:
        var recipe: Dictionary = recipes[key]
        var output := regional.quote_basis(recipe.city_id, recipe.product_id)
        if output.is_empty() or recipe.nominal <= 0.0:
            continue
        var inputs := {}
        var materials := 0.0
        for pid in recipe.inputs:
            var basis := regional.row(recipe.city_id, pid)
            if basis.is_empty():
                break
            var amount: float = recipe.inputs[pid] * recipe.nominal
            materials += amount * basis.reference
            var bid_key := "%s/industry:%s/%s/buy" % [recipe.city_id, recipe.placement, pid]
            inputs[pid] = {"quantity": amount, "reference": basis.reference,
                "reference_fallback": basis.reference_fallback, "regional_unfilled": basis.remaining_need,
                "bid": offers.get(bid_key, {}).get("price")}
        if inputs.size() != recipe.inputs.size():
            continue
        var product_value: float = recipe.nominal * output.reference
        var ask_key := "%s/free/%s/sell" % [recipe.city_id, recipe.product_id]
        rows[key] = {"city": recipe.city_id, "placement": recipe.placement, "product": recipe.product_id,
            "nominal_output": recipe.nominal, "product_reference": output.reference,
            "product_reference_fallback": output.reference_fallback, "product_value": product_value,
            "ask": offers.get(ask_key, {}).get("price"), "material_value": materials, "inputs": inputs,
            "material_ratio": materials / product_value, "material_margin": product_value - materials}
    return rows
