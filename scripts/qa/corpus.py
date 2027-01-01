"""Python 3.12 · corpus.py · assert the actual properties and negative controls of synthetic media."""

import json
import os
import sys
from pathlib import Path

import reader
import video
from PIL import Image
from reader import differences, local, media, require


def validate_corpus(root):
    reference = root / "fixtures"
    reader.PROBE = os.environ.get("EDITOR_QA_PROBE") or reader.PROBE
    reader.EXIF = os.environ.get("EDITOR_QA_EXIFTOOL") or reader.EXIF
    require(reader.PROBE and reader.EXIF, "Install FFprobe and ExifTool first")

    manifest = json.loads(local(reference, "manifest.json").read_text("utf-8"))
    cases = manifest["cases"]
    files = {c["id"]: local(reference, c["file"], c["sha256"]) for c in cases}
    require(len(files) == len(cases) == 34, "wrong baseline set")
    report = {
        "verifiedDigests": len(cases),
        "controls": {},
        "rejections": {},
        "inputs": {},
    }
    for c in cases:
        code, path = c["id"], files[c["id"]]
        extension = path.suffix.lower()[1:]
        kind = {"jpg": "jpeg", "tif": "tiff"}.get(extension, extension)
        try:
            if kind == "webp":
                with Image.open(path) as image:
                    require(
                        image.format == "WEBP" and image.size == (150, 120),
                        "Lossless WebP control",
                    )
                    image.load()
                    data = {"size": image.size}
            else:
                data = media(path, kind)
            if code.startswith("C"):
                raise AssertionError(f"{code} unexpectedly readable as {kind}")
            report["inputs"][code] = data
        except (ValueError, OSError, SyntaxError) as error:
            if not code.startswith("C"):
                raise
            report["rejections"][code] = str(error).replace(str(root), "lab")[:160]
    require(
        set(report["rejections"]) == {"CB1", "CS1", "CJ1", "CX0", "CX1", "CX2"},
        "incorrect rejections",
    )
    for left, right, match in (
        ("V20", "P20", None),
        ("S00", "S01", None),
        ("V20", "N20", "audio.payload"),
        ("V20", "NTS", "timing"),
        ("V02", "N02", "track count"),
        ("V90", "N90", "video.side"),
        ("J00", "J02", "pixels"),
    ):
        delta = differences(report["inputs"][left], report["inputs"][right])
        report["controls"][left + "-" + right] = delta
        require(
            (not delta) if match is None else any(match in d for d in delta),
            f"{left}/{right} must detect {match} observed {delta}",
        )
        if match in ("timing", "video.side"):
            require(
                not any(d.endswith(".payload") for d in delta),
                "fixture media unexpectedly changed",
            )

    expected = {
        "S00": (1179, 2556),
        "S01": (1179, 2556),
        "S11": (1, 1),
        "S16": (420, 300),
        "T01": (420, 300),
        "SAA": (320, 232),
        "S25": (1125, 2436),
        "J48": (8000, 6000),
        "JTH": (96, 64),
        "J00": (1536, 1024),
        "J01": (1536, 1024),
        "J02": (1024, 1536),
        "JRX": (1536, 1024),
        "DX1": (1536, 1024),
    }
    controls = report["inputs"]
    for code, size in expected.items():
        require(controls[code]["size"] == size, "wrong dimensions " + code)
    require(files["S16"].read_bytes()[24] == 16, "precision")
    with Image.open(files["SAA"]) as image:
        require(
            set(n[1] for n in image.getchannel("A").getcolors()) == {0, 127, 255},
            "alpha coverage",
        )
    fields = json.loads(
        reader.run(
            reader.EXIF,
            "-config",
            "",
            "-G1",
            "-a",
            "-n",
            "-j",
            "-charset",
            "filename=UTF8",
            files["JRX"],
            files["DX1"],
            files["J00"],
            files["S01"],
        )
    )
    a, b, c, d = fields
    require(
        all(
            a[k] == v
            for k, v in {
                "IFD0:Orientation": 6,
                "GPS:GPSLatitude": 0,
                "GPS:GPSLongitude": 0,
                "ExifIFD:DateTimeOriginal": "2024:02:29 01:02:03",
                "XMP-exif:DateTimeOriginal": "2025:04:05 04:05:06+05:45",
                "XMP-dc:Description": "Chrome Ω 写真",
                "IPTC:Caption-Abstract": "Test chart",
                "ExifIFD:ISO": 500,
            }.items()
        ),
        "rich metadata",
    )
    require(
        a["IFD1:ThumbnailLength"] > 100
        and a["ICC_Profile:ProfileDescription"].startswith("sRGB")
        and b"QA_APP15" in files["JRX"].read_bytes(),
        "embedded resources",
    )
    require(
        "IFD0" in b.get("ExifTool:Warning", "")
        and not any(k.startswith(("IFD0:", "XMP-", "IPTC:")) for k in c),
        "damaged and blank",
    )
    require(
        d["GPS:GPSLatitude"] == 0 and d["ExifIFD:ISO"] == 160, "embedded eXIf in PNG"
    )
    for code, key in (
        ("V20", "portrait20"),
        ("V44", "variable44"),
        ("V02", "two-tracks"),
    ):
        video.streams(files[code], key)
    for code, shape in {
        "V10": (1080, 1920, 60, 1),
        "V00": (640, 360, 48, 0),
        "V90": (640, 360, 90, 1),
        "V4K": (3840, 2160, 12, 0),
        "VFRG": (576, 1024, 600, 1),
    }.items():
        tr = controls[code]["streams"]
        v = tr[0]
        require(
            (v["width"], v["height"], v["samples"], len(tr) - 1) == shape,
            "movie structure " + code,
        )
    require(controls["V10"]["streams"][0]["pix_fmt"] == "yuv420p10le", "HEVC Main 10")
    require(
        any(
            abs(n.get("rotation", 0)) == 90
            for n in controls["V90"]["streams"][0]["side"]
        ),
        "rotation",
    )
    require(
        sum(typ == "moof" for typ, _ in reader.atoms(files["VFRG"].read_bytes())) > 1,
        "fragments",
    )
    require(
        [tr["payload"] for tr in controls["VFRG"]["streams"]]
        == [tr["payload"] for tr in controls["V20"]["streams"]],
        "fragmented sample control",
    )
    report.update(completed=True, independentlyRead=len(controls))
    (root / "corpus.json").write_text(
        json.dumps(report, indent=2, ensure_ascii=True), encoding="utf-8"
    )
    print(
        "Validated",
        len(files),
        "fixtures,",
        len(report["controls"]),
        "paired controls,",
        len(report["rejections"]),
        "correct rejections",
    )


if __name__ == "__main__":
    validate_corpus(Path(sys.argv[1]).resolve(strict=True))
