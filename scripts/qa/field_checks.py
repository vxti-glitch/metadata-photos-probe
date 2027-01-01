"""Python 3.12 · field_checks.py · Independent complete write, amend and removal sequences on macOS."""

import json
import os
import re
import traceback
from collections import Counter
from pathlib import Path

import reader as m
import video

COMMON = dict(
    make="Apple",
    model="iPhone 15 Pro Max",
    iso=357,
    exposureTime=1 / 60,
    fNumber=1.78,
    software="Studio 2.0",
    artist="Artist One",
    description="Field study",
    title="R\u00e9sum\u00e9",
    comments="Detail \u2606",
    author="Contributor",
    keywords="Fieldwork",
    copyright="Studio",
    lensModel="iPhone 15 Pro Max back triple camera 6.765mm f/1.78",
    focalLength35mm=24,
    latitude=-1.234567,
    longitude=2.345678,
    altitude=-10.2,
)
STILL = dict(
    COMMON,
    exposureCompensation=-0.5,
    lensMake="Apple",
    hostComputer="Lab",
    whiteBalance=1,
    rating=4,
    meteringMode=5,
    flash=16,
    focalLength=6.765,
    imageDirection=120.55,
    dateTimeOriginal="2024:02:29 20:12:47",
    createDate="2024:02:29 23:20:30",
    modifyDate="2024:03:02 12:03:01",
    offsetTimeOriginal="+05:45",
    offsetTime="-03:30",
    offsetTimeDigitized="+00:00",
)
CLIP = dict(
    COMMON,
    dateTimeOriginal="2024-02-29T22:01:04+05:45",
    createDate="2024-02-29T22:01:04+05:45",
    movieCreateDate="2024-02-29T22:01:04+05:45",
    modifyDate="2025-10-01T01:10:25-03:30",
    movieModifyDate="2025-10-01T01:10:25-03:30",
    mediaCreateDate="2024-03-01T01:02:03Z",
    mediaModifyDate="2024-04-03T08:11:12Z",
    trackCreateDate="2024-02-29T03:04:05-08:00",
    trackModifyDate="2024-07-20T07:18:22+04:00",
)
FORMATS = dict(jpeg="J00", png="S00", heic="H01", mov="V00", mp4="V02")


def requests():
    result = []
    for kind, original in FORMATS.items():
        first = CLIP if kind in ("mov", "mp4") else STILL
        edits = [
            dict(values=first, removals=[]),
            dict(values=dict(iso=401, software="Lab 3"), removals=["altitude"]),
            dict(
                values=dict(
                    latitude=0.000123,
                    longitude=-0.123456,
                    altitude=252.4,
                    comments="Amended",
                ),
                removals=[],
            ),
            dict(values={}, removals=sorted(first)),
        ]
        result.append(dict(id=kind, kind=kind, original=original, edits=edits))
    return result


def reason(error):
    message = str(error)
    for k in sorted(set(STILL) | set(CLIP)):
        if re.search(r"(?i)\b" + re.escape(k) + r"\b", message):
            return k
    for name in (
        "media",
        "location",
        "coordinate",
        "reference",
        "camera",
        "alias",
        "scope",
        "format",
        "header",
        "date",
        "size",
        "missing",
        "rejected",
        "exiftool",
        "fields",
        "sequence",
        "request",
        "alternate",
        "metadata",
        "orientation",
        "pixel",
        "path",
        "file",
        "tag",
        "layout",
    ):
        if name in message.lower():
            return name
    return "unknown"


def inspect_individual_png(root, source):
    folder = root / "field-only"
    outputs = {key: m.local(folder, key + ".png") for key in STILL}
    m.require(
        len(outputs) == 33 and set(outputs.values()) == set(folder.iterdir()),
        "uncounted single fields",
    )
    tags = m.independent_tags([source, *outputs.values()])
    reference = m.media(source, "png")
    for key, current in outputs.items():
        m.require(
            not m.differences(reference, m.media(current, "png")),
            "single media changed",
        )
        proof = m.check_picture(
            {key: STILL[key]}, [], tags[source], tags[current], False
        )
        m.require(set(proof["fields"]) == {key}, "missed field")
    print("QA_CHECK PNG-single-readback-33")
    return len(outputs)


def inspect(root, files):
    folder = root / "field-edits"
    planned = requests()
    m.require(
        planned == json.loads(m.local(root, "requests.json").read_bytes()),
        "request mismatch",
    )
    results = json.loads(m.local(root, "field-results.json").read_bytes())
    index = {item["id"]: item for item in results}
    m.require(len(index) == len(results), "duplicate results")
    failures, writes, removals, rechecked = 0, 0, 0, 0
    outcomes = Counter()
    outputs = {"chart.heif"}
    for plan in planned:
        kind = plan["kind"]
        movie = kind in ("mp4", "mov")
        prior = (
            m.local(folder, "chart.heif")
            if plan["original"] == "H01"
            else files[plan["original"]]
        )
        state = {}
        for step, edit in enumerate(plan["edits"]):
            label = f"{kind}-{step}"
            name = label + "." + kind
            outputs.add(name)
            try:
                row = index[label]
                m.require(
                    row["kind"] == kind and row["patch"] == edit, "request diverged"
                )
                m.require(
                    row["outcome"] in ("verified", "incomplete"), "unacceptable status"
                )
                current = m.local(folder, name, row["output"])
                m.require(
                    m.digest(prior) == row["source"] and row["source"] != row["output"],
                    "sequence changed",
                )
                delta = m.differences(m.media(prior, kind), m.media(current, kind))
                m.require(not delta, "media changed")
                state.update(edit["values"])
                for key in edit["removals"]:
                    state.pop(key)
                tags = m.independent_tags([prior, current])
                args = state, edit["removals"], tags[prior], tags[current], False
                if movie:
                    m.require(
                        video.track_tables(prior) == video.track_tables(current),
                        "media timeline",
                    )
                    proof = m.check_movie(prior, current, *args)
                    m.require(
                        set(proof["cameraPlacement"])
                        == ({"make", "model"} | m.TRACK) & state.keys(),
                        "camera placement",
                    )
                else:
                    proof = m.check_picture(*args)
                m.require(
                    set(proof["fields"]) == set(state) | set(edit["removals"]),
                    "missed fields",
                )
                prior = current
                writes += len(edit["values"])
                removals += len(edit["removals"])
                rechecked += len(state) - len(edit["values"])
                outcomes[row["outcome"]] += 1
                print("QA_CHECK full-readback-" + label)
            except Exception as exc:
                failures += 1
                print("QA_FAIL full-readback-" + label + "-" + reason(exc))
                traceback.print_exc()
                break
    if not failures:
        m.require(
            len(results) == 20 and outputs == {p.name for p in folder.iterdir()},
            "uncounted field outputs",
        )
    return dict(
        isolatedPNG=inspect_individual_png(root, files["S00"]),
        failures=failures,
        writes=writes,
        removals=removals,
        retained=rechecked,
        transactions=sum(outcomes.values()),
        outcomes=dict(outcomes),
    )


if __name__ == "__main__":
    with (Path(os.environ["QA_PRIVATE"]) / "requests.json").open("x") as f:
        json.dump(requests(), f)
