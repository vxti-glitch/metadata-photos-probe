"""Python 3.12 · presentation.py · Confirm synthetic video before inspecting Apple Photos."""

import json
import os
import subprocess
import sys
from pathlib import Path

import verify as v

m = v.m


def check(root, folder):
    hd = os.environ["QA_HOST"] == "macos-15"
    kind = "mov" if hd else "mp4"
    sample = folder / ("Sample." + kind)
    source = root / sample.name
    target = root / ("Evidence." + kind)
    m.require(m.digest(sample) == m.digest(source) != m.digest(target), "Input changed")
    values = dict(
        make="Apple",
        model="iPhone 15 Pro Max",
        lensModel="iPhone 15 Pro Max back triple camera 6.765mm f/1.78",
        fNumber=1.78,
        focalLength35mm=24,
        software="17.4.1",
        iso=275,
        exposureTime=1 / 120,
        dateTimeOriginal="2026-12-01T14:24:38+00:00",
    )
    before = m.media(source, kind)
    after = m.media(target, kind)
    m.require(not m.differences(before, after), "Stream changed")
    m.require(v.v.track_tables(source) == v.v.track_tables(target), "Samples changed")
    video, audio = before["streams"]
    m.require(
        video["codec_name"] == ("hevc" if hd else "h264")
        and video["width"] == (1080 if hd else 576)
        and video["height"] == (1920 if hd else 1024)
        and audio["codec_name"] == "aac",
        "Bad sample",
    )
    tags = m.independent_tags([source, target])
    results = m.check_movie(
        source, target, values, [], tags[source], tags[target], False
    )
    m.require(set(results["fields"]) == set(values), "Missing metadata")
    return dict(fields=len(results["fields"]), verifiedOriginals=1, verifiedTracks=2)


if __name__ == "__main__":
    device, app = sys.argv[1:]
    m.require(
        os.environ["EDITOR_CI_HOST"] == "github-hosted"
        and os.environ["QA_MODE"] == "Presentation",
        "disposable only",
    )
    data = Path(
        subprocess.check_output(
            ["xcrun", "simctl", "get_app_container", device, app, "data"],
            text=True,
            timeout=30,
        ).strip()
    ).resolve(strict=True)
    m.require(
        f"/CoreSimulator/Devices/{device}/data/Containers/Data/Application/"
        in str(data),
        "Sandbox required",
    )
    folder = Path(os.environ["QA_PRIVATE"])
    result = check(data / "Documents", folder)
    (folder / "checks.json").write_text(json.dumps(result))
    print("QA_CHECK presentation-independent")
