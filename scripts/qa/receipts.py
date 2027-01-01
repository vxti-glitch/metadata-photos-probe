"""Python 3.12 · receipts.py · Define the evidence expected for each isolated QA job."""

from collections import Counter

from capture_clock import verify_clock
from local import load
from remote import allowed

UI = {
    "Simulator": "documents denied limited library startup admission photos renewal",
    "Keychain": "startup admission renewal",
    "Visual": "layout",
    "Documents": "documents",
    "Driven": "checkpoint restart",
    "Workflows": "workflows",
    "Performance": "profile",
}
BASE = "dependencies configure sync flutter flutter-info"
NATIVE = "generate engine screenshot-control"


def expect(condition, message):
    if not condition:
        raise ValueError("QA evidence incomplete: " + message)


def required(job):
    lane, mode = job["lane"], job["mode"]
    stages = set()
    counts = {}
    if lane == "release":
        stages.update((BASE + " archive package release-checks").split())
    elif lane == "sanitizers":
        stages.update(
            "build-address build-thread inspect-address inspect-thread undefined-probe".split()
        )
        counts.update(address=55, thread=55)
    elif lane == "corpus":
        stages.update("controls inputs readback".split())
        counts.update(directories=3, transactions=1)
    elif lane == "native":
        stages.update("policy packaging".split())
    else:
        stages.update(
            (
                BASE
                + " boot analyze compile wire format install springboard signature device-summary"
            ).split()
        )
        captures = UI[mode].split()
        stages.update("screens-" + name for name in captures)
        if mode in ("Driven", "Performance", "Workflows"):
            stages.update(["drive-seed", "independent", *captures])
        else:
            counts.update({k: 1 for k in captures})
        if mode == "Visual":
            stages.update(["text-scale", "appearance"])
        if mode == "Keychain":
            counts["license"] = 24
        if mode == "Documents":
            stages.update("seed providers verify-documents".split())
        if mode == "Simulator":
            stages.update(
                "code-coverage seed providers reset full-reset verify-documents verify-photos results".split()
            )
            counts["native-tests"] = 130
    if lane == "native" or mode == "Simulator":
        stages.update(NATIVE.split())
        counts["engine"] = 164
        if mode not in ("Quick", "Native"):
            stages.add("independent")
    return stages | set(counts), counts


def test_counts(data, minimum):
    for label, payload in data.items():
        cases = payload["tests"]
        counts = Counter(t["status"] for t in cases)
        expect(dict(counts) == payload["counts"], "inconsistent counts " + label)
        expect(not (set(counts) - {"passed"}), "failed or skipped cases " + label)
        expect(
            len({(t["class"], t["test"]) for t in cases}) == len(cases),
            "duplicate XCTest " + label,
        )
        if payload.get("flutter"):
            f = payload["flutter"]
            expect(
                f["passed"] > 0 and not f["skipped"] and not f["failed"],
                "partial Flutter results",
            )
    for name, n in minimum.items():
        expect(len(data.get(name, {}).get("tests", [])) >= n, "missing cases " + name)


def verify(directory, job, summary):
    lane, mode = job["lane"], job["mode"]
    stages, counts = required(job)
    missing = stages - set(summary["phases"])
    expect(not missing, ", ".join(sorted(missing)))

    def read(name):
        return load(directory / (name + ".json"))

    tests = read("tests")
    test_counts(tests, counts)
    if lane == "native":
        for key, n in [("packaging", 47), ("policy", 11)]:
            expect(tests[key].get("pythonPassed", 0) >= n, key)
    if lane == "release":
        release = read("release")
        expect(
            not release["published"]
            and not release["signedForInstall"]
            and release["packageBytes"] > 0,
            "unexpected release",
        )
        expect(
            len(release["checks"]) >= 18
            and all(x is True for x in release["checks"].values()),
            "release inspection",
        )
    if lane == "sanitizers":
        checks = read("checks")
        for name in ("address", "thread"):
            expect(checks[name]["instrumented"] and checks[name]["runtimeLinked"], name)
    if lane == "corpus":
        c = read("checks")
        expect(
            c["originals"] >= 34
            and c["rejected"] >= 9
            and c["negativeControls"] >= 7
            and c["fields"] >= 140,
            "corpus",
        )
    if lane == "native" or mode == "Simulator":
        cov = read("coverage")["swift"]
        expect(
            cov["lines"] >= cov["covered"] > 0 and cov["files"] >= 18, "Swift coverage"
        )
        if mode not in ("Quick", "Native"):
            media = read("media")
            expect(
                media["cases"] >= 14
                and media["createOrReplace"] >= 240
                and media["removals"] >= 12,
                "real media",
            )
    if mode not in UI:
        return
    metrics = read("metrics")
    expect(
        metrics["codeSign"]["identity"]
        and metrics["runtime"]
        and metrics["model"].startswith("iPhone "),
        "simulator identity",
    )
    if mode == "Documents":
        d = read("checks")["documents"]
        expect(
            d["imports"] == d["manualFiles"] == d["verifiedOriginals"] == 1
            and d["fields"] >= 17
            and d["automatic"] == 1,
            "Files handoff",
        )
    if mode == "Simulator":
        expect(read("coverage")["ios"]["Runner"]["covered"] > 0, "app coverage")
        expect(
            metrics["launchProbe"]
            and metrics["readback"] >= 7
            and [1, 11, 1, 2, 1] in metrics["editorFlow"],
            "library readback",
        )
        expect(
            media["simulator"]["outputs"] >= 12 and media["simulator"]["fields"] >= 216,
            "real platform channel flow",
        )
        picker = read("checks")
        for name, n in [("documents", 1), ("photos", 2)]:
            expect(
                picker[name]["imports"] >= n and picker[name]["verifiedOriginals"] >= n,
                "picker " + name,
            )
    if mode in ("Driven", "Performance", "Workflows"):
        c = read("checks")
        result = c["readback"]
        if mode == "Workflows":
            expect(result["files"] >= 3 and result["rejected"] >= 2, "partial batch")
        else:
            expect(
                result["files"] >= 50
                and result["shared"]
                and result["zip"]
                and result["fields"] >= 940,
                "batch readback",
            )
        for name in UI[mode].split():
            expect(
                len(c[name]["events"]) > 2 and c[name]["buildUs"]["count"] > 0,
                "event trace",
            )
    visual = read("visual")
    expect(set(visual) == set(UI[mode].split()), "recording set")
    for name, v in visual.items():
        clip = directory / "clips" / (name + ".mp4")
        expect(
            clip.is_file()
            and clip.stat().st_size > 0
            and not v["errors"]
            and v["codec_name"] == "h264",
            "unreadable recording",
        )
        expect(
            int(v["nb_read_frames"]) == v["capturedFrames"] >= 5
            and 0 <= v["maxDriftMicroseconds"] <= 1000,
            "lost or mistimed frames",
        )
        verify_clock(v)
        expect(v["screens"] or name == "library", "missing screenshots")
        expect(len(set(v["screens"])) == len(v["screens"]), "duplicate screenshots")
        for stem in v["screens"]:
            relative = "screens/" + stem + ".png"
            expect(
                allowed(relative)
                and stem.startswith(name + "-")
                and (directory / relative).stat().st_size > 0,
                "missing " + stem,
            )
