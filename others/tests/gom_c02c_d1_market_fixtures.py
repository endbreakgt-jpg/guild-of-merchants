"""Build isolated D-1 service and reversed-row catalog fixtures."""
from argparse import ArgumentParser
from pathlib import Path

SOURCE = Path("data/economy_v1")


def reverse(source, output):
    output.mkdir()
    for path in source.iterdir():
        if path.suffix == ".csv":
            head, *rows = path.read_text().splitlines()
            (output / path.name).write_text("\n".join([head, *reversed(rows)]) + "\n")
        elif path.name == "metadata.json":
            (output / path.name).write_bytes(path.read_bytes())


def main():
    parser = ArgumentParser()
    parser.add_argument("output", type=Path)
    dest = parser.parse_args().output
    dest.mkdir()
    reverse(SOURCE, dest / "master")
    reverse(SOURCE / "household", dest / "household")
    bad = dest / "invalid-service"
    bad.mkdir()
    text = (SOURCE / "service_requirements.csv").read_text()
    (bad / "service_requirements.csv").write_text(text.replace("PR016", "PR081", 1))


if __name__ == "__main__":
    main()
