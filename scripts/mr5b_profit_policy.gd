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
        if pay[i]<costs[i]:
            result.ok = false
            result["reason"] = "loss"
            return result
    return result
