"""Python 3.12 · map_stills.py · disposition of synthetic UIKit control snapshots only."""

import json
import os
import re
import subprocess
from pathlib import Path

from PIL import Image, ImageStat

SIZES = {"compact": (640, 920), "wide": (1334, 576), "regular": (786, 1048)}
EXPECTED = {
    f"qa-map-{name}-{theme}-{scale}": size
    for name, size in SIZES.items()
    for theme in ("light", "dark")
    for scale in ("regular", "largest")
}


def extract(incoming, target):
    records = json.loads((incoming / "manifest.json").read_bytes())
    seen = set()
    target.mkdir(exist_ok=True, parents=True)
    for case in records:
        for row in case["attachments"]:
            name = row.get("suggestedHumanReadableName", "")
            if not name.startswith("qa-map-"):
                continue
            key = re.split(r"[_.]", name, 1)[0]
            file = incoming / row["exportedFileName"]
            if (
                file.parent != incoming
                or file.is_symlink()
                or key not in EXPECTED
                or key in seen
            ):
                raise ValueError("Unexpected UI fixture")
            with Image.open(file, formats=["PNG"]) as image:
                if image.size != EXPECTED[key]:
                    raise ValueError("Invalid control bounds")
                picture = image.convert("RGB")
                if max(ImageStat.Stat(picture).stddev) < 5:
                    raise ValueError("Blank interface control")
                picture.info.clear()
                picture.save(target / (key[3:] + ".png"))
                seen.add(key)
    if seen != set(EXPECTED):
        raise ValueError(f"Received {len(seen)} of {len(EXPECTED)} control views")
    print("QA_CHECK native-map-layouts")


if __name__ == "__main__":
    if os.environ["EDITOR_CI_HOST"] != "github-hosted":
        raise SystemExit("Disposable simulator only")
    private = Path(os.environ["QA_PRIVATE"])
    bundle = "workspace" if os.environ["QA_MODE"] == "Workspace" else "native"
    incoming = private / "map-shots"
    subprocess.run(
        [
            "xcrun",
            "xcresulttool",
            "export",
            "attachments",
            "--path",
            private / (bundle + ".xcresult"),
            "--output-path",
            incoming,
        ],
        check=True,
        timeout=180,
    )
    extract(incoming, private.parent / "qa-public" / "screens")
