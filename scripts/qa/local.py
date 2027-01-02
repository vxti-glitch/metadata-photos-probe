"""Python 3.12 · local.py · Reproducible Windows gates with isolated, append-only receipts."""

from __future__ import annotations

import hashlib
import io
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time
from collections import Counter
from datetime import datetime, timezone
from functools import lru_cache
from importlib.metadata import version
from pathlib import Path

import pc_budget
from evidence import python_cases

ROOT = Path(__file__).resolve().parents[2]
EDITOR = ROOT / "editor"
TOOLS = Path(__file__).resolve().parent
SDK = "5fc346839b5d0eef006ed8404392afb4dfae428d"
STRESS = "boundary_matrix reservation_stress precision_recovery reachable_generation lifecycle foreground batch_view_benchmark campaign".split()
FAST = "metadata_review_test bridge_contract_test license_gate_test receipt_isolation_test randomization_controls_test".split()
MODES = ("Quick", "Full", "Visual", "Media", "Stress", "Regression", "All")


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def load(file):
    return json.loads(Path(file).read_text(encoding="utf-8-sig"))


def save(file, data):
    temp = file.with_suffix(file.suffix + ".partial")
    temp.write_text(
        json.dumps(data, ensure_ascii=True, allow_nan=False, indent=2) + "\n",
        encoding="utf8",
    )
    temp.replace(file)


def git(*args, cwd=ROOT):
    return subprocess.check_output(
        ["git", *args], cwd=cwd, timeout=90, text=True, encoding="utf8"
    ).strip()


def source():
    version_number = re.search(
        r"(?m)^version:\s*(\S+)\s*$",
        (EDITOR / "pubspec.yaml").read_text(encoding="utf8"),
    )[1]
    status = git("status", "--porcelain", "--untracked-files=all")
    code = hashlib.sha256()
    for path in sorted(
        set(
            git(
                "-c",
                "core.quotePath=false",
                "ls-files",
                "--cached",
                "--others",
                "--exclude-standard",
            ).splitlines()
        )
    ):
        file = ROOT / path
        if path == ".github/qa-mode.txt":
            continue
        code.update(path.encode("utf8") + b"\0")
        code.update(
            hashlib.sha256(file.read_bytes()).digest() if file.is_file() else b"deleted"
        )
    return dict(
        version=version_number,
        sha=git("rev-parse", "HEAD"),
        branch=git("branch", "--show-current"),
        dirty=bool(status),
        content=code.hexdigest(),
    )


def tool(name, *paths):
    for binary in paths:
        if binary and Path(binary).is_file():
            return str(Path(binary).resolve())
    available = shutil.which(name)
    if available:
        return available
    raise FileNotFoundError(name + " required")


def environment(media, flutter=True):
    env = os.environ.copy()
    env.update(
        CI="true",
        FLUTTER_SUPPRESS_ANALYTICS="true",
        PYTHONUTF8="1",
        PYTHONDONTWRITEBYTECODE="1",
    )
    for key in (
        "EDITOR_QA_OUTPUT",
        "CHECK_A11Y",
        "EDITOR_REMOTE_QA",
        "EDITOR_CI_HOST",
        "QA_LANE",
    ):
        env.pop(key, None)
    about = dict(
        host=platform.system(),
        architecture=platform.machine(),
        python=platform.python_version(),
        packages={
            name: version(name)
            for name in ("av", "Pillow", "numpy", "piexif", "PyYAML", "imageio-ffmpeg")
        },
    )
    if media:
        probe = tool(
            "ffprobe",
            env.get("EDITOR_QA_PROBE"),
            ROOT.parent / "reference/av-readers/ffprobe-9.1.exe",
        )
        exif = tool(
            "exiftool",
            env.get("EDITOR_QA_EXIFTOOL"),
            Path.home()
            / "Downloads/exiftool-13.48_64/exiftool-13.48_64/exiftool.exe.exe",
        )
        env.update(EDITOR_QA_PROBE=probe, EDITOR_QA_EXIFTOOL=exif)
        about["probe"] = subprocess.check_output(
            [probe, "-version"], text=True, timeout=16
        ).splitlines()[0]
        about["exiftool"] = subprocess.check_output(
            [exif, "-ver"], text=True, timeout=16
        ).strip()
    if flutter:
        loc = tool(
            "flutter",
            *[
                Path(d) / "bin/flutter.bat"
                for d in (
                    env.get("FLUTTER_ROOT"),
                    ROOT / ".tools/flutter-3.47.6",
                    Path.home() / ".codex/tools/flutter-3.47.6",
                )
                if d
            ],
        )
        root = Path(loc).parent.parent
        if git("rev-parse", "HEAD", cwd=root) != SDK or git(
            "status", "--porcelain", "--untracked-files=no", cwd=root
        ):
            raise ValueError("Expected a clean Flutter 3.47.6 framework revision")
        env["FLUTTER_ROOT"] = str(root)
        env["PATH"] = str(root / "bin") + os.pathsep + env["PATH"]
        info = json.loads(
            subprocess.check_output(
                [loc, "--suppress-analytics", "--version", "--machine"],
                env=env,
                cwd=EDITOR,
                timeout=120,
            )
        )
        about["flutter"] = {
            name: info[name]
            for name in (
                "frameworkVersion",
                "frameworkRevision",
                "dartSdkVersion",
                "engineRevision",
            )
        }
        if info["frameworkRevision"] != SDK or info["dartSdkVersion"] != "3.13.5":
            raise ValueError("Wrong Flutter or Dart SDK")
    return env, about


def flutter_cases(path):
    # Framework helpers (loading, setUpAll, tearDownAll) are not product tests.
    suites = {}
    started = {}
    cases = []
    ok = False
    final = False
    ended = set()
    for line in path.read_text(encoding="utf8").splitlines():
        if final:
            raise ValueError("Data after end of run")
        row = json.loads(line)
        match row["type"]:
            case "suite":
                suite = row["suite"]
                suites[suite["id"]] = (
                    suite["path"].replace(chr(92), "/").split("/editor/test/")[-1]
                )
            case "testStart":
                t = row["test"]
                if t["id"] in started:
                    raise ValueError("Duplicate case id")
                started[t["id"]] = suites[t["suiteID"]] + "::" + t["name"]
            case "testDone":
                identity = started[row["testID"]]
                if row["testID"] in ended:
                    raise ValueError("Duplicated completion")
                ended.add(row["testID"])
                if row.get("hidden") and row["result"] == "success":
                    continue
                status = (
                    "skipped"
                    if row.get("skipped")
                    else ("passed" if row["result"] == "success" else "failed")
                )
                cases.append([identity, status])
            case "done":
                ok = row["success"] is True
                final = True
    return cases, ok and bool(cases) and set(started) == ended


def dart_trace(file):
    """Accept complete line records from the pinned Flutter coverage collector."""
    name = None
    for line in file.read_text(encoding="utf8").splitlines():
        if line.startswith("SF:") and name is None:
            name = line[3:].replace(chr(92), "/").split("/editor/")[-1]
            if (
                not name.startswith("lib/")
                or ".." in Path(name).parts
                or not name.endswith(".dart")
            ):
                raise ValueError("Unknown Dart source")
            points, counts = {}, {}
        elif name is not None and re.fullmatch(r"DA:[1-9]\d*,\d+", line):
            number, hits = map(int, line[3:].split(","))
            if number in points:
                raise ValueError("Repeated Dart source line")
            points[number] = hits
        elif (
            name is not None
            and re.fullmatch(r"L[FH]:\d+", line)
            and line[:2] not in counts
        ):
            counts[line[:2]] = int(line[3:])
        elif name is not None and line == "end_of_record":
            if counts != {"LF": len(points), "LH": sum(n > 0 for n in points.values())}:
                raise ValueError("Dart trace disagrees with its line counts")
            yield name, points
            name = None
        elif line.strip():
            raise ValueError("Unexpected Dart trace line")
    if name is not None:
        raise ValueError("Truncated Dart trace")


@lru_cache(maxsize=8)
def committed_source(sha, folder, suffix):
    """Read the tested revision, even when the next run is already being edited."""
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("Expected a complete revision for coverage")
    path = folder.relative_to(ROOT).as_posix()
    records = subprocess.check_output(
        ["git", "--no-replace-objects", "ls-tree", "-rz", sha, "--", path + "/"],
        cwd=ROOT,
        timeout=45,
    )
    paths = []
    ids = []
    for row in records.split(b"\0"):
        if not row:
            continue
        header, raw = row.split(b"\t", 1)
        mode, kind, key = header.split()
        name = raw.decode("utf8")
        if name.endswith(suffix):
            if (
                mode not in (b"100644", b"100755")
                or kind != b"blob"
                or not name.startswith(path + "/")
            ):
                raise ValueError("Unexpected source entry for coverage")
            paths.append(name[len(path) + 1 :])
            ids.append(key)
    if not ids:
        raise ValueError("No tracked sources for coverage")
    blobs = io.BytesIO(
        subprocess.check_output(
            ["git", "--no-replace-objects", "cat-file", "--batch"],
            input=b"\n".join(ids) + b"\n",
            cwd=ROOT,
            timeout=45,
        )
    )
    result = {}
    for name, key in zip(paths, ids, strict=True):
        oid, kind, size = blobs.readline().split()
        code = blobs.read(int(size))
        if (
            oid != key
            or kind != b"blob"
            or len(code) != int(size)
            or blobs.read(1) != b"\n"
        ):
            raise ValueError("Unexpected coverage source data")
        result[name] = code.decode("utf8")
    if blobs.read(1):
        raise ValueError("Trailing coverage source data")
    return result


def coverage(paths, sha=None):
    sources = (
        {
            "lib/" + k: v
            for k, v in committed_source(sha, EDITOR / "lib", ".dart").items()
        }
        if sha is not None
        else {
            p.relative_to(EDITOR).as_posix(): p.read_text(encoding="utf8")
            for p in (EDITOR / "lib").rglob("*.dart")
        }
    )
    seen = {}
    for file in paths:
        records = 0
        for name, points in dart_trace(file):
            records += len(points)
            hit = seen.setdefault(name, {})
            for i, n in points.items():
                hit[i] = max(hit.get(i, 0), n)
        if not records:
            raise ValueError("Empty Dart trace")
    if not seen:
        raise ValueError("Empty coverage")
    per = {}
    for name, points in sorted(seen.items()):
        if name not in sources:
            raise ValueError("Unknown coverage source")
        lines = sources[name].splitlines()
        if points and max(points) > len(lines):
            raise ValueError("Coverage outside Dart source")
        header = lines[:5]
        generated = (
            ".g.dart" in name
            or "generated/" in name
            or any(
                "generated" in h.lower()
                and ("do not edit" in h.lower() or "generated by" in h.lower())
                for h in header
            )
        )
        per[name] = dict(
            lines=len(points),
            covered=sum(i > 0 for i in points.values()),
            missing=sorted(i for i, n in points.items() if not n),
            generated=generated,
        )
    missing = sorted(sources.keys() - per.keys())
    return dict(
        perFile=per,
        absent=missing,
        **{
            key: sum(v[key] for v in per.values() if not v["generated"])
            for key in ("covered", "lines")
        },
    )


def local_plan(mode):
    if mode not in MODES:
        raise ValueError(mode)
    jobs = ["self-check"]
    if mode in ("Quick", "Regression", "Full", "All"):
        jobs += ["signing", "packaging"]
    if mode != "Media":
        jobs += ["resolve", "format", "wire", "analysis"]
        if mode == "Quick":
            jobs += ["quick"]
        if mode in ("Regression", "Full", "All"):
            jobs += ["ordinary"]
    if mode in ("Visual", "Media", "Full", "All"):
        jobs += ["fixtures", "corpus"]
    if mode in ("Visual", "Full", "All"):
        jobs += ["visual", "contrast", "matrix", "detail"]
    if mode in ("Stress", "All", "Full"):
        jobs += ["stress"]
    if mode not in ("Media",):
        jobs += ["coverage"]
    return jobs


class Windows:
    def __init__(self, folder, mode, identity, offline):
        self.folder = folder
        self.mode = mode
        self.offline = offline
        self.jobs = local_plan(mode)
        self.receipt = folder / "local.json"
        self.report = dict(
            source=identity,
            mode=mode,
            planned=self.jobs,
            started=now(),
            passed=False,
            stages={},
        )
        self.stages = self.report["stages"]
        self.coverage = []

    def invoke(self, stage, command, cwd=ROOT, timeout=450, **kwargs):
        log = self.folder / (stage + ".log")
        with log.open("xb") as f:
            with subprocess.Popen(
                list(map(str, command)),
                cwd=cwd,
                env=dict(self.env, **kwargs),
                creationflags=getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0),
                stdout=f,
                stderr=subprocess.STDOUT,
            ) as result:
                try:
                    pc_budget.observe(
                        result, timeout, self.stages[stage].setdefault("pcDuring", {})
                    )
                except BaseException:
                    if result.poll() is None:
                        result.kill()
                    raise
        self.stages[stage]["code"] = result.returncode
        return log.read_text(encoding="utf-8-sig", errors="replace")

    def flutter_test(self, name, files):
        events = self.folder / (name + ".events")
        cov = self.folder / (name + ".lcov")
        extra = {}
        if name in ("visual", "matrix", "detail"):
            extra["EDITOR_QA_OUTPUT"] = str(self.folder)
        if name == "visual":
            extra["CHECK_A11Y"] = "1"
        result = self.invoke(
            name,
            [
                *self.flutter,
                "test",
                "--no-pub",
                "--concurrency=1",
                "--coverage",
                "--coverage-path",
                cov,
                "--reporter",
                "expanded",
                "--file-reporter=json:" + str(events),
                *files,
            ],
            EDITOR,
            # A serial ordinary run can exceed twenty minutes on a busy PC.
            3600 if name == "ordinary" else 1800,
            **extra,
        )
        cases, ok = flutter_cases(events)
        self.stages[name].update(
            counts=dict(Counter(s for _, s in cases)), caseFile=name + ".cases.json"
        )
        save(self.folder / (name + ".cases.json"), cases)
        declared = {f[5:] for f in files}
        if name == "ordinary":
            declared = {
                f.relative_to(EDITOR / "test").as_posix()
                for f in (EDITOR / "test").rglob("*_test.dart")
            }
        missing = declared - {k.split("::", 1)[0] for k, _ in cases}
        if missing:
            self.stages[name]["absentSuites"] = sorted(missing)
        if missing or not ok or any(s != "passed" for _, s in cases):
            raise ValueError("Missing, skipped, incomplete or failed cases")
        if not cov.is_file():
            raise ValueError("Missing LCOV receipt")
        self.coverage.append(cov)
        metrics = {}
        for line in result.splitlines():
            match = re.fullmatch(
                r"(?:Shell: )?(QA_STRESS|QA_GEOMETRY|BATCH_VIEW|RESULTS_VIEW|SHELL_VIEW) (\{.*\})",
                line,
            )
            if match:
                metrics.setdefault(match[1], []).append(json.loads(match[2]))
        if metrics:
            self.stages[name]["metrics"] = metrics

    def run_stage(self, name):
        py = [sys.executable, "-X", "utf8"]
        if name in ("signing", "packaging", "self-check"):
            script = {
                "signing": "scripts/test-build-scripts.py",
                "packaging": "scripts/editor-package-tests.py",
                "self-check": "scripts/qa/test_qa.py",
            }[name]
            result = self.invoke(name, [*py, script, "-v"])
            cases = [
                [
                    script + "::" + test,
                    {"ok": "passed", "ERROR": "failed", "FAIL": "failed"}.get(
                        verdict, "skipped"
                    ),
                ]
                for test, verdict in python_cases(result)
            ]
            self.stages[name]["counts"] = dict(Counter(s for _, s in cases))
            save(self.folder / (name + ".cases.json"), cases)
            if (
                not cases
                or any(s != "passed" for _, s in cases)
                or f"Ran {len(cases)} test" not in result
            ):
                raise ValueError("Python suite count mismatch or failure")
        elif name == "resolve":
            self.invoke(
                name,
                [
                    *self.flutter,
                    "pub",
                    "get",
                    "--enforce-lockfile",
                    *(["--offline"] if self.offline else []),
                ],
                EDITOR,
            )
        elif name == "format":
            self.invoke(
                name,
                [
                    self.dart,
                    "format",
                    "--output=none",
                    "--set-exit-if-changed",
                    "lib",
                    "test",
                ],
                EDITOR,
            )
        elif name == "wire":
            self.invoke(
                name,
                [
                    *py,
                    "scripts/generate-editor-wire.py",
                    "--check",
                    "--dart",
                    self.dart,
                ],
            )
        elif name == "analysis":
            self.invoke(
                name, [*self.flutter, "analyze", "--fatal-infos", "--no-pub"], EDITOR
            )
        elif name == "fixtures":
            self.invoke(name, [*py, TOOLS / "fixtures.py", self.folder])
        elif name == "corpus":
            self.invoke(name, [*py, TOOLS / "corpus.py", self.folder])
            controls = load(self.folder / "corpus.json")
            self.stages[name].update(
                fixtures=controls["verifiedDigests"],
                controls=len(controls["controls"]),
                rejections=len(controls["rejections"]),
            )
        elif name == "contrast":
            self.invoke(name, [*py, TOOLS / "contrast.py", self.folder])
        elif name == "coverage":
            self.report["coverage"] = coverage(self.coverage)
        else:
            files = {
                "quick": ["test/" + s + ".dart" for s in FAST],
                "detail": [
                    p.relative_to(EDITOR).as_posix()
                    for p in sorted((EDITOR / "test").glob("*_test.dart"))
                    if "EDITOR_QA_OUTPUT" in p.read_text(encoding="utf8")
                ],
                "ordinary": [],
                "stress": ["test/qa/" + s + ".dart" for s in STRESS],
                "matrix": ["test/qa/matrix.dart"],
                "visual": ["test/qa/visual_windows.dart"],
            }[name]
            if name != "ordinary" and not files:
                raise ValueError("No matching suites")
            self.flutter_test(name, files)

    def run(self):
        self.folder.mkdir(parents=True, exist_ok=False)
        save(self.receipt, self.report)
        self.env, self.report["environment"] = environment(
            "fixtures" in self.jobs, self.mode != "Media"
        )
        if self.mode != "Media":
            sdk = Path(self.env["FLUTTER_ROOT"]) / "bin"
            self.flutter = [sdk / "flutter.bat", "--suppress-analytics"]
            self.dart = sdk / "dart.bat"

        def holding(info):
            self.report["memoryHold"] = info
            save(self.receipt, self.report)

        for name in self.jobs:
            stage = self.stages[name] = dict(passed=False)
            try:
                stage["pcStart"] = pc_budget.ready(name, on_hold=holding)
                self.report.pop("memoryHold", None)
                save(self.receipt, self.report)
            except (OSError, RuntimeError) as err:
                stage["error"] = str(err)[:280]
                self.report.pop("memoryHold", None)
                save(self.receipt, self.report)
                raise
            start = time.monotonic()
            try:
                self.run_stage(name)
                stage["passed"] = stage.get("code", 0) == 0
            except (
                ValueError,
                OSError,
                RuntimeError,
                subprocess.SubprocessError,
                KeyError,
            ) as error:
                stage["error"] = str(error)[:280]
            stage["seconds"] = round(time.monotonic() - start, 2)
            try:
                stage["pcEnd"] = pc_budget.drained(name)
            except (RuntimeError, OSError) as err:
                stage.update(passed=False, error=str(err)[:280])
                save(self.receipt, self.report)
                # Do not start another stage over a stuck descendant. The
                # controller's own job handle bounds the remaining processes.
                raise
            save(self.receipt, self.report)
            print(
                "Windows",
                name,
                "PASS" if stage["passed"] else "FAIL",
                stage.get("counts", ""),
                str(stage["seconds"]) + "s",
                stage.get("error", ""),
                flush=True,
            )
        self.report.update(finished=now(), unchanged=source() == self.report["source"])
        self.report["passed"] = self.report["unchanged"] and all(
            s["passed"] for s in self.stages.values()
        )
        save(self.receipt, self.report)
        return self.report["passed"]
