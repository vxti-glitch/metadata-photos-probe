"""Python 3.12 · report.py · Offline QA receipts, evidence browser and reviewed findings."""

import argparse
import json
import re
from collections import Counter
from pathlib import Path

import line_coverage
import receipts
from local import TOOLS, load, save
from remote import REPO

PHONE = [
    "Use the authorized sideload signer. Check the team, bundle ID and entitlements, install on a clean physical phone, reopen after a reboot and confirm a signed in-place upgrade retains accessible prior work.",
    "After an approved activation, relaunch offline and after lock or restart. Confirm Keychain identity survives the actual signer and device protection settings. No customer key belongs in QA evidence.",
    "Capture fresh front and rear camera media. Check automatic lens selection, a real HEIC, variable frame rate and HDR recording on device. Keep all originals.",
    "With Optimize Storage enabled, import a cloud-only item from Photos. Interrupt the network, recover, export via Files, sync with iCloud and inspect the new copy in Photos on the intended device.",
    "Compare Info for model, lens, date, time zone, GPS presence or removal, resolution and app attribution. Play the beginning, middle and end on HDR hardware and check audio sync, color and rotation.",
    "Complete a mixed batch on a lower-memory device. Interrupt, lock, resume and retry once. Confirm every successful copy appears once, watch thermal pressure and check free space recovers after cleanup.",
    "Check VoiceOver rotor, system haptics, motion comfort, real keyboard and hardware safe areas at large text on the phone.",
]


def read(path):
    return load(path) if path.exists() else {}


def out(folder, name, content):
    (folder / name).write_text(content.strip() + "\n", encoding="utf8", newline="\n")


def ratio(c):
    return (
        f'{c["covered"]:,} / {c["lines"]:,} ({100*c["covered"]/c["lines"]:.2f}%)'
        if c.get("lines")
        else "Not measured"
    )


def relative(folder, file):
    return file.resolve().relative_to(folder.resolve()).as_posix()


def text(s):
    return str(s).replace("\n", " ").replace("|", "\\|")


def mdtable(keys, rows):
    lines = [" | ".join(keys), " | ".join(["---"] * len(keys))]
    for row in rows:
        lines.append(" | ".join(text(v) for v in row))
    return "\n".join(lines) if len(lines) > 2 else "No evidence recorded."


def nameOf(environment, test):
    if "::" not in test:
        return environment
    name = (
        test.split("::")[0]
        .rsplit("/", 1)[-1]
        .replace("_test.dart", "")
        .removesuffix(".dart")
        .replace("_", " ")
    )
    if "." in name and not name.endswith(".py"):
        name = re.sub(
            r"(?<!^)(?=[A-Z])", " ", name.rsplit(".", 1)[-1].removesuffix("Tests")
        ).strip()
    return name or environment


def lane_label(lane, host):
    if host == "macos-26" and lane in {
        "native",
        "corpus",
        "interruption",
        "simulator",
        "presentation",
    }:
        return lane + "-26"
    return lane


def inspection_counts(review, screens, clips):
    """Count explicit observations only. A list of generated files isn't a verdict."""
    paths = {s["path"] for s in screens}
    videos = {c["path"]: c for c in clips if c["path"]}
    frame_sets, images = {}, set()
    titles = set()
    for entry in review.get("visual", []):
        label = entry["name"].strip()
        if not label or not entry["outcome"].strip() or label in titles:
            raise ValueError("Need distinct review titles and observations")
        titles.add(label)
        for p in entry.get("screens", []):
            if p not in paths:
                raise ValueError("Visual review names absent screenshot")
            images.add(p)
        seen = entry.get("frames", {})
        if set(seen) != set(entry.get("clips", [])):
            raise ValueError("Record how many selected frames were reviewed per clip")
        for p, n in seen.items():
            if (
                p not in videos
                or type(n) is not int
                or not 0 < n <= videos[p]["selected"]
            ):
                raise ValueError("Visual review exceeds available samples")
            # Multiple notes about a clip may refer to the same selected frames.
            frame_sets[p] = max(n, frame_sets.get(p, 0))
    return dict(
        screenshots=len(images),
        recordings=len(frame_sets),
        samples=sum(frame_sets.values()),
        observations=len(titles),
    )


def verified_links(folder, review):
    links = review.get("links", {})
    for name, path in links.items():
        if not name.strip() or not re.fullmatch(
            r"QA-[A-Z0-9-]+\.(md|csv|json|html)", path
        ):
            raise ValueError("Expected a named local QA document")
        p = folder / path
        if not p.is_file() or p.is_symlink() or relative(folder, p) != path:
            raise ValueError("Review document missing")
    return links


def compile_results(folder):
    campaign = load(folder / "campaign.json")
    src = campaign["source"]
    runroot = folder / campaign.get("run", "not-collected")
    run = read(runroot / "run.json")
    w = folder / "windows"
    local = read(w / "local.json")
    reviewed = read(folder / "review.json")
    if reviewed and reviewed.get("sha") != src["sha"]:
        raise ValueError("Notes belong to another revision")
    items = []
    lanes = []
    screens = []
    clips = []
    coverage = {}
    highlights = {}
    checks = {}
    events = []

    def add(plane, stage, identifier, status, duration=None):
        items.append(
            dict(
                layer=plane,
                suite=stage,
                case=identifier,
                result=status,
                seconds=duration,
                feature=nameOf(plane, identifier),
            )
        )

    for key, stage in local.get("stages", {}).items():
        path = w / (key + ".cases.json")
        if path.is_file():
            for identity, verdict in load(path):
                layer = (
                    "Infrastructure"
                    if key == "self-check"
                    else ("Windows" if identity.startswith("scripts/") else "Flutter")
                )
                add(layer, key, identity, verdict)
        if stage.get("metrics"):
            highlights[key] = stage["metrics"]
    if "coverage" in local:
        coverage["Dart · Flutter"] = local["coverage"]
    for f in receipts.windows_screens(w):
        screens.append(
            dict(
                name=f.stem,
                suite=f.parent.name,
                where="Windows",
                path=relative(folder, f),
            )
        )
    for d in sorted(runroot.glob("qa-*")):
        if not d.is_dir():
            continue
        info = read(d / "inventory.json")
        lane = info.get("QA_LANE", "unknown")
        job_name = lane + " / " + info.get("QA_HOST", "")
        lane = lane_label(lane, info.get("QA_HOST"))
        summary = read(d / "summary.json")
        tests = read(d / "tests.json")
        metrics = read(d / "metrics.json")
        job = next((j for j in run.get("jobs", []) if j["name"] == job_name), {})
        path = relative(folder, d)
        lanes.append(
            dict(
                name=lane,
                host=info.get("QA_HOST"),
                mode=info.get("QA_MODE"),
                os=info.get("os"),
                xcode=info.get("xcodeSelected", "").split("\n")[0],
                swift=info.get("swift", "").split(" (")[0],
                model=metrics.get("model", "—"),
                runtime=metrics.get("runtime", "—"),
                status=job.get("result", "missing"),
                seconds=job.get("seconds", 0),
                url=job.get("url", ""),
                path=path,
                phases=summary.get("phases", {}),
                limits=[
                    v
                    for data in tests.values()
                    for k, v in data.get("markers", [])
                    if k == "LIMIT"
                ],
                diagnostics={
                    k: v.get("diagnostics")
                    for k, v in tests.items()
                    if v.get("diagnostics")
                },
                details=metrics,
            )
        )
        cov = read(d / "coverage.json")
        if "swift" in cov:
            coverage["Swift · macOS ProbeCore · " + lane] = cov["swift"]
        for name, row in cov.get("ios", {}).items():
            if row["lines"]:
                coverage["Swift · Simulator " + name + " · " + lane] = row
        for label in ("checks", "media", "release"):
            document = read(d / (label + ".json"))
            if document:
                checks[lane + "/" + label] = document
        for suite, data in tests.items():
            if suite == "retry-panels":
                from retry_stills import CASES

                for kind, key in data.get("markers", []):
                    match = re.fullmatch(r"retry-case-(\d+)", key)
                    if (
                        match
                        and int(match[1]) < len(CASES)
                        and kind in {"CHECK", "MISS"}
                    ):
                        add(
                            "Flutter · macOS",
                            lane + "/flutter-retry",
                            CASES[int(match[1])],
                            "passed" if kind == "CHECK" else "failed",
                        )
            for t in data.get("tests", []):
                layer = (
                    "XCUITest"
                    if "UITests" in t["class"]
                    else "iOS XCTest"
                    if t["class"].startswith("RunnerTests")
                    else "macOS XCTest"
                )
                add(
                    layer,
                    lane + "/" + suite,
                    t["class"] + "::" + t["test"],
                    t["status"],
                    t["seconds"],
                )
            for k in data.get("pythonCases", []):
                add(
                    "macOS Python",
                    lane + "/" + suite,
                    (
                        "scripts/test-build-scripts.py"
                        if suite == "policy"
                        else "scripts/editor-package-tests.py"
                    )
                    + "::"
                    + k["case"],
                    k["status"],
                )
            if data.get("pythonPassed") and not data.get("pythonCases"):
                highlights[lane + "/" + suite + " · unlisted Python"] = data[
                    "pythonPassed"
                ]
            for j in data.get("journeys", []):
                events.append(dict(name=j, lane=lane, case=suite))
        for f in sorted(d.glob("screens/*.png")):
            screens.append(
                dict(
                    name=f.stem,
                    suite=f.stem.split("-")[0],
                    where="Flutter · macOS" if f.stem.startswith("retry-") else lane,
                    path=relative(folder, f),
                )
            )
        for name, row in read(d / "visual.json").items():
            idx = d / "motion" / name / "index.json"
            motion = read(idx)
            mp4 = d / "clips" / (name + ".mp4")
            clip = dict(
                name=name,
                where=lane,
                path=relative(folder, mp4) if mp4.exists() else "",
                captured=int(row.get("capturedFrames", 0)),
                decoded=motion.get("decoded", 0),
                selected=len(motion.get("selected", [])),
                seconds=round(motion.get("lastMs", 0) / 1000, 2),
                gaps=motion.get("gapsOver380"),
                blankChecks=motion.get("blankChecks", []),
                issues=row.get("errors", []),
                inspection=relative(folder, idx) if idx.exists() else "",
            )
            clips.append(clip)
    for prefix in (
        "Swift · Simulator Runner",
        "Swift · Simulator ProbeCore",
        "Swift · macOS ProbeCore",
    ):
        samples = [
            v
            for name, v in coverage.items()
            if name.startswith(prefix)
            and all(
                isinstance(r, dict) and "ranges" in r for r in v["perFile"].values()
            )
        ]
        if len(samples) > 1:
            coverage[prefix + " · union"] = line_coverage.merge(samples)
    totals = {}
    for layer in sorted(set(r["layer"] for r in items)):
        rows = [r for r in items if r["layer"] == layer]
        totals[layer] = dict(
            Counter(r["result"] for r in rows),
            executions=len(rows),
            unique=len({r["case"] for r in rows}),
        )
    overall = Counter(r["result"] for r in items)
    combined = dict(
        overall, executions=len(items), unique=len({r["case"] for r in items})
    )
    prior = []
    for p in sorted(folder.parent.glob("*/QA-STATUS.json"), reverse=True):
        if p.parent == folder:
            continue
        other = load(p)
        if (
            other.get("campaign", {}).get("start", "") >= campaign["start"]
            or other.get("campaign", {}).get("target") != campaign["target"]
            or other.get("campaign", {}).get("mode") != campaign["mode"]
        ):
            continue
        prior.append(
            dict(
                date=other["campaign"]["start"],
                sha=other["campaign"]["source"]["sha"],
                tests=other["total"],
                passed=other["passed"],
                dart=ratio(other["coverage"].get("Dart · Flutter", {})),
                directory=p.parent.name,
            )
        )
        if len(prior) == 12:
            break
    observations = inspection_counts(reviewed, screens, clips)
    documents = verified_links(folder, reviewed)
    configurations = sorted(
        {
            (j["model"], j["runtime"])
            for j in lanes
            if j["model"] not in (None, "—", "") and j["runtime"] not in (None, "—", "")
        }
    )
    for obj in reviewed.get("comparisons", []):
        for lab in ("before", "after"):
            p = folder / obj[lab]
            if not p.is_file() or relative(folder, p) != obj[lab] or p.suffix != ".png":
                raise ValueError("Unknown comparison image")
    ok = (
        campaign["passed"] is True
        and campaign["complete"] is True
        and not campaign.get("error")
        and not (set(overall) - {"passed"})
        and campaign["target"] in ("everything", "remote", "local")
    )
    verification = None
    if ok:
        try:
            receipts.expect(
                campaign.get("seal") == receipts.seal(folder, campaign),
                "missing or changed local evidence",
            )
            if campaign["target"] in ("everything", "local"):
                receipts.expect(local.get("passed") is True, "local result")
                receipts.verify_windows(w, local, campaign)
            if campaign["target"] in ("everything", "remote"):
                receipts.expect(
                    receipts.validate(
                        runroot, src["sha"], campaign["mode"], src["version"]
                    ),
                    "hosted result",
                )
                receipts.expect(
                    sum(c["selected"] for c in clips) == campaign["selectedFrames"]
                    and all(
                        c["decoded"] == c["captured"] > 0 and c["selected"] > 0
                        for c in clips
                    ),
                    "capture indexes",
                )
        except (KeyError, TypeError, ValueError, OSError) as err:
            ok = False
            verification = type(err).__name__ + " " + str(err)[:230]
    return dict(
        campaign=campaign,
        repository=REPO,
        windows=local,
        pixels=read(w / "pixels.json"),
        passed=bool(ok),
        verificationError=verification,
        workflow=run,
        lanes=lanes,
        totals=totals,
        total=combined,
        cases=items,
        coverage=coverage,
        screens=screens,
        clips=clips,
        checks=checks,
        journeys=events,
        measurements=highlights,
        history=prior,
        inspections=observations,
        configurations=configurations,
        documents=documents,
        review=reviewed,
        phone=PHONE,
    )


def markdown(folder, r):
    c = r["campaign"]
    src = c["source"]
    a = "PASS" if r["passed"] else "FAILED OR INCOMPLETE"
    review = r["review"]
    header = f'{src["version"]} · {src["branch"]} · {src["sha"]}' + (
        " · locally modified " + src["content"] if src["dirty"] else ""
    )
    title = f'# Metadata Editor QA\n\n{header}\n\n**{a}** · {c["target"]} {c["mode"]} · {c["start"]}\n\n'
    roll = mdtable(
        ["Execution layer", "Distinct", "Executions", "Passed", "Failed", "Skipped"],
        [
            [layer]
            + [
                row.get(k, 0)
                for k in ("unique", "executions", "passed", "failed", "skipped")
            ]
            for layer, row in r["totals"].items()
        ],
    )
    links = "\n".join(
        "- [" + n.title().replace("-", " ") + "](QA-" + n + ".md)"
        for n in [
            "COVERAGE",
            "BUG-REGISTER",
            "VISUAL-REVIEW",
            "DEVICE-MATRIX",
            "PHYSICAL-IPHONE-CHECKLIST",
        ]
    )
    report = (
        title
        + roll
        + "\n\nCounts cover named, completed cases. A repeated case counts once per execution. Anonymous checks, assertions, fixture loops and media fields are separate. Test completion alone does not qualify a device release.\n\n"
        + links
        + "\n\n"
    )
    report += mdtable(
        ["Windows step", "Result", "Seconds"],
        [
            [k, "PASS" if v.get("passed") else "FAILED", v.get("seconds", "—")]
            for k, v in r["windows"].get("stages", {}).items()
        ],
    )
    if c.get("pcBudget") and c.get("pcEnd", {}).get("cpuSeconds") is not None:
        b, e = c["pcBudget"], c["pcEnd"]
        report += (
            f"\n\nThe Windows controller used {b['flutterWorkers']} Flutter worker with a {b['cpuLimitPercent']}% CPU ceiling. "
            f"Through verification its process tree used {e['cpuSeconds']} CPU seconds and peaked at {e['peakCommitMiB']} MiB of committed memory. "
            "This excludes Apple hosts and measures committed memory, which can exceed resident RAM."
        )
    if r["documents"]:
        report += "\n\n## Supporting evidence\n\n" + " · ".join(
            f"[{text(k)}]({p})" for k, p in r["documents"].items()
        )
    if r["workflow"]:
        report += (
            "\n\n[GitHub Actions]("
            + r["workflow"]["html_url"]
            + ") · "
            + str(round(sum(j["seconds"] for j in r["workflow"]["jobs"]) / 60, 2))
            + " elapsed job minutes."
        )
    if r.get("verificationError"):
        report += "\n\n" + text(r["verificationError"])
    if c.get("error"):
        report += "\n\n" + text(c["error"])
    if review.get("recommendation"):
        report += "\n\n" + review["recommendation"]
    for section in ["readiness", "limitations", "findings"]:
        if review.get(section):
            report += (
                "\n\n## "
                + section.title()
                + "\n\n"
                + "\n".join("- " + text(k) for k in review[section])
            )
    out(
        folder,
        "QA-REPORT.md",
        report
        + "\n\n[Full results](QA-STATUS.json) · [Local dashboard](QA-DASHBOARD.html)",
    )
    cov = [
        "# Production line coverage",
        header,
        "Lines use separate denominators for Flutter LCOV, SwiftPM and Xcode. Instrumented scopes and platforms overlap. Generated Dart files are excluded from the displayed ratio. Swift unions count the same source line once per module, using only recorded executable lines on this revision. The Runner denominator excludes simulator-only arms. Release-only branches need separate checks.",
    ]
    for name, v in r["coverage"].items():
        cov.append("## " + name + " · " + ratio(v))
        data = []
        for file, d in v.get("perFile", {}).items():
            if isinstance(d, list):
                data.append([file, str(d[0]) + " / " + str(d[1]), "—"])
            elif not d.get("generated"):
                data.append(
                    [file, ratio(d), ", ".join(map(str, d.get("missing", []))) or "—"]
                )
        if data:
            cov.append(mdtable(["File", "Lines", "Uncovered lines"], data))
        if v.get("absent"):
            cov.append("Absent from trace · " + ", ".join(v["absent"]))
    cov += review.get("coverageNotes", [])
    out(folder, "QA-COVERAGE.md", "\n\n".join(cov))
    out(
        folder,
        "QA-DEVICE-MATRIX.md",
        "# Recorded environments\n\n"
        + header
        + "\n\n"
        + str(len(r["configurations"]))
        + " distinct device and runtime pairs. Each lane is shown separately.\n\n"
        + mdtable(
            ["Lane", "macOS", "Xcode", "Device", "Runtime", "Job", "Seconds"],
            [
                [
                    j[k]
                    for k in (
                        "name",
                        "os",
                        "xcode",
                        "model",
                        "runtime",
                        "status",
                        "seconds",
                    )
                ]
                for j in r["lanes"]
            ],
        )
        + "\n\nWindows · "
        + json.dumps(r["windows"].get("environment", {})),
    )
    issues = ["# Defect register", header]
    for defect in review.get("bugs", []):
        issues += [
            "## " + defect["id"] + " · " + defect["title"],
            "\n".join(
                "- **" + k + "** " + text(v)
                for k, v in defect.items()
                if k not in {"title", "id"}
            ),
        ]
    if len(issues) == 2:
        issues.append(
            "No adjudicated entries in this run. Failed tests still require investigation."
        )
    out(folder, "QA-BUG-REGISTER.md", "\n\n".join(issues))
    visual = [
        "# Visual inspection",
        header,
        "Capture, decode and inspection are different steps. Blank space between recorded timestamps cannot demonstrate smoothness.",
        mdtable(
            [
                "Lane",
                "Clip",
                "Decoded",
                "Extracted",
                "End in seconds",
                "Gaps over 380 ms",
            ],
            [
                [
                    s[k]
                    for k in ("where", "name", "decoded", "selected", "seconds", "gaps")
                ]
                for s in r["clips"]
            ],
        ),
    ]
    if r.get("pixels"):
        comparison = r["pixels"]
        visual.insert(
            3,
            f"Windows · {comparison['checked']} deterministic 2× RGBA renders vs reviewed {comparison['baseline'][:10]}. Changes requiring inspection · {', '.join(comparison['changed']) or 'none'}. This comparison does not count as a new visual inspection.",
        )
    obs = r["inspections"]
    visual.insert(
        2,
        f"Reviewed {obs['screenshots']:,} of {len(r['screens']):,} captured stills and {obs['recordings']} recordings using {obs['samples']:,} selected frames. These are unique evidence paths within this run. A sample only supports a conclusion about the frames examined.",
    )
    for v in review.get("visual", []):
        visual += [
            "## " + v["name"],
            "\n".join(
                "- **" + k + "** " + text(value)
                for k, value in v.items()
                if k not in {"name", "screens", "frames", "clips"}
            ),
        ]
        visual.append(
            f"{len(v.get('screens',[]))} stills · {len(v.get('clips',[]))} recordings · {sum(v.get('frames',{}).values())} sampled frames"
        )
    if review.get("visual"):
        visual.append(
            "[Complete file lists per observation](QA-STATUS.json) · review.visual"
        )
    if not review.get("visual"):
        visual.append("Visual judgment pending. No personal review credited.")
    out(folder, "QA-VISUAL-REVIEW.md", "\n\n".join(visual))
    out(
        folder,
        "QA-PHYSICAL-IPHONE-CHECKLIST.md",
        "# Physical iPhone checks still required\n\n"
        + header
        + "\n\nFor a later supervised test, after signing. No result is assumed.\n\n"
        + "\n".join("- [ ] " + item for item in PHONE),
    )


def build(folder):
    results = compile_results(folder)
    save(folder / "QA-STATUS.json", results)
    markdown(folder, results)
    template = (TOOLS / "dashboard.html").read_text(encoding="utf8")
    payload = (
        json.dumps(results, ensure_ascii=True, separators=(",", ":"))
        .replace("<", r"\u003c")
        .replace(">", r"\u003e")
        .replace("&", r"\u0026")
    )
    out(folder, "QA-DASHBOARD.html", template.replace("__DATA__", payload))
    return results["passed"]


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("folder", type=Path)
    args = p.parse_args()
    raise SystemExit(0 if build(args.folder.resolve()) else 1)
