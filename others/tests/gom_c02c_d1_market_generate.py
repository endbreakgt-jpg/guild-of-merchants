"""Generate the D-1 service requirements from the approved A0 section."""
from argparse import ArgumentParser
from pathlib import Path

ROOT = Path("data/economy_v1")
SOURCE = Path("others/specs/gom_phase4c02c_master_canonical_2026-12-07.txt")


def main():
    parser = ArgumentParser()
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--write", action="store_true")
    modes.add_argument("--check", action="store_true")
    args = parser.parse_args()
    lines = SOURCE.read_text().splitlines()
    begin = lines.index("[service_requirements]") + 1
    end = lines.index("", begin)
    files = {
        "service_requirements.csv": "\n".join(lines[begin:end]) + "\n",
        "service_requirements.csv.import": '[remap]\n\nimporter="keep"\n',
    }
    for name, contents in files.items():
        path = ROOT / name
        if args.write:
            path.write_text(contents)
        elif path.read_bytes() != contents.encode():
            raise SystemExit(f"Generated file differs: {path}")
    print("D-1 service requirements verified")


if __name__ == "__main__":
    main()
