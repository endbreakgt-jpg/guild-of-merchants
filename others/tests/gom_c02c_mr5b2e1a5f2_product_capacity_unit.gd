extends "res://others/tests/gom_c02c_mr5b2e1a5f1_road_level_unit.gd"

const A := "PR083"
const B := "PR008"
const SRC := "RE0010"
const EDGE := "RT11"
const R := {EDGE: {"rank2":8}, "RT10":{"rank2":8}}
const FLAG := "--mr5b2e1a5f2=product"


func option(pid: String, id: int) -> Dictionary:
    var size := 4
    if pid == B:
        size = 5
    return {"pid":pid, "size":size, "src":SRC, "path":{"edges":[EDGE],"days":1},
        "ask":1.0,"fee":1.0,"bid":3.0,"score":1,"need":1,"payer":"shared",
        "buy_id":id,"sell_id":pid,"buy":str(id),"sell":pid,"dest":str(id),"purpose":str(id)}


func cycle(product: bool, ids: Array) -> Dictionary:
    var ledger := Plan.new_origin_ledger(product)
    var history := {}
    for pid in ids:
        history[pid] = []
    for day in range(1,11):
        ledger = Plan.charge_origin(ledger,R,[],4,day)
        var options := []
        for pid in ids:
            options.append(option(pid,options.size()+1))
        var cap := Plan.origin_capacity_map(ledger,options)
        var picked := Plan.allocate(options,cap,{"1":1,"2":1,A:1,B:1},{"shared":10},16,true,product)
        for v in picked:
            assert(v.quantity == 1 and Plan.consume_origin(ledger,EDGE,SRC,16*v.size,v.pid))
        for pid in ids:
            history[pid].append(Plan.settle_origin(ledger,EDGE,SRC,pid))
        if day == 1:
            assert(ledger.keys.is_empty())
    return history


func allocation() -> void:
    var both := cycle(true,[A,B])
    assert(both[A] == [32,0,32,0,32,0,32,0,32,0])
    assert(both[B] == [32,64,16,48,0,32,64,16,48,0])
    assert(cycle(true,[A])[A] == both[A] and cycle(true,[B])[B] == both[B])
    assert(cycle(false,[A,B]) == {A:both[A], B:both[A]})
    var k := "RT11|RE0010|PR083"
    var cash := {"shared":2}
    var orders := Plan.allocate([option(A,1),option(B,2)],{k:64,"RT11|RE0010|PR008":80},
        {"1":1,"2":1,A:1,B:1},cash,16,true,true)
    assert(orders.size()==1 and cash.shared==0)
    for n in [1,3]:
        orders = Plan.allocate([option(A,1),option(A,2)],{k:64*n},{"1":4,"2":4,A:8},{"shared":30},16,true,true)
        assert(orders.size()==mini(n,2) and orders[0].quantity==maxi(1,n-1))
        if n==3:
            assert(orders[1].quantity==1)


func transit() -> void:
    var b := Infra.new()
    b.product_mode = true
    b.origin_mode = true
    b.daily_factor = 4
    b.preserve = true
    b.unit_ticks = 16
    b.source_ids = {SRC:true}
    b.goods_filter = {A:4,B:5,"PR073":10}
    var l := Plan.new_origin_ledger(true)
    var k := "RT11|RE0010|PR073"
    for day in range(1,21):
        l = Plan.charge_origin(l,R,[],4,day)
    assert(l.keys.is_empty())
    var next := Plan.charge_origin(l,R,[],4,21)
    assert(Plan.consume_origin(next,EDGE,SRC,160,"PR073"))
    var ticks := b._build_origin_ticks(l,next,R,{k:160})
    assert(ticks[k]=={"prev":224,"added":32,"overflow":32,"used":160,"closing":64})
    assert(Plan.charge_origin(next,R,[],4,21)==next)
    var frozen := Plan.charge_origin(next,R,[EDGE],4,22)
    assert(not Plan.consume_origin(frozen,EDGE,SRC,64,A))
    assert(Plan.settle_origin(frozen,EDGE,SRC,"PR073")==64)
    assert(Plan.settle_origin(Plan.charge_origin(frozen,R,[],4,23),EDGE,SRC,"PR073")==96)
    for bad in ["","RT11|RE0010","RT11||PR073",k+"|","RT11|RE0010|X","X|RE0010|PR073","RT11|X|PR073"]:
        var invalid := next.duplicate(true)
        invalid.keys[bad] = invalid.keys[k]
        assert(b._build_origin_ticks(l,invalid,R,{k:160}).has("_invalid"))
    assert(b._build_origin_ticks(next,l,R,{}).has("_invalid"))
    assert(Plan.split_key(k,false).is_empty())
    assert(Plan.origin_key(EDGE,SRC,"X|Y",true)=="")
    for wait in [6,7,8]:
        var small := Plan.charge_origin(Plan.charge_origin(Plan.new_origin_ledger(true),R,[],4,1),R,[],4,2)
        var j := {"job_id":1,"contract":1,"src":SRC,"pid":"PR073","size":10,"state":"waiting",
            "wait_since":20-wait,"index":1,"elapsed":1,"path":{"edges":["RT10",EDGE],"lengths":[1,1],"days":2}}
        var other := j.duplicate(true)
        other.merge({"pid":A,"size":4,"job_id":2,"contract":2},true)
        var ev := {"day":20,"resumed":[],"delayed":{},"origin_used":{},"origin_ledger":small}
        var held := b.resume_waiting({"1":j,"2":other},ev)
        assert(held.has(k)==(wait>=7) and held.size()==int(wait>=7))
        assert(ev.resumed==[2] and ev.origin_used=={"RT11|RE0010|PR083":64})
        assert(not Plan.consume_origin(small,EDGE,SRC,64,A))
        assert(Plan.settle_origin(small,EDGE,SRC,"PR084")==64)
        assert(Plan.settle_origin(small,EDGE,"RE0011",A)==64 and Plan.settle_origin(small,"RT10",SRC,A)==64)
        var full := l.duplicate(true)
        other.state = "waiting"
        ev.origin_ledger = full
        b.resume_waiting({"2":other},ev)
        assert(Plan.consume_origin(full,EDGE,SRC,128,A) and Plan.settle_origin(full,EDGE,SRC,A)==32)


func faults() -> void:
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    var m = scene.market
    var b = m.background
    var product := OS.get_cmdline_user_args().has(FLAG)
    assert(b.product_mode==product and b.goods_filter.size()==18 and b.roads.size()==30)
    for day in range(109,119):
        b.origin_ledger = Plan.charge_origin(b.origin_ledger,b.roads,[],4,day)
    var trace := {"capacity_mode":"product","initial":m.w._market_trial_funds().private.duplicate()}
    for delivery in [false,true]:
        assert(m.valid_funds(m.w._market_trial_funds()))
        for unit in b.cargo.values():
            assert(b._valid_unit(unit,m.w.day))
        var before := snapshot_state(m)
        for f in ["finance","receipt","forecast","goods"]:
            assert(not b.process(m,delivery,f) and before==snapshot_state(m))
        assert(b.process(m,delivery))
        assert(not b.process(m,delivery))
        if not delivery:
            assert(not b.cargo.is_empty())
            if product:
                assert(b.shipment.capacity_mode=="product" and b._valid_product_ledger())
                var original = b.origin_ledger
                b.origin_ledger = original.duplicate(true)
                b.origin_ledger.keys.erase(original.keys.keys()[0])
                assert(not b._valid_product_ledger())
                b.origin_ledger = original
            else:
                assert(not b.shipment.has("capacity_mode") and not b.shipment.has("resume_used"))
                for k in b.shipment.origin_ticks:
                    assert(k.split("|").size()==2)
            trace["shipment"] = b.shipment.duplicate(true)
            trace["sent"] = m.w._market_trial_funds().private.duplicate()
            for job in b.cargo.values():
                for field in ["size","sell","buy","pid"]:
                    var broken = job.duplicate(true)
                    broken[field] = 0
                    if field!="size":
                        broken[field] = "bad"
                    assert(not b._valid_origin_pending({"1":broken}) or not b._valid_unit(broken,m.w.day))
                break
            # Stage one arrival (direct for F2) at the fixture date without advancing the economy.
            b.last_day -= 1
            for unit in b.cargo.values():
                unit.departure_day -= 1
            for key in b.cargo:
                var j = b.cargo[key]
                if j.path.edges.size()==1 or not product:
                    j.entered = m.w.day-j.path.lengths[0]
                    j.departure_day = j.entered
                    j.edge_eta = m.w.day
                    j.eta = j.entered+j.path.days
                    m.core._purpose_book.reservations[key].eta = j.eta
                    break
    assert(b.arrival.edges.size()==1)
    if product:
        assert(b.arrival.jobs.size()==1)
    trace["arrival"] = b.arrival
    trace["end"] = m.w._market_trial_funds().private
    if product:
        var file := FileAccess.open(OS.get_environment("XDG_DATA_HOME")+"/trace.json",FileAccess.WRITE)
        file.store_line(JSON.stringify(trace,"",true,true))
        file.close()
    assert(not m.w.save_to_slot(1) and m.w.get_slot_summary(1).status=="unsupported")
    scene.free()


func snapshot_state(m) -> PackedByteArray:
    var b = m.background
    return var_to_bytes([m.w.stock,m.w.price,m.w._market_trial_funds(),m.core._purpose_book,
        m.core._purpose.rows,m.core._regional_offers,b.cargo,b.origin_ledger,b.ages,b.shipment,b.arrival,b.last_day,m.serial])


func run() -> void:
    if not OS.get_cmdline_user_args().has(FLAG):
        faults()
        print("legacy PASS")
        quit()
        return
    _test_t1a_flags_and_csv()
    _test_t1b_and_t1c_synthetic(_load_products_from_csv())
    for bad in [["--mr5b2e1a5f2"],["--mr5b2e1a5f2="],[FLAG+"x"],[FLAG,FLAG]]:
        assert(Config.capacity_mode(PackedStringArray(bad),"road10")=="invalid")
    assert(Config.capacity_mode([FLAG],"city_rank")=="invalid")
    assert(Config.capacity_mode([],"road10")=="origin")
    allocation()
    transit()
    faults()
    print("F2 UNIT PASS")
    quit()
