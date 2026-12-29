extends RefCounted

const FIXED := "closed_fixed"
const POLICIES := {FIXED: 0.0, "local_v1": 0.25, "local_sensitive_v1": 0.75}
const ALPHA := {"fresh": 0.40, "food": 0.15, "textile": 0.08, "metal": 0.03, "spice_dye": 0.05, "other": 0.10}
const MEMBERS := {
    "fresh": "004 005 017 023 043 044 045 046 047 048 071",
    "food": "003 006 008 011 022 024 025 037 038 042 049 050 064 072 083",
    "textile": "027 028 029 035 075 087",
    "metal": "019 020 036 052 055 056 069 078",
    "spice_dye": "026 033",
    "other": "001 002 007 009 010 012 013 014 015 016 018 021 030 031 032 034 039 040 041 051 053 054 057 058 059 060 061 062 063 065 067 068 073 074 076 077 079 082 084 088"
}
const HISTORY_LENGTH := 60
const MIN_RATIO := 0.5
const MAX_RATIO := 2.0
const EMA_ALPHA := 0.30
const BASE_SPREAD := 0.10
const SHORTAGE_SPREAD := 0.10
const MIN_SPREAD := 0.04
const MAX_SPREAD := 0.30

var _policy: String
var _classes: Dictionary = {}
var _base: Dictionary = {}
var _initial_ema: Dictionary = {}
var _start: int
var _state: Dictionary


func initialize(policy: String, products: Dictionary, markets: Dictionary, start: int) -> bool:
    for category in MEMBERS:
        for suffix in MEMBERS[category].split(" "):
            var pid: String = "PR" + suffix
            if _classes.has(pid) or not products.has(pid) or not valid_base(products[pid].base):
                return false
            _classes[pid] = category
            _base[pid] = float(products[pid].base)
    if _classes.size() != products.size() or not POLICIES.has(policy) or policy == FIXED:
        return false
    _policy = policy
    _start = start
    var rows := {}
    for cid in markets:
        rows[cid] = {}
        _initial_ema[cid] = {}
        for pid in markets[cid]:
            var base: float = _base[pid]
            var market: Dictionary = markets[cid][pid]
            _initial_ema[cid][pid] = pressure(market.target, market.qty, POLICIES[policy]).shortage
            rows[cid][pid] = {"ema": _initial_ema[cid][pid],
                "history": {str(start): base}}
    _state = {"day": start, "rows": rows}
    return true


func parameters() -> Dictionary:
    return {"policy": _policy, "k": POLICIES[_policy], "classes": _classes.duplicate(), "alpha": ALPHA.duplicate(),
        "history_length": HISTORY_LENGTH, "min_ratio": MIN_RATIO, "max_ratio": MAX_RATIO, "ema_alpha": EMA_ALPHA,
        "base_spread": BASE_SPREAD, "shortage_spread": SHORTAGE_SPREAD, "min_spread": MIN_SPREAD, "max_spread": MAX_SPREAD}


func fingerprint() -> String:
    return JSON.stringify(parameters(), "", true, true).sha256_text()


func snapshot() -> Dictionary:
    return _state.duplicate(true)


func adopt(state: Dictionary) -> void:
    _state = state


func accepts_opening(day: int, prices: Dictionary) -> bool:
    return day == _state.day and matches_latest(_state, prices)


func prepare(day: int, opening: Dictionary, closing: Dictionary, detail: bool) -> Dictionary:
    var rows := {}
    var prices := {}
    var observation := {}
    var key := str(day)
    var expired := str(day - HISTORY_LENGTH)
    var k: float = POLICIES[_policy]
    for cid in _state.rows:
        rows[cid] = {}
        prices[cid] = {}
        if detail:
            observation[cid] = {}
        for pid in _state.rows[cid]:
            var market: Dictionary = closing[cid][pid]
            var prev: Dictionary = _state.rows[cid][pid]
            var base: float = _base[pid]
            var category: String = _classes[pid]
            var change := calculate(base, market.target, market.qty, opening[cid][pid], prev.ema, k, category)
            if change.is_empty():
                return {}
            var history: Dictionary = prev.history.duplicate()
            history.erase(expired)
            history[key] = change.mid
            rows[cid][pid] = {"ema": change.ema, "history": history}
            if prev.has("registered_day"):
                rows[cid][pid].registered_day = prev.registered_day
            prices[cid][pid] = change.mid
            if detail:
                change.merge({"opening_mid": opening[cid][pid], "target": market.target, "qty": market.qty})
                observation[cid][pid] = change
    return {"state": {"day": day, "rows": rows}, "price": prices, "observation": observation}


func prepare_restore(value: Variant, day: int, prices: Dictionary, markets: Dictionary) -> Dictionary:
    if not value is Dictionary or value.size() != 2 or not number(value.get("day")) or value.day != day:
        return {}
    var rows: Variant = value.get("rows")
    if not rows is Dictionary or rows.size() != _initial_ema.size():
        return {}
    var normalized := {}
    for cid in _initial_ema:
        var city: Variant = rows.get(cid)
        if not city is Dictionary or city.size() != markets[cid].size():
            return {}
        normalized[cid] = {}
        for pid in markets[cid]:
            var row: Variant = city.get(pid)
            var base: float = _base[pid]
            var dynamic: bool = not _initial_ema[cid].has(pid)
            if not row is Dictionary or row.size() != (3 if dynamic else 2) or not in_range(row.get("ema"), 0.0, 1.0):
                return {}
            var registered: Variant = row.get("registered_day") if dynamic else _start
            if not in_range(registered, _start + int(dynamic), day) or floor(registered) != registered:
                return {}
            var first := maxi(int(registered), day - HISTORY_LENGTH + 1)
            var history: Variant = row.get("history")
            if not history is Dictionary or history.size() != day - first + 1:
                return {}
            var canonical := {}
            for date in range(first, day + 1):
                var key := str(date)
                var mid: Variant = history.get(key)
                if not in_range(mid, MIN_RATIO * base, MAX_RATIO * base):
                    return {}
                if date == registered and mid != base:
                    return {}
                canonical[key] = float(mid)
            if not dynamic and day == _start and row.ema != _initial_ema[cid][pid]:
                return {}
            normalized[cid][pid] = {"ema": float(row.ema), "history": canonical}
            if dynamic:
                normalized[cid][pid].registered_day = int(registered)
    var candidate := {"day": day, "rows": normalized}
    return candidate if matches_latest(candidate, prices) else {}


func matches_latest(state: Dictionary, prices: Dictionary) -> bool:
    if prices.size() != state.rows.size():
        return false
    var date := str(state.day)
    for cid in state.rows:
        var city: Variant = prices.get(cid)
        if not city is Dictionary or city.size() != state.rows[cid].size():
            return false
        for pid in state.rows[cid]:
            var mid: Variant = city.get(pid)
            if not number(mid) or mid != state.rows[cid][pid].history[date]:
                return false
    return true


func register_market(cid: String, pid: String, market: Dictionary) -> float:
    var base: float = _base[pid]
    _state.rows[cid][pid] = {"ema": pressure(market.target, market.qty, POLICIES[_policy]).shortage,
        "history": {str(_state.day): base}, "registered_day": _state.day}
    return base


func info(cid: String, pid: String, day: int, mid: float, market: Dictionary) -> Dictionary:
    var registered: bool = _state.rows[cid].has(pid)
    var base: float = _base[pid]
    var result := {"registered": registered, "reference_only": not registered,
        "day": day, "base": base, "mid": mid, "bid": mid, "ask": mid, "class": _classes[pid],
        "target": null, "qty": null, "ema": null, "spread": null, "local_target": null,
        "local_target_reference_only": null, "shortage": null}
    if registered:
        var ema: float = _state.rows[cid][pid].ema
        result["registered_day"] = _state.rows[cid][pid].get("registered_day", _start)
        var s := spread(ema)
        var signal_value := pressure(market.target, market.qty, POLICIES[_policy])
        result.merge({"target": market.target, "qty": market.qty, "ema": ema, "spread": s,
            "ask": quote(mid, s, true), "bid": quote(mid, s, false), "local_target": base * signal_value.ratio,
            "shortage": signal_value.shortage, "local_target_reference_only": day == result.registered_day}, true)
    return result


func get_history(cid: String, pid: String) -> Dictionary:
    return _state.rows.get(cid, {}).get(pid, {}).get("history", {}).duplicate()


func get_quote(cid: String, pid: String, mid: float, ask: bool) -> float:
    var row: Dictionary = _state.rows.get(cid, {}).get(pid, {})
    return mid if row.is_empty() else quote(mid, spread(row.ema), ask)


static func calculate(base: float, target: float, qty: float, previous: float, ema: float, k: float, category: String) -> Dictionary:
    if not (k == 0.25 or k == 0.75) or not ALPHA.has(category) or not valid_base(base) or not in_range(previous, MIN_RATIO * base, MAX_RATIO * base):
        return {}
    if not in_range(ema, 0.0, 1.0) or not number(target) or not number(qty) or target < 0.0 or qty < 0.0:
        return {}
    var signal_value := pressure(target, qty, k)
    var local_target: float = base * signal_value.ratio
    var mid: float = previous + ALPHA[category] * (local_target - previous)
    var next_ema: float = ema + EMA_ALPHA * (signal_value.shortage - ema)
    var s := spread(next_ema)
    var ask := quote(mid, s, true)
    var bid := quote(mid, s, false)
    if not in_range(mid, MIN_RATIO * base, MAX_RATIO * base) or not number(ask) or not number(bid):
        return {}
    return {"mid": mid, "ema": next_ema, "spread": s, "local_target": local_target, "bid": bid, "ask": ask,
        "shortage": signal_value.shortage}


static func pressure(target: float, qty: float, k: float) -> Dictionary:
    if target == 0.0:
        return {"ratio": 1.0, "shortage": 0.0}
    # For either k, q/T past 4 is already at the lower bound. This guard
    # avoids overflow without raising small targets or multiplying them.
    if qty / 4.0 > target:
        return {"ratio": MIN_RATIO, "shortage": 0.0}
    var gap := 1.0 - qty / target
    return {"ratio": clampf(1.0 + k * gap, MIN_RATIO, MAX_RATIO), "shortage": maxf(0.0, gap)}


static func spread(ema: float) -> float:
    return clampf(BASE_SPREAD + SHORTAGE_SPREAD * ema, MIN_SPREAD, MAX_SPREAD)


static func quote(mid: float, width: float, ask: bool) -> float:
    var side := 0.5 if ask else -0.5
    return maxf(1.0, mid * (1.0 + side * width))


static func number(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value))


static func in_range(value: Variant, lower: float, upper: float) -> bool:
    return number(value) and value >= lower and value <= upper


static func valid_base(value: Variant) -> bool:
    return number(value) and value > 0.0 and is_finite(value * MAX_RATIO)
