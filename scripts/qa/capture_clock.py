"""Python 3.12 · capture_clock.py · Evidence timing for synthetic Simulator UI only."""

import math
import sys
import time
from pathlib import Path

SCALE = 60000


def wait_for_capture(path, limit=105):
    """Wait for the first processed simctl frame, not merely the process or container."""
    start = time.monotonic()
    while True:
        if path.is_file() and b"recording started" in path.read_bytes().lower():
            print(
                "QA_CHECK first-frame",
                round((time.monotonic() - start) * 1000),
                flush=True,
            )
            return
        if time.monotonic() - start >= limit:
            raise TimeoutError("Simulator recorder did not acknowledge a frame")
        time.sleep(0.08)


def clock(source):
    """Keep frame order. Pace duplicate/reversing clock ticks at the muxer's minimum interval."""
    if len(source) < 5 or not all(math.isfinite(x) for x in source):
        raise ValueError("Invalid recording clock")
    ticks = []
    corrections = []
    for n, stamp in enumerate(source):
        requested = round((stamp - source[0]) * SCALE)
        valid = max(ticks[-1] + 1, requested) if ticks else requested
        if valid != requested:
            corrections.append([n, requested, valid])
        ticks.append(valid)
    return ticks, corrections


def verify_clock(item):
    """Validate the correction table independently of the generated movie."""
    corrections = item["clockCorrections"]
    count = item["capturedFrames"]
    adjusted = item["maxCorrectionMicroseconds"]
    # A backward step larger than one 60 Hz interval is not capture jitter.
    if not isinstance(corrections, list) or len(corrections) > count // 5 + 1:
        raise ValueError("Unreliable source recording clock")
    previous = 0
    maximum = 0
    for index, intended, written in corrections:
        if not all(type(n) is int for n in (index, intended, written)) or not (
            previous < index < count
            and 0 <= intended < written
            and 0 < written - intended <= SCALE // 60
        ):
            raise ValueError("Capture clock discontinuity")
        previous = index
        maximum = max(maximum, written - intended)
    if adjusted != round(maximum * 1e6 / SCALE) or not 0 <= item[
        "sourceReversals"
    ] + item["sourceTies"] <= len(corrections):
        raise ValueError("Unaccounted clock corrections")
    if (
        not 0 <= item["maxDriftMicroseconds"] <= 1000
        or abs(item["maxRawDriftMicroseconds"] - adjusted) > 1002
    ):
        raise ValueError("Recording time drift")


if __name__ == "__main__":
    wait_for_capture(Path(sys.argv[1]))
