extends RefCounted

const LEGACY := "L"
const PORT_OFF := "P"
const HOUSEHOLD := "D"
const DEFERRED := "B"

var city_overrides := {}
var product_overrides := {}
var deferral_rules := {}
var configuration_errors: Array[String] = []

func load_rules(loader: CsvLoader, directory: String, consume_path: String, cities: Dictionary, products: Dictionary) -> void:
    city_overrides.clear()
    product_overrides.clear()
    deferral_rules.clear()
    configuration_errors.clear()
    var city_path := directory + "city_demand.csv"
    for row in loader.load_csv_dicts(city_path):
        var city: String = row.get("city_id","")
        var pid: String = row.get("product_id","")
        var multiplier := str(row.get("demand_mult",""))
        if not cities.has(city) or not products.has(pid) or not _nonnegative(multiplier) or city_overrides.get(city,{}).has(pid):
            configuration_errors.append("都市別需要設定が不正です: %s/%s" % [city,pid])
            continue
        if not city_overrides.has(city):
            city_overrides[city] = {}
        city_overrides[city][pid] = multiplier.to_float()
    for row in loader.load_csv_dicts(consume_path):
        var pid: String = row.get("product_id","")
        var profile := {}
        for field in ["retain","decay","cap_days","repay_daily_ratio"]:
            var raw := str(row.get(field,""))
            if _nonnegative(raw):
                profile[field] = raw.to_float()
        var base := str(row.get("household_base",""))
        if not products.has(pid) or deferral_rules.has(pid) or profile.size() != 4 or profile.retain > 1.0 or profile.decay > 1.0 or (base != "" and not _nonnegative(base)):
            configuration_errors.append("延期需要設定が不正です: " + pid)
            continue
        deferral_rules[pid] = profile
        if base != "":
            product_overrides[pid] = base.to_float()
    for message in configuration_errors:
        push_warning(message)

func _nonnegative(raw: String) -> bool:
    return raw.is_valid_float() and is_finite(raw.to_float()) and raw.to_float() >= 0.0

func daily_average(city: String, pid: String, base: float, rank: float, registered_at_start: bool) -> float:
    var multiplier: float = city_overrides.get(city,{}).get(pid,1.0 if registered_at_start else 0.0)
    return float(product_overrides.get(pid,base)) * rank * multiplier

func household_today(average: float, elasticity: float, mid: float, base_price: float, period: int, day: int) -> float:
    var demand := average
    if elasticity != 0.0:
        demand *= pow(maxf(0.2,mid / maxf(1.0,base_price)),-elasticity)
    if period > 1:
        if day % period != 0:
            return 0.0
        demand *= float(period)
    return demand

func port_amount(traffic: float, level: int, coefficient: float, scale: float) -> float:
    return traffic * float(level) * coefficient * scale

func prepare_deferral(pid: String, old_balance: float, average: float, enabled: bool) -> Dictionary:
    var profile: Dictionary = deferral_rules.get(pid,{})
    var retain: float = profile.get("retain",0.0) if enabled else 0.0
    var cap: float = average * profile.get("cap_days",0.0) if retain > 0.0 else 0.0
    var decay: float = old_balance * profile.get("decay",0.0) if cap > 0 else 0.0
    var available := minf(cap,maxf(0.0,old_balance-decay))
    return {"retain":retain,"cap":cap,"available":available,"decay":decay,
        "discarded":maxf(0.0,old_balance-decay-available),
        "repay_limit":average * profile.get("repay_daily_ratio",0.0)}

func settle_deferral(opening: Dictionary, stock_after_normal: float, unmet: float) -> Dictionary:
    var repaid := minf(stock_after_normal,minf(opening.available,opening.repay_limit))
    var accrued: float = unmet * opening.retain
    var before_cap: float = opening.available - repaid + accrued
    var balance := minf(opening.cap,before_cap)
    return {"repaid":repaid,"accrued":accrued,"balance":balance,"discarded":maxf(0.0,before_cap-balance)}
