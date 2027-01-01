"""Python 3.12 · resources.py · process-local metrics for an owned disposable simulator app."""

import json
import os
import re
import statistics
import subprocess
import threading
import time
from xml.etree import ElementTree


def tree_size(folder):
    total = files = 0
    if folder.exists():
        for p in folder.rglob("*"):
            try:
                if p.is_file() and not p.is_symlink():
                    total += p.stat().st_size
                    files += 1
            except FileNotFoundError:
                continue
    return total, files


def runner_pid(reply):
    found = re.fullmatch(r"com.vxtiglitch.metadataeditor: ([1-9]\d*)", reply)
    if not found:
        raise ValueError("launch did not identify app")
    return int(found[1])


def samples(values):
    if not values:
        return {"count": 0}
    ranked = sorted(values)
    return {
        "count": len(values),
        "first": values[0],
        "last": values[-1],
        "minimum": ranked[0],
        "median": statistics.median(ranked),
        "p95": ranked[int((len(values) - 1) * 0.95)],
        "maximum": ranked[-1],
    }


def parse_trace(path):
    rows = samples_count = main = 0
    main_threads = set()
    stacks = {}
    with path.open("rb") as report:
        for _, element in ElementTree.iterparse(report, events=("end",)):
            if element.tag == "row":
                rows += 1
                thread = element.find("thread")
                backtrace = element.find("backtrace")
                if thread is not None:
                    ref = thread.get("id", thread.get("ref"))
                    if ref and "main thread" in thread.get("fmt", "").lower():
                        main_threads.add(ref)
                    if ref in main_threads:
                        main += 1
                if backtrace is not None:
                    samples_count += 1
                    key = backtrace.get("id", backtrace.get("ref"))
                    if key:
                        stacks[key] = stacks.get(key, 0) + 1
                element.clear()
    if not rows or not samples_count or not stacks:
        raise ValueError("No profile samples")
    return dict(
        status="samples",
        rows=rows,
        backtraces=samples_count,
        uniqueStacks=len(stacks),
        topStack=max(stacks.values(), default=0),
        mainThread=main,
    )


def confirm_target(device):
    # Prime Instruments and wait for the same booted simctl UDID to be
    # enumerated. Device lists remain private to the ephemeral Mac.
    for attempt in range(3):
        try:
            found = subprocess.check_output(
                ["xcrun", "xctrace", "list", "devices"],
                stderr=subprocess.STDOUT,
                timeout=75,
                text=True,
            ).splitlines()
            if any(
                device.lower() in row.lower()
                and "offline" not in row.lower()
                and "unavailable" not in row.lower()
                for row in found
            ):
                print("QA_PROFILE simulator-enumerated")
                return
        except subprocess.SubprocessError:
            pass
        if attempt < 2:
            time.sleep(4)
    raise RuntimeError("Instruments cannot see the active simulator")


def trace_error(details):
    for label, phrase in (
        ("permission", r"permission|not authori[zs]ed|not permitted|denied|privilege"),
        (
            "unavailable",
            r"not available|not connected|not found|could not find|not running|unavailable|invalid device",
        ),
        ("busy", r"already recording|busy|in progress"),
        ("timed-out", r"timed out|timeout|did not respond"),
        ("unsupported", r"not support|incompatible"),
        ("terminated", r"exited|terminated|lost connection|disconnected"),
        ("template", r"invalid template|template .*not"),
        ("attach", r"failed to attach|unable to attach|cannot attach"),
        ("device", r"device .*failed|device .*error|device .*issue"),
        ("target", r"attach|process|device"),
    ):
        if re.search(phrase, details, re.I):
            return label
    return "record"


class Probe:
    def __init__(self, device, pid, private, data):
        if os.environ.get("EDITOR_CI_HOST") != "github-hosted" or not (
            str(data).endswith("/" + data.name)
            and f"/CoreSimulator/Devices/{device}/" in str(data)
        ):
            raise ValueError("Simulator required")
        self.device = device
        self.pid = pid
        self.private = private
        self.data = data
        self.stop = threading.Event()
        self.collector = threading.Thread(target=self.monitor, daemon=True)
        self.rows = []
        self.tracer = None
        self.trace = dict(status="unrequested")
        self.failed = 0
        self.ready = False

    def monitor(self):
        while not self.stop.is_set():
            try:
                raw = subprocess.check_output(
                    ["ps", "-p", str(self.pid), "-o", "pid=,rss=,%cpu=,ucomm="],
                    timeout=4,
                    text=True,
                ).split()
                if len(raw) < 4 or raw[0] != str(self.pid) or raw[3] != "Runner":
                    self.failed += 1
                    self.stop.wait(1)
                    continue
                count = -1
                if len(self.rows) % 3 == 0:
                    try:
                        entries = subprocess.check_output(
                            [
                                "/usr/sbin/lsof",
                                "-nP",
                                "-a",
                                "-p",
                                str(self.pid),
                                "-F",
                                "f",
                            ],
                            text=True,
                            timeout=6,
                        )
                        count = len(re.findall(r"^f\d+", entries, re.M))
                    except (OSError, subprocess.SubprocessError):
                        self.failed += 1
                temp, files = tree_size(self.data / "tmp")
                work, entries = tree_size(
                    self.data / "Library/Application Support/MediaWorkspace2"
                )
                self.rows.append(
                    (int(raw[1]), float(raw[2]), count, temp, files, work, entries)
                )
            except (ValueError, OSError, subprocess.SubprocessError):
                self.failed += 1
            self.stop.wait(0.6)

    def begin(self):
        self.collector.start()

    def record(self):
        if self.tracer is not None:
            raise ValueError("Duplicate trace")
        self.trace = dict(status="starting")
        bundle = self.private / "sample.trace"
        key = "io.local.editor.profile." + str(self.pid)
        # A successful spawn is not evidence that the trace is sampling.
        # Hold only the test driver's next tap until the Darwin notification.
        with subprocess.Popen(
            ["/usr/bin/notifyutil", "-1", key],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ) as listener:
            try:
                with (self.private / "profiler.txt").open("wb") as log:
                    self.tracer = subprocess.Popen(
                        [
                            "xcrun",
                            "xctrace",
                            "record",
                            "--template",
                            "Time Profiler",
                            "--device",
                            self.device,
                            "--attach",
                            str(self.pid),
                            "--time-limit",
                            "15s",
                            "--notify-tracing-started",
                            key,
                            "--no-prompt",
                            "--output",
                            str(bundle),
                        ],
                        stdout=log,
                        stderr=log,
                    )
                until = time.monotonic() + 65
                while (
                    listener.poll() is None
                    and self.tracer.poll() is None
                    and time.monotonic() < until
                ):
                    time.sleep(0.05)
                self.ready = listener.poll() == 0 and self.tracer.poll() is None
                print("QA_PROFILE " + ("sampling" if self.ready else "no-start-signal"))
            finally:
                if listener.poll() is None:
                    listener.terminate()

    def inspect_trace(self):
        if self.tracer is None:
            return
        try:
            code = self.tracer.wait(timeout=115)
        except subprocess.TimeoutExpired:
            self.tracer.terminate()
            self.tracer.wait(timeout=30)
            self.trace = dict(status="timeout")
            return
        if code:
            details = (self.private / "profiler.txt").read_text(errors="replace")
            kind = trace_error(details)
            self.trace = dict(status=kind, exitCode=code)
            return
        command = [
            "xcrun",
            "xctrace",
            "export",
            "--input",
            self.private / "sample.trace",
        ]
        try:
            toc = subprocess.check_output(command + ["--toc"], timeout=80)
            if not any(
                node.get("schema") == "time-profile"
                for node in ElementTree.fromstring(toc).iter("table")
            ):
                self.trace = dict(status="no-table")
                return
            output = self.private / "trace.xml"
            query = '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
            with output.open("wb") as stream:
                subprocess.run(
                    [*command, "--xpath", query], check=True, stdout=stream, timeout=140
                )
            self.trace = parse_trace(output)
        except (ValueError, ElementTree.ParseError, subprocess.SubprocessError):
            self.trace = dict(status="no-samples")

    def finish(self):
        self.stop.set()
        self.collector.join(timeout=15)
        self.inspect_trace()
        result = {
            name: samples([row[i] for row in self.rows if row[i] >= 0])
            for i, name in enumerate(
                [
                    "rssKB",
                    "cpuPercent",
                    "openDescriptors",
                    "tmpBytes",
                    "tmpFiles",
                    "workspaceBytes",
                    "workspaceFiles",
                ]
            )
        }
        self.trace["readyBeforeResume"] = self.ready
        result.update(missing=self.failed, instruments=self.trace)
        (self.private / "process.json").write_text(json.dumps(result, allow_nan=False))
        print("QA_PROFILE " + self.trace["status"])
        if (
            self.collector.is_alive()
            or len(self.rows) < 5
            or result["openDescriptors"].get("maximum", 0) < 1
        ):
            raise RuntimeError("Process metrics incomplete")
        if self.trace["status"] != "samples" or not self.ready:
            raise RuntimeError("No validated Time Profiler rows")
