extends SceneTree

const Master = preload("res://scripts/economy_master.gd")
const Household = preload("res://scripts/household_demand_system.gd")
const PROFILE := "res://data/economy_v1/household/"
const CLOTH := "RE0001:DG12:mid"


func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 1)
    var master := Master.new()
    assert(master.load_profile().ok)
    var system := configured(master)
    prices(system)
    substitutions(system)
    half_stock(configured(master))
    fixtures(master, args[0])
    deferrals(master, args[0].path_join("case-defer"))
    print("Household T1 cases complete")
    quit()


func configured(master: Master, path: String = PROFILE) -> Household:
    var system := Household.new()
    var result := system.configure(master, path, 120)
    assert(result.ok, str(result))
    return system


func near(a: float, b: float) -> void:
    assert(absf(a - b) <= 1e-9, "%s != %s" % [a, b])


func prices(system: Household) -> void:
    var baseline := system.get_price_projection()
    assert(baseline.ok and baseline.quantities == system.get_nominal_projection())
    var adjusted := system.get_price_projection({"RE0001": {"PR003": 16.0, "PR076": 130.0, "PR032": 0.001, "PR063": 10000.0}})
    assert(adjusted.ok)
    var staple: Dictionary = adjusted.classes["RE0001:DG01"].mid
    near(staple.u0, staple.u)
    assert(staple.shares.PR003 < staple.baseline_shares.PR003)
    var wine: Dictionary = adjusted.classes["RE0001:DG10"].mid
    near(wine.shares.PR032, wine.baseline_shares.PR032)
    near(adjusted.classes["RE0001:DG18"].mid.u / baseline.classes["RE0001:DG18"].mid.u, pow(2.0, -0.3))
    near(adjusted.classes["RE0001:DG23"].mid.u / baseline.classes["RE0001:DG23"].mid.u, 0.25)
    var cheap := system.get_price_projection({"RE0001": {"PR063": 0.001}})
    near(cheap.classes["RE0001:DG23"].mid.u / baseline.classes["RE0001:DG23"].mid.u, 1.25)
    near(system.get_substitution_info("DG01", "RE0001", "mid").regional_shares.PR003, 35.0)
    near(system.get_substitution_info("DG02", "RE0003").regional_shares.PR023, 40.0)
    near(system.get_substitution_info("DG10", "RE0024").regional_shares.PR015, 43.0)
    assert(system.get_substitution_info("DG10").eligible_targets.PR007.has("PR015"))
    assert(not system.get_substitution_info("DG10").eligible_targets.PR007.has("PR032"))
    assert(system.get_substitution_info("DG10").eligible_targets.PR032.has("PR007"))
    assert(system.get_substitution_info("DG12").eligible_targets.PR035.has("PR087"))
    assert(system.get_substitution_info("DG17").eligible_targets.PR090.is_empty())
    assert(system.get_substitution_info("DG04").eligible_targets.PR043.is_empty())
    assert(system.get_substitution_info("unknown").is_empty())
    print("A-02/A-03 price clamps, tier shares and regional rules OK")


func substitutions(system: Household) -> void:
    var nominal := system.get_nominal_projection()
    var stock := nominal.duplicate(true)
    stock.RE0001.PR003 = 0.0
    stock.RE0001.PR042 += 0.01
    stock.RE0001.PR017 += 1.0
    stock.RE0002.PR040 = 0.0
    stock.RE0002.PR059 += 1.0
    stock.RE0003.PR047 = 0.0
    stock.RE0003.PR011 += 1.0
    stock.RE0004.PR023 = 0.0
    stock.RE0004.PR024 += 1.0
    stock.RE0005.PR030 = 0.0
    stock.RE0005.PR021 += 1.0
    stock.RE0006.PR007 = 0.0
    stock.RE0006.PR032 += 1.0
    stock.RE0007.PR032 = 0.0
    stock.RE0007.PR007 += 1.0
    stock.RE0008.PR035 = 0.0
    stock.RE0008.PR087 += 1.0
    stock.RE0001.PR001 = 12.0
    var unchanged := stock.duplicate(true)
    var result := system.step_day(120, stock)
    assert(result.ok, str(result))
    assert(stock == unchanged and not system.snapshot().has("stock"))
    near(result.closing_stock.RE0001.PR001, 12.0)
    near(result.flows.RE0001.PR042.current_substitute_used, 0.01)
    near(result.flows.RE0001.PR017.current_substitute_used * 1.5 + 0.01, nominal.RE0001.PR003)
    near(result.flows.RE0002.PR059.current_substitute_used, nominal.RE0002.PR040)
    near(result.flows.RE0003.PR011.current_substitute_used, nominal.RE0003.PR047 * 0.6)
    near(result.flows.RE0004.PR024.current_substitute_used, nominal.RE0004.PR023 * 0.8)
    near(result.flows.RE0005.PR021.current_substitute_used, nominal.RE0005.PR030 * 0.5)
    near(result.flows.RE0006.PR032.current_substitute_used, 0.0)
    near(result.flows.RE0007.PR007.current_substitute_used, nominal.RE0007.PR032 * 0.6)
    near(result.flows.RE0008.PR087.current_substitute_used, nominal.RE0008.PR035 * 0.6)
    var three_tiers := {}
    for lot in result.substitutions:
        if lot.city_id == "RE0001" and lot.source == "PR003" and lot.target == "PR042":
            three_tiers[lot["class"]] = lot.fulfillment
        if lot.target == "PR017":
            near(lot.fulfillment, lot.quantity * 1.5)
    var shares: Dictionary = system.get_price_projection().classes["RE0001:DG01"]
    for tier in three_tiers:
        near(three_tiers[tier], 0.01 * shares[tier].quantities.PR003 / nominal.RE0001.PR003)
    assert(three_tiers.size() == 3)
    for city in nominal:
        for pid in nominal[city]:
            if not [city, pid] in [["RE0001", "PR003"], ["RE0002", "PR040"], ["RE0003", "PR047"], ["RE0004", "PR023"],
                ["RE0005", "PR030"], ["RE0006", "PR007"], ["RE0007", "PR032"], ["RE0008", "PR035"]]:
                near(result.flows[city][pid].current_normal_used, nominal[city][pid])
    print("A-04/A-05 normal priority, conversion, caps, quality direction and redistribution OK")


func half_stock(system: Household) -> void:
    var nominal := system.get_nominal_projection()
    var stock := nominal.duplicate(true)
    for city in stock:
        for pid in stock[city]:
            stock[city][pid] *= 0.5
    var result := system.step_day(120, stock)
    assert(result.ok and result.substitutions.is_empty(), str(result.get("error", "")))
    for city in stock:
        for pid in stock[city]:
            near(result.flows[city][pid].current_normal_used, stock[city][pid])
    result.desired_quantities["RE0001"].PR003 = 1e12
    near(system.get_nominal_projection()["RE0001"].PR003, nominal["RE0001"].PR003)
    print("A-04 half-stock proportional to each class and defensive copies OK")


func fixtures(master: Master, root: String) -> void:
    var system := configured(master)
    var before := system.snapshot()
    var manifest: Array = JSON.parse_string(FileAccess.get_file_as_string(root.path_join("fixtures.json")))
    for fixture in manifest:
        var result := system.configure(master, fixture.path, 120)
        assert(result.ok == fixture.ok, "%s: %s" % [fixture.name, result])
        if not fixture.ok:
            assert(result.errors[0].file == fixture.file, "%s: %s" % [fixture.name, result.errors])
            assert(system.snapshot() == before, fixture.name)
        elif fixture.name == "reversed" or fixture.name == "utf8-crlf":
            assert(system.snapshot() == before)
        elif fixture.name == "extended":
            assert(system.get_substitution_info("DG24").products.has("PR001"))
        assert(system.configure(master, PROFILE, 120).ok)
    assert(not system.configure(Master.new(), PROFILE, 120).ok and system.snapshot() == before)
    var reversed := configured(master, root.path_join("reversed"))
    var stock := {"RE0001": {"PR017": 10.0, "PR042": 0.2}, "RE0002": {"PR059": 1.0}}
    for broken in [
        {"RE9999": {}}, {"RE0001": []}, {"RE0001": {"PR999": 0}}, {"RE0001": {"PR081": 0}},
        {"RE0001": {"PR090": 0}}, {"RE0001": {"PR001": NAN}}, {"RE0001": {"PR001": INF}},
        {"RE0001": {"PR001": -1}}, {"RE0001": {"PR001": "1"}}
    ]:
        assert(not system.step_day(120, broken).ok and system.snapshot() == before)
    for broken_price in [0.0, -1.0, "4", INF, NAN]:
        assert(not system.step_day(120, stock, {"RE0001": {"PR003": broken_price}}).ok and system.snapshot() == before)
    for day in [119, 121, 120.4, "120"]:
        assert(not system.step_day(day, stock).ok and system.snapshot() == before)
    assert(not system.step_day(120, {"RE0001": {"PR001": 1e308}, "RE0002": {"PR001": 1e308}}).ok)
    assert(system.snapshot() == before)
    assert(system.step_day(120, stock) == reversed.step_day(120, {"RE0002": {"PR059": 1.0}, "RE0001": {"PR042": 0.2, "PR017": 10.0}}))
    assert(system.snapshot() == reversed.snapshot())
    before = system.snapshot()
    assert(not system.restore(master, root.path_join("no-substitute"), before).ok and system.snapshot() == before)
    for field in ["schema_version", "policy_id", "catalog_fingerprint", "last_day", "stock", "deferred"]:
        var bad := before.duplicate(true)
        bad[field] = 1.25
        assert(not system.restore(master, PROFILE, bad).ok and system.snapshot() == before, field)
    for key in ["RE0001:DG99:mid", "RE0001:DG01:mid", "RE0001:DG12:mid"]:
        var bad := before.duplicate(true)
        bad.deferred[key] = 1e30
        assert(not system.restore(master, PROFILE, bad).ok and system.snapshot() == before, key)
    var info := system.get_substitution_info("DG01")
    info.products.PR003.fulfillment_per_unit = 999.0
    near(system.get_substitution_info("DG01").products.PR003.fulfillment_per_unit, 1.0)
    assert(master.load_profile().ok and system.snapshot() == before)
    print("A-07/A-08 strict data, overflow, rollback, stable ordering and independent state OK")


func deferrals(master: Master, path: String) -> void:
    var system := configured(master, path)
    var first := system.step_day(120, {})
    assert(first.ok, str(first))
    near(first.classes["RE0001:DG12"].mid.price.u, 1.0)
    near(system.snapshot().deferred[CLOTH], 0.8)
    var restored := configured(master, path)
    assert(restored.restore(master, path, JSON.parse_string(JSON.stringify(system.snapshot(), "", true, true))).ok)
    var supply := {"RE0001": {"PR028": 0.75, "PR027": 0.75}}
    var resumed := restored.step_day(121, supply)
    var second := system.step_day(121, supply)
    assert(second.ok and resumed.ok)
    near(second.classes["RE0001:DG12"].mid.deferred.decay, 0.008)
    near(second.classes["RE0001:DG12"].mid.deferred.repaid, 0.5)
    near(system.snapshot().deferred[CLOTH], 0.292)
    near(restored.snapshot().deferred[CLOTH], 0.292)

    system = configured(master, path)
    assert(system.step_day(120, {}).ok)
    var partial := system.step_day(121, {"RE0001": {"PR028": 0.5, "PR027": 1.0}})
    near(partial.classes["RE0001:DG12"].mid.deferred.repaid, 0.4)
    near(partial.classes["RE0001:DG12"].mid.deferred.consumption.substituted, 0.15)
    near(partial.classes["RE0001:DG12"].mid.deferred.accrued, 0.0)
    near(system.snapshot().deferred[CLOTH], 0.392)
    var capped := system.snapshot()
    capped.deferred[CLOTH] = 30.0
    assert(system.restore(master, path, capped).ok)
    var day := system.step_day(122, {})
    near(day.classes["RE0001:DG12"].mid.deferred.discard_close, 0.5)
    near(day.classes["RE0001:DG12"].mid.deferred.lost_current, 0.2)
    near(system.snapshot().deferred[CLOTH], 30.0)
    var expensive := system.step_day(123, {}, {"RE0001": {"PR027": 80.0, "PR028": 70.0}})
    var row: Dictionary = expensive.classes["RE0001:DG12"].mid
    near(row.deferred.cap, 30.0)
    near(row.deferred.requested, pow(2.0, -0.3) * 0.5)
    near(row.deferred.accrued, pow(2.0, -0.3) * 0.8)
    print("A-06 postponed example, repayment substitution, cap and no double accrual OK")
