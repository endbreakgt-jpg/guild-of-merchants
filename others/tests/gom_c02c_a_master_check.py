"""Build isolated malformed profiles and independently reconstruct the nine A0 tables."""
import argparse
import csv
import io
import json
from collections import Counter
from pathlib import Path

SOURCE = Path("others/specs/gom_phase4c02c_master_canonical_2026-12-07.txt")
PROFILE = Path("data/economy_v1")
BASE = "1ea58aa48b4f71c560cd3e943042d2513a3fb059"
COUNTS = dict(products=93, cities=24, consumer_profiles=9, base_types=33, base_outputs=47,
              base_placements=84, grain_outputs=44, processing_types=50, recipes=64,
              recipe_inputs=94, processing_placements=75, recipe_shares=97, industry_requirements=96)
INTEGERS = {"carry_size", "legacy_rank", "rank_candidate", "recipe_no", "period_days"}
FLOATS = {"base_price", "population", "staple_dependency", "admin_scale", "low_pct", "mid_pct", "high_pct",
          "qty_per_B", "scale", "suitability", "technology", "base_output", "qty_per_output", "share_pct"}
FLAGS = {"household_candidate", "processing_input", "processing_output", "base_output",
         "business_requirement", "public_or_service_requirement"}


def canonical_tables():
    sections = {}
    current = None
    for line in SOURCE.read_text().splitlines():
        if line.startswith("[") and line.endswith("]"):
            current = sections.setdefault(line[1:-1], [])
        elif line and current is not None:
            current.append(line)
    return {name: list(csv.DictReader(rows)) for name, rows in sections.items()}


def typed(table, row):
    result = {}
    for column, cell in row.items():
        if column in FLAGS and table == "products":
            result[column] = cell == "1"
        elif column in INTEGERS:
            result[column] = int(cell) if cell else None
        elif column in FLOATS:
            result[column] = float(cell) if cell else None
        else:
            result[column] = cell
    return result


def equal(actual, expected):
    if type(expected) is float:
        assert type(actual) in (int, float) and abs(actual - expected) <= 1e-9, (actual, expected)
    elif isinstance(expected, list):
        assert type(actual) is list and len(actual) == len(expected)
        for a, b in zip(actual, expected):
            equal(a, b)
    elif isinstance(expected, dict):
        assert actual.keys() == expected.keys(), (actual.keys(), expected.keys())
        for key in expected:
            equal(actual[key], expected[key])
    else:
        assert type(actual) is type(expected) and actual == expected, (actual, expected)


def compare_snapshot(path):
    snapshot = json.loads(path.read_text())
    assert snapshot.pop("metadata") == dict(profile_id="economy_v1", schema_version=1,
                                             source_design_sha=BASE, source_design_path=SOURCE.as_posix())
    assert {name: len(rows) for name, rows in snapshot.items()} == COUNTS
    tables = canonical_tables()
    split_tables = {
        "base_types": ("outputs_per_B", "base_outputs", ["type_id"], "qty_per_B"),
        "base_placements": ("grain_output_override_per_B", "grain_outputs", ["city_id", "type_id"], "qty_per_B"),
        "recipes": ("inputs_per_output", "recipe_inputs", ["type_id", "recipe_no"], "qty_per_output"),
        "processing_placements": ("recipe_share_pct", "recipe_shares", ["city_id", "type_id"], "share_pct"),
    }
    rebuilt = {name: list(rows.values()) for name, rows in snapshot.items()}
    checked = 0
    for parent, (field, child, keys, qty) in split_tables.items():
        expected_rows = tables[parent]
        expected_child_order = []
        for row, source in zip(rebuilt[parent], expected_rows, strict=True):
            children = [r for r in rebuilt[child] if all(r[k] == typed(parent, source)[k] for k in keys)]
            expected_child_order.extend(children)
            if child == "recipe_shares":
                assert [child_row["recipe_no"] for child_row in children] == list(range(1, len(children) + 1))
                values = [float(value) for value in source[field].split("/")]
                equal([child_row[qty] for child_row in children], values)
            else:
                pairs = [p.split(":") for p in source[field].split(";")] if source[field] else []
                equal([[child_row["product_id"], child_row[qty]] for child_row in children],
                      [[product, float(value) if value else None] for product, value in pairs])
            assert all(set(r) == set(keys) | {qty, "recipe_no" if child == "recipe_shares" else "product_id"} for r in children)
            checked += sum(len(r) for r in children)
            source.pop(field)
        assert expected_child_order == rebuilt.pop(child)
    for name, actual in rebuilt.items():
        equal(actual, [typed(name, row) for row in tables[name]])
        checked += sum(len(row) for row in actual)
    assert Counter(r["status"] for r in rebuilt["base_types"]) == {"active": 23, "held": 1, "dormant": 9}
    assert Counter(r["status"] for r in rebuilt["processing_types"]) == {"active": 39, "dormant": 11}
    assert sum(r["type_id"] == "B_GRAIN" for r in rebuilt["base_placements"]) == 11
    with (PROFILE.parent / "products.csv").open() as f:
        legacy = list(csv.DictReader(f))
    legacy = {r["product_id"]: r for r in legacy}
    for row in tables["legacy_products"]:
        assert legacy[row["product_id"]] == row
        assert snapshot["products"][row["product_id"]]["name"] == row["name"]
    assert (legacy["PR001"]["base_price"], legacy["PR001"]["carry_size"]) == ("12", "2")
    assert snapshot["products"]["PR036"]["name"] == "鉄塊" and snapshot["products"]["PR036"]["base_price"] == 42
    assert snapshot["products"]["PR068"]["name"] == "宝石" and snapshot["products"]["PR081"]["carry_size"] is None
    print(f"A-02/A-03: {sum(COUNTS.values())} rows, {checked} fields compared to nine A0 tables")


def make_fixtures(directory):
    manifest = []
    pristine = {p.name: p.read_bytes() for p in PROFILE.iterdir() if p.suffix in {".csv", ".json"}}

    def fixture(name, replacements, ok=False, error=None):
        path = (directory / name).resolve()
        path.mkdir()
        for file, contents in (pristine | replacements).items():
            if contents is not None:
                (path / file).write_bytes(contents)
        manifest.append(dict(name=name, path=str(path), ok=ok, file=error or next(iter(replacements))))

    def edit(name, table, key, column=None, value=None, error=None):
        file = table + ".csv"
        data = list(csv.reader(pristine[file].decode().splitlines()))
        index = next(i for i, row in enumerate(data[1:], 1) if tuple(row[:len(key)]) == key)
        if column == "duplicate":
            data.append(data[index])
        elif column is None:
            data.pop(index)
        else:
            data[index][data[0].index(column)] = value
        out = io.StringIO()
        csv.writer(out, lineterminator="\n").writerows(data)
        fixture(name, {file: out.getvalue().encode()}, error=error)

    fixture("A05-missing-metadata", {"metadata.json": None})
    fixture("A05-missing-csv", {"products.csv": None})
    fixture("A05-empty", {"products.csv": b""})
    fixture("A05-bad-json", {"metadata.json": b'{"profile_id": "economy_v1",}'})
    metadata = pristine["metadata.json"]
    fixture("A05-bad-profile", {"metadata.json": metadata.replace(b"economy_v1", b"unknown", 1)})
    fixture("A05-bad-schema", {"metadata.json": metadata.replace(b": 1,", b": 2,", 1)})
    fixture("A05-leading-zero-schema", {"metadata.json": metadata.replace(b": 1,", b": 01,", 1)})
    fixture("A05-duplicate-metadata-key", {"metadata.json": metadata.replace(b"{", b'{"schema_version": 1,', 1)})
    products = pristine["products.csv"]
    for name, before, after in [
        ("duplicate-header", b"name,base_price", b"name,name"),
        ("missing-header", b"name,base_price", b"base_price"),
        ("extra-header", b"name,base_price", b"name,extra,base_price"),
        ("swapped-header", b"name,base_price", b"base_price,name"),
        ("missing-cell", b",10,8,", b",8,"),
        ("extra-cell", b",10,8,", b",10,8,0,"),
        ("empty-name", "丸太".encode(), b""),
        ("mid-bom", b"PR002,", b"\xef\xbb\xbfPR002,"),
        ("quote", b"PR002,", b'PR002,"'),
        ("space-id", b"PR002,", b"PR002 ,"),
    ]:
        assert before in products
        fixture("A05-" + name, {"products.csv": products.replace(before, after, 1)})

    for name, table, key, column, value in [
        *[(f"price-{token}", "products", ("PR001",), "base_price", token)
          for token in ["NaN", "Inf", "1e9999", "12x", "0", "-1", " 1"]],
        *[(f"capacity-{i}", "products", ("PR001",), "carry_size", token)
          for i, token in enumerate(["0", "1.2", "", "1e1", "9223372036854775808"])],
        ("horse-capacity", "products", ("PR081",), "carry_size", "1"),
        ("horse-channel", "products", ("PR081",), "trade_channel", "G"),
        ("unknown-enum", "products", ("PR001",), "origin", "X"),
        ("invalid-flag", "products", ("PR001",), "processing_input", "2"),
        ("fractional-period", "industry_requirements", ("B_GRAIN",), "period_days", "30.5"),
        ("fractional-recipe-no", "recipes", ("MILL", "1"), "recipe_no", "1.5"),
        ("dependency", "cities", ("RE0001",), "staple_dependency", "1.001"),
        ("rank", "cities", ("RE0001",), "legacy_rank", "11"),
        ("rank-min", "cities", ("RE0001",), "rank_candidate", "0"),
        ("tier-total", "consumer_profiles", ("rural",), "low_pct", "84"),
        ("tier-boundary", "consumer_profiles", ("rural",), "low_pct", "-1"),
        ("base-category", "base_types", ("B_GRAIN",), "category", "FOOD"),
    ]:
        edit("A06-" + name, table, key, column, value)

    for name, table, key, column, value, error in [
        ("duplicate-product", "products", ("PR001",), "duplicate", None, None),
        ("unknown-product", "recipes", ("MILL", "1"), "output_pid", "PR999", None),
        ("unknown-city", "base_placements", ("RE0001", "B_GRAIN"), "city_id", "RE9999", None),
        ("unknown-type", "base_placements", ("RE0001", "B_GRAIN"), "type_id", "B_UNKNOWN", None),
        ("unknown-profile", "cities", ("RE0001",), "consumer_profile", "unknown", None),
        ("unknown-recipe", "recipe_shares", ("RE0004", "SOAP", "2"), "recipe_no", "3", None),
        ("type-collision", "processing_types", ("MILL",), "type_id", "B_GRAIN", None),
        ("missing-input", "recipe_inputs", ("MILL", "1"), None, None, "recipes.csv"),
        ("missing-grain", "grain_outputs", ("RE0001", "B_GRAIN", "PR003"), None, None, "base_placements.csv"),
        ("extra-grain", "grain_outputs", ("RE0001", "B_GRAIN", "PR003"), "product_id", "PR001", None),
        ("duplicate-grain", "grain_outputs", ("RE0001", "B_GRAIN", "PR003"), "duplicate", None, None),
        ("grain-sum", "grain_outputs", ("RE0001", "B_GRAIN", "PR003"), "qty_per_B", "0", "base_placements.csv"),
        ("non-grain-override", "grain_outputs", ("RE0001", "B_GRAIN", "PR003"), "type_id", "B_VEG", None),
        ("held-placement", "base_placements", ("RE0001", "B_GRAIN"), "type_id", "B_HORSE", None),
        ("dormant-placement", "base_placements", ("RE0001", "B_GRAIN"), "type_id", "B_GEM", None),
        ("horse-output", "base_outputs", ("B_FOREST",), "product_id", "PR081", None),
        ("unlisted-output", "base_outputs", ("B_FOREST",), "product_id", "PR066", None),
        ("horse-recipe-input", "recipe_inputs", ("MILL", "1"), "product_id", "PR081", "recipe_shares.csv"),
        ("unlisted-recipe-output", "recipes", ("SOAP", "1"), "output_pid", "PR066", "recipe_shares.csv"),
        ("missing-share", "recipe_shares", ("RE0004", "SOAP", "2"), None, None, "processing_placements.csv"),
        ("duplicate-share", "recipe_shares", ("RE0004", "SOAP", "2"), "duplicate", None, None),
        ("share-sum", "recipe_shares", ("RE0004", "SOAP", "1"), "share_pct", "99", "processing_placements.csv"),
        ("share-negative", "recipe_shares", ("RE0004", "SOAP", "2"), "share_pct", "-1", None),
        ("requirement-kind", "industry_requirements", ("B_GRAIN",), "kind", "extra", None),
        ("requirement-horse", "industry_requirements", ("B_GRAIN",), "product_id", "PR081", None),
    ]:
        edit("A07-" + name, table, key, column, value, error)
    fixture("A07-recipe-gap", {
        "recipes.csv": pristine["recipes.csv"].replace(b"MILL,2,", b"MILL,3,"),
        "recipe_inputs.csv": pristine["recipe_inputs.csv"].replace(b"MILL,2,", b"MILL,3,"),
        "recipe_shares.csv": pristine["recipe_shares.csv"].replace(b",MILL,2,", b",MILL,3,"),
    })
    fixture("A08-valid-extension", {
        "products.csv": b"\xef\xbb\xbf" + (products +
            "PR094,追加商品,11,1,G,G,F,-,F,0,0,0,0,0,0\n".encode()).replace(b"\n", b"\r\n"),
        "base_types.csv": pristine["base_types.csv"] + "B_EXTRA,追加産業,AGRICULTURE,dormant\n".encode(),
        "base_outputs.csv": pristine["base_outputs.csv"] + b"B_EXTRA,PR094,\n",
    }, ok=True)
    (directory / "fixtures.json").write_text(json.dumps(manifest, ensure_ascii=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixtures", type=Path)
    parser.add_argument("--snapshot", type=Path)
    args = parser.parse_args()
    if args.fixtures:
        args.fixtures.mkdir()
        make_fixtures(args.fixtures)
    if args.snapshot:
        compare_snapshot(args.snapshot)
