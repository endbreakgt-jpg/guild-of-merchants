"""Build isolated valid and invalid household profiles."""
import argparse
import csv
import io
import json
from pathlib import Path

SOURCE = Path("data/economy_v1/household")


def make(root):
    root.mkdir()
    files = {p.name: p.read_bytes() for p in SOURCE.iterdir() if p.suffix in (".csv", ".json")}
    manifest = []

    def fixture(name, replacements, ok=False, invalid_file=None):
        dest = root / name
        dest.mkdir()
        for file, contents in (files | replacements).items():
            if contents is not None:
                (dest / file).write_bytes(contents)
        manifest.append(dict(name=name, path=str(dest.resolve()), ok=ok, file=invalid_file or next(iter(replacements))))

    def rewrite(table, callback):
        raw = files[table].decode()
        rows = list(csv.reader(raw.splitlines()))
        callback(rows)
        buffer = io.StringIO()
        csv.writer(buffer, lineterminator="\n").writerows(rows)
        return buffer.getvalue().encode()

    def cell(name, table, index, column, value, invalid_file=None):
        def change(rows):
            rows[index][rows[0].index(column)] = value
        fixture(name, {table: rewrite(table, change)}, invalid_file=invalid_file)

    fixture("no-substitute", {"household_policy.csv": rewrite("household_policy.csv",
            lambda rows: [row.__setitem__(1, "0") for row in rows[1:]])}, True)
    fixture("reversed", {name: rewrite(name, lambda rows: rows.__setitem__(slice(1, None), rows[:0:-1]))
                        for name in files if name.endswith(".csv")}, True)
    fixture("extended", {
        "demand_groups.csv": files["demand_groups.csv"] + "DG24,保存品,0.1,lux,1,1,1\n".encode(),
        "demand_products.csv": files["demand_products.csv"] + b"DG24,PR001,100,1,1,1,1,0\n",
        "household_policy.csv": files["household_policy.csv"] + b"DG24,0,0,0,0,0,0\n",
    }, True)
    fixture("case-defer", {
        "demand_groups.csv": b"group_id,name,base_daily_fulfillment,dependency,low_mult,mid_mult,high_mult\nDG12,Clothing,0.5,lux,0,7.142857142857143,0\n",
        "demand_products.csv": b"group_id,product_id,mid_share_pct,fulfillment_per_unit,low_preference,mid_preference,high_preference,quality_tier\nDG12,PR028,50,1,1,1,1,0\nDG12,PR027,50,1,1,1,1,0\n",
        "demand_overrides.csv": files["demand_overrides.csv"].splitlines()[0] + b"\n",
        "household_policy.csv": files["household_policy.csv"].splitlines()[0] + b"\nDG12,.6,.3,.8,30,.5,.01\n",
    }, True)
    fixture("utf8-crlf", {"demand_groups.csv": b"\xef\xbb\xbf" + files["demand_groups.csv"].replace(b"\n", b"\r\n")}, True)
    fixture("missing", {"demand_groups.csv": None})
    fixture("metadata", {"metadata.json": b'{"profile_id":"economy_v1",}'})
    fixture("schema", {"metadata.json": files["metadata.json"].replace(b'"household_schema": 1', b'"household_schema": 2')})
    fixture("header", {"demand_groups.csv": files["demand_groups.csv"].replace(b"low_mult,mid_mult", b"low_mult,low_mult", 1)})
    fixture("columns", {"demand_groups.csv": files["demand_groups.csv"].replace(b",staple,1,1,1", b",staple,1,1", 1)})
    fixture("mid-bom", {"demand_products.csv": files["demand_products.csv"].replace(b"DG02,", b"\xef\xbb\xbfDG02,", 1)})
    fixture("quote", {"demand_products.csv": files["demand_products.csv"].replace(b"PR003", b'"PR003"', 1)})
    cell("bad-group", "demand_products.csv", 1, "group_id", "DG99")
    cell("bad-product", "demand_products.csv", 1, "product_id", "PR999")
    cell("horse", "demand_products.csv", 1, "product_id", "PR081")
    cell("flow-f", "demand_products.csv", 1, "product_id", "PR086")
    cell("multiple-groups", "demand_products.csv", 7, "product_id", "PR003")
    cell("invalid-share", "demand_products.csv", 1, "mid_share_pct", "10", "demand_groups.csv")
    cell("invalid-conversion", "demand_products.csv", 1, "fulfillment_per_unit", "0")
    cell("invalid-quality", "demand_products.csv", 1, "quality_tier", "2")
    cell("invalid-number", "demand_products.csv", 1, "low_preference", "NaN")
    cell("invalid-dependency", "demand_groups.csv", 1, "dependency", "unknown")
    cell("wrong-formula", "dependency_rules.csv", 1, "formula", "d + 1")
    cell("bad-city", "demand_overrides.csv", 2, "value", "RE9999")
    cell("duplicate-override", "demand_overrides.csv", 2, "value", "RE0003/RE0003")
    cell("bad-policy", "household_policy.csv", 12, "cap_days", "0")
    cell("invalid-period", "household_policy.csv", 12, "cap_days", "3.5")
    cell("zero-weights", "demand_products.csv", 16, "low_preference", "0", "demand_groups.csv")
    fixture("duplicate-row", {"demand_products.csv": files["demand_products.csv"] + files["demand_products.csv"].splitlines()[1] + b"\n"})
    (root / "fixtures.json").write_text(json.dumps(manifest))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    make(parser.parse_args().output)
