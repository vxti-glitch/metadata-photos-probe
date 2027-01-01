"""Python 3 · require_tests.py · Refuse zero, skipped-only, or silently partial XCTest runs."""

import sys
from pathlib import Path

from evidence import parse

summary = parse(Path(sys.argv[1]).read_text(errors="replace"))
counts = summary["counts"]
print(counts)
if (
    counts.get("skipped")
    or counts.get("failed")
    or counts.get("passed", 0) < int(sys.argv[2])
):
    raise SystemExit("Required XCTest cases did not pass")
for test in sys.argv[3:]:
    if not any(t["test"] == test and t["status"] == "passed" for t in summary["tests"]):
        raise SystemExit("Required test missing: " + test)
