"""Python 3.12 · check_contrast.py · cross-check Flutter guideline findings in actual renders."""

import json
import re
import sys
from hashlib import sha256
from pathlib import Path

from PIL import Image


def require(ok, message):
    if not ok:
        raise AssertionError(message)


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def relative(color):
    def light(value):
        channel = value / 255
        return (
            channel / 12.92
            if channel <= 0.04045
            else ((channel + 0.055) / 1.055) ** 2.4
        )

    return sum(factor * light(x) for factor, x in zip((0.2126, 0.7152, 0.0722), color))


def verify(frame, rect):
    region = frame.crop(tuple(round(v * 2) for v in rect))
    pixels = sorted(region.getcolors(100000), reverse=True)
    count, background = pixels[0]
    # Limit samples to solid common colors inside the Text render object.
    # Require enough foreground pixels to exclude a lone edge or separator.
    ink_count, ink = max(
        (p for p in pixels if p[0] >= 100),
        key=lambda p: abs(relative(p[1]) - relative(background)),
    )
    require(count >= region.width * region.height * 0.5, "ambiguous background")
    a, b = sorted([relative(background), relative(ink)])
    ratio = (b + 0.05) / (a + 0.05)
    require(ratio >= 4.5, f"review contrast {ratio:.2f}")
    return {
        "ink": ink,
        "pixels": ink_count,
        "background": background,
        "ratio": round(ratio, 2),
        "textRect": rect,
    }


def compare_baseline(folder, reference):
    """Compare only previously reviewed steady states. Never learn expectations here."""
    expected = reference["rgba"]
    require(re.fullmatch(r"[a-f0-9]{40}", reference["revision"]), "baseline revision")
    require(
        expected and len(expected) == len(set(expected.values())),
        "empty or duplicate baseline",
    )
    require(
        {name[:-5] for name in expected if name.endswith("light")}
        == {name[:-4] for name in expected if name.endswith("dark")},
        "missing theme",
    )
    actual = {}
    for name, digest in expected.items():
        require(
            re.fullmatch(r"[a-z-]+-(dark|light)", name)
            and re.fullmatch(r"[a-f0-9]{64}", digest),
            "invalid baseline",
        )
        file = folder / (name + ".png")
        if not file.is_file():
            actual[name] = "missing"
            continue
        with Image.open(file) as image:
            if list(image.size) != reference["windows"]:
                actual[name] = "size changed"
            else:
                actual[name] = sha256(image.convert("RGBA").tobytes()).hexdigest()
    changed = sorted(k for k in expected if actual[k] != expected[k])
    return dict(
        baseline=reference["revision"],
        flutter=reference["flutter"],
        checked=len(actual),
        changed=changed,
        observed=actual,
    )


def check_baseline(root):
    manifest = read(Path(__file__).with_name("reviewed.json"))
    require(len(manifest["rgba"]) >= 56, "missing reviewed snapshots")
    result = compare_baseline(root / "render", manifest)
    output = root / "pixels.json"
    if output.exists():
        require(read(output) == result, "older render report differs")
    else:
        output.write_text(
            json.dumps(result, indent=2) + "\n", encoding="utf8", newline="\n"
        )
    require(
        not result["changed"], "Review changed images " + ", ".join(result["changed"])
    )
    print("Exact reviewed frames", result["checked"])


def main(root):
    root = Path(root).resolve(strict=True)
    renders = root / "render"
    boxes = root / "glyphs"
    results = {f.stem: read(f) for f in (root / "access").glob("*.json")}
    require(len(results) == 88, "missing states")
    checked = {}
    targets = {}
    for mode in ("dark", "light"):
        for scenario in (
            "exposure",
            "dates",
            "randomization",
            "date-controls",
            "review-batch",
        ):
            name = f"{scenario}-{mode}"
            image = renders / (name + ".png")
            coords = read(boxes / (name + "-audit.json"))
            require(coords, "missing label coordinates")
            if scenario == "review-batch":
                require(
                    len(coords) == 1
                    and re.fullmatch(r"ISO · [0-9]+", next(iter(coords))),
                    "missing current shared ISO",
                )
                box = next(iter(coords.values()))
                require(
                    0 < box[0] < box[2] < 393 and 110 < box[1] < box[3] < 695,
                    "missing full ISO glyphs",
                )
            target = coords.pop("rollAll.target", None)
            if scenario in ("randomization", "date-controls"):
                require(
                    target
                    and target[2] - target[0] >= 44
                    and target[3] - target[1] >= 44,
                    "update preview hit area",
                )
                if scenario == "randomization":
                    require(
                        0 <= target[1] < target[3] <= 852
                        and not results[name]["targets"],
                        "unscrolled target",
                    )
                targets[name] = target
            with Image.open(image) as raw:
                require(raw.size == (786, 1704), "unexpected display size")
                frame = raw.convert("RGB")
                checked[name] = {
                    "sha256": sha256(image.read_bytes()).hexdigest(),
                    "colors": {
                        key: verify(frame, rect) for key, rect in coords.items()
                    },
                }
        for view, label in [
            ("dates", "Dates"),
            ("date-controls", "Randomize dates"),
            ("exposure", "EXIF code 5"),
            ("dates", "EXIF code 16"),
        ]:
            rect = checked[view + "-" + mode]["colors"][label]["textRect"]
            require(
                110 < rect[1] < rect[3] < 695, "need a fully visible read of " + label
            )
    findings = {}
    for name, item in sorted(results.items()):
        require(
            set(item) == {"labels", "targets", "contrast"} and not item["labels"],
            f"missing tap label {name}",
        )
        for key, text in item.items():
            if not text:
                continue
            labels = re.findall('label: "([^"]+)"', text)
            require(labels, "missing warning label")
            findings.setdefault(name, {})[key] = labels
            if key == "targets":
                require(
                    name.startswith("date-controls-")
                    and labels == ["Regenerate unlocked values"]
                    and "Size(361.0, 24.0)" in text,
                    "unreviewed tap failure",
                )
            else:
                require(
                    key == "contrast"
                    and name in checked
                    and set(labels) <= set(checked[name]["colors"]),
                    f"unreviewed contrast failure {name} {labels}",
                )
    data = {
        "screens": len(results),
        "warnings": findings,
        "checked": checked,
        "rollAllRenderRects": targets,
        "method": "2x Windows Flutter iOS-variant PNG. Foreground and background modes from the measured Text rectangle, excluding antialias pixels. Only flagged labels were adjudicated. See raw guideline output. This is not a physical VoiceOver or accessibility certification.",
    }
    output = root / "contrast.json"
    if output.exists():
        require(
            json.loads(output.read_text("utf8")) == json.loads(json.dumps(data)),
            "older results differ",
        )
    else:
        output.write_text(
            json.dumps(data, indent=2) + "\n", encoding="utf8", newline="\n"
        )
    print(
        len(results),
        "screens",
        len(findings),
        "screens flagged",
        sorted({v["ratio"] for s in checked.values() for v in s["colors"].values()}),
    )
    print(targets)
    check_baseline(root)


if __name__ == "__main__":
    main(sys.argv[1])
