#!/usr/bin/env python3
"""Check the self-maintained C surface against a monotonic baseline."""

from __future__ import annotations

import json
import sys
from pathlib import Path


def main() -> int:
    tests_dir = Path(__file__).resolve().parent.parent
    root = tests_dir.parent
    baseline = json.loads((tests_dir / "c-surface.json").read_text(encoding="utf-8"))

    ignore_dirs = set(baseline["ignore_dirs"])
    exempt = set(baseline["exempt"])
    expected = {path: int(limit) for path, limit in baseline["files"].items()}
    actual: dict[str, int] = {}

    for path in root.rglob("*.c"):
        rel = path.relative_to(root).as_posix()
        if ignore_dirs.intersection(Path(rel).parts):
            continue
        if rel in exempt:
            continue
        try:
            actual[rel] = len(path.read_text(encoding="utf-8").splitlines())
        except OSError as exc:
            print(f"FAIL cannot read {rel}: {exc}")
            return 1

    failed = False
    for rel in sorted(actual):
        count = actual[rel]
        if rel not in expected:
            print(f"FAIL new C file: {rel} ({count} lines)")
            failed = True
            continue
        limit = expected[rel]
        if count > limit:
            print(f"FAIL C file grew: {rel} is {count} lines, limit {limit}")
            failed = True
        else:
            print(f"PASS {rel} {count}/{limit}")

    for rel in sorted(expected):
        if rel not in actual:
            print(f"FAIL stale C baseline entry: {rel}")
            failed = True

    if failed:
        return 1
    print("C_SURFACE_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
