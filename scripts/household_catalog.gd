extends "res://scripts/economy_master.gd".ProfileReader

const Master = preload("res://scripts/economy_master.gd")
const DIRECTORY := "res://data/economy_v1/household/"
const SCHEMA := 1
const POLICY_ID := "household_v1"
const REVISION := 1
const CLASSES := ["low", "mid", "high"]
const EPSILON := 0.000001
const TABLES := {
    "demand_groups": [
        "group_id:id name:text base_daily_fulfillment:positive dependency:id low_mult:nonnegative mid_mult:nonnegative high_mult:nonnegative",
        ["group_id"]
    ],
    "demand_products": [
        "group_id:id product_id:pid mid_share_pct:pct fulfillment_per_unit:positive low_preference:nonnegative mid_preference:nonnegative high_preference:nonnegative quality_tier:0|1",
        ["group_id", "product_id"]
    ],
    "demand_overrides": [
        "group_id:id selector:staple_dependency_lte|city_ids value:text product_order:text shares_pct:text",
        ["group_id", "selector", "value"]
    ],
    "dependency_rules": ["dependency:id formula:text", ["dependency"]],
    "household_policy": [
        "group_id:id substitute_cap:ratio total_elasticity:nonnegative retain:ratio cap_days:text repay_daily_ratio:ratio decay_daily:ratio",
        ["group_id"]
    ]
}
const FORMULAS := {
    "staple": "d", "food": "min(.95;d+.05)", "lux": "1",
    "season": ".80+(d-.4)*.15/.55", "drink": ".60+(d-.4)*.35/.55",
    "cloth": ".70+(d-.4)*.25/.55", "hygiene": ".90+(d-.4)*.05/.55",
    "fuel": ".50+(d-.4)*.45/.55", "home": ".80+(d-.4)*.15/.55"
}
const LINEAR_DEPENDENCY := {
    "season": [0.80, 0.15], "drink": [0.60, 0.35], "cloth": [0.70, 0.25],
    "hygiene": [0.90, 0.05], "fuel": [0.50, 0.45], "home": [0.80, 0.15]
}


func load_for(master: Master, directory: String) -> Dictionary:
    if master == null or not master.has_catalog():
        _fail("", 0, "", "", "load an economy master before configuring household demand")
        return {}
    var economy := master.snapshot()
    var basis: Dictionary = economy.get("metadata", {})
    if basis.get("profile_id") != Master.PROFILE_ID or basis.get("schema_version") != Master.SCHEMA_VERSION:
        _fail("", 0, "profile_id", "", "unsupported economy master")
        return {}
    _init_patterns()
    var metadata := _read_flat_metadata(directory)
    if not errors.is_empty():
        return {}
    if (metadata.size() != 7 or not metadata.get("profile_id") is String or metadata.get("profile_id") != Master.PROFILE_ID
        or not metadata.get("household_schema") is float or metadata.get("household_schema") != SCHEMA
        or not metadata.get("policy_id") is String or metadata.get("policy_id") != POLICY_ID
        or not metadata.get("revision") is float or metadata.get("revision") != REVISION):
        _fail("metadata.json", 0, "profile/schema/policy", "", "unsupported household profile, schema, revision or fields")
        return {}
    var sha: Variant = metadata.get("source_design_sha")
    if not sha is String or not _matches("sha", sha):
        _fail("metadata.json", 0, "source_design_sha", "", "expected a 40-digit hexadecimal SHA")
        return {}
    for field in ["source_design_path", "policy_source"]:
        var path: Variant = metadata.get(field)
        if not path is String or not _matches("path", path) or path.simplify_path() != path or path.ends_with("/"):
            _fail("metadata.json", 0, field, "", "expected a normalized repository-relative path")
            return {}
    for table in TABLES:
        if not _read_table(directory, table, TABLES):
            return {}
    var definitions := _definitions(economy.products)
    if not errors.is_empty():
        return {}
    var overrides := _overrides(economy.cities, definitions)
    if not errors.is_empty():
        return {}
    var plans := _plans(economy, definitions, overrides)
    if not errors.is_empty():
        return {}
    var offered := {}
    for pid in economy.products:
        if pid != Master.HORSE and economy.products[pid].initial_flow != "F":
            offered[pid] = economy.products[pid].base_price
    var items_fresh := {}
    for pid in offered:
        if economy.products[pid].decay_review == "H":
            items_fresh[pid] = true
    return {
        "items_fresh": items_fresh,
        "fingerprint": JSON.stringify([economy, metadata, _tables], "", true, true).sha256_text(),
        "cities": economy.cities, "prices": offered, "groups": definitions, "plans": plans
    }


func _definitions(products: Dictionary) -> Dictionary:
    var definitions := {}
    var rules: Dictionary = _tables.dependency_rules
    for id in rules:
        if not FORMULAS.has(id) or rules[id].formula != FORMULAS[id]:
            _invalid("dependency_rules", id, "formula", "unknown dependency formula")
            return {}
    for id in sorted_keys(_tables.demand_groups):
        var row: Dictionary = _tables.demand_groups[id]
        if not rules.has(row.dependency):
            _invalid("demand_groups", id, "dependency", "unknown dependency")
            return {}
        definitions[id] = row.duplicate()
        definitions[id]["products"] = {}
    if definitions.is_empty():
        _invalid("demand_groups", "", "group_id", "at least one demand group is required")
        return {}
    var seen := {}
    for key in sorted_keys(_tables.demand_products):
        var row: Dictionary = _tables.demand_products[key]
        var pid: String = row.product_id
        if not definitions.has(row.group_id) or not products.has(pid) or pid == Master.HORSE or seen.has(pid):
            _invalid("demand_products", key, "product_id", "unknown group/product, horse, or product already assigned")
            return {}
        var item: Dictionary = row.duplicate()
        var product: Dictionary = products[pid]
        item.merge({"name": product.name, "carry_size": product.carry_size, "base_price": product.base_price,
            "initial_flow": product.initial_flow})
        item.quality_tier = int(item.quality_tier)
        if item.initial_flow == "F" and item.mid_share_pct > 0.0:
            _invalid("demand_products", key, "mid_share_pct", "F product cannot have positive demand")
            return {}
        seen[pid] = true
        definitions[row.group_id].products[pid] = item
    for id in _tables.household_policy:
        if not definitions.has(id):
            _invalid("household_policy", id, "group_id", "unknown group")
            return {}
    for id in definitions:
        var group: Dictionary = definitions[id]
        if not _tables.household_policy.has(id):
            _invalid("demand_groups", id, "group_id", "missing household policy")
            return {}
        var policy: Dictionary = _tables.household_policy[id]
        var days: Variant = 0 if policy.cap_days == "0" else _parse(policy.cap_days, "positive_int")
        if (days == null or (policy.retain > 0.0 and days == 0)
            or (policy.retain == 0.0 and (days != 0 or policy.repay_daily_ratio != 0.0 or policy.decay_daily != 0.0))):
            _invalid("household_policy", id, "cap_days", "invalid postponement policy")
            return {}
        policy.cap_days = days
        group["policy"] = policy
        var total := 0.0
        for item in group.products.values():
            total += item.mid_share_pct
        if absf(total - 100.0) > EPSILON:
            _invalid("demand_groups", id, "group_id", "product shares must total 100")
            return {}
        # Standard shares must also be usable outside today's override cities.
        for tier in CLASSES:
            if group[tier + "_mult"] == 0.0:
                continue
            var weight := 0.0
            for item in group.products.values():
                weight += item.mid_share_pct * item[tier + "_preference"]
            if not is_finite(weight) or weight <= 0.0:
                _invalid("demand_groups", id, tier + "_mult", "positive demand requires finite positive standard weights")
                return {}
    return definitions


func _overrides(cities: Dictionary, definitions: Dictionary) -> Dictionary:
    var result := {}
    for key in sorted_keys(_tables.demand_overrides):
        var row: Dictionary = _tables.demand_overrides[key]
        if not definitions.has(row.group_id):
            _invalid("demand_overrides", key, "group_id", "unknown demand group")
            return {}
        var candidates: Dictionary = definitions[row.group_id].products
        var order: PackedStringArray = row.product_order.split("/")
        var shares: PackedStringArray = row.shares_pct.split("/")
        var mapping := {}
        var total := 0.0
        if order.size() != candidates.size() or shares.size() != order.size():
            _invalid("demand_overrides", key, "product_order", "expected all group products once")
            return {}
        for i in order.size():
            var pid := order[i]
            var share: Variant = _parse(shares[i], "pct")
            if not candidates.has(pid) or mapping.has(pid) or share == null:
                _invalid("demand_overrides", key, "product_order/shares_pct", "unknown/duplicate product or invalid share")
                return {}
            if candidates[pid].initial_flow == "F" and share > 0.0:
                _invalid("demand_overrides", key, "shares_pct", "F product cannot have positive demand")
                return {}
            total += share
            mapping[pid] = share
        if absf(total - 100.0) > EPSILON:
            _invalid("demand_overrides", key, "shares_pct", "shares must total 100")
            return {}
        var targets := PackedStringArray()
        if row.selector == "city_ids":
            targets = row.value.split("/")
        else:
            var threshold: Variant = _parse(row.value, "ratio")
            if threshold == null:
                _invalid("demand_overrides", key, "value", "expected dependency threshold in 0..1")
                return {}
            for cid in sorted_keys(cities):
                if cities[cid].staple_dependency <= threshold:
                    targets.append(cid)
        for cid in targets:
            var address: String = cid + ":" + row.group_id
            if not cities.has(cid) or result.has(address):
                _invalid("demand_overrides", key, "value", "unknown city or overlapping override: " + cid)
                return {}
            result[address] = mapping
    return result


func _plans(economy: Dictionary, definitions: Dictionary, overrides: Dictionary) -> Dictionary:
    var plans := {}
    for cid in sorted_keys(economy.cities):
        var city: Dictionary = economy.cities[cid]
        var mix: Dictionary = economy.consumer_profiles[city.consumer_profile]
        for gid in definitions:
            var address: String = cid + ":" + gid
            var group: Dictionary = definitions[gid]
            var override: Dictionary = overrides.get(address, {})
            var tiers := {}
            var regional := {}
            for pid in group.products:
                regional[pid] = override.get(pid, group.products[pid].mid_share_pct)
            for tier in CLASSES:
                var dependency := _dependency(city.staple_dependency, group.dependency)
                var u0: float = city.population * (mix[tier + "_pct"] / 100.0) * group.base_daily_fulfillment * group[tier + "_mult"] * dependency
                var cap: float = u0 * group.policy.cap_days
                var weights := {}
                var total := 0.0
                for pid in group.products:
                    var weight: float = regional[pid] * group.products[pid][tier + "_preference"]
                    weights[pid] = weight
                    total += weight
                if not is_finite(u0) or not is_finite(cap) or not is_finite(total) or (u0 > 0.0 and total <= 0.0):
                    _invalid("demand_groups", gid, "weights", "invalid demand, cap or weights: " + cid + ":" + tier)
                    return {}
                for pid in weights:
                    weights[pid] = weights[pid] / total if total > 0.0 else 0.0
                tiers[tier] = {"u0": u0, "cap": cap, "shares": weights}
            plans[address] = {"city_id": cid, "group_id": gid, "tiers": tiers, "regional_shares": regional}
    return plans


static func _dependency(d: float, name: String) -> float:
    match name:
        "staple":
            return d
        "food":
            return minf(0.95, d + 0.05)
        "lux":
            return 1.0
        _:
            var line: Array = LINEAR_DEPENDENCY[name]
            return clampf(line[0] + (d - 0.4) * line[1] / 0.55, 0.0, 1.0)


static func sorted_keys(rows: Dictionary) -> Array:
    var keys := rows.keys()
    keys.sort()
    return keys
