extends RefCounted

const FOOD := ["PR003","PR042","PR022","PR008","PR083","PR017"]
static var stream: FileAccess
static var turn := -1

static func log95(tag: String, values: Array):
    if stream == null:
        stream = FileAccess.open(OS.get_cmdline_user_args()[0]+".obs",FileAccess.WRITE)
    stream.store_line(JSON.stringify([turn,tag,values],"",true,true))

static func subset(rows: Dictionary) -> Dictionary:
    var out := {}
    for key in rows:
        if key in FOOD or key.get_slice("/",2) in FOOD:
            out[key] = rows[key]
    return out

static func before95(day, i, actor, traders, book, funds, cities):
    turn = day*10+i
    var cash := {}
    for c in cities:
        cash[c] = cities[c].funds
    for a in traders:
        if a.id==actor:
            var orders := {}
            for key in book.open:
                if key.get_slice("/",2) in FOOD:
                    var v = book.open[key]
                    orders[key] = [v.id,v.open_qty]
            log95("turn",[day,i,actor,a.city,a.enroute,a.cash,a.cap,orders,funds,cash])

static func intake(day, physical, demand):
    turn = day*10-1
    var by_city := {}
    for c in physical:
        by_city[c] = subset(physical[c])
    log95("consume",[day,by_city])

static func plans95(day,c,sim):
    for p in FOOD:
        var pool = sim.pools.get(p,{})
        if not pool.is_empty() and pool.buyers.has("household"):
            log95("calendar",[day,c,p,pool.lead,pool.end,pool.buyers.household.log])

static func forecast95(day,c,p,use,row,market,receipts,prior):
    if p in FOOD and use=="household":
        log95("forecast",[day,c,p,row,market,receipts,prior])

static func issued95(day,book):
    log95("issued",[day,subset(book.open),book.reservations])

static func reports95(data,choice):
    var notes := {}
    for c in data.reports:
        var r = data.reports[c]
        notes[c] = [r.source,r.observed,r.received,subset(r.rows)]
    log95("relay",[data.actors.keys(),notes,choice])

static func try95(key,other,origin,n,why,price):
    if key.get_slice("/",2) in FOOD:
        log95("path",[key,other,origin,n,why,price])

static func substitute95(day,rows):
    var selected := []
    for row in rows:
        if row.group_id=="DG01":
            selected.append(row)
    log95("sub",[day,selected])
