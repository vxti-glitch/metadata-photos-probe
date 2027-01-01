"""Python 3 · simulator_target.py · Select only a known available simulator for each device role."""

import json
import re
import subprocess
import sys

MODELS = {
    "small": ("iPhone SE (3rd generation)",),
    "standard": ("iPhone 16", "iPhone 17", "iPhone 15"),
    "pro": ("iPhone 16 Pro", "iPhone 17 Pro", "iPhone 15 Pro"),
    "max": ("iPhone 17 Pro Max", "iPhone 16 Pro Max", "iPhone 15 Pro Max"),
}


def choose(devices, version, role):
    runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + version.replace(".", "-")
    available = {
        d["name"]: d["udid"]
        for d in devices.get(runtime, [])
        if d.get("isAvailable") and re.fullmatch("[A-Fa-f0-9-]{36}", d["udid"])
    }
    for name in MODELS[role]:
        if name in available:
            return name, runtime, available[name]
    raise ValueError("Requested device role unavailable on this runtime")


if __name__ == "__main__":
    state = json.loads(
        subprocess.check_output(
            ["xcrun", "simctl", "list", "devices", "available", "--json"]
        )
    )
    name, runtime, uid = choose(state["devices"], sys.argv[1], sys.argv[2])
    print(f"Simulator only: {name}, {runtime}, {uid}", file=sys.stderr)
    print(f"platform=iOS Simulator,id={uid}")
