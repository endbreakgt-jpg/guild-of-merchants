"""Generate the dedicated household tables from the approved A0 and C documents."""
import argparse
import json
from pathlib import Path

SOURCE = Path("others/specs/gom_phase4c02c_master_canonical_2026-12-07.txt")
POLICY = Path("others/specs/gom_phase4c02c_c_household_spec_2026-12-08.txt")
DESTINATION = Path("data/economy_v1/household")
BASE = "ec5fb0cee357a6a4ccaef703103f2da05fb9044b"
LUXURY = {"PR064", "PR032", "PR035", "PR087", "PR034", "PR079", "PR063"}
TABLES = ("demand_groups", "demand_products", "demand_overrides", "dependency_rules")


def generate():
    sections = {name: [] for name in TABLES}
    selected = None
    for line in SOURCE.read_text().splitlines():
        if line.startswith("[") and line.endswith("]"):
            selected = sections.get(line[1:-1])
        elif line and selected is not None:
            selected.append(line)
    products = sections["demand_products"]
    sections["demand_products"] = [products[0] + ",quality_tier", *(
        line + "," + str(int(line.split(",")[1] in LUXURY)) for line in products[1:]
    )]
    lines = POLICY.read_text().splitlines()
    header = next(i for i, line in enumerate(lines) if line.startswith("columns: group_id,substitute_cap,"))
    stop = next(i for i in range(header + 1, len(lines)) if not lines[i].startswith("DG"))
    sections["household_policy"] = [lines[header].removeprefix("columns: "), *lines[header + 1:stop]]
    for name, rows in sections.items():
        yield name + ".csv", "\n".join(rows) + "\n"
        yield name + ".csv.import", '[remap]\n\nimporter="keep"\n'
    yield "metadata.json", json.dumps(dict(
        profile_id="economy_v1", household_schema=1, policy_id="household_v1", revision=1,
        source_design_sha=BASE, source_design_path=SOURCE.as_posix(), policy_source=POLICY.as_posix()
    ), indent=2) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--write", action="store_true")
    modes.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.write:
        DESTINATION.mkdir(parents=True, exist_ok=True)
    for name, content in generate():
        path = DESTINATION / name
        if args.write:
            path.write_text(content)
        elif not path.exists() or path.read_bytes() != content.encode():
            raise SystemExit(f"Generated file differs: {path}")
    print("5 household CSVs, metadata and import settings verified")
