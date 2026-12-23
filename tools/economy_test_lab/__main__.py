"""Module entry point: python -B -m tools.economy_test_lab."""

from __future__ import annotations

import sys

from .cli import main

if __name__ == "__main__":
    raise SystemExit(main())
