"""Python 3.12 · ready.py · Wait for a painted iOS Home screen before a cold app run."""

import io
import os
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
        return (
            sum(hist[74:]) > 150
            and sum(hist[:220]) > 150
            and (sum(hist[:70]) > 20 or sum(hist[224:]) > 20)
        )


def wait(device, seconds=300):
    if not re.fullmatch("[A-Fa-f0-9-]{36}", device):
        raise ValueError("Expected simulator UDID")
    until = time.monotonic() + seconds
    consecutive = 0
    missed = undrawn = 0
    while time.monotonic() < until:
        try:
            frame = subprocess.check_output(
                ["xcrun", "simctl", "io", device, "screenshot", "--type=png", "-"],
                stderr=subprocess.DEVNULL,
                timeout=25,
            )
            consecutive = consecutive + 1 if painted(frame) else 0
            undrawn += int(not consecutive)
            if consecutive == 2:
                print(f"QA_CHECK springboard-{missed}-timeouts-{undrawn}-waiting")
                return
        except (OSError, subprocess.SubprocessError):
            missed += 1
            consecutive = 0
        time.sleep(2)
    print(f"QA_LIMIT springboard-{missed}-timeouts-{undrawn}-waiting")
    raise TimeoutError("Simulator did not finish drawing the Home screen")


def ensure(device):
    try:
        wait(device, seconds=225)
    except TimeoutError:
        if (
            os.environ.get("EDITOR_CI_HOST") != "github-hosted"
            or os.environ.get("GITHUB_ACTIONS") != "true"
            or os.environ.get("GITHUB_REF")
            != "refs/heads/codex/metadata-editor-v2-remote-qa"
            or os.environ.get("EDITOR_REMOTE_QA") != "1"
            or not re.fullmatch("[A-Fa-f0-9-]{36}", device)
        ):
            raise
        # Only before seeding, only the selected hosted simulator. Never erase.
        print("QA_LIMIT slow-springboard-restart")
        for args, timeout in [
            (["shutdown", device], 90),
            (["bootstatus", device, "-b"], 300),
        ]:
            subprocess.run(["xcrun", "simctl", *args], check=True, timeout=timeout)
        wait(device, seconds=360)


if __name__ == "__main__":
    ensure(sys.argv[1])
