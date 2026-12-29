"""Compare runner outputs: daily SHA-256 through the checkpoint and next RNG."""
import argparse
from pathlib import Path


def unpack(path):
    lines = path.read_text().splitlines()
    end = next(i for i, line in enumerate(lines) if line.startswith("rng="))
    hashes = lines[:end]
    assert hashes and all(len(digest) == 64 for digest in hashes)
    return hashes, lines[end]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("left", type=Path)
    parser.add_argument("right", type=Path)
    parser.add_argument("--orders", action="store_true")
    args = parser.parse_args()
    left, left_rng = unpack(args.left)
    right, right_rng = unpack(args.right)
    n = min(len(left), len(right))
    assert left[:n] == right[:n], "economic payload mismatch"
    if len(left) == len(right):
        assert left_rng == right_rng, "next RNG mismatch"
    if args.orders:
        states = [Path(str(path) + ".orders").read_text().splitlines() for path in (args.left, args.right)]
        assert min(map(len, states)) == n and states[0][:n] == states[1][:n], "order ledger mismatch"
    print(f"{n - 1} daily transitions OK; endpoint RNG checked={len(left) == len(right)}")
