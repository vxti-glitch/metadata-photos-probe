"""Python 3.12 · transactions.py · independent checks of real Swift transactions on an ephemeral macOS job."""

import json
import os
import traceback
from collections import Counter
from pathlib import Path

import field_checks
import reader as m
import video

EXPECTED = dict(
    make="Apple",
    model="iPhone 15 Pro Max",
    iso=357,
    exposureTime=1 / 60,
    lensModel="iPhone 15 Pro Max back triple camera 6.765mm f/1.78",
    fNumber=1.78,
    focalLength35mm=24,
)

SOURCES = {
    "jpeg": "J00 J02 J48 J01 JTH JRX",
    "png": "S00 S16 S01 S11 SAA S25 CX1",
    "mp4": "V20 V44 V02 V4K",
    "mov": "V10 V00 V90",
}
TYPES = {case: k for k, labels in SOURCES.items() for case in labels.split()}
REJECT = set("CB1 CJ1 CS1 CX0 CX2 DX1 VFRG W01 T01".split())


def verify(case, root, path, row):
    m.require(m.digest(path) == row["source"], "original changed")
    if case in REJECT:
        m.require(
            row["outcome"] in {"unsupported", "malformed", "mismatch", "readback"}
            and not row.get("output"),
            "meaningless rejection",
        )
        return "rejected"
    kind = TYPES[case]
    m.require(
        row["kind"] == kind and row["patch"] == dict(values=EXPECTED, removals=[]),
        "request changed",
    )
    m.require(row["outcome"] in {"incomplete", "verified"}, "proof needs review")
    output = m.local(root / "results", case + "." + kind, row["output"])
    m.require(row["output"] != row["source"], "no changes")
    delta = m.differences(m.media(path, kind), m.media(output, kind))
    m.require(not delta, "media header, samples or presentation changed")
    tags = m.independent_tags([path, output])
    params = (EXPECTED, [], tags[path], tags[output], False)
    if kind in ("mov", "mp4"):
        m.require(
            video.track_tables(path) == video.track_tables(output), "track changed"
        )
        proof = m.check_movie(path, output, *params)
        m.require(
            set(proof["cameraPlacement"])
            == ({"make", "model"} | m.TRACK) & EXPECTED.keys(),
            "placement",
        )
    else:
        proof = m.check_picture(*params)
        if case == "JRX":
            for tag in ("ThumbnailImage", "ICC_Profile", "IPTC", "XMP"):

                def read(file):
                    import subprocess

                    return subprocess.check_output(
                        [m.EXIF, "-config", "", "-b", "-" + tag, file], timeout=25
                    )

                a = read(path)
                m.require(a and read(output) == a, "original ancillary payload changed")
    m.require(set(proof["fields"]) == set(EXPECTED), "incomplete field evidence")
    return row["outcome"]


def inspect(root):
    origin = root / "fixtures"
    manifest = json.loads(m.local(origin, "manifest.json").read_bytes())
    files = {
        c["id"]: m.local(origin, c["file"], c["sha256"]) for c in manifest["cases"]
    }
    results = json.loads(m.local(root, "transactions.json").read_bytes())
    m.require(
        len(files) == 34 and len(results) == len(TYPES) + len(REJECT), "missing cases"
    )
    m.require({r["id"] for r in results} == set(TYPES) | REJECT, "coverage")
    counts = Counter()
    stages = {}
    errors = 0
    for r in results:
        label = r["id"]
        try:
            outcome = verify(label, root, files[label], r)
            counts[outcome] += 1
            stages[label] = dict(result=outcome, ms=round(r["elapsedMS"], 1))
            print("QA_CHECK independent-" + label + "-" + outcome)
        except Exception:
            errors += 1
            stages[label] = dict(result="failed")
            print("QA_FAIL independent-" + label)
            traceback.print_exc()
    report = dict(
        cases=stages,
        allFields=field_checks.inspect(root, files),
        edges=field_checks.inspect(root, files, boundaries=True),
        counts=dict(counts),
        originals=len(files),
        negativeControls=7,
        fields=len(EXPECTED) * (counts["verified"] + counts["incomplete"]),
        rejected=counts["rejected"],
    )
    (root / "checks.json").write_text(json.dumps(report))
    m.require(errors == 0 and counts["rejected"] == len(REJECT), "failed transactions")
    m.require(
        {p.name for p in (root / "results").iterdir()}
        == {k + "." + v for k, v in TYPES.items()},
        "partial copy",
    )
    m.require(report["allFields"]["failures"] == 0, "full field sequence failed")
    m.require(report["edges"]["failures"] == 0, "boundary failed")
    print("QA_CHECK corpus-verified")


if __name__ == "__main__":
    if os.environ["EDITOR_CI_HOST"] != "github-hosted":
        raise SystemExit("Ephemeral QA only")
    inspect(Path(os.environ["QA_PRIVATE"]))
