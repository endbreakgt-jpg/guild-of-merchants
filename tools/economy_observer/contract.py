"""D-1 record layout and repository geography used by observer schema 1."""
import csv
import hashlib
import json
import math
import re
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IMAGE = ROOT / "ui/back/WorldMap.png"
START, END = 119, 479
SCHEMA = 2
READABLE_SCHEMAS = (1, SCHEMA, 3)
FUNDS = ("public", "private", "treasury", "player")
FLOWS = ("opening closing correction incoming base_output processing_output processing_input "
         "maintenance_used supplement_used current_normal_used current_substitute_used "
         "deferred_normal_used deferred_substitute_used business_used public_used").split()
NOMINAL = "base s i h b p target".split()
CLASSES = ("address u0 u index normal substituted unmet old decay discard_open eligible requested "
           "cap repaid accrued closing discard_close lost_current deferred_normal deferred_substituted").split()
LOTS = "city group tier phase source target fulfillment quantity".split()
TIERS = ("low", "mid", "high")
PHASES = ("current", "deferred")
AGGREGATES = {
    "markets": ["city", "product", "s", "i", "h", "b", "p", "target", "base",
                *FLOWS[3:], "stock", "business_unmet", "public_unmet"],
    "groups": ("city group tier desired normal substitute unmet repaid accrued lost decay discarded deferred").split(),
    "substitutions": LOTS,
    "equipment": "placement mean minimum ending".split(),
}
MAINTENANCE_STATE = "cycle_fulfilled cycle_required cycle_started next_due_day".split()
INDUSTRY = {
    "base": "equipment nominal_outputs outputs rate supplement_fraction",
    "recipes": "desired equipment input_fraction inputs nominal output product_id share_pct",
    "maintenance": "allocated cycle_fulfilled cycle_required cycle_started desired expired fulfillment next_due_day nominal_daily remaining unmet used",
    "supplements": "allocated desired nominal_daily unmet unused used",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def fields(value, expected):
    require(isinstance(value, dict) and value.keys() == set(expected), f"列不一致: {expected}")
    return value


def number(value):
    require(type(value) in (float, int) and math.isfinite(value) and value >= 0, f"不正な数値: {value!r}")
    return value


def integer(value, minimum=0):
    require(type(value) is int and value >= minimum, f"不正な整数: {value!r}")
    return value


def sha(value, lengths=(64,)):
    require(isinstance(value, str) and len(value) in lengths and re.fullmatch("[0-9a-f]+", value),
            f"不正な SHA: {value!r}")
    return value


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def dump(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":"))


def unpack(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), "重複した JSON key")
    return result


def invalid_constant(value):
    raise ValueError(f"非有限値: {value}")


def finite_float(value):
    parsed = float(value)
    if not math.isfinite(parsed):
        invalid_constant(value)
    return parsed


def decode(line):
    return json.loads(line, object_pairs_hook=unpack, parse_constant=invalid_constant, parse_float=finite_float)


def csv_rows(path, columns=None):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        if columns is not None:
            require(reader.fieldnames == columns, f"CSV列または列順不一致: {path.name}")
        yield from reader


def geography(base_sha):
    script = ROOT / "scripts/map_layer.gd"
    scene = ROOT / "scenes/world.tscn"
    code = re.sub(r"#.*", "", script.read_text(encoding="utf-8"))
    map_node = re.search(r'^\[node name="MapLayer"[^\n]+\n([^\[]*)',
                         scene.read_text(encoding="utf-8"), re.M)
    require(map_node and not re.search(r"^(city_positions|route_waypoints_by_id|base_map)\w*\s*=", map_node[1], re.M),
            "world.tscn の MAP override は未対応")

    def dictionary(name):
        return re.search(rf"\b{name}: Dictionary = \{{([^}}]*)\}}", code)[1].strip()

    def pairs(fragment):
        return [[int(x), int(y)] for x, y in re.findall(r"Vector2\(\s*(\d+)\s*,\s*(\d+)\s*\)", fragment)]

    cities = {}
    for line in dictionary("city_positions").splitlines():
        match = re.fullmatch(r'\s*"(RE\d{4})"\s*:\s*(Vector2\([^)]*\)),\s*', line)
        require(match is not None and len(pairs(match[2])) == 1, "未対応の都市座標")
        require(match[1] not in cities, "重複する都市座標")
        cities[match[1]] = pairs(match[2])[0]
    waypoints = {}
    raw = dictionary("route_waypoints_by_id")
    pattern = r'"(RT\d+)"\s*:\s*\[([^\]]*)\]\s*,?'
    for match in re.finditer(pattern, raw):
        require(match[1] not in waypoints and pairs(match[2]), "不正な道路折れ点")
        waypoints[match[1]] = pairs(match[2])
    require(not re.sub(pattern, "", raw).strip(), "未対応の道路折れ点")
    with IMAGE.open("rb") as stream:
        prefix = stream.read(24)
    require(prefix[:8] == b"\x89PNG\r\n\x1a\n" and prefix[12:16] == b"IHDR", "不正な MAP 画像")
    width, height = struct.unpack(">II", prefix[16:24])
    require(len(cities) == 24 and all(0 <= x < width and 0 <= y < height
                                      for x, y in cities.values()), "MAP 都市数または座標範囲不一致")
    return dict(width=width, height=height, positions=cities, waypoints=waypoints, origin="top-left",
                base_sha=base_sha, image_sha256=digest(IMAGE), script_sha256=digest(script),
                scene_sha256=digest(scene))


def catalog(base_sha):
    data = ROOT / "data"
    master = data / "economy_v1"
    cities = {r["city_id"]: dict(r, rank=int(r["rank_candidate"])) for r in csv_rows(master / "cities.csv")}
    products = {}
    for r in csv_rows(master / "products.csv"):
        products[r["product_id"]] = dict(name=r["name"], base=float(r["base_price"]),
                                         size=int(r["carry_size"]) if r["carry_size"] else None,
                                         logistics_class=r["logistics_class"], trade_channel=r["trade_channel"],
                                         initial_flow=r["initial_flow"], decay_review=r["decay_review"], origin=r["origin"])
    routes = [dict(r, days=int(r["days"]), toll=float(r["toll"])) for r in csv_rows(data / "routes.csv")]
    ports = {r["city_id"]: dict(r, port_level=int(r["port_level"]), traffic_base=float(r["traffic_base"]))
             for r in csv_rows(data / "city_ports.csv")}
    warehouses = {r["city_id"]: dict(capacity=int(r["capacity"]), rate=float(r["rate"]))
                  for r in csv_rows(data / "warehouses.csv")}
    groups = {r["group_id"]: r["name"] for r in csv_rows(master / "household/demand_groups.csv")}
    placements = {kind: sorted(f"{r['city_id']}:{r['type_id']}" for r in csv_rows(master / f"{kind}_placements.csv"))
                  for kind in ("base", "processing")}
    geo = geography(base_sha)
    require(cities.keys() == geo["positions"].keys() and len(products) == 93 and len(groups) == 23
            and len(routes) == 30 and len(ports) == 6 and len(warehouses) == 20
            and geo["waypoints"].keys() <= {r["route_id"] for r in routes}, "地理/マスター件数不一致")
    names = ["economy_v1/products.csv", "economy_v1/cities.csv", "economy_v1/household/demand_groups.csv",
             "routes.csv", "city_ports.csv", "warehouses.csv",
             "economy_v1/base_placements.csv", "economy_v1/processing_placements.csv"]
    return dict(cities=cities, products=products, routes=routes, ports=ports, warehouses=warehouses,
                groups=groups, placements=placements, map=geo, master_sources={name: digest(data / name) for name in names})


def market_key(value):
    return value["city"], value["product"]


def pairs(table, geography, products):
    require(isinstance(table, dict) and table.keys() <= geography, "不正な都市 ID")
    for city, records in table.items():
        require(isinstance(records, dict) and records.keys() <= products, "不正な商品 ID")
        for product, row in records.items():
            yield (city, product), row
