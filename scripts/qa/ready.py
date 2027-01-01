"""Python 3.12 · ready.py · Wait for a painted iOS Home screen before a cold app run."""

import io
import re
import subprocess
import sys
import time

from PIL import Image


def painted(data):
    with Image.open(io.BytesIO(data)) as image:
        frame = image.convert("L").resize((100, 100))
        # On a fresh simulator bootstatus can return during a black spinner.
        # Require meaningful contrast in the top icon rows, not the status bar.
        hist = frame.crop((2, 9, 98, 42)).histogram()
        return sum(hist[74:]) > 150 and sum(hist[:220]) > 150


def wait(device, seconds=300):
    if not re.fullmatch("[A-Fa-f0-9-]{36}", device):
        raise ValueError("Expected simulator UDID")
    until = time.monotonic() + seconds
    consecutive = 0
    while time.monotonic() < until:
        try:
            frame = subprocess.check_output(
                ["xcrun", "simctl", "io", device, "screenshot", "--type=png", "-"],
                stderr=subprocess.DEVNULL,
                timeout=25,
            )
            consecutive = consecutive + 1 if painted(frame) else 0
            if consecutive == 2:
                return
        except (OSError, subprocess.SubprocessError):
            consecutive = 0
        time.sleep(2)
    raise TimeoutError("Simulator did not finish drawing the Home screen")


if __name__ == "__main__":
    wait(sys.argv[1])
