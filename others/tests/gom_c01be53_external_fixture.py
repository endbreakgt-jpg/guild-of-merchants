"""Create a separate CSV master for the unregistered/registered product test."""

import argparse
import shutil
from pathlib import Path


def append(path, row):
    old = path.read_bytes()
    if not old.endswith(b"\n"):
        old += b"\n"
    path.write_bytes(old + row.encode("utf-8") + b"\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("master", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--register", action="store_true")
    args = parser.parse_args()
    shutil.copytree(args.master, args.output)
    append(args.output/"products.csv", "PR_TEST_EXPANSION,仮商品,5,3,food,food,player,0.25,1")
    if args.register:
        profile = args.output/"external_trade/balanced_v1"
        append(profile/"external_trade_goods.csv", "EX_PILTON,PR_TEST_EXPANSION,import,1,1,0,0,1,capacity fixture")
        append(profile/"external_market_limits.csv", "XM_SEA,PR_TEST_EXPANSION,import,1")
