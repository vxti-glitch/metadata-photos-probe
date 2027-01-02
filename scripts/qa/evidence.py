"""Python 3 · evidence.py · Decode local logs into bounded public test receipts."""

import json
import os
import re
import subprocess
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PUBLIC = ROOT / "build/qa-public"
PRIVATE = ROOT / "build/qa-private"
LAB = ROOT / "build/editor/evidence"
CASE = re.compile(
    r"Test Case '-\[([A-Za-z0-9_.]+) (test\w+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)"
)
REF = re.compile(r"([\w-]+\.(?:swift|py|dart|rb|sh))(?::|\", line )(\d+)(?::(\d+))?")
MARK = re.compile(
    r"\bQA_(STEP|TAP|ACT|CHECK|JOURNEY|MISS|SCREEN|CONTROL|LIMIT|STATE|CRASH|PROFILE|PERF|FAIL) ([a-zA-Z0-9_-]{1,85})(?:\s|$)"
)
ISSUES = {
    "asan": r"ERROR: AddressSanitizer|SUMMARY: AddressSanitizer",
    "tsan": r"WARNING: ThreadSanitizer|SUMMARY: ThreadSanitizer",
    "ubsan": r"UndefinedBehaviorSanitizer:|runtime error: (?:signed|unsigned|member)",
    "dart": r"Unhandled Exception:|EXCEPTION CAUGHT BY",
    "overflow": r"A RenderFlex overflowed",
    "crash": r"EXC_BAD_ACCESS|SIGABRT|fatal error:|Fatal error:|Segmentation fault:",
    "timeout": r"TimeoutError|timed out|TimeoutException|Exceeded execution time",
    "module": r"ModuleNotFoundError|No such module|no such module",
    "downloads": r"curl: \(\d+\)|The requested URL returned error|Could not fetch",
    "command": r"command not found|FileNotFoundError|Unknown option:|unknown argument:",
    "assertions": r"XCTAssert\w* failed|XCTUnwrap failed|XCTFail failed",
    "compiler": r": error:|^error:|^Error:|BUILD FAILED",
    "missing": r"not available|is not installed|Unable to find a destination|cannot be found",
    "format": r"FormatException|AssertionError:|ValueError:|TypeError:",
    "plugin": r"MissingPluginException|PlatformException\(",
    "typecheck": r"unable to type-check|unable to infer|could not be inferred|ambiguous use of|type of expression is ambiguous",
    "api": r"has no member|cannot find .* in scope|inaccessible due to|unavailable in|only available in|extra argument|missing argument|incorrect argument",
    "concurrency": r"actor-isolated|non-sendable|[Cc]annot pass .* async|Sendable conformance|data races",
    "linker": r"Undefined symbols|[Ll]inker command failed|[Ll]ibrary not loaded|dyld\[\d+\]|must be preloaded|failed to intercept|unable to mmap",
    "signing": r"Provisioning profile|entitlements file|CodeSign failed|requires a development team|unsealed contents",
    "aborted": r"TEST FAILED|^FAIL:|^FAILED ",
}


def put(name, report):
    PUBLIC.mkdir(parents=True, exist_ok=True)
    (PUBLIC / name).write_text(
        json.dumps(report, indent=2, sort_keys=True, allow_nan=False) + "\n"
    )


def read(path):
    return path.read_text(errors="replace") if path.is_file() else ""


def python_cases(data):
    # unittest can interleave stdout from child processes before the
    # verdict. Bind only a verdict in the matching test's output block.
    headers = list(re.finditer(r"^(test\w+) \([^\n]+?\) \.\.\. ", data, re.M))
    for i, h in enumerate(headers):
        end = headers[i + 1].start() if i + 1 < len(headers) else len(data)
        hit = re.search(r"^(ok|ERROR|FAIL|skipped.*)$", data[h.end() : end], re.M)
        if hit:
            yield h[1], hit[1]


def analyzer_notes(data):
    """Keep rule and source location, never the diagnostic message or an external path."""
    notes = []
    for line in data.splitlines():
        parts = re.split(r" [•-] ", re.sub(r"\x1b\[[0-9;]*m", "", line).strip())
        if len(parts) < 4 or parts[0] not in ("info", "warning", "error"):
            continue
        # dart analyze test/qa prints paths relative to its analysis root
        # and places the rule last, unlike flutter analyze.
        if re.fullmatch(r"(?:drive_main|driven)\.dart:\d{1,7}:\d{1,7}", parts[1]):
            parts[-2] = "test/qa/" + parts[1]
        source = re.fullmatch(
            r"((?:lib|test)/(?:[\w-]+/)*[\w-]+\.dart):(\d{1,7}):(\d{1,7})",
            parts[-2].replace("\\", "/"),
        )
        if (
            source
            and re.fullmatch(r"[a-z][a-z_0-9]{0,79}", parts[-1])
            and (ROOT / "editor" / source[1]).is_file()
        ):
            notes.append(f"{source[0]} {parts[0]} {parts[-1]}")
            if len(notes) == 30:
                break
    return notes


def parse(data, *, analyze=False):
    tests = [
        {"class": cls, "test": name, "status": verdict, "seconds": float(secs)}
        for cls, name, verdict, secs in CASE.findall(data)
    ]
    signals = {
        name: len(re.findall(pattern, data, re.M)) for name, pattern in ISSUES.items()
    }
    diagnosis = analyzer_notes(data) if analyze else []
    if diagnosis:
        signals["analyzer"] = len(diagnosis)
    for line in [] if analyze else data.splitlines():
        match = REF.search(line)
        if not match or not re.search(
            r"error:|(^\s+File )|failed|XCTFail|warning:", line
        ):
            continue
        note = match[1] + ":" + match[2] + (":" + match[3] if match[3] else "")
        if "warning:" in line:
            note += " warning"
        if note not in diagnosis:
            diagnosis.append(note)
    # Never expose arbitrary warning text or local paths.
    warnings = {}
    for line in data.splitlines():
        match = REF.search(line)
        if not match or "warning:" not in line:
            continue
        category = next(
            (
                key
                for key, expr in [
                    (
                        "conformance",
                        r"cannot be used to satisfy|conformance of .* to protocol",
                    ),
                    ("isolated", r"actor-isolated"),
                    ("sendable", r"sendable|data races"),
                    ("deprecated", r"deprecated"),
                    ("unused", r"unused|never used|never mutated"),
                    ("closure", r"trailing closure"),
                    ("concurrent", ISSUES["concurrency"]),
                ]
                if re.search(expr, line, re.I)
            ),
            "other",
        )
        key = match[1] + ":" + match[2]
        if len(warnings) < 80:
            warnings[key] = category
    events = MARK.findall(data)
    summary = dict(
        tests=tests,
        counts=dict(Counter(row["status"] for row in tests)),
        diagnostics={k: n for k, n in signals.items() if n},
        locations=diagnosis[:60],
        warnings=warnings,
        markers=events,
        actions=sum(kind in ("ACT", "TAP") for kind, _ in events),
        journeys=[s for k, s in events if k == "JOURNEY"],
    )
    flutter = re.findall(
        r"\+(\d+)(?: ~(\d+))?(?: -(\d+))?: (All tests passed!|Some tests failed.)", data
    )
    if flutter:
        p, s, f, _ = flutter[-1]
        summary["flutter"] = dict(
            passed=int(p), skipped=int(s or "0"), failed=int(f or "0")
        )
    measurements = []
    for kind, payload in re.findall(r"EDITOR_(BATCH|PERFORMANCE) (\{[^}\n]+\})", data):
        row = json.loads(payload)
        if (
            set(row)
            == set(
                "stage wallUs cpuUs startResident endResident processPeak bytes count".split()
            )
            and re.fullmatch("[a-zA-Z0-9-]{1,48}", row["stage"])
            and all(type(v) is int for k, v in row.items() if k != "stage")
        ):
            measurements.append(dict(row, sample=kind))
    summary["measurements"] = measurements
    summary["launchMs"] = {
        k: int(ms)
        for k, ms in re.findall(r"EDITOR_LAUNCH (start|resume|relaunch) (\d+)ms", data)
    }
    unittest = re.search(r"Ran (\d+) tests? in [\d.]+s\s+OK", data)
    if unittest and " ... " in data:
        summary["pythonPassed"] = int(unittest[1])
        summary["pythonCases"] = [
            dict(case=t, status="passed")
            for t, status in python_cases(data)
            if status == "ok"
        ]
        if len(summary["pythonCases"]) != summary["pythonPassed"]:
            raise ValueError("Incomplete Python receipt")
    return summary


def swift_coverage():
    output = subprocess.check_output(
        ["swift", "test", "--show-codecov-path", "--enable-code-coverage"], text=True
    ).strip()
    from line_coverage import swift

    return swift(output)


def emit():
    k = (
        "GITHUB_SHA",
        "GITHUB_RUN_ID",
        "GITHUB_RUN_ATTEMPT",
        "QA_MODE",
        "QA_HOST",
        "QA_LANE",
    )
    report = {n: os.environ[n] for n in k}
    report["phases"] = {}
    for entry in read(PRIVATE / "stages").splitlines():
        stage, result, seconds = entry.split()
        if not re.fullmatch("[a-z0-9-]+", stage):
            raise ValueError("stage")
        if stage in report["phases"]:
            raise ValueError("Duplicate stage")
        report["phases"][stage] = {"code": int(result), "seconds": int(seconds)}
    results = {}
    failures = []
    for folder in (PRIVATE, LAB):
        for log in sorted(folder.glob("*.log")):
            if not re.fullmatch("[a-zA-Z0-9-]+", log.stem):
                continue
            parsed = parse(
                read(log),
                analyze=log.stem.endswith("analyze") or log.stem == "previous-analysis",
            )
            results[log.stem] = parsed
            details = (
                parsed["counts"] or parsed.get("flutter") or parsed.get("pythonPassed")
            )
            if details or parsed["diagnostics"]:
                print(
                    log.stem, details, parsed["diagnostics"], parsed["locations"][-6:]
                )
            if (
                parsed["counts"].get("failed")
                or parsed["counts"].get("skipped")
                or parsed.get("flutter", {}).get("failed")
            ):
                failures.append(log.stem)
            if set(parsed["diagnostics"]) & {
                "asan",
                "analyzer",
                "tsan",
                "ubsan",
                "dart",
                "overflow",
                "crash",
            }:
                failures.append(log.stem)
    put("tests.json", results)
    coverage = {}
    if (PRIVATE / "swift-complete").exists():
        try:
            coverage["swift"] = swift_coverage()
        except Exception as exc:
            print("QA_MISS swift-coverage", type(exc).__name__)
            failures.append("swift-coverage")
            # Diagnostics on the console remain useful even if one profile
            # cannot be read. The job must still fail after saving other data.
            import traceback

            traceback.print_exc()
    dart = ROOT / "editor/coverage/lcov.info"
    if dart.is_file():
        entries = re.findall(r"^DA:\d+,(\d+)", read(dart), re.M)
        coverage["dart"] = dict(
            lines=len(entries), covered=sum(int(n) > 0 for n in entries)
        )
        if not entries:
            failures.append("dart-coverage")
    if (PRIVATE / "ios-coverage.json").exists():
        coverage["ios"] = json.loads(read(PRIVATE / "ios-coverage.json"))
    put("coverage.json", coverage)
    for name in ("media", "checks", "metrics", "release", "visual"):
        source = PRIVATE / (name + ".json")
        if source.is_file():
            put(name + ".json", json.loads(read(source)))
    report["failedSignals"] = sorted(set(failures))
    report["counts"] = {
        label: {
            k: v
            for k, v in (
                (k, parsed.get(k))
                for k in (
                    "counts",
                    "actions",
                    "journeys",
                    "flutter",
                    "pythonPassed",
                    "diagnostics",
                )
            )
            if v
        }
        for label, parsed in results.items()
        if any(
            parsed.get(k)
            for k in ("counts", "actions", "flutter", "pythonPassed", "diagnostics")
        )
    }
    put("summary.json", report)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as output:
        print(
            "###",
            report["QA_HOST"],
            report["QA_LANE"],
            report["GITHUB_SHA"],
            "\n",
            file=output,
        )
        for name, info in report["counts"].items():
            print("-", name, json.dumps(info), file=output)
    if failures:
        raise SystemExit("Test or runtime failure detected")


if __name__ == "__main__":
    emit()
