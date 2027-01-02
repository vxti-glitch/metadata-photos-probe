"""Python 3 · inventory.py · hosted macOS · Public tool versions and models, no identifiers."""

import json
import os
import platform
import re
import shutil
import subprocess
from pathlib import Path


def output(*command, env=None):
    result = subprocess.run(
        command, text=True, capture_output=True, env=env, timeout=120
    )
    return result.stdout.strip() if result.returncode == 0 else ""


def first(*args, env=None):
    return (output(*args, env=env).splitlines() or ["unavailable"])[0]


def simulator_listing():
    # A cold CoreSimulator service can be unresponsive during runner startup.
    command = ("xcrun", "simctl", "list", "-j")
    try:
        listing = output(*command)
    except subprocess.TimeoutExpired:
        print("Simulator inventory timed out. Retrying the read once.", flush=True)
        listing = output(*command)
    return json.loads(listing)


def data_container(device, app):
    # A read may stall behind other CoreSimulator work. Never replay a write,
    # test action, command failure or invalid response.
    command = ["xcrun", "simctl", "get_app_container", device, app, "data"]
    try:
        listing = subprocess.check_output(command, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        print("QA_LIMIT container-read-timeout", flush=True)
        listing = subprocess.check_output(command, text=True, timeout=120)
    lines = listing.strip().splitlines()
    if len(lines) != 1 or not Path(lines[0]).is_absolute():
        raise ValueError("Expected one absolute simulator container path")
    root = Path(lines[0]).resolve(strict=True)
    expected = (
        "CoreSimulator",
        "Devices",
        device,
        "data",
        "Containers",
        "Data",
        "Application",
    )
    if not root.is_dir() or root.parent.parts[-len(expected) :] != expected:
        raise ValueError("Unexpected simulator application container")
    return root


def inventory():
    base = {
        name: os.environ[name]
        for name in (
            "GITHUB_SHA",
            "GITHUB_RUN_ID",
            "GITHUB_RUN_ATTEMPT",
            "QA_HOST",
            "QA_LANE",
            "QA_MODE",
        )
    }
    info = dict(
        base,
        os=platform.mac_ver()[0],
        architecture=platform.machine(),
        image=os.getenv("ImageVersion"),
        diskFreeGiB=shutil.disk_usage(".").free >> 30,
        python=platform.python_version(),
        ruby=first("ruby", "--version"),
        pods=first("pod", "--version"),
        xcodeproj=first("gem", "list", "-e", "xcodeproj"),
        flutterPin="3.47.6",
        availableTools={
            cmd: bool(shutil.which(cmd))
            for cmd in (
                "ffmpeg",
                "ffprobe",
                "exiftool",
                "magick",
                "jq",
                "swift",
                "python3",
                "brew",
            )
        },
    )
    installed = sorted(
        {
            path.resolve()
            for path in Path("/Applications").glob("Xcode*.app")
            if (path / "Contents/Developer/usr/bin/xcodebuild").exists()
        }
    )
    info["xcode"] = [
        p.name for p in installed if re.fullmatch(r"Xcode[\w.\-]*\.app", p.name)
    ]
    info["defaultXcode"] = first("xcodebuild", "-version")
    version = (
        "26.6"
        if base["QA_HOST"] == "macos-26" and base["QA_MODE"] != "Inventory"
        else "26.2"
    )
    selected = next(
        (
            x
            for x in installed
            if x.name in (f"Xcode_{version}.app", f"Xcode-{version}.app")
        ),
        None,
    )
    if selected:
        os.environ["DEVELOPER_DIR"] = str(selected / "Contents/Developer")
        with open(os.environ["GITHUB_ENV"], "a") as file:
            print("DEVELOPER_DIR=" + os.environ["DEVELOPER_DIR"], file=file)
    info.update(
        xcodeSelected=output("xcodebuild", "-version"),
        swift=first("xcrun", "swift", "--version"),
        iOS=first("xcrun", "--sdk", "iphoneos", "--show-sdk-version"),
        simulator=first("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"),
        xctrace=[
            line.strip()
            for line in output("xcrun", "xctrace", "list", "templates").splitlines()
            if re.fullmatch(r"[a-zA-Z][a-zA-Z0-9 &()+_-]{1,55}", line.strip())
        ],
        swiftSanitizer="-sanitize=" in output("xcrun", "swiftc", "-help"),
    )
    state = simulator_listing()
    listed = {}
    for item in state["runtimes"]:
        if (
            not item["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
            or not item["isAvailable"]
        ):
            continue

        def names(devices):
            return sorted(
                set(
                    d["name"]
                    for d in devices
                    if d.get("isAvailable", True)
                    and re.fullmatch(r"iPhone [a-zA-Z0-9 ()+-]+", d["name"])
                )
            )

        listed[item["version"]] = dict(
            build=item["buildversion"],
            ready=names(state["devices"].get(item["identifier"], [])),
            compatible=names(item.get("supportedDeviceTypes", [])),
        )
    info["runtimes"] = listed
    public = Path("build/qa-public")
    public.mkdir(parents=True, exist_ok=True)
    (public / "inventory.json").write_text(json.dumps(info, indent=2) + "\n")
    print(
        info["QA_HOST"], info["xcodeSelected"], info["swift"], "runtimes", list(listed)
    )
    if not listed or not info["xcodeSelected"]:
        raise SystemExit("No iOS Simulator runtime or Xcode available")


if __name__ == "__main__":
    inventory()
