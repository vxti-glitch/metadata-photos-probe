"""Python 3 · plan.py · Map versioned QA modes to standard hosted runners only."""
import json
from pathlib import Path


def matrix(mode):
    if mode == "Inventory":
        return {"include": [dict(host=f"macos-{version}", lane="inventory", mode=mode, timeout=10)
                            for version in (15, 26)]}
    raise ValueError("Unknown QA mode")


if __name__ == "__main__":
    print("jobs=" + json.dumps(matrix(Path(".github/qa-mode.txt").read_text().strip())))
