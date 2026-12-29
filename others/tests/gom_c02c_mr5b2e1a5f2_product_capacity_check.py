"""Independent checks for the staged T1 fixture only (ten prior open days)."""
import csv
import json
import sys
from collections import Counter
from copy import deepcopy
from pathlib import Path

if not __debug__:
    raise SystemExit("assertions required")


def table(name):
    with (Path("data/economy_v1") / name).open(encoding="utf-8-sig") as stream:
        return list(csv.DictReader(stream))


levels = {r["route_id"]: int(r["level"]) for r in table("mr/infra_road_levels.csv")}
sizes = {r["product_id"]: int(r["carry_size"]) for r in table("products.csv") if r["carry_size"]}
goods = {r["pid"] for r in table("mr/infra_goods_18.csv")}


def check(data):
    s = data["shipment"]
    assert data.get("capacity_mode") == s.get("capacity_mode") == "product"
    assert s.get("day") == data["arrival"].get("day") == 119
    assert s["resume_used"] == {} and not s["blocked_edges"]
    used = Counter()
    money = Counter(data["initial"])
    ids = set()
    for j in s["jobs"]:
        assert j["job_id"] not in ids and j["pid"] in goods
        ids.add(j["job_id"])
        assert j["size"] == sizes[j["pid"]] and j["quantity"] == 1
        used["|".join([j["path"]["edges"][0], j["src"], j["pid"]])] += 16*j["size"]
        assert j["goods"] == j["ask"] and j["reserved_goods"] == 0
        assert j["payment_mode"] == "dispatch" and j["payer"][0] == "city_private"
        money[j["payer"][1]] -= j["ask"] + j["fee"]
        money[j["src"]] += j["ask"]
    ticks = s["origin_ticks"]
    assert used.keys() == ticks.keys() and len(ticks) == s["materialized_keys"]
    for key, cost in used.items():
        add = 8*levels[key.split("|")[0]]
        cap = max(160, 7*add)
        assert all(type(v) is int and v >= 0 for v in ticks[key].values())
        assert ticks[key] == dict(prev=cap, added=add, overflow=add, used=cost, closing=cap-cost)
    for step in ["sent", "end"]:
        if step == "end":
            j, = data["arrival"]["jobs"]
            assert j["job_id"] in ids and j["path"]["days"] == 1
            money[j["src"]] += j["fee"]/2
            money[j["dest"]] += j["fee"]/2
        assert data[step].keys() == money.keys()
        for city, expected in money.items():
            assert abs(data[step][city]-expected) <= 1e-7, (step, city)


def mutate(d, name):
    s = d["shipment"]
    t = s["origin_ticks"]
    a, b = "RT11|RE0010|PR008", "RT11|RE0010|PR083"
    if name == "header":
        del d["capacity_mode"]
    elif name in ("capacity_mode", "day"):
        del s[name]
    elif name == "cross":
        t[a], t[b] = t[b], t[a]
    elif name == "collision":
        t[a] = t.pop(b)
    elif name == "missing":
        del t[a]
    elif name == "initial":
        t[a]["prev"] = 0
    elif name == "fraction":
        t[a]["used"] += 0.1
    elif name in ("recipient", "double"):
        j = d["arrival"]["jobs"][0]
        stage, amount = ("sent", -j["ask"]) if name == "recipient" else ("end", j["ask"])
        d[stage][j["src"]] += amount
        d[stage][j["dest"]] -= amount


if __name__ == "__main__":
    raw = json.loads(Path(sys.argv[1]).read_text())
    check(raw)
    for name in "header capacity_mode day cross collision missing initial fraction recipient double".split():
        altered = deepcopy(raw)
        mutate(altered, name)
        try:
            check(altered)
        except AssertionError:
            print("rejected", name)
        else:
            raise AssertionError(name)
    print("T1 independent PASS", len(raw["shipment"]["jobs"]), len(raw["shipment"]["origin_ticks"]))
