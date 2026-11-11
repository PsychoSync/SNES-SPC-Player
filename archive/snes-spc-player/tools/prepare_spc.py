#!/usr/bin/env python3
"""Validate and copy an authorized SPC snapshot into the ROM project."""

from __future__ import annotations

import argparse
import hashlib
from pathlib import Path

try:
    from tools.inspect_spc import SPCFormatError, parse_spc
except ModuleNotFoundError:
    from inspect_spc import SPCFormatError, parse_spc


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spc", type=Path, help="authorized SPC v0.30 snapshot")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "assets" / "sd2-41.spc",
        help="project asset path (default: assets/sd2-41.spc)",
    )
    args = parser.parse_args()

    try:
        source = args.spc.read_bytes()
        image = parse_spc(source)
    except (OSError, SPCFormatError) as exc:
        parser.error(str(exc))

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(source)
    digest = hashlib.sha256(source).hexdigest()
    print(
        f"Copied {len(source)} validated bytes to {args.output} "
        f"(sha256 {digest}); saved PC=${image.pc:04X}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
