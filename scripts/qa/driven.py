"""Python 3.12 · driven.py · operate a disposable Simulator using a real app launch."""

import hashlib
import json
import os
import re
import shutil
import signal
import sqlite3
import statistics
import subprocess
import sys
import time
from collections import Counter
from datetime import datetime, timedelta
from pathlib import Path
from uuid import UUID
from zipfile import ZipFile

import resources
import verify as v
from capture_clock import wait_for_capture
from plan import series_checks

m = v.m
require = m.require


def run(*args, limit=55, **kwargs):
    return subprocess.check_output(args, timeout=limit, **kwargs).decode().strip()


def corpus(root, *, total=50):
    root.mkdir(parents=True)
    # No customer input, accounts, filenames, directory snapshots or location data.
    (root / "disposable").touch()
    ff = ["ffmpeg", "-loglevel", "error", "-nostdin", "-n"]

    def build(target, *args):
        run(*ff, *args, root / target)

    for rel, size, color in [
        ("blue.png", "1125x2436", "0x3162a4"),
        ("tall.jpg", "601x997", "0x793578"),
        ("slim.png", "37x219", "0x238383"),
    ]:
        build(
            rel,
            "-f",
            "lavfi",
            "-i",
            f"gradients=s={size}:r=1:c0={color}:c1=0x75d7bf:x0=0:y0=0:x1=320:y1=840:seed=550",
            "-vf",
            "drawbox=x=w/7:y=h/7:w=iw*0.65:h=ih*0.5:color=0xffc476:t=4",
            "-frames:v",
            "1",
        )
    for rel, codec in (("h.mp4", "libx264"), ("u.mov", "libx265")):
        build(
            rel,
            "-f",
            "lavfi",
            "-i",
            "testsrc2=size=360x640:duration=1.2:rate=30",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=880:sample_rate=48000:duration=1.2",
            "-c:v",
            codec,
            "-tag:v",
            "avc1" if codec == "libx264" else "hvc1",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
            "-b:a",
            "128k",
            "-movflags",
            "+faststart",
        )
    # The only media exposed to the automation provider are generated controls.
    for case in ("partial", "video", "removal"):
        (root / case).mkdir()
    shutil.copyfile(root / "h.mp4", root / "video" / "Motion.mp4")
    shutil.copyfile(root / "blue.png", root / "partial" / "Canvas.png")
    (root / "partial" / "Damaged.jpg").write_bytes(
        b"\xff\xd8\xff\xe1\x01\x00Exif\x00\x00"
    )
    (root / "partial" / "Unsupported.webp").write_bytes(b"RIFF\x04\x00\x00\x00WEBP")
    remove_path = root / "removal" / "Archive.jpg"
    # Keep this control self-contained: known orientation, unrelated EXIF,
    # no location and no other tag store.
    with m.Image.open(root / "tall.jpg") as frame:
        tags = m.Image.Exif()
        tags[0x010F] = "Lab"
        tags[0x0110] = "Atlas"
        tags[0x0112] = 6
        tags[0x0131] = "Draft"
        tags[0x013B] = "Test"
        frame.save(remove_path, quality=92, exif=tags)
    original = {
        case: m.digest(root / case)
        for case in (
            "video/Motion.mp4",
            "partial/Canvas.png",
            "removal/Archive.jpg",
            "partial/Damaged.jpg",
            "partial/Unsupported.webp",
        )
    }
    with m.Image.open(root / "tall.jpg") as frame:
        stamps = m.Image.Exif()
        stamps[0x0132] = "1997:06:14 15:22:01"
        stamps[0x8769] = {
            0x9003: "1998:06:14 14:22:01",
            0x9004: "1999:06:14 13:22:01",
        }
        frame.save(root / "different.jpg", quality=90, exif=stamps)
    for dest, names in (
        ("odd", ("blue.png", "tall.jpg")),
        ("conflict", ("blue.png", "tall.jpg", "different.jpg", "h.mp4")),
    ):
        (root / dest).mkdir()
        for name in names:
            case = f"{dest}/{name}"
            shutil.copyfile(root / name, root / case)
            original[case] = m.digest(root / case)
    # A real import with a deliberately invalid *output* basename, followed
    # by an ISO change on that source only. Keep raw data on the runner.
    (root / "custom").mkdir()
    for src, target in [("blue.png", "a/Pair..A.png"), ("slim.png", "b/Pair..A.png")]:
        (root / "custom" / target).parent.mkdir()
        shutil.copyfile(root / src, root / "custom" / target)
        original["custom/" + target] = m.digest(root / "custom" / target)
    # Two independent time bases. The visible order is stable in the
    # disposable picker, so the second file receives another ten seconds.
    (root / "clock").mkdir()
    for i, day in enumerate(("2024:02:29", "2025:12:31")):
        case = f"clock/Frame-{i}.jpg"
        with m.Image.open(root / "tall.jpg") as frame:
            stamps = m.Image.Exif()
            stamps[0x0132] = day + " 23:04:11"
            stamps[0x8769] = {0x9003: day + " 23:12:55", 0x9004: day + " 23:34:42"}
            frame.save(root / case, quality=91, exif=stamps)
        original[case] = m.digest(root / case)
    (root / "expected.json").write_text(json.dumps(original))
    move = ["blue.png", "tall.jpg", "h.mp4", "u.mov", "slim.png"]
    for i in range(total):
        src = root / move[i % 5]
        out = (
            root
            / "volume"
            / f"{i:02}"
            / (("東京 Ålesund" if i == 1 else "Example") + src.suffix)
        )
        out.parent.mkdir(parents=True)
        shutil.copyfile(src, out)
    require(len(list((root / "volume").glob("*/*"))) == total, "input count")
    return Counter(m.digest(p) for p in (root / "volume").glob("*/*"))


def pct(values):
    data = sorted(values)
    return dict(
        count=len(data),
        maximum=max(data),
        p50=round(statistics.median(data)),
        p95=data[int((len(data) - 1) * 0.95)],
        p99=data[int((len(data) - 1) * 0.99)],
    )


def observe(folder, root):
    report = {}
    for phase in ("checkpoint", "restart", "workflows", "profile"):
        events = root / (phase + ".events")
        times = root / (phase + ".times")
        if not events.exists():
            continue
        rows = []
        for line in events.read_text().splitlines():
            item = json.loads(line)
            require(
                len(item) == 5
                and all(type(item[i]) is int for i in [0, 2, 3, 4])
                and re.fullmatch("[a-z-]{1,75}", item[1]),
                "bad event",
            )
            rows.append(item)
        sample = dict(
            events=[row[:3] for row in rows],
            rss=pct([r[3] for r in rows]),
            peak=max(r[4] for r in rows),
        )
        if times.is_file():
            valid = [
                tuple(map(int, s.split()))
                for s in times.read_text().splitlines()
                if re.fullmatch(r"\d+ \d+", s)
            ]
            if valid:
                sample.update(
                    buildUs=pct([x for x, y in valid]),
                    rasterUs=pct([y for x, y in valid]),
                    over16ms=sum(max(x, y) > 16666 for x, y in valid),
                    over33ms=sum(max(x, y) > 33333 for x, y in valid),
                )
        report[phase] = sample
    (folder / "checks.json").write_text(json.dumps(report))
    return report


def drive(sim, app, private, root, phase):
    sub = private / ("shots-" + phase)
    sub.mkdir()
    events = root / (phase + ".events")
    require(not events.exists(), "fresh process required")

    def screen(name):
        require(re.fullmatch("[a-z-]+", name), "unapproved label")
        run(*sim, "io", device, "screenshot", "--type=png", sub / f"qa-{name}.png")

    mode = "--qa-offline" if phase == "restart" else "--qa-reset"
    with (private / ("movie-" + phase + ".txt")).open("wb") as stream:
        recording = subprocess.Popen(
            [
                *sim,
                "io",
                device,
                "recordVideo",
                "--codec=h264",
                private / (phase + ".mov"),
            ],
            stdout=stream,
            stderr=stream,
        )
        probe = None
        profile = False
        try:
            wait_for_capture(Path(stream.name))
            started = time.monotonic()
            # The initial run in the upgrade test uses the old uninstrumented
            # app. Never count its statements towards the new source revision.
            profile = phase != "checkpoint" or os.environ["QA_LANE"] != "upgrade"
            environment = os.environ.copy()
            if profile:
                destination = root / ("profile-" + phase)
                destination.mkdir()
                environment["SIMCTL_CHILD_LLVM_PROFILE_FILE"] = str(
                    destination / "%m-%c.profraw"
                )
            launched = run(
                *sim,
                "launch",
                device,
                app,
                mode,
                "--qa-drive-" + phase,
                limit=120,
                env=environment,
            )
            if phase == "profile":
                probe = resources.Probe(
                    device, resources.runner_pid(launched), private, root.parents[2]
                )
                probe.begin()
            index = 0
            while time.monotonic() - started < 900:
                if not events.is_file():
                    require(time.monotonic() - started < 145, "missing engine startup")
                    time.sleep(0.1)
                    continue
                records = events.read_bytes().split(b"\n")[:-1]
                for line in records[index:]:
                    index += 1
                    ms, name, count, rss, peak = json.loads(line)
                    require(
                        re.fullmatch("[a-z-]{1,75}", name),
                        "event outside test vocabulary",
                    )
                    if name == "leave" and phase == "profile":
                        require(count == 3, "wrong background point")
                        run(*sim, "launch", device, "com.apple.Preferences", limit=90)
                        limit = time.monotonic() + 48
                        while b'"background"' not in events.read_bytes():
                            require(time.monotonic() < limit, "no actual iOS pause")
                            time.sleep(0.2)
                        time.sleep(1)
                        active = run(*sim, "launch", device, app, limit=90)
                        require(
                            resources.runner_pid(active) == probe.pid,
                            "expected same process after resume",
                        )
                        print("QA_JOURNEY switched-apps")
                    if name == "start-trace" and phase == "profile":
                        probe.record()
                        pending = root / "sampling-ack"
                        with pending.open("x") as signal_file:
                            signal_file.write("active" if probe.ready else "failed")
                        pending.rename(root / "sampling-ready")
                    if name == "interrupt" and phase == "checkpoint":
                        require(3 <= count < 50, "termination timing")
                        run(*sim, "terminate", device, app, limit=155)
                        print("QA_JOURNEY interrupted-processing")
                        return
                    print("QA_STEP", name, ms, count, flush=True)
                    if name.startswith("view-"):
                        tag = name[5:]
                        require(re.fullmatch("[a-z-]+", tag), "picture label")
                        path = m.local(root, f"{phase}-{tag}.png")
                        shutil.copyfile(path, sub / f"qa-{tag}.png")
                    elif name.startswith("stop-"):
                        raise ValueError("driver assertion")
                    elif name == "complete":
                        require(phase != "checkpoint", "missed interruption")
                        print("QA_JOURNEY", phase)
                        return
                time.sleep(0.055)
            raise TimeoutError("drive exceeded limit")
        except Exception:
            for mark in ("native", "handshake"):
                print(
                    "QA_STATE",
                    mark
                    + (
                        "-seen"
                        if (root / (phase + "." + mark)).is_file()
                        else "-missing"
                    ),
                )
            screen("stopped")
            raise
        finally:
            if recording.poll() is None:
                recording.send_signal(signal.SIGINT)
            code = recording.wait(timeout=60)
            observe(private, root)
            try:
                require(code == 0, "recording incomplete")
                if profile:
                    files = sorted(destination.glob("*.profraw"))
                    for path in files:
                        require(
                            path.is_file() and not path.is_symlink(), "invalid counters"
                        )
                    require(files, "no Simulator profile")
                    shutil.copytree(
                        destination,
                        private / destination.name,
                        ignore=shutil.ignore_patterns("*.tmp"),
                    )
            finally:
                if probe is not None:
                    probe.finish()


def verify_delivery_groups(outputs, rows):
    """Two distinct saves must each cover the whole frozen selection once."""
    expected = {(out, kind) for out in outputs for kind in ("files", "archive")}
    groups = {}
    for key, row in rows:
        pair = (row["id"], row["kind"])
        require(
            pair in expected and "-".join(pair) == key and row["state"] == "saved",
            "incorrect batch destination",
        )
        expected.remove(pair)
        identity = (UUID(row["receipt"]), UUID(row["attempt"]))
        require(
            groups.setdefault(row["kind"], identity) == identity, "split confirmation"
        )
    require(
        not expected and len({key for group in groups.values() for key in group}) == 4,
        "missing or reused confirmation",
    )
    return len(rows)


def independent(private, root, workspace):
    report = observe(private, root)
    if "profile" in report:
        steps = [e[1] for e in report["profile"]["events"]]
        required = ["leave", "background", "foreground", "continuing", "complete"]
        require(
            [key for key in steps if key in required] == required
            and steps[-1] == "complete",
            "incomplete background verification",
        )
    else:
        require(
            report["checkpoint"]["events"][-1][1] == "interrupt"
            and report["restart"]["events"][-1][1] == "complete",
            "missing process change",
        )
    for phase in report.values():
        require(phase.get("buildUs", {}).get("count", 0) > 5, "no frame timings")
    records = json.loads((root / "plans.json").read_bytes())
    frozen = {
        item["sessionId"]: item
        for item in json.loads((root / "plan.json").read_bytes())
    }
    expected_count = 100 if "profile" in report else 50
    current = os.environ["QA_LANE"] != "upgrade"
    observed = report["profile" if expected_count == 100 else "checkpoint"]["events"]
    if current:
        require(
            any(r[1] == "check-applied-studio" for r in observed), "missing preset UI"
        )
    require(len(frozen) == len(records) == expected_count, "plan count")
    database = m.local(workspace, "workspace-v2.sqlite")
    with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True) as db:
        require(
            db.execute("PRAGMA integrity_check").fetchone() == ("ok",),
            "invalid journal",
        )
        sessions = {
            k: json.loads(b) for k, b in db.execute("SELECT id,body FROM manifests")
        }
        migrated = json.loads(
            db.execute("SELECT body FROM control WHERE id='migration'").fetchone()[0]
        )
        confirmed = verify_delivery_groups(
            {s["processing"]["id"] for s in sessions.values()},
            [
                (k, json.loads(b))
                for k, b in db.execute("SELECT id,body FROM deliveries")
            ],
        )
        require(confirmed == expected_count * 2, "unconfirmed batch members")
        require(migrated["previous"] and migrated["sessions"] == 0, "old preferences")
    require(
        set(frozen) == set(sessions) == {r["id"] for r in records}, "manifest mismatch"
    )
    require(
        Counter(m.digest(p) for p in (root / "volume").glob("*/*"))
        == Counter(r["source"] for r in records),
        "originals changed",
    )
    names = {r["name"] for r in records}
    reviewed = "checkpoint" in report
    if reviewed:
        require(
            any(row[1] == "named" for row in report["checkpoint"]["events"])
            and any(row[1] == "checked-plan" for row in report["restart"]["events"])
            and any(row[1] == "reviewed-zip" for row in report["restart"]["events"])
            and any(
                row[1] == "accepted"
                and row[2] == sum(r["status"] == "incomplete" for r in records)
                and row[2] > 0
                for row in report["restart"]["events"]
            )
            and {Path(name).stem for name in names}
            == {f"Lab_{index:04}" for index in range(41, 91)},
            "counter and plan confirmation",
        )
    require(
        len(names) == expected_count
        and {p.name for p in (root / "copies").iterdir()} == names,
        "duplicate names",
    )
    [archive] = (root / "bundle").iterdir()
    inputs = []
    with ZipFile(archive) as z:
        require(
            set(z.namelist()) == names
            and len(z.infolist()) == expected_count
            and z.testzip() is None,
            "ZIP failure",
        )
        for r in records:
            identity = r["id"]
            session = sessions[identity]
            plan = frozen[identity]
            result = session["processing"]
            require(
                not session["history"]
                and plan["planId"] == result["planID"]
                and result["outputDisplayName"] == r["name"] == plan["reservedName"],
                "duplicate processing",
            )
            if "processingId" in plan:
                require(result["id"] == plan["processingId"], "rewritten checkpoint")
            source = m.local(
                workspace / identity, session["sourceName"], session["sourceSHA256"]
            )
            output = m.local(
                workspace / identity, result["outputName"], result["outputSHA256"]
            )
            copy = m.local(root / "copies", r["name"], r["digest"])
            require(
                m.digest(source) == r["source"] == plan["sourceDigest"], "wrong input"
            )
            require(
                m.digest(copy)
                == m.digest(output)
                == hashlib.sha256(z.read(r["name"])).hexdigest()
                != m.digest(source),
                "mismatched delivery",
            )
            inputs.append((r, source, copy))
    fields = 0
    fingerprints = []
    tags = m.independent_tags([p for r, a, b in inputs for p in [a, b]])
    for record, a, b in inputs:
        kind = record["kind"]
        fingerprints.append(v.validate_plan(record, sequential=reviewed))
        changes = m.differences(m.media(a, kind), m.media(b, kind))
        require(not changes, "payload or display change")
        values = record["patch"]["values"]
        if current:
            require(
                values.get("software") == "Studio QA 2.0", "default preset not applied"
            )
        if kind in {"mov", "mp4"}:
            result = m.check_movie(a, b, values, [], tags[a], tags[b], False)
            require(
                set(result["cameraPlacement"]) == {"make", "model"} | m.TRACK
                and v.v.track_tables(a) == v.v.track_tables(b),
                "video track verification",
            )
        else:
            result = m.check_picture(values, [], tags[a], tags[b], False)
        require(set(values) == set(result["fields"]), "incomplete field coverage")
        fields += len(values)
    require(all(r == fingerprints[0] for r in fingerprints), "shared edits drift")
    report["readback"] = dict(
        tracks=True,
        media=expected_count,
        correlated=confirmed,
        studioApplied=sum(
            r["patch"]["values"].get("software") == "Studio QA 2.0" for r in records
        ),
        fields=fields,
        files=expected_count,
        zip=expected_count,
        shared=True,
        zipControls=reviewed,
        confirmedNames=50 if reviewed else 0,
        formats=dict(Counter(r["kind"] for r in records)),
        status=dict(Counter(r["status"] for r in records)),
    )
    (private / "checks.json").write_text(json.dumps(report))
    print("QA_CHECK verified-batch")


def checked_shift(r, originals, tags):
    """Derive clock edits from independently read input, not the Dart plan."""
    index = [originals[f"clock/Frame-{i}.jpg"] for i in range(2)].index(r["source"])
    source_day = ("2024:02:29", "2025:12:31")[index]
    patch = r["patch"]
    values = patch["values"]
    require(
        r["kind"] == "jpeg"
        and r["status"] in {"verified", "incomplete"}
        and not r["rejected"]
        and bool(r["limitations"] or r["unavailable"]) == (r["status"] == "incomplete")
        and v.filename_matches(r["name"], sequential=False),
        "clock edit not verified",
    )
    require(
        patch["removals"] == ["modifyDate"]
        and not set(values).intersection(
            (
                "modifyDate",
                "offsetTime",
                "offsetTimeOriginal",
                "offsetTimeDigitized",
                "latitude",
                "longitude",
                "imageDirection",
                "altitude",
            )
        )
        and values["make"] == "Apple"
        and values["model"] == "iPhone 15 Pro Max"
        and values["lensModel"] == "iPhone 15 Pro Max back triple camera 2.22mm f/2.2"
        and values["focalLength35mm"] == 13
        and values["fNumber"] == 2.2
        and values["focalLength"] == 2.22
        and 40 <= values["iso"] <= 1000
        and "exposureTime" in values
        and "software" in values,
        "unexpected clock edit scope",
    )
    for name, field, time_ in [
        ("DateTimeOriginal", "dateTimeOriginal", "23:12:55"),
        ("CreateDate", "createDate", "23:34:42"),
    ]:
        src = source_day + " " + time_
        require(set(m.tags_for(tags, name).values()) == {src}, "incorrect source time")
        fmt = "%Y:%m:%d %H:%M:%S"
        expected = datetime.strptime(src, fmt) + timedelta(hours=1, seconds=10 * index)
        require(values[field] == expected.strftime(fmt), "wrong shift or spacing")
    return {
        k: x for k, x in values.items() if k not in {"dateTimeOriginal", "createDate"}
    }


def check_custom_pair(multi, originals):
    rows = [r for r in multi if r["group"] == "custom"]
    left, right = (
        originals["custom/" + name] for name in ("a/Pair..A.png", "b/Pair..A.png")
    )
    require(
        left != right
        and len(rows) == 2
        and {r["source"] for r in rows} == {left, right},
        "missing file-specific input",
    )
    require(
        all(r["kind"] == "png" for r in rows)
        and len({r["name"].upper() for r in rows}) == 2,
        "duplicate repaired name",
    )
    by_source = {r["source"]: r["patch"]["values"] for r in rows}
    a, b = by_source[left], by_source[right]
    require(a["iso"] == 2101 and 40 <= b["iso"] <= 1000, "ISO changed on wrong input")
    require(a == dict(b, iso=2101), "non-target field changed in custom pair")


def separate_batches(multi, originals, manifests, workspace, root):
    inputs = []
    require(
        [r["group"] for r in multi]
        == ["odd"] * 2 + ["conflict"] * 4 + ["custom"] * 2 + ["clock"] * 2,
        "wrong consecutive batches",
    )
    for label in ("plan", "processing"):
        require(
            len({r[label] for r in multi if r[label]}) == 10, "reused plan or output"
        )
    for group, sink in (
        ("odd", "copies"),
        ("conflict", "saved"),
        ("custom", "individual"),
        ("clock", "timed"),
    ):
        rows = [r for r in multi if r["group"] == group]
        require(
            Counter(r["source"] for r in rows)
            == Counter(
                value for key, value in originals.items() if key.startswith(group + "/")
            ),
            "wrong batch sources",
        )
        require(
            Counter(r["name"] for r in rows)
            == Counter(f.name for f in (root / sink).iterdir() if f.is_file()),
            "extra delivered copy",
        )
        for r in rows:
            state = manifests[r["id"]]
            output = state["processing"]
            require(
                not state["history"]
                and state["sourceSHA256"] == r["source"]
                and output["outputSHA256"] == r["digest"]
                and output["outputDisplayName"] == r["name"]
                and output["planID"] == r["plan"]
                and output["id"] == r["processing"],
                "stale batch receipt",
            )
            project = workspace / r["id"]
            source = m.local(project, state["sourceName"], r["source"])
            m.local(project, output["outputName"], r["digest"])
            copy = m.local(root / sink, r["name"], r["digest"])
            inputs.append((r, source, copy))
    tags = m.independent_tags([p for _, a, b in inputs for p in (a, b)])
    check_custom_pair(multi, originals)
    profiles = {}
    fields = 0
    conflicting = 0
    for r, a, b in inputs:
        clock = r["group"] == "clock"
        custom = r["group"] == "custom"
        amended = custom and r["source"] == originals["custom/a/Pair..A.png"]
        profile = (
            checked_shift(r, originals, tags[a])
            if clock
            else v.validate_plan(r, expected_iso=2101 if amended else None)
        )
        if custom:
            # Compared individually by source digest, including the ISO scope.
            del profile["iso"]
        require(
            profile == profiles.setdefault(r["group"], profile), "shared values drifted"
        )
        kind = r["kind"]
        require(
            m.digest(a) != m.digest(b)
            and not m.differences(m.media(a, kind), m.media(b, kind)),
            "repeated media changed or untouched",
        )
        values = r["patch"]["values"]
        if kind == "mp4":
            result = m.check_movie(a, b, values, [], tags[a], tags[b], False)
            require(v.v.track_tables(a) == v.v.track_tables(b), "timeline changed")
        else:
            if r["source"] == originals["conflict/different.jpg"]:
                conflicting += 1
                for key, stamp in (
                    ("ModifyDate", "1997:06:14 15:22:01"),
                    ("DateTimeOriginal", "1998:06:14 14:22:01"),
                    ("CreateDate", "1999:06:14 13:22:01"),
                ):
                    require(
                        stamp in m.tags_for(tags[a], key).values()
                        and stamp not in m.tags_for(tags[b], key).values(),
                        "unresolved dates",
                    )
            result = m.check_picture(
                values, r["patch"]["removals"], tags[a], tags[b], False
            )
        require(
            set(result["fields"]) == set(values) | set(r["patch"]["removals"]),
            "unverified repeat field",
        )
        fields += len(values)
    require(conflicting == 1, "missing date control")
    return dict(
        batches=4,
        files=10,
        repaired=2,
        customized=1,
        shifted=4,
        removed=2,
        alternateLens=2,
        fields=fields,
        interrupted=2,
        retained=2,
        conflicting=conflicting,
        unique=True,
        formats=dict(Counter(r["kind"] for r in multi)),
        status=dict(Counter(r["status"] for r in multi)),
    )


def verify_clean_reopen(values, removals, before, after):
    # A tagged fixture must prove deletion (reader.check_picture, field_checks).
    # This recorded project deliberately has no coordinates on either side.
    require(
        set(removals) == {"latitude", "longitude", "altitude", "imageDirection"}
        and values == {"artist": "Creator"},
        "unexpected re-edit",
    )
    result = m.check_picture(values, [], before, after, False)
    for key in removals:
        for tags in (before, after):
            for suffix in ("", "Ref"):
                require(
                    not m.tags_for(tags, m.IMAGE_TAGS[key] + suffix),
                    "unexpected location tag",
                )
        result["fields"][key] = "absent in both"
    return result


def verify_single_retry(db, root, manifests, record):
    current = manifests[record["id"]]
    result = current["processing"]
    plan = result["planID"]
    rows = db.execute(
        """SELECT p.body, a.body, r.body FROM plans p
        JOIN attempts a ON p.id=a.id JOIN prepared r ON p.id=r.id
        WHERE p.id=?""",
        (plan,),
    ).fetchall()
    require(len(rows) == 1 and not current["history"], "retried plan ambiguity")
    frozen, attempt, receipt = map(json.loads, rows[0])
    require(
        type(attempt) is int
        and attempt == 4
        and receipt == {"id": record["processing"], "digest": record["digest"]}
        and frozen["session"] == record["id"]
        and frozen["name"] == record["name"]
        and frozen["source"] == record["source"]
        and frozen["automaticSave"] is False
        and not any((root.parents[2] / "Documents" / "Processed Media").iterdir())
        and (root / "held-name").read_bytes() == b"Reserved by another copy"
        and (root / "substituted").read_bytes() == b"Disposable substituted bytes"
        and not (root / "held-input").exists(),
        "retry lost the reviewed identity or touched a competing file",
    )
    outputs = list((root.parent / "MediaWorkspace2" / record["id"]).glob("output-*"))
    require(
        len(outputs) == 1 and m.digest(outputs[0]) == record["digest"],
        "unexpected retry residue",
    )
    expected = record["processing"] + "-files"
    saved = [
        (key, d)
        for key, body in db.execute("SELECT id,body FROM deliveries")
        if (d := json.loads(body))["id"] == record["processing"] or key == expected
    ]
    require(
        len(saved) == 1
        and saved[0][0] == expected
        and saved[0][1]["id"] == record["processing"]
        and saved[0][1]["kind"] == "files"
        and saved[0][1]["state"] == "saved",
        "unexpected confirmation after recovery",
    )
    return dict(attempts=attempt, confirmed=1, unchanged=True, retained=1)


def verify_series(private, root, workspace):
    report = observe(private, root)
    require(report["workflows"]["events"][-1][1] == "complete", "driver stopped early")
    events = [row[1] for row in report["workflows"]["events"]]
    require(series_checks(events), "missing or repeated camera or readback check")
    originals = json.loads((root / "expected.json").read_bytes())
    for label, expected in originals.items():
        require(m.digest(root / label) == expected, "source changed during session")
    records = json.loads((root / "series.json").read_bytes())
    multi = json.loads((root / "multi.json").read_bytes())
    require(
        [row["group"] for row in records] == ["video", "removal", "partial", "reopen"]
        and records[3]["id"] == records[1]["id"]
        and records[3]["digest"] != records[1]["digest"],
        "missing workflow",
    )
    db_path = m.local(workspace, "workspace-v2.sqlite")
    with sqlite3.connect(db_path.as_uri() + "?mode=ro", uri=True) as db:
        require(
            db.execute("PRAGMA integrity_check").fetchone() == ("ok",),
            "invalid journal",
        )
        manifests = {
            key: json.loads(body)
            for key, body in db.execute("SELECT id,body FROM manifests")
        }
        retried = verify_single_retry(db, root, manifests, records[2])
    require(
        set(manifests) == {r["id"] for r in records + multi} and len(manifests) == 13,
        "unexpected project",
    )
    expected_sources = {
        "video": "video/Motion.mp4",
        "partial": "partial/Canvas.png",
        "removal": "removal/Archive.jpg",
        "reopen": "removal/Archive.jpg",
    }
    require(len(list((root / "solo").iterdir())) == 4, "duplicate output")
    results = {}
    for r in records:
        name = r["group"]
        summary = manifests[r["id"]]
        # After restoring the first version the newer export must still
        # exist in history, backed by the exact bytes that reached Files.
        output = summary["history"][0] if name == "reopen" else summary["processing"]
        require(
            len(summary["history"]) == int(name in ("reopen", "removal"))
            and output["id"] == r["processing"]
            and output["outputDisplayName"] == r["name"],
            "unplanned versions",
        )
        a = m.local(workspace / r["id"], summary["sourceName"], r["source"])
        m.local(workspace / r["id"], output["outputName"], r["digest"])
        b = m.local(root / "solo", r["name"], r["digest"])
        require(
            m.digest(a)
            == originals[expected_sources[name]]
            == summary["sourceSHA256"]
            != m.digest(b)
            == output["outputSHA256"],
            "source-output mismatch",
        )
        kind = r["kind"]
        values, removals = r["patch"]["values"], r["patch"]["removals"]
        require(
            not m.differences(m.media(a, kind), m.media(b, kind)), "failed preservation"
        )
        tags = m.independent_tags([a, b])
        require(
            not r["rejected"] and r["status"] in {"verified", "incomplete"},
            "accepted invalid proof",
        )
        if name == "video":
            require(
                kind == "mp4" and values["software"] == "Studio 2.0",
                "missing manual change",
            )
            v.validate_plan(r)
            result = m.check_movie(a, b, values, removals, tags[a], tags[b], False)
            require(v.v.track_tables(a) == v.v.track_tables(b), "changed timeline")
        else:
            if name == "reopen":
                require(
                    kind == "jpeg"
                    and values == {"artist": "Creator"}
                    and set(removals)
                    == {"latitude", "longitude", "altitude", "imageDirection"},
                    "missed privacy or credit",
                )
                for field, value in (
                    ("Make", "Lab"),
                    ("Model", "Atlas"),
                    ("Software", "Draft"),
                    ("Orientation", 6),
                ):
                    require(
                        value in m.tags_for(tags[a], field).values()
                        and value in m.tags_for(tags[b], field).values(),
                        "source defaults changed",
                    )
                require(
                    "Test" in m.tags_for(tags[a], "Artist").values()
                    and "Creator" in m.tags_for(tags[b], "Artist").values(),
                    "lost credit",
                )
            elif name == "removal":
                require(
                    kind == "jpeg" and not values and removals == ["software"],
                    "unplanned removal",
                )
                for field, value in (
                    ("Make", "Lab"),
                    ("Model", "Atlas"),
                    ("Artist", "Test"),
                    ("Orientation", 6),
                ):
                    require(
                        value in m.tags_for(tags[a], field).values()
                        and value in m.tags_for(tags[b], field).values(),
                        "lost retained field",
                    )
            else:
                require(
                    kind == "png" and not removals and not m.tags_for(tags[a], "Model"),
                    "missing screen",
                )
                v.validate_plan(r)
                require(
                    values["dateTimeOriginal"].startswith("2024:02:29 09:15:"),
                    "lost custom calendar or minutes",
                )
                require(
                    all(
                        values.get(key) == value
                        for key, value in {
                            "artist": "Studio",
                            "copyright": "Lab",
                            "description": "First screenshot",
                            "comments": "Été 検証",
                        }.items()
                    ),
                    "unplanned PNG edits",
                )
            result = (
                verify_clean_reopen(values, removals, tags[a], tags[b])
                if name == "reopen"
                else m.check_picture(values, removals, tags[a], tags[b], False)
            )
        require(
            set(result["fields"]) == set(values) | set(removals), "unverified field"
        )
        results[name] = dict(
            kind=kind,
            status=r["status"],
            fields=len(values),
            removed=0 if name == "reopen" else len(removals),
            alreadyAbsent=len(removals) if name == "reopen" else 0,
            preserved=True,
        )
    report["readback"] = dict(
        files=len(records) + len(multi),
        media=len(records) + len(multi),
        versionRestored=True,
        retry=retried,
        rejected=2,
        workflows=results,
        manualPNG=4,
        repeated=separate_batches(multi, originals, manifests, workspace, root),
    )
    (private / "checks.json").write_text(json.dumps(report))
    print("QA_CHECK verified-consecutive")


if __name__ == "__main__":
    device, app, step = sys.argv[1:]
    require(
        os.environ.get("EDITOR_CI_HOST") == "github-hosted"
        and os.environ.get("EDITOR_REMOTE_QA") == "1"
        and os.environ.get("QA_LANE")
        in ("simulator", "series", "interruption", "upgrade", "profile"),
        "disposable Simulator only",
    )
    sim = ["xcrun", "simctl"]
    private = Path(os.environ["QA_PRIVATE"])
    data = Path(run(*sim, "get_app_container", device, app, "data")).resolve(
        strict=True
    )
    require(
        f"/CoreSimulator/Devices/{device}/data/Containers/Data/Application/"
        in str(data),
        "unexpected application container",
    )
    base = data / "Library/Application Support"
    root = base / "UserInterfaceLab"
    if step == "seed":
        legacy = base / "NativeMediaSessions"
        legacy.mkdir(parents=True)
        (legacy / "editor-state.json").write_text(
            json.dumps(
                dict(
                    schemaVersion=1,
                    automaticSave=False,
                    appearance="dark",
                    queue=[],
                    selection=[],
                    presets=[],
                )
            )
        )
        if os.environ["QA_LANE"] == "profile":
            resources.confirm_target(device)
        corpus(root, total=100 if os.environ["QA_LANE"] == "profile" else 50)
    elif step == "verify":
        independent(private, root, base / "MediaWorkspace2")
    elif step == "verify-series":
        verify_series(private, root, base / "MediaWorkspace2")
    elif step in {"checkpoint", "restart", "workflows", "profile"}:
        drive(sim, app, private, root, step)
    else:
        raise ValueError("Unknown stage")
