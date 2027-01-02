"""Deliberately wrong copies. Never edit the checkout, install an app or contact a provider."""

import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import local
import pc_budget

# One small substitution per experiment. Unchanged controls run before and after.
CASES = [
    ("roundoff", "metadata_patch", "scale * 2e-15", "scale * 0", "randomized_contract"),
    (
        "overwide",
        "metadata_patch",
        "scale * 2e-15",
        "scale * 0.01",
        "randomized_contract",
    ),
    (
        "outside-iso",
        "camera_profiles",
        "'iso': isoMin + random.nextInt(isoMax - isoMin + 1)",
        "'iso': isoMax + 1",
        "advanced_generation",
    ),
    (
        "cache-pin",
        "editor_controller",
        "_persist(ranges: settings.withoutLocation())",
        "_persist(ranges: settings)",
        "advanced_generation",
    ),
    (
        "retain-gps",
        "editor_controller",
        "nextRanges.withoutLocation().toMap()",
        "nextRanges.toMap()",
        "advanced_generation",
    ),
    (
        "movie-date",
        "metadata_dates",
        "DateTime.parse(x).isAtSameMomentAs(DateTime.parse(y))",
        "x.isNotEmpty && y.isNotEmpty",
        "movie_header_dates",
    ),
    (
        "counter",
        "workspace/filenames",
        "(start + index).toString()",
        "(start + index + 1).toString()",
        "filename",
    ),
    (
        "recovery-id",
        "workspace/recovery",
        "requireIdentity && planId != null && output.planId != planId",
        "requireIdentity && planId != null && output.planId == planId",
        "receipt_isolation",
    ),
    (
        "batch-cap",
        "workspace/batch_execution",
        "ids.length > 100",
        "ids.length >= 100",
        "qa/precision_recovery.dart",
    ),
    (
        "stale-import",
        "editor_controller",
        "if (raw == null || !_current(generation)) return;",
        "if (raw == null) return;",
        "preset_interchange",
    ),
    (
        "preset-pin",
        "workspace/presets",
        "if (rec?.settings.latitude != null) ...linkedLocationFields,",
        "",
        "preset_interchange",
    ),
    (
        "handoff",
        "workspace/delivery_actions",
        "row.outcome != expected ||",
        "row.outcome == expected ||",
        "handoff_consistency",
    ),
]


def suite(n):
    return "test/" + (n if n.endswith(".dart") else n + "_test.dart")


def copy_snapshot(sandbox):
    paths = (
        subprocess.check_output(
            [
                "git",
                "ls-files",
                "-z",
                "--",
                "editor/lib",
                "editor/assets",
                "editor/test",
                "editor/pubspec.yaml",
                "editor/pubspec.lock",
                "editor/analysis_options.yaml",
            ],
            cwd=local.ROOT,
        )
        .decode()
        .strip("\0")
        .split("\0")
    )

    def digest(p):
        return hashlib.sha256(p.read_bytes()).digest()

    originals = {}
    for name in paths:
        p = local.ROOT / name
        dest = sandbox / name
        if (
            not p.resolve().is_relative_to(local.EDITOR.resolve())
            or p.is_symlink()
            or not p.is_file()
        ):
            raise ValueError(name)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(p, dest)
        originals[name] = digest(p)

    def intact():
        return all(
            digest(sandbox / name) == value == digest(local.ROOT / name)
            for name, value in originals.items()
        )

    if not intact():
        raise RuntimeError("Snapshot changed")
    return intact


def run(out):
    if out.is_relative_to(local.ROOT):
        raise ValueError("Keep experiment evidence outside the checkout")
    out.mkdir(parents=True)
    env, about = local.environment(False)
    for key in list(env):
        if key.startswith("EDITOR_"):
            env.pop(key)
    report = dict(
        source=local.source(), toolchain=about, experiments=[], restored=False
    )
    flutter = Path(env["FLUTTER_ROOT"]) / "bin/flutter.bat"

    def save():
        local.save(out / "mutations.json", report)

    with tempfile.TemporaryDirectory(prefix="mut-", dir=out) as temp:
        root = Path(temp)
        intact = copy_snapshot(root)
        project = root / "editor"

        def invoke(label, *args):
            with (out / (label + ".log")).open("wb") as outlog:
                return subprocess.run(
                    [str(flutter), "--suppress-analytics", *args],
                    cwd=project,
                    stdout=outlog,
                    stderr=subprocess.STDOUT,
                    env=env,
                    timeout=420,
                ).returncode

        if invoke("resolve", "pub", "get", "--offline", "--enforce-lockfile"):
            raise RuntimeError("offline resolution failed")

        def check(label, suites, expected=None):
            pc_budget.ready("quick")
            events = out / (label + ".events")
            code = invoke(
                label,
                "test",
                "--no-pub",
                "--concurrency=1",
                "--reporter",
                "expanded",
                "--file-reporter=json:" + str(events),
                *suites,
            )
            rows, ok = local.flutter_cases(events)
            if expected is None:
                if code or not ok or any(status != "passed" for _, status in rows):
                    raise RuntimeError("Unmodified control failed: " + label)
                return sorted(name for name, _ in rows)
            seen = sorted(name for name, _ in rows)
            failed = sorted(name for name, status in rows if status == "failed")
            raw = [
                json.loads(x) for x in events.read_text(encoding="utf8").splitlines()
            ]
            if (
                seen != expected
                or code not in (0, 1)
                or raw[-1]["type"] != "done"
                or bool(failed) != bool(code)
                or ok != (code == 0)
                or any(status == "skipped" for _, status in rows)
            ):
                raise RuntimeError("Incomplete suite or compile error: " + label)
            return failed

        groups = sorted({suite(c[4]) for c in CASES})
        baseline = report["baseline"] = check("control", groups)
        print("Control", len(baseline), flush=True)
        save()
        for label, unit, before, after, test in CASES:
            path = project / "lib" / (unit + ".dart")
            saved = path.read_bytes()
            if saved.count(before.encode()) != 1:
                raise ValueError("stale target " + label)
            tests = [
                name for name in baseline if name.startswith(suite(test)[5:] + "::")
            ]
            if not tests:
                raise RuntimeError("Missing baseline cases for " + label)
            try:
                path.write_bytes(saved.replace(before.encode(), after.encode()))
                failed = check(label, [suite(test)], tests)
            finally:
                path.write_bytes(saved)
            report["experiments"].append(
                dict(
                    name=label,
                    unit=unit,
                    original=before,
                    mutation=after,
                    suite=suite(test),
                    count=len(tests),
                    failed=failed,
                )
            )
            print(label, len(failed), "/", len(tests), flush=True)
            save()
        report["after"] = check("restored", groups)
        report["restored"] = intact() and report["after"] == baseline
        save()
    return report["restored"] and all(row["failed"] for row in report["experiments"])


if __name__ == "__main__":
    pc_budget.start()
    sys.exit(0 if run(Path(sys.argv[1]).resolve()) else 1)
