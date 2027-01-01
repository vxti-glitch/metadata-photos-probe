"""Python 3.12 · ready.py · Wait for a painted iOS Home screen before a cold app run."""

import io
import os
import re
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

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


def screen(device):
    # A file destination works even when simctl does not emit PNG on stdout.
    # Keep all raw frames and stderr private, including on failed startup.
    with tempfile.TemporaryDirectory(prefix="editor-boot-") as root:
        dest = Path(root) / "current.png"
        proc = subprocess.run(
            ["xcrun", "simctl", "io", device, "screenshot", str(dest)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            timeout=25,
        )
        if proc.returncode:
            message = proc.stderr.lower()
            kind = next(
                (
                    k
                    for k in (
                        b"display",
                        b"headless",
                        b"unavailable",
                        b"booted",
                        b"invalid",
                    )
                    if k in message
                ),
                b"other",
            )
            raise RuntimeError(f"command-{proc.returncode}-{kind.decode('ascii')}")
        return painted(dest.read_bytes())


def wait(device, seconds=300):
    if not re.fullmatch("[A-Fa-f0-9-]{36}", device):
        raise ValueError("Expected simulator UDID")
    until = time.monotonic() + seconds
    consecutive = 0
    errors = Counter()
    while time.monotonic() < until:
        try:
            consecutive = consecutive + 1 if screen(device) else 0
            if not consecutive:
                errors["undrawn"] += 1
            if consecutive == 2:
                print(f"QA_CHECK springboard-painted-after-{sum(errors.values())}")
                return
        except subprocess.TimeoutExpired:
            errors["timeout"] += 1
            consecutive = 0
        except RuntimeError as problem:
            code = (
                str(problem)
                if re.fullmatch(r"command-[-0-9]+-[a-z]+", str(problem))
                else "internal"
            )
            errors[code] += 1
            consecutive = 0
        except OSError:
            errors["decode"] += 1
            consecutive = 0
        if sum(errors.values()) and sum(errors.values()) % 12 == 0:
            print(f"QA_LIMIT springboard-{errors.most_common(1)[0][0]}")
        time.sleep(2)
    for k, v in errors.items():
        print(f"QA_LIMIT springboard-{v}-{k}")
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
