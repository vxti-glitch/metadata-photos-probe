"""Python 3.12 · measure.py · Narrow summaries, no dump of identifiers or signing contents."""

import json
import os
import re
import sqlite3
from pathlib import Path

from plan import DISPLAYS

private = Path(os.environ["QA_PRIVATE"])
source = Path(os.environ["QA_LAB"])


def txt(path):
    return path.read_text(errors="replace") if path.exists() else ""


def read(name):
    return txt(private / (name + ".log"))


match = re.search(
    r"Simulator only: (iPhone [a-zA-Z0-9 ()]+), com.apple.CoreSimulator.SimRuntime.iOS-([\d-]+)",
    read("selection"),
)
if not match:
    raise ValueError("Unknown selection")
info = json.loads(read("flutter-info"))
signature = read("signature")
native = txt(source / "native-tests.log")
summary = {
    "model": match[1],
    "runtime": match[2].replace("-", "."),
    "flutter": {
        k: info.get(k)
        for k in (
            "frameworkVersion",
            "frameworkRevision",
            "dartSdkVersion",
            "engineRevision",
        )
    },
    "codeSign": {
        "adhoc": "Signature=adhoc" in signature,
        "identity": "Identifier=com.vxtiglitch.metadataeditor" in signature,
        "hasApplicationIdentifier": "application-identifier" in signature,
        "hasKeychainGroup": "keychain-access-groups" in signature,
    },
    "readback": len(re.findall(r"EDITOR_PHOTOS \S+ reimported", native)),
    "launchProbe": "EDITOR_LIBRARY_ACCESS_OK" in read("library"),
    "fixtures": list(map(int, re.findall(r"EDITOR_FIXTURES_OK (\d+)", native))),
    "workspaceChecks": (
        "EDITOR_CHANNELS_OK invalid=63 diagnostics=1 marker=1 observations=2" in native
        and "EDITOR_INPUTS_OK rejected=17" in native
        and "EDITOR_CLEANUP_OK inspection=2" in native
        and "EDITOR_TAGS_OK transferred=7" in native
    ),
    "editorFlow": [
        list(map(int, r))
        for r in re.findall(
            r"EDITOR_FLOW_OK single=(\d+) mixed=(\d+) recovery=(\d+) files=(\d+) zip=(\d+)",
            native,
        )
    ],
}
if os.environ.get("QA_VIEW_CLOCK"):
    raw = txt(Path(os.environ["QA_VIEW_CLOCK"]))
    samples = json.loads(raw) if raw else []
    if len(samples) > 60 or not all(
        len(row) == 7
        and all(type(x) is int for x in row)
        and 0 <= row[0] < 100000
        and set(row[1:]) <= {0, 1}
        for row in samples
    ):
        raise ValueError("Unexpected launch measurements")
    summary["launchViews"] = samples
    display = txt(Path(os.environ["QA_VIEW_CLOCK"]).with_name("editor-display.json"))
    traits = json.loads(display) if display else []
    if traits not in list(DISPLAYS.values()):
        raise ValueError("Unexpected simulator appearance or text size")
    summary["display"] = traits
    library = Path(os.environ["QA_VIEW_CLOCK"]).parents[1]
    db = library / "Application Support/MediaWorkspace2/workspace-v2.sqlite"
    summary["rangesStored"] = False
    if db.is_file():
        with sqlite3.connect(db.as_uri() + "?mode=ro", uri=True) as conn:
            row = conn.execute("SELECT body FROM settings WHERE id='editor'").fetchone()
            if row:
                summary["rangesStored"] = (
                    json.loads(row[0]).get("preferences", {}).get("useLastRanges")
                    is True
                )
if (private / "providers.json").is_file():
    summary["providers"] = json.loads((private / "providers.json").read_bytes())
if (private / "process.json").is_file():
    summary["process"] = json.loads((private / "process.json").read_bytes())
(private / "metrics.json").write_text(json.dumps(summary))
if os.environ["QA_MODE"] in {"Driven", "Workflows", "Performance"}:
    from line_coverage import driven_coverage

    directory = Path(os.environ["QA_DEVICE_APP"])
    binary = directory / "Runner.debug.dylib"
    if not binary.is_file():
        binary = directory / "Runner"
    lanes = {
        "Driven": ["checkpoint", "restart"],
        "Performance": ["profile"],
        "Workflows": ["workflows"],
    }
    stages = (
        ["restart"]
        if os.environ["QA_LANE"] == "upgrade"
        else lanes[os.environ["QA_MODE"]]
    )
    ios = driven_coverage(private, binary, stages)
    (private / "ios-coverage.json").write_text(json.dumps(ios))
elif os.environ["QA_MODE"] in {
    "Simulator",
    "Workspace",
    "Places",
    "Presentation",
    "Reconnect",
    "Documents",
    "Visual",
    "Keychain",
    "Pickers",
    "Admission",
}:
    from line_coverage import simulator

    ios = {"Runner": simulator(private)}
    (private / "ios-coverage.json").write_text(json.dumps(ios))
    if not ios["Runner"]["covered"]:
        raise ValueError("Missing app Swift coverage")
if (
    os.environ["QA_MODE"]
    not in (
        "Admission",
        "Workspace",
        "Documents",
        "Reconnect",
        "PickerControl",
        "Driven",
        "Workflows",
        "Visual",
        "Performance",
        "Keychain",
    )
    and not summary["launchProbe"]
) or not summary["codeSign"]["identity"]:
    raise ValueError("Missing simulator proof")
if os.environ["QA_MODE"] == "PickerControl":
    for mode in ("external", "duplicate", "direct", "inplace"):
        if "QA_CHECK opened-control" not in read(mode):
            raise ValueError("System selection not confirmed " + mode)
