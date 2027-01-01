"""Python 3.12 · picker_outputs.py · Independently verify real UI deliveries in a disposable simulator."""

import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
from collections import Counter
from contextlib import closing
from pathlib import Path
from uuid import UUID

import numpy as np
import verify as v

m = v.m
require = m.require


def require_movie_preview(shots, phase):
    # The Lab movie starts black, then shows a mint rectangle on purple.
    # Observe the captured UI, independently of the app's preview path.
    names = ["summary"] if phase == "inspector" else ["editor", "review"]
    for name in names:
        with m.Image.open(shots / f"{phase}-{name}.png") as image:
            rgb = image.convert("RGB").resize((270, 580))
        r, g, b = np.asarray(rgb, dtype=np.int16)[70:245].transpose(2, 0, 1)
        purple = (
            (b - r > 48) & (b - g > 46) & (r > 35) & (r < 125) & (g > 28) & (g < 110)
        )
        mint = (
            (g - r > 60) & (g - b > 22) & (r > 50) & (r < 153) & (b > 126) & (b < 228)
        )
        require(
            purple.sum() > 100 and mint.sum() > 100, f"missing {phase}-{name} preview"
        )
    return len(names)


def version_rows(sessions, phase):
    # The private pin is applied to the original Files project. Require
    # the earlier, delivered copy to survive byte-for-byte as history.
    if phase != "pins":
        return sessions
    rows = []
    for key, rec in sessions:
        if rec["origin"] != "Files":
            rows.append((key, rec))
            continue
        require(len(rec["history"]) == 1, "missing prior Files copy")
        prior = rec["history"][0]
        current = rec["processing"]
        require(
            current
            and prior["id"] != current["id"]
            and prior["outputSHA256"] != current["outputSHA256"]
            and prior["planID"] != current["planID"]
            and not {"latitude", "longitude"}.intersection(
                prior["metadataPatch"]["values"]
            )
            and {"latitude", "longitude"}.issubset(current["metadataPatch"]["values"]),
            "unplanned earlier or replacement location",
        )
        rows.extend(
            (key, dict(rec, processing=output, history=[]))
            for output in (prior, current)
        )
    require(len(rows) == len(sessions) + 1, "unexpected pinned project count")
    return rows


def recipe_fixture():
    return {
        "document": "presets",
        "version": 1,
        "items": [
            dict(
                schemaVersion=1,
                id="C3A56679-03A0-489F-99DA-2AD64C64CC91",
                name="Quiet Morning",
                folder="Studio",
                favorite=True,
                patch=dict(values={"iso": 400, "artist": "Café"}, removals=[]),
            ),
            dict(
                schemaVersion=1,
                id="532BA5BB-FD09-405D-9019-20F82E22B3DF",
                name="Evening",
                patch=dict(values={"iso": 800}, removals=["artist"]),
            ),
        ],
    }


def recipe_bytes():
    return json.dumps(recipe_fixture(), ensure_ascii=False).encode("utf8")


def inspect_recipes(data, external):
    planted = m.local(external, "RecipeKit.json")
    require(planted.read_bytes() == recipe_bytes(), "modified preset source")
    exports = [
        file
        for d in [data / "Documents", external]
        for file in d.rglob("Metadata-Presets*.json")
    ]
    require(
        len(exports) == 1 and exports[0].name == "Metadata-Presets.json",
        "expected one preset export",
    )
    result = json.loads(m.local(exports[0].parent, exports[0].name).read_bytes())
    expected = recipe_fixture()

    def canonical(value):
        return json.dumps(value, sort_keys=True, allow_nan=False)

    require(canonical(result) == canonical(expected), "unreviewed preset file contents")
    store = data / "Library/Application Support/MediaWorkspace2"
    database = m.local(store, "workspace-v2.sqlite")
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
        require(
            db.execute("PRAGMA integrity_check").fetchone() == ("ok",), "preset store"
        )
        rows = [
            (k, json.loads(value))
            for k, value in db.execute("SELECT id,body FROM presets ORDER BY id")
        ]
    require([str(k) for k, _ in rows] == ["0", "1", "2", "3"], "lost or extra preset")
    require(len({UUID(item["id"]) for _, item in rows}) == 4, "duplicate preset id")
    for n, (_, item) in enumerate(rows):
        wanted = expected["items"][n % 2].copy()
        if n >= 2:
            wanted.update(name=wanted["name"] + " (2)", id=item["id"])
        require(canonical(item) == canonical(wanted), "changed persisted recipe")
    require(not list((data / "tmp").rglob("Metadata-Presets.json")), "stale export")
    return dict(unchanged=True, exports=1, items=2, stored=4, renamed=2, clean=True)


def recovery_plan(inputs):
    # Two interruptions with valid frozen patches but no surviving private media.
    # This is the prior editor's documented import format. No Apple database is touched.
    rows = []
    for i, (kind, source, values) in enumerate(
        [
            ("PNG", "Canvas.png", dict(artist="Morning", iso=250)),
            ("MP4", "Motion.mp4", dict(artist="Evening", make="Sample")),
        ]
    ):
        rows.append(
            dict(
                sessionId=f"31F08FC1-F90D-4C4C-88CA-57166D91242{i}",
                planId=f"51F08FC1-F90D-4C4C-88CA-57166D91242{i}",
                status="interrupted",
                reservedName=f"IMG_630{i}.{kind}",
                sourceDigest=m.digest(m.local(inputs, source)),
                patch=dict(values=values, removals=[]),
                automaticSave=False,
                attempt=1,
            )
        )
    return dict(
        schemaVersion=1,
        automaticSave=False,
        appearance="light",
        queue=rows,
        selection=[],
        presets=[],
    )


def disconnect(data, lab):
    support = data / "Library/Application Support"
    require(not (support / "MediaWorkspace2").exists(), "unexpected workspace")
    legacy = support / "NativeMediaSessions"
    legacy.mkdir(parents=True)
    with (legacy / "editor-state.json").open("x", encoding="utf8") as f:
        json.dump(recovery_plan(lab / "picker"), f)


def recovery_rows(original, jobs, manifests):
    require(len(original) == len(jobs) == len(manifests) == 2, "missing or extra jobs")
    seen = set()
    for prior, row, origin in zip(
        original, jobs, ["Files", "Photos original"], strict=True
    ):
        k = row["sessionId"]
        processed = manifests[k]["processing"]
        require(
            row["status"] == "completed"
            and k not in seen
            and row["attempt"] == 1
            and row["processingId"] == processed["id"]
            and row.get("automaticSave") is False
            and k != prior["sessionId"]
            and row["planId"] != prior["planId"]
            and processed["planID"] == row["planId"]
            and manifests[k]["id"] == k
            and manifests[k]["origin"] == origin
            and not manifests[k]["history"]
            and not manifests[k].get("reconnectedFrom")
            and row["reservedName"]
            == prior["reservedName"]
            == processed["outputDisplayName"]
            and row["patch"] == prior["patch"] == processed["metadataPatch"]
            and row["sourceDigest"]
            == prior["sourceDigest"]
            == manifests[k]["sourceSHA256"]
            and not processed.get("autoExportFolder")
            and processed["integrity"]["status"] in {"verified", "incomplete"},
            "recovery receipt changed the plan",
        )
        seen.add(k)


def inspect_reconnected(data, lab, external):
    base = data / "Library/Application Support"
    seeds = lab / "picker"
    original = recovery_plan(seeds)
    require(
        json.loads((base / "NativeMediaSessions/editor-state.json").read_bytes())
        == original,
        "prior state changed",
    )
    store = base / "MediaWorkspace2"
    database = m.local(store, "workspace-v2.sqlite")
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
        require(
            db.execute("PRAGMA integrity_check").fetchone() == ("ok",),
            "recovery journal",
        )
        require(
            db.execute("SELECT COUNT(*) FROM deliveries").fetchone() == (0,),
            "unrequested delivery",
        )
        require(
            db.execute("SELECT COUNT(*) FROM prepared").fetchone() == (2,),
            "output count",
        )
        jobs = [
            json.loads(row[0])
            for row in db.execute("SELECT body FROM jobs ORDER BY id")
        ]
        manifests = {
            k: json.loads(b) for k, b in db.execute("SELECT id,body FROM manifests")
        }
    rows = original["queue"]
    recovery_rows(rows, jobs, manifests)
    n = 0
    for index, (seed, alias, kind) in enumerate(
        [("Canvas.png", "TestCard.png", "png"), ("Motion.mp4", "TestFilm.mp4", "mp4")]
    ):
        row = rows[index]
        m.local(external, alias, row["sourceDigest"])
        m.local(data / "Documents", seed, row["sourceDigest"])
        key = jobs[index]["sessionId"]
        record = manifests[key]
        edited = record["processing"]
        source = m.local(store / key, record["sourceName"], row["sourceDigest"])
        file = m.local(store / key, edited["outputName"], edited["outputSHA256"])
        require(
            m.digest(source) != m.digest(file)
            and not m.differences(m.media(source, kind), m.media(file, kind)),
            "media changed",
        )
        tags = m.independent_tags([source, file])
        args = (row["patch"]["values"], [], tags[source], tags[file], False)
        if kind == "mp4":
            result = m.check_movie(source, file, *args)
            require(v.v.track_tables(source) == v.v.track_tables(file), "track changed")
        else:
            result = m.check_picture(*args)
        require(set(result["fields"]) == set(row["patch"]["values"]), "restored tags")
        n += len(result["fields"])
    require(not list((data / "Documents").rglob("IMG_*")), "unsolicited auto save")
    return dict(
        imports=2,
        processed=2,
        fields=n,
        originals=2,
        unchanged=True,
        plansRestored=2,
        deliveries=0,
    )


def inspect(data, lab, phase, external):
    # The last-used folder selected by the public Save sheet can be either
    # container. The source must survive and exactly one delivery must exist.
    def saved_copy(name, expected):
        targets = [d for d in (docs, external) if (d / name).is_file()]
        require(len(targets) == 1, "missing or duplicate export")
        m.local(targets[0], name, expected)

    store = data / "Library/Application Support/MediaWorkspace2"
    database = m.local(store, "workspace-v2.sqlite")
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
        require(
            db.execute("PRAGMA integrity_check").fetchone() == ("ok",),
            "journal failure",
        )
        ledger = [
            (key, json.loads(body))
            for key, body in db.execute("SELECT id,body FROM deliveries")
        ]
        sessions = [
            (k, json.loads(b)) for k, b in db.execute("SELECT id,body FROM manifests")
        ]
    project_count = len(sessions)
    sessions = version_rows(sessions, phase)
    expected_rows = {}
    for _, record in sessions:
        processed = record.get("processing")
        if not processed:
            continue
        out = processed["id"]
        if processed.get("autoExportFolder"):
            expected_rows[out, "automatic"] = "saved"
        if phase in ("documents", "photos") and record["origin"] == "Files":
            expected_rows[out, "share"] = "canceled"
            expected_rows[out, "files"] = "saved"
        if phase in ("inspector", "movie", "pins"):
            if record["origin"] == "Photos original":
                expected_rows[out, "files"] = "saved"
            elif "latitude" not in processed["metadataPatch"]["values"]:
                expected_rows[out, "photos"] = "saved"
    confirmations = set()
    attempts = set()
    for key, row in ledger:
        pair = (row["id"], row["kind"])
        require(
            key == "-".join(pair) and expected_rows.pop(pair, None) == row["state"],
            "unmatched journal state",
        )
        if pair[1] != "automatic":
            receipt = UUID(row["receipt"])
            attempt = UUID(row["attempt"])
            require(
                receipt not in confirmations and attempt not in attempts,
                "replayed provider result",
            )
            confirmations.add(receipt)
            attempts.add(attempt)
    require(
        not expected_rows and not confirmations.intersection(attempts),
        "incomplete save journal",
    )
    samples = {"png": lab / "picker/Canvas.png", "mp4": lab / "picker/Motion.mp4"}
    docs = data / "Documents"
    m.local(external, "TestCard.png", m.digest(samples["png"]))
    for p in samples.values():
        m.local(docs, p.name, m.digest(p))
    origins = Counter((r["origin"], r["inspection"]["kind"]) for _, r in sessions)
    # Isolate the two tests even if the prior Files picker did not finish.
    # A successful Files proof still requires its project to survive relaunch.
    verified_files = (
        "documents" in json.loads((lab / "checks.json").read_bytes())
        if (lab / "checks.json").exists()
        else False
    )
    automatic = set()
    pins = 0
    if phase in ("pins", "movie", "inspector"):
        m.local(external, "TestFilm.mp4", m.digest(samples["mp4"]))
        expected = {("Files", "png"): (2 if phase == "pins" else 1)}
        if phase != "inspector":
            expected[("Photos original", "mp4")] = 1
    elif phase == "photos":
        prior = [(k, rec) for k, rec in sessions if rec["origin"] == "Files"]
        require(
            len(prior) == 1 if verified_files else len(prior) <= 1,
            "prior project count",
        )
        for k, rec in prior:
            require(
                rec["id"] == k and rec["inspection"]["kind"] == "png",
                "unexpected prior project",
            )
            result = rec.get("processing")
            if verified_files:
                require(result and not rec["history"], "lost prior result")
                saved_copy(result["outputDisplayName"], result["outputSHA256"])
            if result and result.get("autoExportFolder"):
                automatic.add(result["outputDisplayName"])
                m.local(
                    docs / "Processed Media",
                    result["outputDisplayName"],
                    result["outputSHA256"],
                )
        sessions = [(k, rec) for k, rec in sessions if rec["origin"] != "Files"]
        origins = Counter((r["origin"], r["inspection"]["kind"]) for _, r in sessions)
        expected = {("Photos original", "png"): 1, ("Photos original", "mp4"): 1}
    else:
        expected = {("Files", "png"): 1}
    require(origins == expected, "missing or extra picker results")
    known = len(automatic)
    outputs = set(automatic)
    from_album = []
    checked = 0
    counts = Counter()
    for k, rec in sessions:
        kind = rec["inspection"]["kind"]
        seed = samples[kind]
        require(
            rec["id"] == k and not rec["history"] and rec["processing"],
            "processing count",
        )
        result = rec["processing"]
        require(result["planID"], "missing delivery plan")
        source = m.local(store / k, rec["sourceName"], rec["sourceSHA256"])
        edited = m.local(store / k, result["outputName"], result["outputSHA256"])
        require(
            m.digest(source) == m.digest(seed) != m.digest(edited),
            "picker changed the input",
        )
        name = result["outputDisplayName"]
        require(name not in outputs, "overwritten auto copy")
        outputs.add(name)
        if result["integrity"]["status"] == "verified":
            require(bool(result.get("autoExportFolder")), "missing verified copy")
            m.local(docs / "Processed Media", name, m.digest(edited))
            automatic.add(name)
        else:
            require(
                not result.get("autoExportFolder")
                and not (docs / "Processed Media" / name).exists(),
                "premature publication",
            )
        if (phase == "documents" and rec["origin"] == "Files") or (
            phase in ("movie", "pins") and rec["origin"] == "Photos original"
        ):
            saved_copy(name, m.digest(edited))
        proof = result["integrity"]
        counts[proof["status"]] += 1
        patch = result["metadataPatch"]
        partial = patch
        if phase == "pins" and {"latitude", "longitude"} & patch["values"].keys():
            pair = patch["values"]
            expected_pin = re.findall(
                r"PICKED_DIGEST ([a-f0-9]{64})",
                (lab / "pin.log").read_text(errors="replace"),
            )
            label = f"{pair['latitude']:.6f}, {pair['longitude']:.6f}"
            require(
                [hashlib.sha256(label.encode()).hexdigest()] == expected_pin,
                "pin changed during review",
            )
            partial = {
                **patch,
                "values": {
                    k: x for k, x in pair.items() if k not in {"latitude", "longitude"}
                },
            }
            pins += 1
        compare = v.validate_plan(
            dict(
                patch=partial,
                name=name,
                kind=kind,
                unavailable=[
                    c["name"] for c in proof["checks"] if c["status"] == "notChecked"
                ],
                rejected=[
                    c["name"]
                    for c in proof["checks"]
                    if c["status"] in ("failed", "warning")
                ],
                limitations=proof["limitations"],
                status=proof["status"],
            )
        )
        if rec["origin"] == "Photos original":
            from_album.append(compare)
        require(
            not m.differences(m.media(source, kind), m.media(edited, kind)),
            "media changed",
        )
        tags = m.independent_tags([source, edited])
        args = (patch["values"], patch["removals"], tags[source], tags[edited], False)
        if kind == "mp4":
            checks = m.check_movie(source, edited, *args)
            require(
                v.v.track_tables(source) == v.v.track_tables(edited), "track changed"
            )
        else:
            checks = m.check_picture(*args)
        require(set(checks["fields"]) == set(patch["values"]), "missing edited tags")
        checked += len(checks["fields"])
    if phase == "pins":
        require(pins == 1, "pin lost or unexpectedly attached")
    if phase == "photos":
        require(len(from_album) == 2 and from_album[0] == from_album[1], "mixed plan")
    require(
        {p.name for p in (docs / "Processed Media").glob("IMG_*")} == automatic,
        "unexpected publication",
    )
    if phase in ("pins", "movie", "inspector"):
        saved = [p for d in (external, docs) for p in d.glob("IMG*") if p.is_file()]
        require(len(saved) == int(phase != "inspector"), "unexpected delivery count")
    return dict(
        confirmedHandoffs=len(confirmations),
        imports=len(sessions) if phase != "pins" else project_count,
        retainedVersions=int(phase == "pins"),
        checkedCopies=len(sessions),
        fromLibrary=len(from_album),
        fields=checked,
        pins=pins,
        manualFiles=int(phase in ("documents", "movie", "pins")),
        automatic=len(automatic) - known,
        verifiedOriginals=len({key for key, _ in sessions}),
        status=dict(counts),
    )


if __name__ == "__main__":
    device, app, phase = sys.argv[1:]
    require(
        os.environ["EDITOR_CI_HOST"] == "github-hosted"
        and os.environ["EDITOR_REMOTE_QA"] == "1"
        and phase
        in (
            "documents",
            "photos",
            "pins",
            "inspector",
            "movie",
            "recipes",
            "disconnect",
            "reconnect",
        ),
        "disposable only",
    )
    root = Path(
        subprocess.check_output(
            ["xcrun", "simctl", "get_app_container", device, app, "data"],
            text=True,
            timeout=30,
        ).strip()
    ).resolve(strict=True)
    require(
        f"/CoreSimulator/Devices/{device}/data/Containers/Data/Application/"
        in str(root),
        "sandbox required",
    )
    private = Path(os.environ["QA_PRIVATE"])
    summary = private / "checks.json"
    info = json.loads(summary.read_bytes()) if summary.exists() else {}
    other = Path(
        subprocess.check_output(
            [
                "xcrun",
                "simctl",
                "get_app_container",
                device,
                "io.local.fixture.PickerControl",
                "data",
            ],
            text=True,
            timeout=30,
        ).strip()
    ).resolve(strict=True)
    require(
        other != root
        and f"/CoreSimulator/Devices/{device}/data/Containers/Data/Application/"
        in str(other),
        "separate fixture container required",
    )
    if phase == "disconnect":
        disconnect(root, private)
    elif phase == "reconnect":
        info[phase] = inspect_reconnected(root, private, other / "Documents")
    elif phase == "recipes":
        info[phase] = inspect_recipes(root, other / "Documents")
    else:
        info[phase] = inspect(root, private, phase, other / "Documents")
    if phase in ("inspector", "movie"):
        info[phase]["previewChecks"] = require_movie_preview(
            private.parent / "qa-public" / "screens", phase
        )
    summary.write_text(json.dumps(info))
    print("QA_CHECK", phase + "-readback")
