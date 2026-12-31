#!/usr/bin/env python3
"""Choose an available iPhone on the requested simulator runtime."""
import json
import re
import subprocess
import sys


def choose(state, required=None):
    candidates = []
    for runtime, devices in state["devices"].items():
        found = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-([0-9]+(?:-[0-9]+)*)", runtime)
        if not found:
            continue
        version = found.group(1)
        if required and version != required.replace(".", "-"):
            continue
        for device in devices:
            if device.get("isAvailable") and device["name"].startswith("iPhone"):
                match = device["name"] == ("iPhone SE (3rd generation)" if required else "iPhone 15 Pro Max")
                candidates.append((tuple(map(int, version.split("-"))), match, device["name"], runtime, device["udid"]))
    if not candidates:
        raise ValueError(f"No available iPhone simulator on iOS {required or 'runtime'}. Install the runtime before testing.")
    return max(candidates)[2:]


if __name__ == "__main__":
    try:
        device_name, runtime_name, identifier = choose(
            json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"])),
            sys.argv[1] if len(sys.argv) > 1 else None,
        )
    except ValueError as exc:
        sys.exit(str(exc))
    print(f"Simulator only: {device_name}, {runtime_name}, {identifier}", file=sys.stderr)
    print(f"platform=iOS Simulator,id={identifier}")
