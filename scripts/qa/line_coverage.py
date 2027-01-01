"""Python 3.12 · line_coverage.py · Reconcile executable Swift lines without publishing profiles."""

import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "editor/ios/Runner"
MAC = ROOT / "Sources/ProbeCore"


def excluded(source):
    """Return active simulator-only arm lines. Fail if a new conditional needs interpretation."""
    guards = []
    omit = set()
    for line, text in enumerate(source.splitlines(), 1):
        stripped = text.strip()
        if stripped.startswith("#if "):
            if (
                "targetEnvironment(simulator)" not in stripped
                and "EDITOR_REMOTE_QA" not in stripped
            ):
                raise ValueError("Review new Runner build condition")
            guards.append(True)
        elif stripped == "#else":
            guards[-1] = not guards[-1]
        elif stripped.startswith("#elseif"):
            raise ValueError("Review new Runner build alternatives")
        elif stripped == "#endif":
            guards.pop()
        if any(guards):
            omit.add(line)
    if guards:
        raise ValueError("Incomplete Runner conditional")
    return omit


def numbers(block):
    """The '*' line marker has no executable region. Ignore column subranges."""
    return {
        int(n): int(count) > 0
        for n, count in re.findall(r"^\s*(\d+):\s+(\d+)(?=\s|$)", block, re.M)
    }


def file_index(block, names):
    found = {}
    target = None
    for raw in block.splitlines():
        line = raw.strip()
        if line.startswith("/"):
            file = line.removesuffix(":")
            target = found.setdefault(file, {}) if file in names else None
        elif target is not None:
            target.update(numbers(line))
    return found


def lcov(data, names):
    result = {}
    target = None
    for line in data.splitlines():
        if line.startswith("SF:"):
            name = line[3:]
            target = result.setdefault(name, {}) if name in names else None
        elif line == "end_of_record":
            target = None
        elif target is not None and line.startswith("DA:"):
            n, count, *_ = line[3:].split(",")
            target[int(n)] = target.get(int(n), False) or int(count) > 0
    return result


def interval(values):
    runs = []
    for value in sorted(values):
        if runs and runs[-1][-1] + 1 == value:
            runs[-1][-1] = value
        else:
            runs.append([value, value])
    return runs


def summarize(lines):
    result = {}
    for name, entries in sorted(lines.items()):
        result[name] = dict(
            covered=sum(entries.values()),
            lines=len(entries),
            missing=[k for k in sorted(entries) if not entries[k]],
            ranges=interval(entries),
        )
    return dict(
        covered=sum(v["covered"] for v in result.values()),
        lines=sum(v["lines"] for v in result.values()),
        files=len(result),
        perFile=result,
    )


def merge(reports):
    aggregate = {}
    for row in reports:
        totals = {"lines": 0, "covered": 0, "files": len(row["perFile"])}
        for name, data in row["perFile"].items():
            ordered = data["missing"]
            misses = set(ordered)
            executable = set()
            previous = 0
            for a, b in data["ranges"]:
                if (
                    type(a) is not int
                    or type(b) is not int
                    or a < 1
                    or (previous and a <= previous + 1)
                    or b < a
                    or b > 1_000_000
                ):
                    raise ValueError("Invalid or noncanonical Swift line range")
                executable.update(range(a, b + 1))
                previous = b
            if (
                any(type(n) is not int for n in ordered)
                or ordered != sorted(misses)
                or not misses <= executable
                or type(data["lines"]) is not int
                or type(data["covered"]) is not int
                or len(executable) != data["lines"]
                or len(executable - misses) != data["covered"]
            ):
                raise ValueError("Invalid coverage denominator")
            totals["lines"] += len(executable)
            totals["covered"] += len(executable - misses)
            target = aggregate.setdefault(name, {})
            for line in executable:
                target[line] = target.get(line, False) or line not in misses
        if any(type(row[k]) is not int or row[k] != v for k, v in totals.items()):
            raise ValueError("Inconsistent coverage totals")
    return summarize(aggregate)


def gather(files, counts, folder, clean):
    result, removed = {}, {}
    sources = {p.name: p for p in folder.glob("*.swift")}
    for name, expected in files.items():
        base = Path(name).name
        if base in result or base not in sources:
            raise ValueError("Unrecognized or duplicated production source")
        entries = counts.get(name, {})
        if (sum(entries.values()), len(entries)) != expected:
            print(
                "QA_MISS counts-" + base.split(".")[0],
                (sum(entries.values()), len(entries)),
                expected,
            )
            raise ValueError("Line counts differ from instrument report")
        code = sources[base].read_text(encoding="utf-8")
        if entries and (min(entries) < 1 or max(entries) > len(code.splitlines())):
            raise ValueError("Coverage outside source")
        skip = excluded(code) if clean else set()
        ignored = set(entries) & skip
        if ignored:
            removed[base] = sorted(ignored)
        result[base] = {k: v for k, v in entries.items() if k not in skip}
    if set(result) != set(sources):
        raise ValueError("Some source files absent from coverage")
    return {**summarize(result), "omittedSimulatorOnly": removed}


def tool(*args):
    return subprocess.check_output(["xcrun", *args], text=True, timeout=90)


def probe_rows(lines, expected, folder=MAC, *, clean=False):
    # LLVM aggregates LF and LH per function. Closures and nested functions
    # share source lines, so reconcile LF/LH with the JSON summary separately.
    fields = {}
    name = None
    for line in lines.splitlines():
        if line.startswith("SF:"):
            name = line[3:]
        elif line == "end_of_record":
            name = None
        elif name in expected and line.startswith(("LF:", "LH:")):
            fields.setdefault(name, {})[line[:2]] = int(line[3:])
    summaries = {k: (x["LH"], x["LF"]) for k, x in fields.items()}
    if summaries != expected:
        raise ValueError("LCOV and LLVM summary disagree on function totals")
    samples = lcov(lines, expected)
    distinct = {k: (sum(v.values()), len(v)) for k, v in samples.items()}
    if set(distinct) != set(expected) or any(
        total and not distinct[k][1] for k, (_, total) in expected.items()
    ):
        raise ValueError("Missing Swift line records")
    row = gather(distinct, samples, folder, clean)
    row["functionLineTotals"] = {Path(k).name: list(v) for k, v in summaries.items()}
    return row


def swift(output):
    path = Path(output)
    files = json.loads(path.read_text())["data"][0]["files"]
    expected = {
        f["filename"]: (
            f["summary"]["lines"]["covered"],
            f["summary"]["lines"]["count"],
        )
        for f in files
        if "/Sources/ProbeCore/" in f["filename"]
    }
    (executable,) = path.parent.parent.glob(
        "*PackageTests.xctest/Contents/MacOS/*PackageTests"
    )
    (profile,) = path.parent.glob("*.profdata")
    lines = tool(
        "llvm-cov", "export", "-format=lcov", "-instr-profile", profile, executable
    )
    return probe_rows(lines, expected)


def ios_rows(archive_dump, report):
    data = file_index(archive_dump, report)
    distinct = {}
    different = {}
    for name, (hits, total) in report.items():
        values = data.get(name, {})
        taken, measured = sum(values.values()), len(values)
        distinct[name] = taken, measured
        if (taken, measured) != (hits, total):
            different[Path(name).name] = [taken, measured, hits, total]
    if different:
        for label, counts in different.items():
            print(
                "QA_CHECK profile-"
                + label.split(".")[0]
                + "-"
                + "-".join(map(str, counts))
            )
    return data, distinct, different


def check_archive(raw, data, files):
    # xccov's report can count a source line once per function. The archive
    # contains one row per source line. Reconcile the two archive encodings.
    if not isinstance(raw, dict):
        raise ValueError("Archive is not indexed by file")
    for key in files:
        values = raw.get(key)
        if not isinstance(values, list) or not values:
            print("QA_MISS archive-shape")
            raise ValueError("Missing archive records")
        fields = set(values[0])
        keys = (
            "line",
            "lineNumber",
            "isExecutable",
            "executionCount",
            "count",
            "isCovered",
            "hasCode",
            "number",
            "executable",
        )
        if key == next(iter(files)):
            print("QA_CHECK archive-" + "-".join(k for k in keys if k in fields))
        check = {}
        for v in values:
            n = v.get("line", v.get("lineNumber"))
            if type(n) is not int or n <= 0:
                raise ValueError("Missing archive line")
            if not v["isExecutable"]:
                continue
            count = v["executionCount"]
            if type(count) is not int or count < 0 or n in check:
                raise ValueError("Invalid archive count")
            check[n] = count > 0
        if data.get(key) != check:
            raise ValueError("Distinct line records disagree")


def runner_lines(bundle, files):
    data, counts, different = ios_rows(
        tool("xccov", "view", "--archive", bundle), files
    )
    if different:
        check_archive(
            json.loads(tool("xccov", "view", "--archive", "--json", bundle)),
            data,
            files,
        )
    if any(total and not counts[name][1] for name, (_, total) in files.items()):
        raise ValueError("Missing Runner line records")
    row = gather(counts, data, IOS, True)
    row["reportDifferences"] = different
    return row


def archive(bundle):
    report = json.loads(tool("xccov", "view", "--report", "--json", bundle))
    files = {}
    for t in report["targets"]:
        for f in t["files"]:
            if "/editor/ios/Runner/" in f["path"] and f["path"].endswith(".swift"):
                pair = (int(f["coveredLines"]), int(f["executableLines"]))
                if files.setdefault(f["path"], pair) != pair:
                    raise ValueError("Conflicting Runner target lines")
    if not files:
        return None
    return runner_lines(bundle, files)


def simulator(folder):
    rows = {}
    missing = []
    for bundle in sorted(folder.glob("*.xcresult")):
        if not re.fullmatch(r"[a-z-]+", bundle.stem):
            raise ValueError("Invalid stage")
        result = archive(bundle)
        if result:
            rows[bundle.stem] = result
        else:
            missing.append(bundle.stem)
    if not rows or ("native" in missing):
        raise ValueError("Missing Runner results")
    return combined(rows, missing)


def instrument(package):
    """Scope explicit SwiftPM instrumentation to this disposable Debug simulator build."""
    source = package.read_bytes()
    target = b'.target(name: "ProbeCore")'
    if source.count(target) != 1:
        raise ValueError("ProbeCore target changed")
    package.write_bytes(
        source.replace(
            target,
            b'.target(name: "ProbeCore", swiftSettings: ['
            b'.unsafeFlags(["-profile-generate", "-profile-coverage-mapping"], '
            b".when(platforms: [.iOS], configuration: .debug))])",
        )
    )
    return source


def profile_objects(binary):
    # Debug packages can be linked into the application or separately embedded.
    result = []
    folder = Path(binary).parent / "Frameworks"
    for item in sorted(folder.glob("*ProbeCore*")):
        candidate = item / item.stem if item.suffix == ".framework" else item
        if candidate.is_file() and not candidate.is_symlink():
            result.extend(["-object", candidate])
    return result


def linked_swift(entries, root):
    """A Runner image also maps Objective-C plugin registration and compiler records."""
    source_dir = root.resolve()
    required = {path.name for path in root.glob("*.swift")}
    seen, files = set(), {}
    for row in entries:
        path = Path(row["filename"])
        if path.suffix != ".swift" or path.parent.resolve() != source_dir:
            continue
        if path.name not in required or path.name in seen:
            print("QA_MISS linked-unexpected-" + root.name)
            raise ValueError("Unexpected Swift source")
        seen.add(path.name)
        totals = row["summary"]["lines"]
        files[row["filename"]] = (totals["covered"], totals["count"])
    if not required or seen != required:
        for base in sorted(required - seen):
            print("QA_MISS linked-missing-" + Path(base).stem)
        raise ValueError("Missing linked Swift source")
    return files


def driven_coverage(folder, binary, stages):
    """Read only this run's continuous Simulator profiles, never the prior upgrade build."""
    modules = {"Runner": IOS, "ProbeCore": MAC}
    reports = {name: {} for name in modules}
    for stage in stages:
        sources = sorted((folder / ("profile-" + stage)).glob("*.profraw"))
        if not sources:
            raise ValueError("Missing continuous Simulator counters")
        profile = folder / (stage + ".profdata")
        tool("llvm-profdata", "merge", "-sparse", *sources, "-o", profile)
        extra = profile_objects(binary)
        print("QA_PROFILE linked-images-" + str(1 + len(extra) // 2))
        args = ("-instr-profile", profile, binary, *extra)
        summary = json.loads(tool("llvm-cov", "export", "-summary-only", *args))
        trace = tool("llvm-cov", "export", "-format=lcov", *args)
        for name, root in modules.items():
            entries = summary["data"][0]["files"]
            names = {p.name for p in root.glob("*.swift")}
            by_name = sum(Path(e["filename"]).name in names for e in entries)
            print("QA_PROFILE mapped-" + name + "-" + str(by_name))
            files = linked_swift(entries, root)
            result = probe_rows(trace, files, root, clean=name == "Runner")
            if result["covered"] <= 0:
                raise ValueError("No covered lines in driven " + name)
            print(
                "QA_CHECK driven-lines-" + name + "-" + stage,
                result["covered"],
                result["lines"],
            )
            reports[name][stage] = result
    return {name: combined(rows) for name, rows in reports.items()}


def combined(rows, missing=()):
    if not rows:
        raise ValueError("Missing coverage records")
    merged = merge(rows.values())
    merged["sources"] = {name: [d["covered"], d["lines"]] for name, d in rows.items()}
    merged["omittedSimulatorOnly"] = {}
    for stage in rows.values():
        for source, excluded_lines in stage["omittedSimulatorOnly"].items():
            summary = merged["omittedSimulatorOnly"]
            summary[source] = sorted(set(summary.get(source, [])) | set(excluded_lines))
    merged["reportDifferences"] = {
        k: v["reportDifferences"] for k, v in rows.items() if v.get("reportDifferences")
    }
    merged["absentStages"] = list(missing)
    return merged
