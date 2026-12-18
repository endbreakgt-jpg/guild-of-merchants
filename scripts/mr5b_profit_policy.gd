extends RefCounted

static func direct(jobs: Array,cost: float) -> bool:
    var reward := 0.0
    for job in jobs:
        reward += job.reward
    return reward >= cost


static func quote(mode: String,origin: String,old: Dictionary,limit: float,costs: Array,days: Array,empty: int) -> Dictionary:
    var duration := [days[0],maxi(days[0],empty)+days[1]]
    var pay := [old.first,old.second]
    var result := old.duplicate()
    result.merge({"mode":mode,"duration":duration,"travel":costs.duplicate(),"old":pay.duplicate(),
        "waiting":maxi(0,days[0]-empty),"storage_days":maxi(0,empty-days[0])})
    for i in 2:
        if mode=="floor_v1":
            pay[i] = maxf(pay[i],costs[i]+0.25*duration[i])
        if pay[i]<costs[i]:
            result.ok = false
            result["reason"] = "loss"
            return result
    result.first = pay[0]
    result.second = pay[1]
    result.costs = pay[0]+pay[1]+result.storage
    result.ok = result.goods<=limit and ((origin=="buy" and result.goods+result.costs<=limit)
        or (origin=="sell" and result.goods>result.costs))
    if not result.ok:
        result["reason"] = "floor_margin"
    return result
