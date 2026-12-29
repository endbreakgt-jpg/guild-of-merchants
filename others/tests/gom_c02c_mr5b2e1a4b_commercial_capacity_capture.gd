extends RefCounted

const F = preload("res://scripts/finance_system.gd")
static var stream: FileAccess

static func take(m, focus: String, jobs: Array):
    var w = m.w
    var towns := {}
    if focus != "":
        for city in ["RE0001","RE0014","RE0015","RE0016"]:
            towns[city] = true
    else:
        for j in jobs:
            if j.pid in ["PR024","PR006","PR083"]:
                towns[j.src] = true
                towns[j.dest] = true
    if towns.is_empty():
        return
    if stream == null:
        stream = FileAccess.open(OS.get_cmdline_user_args()[0]+".view", FileAccess.WRITE)
    var public := {}
    var actors := {}
    var free := {}
    var book = m.core._purpose_book.open
    for key in book:
        var o = book[key]
        if not towns.has(o.city):
            continue
        var limit = o.open_qty
        if o.side == "sell":
            limit = w.get_market_external_stock(o.city,o.pid).get("purchase_limit",0)
        public[key] = [o.id,o.open_qty,m.core._regional_offers[key].price,o.issued,
            F.available(w,o.payer),limit,o.payer,w.stock[o.city].has(o.pid)]
    for id in m.npc_intel.keys()+["YOU"]:
        var a = m._actor(id)
        var reports := {}
        if id == focus or (focus == "" and id != "YOU"):
            for c in towns:
                reports[c] = m.npc_intel[id].known(w,a,c)
        if id == "YOU":
            for c in towns:
                reports[c] = m.intel.market(w,c)
        actors[id] = [a.city,a.cash,a.cap,m.used(id),a.enroute,not m.relay.assignment(id).is_empty(),
            m.auto_partner(id),reports,a.cargo,m.dispatch.last_move.get(id),m._turns.has(id)]
    for c in m.relay._depots:
        free[c] = m.relay.capacity(c).free
    var geo := {}
    if w.day == 120 and focus != "" and m._turns.size()==1:
        for id in actors:
            var a = m._actor(id)
            var factors = m.roads.tax_privileges(w.key_items,a.key_items)
            var edges := {}
            for r in w.routes:
                for src in [r.from,r.to]:
                    var dst = r.to
                    if src == r.to:
                        dst = r.from
                    var fare = m.roads.edge_cost(r.route_id,src,1,factors.get(dst,1.0))
                    edges[src+dst] = [fare.travel+fare.toll,fare.tax,m.roads.sale_tax(dst),not m.route(src,dst,1,id).is_empty()]
            geo[id] = edges
    stream.store_line(JSON.stringify([w.day,focus,public,actors,free,geo],"",true,true))
    stream.flush()
