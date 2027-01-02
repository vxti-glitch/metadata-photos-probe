"""Python 3.12 · test_qa.py · Offline controls for the QA runner. All data is disposable."""

import io
import json
import math
import re
import shutil
import sqlite3
import subprocess
import unittest
from contextlib import closing
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZipFile

import av
import controller
import driven
import evidence
import field_checks as f
import frames
import inventory
import line_coverage
import local
import numpy as np
import pc_budget
import picker_outputs
import reader
import receipts
import remote
import resources
import sealed_return
import upgrade
from plan import REOPEN_REVIEWS, SERIES_REVIEWS, matrix, reopen_checks, series_checks

SHA = "a" * 40
CHECK = dict(
    GITHUB_RUN_ID="123",
    GITHUB_RUN_ATTEMPT="1",
    GITHUB_SHA=SHA,
    QA_HOST="macos-15",
    QA_MODE="Visual",
    QA_LANE="small",
)


class HostedRetry(unittest.TestCase):
    def test_slow_container_lookup_retries_same_read_once(self):
        device = "A1B2C3D4-0000-1111-2222-123456789ABC"
        bundle = "io.local.fixture.PickerControl"
        timeout = subprocess.TimeoutExpired("simctl", 30)
        with TemporaryDirectory() as folder:
            root = Path(folder) / "CoreSimulator" / "Devices" / device
            location = root / "data/Containers/Data/Application/one"
            location.mkdir(parents=True)
            with patch.object(
                inventory.subprocess,
                "check_output",
                side_effect=[timeout, str(location) + "\n"],
            ) as read:
                self.assertEqual(
                    inventory.data_container(device, bundle), location.resolve()
                )
                self.assertEqual(
                    [call.kwargs["timeout"] for call in read.call_args_list], [30, 120]
                )
                for call in read.call_args_list:
                    self.assertEqual(
                        call.args,
                        (
                            [
                                "xcrun",
                                "simctl",
                                "get_app_container",
                                device,
                                bundle,
                                "data",
                            ],
                        ),
                    )
        with patch.object(
            inventory.subprocess, "check_output", side_effect=timeout
        ) as read:
            with self.assertRaises(subprocess.TimeoutExpired):
                inventory.data_container(device, bundle)
            self.assertEqual(read.call_count, 2)

    def test_invalid_container_results_never_retry(self):
        with patch.object(
            inventory.subprocess,
            "check_output",
            side_effect=subprocess.CalledProcessError(1, "simctl"),
        ) as read:
            with self.assertRaises(subprocess.CalledProcessError):
                inventory.data_container("expected", "app")
            read.assert_called_once()
        with TemporaryDirectory() as folder:
            root = Path(folder) / "CoreSimulator/Devices"
            suffix = Path("data/Containers/Data/Application/one")
            other = root / "other" / suffix
            child = root / "expected" / suffix / "Documents"
            other.mkdir(parents=True)
            child.mkdir(parents=True)
            leaf = child.parent.with_name("file")
            leaf.touch()
            for path in [
                "",
                "relative",
                other,
                child,
                leaf,
                child.parent.with_name("missing"),
                f"{child.parent}\n{other}",
            ]:
                with (
                    self.subTest(path=path),
                    patch.object(
                        inventory.subprocess, "check_output", return_value=str(path)
                    ) as read,
                ):
                    with self.assertRaises((ValueError, FileNotFoundError)):
                        inventory.data_container("expected", "app")
                    read.assert_called_once()

    def test_cold_simulator_service_retries_only_once(self):
        timeout = subprocess.TimeoutExpired("simctl", 120)
        valid = '{"runtimes":[], "devices":{}}'
        with patch.object(inventory, "output", side_effect=[timeout, valid]) as read:
            self.assertEqual(inventory.simulator_listing(), json.loads(valid))
            self.assertEqual(read.call_count, 2)
            for call in read.call_args_list:
                self.assertEqual(call.args, ("xcrun", "simctl", "list", "-j"))
        with patch.object(inventory, "output", side_effect=timeout) as read:
            with self.assertRaises(subprocess.TimeoutExpired):
                inventory.simulator_listing()
            self.assertEqual(read.call_count, 2)
        with patch.object(inventory, "output", return_value="") as read:
            with self.assertRaises(json.JSONDecodeError):
                inventory.simulator_listing()
            self.assertEqual(read.call_count, 1)

    def test_exact_cross_host_controls_and_numbered_rejections(self):
        import retry_stills as retry

        rows = [(k, "passed") for k in retry.CASES]
        with patch("builtins.print") as log:
            retry.verify(rows[::-1], True)
            self.assertEqual(len(rows), 40)
            self.assertEqual(log.call_count, 40)
            for corrupt in (
                rows[:-1],
                rows + [rows[0]],
                [(r"undisclosed", "passed")] + rows[1:],
            ):
                with self.assertRaises(ValueError):
                    retry.verify(corrupt, True)
            for verdict in ("failed", "skipped"):
                with self.assertRaises(ValueError):
                    retry.verify([*rows[:-1], (rows[-1][0], verdict)], True)
                log.assert_called_with("QA_MISS retry-case-39")
            with self.assertRaises(ValueError):
                retry.verify(rows, False)
            self.assertNotIn("undisclosed", str(log.call_args_list))

    def test_retry_panel_bounds_empty_and_ancillary_data(self):
        import retry_stills as retry
        from PIL import Image, PngImagePlugin

        with TemporaryDirectory() as d:
            root = Path(d)
            src = root / "retry-view" / "states"
            dst = root / "panels"
            src.mkdir(parents=True)
            text = PngImagePlugin.PngInfo()
            text.add_text("test", "strip this value")
            with (
                patch.object(retry, "SIZES", {"last-retry-1": (40, 60)}),
                patch.object(
                    retry,
                    "flutter_cases",
                    return_value=([(k, "passed") for k in retry.CASES], True),
                ),
            ):
                f = src / "last-retry-1.png"
                for dim, reason in (((60, 40), "bounds"), ((40, 60), "Blank")):
                    im = Image.new("RGBA", dim)
                    im.save(f)
                    with self.assertRaisesRegex(ValueError, reason):
                        retry.publish(root, dst)
                im.paste("white", (0, 0, 20, 30))
                im.save(f, pnginfo=text)
                with patch("builtins.print"):
                    retry.publish(root, dst)
                with Image.open(dst / "retry-last-retry-1.png") as out:
                    self.assertEqual(out.size, (40, 60))
                    self.assertNotIn("test", out.info)


class PcBudget(unittest.TestCase):
    def test_busy_host_holds_flutter_then_proceeds_without_dropping_the_stage(self):
        busy = dict(availableMiB=880, commitFreeMiB=8400)
        starved = dict(availableMiB=5200, commitFreeMiB=750)
        ready = dict(availableMiB=3600, commitFreeMiB=5200)
        with (
            patch.object(pc_budget, "sample", side_effect=[busy, starved, ready]),
            patch.object(pc_budget.time, "sleep") as pause,
        ):
            result = pc_budget.ready("detail")
            self.assertEqual(pause.call_count, 2)
            self.assertEqual(result["availableMiB"], 3600)
        with patch.object(pc_budget, "sample", return_value=busy):
            with self.assertRaisesRegex(RuntimeError, "ordinary"):
                pc_budget.ready("ordinary", limit=0)

    def test_long_wait_keeps_prior_results_and_limits_status_updates(self):
        busy = dict(availableMiB=1300, commitFreeMiB=6000)
        idle = dict(availableMiB=3333, commitFreeMiB=6000)
        watch = []
        with (
            patch.object(pc_budget, "sample", side_effect=[busy, busy, busy, idle]),
            patch.object(
                pc_budget.time, "monotonic", side_effect=[0, 0, 10, 1810, 1820]
            ),
            patch.object(pc_budget.time, "sleep") as pause,
        ):
            result = pc_budget.ready("quick", on_hold=watch.append)
        self.assertEqual(result["waitSeconds"], 1820)
        self.assertEqual(pause.call_count, 3)
        self.assertEqual([info["waitSeconds"] for info in watch], [0, 1810])
        self.assertEqual(
            watch[-1], dict(stage="quick", requiredMiB=2304, waitSeconds=1810, **busy)
        )

    def test_wait_for_a_helper_and_never_overlap_a_stuck_one(self):
        with (
            patch.object(
                pc_budget,
                "sample",
                side_effect=[{"activeProcesses": 2}, {"activeProcesses": 1}],
            ),
            patch.object(pc_budget.time, "sleep") as pause,
        ):
            self.assertEqual(pc_budget.drained("visual")["activeProcesses"], 1)
            pause.assert_called_once()
        with patch.object(pc_budget, "sample", return_value={"activeProcesses": 3}):
            self.assertRaisesRegex(
                RuntimeError, "after visual", pc_budget.drained, "visual", 0
            )

    def test_busy_ram_and_slow_child_recorded_without_sampling_unrelated_programs(self):
        from subprocess import TimeoutExpired
        from unittest.mock import Mock

        child = Mock()
        metrics = {}
        first = dict(availableMiB=1897, commitFreeMiB=4000, activeProcesses=9)
        last = dict(availableMiB=4100, commitFreeMiB=3300, activeProcesses=2)
        child.wait.side_effect = [TimeoutExpired("test", 5), 0]
        with patch.object(pc_budget, "sample", side_effect=[first, last]):
            pc_budget.observe(child, 30, metrics)
        self.assertEqual(
            metrics, dict(samples=2, availableMiB=1897, commitFreeMiB=3300, maxActive=9)
        )
        with (
            patch.object(
                pc_budget,
                "sample",
                side_effect=[first, last, last | {"commitFreeMiB": 3328}],
            ),
            patch.object(pc_budget.time, "sleep") as pause,
        ):
            self.assertEqual(pc_budget.ready("visual")["availableMiB"], 4100)
            # 3300 MiB spare commit is still 28 MiB below the required floor.
            self.assertEqual(pause.call_count, 2)
        child.poll.return_value = None
        with patch.object(pc_budget, "sample", return_value={}):
            self.assertRaises(TimeoutExpired, pc_budget.observe, child, 0, {})

    def test_memory_hold_appears_on_disk_then_clears_without_losing_a_pass(self):
        with TemporaryDirectory() as d:
            run = local.Windows(Path(d) / "windows", "Media", {}, True)
            run.jobs[:] = ["self-check", "fixtures"]

            def ready(stage, *, on_hold):
                if stage == "fixtures":
                    on_hold({"stage": stage, "requiredMiB": 896})
                    report = local.load(run.receipt)
                    self.assertEqual(report["memoryHold"]["stage"], stage)
                    self.assertTrue(report["stages"]["self-check"]["passed"])
                    self.assertFalse(report["stages"][stage]["passed"])
                return {"waitSeconds": 2}

            def check(stage):
                report = local.load(run.receipt)
                self.assertNotIn("memoryHold", report)
                self.assertIn("pcStart", report["stages"][stage])

            with (
                patch.object(local, "environment", return_value=({}, {})),
                patch.object(local, "source", return_value={}),
                patch.object(pc_budget, "ready", side_effect=ready),
                patch.object(pc_budget, "drained", return_value={}),
                patch.object(run, "run_stage", side_effect=check) as runner,
            ):
                self.assertTrue(run.run())
            self.assertEqual(runner.call_count, 2)
            self.assertNotIn("memoryHold", local.load(run.receipt))

    def test_one_flutter_worker_with_coverage(self):
        with TemporaryDirectory() as d:
            session = local.Windows(Path(d), "Quick", {}, True)
            session.stages["quick"] = {}
            session.flutter = ["flutter"]
            with (
                patch.object(session, "invoke", return_value="") as runner,
                patch.object(
                    local,
                    "flutter_cases",
                    return_value=([("case.dart::ok", "passed")], True),
                ),
            ):
                with self.assertRaisesRegex(ValueError, "Missing LCOV receipt"):
                    session.flutter_test("quick", ["test/case.dart"])
            args = runner.call_args.args[1]
            self.assertIn("--coverage", args)
            self.assertEqual(
                [s for s in args if str(s).startswith("--concurrency")],
                ["--concurrency=1"],
            )


class LineReports(unittest.TestCase):
    def test_committed_coverage_is_independent_of_later_edits(self):
        with (
            TemporaryDirectory() as tmp,
            patch.object(local, "ROOT", Path(tmp)),
            patch.object(local, "EDITOR", Path(tmp) / "editor"),
        ):
            root = Path(tmp)
            app = root / "editor" / "lib"
            app.mkdir(parents=True)
            source = app / "sample.dart"
            source.write_text("void f() {\n print(42);\n}\n", encoding="utf8")
            local.git("init", "-q", cwd=root)
            local.git("add", "editor/lib/sample.dart", cwd=root)
            # Only the tree used by CI line checks matters. The temporary repo
            # needs no network access, identity, commit hooks or signing settings.
            tree = local.git("write-tree", cwd=root)
            trace = root / "sample.lcov"
            trace.write_text(
                "SF:lib/sample.dart\nDA:2,1\nLF:1\nLH:1\nend_of_record\n",
                encoding="utf8",
            )
            source.write_text("void f() {}\n", encoding="utf8")
            (app / "second.dart").write_text("// later\n", encoding="utf8")
            self.assertRaises(ValueError, local.coverage, [trace])
            row = local.coverage([trace], tree)
            self.assertEqual(row["covered"], 1)
            self.assertEqual(row["absent"], [])
            with self.assertRaises(ValueError):
                local.coverage([trace], "HEAD")

    def test_archive_ignores_columns_noncode_and_unselected_sources(self):
        input = (
            "/a.swift:\n  1: *\n 2: 0\n 3: 10 [\n(1,4,0)\n]\n 4: 0\n/b.swift:\n 1: 20\n"
        )
        self.assertEqual(
            line_coverage.file_index(input, {"/a.swift"}),
            {"/a.swift": {2: False, 3: True, 4: False}},
        )
        detail = "SF:a.swift\nDA:2,0\nDA:3,10\nDA:4,0\nend_of_record\nSF:b.swift\nDA:1,20\nend_of_record\n"
        self.assertEqual(
            line_coverage.lcov(detail, {"a.swift"}),
            {"a.swift": {2: False, 3: True, 4: False}},
        )

    def test_ios_distinct_archive_rows_reconcile_when_report_repeats_function(self):
        files = {"/a.swift": (2, 3)}
        data, measured, differences = line_coverage.ios_rows(
            "/a.swift:\n  1: *\n  2: 1\n  3: 0\n", files
        )
        self.assertEqual(measured["/a.swift"], (1, 2))
        self.assertEqual(differences, {"a.swift": [1, 2, 2, 3]})
        archive = {
            "/a.swift": [
                {"line": 1, "isExecutable": False},
                {"line": 2, "isExecutable": True, "executionCount": 1},
                {"line": 3, "isExecutable": True, "executionCount": 0},
            ]
        }
        line_coverage.check_archive(archive, data, files)
        archive["/a.swift"][2]["executionCount"] = 1
        with self.assertRaises(ValueError):
            line_coverage.check_archive(archive, data, files)

    def test_llvm_function_total_is_not_a_distinct_line_count(self):
        with TemporaryDirectory() as td:
            file = Path(td) / "Example.swift"
            file.write_text("func f() {\n  task { run() }\n}\n")
            raw = f"SF:{file}\nDA:1,1\nDA:2,1\nDA:3,0\nLH:3\nLF:4\nend_of_record\n"
            row = line_coverage.probe_rows(raw, {str(file): (3, 4)}, file.parent)
            self.assertEqual(row["functionLineTotals"]["Example.swift"], [3, 4])
            self.assertEqual([row["covered"], row["lines"]], [2, 3])
            self.assertEqual(row["perFile"]["Example.swift"]["missing"], [3])
            with self.assertRaises(ValueError):
                line_coverage.probe_rows(raw, {str(file): (2, 3)}, file.parent)

    def test_nested_conditions_and_aggregate_count_production_once(self):
        code = "func f() {\n#if targetEnvironment(simulator)\nfoo()\n#if EDITOR_REMOTE_QA\nbar()\n#endif\n#else\nrelease()\n#endif\n}\n"
        with TemporaryDirectory() as td:
            path = Path(td) / "App.swift"
            path.write_text(code)
            files = {str(path): (3, 4)}

            def collect(last):
                return line_coverage.gather(
                    files,
                    {str(path): {1: not last, 3: True, 5: True, 10: last}},
                    path.parent,
                    True,
                )

            a, b = collect(False), collect(True)
            self.assertEqual(a["omittedSimulatorOnly"], {"App.swift": [3, 5]})
            self.assertEqual(a["perFile"]["App.swift"]["missing"], [10])
            c = line_coverage.merge([a, a, b])
            self.assertEqual((c["lines"], c["covered"]), (2, 2))
            c["perFile"]["App.swift"]["covered"] = 1
            with self.assertRaises(ValueError):
                line_coverage.merge([c])
            with self.assertRaises(ValueError):
                line_coverage.excluded("#if OTHER\n#endif")

    def test_disposable_probe_flags_and_only_linked_engine_objects(self):
        with TemporaryDirectory() as folder:
            base = Path(folder)
            target = base / "Package.swift"
            package = (line_coverage.ROOT / "Package.swift").read_bytes()
            target.write_bytes(package)
            original = line_coverage.instrument(target)
            self.assertEqual(original, package)
            self.assertEqual(target.read_bytes().count(b"-profile-coverage-mapping"), 1)
            self.assertIn(
                b".when(platforms: [.iOS], configuration: .debug)", target.read_bytes()
            )
            self.assertRaises(ValueError, line_coverage.instrument, target)
            binary = base / "Runner.debug.dylib"
            self.assertEqual(line_coverage.profile_objects(binary), [])
            for name in ("ProbeCore", "Flutter"):
                framework = base / "Frameworks" / (name + ".framework")
                framework.mkdir(parents=True)
                (framework / name).touch()
            self.assertEqual(
                line_coverage.profile_objects(binary),
                ["-object", base / "Frameworks/ProbeCore.framework/ProbeCore"],
            )

    def test_counter_file_admission_includes_only_production_swift(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            runner = root / "Runner"
            runner.mkdir()
            code = runner / "A.swift"
            code.touch()

            def file(p):
                return {
                    "filename": p.as_posix(),
                    "summary": {"lines": {"covered": 1, "count": 2}},
                }

            data = [
                file(code),
                file(runner / "GeneratedPluginRegistrant.m"),
                file(runner / "<compiler-generated>"),
                file(root / "RunnerTests/SimulatorProvider.swift"),
                file(root / "RunnerTests/A.swift"),
            ]
            self.assertEqual(
                line_coverage.linked_swift(data, runner), {code.as_posix(): (1, 2)}
            )
            for bad in [
                data[1:],
                data + [file(code)],
                data + [file(runner / "Missing.swift")],
            ]:
                with self.assertRaises(ValueError):
                    line_coverage.linked_swift(bad, runner)

    def test_direct_simulator_counters_split_modules_and_reject_missing_phase(self):
        with TemporaryDirectory() as folder:
            base = Path(folder)
            ui, core = base / "Runner", base / "ProbeCore"
            ui.mkdir()
            core.mkdir()
            (ui / "A.swift").write_text(
                "f()\n#if EDITOR_REMOTE_QA\nfixture()\n#endif\n"
            )
            (core / "A.swift").write_text("g()\nh()\n")
            trace = []
            entries = []
            for p, other in [(ui, 3), (core, 2)]:
                path = (p / "A.swift").as_posix()
                trace.append(
                    f"SF:{path}\nDA:1,1\nDA:{other},2\nLH:2\nLF:2\nend_of_record\n"
                )
                entries.append(
                    {"filename": path, "summary": {"lines": {"covered": 2, "count": 2}}}
                )

            def mock(*args):
                if args[0] == "llvm-profdata":
                    return ""
                if "-summary-only" in args:
                    return json.dumps({"data": [{"files": entries}]})
                return "".join(trace)

            with (
                patch.object(line_coverage, "IOS", ui),
                patch.object(line_coverage, "MAC", core),
                patch.object(line_coverage, "tool", side_effect=mock),
            ):
                (base / "profile-restart").mkdir()
                (base / "profile-restart/run.profraw").touch()
                result = line_coverage.driven_coverage(base, "binary", ["restart"])
                self.assertEqual(result["Runner"]["covered"], 1)
                self.assertEqual(
                    result["Runner"]["omittedSimulatorOnly"], {"A.swift": [3]}
                )
                self.assertEqual(result["ProbeCore"]["covered"], 2)
                self.assertRaises(
                    ValueError,
                    line_coverage.driven_coverage,
                    base,
                    "binary",
                    ["checkpoint", "restart"],
                )
                self.assertRaises(
                    ValueError, line_coverage.driven_coverage, base, "binary", []
                )

    def test_reject_contradictory_swift_receipt(self):
        baseline = line_coverage.summarize({"File.swift": {1: True, 3: False, 4: True}})
        variants = [dict(lines=5), dict(files=4), dict(covered=1), dict(covered=True)]
        for diff in variants:
            with self.subTest(diff=diff), self.assertRaises(ValueError):
                line_coverage.merge([baseline | diff])
        entry = baseline["perFile"]["File.swift"]
        for diff in (
            dict(missing=[3, 3]),
            dict(ranges=[[1, 1], [1, 1], [3, 4]]),
            dict(ranges=[[3, 4], [1, 1]]),
            dict(ranges=[[0, 0], [3, 4]]),
            dict(ranges=[[1, 1], [3, 4], [42, 40]]),
        ):
            with self.subTest(diff=diff), self.assertRaises(ValueError):
                line_coverage.merge(
                    [baseline | {"perFile": {"File.swift": entry | diff}}]
                )

    def test_require_runner_archive_for_each_targeted_stage(self):
        sources = {"a.swift": {1: True, 2: False}}
        item = dict(
            **line_coverage.summarize(sources),
            sources={"layout": [1, 2]},
            absentStages=[],
            omittedSimulatorOnly={},
        )
        with TemporaryDirectory() as d:
            path = Path(d) / "a.swift"
            path.write_text("let ok = true\nlet waiting = false\n")
            receipts.verify_lines(item, Path(d), {"layout"})
            for delta in (
                dict(sources={"missing": [1, 2]}),
                dict(absentStages=["layout"]),
                dict(sources={"layout": [0, 2]}),
                dict(sources={"layout": [2, 2]}),
                dict(omittedSimulatorOnly={"a.swift": [1]}),
            ):
                self.assertRaises(
                    ValueError, receipts.verify_lines, item | delta, Path(d), {"layout"}
                )
            gallery = item | {"sources": {"gallery": [0, 2], "added": [1, 2]}}
            receipts.verify_lines(gallery, Path(d), {"gallery", "added"})
            self.assertRaises(
                ValueError,
                receipts.verify_lines,
                gallery | {"sources": {"gallery": [1, 2], "added": [0, 2]}},
                Path(d),
                {"gallery", "added"},
            )
            path.write_text("let ok = true\n")
            self.assertRaises(
                ValueError, receipts.verify_lines, item, Path(d), {"layout"}
            )
            path.write_text("#if EDITOR_REMOTE_QA\nlet waiting = false\n#endif\n")
            self.assertRaises(
                ValueError, receipts.verify_lines, item, Path(d), {"layout"}
            )

    def test_known_runner_build_flags_only(self):
        omitted = {
            p.name
            for p in line_coverage.IOS.glob("*.swift")
            if line_coverage.excluded(p.read_text(encoding="utf-8"))
        }
        self.assertEqual(
            omitted,
            {
                "AppDelegate.swift",
                "ZlarpLicenseService.swift",
                "WorkspaceDiagnostics.swift",
                "NativeMediaBridge.swift",
            },
        )


class DriverEvents(unittest.TestCase):
    def test_reopened_results_require_checks_before_save_and_resume(self):
        steps = list(REOPEN_REVIEWS)
        screens = ["restart-" + e[5:] for e in steps if e.startswith("view-")]
        self.assertTrue(reopen_checks(iter(steps), screens))
        for i, step in enumerate(steps):
            self.assertFalse(reopen_checks(steps[:i] + steps[i + 1 :], screens))
            self.assertFalse(reopen_checks(steps[:i] + [step] + steps[i:], screens))
        self.assertFalse(reopen_checks(steps[::-1], screens))
        for missing in screens:
            self.assertFalse(reopen_checks(steps, set(screens) - {missing}))

    def test_relaunch_contains_only_independent_existing_lanes(self):
        lanes = matrix("Relaunch")["include"]
        self.assertCountEqual(
            [(j["host"], j["lane"]) for j in lanes],
            [
                ("macos-15", "series"),
                ("macos-26", "reconnect"),
                ("macos-15", "upgrade"),
                ("macos-15", "presentation"),
                ("macos-26", "presentation"),
                ("macos-15", "small"),
            ],
        )
        for job in lanes:
            self.assertIn(job, matrix("All")["include"])

    def test_require_source_inspection_lens_and_result_in_order_with_real_stills(self):
        events = list(SERIES_REVIEWS)
        screens = ["workflows-" + e[5:] for e in events if e.startswith("view-")]
        self.assertEqual(len(screens), 7)
        self.assertIn("workflows-retry-running", screens)
        self.assertTrue(series_checks(["launch", *events, "complete"], screens))
        for i in range(len(events)):
            self.assertFalse(series_checks(events[:i] + events[i + 1 :], screens))
            self.assertFalse(series_checks([*events, events[i]], screens))
        self.assertFalse(series_checks(events[::-1], screens))
        for i in range(len(screens)):
            self.assertFalse(series_checks(events, screens[:i] + screens[i + 1 :]))

    def test_instruments_activation_is_a_measured_precondition(self):
        with (
            patch(
                "resources.subprocess.check_output",
                side_effect=["iPhone (other)", "iPhone (sim-id)"],
            ),
            patch("resources.time.sleep"),
        ):
            resources.confirm_target("SIM-ID")
        with (
            patch(
                "resources.subprocess.check_output",
                return_value="unavailable iPhone (sim-id)",
            ),
            patch("resources.time.sleep"),
        ):
            self.assertRaises(RuntimeError, resources.confirm_target, "sim-id")
        self.assertEqual(
            resources.trace_error("launch target on device: permission denied"),
            "permission",
        )
        self.assertEqual(resources.trace_error("attach device timed out"), "timed-out")
        with TemporaryDirectory() as d:
            path = Path(d) / "trace.xml"
            path.write_text("<result><row/></result>")
            self.assertRaises(ValueError, resources.parse_trace, path)
            path.write_text(
                '<result><row><thread id="7" fmt="Main Thread"/><backtrace id="1"/></row><row><thread ref="7"/><backtrace ref="1"/></row></result>'
            )
            result = resources.parse_trace(path)
            self.assertEqual(
                (
                    result["mainThread"],
                    result["rows"],
                    result["topStack"],
                    result["uniqueStacks"],
                ),
                (2, 2, 2, 1),
            )

    def test_custom_pair_rejects_mixed_up_or_missing_overrides(self):
        originals = {"custom/a/Pair..A.png": "a", "custom/b/Pair..A.png": "b"}

        def row(source, iso, *, lens=24, name=None):
            return dict(
                source=source,
                kind="png",
                group="custom",
                name=name or source + ".PNG",
                patch={"values": {"iso": iso, "focalLength35mm": lens}},
            )

        a, b = row("a", 2101), row("b", 388)
        driven.check_custom_pair([b, a], originals)
        for bad in [
            [a, a],
            [b],
            [row("a", 388), b],
            [a, row("b", 2101)],
            [row("a", 388), row("b", 2101)],
            [a, row("b", 388, lens=13)],
            [a, row("b", 388, name="a.png")],
        ]:
            with self.assertRaises(ValueError):
                driven.check_custom_pair(bad, originals)

    def test_live_driver_and_invalid_widget_keys(self):
        controller.check_driver_events(
            (local.EDITOR / "test/qa/driven.dart").read_text(encoding="utf-8")
        )
        controller.check_driver_events("await tap('default', finder:key('choice_1'));")
        for command in [
            "await tap('choice_1');",
            "await tap('setting_removeLocation');",
            'shot("view.1");',
            "event('user-$name!');",
        ]:
            with self.assertRaises(ValueError):
                controller.check_driver_events(command)


class CheckedVersions(unittest.TestCase):
    def test_pins_verify_both_versions_without_confusing_them_with_imports(self):
        prior = dict(
            id="first",
            planID="old",
            outputSHA256="before",
            metadataPatch={"values": {}},
        )
        active = dict(
            id="second",
            planID="new",
            outputSHA256="after",
            metadataPatch={"values": {"latitude": 1, "longitude": 2}},
        )
        doc = dict(origin="Files", history=[prior], processing=active)
        clip = dict(origin="Photos original", history=[])
        observed = picker_outputs.version_rows([("one", doc), ("two", clip)], "pins")
        self.assertEqual([key for key, _ in observed], ["one", "one", "two"])
        self.assertEqual([s["processing"] for _, s in observed[:2]], [prior, active])
        self.assertEqual(doc["history"], [prior])
        for bad in (
            dict(history=[]),
            dict(history=[active]),
            dict(processing=prior),
            dict(processing=dict(active, planID=prior["planID"])),
            dict(processing=dict(active, metadataPatch={"values": {"latitude": 1}})),
            dict(history=[dict(prior, metadataPatch=active["metadataPatch"])]),
        ):
            self.assertRaises(
                ValueError,
                picker_outputs.version_rows,
                [("one", dict(doc, **bad))],
                "pins",
            )


class PresetExchange(unittest.TestCase):
    def test_reconnect_verifier_binds_both_pickers_to_the_original_plan(self):
        from copy import deepcopy

        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            seeds = root / "picker"
            seeds.mkdir()
            for name in ("Canvas.png", "Motion.mp4"):
                (seeds / name).write_bytes(name.encode())
            picker_outputs.disconnect(root, root)
            parsed = json.loads(
                (
                    root
                    / "Library/Application Support/NativeMediaSessions/editor-state.json"
                ).read_text()
            )
            self.assertEqual(parsed, picker_outputs.recovery_plan(seeds))
            self.assertRaises(FileExistsError, picker_outputs.disconnect, root, root)
            before = parsed["queue"]
            jobs = deepcopy(before)
            manifests = {}
            for i, (job, origin) in enumerate(
                zip(jobs, ["Files", "Photos original"], strict=True)
            ):
                uid = f"test-{i}"
                job.update(
                    status="completed",
                    sessionId=uid,
                    processingId=f"done-{i}",
                    planId=f"change-{i}",
                )
                manifests[uid] = dict(
                    id=uid,
                    origin=origin,
                    sourceSHA256=job["sourceDigest"],
                    history=[],
                    processing=dict(
                        id=job["processingId"],
                        planID=job["planId"],
                        metadataPatch=job["patch"],
                        outputDisplayName=job["reservedName"],
                        integrity=dict(status="verified"),
                    ),
                )
            verify = picker_outputs.recovery_rows
            verify(before, jobs, manifests)
            for changes in [
                dict(status="failed"),
                dict(automaticSave=True),
                dict(reservedName="OTHER.PNG"),
                dict(patch=jobs[1]["patch"]),
                dict(attempt=2),
                dict(processingId="missing"),
                dict(planId=before[0]["planId"]),
            ]:
                self.assertRaises(
                    ValueError,
                    verify,
                    before,
                    [dict(jobs[0], **changes), jobs[1]],
                    manifests,
                )
            for changes in [
                dict(origin="Files"),
                dict(reconnectedFrom="old"),
                dict(sourceSHA256=jobs[0]["sourceDigest"]),
            ]:
                self.assertRaises(
                    ValueError,
                    verify,
                    before,
                    jobs,
                    dict(manifests, **{"test-1": dict(manifests["test-1"], **changes)}),
                )
            self.assertRaises(
                ValueError, verify, before, jobs, dict(manifests, extra={})
            )

    def test_export_is_exact_and_names_are_distinct_after_restart(self):
        with TemporaryDirectory() as name:
            root = Path(name)
            external = root / "provider"
            data = root / "app"
            docs = data / "Documents"
            store = data / "Library/Application Support/MediaWorkspace2"
            for folder in (external, docs, store):
                folder.mkdir(parents=True)
            (external / "RecipeKit.json").write_bytes(picker_outputs.recipe_bytes())
            target = docs / "Metadata-Presets.json"
            target.write_bytes(picker_outputs.recipe_bytes())
            pair = picker_outputs.recipe_fixture()["items"]
            with closing(sqlite3.connect(store / "workspace-v2.sqlite")) as db:
                db.execute("CREATE TABLE presets (id TEXT PRIMARY KEY, body BLOB)")
                for i, item in enumerate(pair * 2):
                    row = dict(item)
                    if i >= 2:
                        row.update(
                            name=item["name"] + " (2)",
                            id="132BA5BB-FD09-405D-9019-20F82E22B3D" + str(i),
                        )
                    db.execute(
                        "INSERT INTO presets VALUES(?,?)", (str(i), json.dumps(row))
                    )
                db.commit()
                check = picker_outputs.inspect_recipes
                self.assertEqual(check(data, external)["stored"], 4)
                extra = docs / "Metadata-Presets 2.json"
                extra.write_bytes(picker_outputs.recipe_bytes())
                self.assertRaisesRegex(
                    ValueError, "one preset export", check, data, external
                )
                extra.unlink()
                target.write_bytes(target.read_bytes().replace(b"400", b"401"))
                self.assertRaisesRegex(ValueError, "unreviewed", check, data, external)
                target.write_bytes(picker_outputs.recipe_bytes())
                db.execute(
                    "UPDATE presets SET body=? WHERE id='3'", (json.dumps(pair[1]),)
                )
                db.commit()
                self.assertRaisesRegex(
                    ValueError, "duplicate preset id", check, data, external
                )


class JournalReadback(unittest.TestCase):
    def test_repeated_retry_needs_one_exact_unchanged_output_and_receipt(self):
        with TemporaryDirectory() as tmp, closing(sqlite3.connect(":memory:")) as db:
            folder = Path(tmp)
            lab = folder / "Library/Application Support/UserInterfaceLab"
            sandbox = lab.parent / "MediaWorkspace2" / "item"
            export = folder / "Documents" / "Processed Media"
            for f in (lab, sandbox, export):
                f.mkdir(parents=True)
            (lab / "held-name").write_bytes(b"Reserved by another copy")
            (lab / "substituted").write_bytes(b"Disposable substituted bytes")
            target = sandbox / "output-B.png"
            target.write_bytes(b"verified")
            record = dict(
                id="item",
                source="frozen",
                name="example.png",
                processing="copy",
                digest=sha256(b"verified").hexdigest(),
            )
            manifests = {"item": dict(history=[], processing=dict(planID="edit"))}
            plan = dict(
                session="item", name="example.png", source="frozen", automaticSave=False
            )
            proof = dict(id="copy", digest=record["digest"])
            saved = dict(id="copy", kind="files", state="saved")
            for table, body in (
                ("plans", plan),
                ("attempts", 4),
                ("prepared", proof),
                ("deliveries", saved),
            ):
                db.execute(f"CREATE TABLE {table} (id TEXT PRIMARY KEY, body BLOB)")
                db.execute(
                    f"INSERT INTO {table} VALUES(?,?)",
                    (
                        "copy-files" if table == "deliveries" else "edit",
                        json.dumps(body),
                    ),
                )

            def evidence():
                return driven.verify_single_retry(db, lab, manifests, record)

            self.assertEqual(
                evidence(), dict(attempts=4, confirmed=1, unchanged=True, retained=1)
            )
            for table, bad in (
                ("attempts", 3),
                ("plans", plan | {"source": "changed"}),
                ("prepared", proof | {"id": "another"}),
                ("deliveries", saved | {"state": "canceled"}),
            ):
                with self.subTest(table=table):
                    db.execute("SAVEPOINT fixture")
                    db.execute(f"UPDATE {table} SET body=?", (json.dumps(bad),))
                    self.assertRaises(ValueError, evidence)
                    db.execute("ROLLBACK TO fixture")
                    db.execute("RELEASE fixture")
            for p in (
                export / "other",
                sandbox / "output-extra.png",
                lab / "held-name",
                lab / "substituted",
                lab / "held-input",
                target,
            ):
                initial = p.read_bytes() if p.exists() else None
                p.write_bytes(b"residue")
                self.assertRaises(ValueError, evidence)
                if initial is not None:
                    p.write_bytes(initial)
                else:
                    p.unlink()
            self.assertEqual(evidence()["confirmed"], 1)

    def test_both_request_groups_complete_and_distinct(self):
        from uuid import UUID

        for size in [50, 100]:
            ids = [str(UUID(int=i + 20)) for i in range(size)]
            rows = [
                (
                    key + "-" + kind,
                    dict(
                        id=key,
                        kind=kind,
                        state="saved",
                        receipt=str(UUID(int=n + 1)),
                        attempt=str(UUID(int=n + 3)),
                    ),
                )
                for key in ids
                for n, kind in enumerate(["files", "archive"])
            ]
            self.assertEqual(driven.verify_delivery_groups(ids, rows), 2 * size)
            for bad in (rows[:-1], rows + [rows[1]], rows[1:] + [rows[1]]):
                with self.assertRaises(ValueError):
                    driven.verify_delivery_groups(ids, bad)
            key, row = rows[-1]
            for fields in [
                {"state": "pending"},
                {"receipt": str(UUID(int=6))},
                {"kind": "files"},
            ]:
                with self.assertRaises(ValueError):
                    driven.verify_delivery_groups(
                        ids, [*rows[:-1], (key, {**row, **fields})]
                    )
            for _, row in rows:
                row["attempt"] = row["receipt"]
            with self.assertRaises(ValueError):
                driven.verify_delivery_groups(ids, rows)


class Scratch(unittest.TestCase):
    def setUp(self):
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.d = Path(scratch.name)


class Isolation(Scratch):
    def test_powershell_and_python_launchers_accept_the_same_modes(self):
        for scope, modes in (
            ("local", local.MODES),
            ("remote", controller.REMOTE_MODES),
        ):
            script = (local.ROOT / f"run-{scope}-qa.ps1").read_text(encoding="utf8")
            declaration = re.search(r"ValidateSet\(([^)]+)\)", script)
            self.assertIsNotNone(declaration)
            self.assertCountEqual(re.findall(r"'(\w+)'", declaration[1]), modes)
        self.assertIn("Diagnostics", controller.REMOTE_MODES)
        self.assertIn("Controls", controller.REMOTE_MODES)
        self.assertIn("Core", controller.REMOTE_MODES)
        self.assertEqual(
            {j["lane"] for j in matrix("Core")["include"]}, {"native", "simulator"}
        )
        self.assertEqual(
            re.findall(
                r"'(\w+)'",
                re.search(
                    r"ValidateSet\(([^)]+)\)",
                    (local.ROOT / "run-qa.ps1").read_text(encoding="utf8"),
                )[1],
            ),
            ["Everything"],
        )

    def test_old_checkpoint_driver_excludes_modern_hooks_but_keeps_real_commit(self):
        source = local.EDITOR / "test/qa/driven.dart"
        with TemporaryDirectory() as tmp:
            driver = Path(tmp) / "driven.dart"
            shutil.copyfile(source, driver)
            upgrade.checkpoint_driver(driver)
            text = driver.read_text(encoding="utf8")
        self.assertNotIn("package:metadata_editor/workspace/", text)
        self.assertNotIn("beforeNext", text)
        self.assertNotIn("checkCustomLens", text)
        self.assertNotIn("restoreVersion", text)
        self.assertIn("await super.executePlan(", text)
        self.assertIn("await checkpoint();", text)
        self.assertIn("await tap('primaryreviewAction')", text)
        self.assertIn("await onHeld!();", text)
        self.assertIn("phase == 'checkpoint', 'old-build'", text)

    def test_upgrade_adapter_requires_distinct_builds(self):
        job = matrix("Upgrade")["include"][0]
        self.assertIn(job, matrix("All")["include"])
        self.assertTrue(
            {"previous-version", "update", "current-version"}
            <= receipts.required(job)[0]
        )
        with self.assertRaises(ValueError):
            upgrade.span("x x a", "x", "a")
        workflow = (local.ROOT / ".github/workflows/remote-qa.yml").read_text(
            encoding="utf8"
        )
        self.assertIn("ref: " + upgrade.PRIOR, workflow)
        self.assertIn("if: matrix.lane == 'upgrade'", workflow)

    def test_saved_status_requires_the_two_states_and_back_to_the_same_settings(self):
        marks = [
            ["ACT", "launch"],
            ["CHECK", "live-status"],
            ["SCREEN", "license-verified"],
            ["TAP", "restore-saved"],
            ["CHECK", "cached-status"],
            ["SCREEN", "license-cached"],
            ["CHECK", "link-origin"],
            ["SCREEN", "linked-diagnostics"],
            ["CHECK", "link-unwound"],
            ["CHECK", "cached-return"],
            ["CHECK", "after-close-license"],
            ["SCREEN", "license-return"],
            ["JOURNEY", "cached-restore-and-back"],
            ["ACT", "launch"],
        ]
        paths = {"admission-" + k for tag, k in marks if tag == "SCREEN"}
        self.assertTrue(receipts.saved_license_feedback(marks, paths))
        for i in range(1, len(marks) - 1):
            self.assertFalse(
                receipts.saved_license_feedback(marks[:i] + marks[i + 1 :], paths)
            )
        for cut in paths:
            self.assertFalse(receipts.saved_license_feedback(marks, paths - {cut}))
        for extra in (marks[0], marks[3]):
            self.assertFalse(
                receipts.saved_license_feedback(marks[:3] + [extra] + marks[3:], paths)
            )
        self.assertFalse(receipts.saved_license_feedback(marks[::-1], paths))

    def test_locked_workspace_needs_failure_same_process_retry_and_screens(self):
        marks = [
            ["ACT", "launch"],
            ["CHECK", "workspace-read"],
            ["CHECK", "retry-available"],
            ["SCREEN", "locked-projects"],
            ["CHECK", "failure-retained"],
            ["CHECK", "retry-projects"],
            ["TAP", "retry-projects"],
            ["CHECK", "workspace-reopened"],
            ["SCREEN", "projects-restored"],
            ["CHECK", "theme-restored"],
            ["SCREEN", "restored-appearance"],
            ["JOURNEY", "startup-recovery"],
        ]
        images = [
            "admission-locked-projects",
            "admission-projects-restored",
            "admission-restored-appearance",
        ]
        self.assertTrue(receipts.startup_recovery(marks, images))
        for i in (1, 2, 3, 4, 6, 7, 8, 9, 10, 11):
            self.assertFalse(
                receipts.startup_recovery(marks[:i] + marks[i + 1 :], images)
            )
        for path in images:
            self.assertFalse(receipts.startup_recovery(marks, set(images) - {path}))
        self.assertFalse(receipts.startup_recovery(marks[::-1], images))
        for extra in [marks[0], marks[6]]:
            self.assertFalse(
                receipts.startup_recovery(marks[:5] + [extra] + marks[5:], images)
            )

    def test_late_check_needs_explicit_retry_and_its_two_views(self):
        marks = [
            ["CHECK", "late-start"],
            ["CHECK", "check-delayed"],
            ["SCREEN", "delayed"],
            ["TAP", "check-again"],
            ["CHECK", "check-restored"],
            ["SCREEN", "verified-again"],
            ["JOURNEY", "late-reply-recovery"],
        ]
        screens = {"renewal-delayed", "renewal-verified-again"}
        self.assertTrue(receipts.overdue_recovery(marks, screens))
        for i in range(len(marks)):
            self.assertFalse(
                receipts.overdue_recovery(marks[:i] + marks[i + 1 :], screens)
            )
        for s in screens:
            self.assertFalse(receipts.overdue_recovery(marks, screens - {s}))
        for extra in [["ACT", "launch"], marks[3]]:
            self.assertFalse(
                receipts.overdue_recovery(marks[:3] + [extra] + marks[3:], screens)
            )

    def test_admission_replay_uses_existing_gates_and_no_release_job(self):
        tasks = matrix("AdmissionReplay")["include"]
        self.assertEqual(
            tasks,
            [
                matrix(mode)["include"][0]
                for mode in ("Keychain", "Reconnect", "Presentation", "Documents")
            ],
        )
        self.assertEqual(len(set((j["host"], j["lane"]) for j in tasks)), 4)

    def test_recovery_replay_includes_retry_feedback_without_another_document_export_job(
        self,
    ):
        jobs = matrix("RecoveryReplay")["include"]
        self.assertEqual(
            jobs,
            [
                j
                for mode in ("Keychain", "Reconnect", "Presentation", "Recovery")
                for j in matrix(mode)["include"]
            ],
        )
        self.assertEqual(
            [j["lane"] for j in jobs],
            ["simulator", "reconnect", "presentation", "interruption", "series"],
        )
        self.assertFalse(any(j["mode"] in ("Release", "Documents") for j in jobs))

    def test_reopen_is_limited_to_admission_photos_and_termination(self):
        jobs = matrix("Reopen")["include"]
        self.assertEqual(
            [(j["host"], j["lane"], j["mode"]) for j in jobs],
            [
                ("macos-15", "simulator", "Keychain"),
                ("macos-26", "presentation", "Presentation"),
                ("macos-26", "interruption", "Driven"),
            ],
        )
        for job in jobs:
            self.assertTrue(
                any(job in matrix(m)["include"] for m in ("All", "Keychain"))
            )

    def test_photos_camera_card_requires_the_right_format_and_no_fallback(self):
        good = [
            ["CHECK", "info-" + k]
            for k in "device brand lens equivalent aperture codec pixels fps info".split()
        ]
        for host, marks in (
            ("macos-26", good),
            ("macos-15", [*good, ["CHECK", "info-hevc"]]),
        ):
            self.assertTrue(receipts.photos_card(marks, host))
            for i in range(len(marks)):
                self.assertFalse(receipts.photos_card(marks[:i] + marks[i + 1 :], host))
            for fallback in ("info-technical", "info-missing"):
                self.assertFalse(
                    receipts.photos_card(marks + [["CHECK", fallback]], host)
                )
        self.assertFalse(receipts.photos_card(good, "macos-15"))

    def test_all_command_plans_have_checks(self):
        for m in local.MODES:
            self.assertGreaterEqual(len(local.local_plan(m)), 3)
        for m in controller.REMOTE_MODES:
            jobs = matrix(m)["include"]
            self.assertTrue(jobs)
            self.assertEqual(len(set((j["lane"], j["host"]) for j in jobs)), len(jobs))
            for j in jobs:
                self.assertIn(j["host"], ("macos-15", "macos-26"))
                self.assertLessEqual(j["timeout"], 90)
                self.assertTrue(receipts.required(j)[0])
        self.assertEqual(
            {"small", "standard", "pro", "max"},
            set(j["lane"] for j in matrix("Visual")["include"]),
        )
        self.assertEqual(matrix("All")["include"][-4:], matrix("Visual")["include"])
        for mode in ("Modern", "Documents", "Presentation", "Portrait", "Reconnect"):
            for job in matrix(mode)["include"]:
                self.assertIn(job, matrix("All")["include"])
        for m in ("release live", "", "publish"):
            self.assertRaises(ValueError, matrix, m)
            self.assertRaises(ValueError, local.local_plan, m)

    def test_private_return_is_opt_in_and_single_recipient(self):
        key = "age1pq1" + "q" * 1952
        suffix = "QA-Return-To: " + key
        self.assertIsNone(sealed_return.recipient("Run all checks"))
        self.assertEqual(sealed_return.recipient("Run\n\n" + suffix + "\n"), key)
        for message in (
            suffix + "\n" + suffix,
            suffix + " more",
            suffix + "\nextra",
            "QA-Return-To: -R other",
            "QA-Return-To: age1",
        ):
            with self.assertRaises(ValueError):
                sealed_return.recipient(message)
        self.assertFalse(remote.allowed("verified.age"))
        self.assertFalse(remote.allowed("editor.ipa"))

    def test_return_does_not_stage_plaintext_or_an_incomplete_file(self):
        target = self.d / "verified.age"
        source = self.d / "source"
        source.write_bytes(b"test fixture")
        for data in (b"", b"test fixture", b"X" * 128):

            def invalid(command, **args):
                Path(command[command.index("-o") + 1]).write_bytes(data)

            with patch.object(sealed_return.subprocess, "run", side_effect=invalid):
                with self.assertRaises(ValueError):
                    sealed_return.seal(source, target, "recipient", "age")
            self.assertFalse(target.exists())
            self.assertEqual(source.read_bytes(), b"test fixture")

    def test_workflow_boundary(self):
        controller.check_workflows(local.ROOT)
        dest = self.d / ".github/workflows"
        shutil.copytree(local.ROOT / ".github/workflows", dest)
        f = dest / "remote-qa.yml"
        original = f.read_text(encoding="utf8")
        for before, after in (
            ("contents: read", "contents: write"),
            ("build/qa-transfer/verified.age", "build/editor/*.ipa"),
            ("build/qa-public/summary.json", "build/editor/*.ipa"),
            ("retention-days: 1", "retention-days: 30"),
            ("ubuntu-latest", "self-hosted"),
            ("actions/checkout", "other/task"),
            ("persist-credentials: false", "persist-credentials: true"),
            ("bash scripts/qa/run.sh", "gh release create"),
            ("branches: [", "branches: [main,"),
        ):
            self.assertIn(before, original)
            f.write_text(original.replace(before, after), encoding="utf8")
            with self.assertRaises(ValueError):
                controller.check_workflows(self.d)
        f.write_text(original, encoding="utf8")
        (dest / "extra.yaml").write_text("on: push")
        self.assertRaises(ValueError, controller.check_workflows, self.d)

    def test_local_branch_cannot_push(self):
        for dirty, branch, rev in [
            (True, remote.BRANCH, SHA),
            (False, "main", SHA),
            (False, remote.BRANCH, SHA[:7]),
        ]:
            with patch.object(controller, "git") as git:
                self.assertRaises(
                    ValueError,
                    controller.guard,
                    dict(dirty=dirty, branch=branch, sha=rev),
                )
                git.assert_not_called()

    def test_only_reviewed_commit_pushed(self):
        receipt = dict(dirty=False, branch=remote.BRANCH, sha=SHA)
        with (
            patch.object(controller.local, "source", return_value=receipt),
            patch.object(controller, "guard", return_value="b" * 40),
            patch.object(
                controller,
                "git",
                side_effect=["Quick", "", "a" * 40 + "\t" + controller.REF],
            ) as git,
        ):
            with patch("builtins.print"):
                controller.send(receipt, "Quick")
            self.assertEqual(
                git.call_args_list[1].args,
                (
                    "-c",
                    "push.followTags=false",
                    "push",
                    "--no-follow-tags",
                    "--recurse-submodules=no",
                    "github",
                    SHA + ":" + controller.REF,
                ),
            )

    def test_retrieval_retains_completed_sibling_and_retry_provenance(self):
        base = dict(
            id=20,
            conclusion="failure",
            status="completed",
            run_attempt=1,
            head_sha=SHA,
            path=remote.PATH,
            head_branch=remote.BRANCH,
            event="push",
            repository={"full_name": remote.REPO},
            html_url="qa",
            created_at="then",
            updated_at="now",
            head_commit={"message": "qa"},
        )
        common = dict(
            html_url="url",
            started_at=None,
            completed_at=None,
            run_id=20,
            run_attempt=1,
            conclusion="success",
            steps=[],
        )
        before = [
            common | dict(name="plan"),
            common | dict(name="native / macos-15"),
            common
            | dict(
                name="simulator / macos-15",
                conclusion="cancelled",
                id=40,
                runner_id=0,
                runner_name="",
                labels=["macos-15"],
                check_run_url=f"https://api.github.com/repos/{remote.REPO}/check-runs/40",
            ),
        ]
        after = [common | dict(name=before[2]["name"], run_attempt=2)]
        reply = [
            base,
            dict(jobs=before),
            base | dict(run_attempt=2, conclusion="success"),
            dict(jobs=after),
        ]
        with (
            patch("remote.query", side_effect=reply),
            patch(
                "remote.checked",
                side_effect=[
                    json.dumps(
                        [
                            dict(
                                annotation_level="failure",
                                message=remote.CAPACITY_NOTICE,
                            )
                        ]
                    ),
                    "",
                ],
            ),
            patch(
                "remote.retrieve",
                side_effect=[[dict(name="native")], [dict(name="simulator")]],
            ) as get,
        ):
            folder, result = remote.collect(SHA, "20", self.d, retry_capacity=True)
            self.assertTrue(result)
            self.assertEqual(
                [c.args[0]["run_attempt"] for c in get.call_args_list], [1, 2]
            )
            meta = json.loads((folder / "run.json").read_bytes())
            self.assertEqual([j["attempt"] for j in meta["jobs"]], [1, 1, 2])
            self.assertEqual(meta["capacityRetries"][0]["attempt"], 1)
            self.assertEqual(
                len(receipts.bound_lanes(meta, matrix("Core")["include"])), 2
            )

        with (
            patch(
                "remote.query",
                side_effect=[
                    base | dict(run_attempt=2, conclusion="success"),
                    dict(jobs=after),
                    base,
                    dict(jobs=before),
                ],
            ),
            patch(
                "remote.checked",
                return_value=json.dumps(
                    [dict(annotation_level="failure", message=remote.CAPACITY_NOTICE)]
                ),
            ) as calls,
            patch(
                "remote.retrieve",
                side_effect=[[dict(name="native")], [dict(name="simulator")]],
            ),
        ):
            restored, ok = remote.collect(SHA, "20", self.d)
            self.assertTrue(ok)
            self.assertEqual(folder, restored)
            self.assertEqual(calls.call_count, 1)
            self.assertIn("api", calls.call_args.args)
        with patch("remote.query", return_value=base | dict(head_sha="b" * 40)):
            self.assertRaises(ValueError, remote.resumed_history, "20", 2, SHA)

    def test_run_identity_matters(self):
        run = dict(
            repository={"full_name": remote.REPO},
            head_sha=SHA,
            path=remote.PATH,
            head_branch=remote.BRANCH,
            event="push",
        )
        self.assertTrue(remote.match(run, SHA))
        for key in run:
            alt = run | {key: {"full_name": "x"} if key == "repository" else "other"}
            self.assertFalse(remote.match(alt, SHA))

    def test_never_retry_cancelled_or_failed_checks_after_execution(self):
        run = dict(id=20, conclusion="failure", run_attempt=1)
        name = "native / macos-15"
        stopped = dict(
            name=name,
            conclusion="cancelled",
            id=45,
            run_id=20,
            run_attempt=1,
            runner_id=0,
            runner_name="",
            steps=[],
            labels=["macos-15"],
            html_url="qa",
            check_run_url=f"https://api.github.com/repos/{remote.REPO}/check-runs/45",
        )
        note = [dict(annotation_level="failure", message=remote.CAPACITY_NOTICE)]
        with patch("remote.checked", return_value=json.dumps(note)) as gh:
            self.assertTrue(remote.resume_capacity(run, [stopped]))
            self.assertIn("--job", gh.call_args.args)
            self.assertIn("45", gh.call_args.args)
            gh.reset_mock()
            for key, value in dict(
                steps=[1],
                runner_name="real",
                runner_id=4,
                labels=["other"],
                check_run_url="other",
                conclusion="failure",
                run_attempt=2,
                run_id=54,
            ).items():
                self.assertFalse(remote.resume_capacity(run, [stopped | {key: value}]))
            self.assertFalse(
                remote.resume_capacity(
                    run | dict(run_attempt=remote.MAX_CAPACITY_ATTEMPTS),
                    [dict(stopped, run_attempt=remote.MAX_CAPACITY_ATTEMPTS)],
                )
            )
            gh.assert_not_called()
            k = remote.MAX_CAPACITY_ATTEMPTS - 1
            self.assertEqual(
                remote.capacity_only(
                    dict(run, run_attempt=k), [dict(stopped, run_attempt=k)]
                )[0]["id"],
                45,
            )
            gh.reset_mock()
            gh.return_value = "[]"
            self.assertFalse(remote.resume_capacity(run, [stopped]))
            gh.assert_called_once()

    def test_hosted_retry_reuses_only_unchanged_finished_siblings(self):
        # The attempts endpoint returns copied job objects with new API IDs.
        old = dict(
            name="plan",
            run_id=55,
            run_attempt=1,
            head_sha=SHA,
            runner_id=5,
            runner_name="host",
            labels=["ubuntu-latest"],
            started_at="then",
            completed_at="done",
            status="completed",
            steps=[dict(name="run", conclusion="success")],
            conclusion="success",
            id=100,
        )
        need = dict(old, name="series / macos-15", conclusion="cancelled", id=101)
        retried = dict(need, run_attempt=2, conclusion="success", id=102)
        inherited = dict(old, run_attempt=2, id=103)
        self.assertEqual(
            remote.combine([old, need], [retried, inherited], 55, 2), [old, retried]
        )
        for change in [
            dict(runner_id=6),
            dict(steps=[]),
            dict(head_sha="b" * 40),
            dict(run_id=56),
            dict(started_at="other"),
            dict(conclusion="failure"),
            dict(name="extra"),
        ]:
            self.assertRaises(
                ValueError,
                remote.combine,
                [old, need],
                [retried, inherited | change],
                55,
                2,
            )
        self.assertRaises(
            ValueError,
            remote.combine,
            [old, need],
            [retried, inherited, inherited],
            55,
            2,
        )

    def test_reopened_untagged_source_checks_absence_without_claiming_deletion(self):
        empty = dict()
        credit = {"IFD0:Artist": "Creator"}
        original = {"IFD0:Artist": "Test"}
        fields = {"latitude", "longitude", "altitude", "imageDirection"}
        values = {"artist": "Creator"}
        result = driven.verify_clean_reopen(values, fields, original, credit)
        self.assertEqual(set(result["fields"]), fields | {"artist"})
        self.assertRaises(
            ValueError, reader.check_picture, values, fields, original, credit, False
        )
        self.assertRaises(
            ValueError, driven.verify_clean_reopen, values, fields, original, empty
        )
        self.assertRaises(
            ValueError,
            driven.verify_clean_reopen,
            values,
            fields - {"altitude"},
            original,
            credit,
        )
        for name in fields:
            for suffix in ["", "Ref"]:
                tag = {"GPS:" + reader.IMAGE_TAGS[name] + suffix: "present"}
                self.assertRaises(
                    ValueError,
                    driven.verify_clean_reopen,
                    values,
                    fields,
                    original | tag,
                    credit,
                )
                self.assertRaises(
                    ValueError,
                    driven.verify_clean_reopen,
                    values,
                    fields,
                    original,
                    credit | tag,
                )

    def test_mixed_receipts_only_follow_capacity_retries(self):
        old = [
            dict(name="plan", conclusion="success", run_attempt=1),
            dict(name="native / macos-15", conclusion="success", run_attempt=1),
            dict(name="simulator / macos-15", conclusion="cancelled", run_attempt=1),
        ]
        current = [dict(old[2], run_id=55, run_attempt=2, conclusion="success")]
        jobs = remote.combine(old, current, 55, 2)
        self.assertEqual(jobs, old[:2] + current)
        for bad in [
            [],
            current * 2,
            [dict(current[0], run_id=56)],
            [dict(current[0], name=old[1]["name"])],
        ]:
            self.assertRaises(ValueError, remote.combine, old, bad, 55, 2)
        run = dict(
            id=55,
            jobs=[dict(name=j["name"], attempt=j["run_attempt"]) for j in jobs],
            run_attempt=2,
        )
        plan = matrix("Core")["include"]
        self.assertRaises(ValueError, receipts.bound_lanes, run, plan)
        run.update(capacityRetries=[dict(name=old[2]["name"], attempt=1)])
        self.assertEqual(
            set(receipts.bound_lanes(run, plan)),
            {"qa-55-1-macos-15-native", "qa-55-2-macos-15-simulator"},
        )
        run["capacityRetries"].append(dict(name=old[1]["name"], attempt=1))
        self.assertRaises(ValueError, receipts.bound_lanes, run, plan)

    def test_attempt_indices_reject_boolean_and_fractional_matches(self):
        job = matrix("Quick")["include"][0]
        name = job["lane"] + " / " + job["host"]
        for invalid in (True, 1.0, "1", -1, 0):
            step = dict(name=name, attempt=1)
            run = dict(id=2, run_attempt=1, jobs=[step])
            self.assertRaises(
                ValueError, receipts.bound_lanes, {**run, "run_attempt": invalid}, [job]
            )
            self.assertRaises(
                ValueError,
                receipts.bound_lanes,
                {**run, "jobs": [dict(step, attempt=invalid)]},
                [job],
            )
            run.update(
                run_attempt=2,
                jobs=[dict(name="plan", attempt=1), dict(name=name, attempt=2)],
                capacityRetries=[dict(name=name, attempt=invalid)],
            )
            self.assertRaises(ValueError, receipts.bound_lanes, run, [job])

    def test_retry_attempts_must_form_a_bounded_unbroken_history(self):
        plan = matrix("Quick")["include"]
        name = plan[0]["lane"] + " / " + plan[0]["host"]
        for k in [remote.MAX_CAPACITY_ATTEMPTS, remote.MAX_CAPACITY_ATTEMPTS + 1]:
            run = dict(
                id=5,
                run_attempt=k,
                jobs=[dict(name="plan", attempt=1), dict(name=name, attempt=k)],
                capacityRetries=[dict(name=name, attempt=i) for i in range(1, k)],
            )
            if k == remote.MAX_CAPACITY_ATTEMPTS:
                self.assertIn(
                    "qa-5-" + str(k) + "-" + plan[0]["host"] + "-" + plan[0]["lane"],
                    receipts.bound_lanes(run, plan[:1]),
                )
            else:
                self.assertRaises(ValueError, receipts.bound_lanes, run, plan[:1])
            run["capacityRetries"].pop(1)
            self.assertRaises(ValueError, receipts.bound_lanes, run, plan[:1])

    def test_no_private_artifacts(self):
        for name in (
            "sample.png",
            "../summary.json",
            "clips/input.mov",
            "raw.log",
            "build.ipa",
            "clips/A/name.mp4",
            "qa.zip",
            "repo.plist",
            "screens/0.jpg",
            "metrics.json.bak",
            "screens/a.png/../t.png",
        ):
            self.assertFalse(remote.allowed(name))
        for name in ("clips/layout.mp4", "screens/layout-gate.png", "release.json"):
            self.assertTrue(remote.allowed(name))

    def receipt(self, data, broken=False):
        stream = io.BytesIO()
        with ZipFile(stream, "w") as z:
            for name, content in data.items():
                z.writestr(name, json.dumps(content))
        body = stream.getvalue()
        entry = dict(
            name="qa-123-1-macos-15-small",
            id=7,
            expired=False,
            size_in_bytes=len(body),
            digest="sha256:" + ("0" * 64 if broken else sha256(body).hexdigest()),
        )
        with (
            patch.object(pc_budget, "ready", return_value={}),
            patch.object(remote, "query", return_value={"artifacts": [entry]}),
            patch.object(
                remote, "api", side_effect=lambda _, *, output: output.write(body)
            ),
        ):
            return remote.retrieve(dict(id=123, run_attempt=1, head_sha=SHA), self.d)

    def test_receipt_video_is_streamed_with_a_bounded_read_size(self):
        clip = "data" * (512 * 1024)
        read = ZipFile.read

        def small_only(z, member, *args, **kwargs):
            if member == "clips/small.mp4":
                self.fail("Whole video read into memory")
            return read(z, member, *args, **kwargs)

        with patch.object(ZipFile, "read", small_only):
            item = self.receipt({"summary.json": CHECK, "clips/small.mp4": clip})[0]
            self.assertEqual(
                item["members"]["clips/small.mp4"],
                sha256(json.dumps(clip).encode()).hexdigest(),
            )
            remote.recheck(self.d, item)

    def test_download_retry_discards_partial_archive(self):
        calls = []

        def answer(args, stdout, **kwargs):
            calls.append(args)
            if len(calls) == 1:
                stdout.write(b"previous partial content")
                raise remote.subprocess.CalledProcessError(1, args)
            stdout.write(b"new")

        with (
            patch.object(remote.subprocess, "run", side_effect=answer),
            patch.object(remote.time, "sleep"),
            io.BytesIO() as output,
        ):
            remote.api("artifacts/7/zip", output=output)
            self.assertEqual(output.getvalue(), b"new")
            self.assertEqual(len(calls), 2)

    def test_failed_member_never_leaves_a_partial_file(self):
        path = self.d / "clips/test.mp4"
        with io.BytesIO() as stream:
            with ZipFile(stream, "w") as z:
                z.writestr("clips/test.mp4", b"file")
            with ZipFile(stream) as z, patch.object(remote, "sha256") as digest:
                digest.return_value.update.side_effect = OSError("write stopped")
                self.assertRaises(OSError, remote.unpack, z, "clips/test.mp4", path)
        self.assertEqual(list(path.parent.iterdir()), [])

    def test_recheck_downloaded_receipts(self):
        artifact = self.receipt({"summary.json": CHECK})[0]
        receipt = self.d / artifact["name"] / "summary.json"
        remote.recheck(self.d, artifact)
        receipt.write_text("{}", encoding="ascii")
        self.assertRaises(ValueError, remote.recheck, self.d, artifact)
        receipt.unlink()
        self.assertRaises(ValueError, remote.recheck, self.d, artifact)

    def test_unbound_or_bad_receipts_rejected(self):
        for invalid in (
            {"metrics.json": {}},
            {"summary.json": CHECK, "raw.log": {}},
            {"summary.json": CHECK | {"QA_LANE": "max"}},
            {"inventory.json": CHECK | {"GITHUB_SHA": "b" * 40}},
        ):
            self.assertRaises(ValueError, self.receipt, invalid)
        item = {"summary.json": CHECK}
        self.assertRaises(ValueError, self.receipt, item, True)
        self.assertEqual(list(self.d.iterdir()), [])
        self.assertEqual(len(self.receipt(item)), 1)
        self.assertEqual(len(self.receipt(item)), 1)
        self.assertRaises(
            ValueError, self.receipt, {"summary.json": CHECK | {"modified": True}}
        )


class Events(Scratch):
    def parse(self, rows):
        path = self.d / "events"
        path.write_text("\n".join(map(json.dumps, rows)), encoding="utf8")
        return local.flutter_cases(path)

    def sample(self):
        return [
            dict(
                type="suite", suite=dict(path=r"D:\root\editor\test\qa\file.dart", id=5)
            ),
            dict(type="testStart", test=dict(id=1, name="fixture", suiteID=5)),
            dict(type="testDone", testID=1, result="success", hidden=True),
            dict(type="testStart", test=dict(id=2, name="real", suiteID=5)),
            dict(type="testDone", testID=2, result="success", skipped=False),
            dict(type="done", success=True),
        ]

    def test_duplicate_or_truncated_flutter_events(self):
        items = self.sample()
        self.assertEqual(self.parse(items), ([["qa/file.dart::real", "passed"]], True))
        self.assertFalse(self.parse(items[:-1])[1])
        self.assertFalse(self.parse(items[:-2] + items[-1:])[1])
        self.assertFalse(self.parse(items[:3] + items[-1:])[1])
        for row in [items[-2], items[-3]]:
            self.assertRaises(ValueError, self.parse, items[:-1] + [row] + items[-1:])
        self.assertRaises(ValueError, self.parse, items + [items[0]])

    def test_failure_and_skip_preserved(self):
        items = self.sample()
        for change, outcome in [
            ({"skipped": True}, "skipped"),
            ({"result": "failure"}, "failed"),
        ]:
            items[-2] = self.sample()[-2] | change
            self.assertEqual(self.parse(items)[0][-1][1], outcome)

    def test_truncated_or_inconsistent_dart_traces_stop_the_report(self):
        folder = self.d / "lib"
        folder.mkdir()
        (folder / "a.dart").write_text("int foo() => 1;\n")
        f = self.d / "run.lcov"
        original = "SF:lib/a.dart\nDA:1,1\nLF:1\nLH:1\nend_of_record\n"
        with patch.object(local, "EDITOR", self.d):
            for delta in (
                original.split("end_of_record")[0],
                original.replace("DA:1,1", "DA:1,1\nDA:1,0"),
                original.replace("DA:1,1", "DA:2,1"),
                original.replace("DA:1,1", "DA:1,-1"),
                original.replace("LH:1", "LH:0"),
                original.replace("LF:1", "LF:2"),
                original + "DA:1,1\n",
            ):
                with self.subTest(trace=delta), self.assertRaises(ValueError):
                    f.write_text(delta)
                    local.coverage([f])

    def test_analyzer_keeps_only_known_source_locations_and_rule_names(self):
        body = (
            "   info • private detail • test/bridge_contract_test.dart:70:9 • use_null_aware_elements\n"
            "\x1b[31merror\x1b[0m - hidden - lib\\media_bridge.dart:1:3 - undefined_method\n"
            "warning • hidden • /private/confidential.dart:3:9 • warning_rule\n"
            "error • hidden • lib/../confidential.dart:3:9 • hidden\n"
            "info • hidden • test/unknown_private_name.dart:3:9 • hidden\n"
            "warning • hidden • lib/media_bridge.dart:1:2 • extra detail\n"
        )
        result = evidence.parse(body, analyze=True)
        self.assertEqual(
            result["locations"],
            [
                "test/bridge_contract_test.dart:70:9 info use_null_aware_elements",
                "lib/media_bridge.dart:1:3 error undefined_method",
            ],
        )
        self.assertEqual(result["diagnostics"], {"analyzer": 2})
        self.assertNotIn("hidden", str(result))
        self.assertNotIn("private", str(result))
        self.assertNotIn("analyzer", evidence.parse(body)["diagnostics"])
        self.assertEqual(len(evidence.analyzer_notes(body * 32)), 30)

    def test_safe_relative_upgrade_diagnostic(self):
        body = (
            "warning - driven.dart:20:8 - Unused import: 'private' - unused_import\n"
            "warning - card-owner.dart:20:8 - private - unused_import\n"
            "warning - ../driven.dart:20:8 - private - unused_import\n"
            "error - drive_main.dart:8:1 - unknown - undefined_function\n"
        )
        row = evidence.parse(body, analyze=True)
        self.assertEqual(row["diagnostics"], {"analyzer": 2})
        self.assertEqual(
            row["locations"],
            [
                "test/qa/driven.dart:20:8 warning unused_import",
                "test/qa/drive_main.dart:8:1 error undefined_function",
            ],
        )
        self.assertNotIn("private", str(row))
        self.assertNotIn("owner", str(row))

    def test_lcov_union(self):
        folder = self.d / "lib"
        folder.mkdir()
        files = []
        for k in (0, 1):
            f = self.d / str(k)
            f.write_text(
                f"SF:lib/foo.dart\nDA:1,{k}\nDA:2,{1-k}\nDA:3,0\nLF:3\nLH:1\nend_of_record\nSF:lib/gen.g.dart\nDA:1,0\nLF:1\nLH:0\nend_of_record\n"
            )
            files.append(f)
        for name in ("gen.g.dart", "foo.dart", "missing.dart"):
            (folder / name).write_text("// code\n// second\n// third\n")
        with patch.object(local, "EDITOR", self.d):
            data = local.coverage(files)
            self.assertEqual(
                (data["covered"], data["lines"], data["absent"]),
                (2, 3, ["lib/missing.dart"]),
            )

    def test_native_suite_must_match_compiled_scope_even_if_total_is_exact(self):
        cases = [
            dict(
                name=name,
                tests=[
                    {
                        "class": "RunnerTests." + name,
                        "test": "testSame",
                        "status": "passed",
                    }
                ],
            )
            for name in ("ZlarpLicenseTests", "TransportTests", "WorkspaceTests")
        ]
        src = {
            item["name"] + ".swift": "final class "
            + item["name"]
            + ": XCTestCase {\n    func testSame() async throws {}\n}"
            for item in cases
        }
        proven = [row for item in cases[:2] for row in item["tests"]]
        with patch.object(receipts, "committed_source", return_value=src):
            receipts.confirm_native_scope(SHA, "license", proven)
            for alternative in (
                proven[:-1],
                proven + cases[2]["tests"],
                [proven[0], *cases[2]["tests"]],
                [proven[0], dict(proven[1], test="testDisplaced")],
            ):
                with self.assertRaises(ValueError):
                    receipts.confirm_native_scope(SHA, "license", alternative)

    def test_native_targets_match_current_minimum_and_disjoint_corpus(self):
        for mode, expected in [
            ("Simulator", {"native-tests": 174, "engine": 219}),
            ("Keychain", {"license": 32}),
            ("Workspace", {"workspace": 60}),
            ("Media", {"transactions": 4}),
            ("Diagnostics", {"address": 219, "thread": 219}),
        ]:
            job = matrix(mode)["include"][0]
            minimum = receipts.required(job)[1]
            for phase, n in expected.items():
                self.assertEqual(minimum[phase], n)
                root = local.ROOT / (
                    "Tests/ProbeCoreTests"
                    if phase in {"engine", "transactions", "address", "thread"}
                    else "editor/ios/RunnerTests"
                )
                paths = {
                    p.name: p.read_text(encoding="utf8") for p in root.glob("*.swift")
                }
                self.assertEqual(len(receipts.native_scope(paths, phase)), n, phase)

    def test_duplicate_or_missing_native_cases_fail(self):
        case = "Test Case '-[RunnerTests.Store testResume]' passed (1.12 seconds)\n"
        data = evidence.parse(case)
        receipts.test_counts({"engine": data}, {"engine": 1})
        for variant in (
            case + case,
            case.replace("passed", "failed"),
            case.replace("passed", "skipped"),
            "",
        ):
            self.assertRaises(
                ValueError,
                receipts.test_counts,
                {"engine": evidence.parse(variant)},
                {"engine": 1},
            )
        data["counts"]["passed"] = 2
        self.assertRaises(
            ValueError, receipts.test_counts, {"engine": data}, {"engine": 1}
        )

    def test_literal_render_gate_detects_a_single_changed_pixel_and_missing_mode(self):
        import contrast
        from PIL import Image

        def render(key, color):
            frame = Image.new("RGBA", (12, 18), color)
            frame.save(self.d / (key + ".png"))
            return sha256(frame.tobytes()).hexdigest()

        expect = {
            f"home-{tone}": render(f"home-{tone}", color)
            for tone, color in (("dark", "black"), ("light", "white"))
        }
        reference = dict(
            revision="b" * 40, flutter=local.SDK, windows=[12, 18], rgba=expect
        )
        self.assertEqual(contrast.compare_baseline(self.d, reference)["changed"], [])
        file = self.d / "home-light.png"
        with Image.open(file) as src:
            frame = src.copy()
        frame.putpixel((4, 4), (254, 255, 255, 255))
        frame.save(file)
        self.assertEqual(
            contrast.compare_baseline(self.d, reference)["changed"], ["home-light"]
        )
        file.unlink()
        self.assertEqual(
            contrast.compare_baseline(self.d, reference)["observed"]["home-light"],
            "missing",
        )
        del expect["home-light"]
        with self.assertRaises(AssertionError):
            contrast.compare_baseline(self.d, reference)

    def test_mixed_python_output(self):
        body = "test_a (App.a) ... printed\nmore\nok\ntest_b (App.b) ... ok\nRan 2 tests in 0.1s\n\nOK\n"
        self.assertEqual(
            [k["case"] for k in evidence.parse(body)["pythonCases"]],
            ["test_a", "test_b"],
        )
        self.assertRaises(ValueError, evidence.parse, body.replace("more\nok", "more"))
        self.assertRaises(
            ValueError, evidence.parse, body.replace("more\nok", "more\nFAIL")
        )

    def test_runtime_diagnostics(self):
        sample = "QA_ACT swipe\nQA_JOURNEY finished\nQA_LIMIT observation\nA RenderFlex overflowed by 10 pixels\nFatal error: test"
        row = evidence.parse(sample)
        self.assertEqual(
            (row["actions"], row["journeys"], row["diagnostics"]),
            (1, ["finished"], dict(overflow=1, crash=1)),
        )

    def test_misleading_run_status(self):
        folder = self.d / "123-1"
        folder.mkdir()
        result = dict(
            id=123,
            run_attempt=1,
            head_sha=SHA,
            conclusion="success",
            artifacts=[],
            jobs=[dict(name="plan", result="success")],
        )
        for here in (result, result | {"head_sha": "b" * 40}):
            local.save(folder / "run.json", here)
            self.assertRaises(ValueError, controller.validate, folder, SHA, "All")

    def test_every_all_lane_has_its_own_receipts_and_visual_namespace(self):
        import report

        labels = [
            report.lane_label(row["lane"], row["host"])
            for row in matrix("All")["include"]
        ]
        self.assertEqual(sorted(labels), sorted(set(labels)))
        self.assertIn("presentation", labels)
        self.assertIn("presentation-26", labels)

    def test_review_counts_only_attributed_visible_media(self):
        import report

        shots = [{"path": "one.png"}, {"path": "other.png"}]
        clips = [{"path": "one.mp4", "selected": 8, "decoded": 140}]

        def count(*rows):
            return report.inspection_counts({"visual": list(rows)}, shots, clips)

        self.assertEqual(count()["recordings"], 0)
        entry = dict(
            name="A",
            outcome="Read the update alert",
            screens=["one.png"],
            clips=["one.mp4"],
            frames={"one.mp4": 8},
        )
        other = dict(entry, name="B", frames={"one.mp4": 1})
        self.assertEqual(
            count(entry, other),
            dict(observations=2, screenshots=1, recordings=1, samples=8),
        )
        for change in [
            dict(name=""),
            dict(outcome=" "),
            dict(screens=["missing.png"]),
            dict(clips=[]),
            dict(frames={}),
            dict(frames={"one.mp4": 9}),
            dict(frames={"one.mp4": True}),
        ]:
            self.assertRaises(ValueError, count, entry | change)
        self.assertRaises(ValueError, count, entry, entry)
        for path in (
            "QA-SUMMARY.md",
            "../notes.md",
            "QA-OPEN.cmd",
            "https://external.example",
        ):
            self.assertRaises(
                ValueError, report.verified_links, self.d, dict(links={"More": path})
            )
        (self.d / "QA-SUMMARY.md").write_text("Reviewed", encoding="ascii")
        ok = {"Read": "QA-SUMMARY.md"}
        self.assertEqual(report.verified_links(self.d, dict(links=ok)), ok)

    def test_contact_sheets_never_count_as_app_screens(self):
        import report

        local.save(
            self.d / "campaign.json",
            dict(
                source=dict(
                    sha=SHA, version="2.0.0+28", branch=remote.BRANCH, dirty=False
                ),
                start="2026",
                complete=False,
                passed=False,
                target="local",
                mode="Visual",
            ),
        )
        for folder in ["review", "fixtures", "states"]:
            p = self.d / "windows" / folder
            p.mkdir(parents=True)
            (p / "picture.png").write_bytes(b"presence")
        result = report.compile_results(self.d)
        self.assertEqual([s["suite"] for s in result["screens"]], ["states"])

    def test_report_does_not_inherit_stale_success(self):
        import report

        source = dict(sha=SHA, version="2.0.0+28", branch=remote.BRANCH, dirty=False)
        w = self.d / "windows"
        w.mkdir()
        ids = local.local_plan("Media")
        stages = {s: dict(code=0, passed=True) for s in ids}
        stages["self-check"]["counts"] = dict(passed=1)
        stages["corpus"].update(fixtures=34, controls=7, rejections=6)
        for k in ids:
            (w / (k + ".log")).write_text("valid", encoding="ascii")
        local.save(w / "self-check.cases.json", [["scripts/a::test", "passed"]])
        local.save(
            w / "corpus.json",
            dict(verifiedDigests=34, controls=[1] * 7, rejections=[1] * 6),
        )
        receipt = dict(
            passed=True,
            unchanged=True,
            source=source,
            planned=ids,
            stages=stages,
            mode="Media",
        )
        local.save(w / "local.json", receipt)
        campaign = dict(
            start="0000",
            source=source,
            passed=True,
            complete=True,
            target="local",
            mode="Media",
        )
        local.save(self.d / "campaign.json", campaign)
        self.assertFalse(report.compile_results(self.d)["passed"])
        campaign["seal"] = receipts.seal(self.d, campaign)
        local.save(self.d / "campaign.json", campaign)
        self.assertTrue(report.compile_results(self.d)["passed"])
        for action in [
            lambda: (w / "fixtures.log").write_bytes(b"changed"),
            lambda: (w / "self-check.cases.json").unlink(),
        ]:
            action()
            self.assertFalse(report.compile_results(self.d)["passed"])
            campaign["seal"] = receipts.seal(self.d, campaign)
            local.save(self.d / "campaign.json", campaign)
        self.assertFalse(report.compile_results(self.d)["passed"])

    def test_release_without_inspection_rejected(self):
        job = matrix("Release")["include"][0]
        local.save(self.d / "tests.json", {})
        stage = dict(phases=dict.fromkeys(receipts.required(job)[0], {}))
        record = dict(
            checks={str(i): True for i in range(18)},
            published=False,
            signedForInstall=False,
            packageBytes=123,
            packageSHA256="7" * 64,
        )
        local.save(self.d / "release.json", record)
        self.assertRaises(ValueError, receipts.verify, self.d, job, stage)
        record["checks"] = dict.fromkeys(receipts.RELEASE_CHECKS, True)
        record["checks"]["packageStable"] = True
        record.update(
            minimum_os="17.0",
            bundle_identifier="com.vxtiglitch.metadataeditor",
            binaries=dict.fromkeys(
                ["app", "Flutter.framework", "App.framework"],
                dict(bytes=90, architectures=["arm64"]),
            ),
        )
        local.save(self.d / "release.json", record)
        receipts.verify(self.d, job, stage)
        for change in (
            {"checks": {}},
            {"minimum_os": "16.0"},
            {"binaries": {}},
            {"published": True},
            {"packageBytes": 0},
            {"packageSHA256": "123"},
            {"checks": record["checks"] | {"packageStable": False}},
        ):
            local.save(self.d / "release.json", record | change)
            self.assertRaises(ValueError, receipts.verify, self.d, job, stage)

    def test_visual_missing_or_empty_result(self):
        from PIL import Image

        audits = ["gate", "home", "sheet", "settings", "defaults"]
        rotations = ["defaults-wide", "end", "landscape", "sheet-portrait"]
        wide = ["defaults-wide", "end-wide", "landscape", "sheet-wide"]
        screens = [
            "layout-" + name
            for name in [*audits, *wide, "changed", "end", "sheet-portrait"]
        ]
        job = matrix("Visual")["include"][0]
        stage = dict(phases=dict.fromkeys(receipts.required(job)[0], {}))
        local.save(
            self.d / "tests.json",
            {
                "display-ready": evidence.parse("QA_CHECK display-ready"),
                "capture-layout": evidence.parse("QA_CHECK first-frame 5"),
                "layout": evidence.parse(
                    "Test Case '-[RunnerUITests.Layout testNavigation]' passed (1.2 seconds)\n"
                    + "".join(f"QA_CHECK audited-{s}\n" for s in audits)
                    + "".join(f"QA_CHECK rotated-{s}\n" for s in rotations)
                    + "QA_JOURNEY accessible-navigation\n"
                ),
            },
        )
        local.save(
            self.d / "metrics.json",
            dict(
                codeSign={"identity": True},
                runtime="26.2",
                model="iPhone SE",
                rangesStored=True,
                display=["dark", "accessibility-medium"],
                launchViews=[
                    [10, 1, 1, 1, 1, 0, 1],
                    [20, 1, 1, 0, 0, 0, 1],
                    [50, 1, 1, 0, 0, 1, 0],
                ],
            ),
        )
        for sub in ["screens", "clips"]:
            (self.d / sub).mkdir()
        for name in screens:
            size = (146, 95) if name[7:] in wide else (95, 146)
            Image.new("RGB", size, "black").save(self.d / "screens" / (name + ".png"))
        (self.d / "clips/layout.mp4").write_bytes(b"presence")
        recording = dict(
            screens=screens,
            errors=[],
            capturedFrames=100,
            nb_read_frames="100",
            maxDriftMicroseconds=0,
            maxRawDriftMicroseconds=0,
            clockCorrections=[],
            maxCorrectionMicroseconds=0,
            sourceReversals=0,
            sourceTies=0,
            codec_name="h264",
        )
        local.save(self.d / "visual.json", {"layout": recording})
        files = {p.name: {} for p in line_coverage.IOS.glob("*.swift")}
        files["SceneDelegate.swift"] = {1: True}
        row = dict(
            **line_coverage.summarize(files),
            sources={"layout": [1, 1]},
            omittedSimulatorOnly={},
            absentStages=[],
        )
        local.save(self.d / "coverage.json", {"ios": {"Runner": row}})
        receipts.verify(self.d, job, stage)
        raw = local.load(self.d / "tests.json")
        local.save(self.d / "tests.json", dict(layout=raw["layout"]))
        self.assertRaises(ValueError, receipts.verify, self.d, job, stage)
        local.save(self.d / "tests.json", raw)
        metrics = local.load(self.d / "metrics.json")
        local.save(self.d / "metrics.json", metrics | dict(display=["light", "large"]))
        self.assertRaises(ValueError, receipts.verify, self.d, job, stage)
        local.save(self.d / "metrics.json", metrics)
        landscape = self.d / "screens/layout-landscape.png"
        original = landscape.read_bytes()
        landscape.write_bytes((self.d / "screens/layout-home.png").read_bytes())
        self.assertRaisesRegex(
            ValueError, "inconsistent viewport", receipts.verify, self.d, job, stage
        )
        landscape.write_bytes(original)
        with self.assertRaises(ValueError):
            receipts.display_receipt(self.d, "small", metrics, raw, screens[:-1])
        local.save(self.d / "metrics.json", metrics | dict(rangesStored=False))
        self.assertRaises(ValueError, receipts.verify, self.d, job, stage)
        for bad in (
            [],
            [[1, 1, 1, 0, 0, 1, 1]],
            [[1, 1, 1, 0, 0, 0, 0], [4, 1, 1, 0, 0, 1, 0]],
        ):
            local.save(self.d / "metrics.json", metrics | dict(launchViews=bad))
            self.assertRaises(ValueError, receipts.verify, self.d, job, stage)
        local.save(self.d / "metrics.json", metrics)
        for change in (
            {"errors": ["movie"]},
            {"nb_read_frames": "99"},
            {"screens": []},
            {"maxDriftMicroseconds": 1001},
        ):
            local.save(self.d / "visual.json", {"layout": recording | change})
            self.assertRaises(ValueError, receipts.verify, self.d, job, stage)
        self.assertRaises(
            (ValueError, av.FFmpegError), frames.decode, self.d / "clips/layout.mp4"
        )

    def test_process_start_is_not_first_frame_acknowledgement(self):
        from capture_clock import wait_for_capture

        log = self.d / "simctl-start"
        self.assertRaises(TimeoutError, wait_for_capture, log, 0)
        log.write_bytes(b"Opening destination\n")
        self.assertRaises(TimeoutError, wait_for_capture, log, 0)
        log.write_bytes(b"Recording started to: sample.mov\n")
        wait_for_capture(log, 0)

    def test_recording_duplicate_and_reversed_ticks(self):
        from capture_clock import clock, verify_clock

        ticks, rows = clock(
            [12, 12.03, 12.03, 12.025, 12.05, 12.14, 13.0, 13.12, 14.0, 15.0]
        )
        self.assertEqual(
            ticks, [0, 1800, 1801, 1802, 3000, 8400, 60000, 67200, 120000, 180000]
        )
        self.assertEqual(rows, [[2, 1800, 1801], [3, 1500, 1802]])
        item = dict(
            capturedFrames=10,
            sourceReversals=1,
            sourceTies=1,
            clockCorrections=rows,
            maxRawDriftMicroseconds=5033,
            maxCorrectionMicroseconds=5033,
            maxDriftMicroseconds=0,
        )
        verify_clock(item)
        for changed in (
            dict(maxDriftMicroseconds=2500),
            dict(maxRawDriftMicroseconds=15000),
            dict(clockCorrections=[]),
            dict(clockCorrections=[[3, 100, 2500]]),
            dict(capturedFrames=3),
            dict(maxCorrectionMicroseconds=0),
        ):
            self.assertRaises(ValueError, verify_clock, item | changed)
        self.assertRaises(ValueError, clock, [12, 12.03, math.nan, 12.05, 12.11])

    def test_startup_blank_between_mark_and_form(self):
        def row(i, mean, dark):
            return {
                "index": i,
                "ms": i * 50,
                "mean": mean,
                "dark": dark,
                "white": 0.0,
                "coverage": 0.0,
                "mad": 0,
            }

        series = [
            row(0, 0, 1),
            row(1, 15.3, 0.001),
            row(2, 0.2, 0.995),
            row(3, 1.2, 0.992),
            row(4, 210, 0.04),
            row(5, 212, 0.04),
        ]
        self.assertEqual(
            frames.blank_spans(series),
            [{"first": 2, "last": 3, "startMs": 100, "untilMs": 200}],
        )
        selected, _ = frames.selection(series, 2000, [])
        self.assertEqual(
            [r["index"] for r in selected if "blank-check" in r["reason"]], [1, 2, 3, 4]
        )
        self.assertFalse(frames.blank_spans(series[:4]))
        self.assertFalse(frames.blank_spans(series[2:]))
        self.assertFalse(frames.blank_spans([series[1], row(2, 11, 0.94), series[4]]))
        self.assertFalse(frames.blank_spans([series[4], row(2, 0.2, 0.995), series[4]]))

    def test_post_scale_stability_before_first_launch(self):
        import ready

        d = "1" * 36
        with (
            patch.object(ready.os, "environ", {"QA_MODE": "Visual"}),
            patch.object(ready.time, "sleep"),
            patch.object(
                ready, "screen", side_effect=[True, True, False, True, True, True]
            ) as screen,
            patch.object(ready.subprocess, "run") as run,
        ):
            ready.display_ready(d)
            self.assertEqual(screen.call_count, 6)
            run.assert_not_called()
        env = dict(
            QA_MODE="Visual",
            EDITOR_CI_HOST="github-hosted",
            GITHUB_ACTIONS="true",
            GITHUB_REF=controller.REF,
            EDITOR_REMOTE_QA="1",
        )
        with (
            patch.object(ready.os, "environ", env),
            patch.object(ready.time, "sleep"),
            patch.object(ready, "wait", side_effect=[TimeoutError, None]) as wait,
            patch.object(ready.subprocess, "run") as run,
        ):
            ready.display_ready(d)
            self.assertEqual(wait.call_count, 2)
            self.assertEqual(
                [x.args[0][2] for x in run.call_args_list], ["shutdown", "bootstatus"]
            )
            env["QA_MODE"] = "Driven"
            self.assertRaises(ValueError, ready.display_ready, d)
            self.assertEqual(run.call_count, 2)

    def test_springboard_requires_drawn_icons(self):
        import io

        import ready
        from PIL import Image, ImageDraw

        def png(frame):
            buffer = io.BytesIO()
            frame.save(buffer, "PNG")
            return buffer.getvalue()

        frame = Image.new("RGB", (1080, 1920), "black")
        draw = ImageDraw.Draw(frame)
        draw.ellipse((480, 912, 600, 1012), fill="white")
        self.assertFalse(ready.painted(png(frame)))
        self.assertFalse(ready.painted(png(Image.new("RGB", (640, 1136), "gray"))))
        for x in [60, 270, 490, 720]:
            draw.rectangle((x, 270, x + 145, 420), fill="white")
        self.assertTrue(ready.painted(png(frame)))
        with self.assertRaises(ValueError):
            ready.wait("booted")

    def test_only_a_valid_file_confirms_boot_and_repeat_reads_are_fresh(self):
        from subprocess import CompletedProcess

        import ready
        from PIL import Image, ImageDraw

        paths = set()

        def fake(args, **kwargs):
            dest = Path(args[-1])
            self.assertFalse(dest.exists())
            paths.add(dest)
            if len(paths) == 1:
                return CompletedProcess(args, 5, stderr=b"display off")
            frame = Image.new("RGB", (240, 400), "black")
            if len(paths) > 2:
                ImageDraw.Draw(frame).rectangle((40, 50, 200, 130), fill="white")
            frame.save(dest)
            return CompletedProcess(args, 0)

        with (
            patch.object(ready.subprocess, "run", side_effect=fake),
            patch.object(ready.time, "sleep"),
        ):
            ready.wait("1" * 36, seconds=5)
        self.assertEqual(len(paths), 4)
        self.assertFalse(any(p.exists() for p in paths))

    def test_one_preflight_restart_for_stalled_hosted_simulator_only(self):
        import ready

        d = "0" * 36
        env = dict(
            EDITOR_CI_HOST="github-hosted",
            GITHUB_ACTIONS="true",
            GITHUB_REF=controller.REF,
            EDITOR_REMOTE_QA="1",
        )
        with (
            patch.object(ready.os, "environ", {}),
            patch.object(ready, "wait", side_effect=TimeoutError),
            patch.object(ready.subprocess, "run") as run,
        ):
            self.assertRaises(TimeoutError, ready.ensure, d)
            run.assert_not_called()
        with (
            patch.object(ready.os, "environ", env),
            patch.object(ready, "wait", side_effect=TimeoutError) as waiting,
            patch.object(ready.subprocess, "run") as run,
        ):
            self.assertRaises(TimeoutError, ready.ensure, d)
            self.assertEqual(waiting.call_count, 2)
            self.assertEqual(
                [c.args[0] for c in run.call_args_list],
                [
                    ["xcrun", "simctl", "shutdown", d],
                    ["xcrun", "simctl", "bootstatus", d, "-b"],
                ],
            )

    def test_real_motion_and_truncated_clip(self):
        file = self.d / "gate.mp4"
        with av.open(str(file), "w") as m:
            video = m.add_stream("libx264", rate=20)
            video.width, video.height = 72, 112
            video.pix_fmt = "yuv420p"
            for i in range(26):
                f = av.VideoFrame.from_ndarray(
                    np.full((112, 72, 3), 255 if i == 10 else 32, dtype=np.uint8),
                    format="rgb24",
                )
                for p in video.encode(f):
                    m.mux(p)
            for p in video.encode():
                m.mux(p)
        timeline = frames.decode(file)
        self.assertEqual(len(timeline), 26)
        picked, bursts = frames.selection(timeline, 1000, [])
        self.assertTrue({0, 9, 10, 11, 25}.issubset(r["index"] for r in picked))
        self.assertIn("flash-check", {b[-1] for b in bursts})
        damaged = self.d / "incomplete.mp4"
        damaged.write_bytes(file.read_bytes()[:36])
        self.assertRaises((ValueError, av.FFmpegError), frames.decode, damaged)


class FieldControlTests(unittest.TestCase):
    def test_sequential_output_is_accepted_only_in_reviewed_prefix_run(self):
        from verify import filename_matches as matches

        for i in range(100):
            name = f"Lab_{i:04}.JPEG"
            self.assertEqual(matches(name, sequential=True), 41 <= i <= 90)
            self.assertFalse(matches(name, sequential=False))
        for value in ("IMG_0041.JPG", "IMG_2384.MP4"):
            self.assertTrue(matches(value, sequential=False))
            self.assertFalse(matches(value, sequential=True))
        for wrong in (
            "Lab_0041.ext",
            "Lab_00041.HEIC",
            "Lab_0080png",
            "Lab_0052.PNG.MOV",
        ):
            self.assertFalse(matches(wrong, sequential=True))

    def test_registry_matches_flutter_and_independent_readers(self):
        source = (
            Path(__file__).resolve().parents[2] / "editor/test/simulator_fields.dart"
        ).read_text()
        for name, expected in (("imageFields", f.STILL), ("videoFields", f.CLIP)):
            section = source.split("const " + name + " = {")[1].split("};")[0]
            self.assertEqual(set(re.findall(r"'(\w+)'", section)), set(expected))
        self.assertEqual(set(reader.IMAGE_TAGS), set(f.STILL))
        self.assertEqual(
            set(reader.QT_KEYS) | {k for k in f.CLIP if k.endswith("Date")}, set(f.CLIP)
        )
        self.assertEqual(len(f.requests()), 5)

    def test_boundary_plans_cover_every_numeric_field(self):
        cases = f.boundary_requests()
        self.assertEqual({p["kind"] for p in cases}, set(f.FORMATS))
        count = 0
        for p in cases:
            registry = f.CLIP if p["kind"] in ("mov", "mp4") else f.STILL
            numbers = {k for k, v in registry.items() if isinstance(v, (int, float))}
            self.assertEqual(len(p["edits"]), 4)
            for i, edit in enumerate(p["edits"]):
                values = edit["values"]
                count += len(values)
                self.assertFalse(edit["removals"])
                self.assertTrue(values.keys() <= registry.keys())
                if i < 3:
                    self.assertEqual(set(values), numbers)
                    for k, v in values.items():
                        lo, hi, _ = f.NUMERIC[k]
                        self.assertTrue(lo <= v <= hi)
                else:
                    self.assertEqual(len(values["comments"].encode()), 1024)
        self.assertEqual(count, 224)

    def test_signed_altitude_and_bearing(self):
        tags = {
            "GPS:GPSAltitudeRef": 1,
            "GPS:GPSAltitude": 10.2,
            "GPS:GPSImgDirection": 89,
            "GPS:GPSImgDirectionRef": "T",
        }
        fields = dict(altitude=-10.2, imageDirection=89)
        self.assertTrue(reader.check_picture(fields, [], {}, tags, False))
        for key, bad in (
            ("GPS:GPSAltitudeRef", 0),
            ("GPS:GPSImgDirectionRef", "M"),
            ("GPS:GPSAltitude", 0),
        ):
            self.assertRaises(
                ValueError,
                reader.check_picture,
                fields,
                [],
                {},
                tags | {key: bad},
                False,
            )
        self.assertTrue(reader.check_picture({}, list(fields), tags, {}, False))
        self.assertRaises(
            ValueError,
            reader.check_picture,
            {},
            list(fields),
            tags,
            {"GPS:GPSAltitudeRef": 1},
            False,
        )

    def test_movie_removal_keeps_both_scopes_and_no_stale_altitude(self):
        name = reader.QT_KEYS["latitude"]
        scopes = {name: ["movie", "track"]}
        hor = "+01.250000-002.000000"

        def check(text, alias, spaces=scopes):
            original = ({name: [hor + "-2.000000/"] * 2}, scopes, {}, ["chunk"])
            result = ({name: [text] * 2}, spaces, {}, ["chunk"])
            with patch.object(
                reader, "container_metadata", side_effect=[original, result]
            ):
                return reader.check_movie(
                    None,
                    None,
                    dict(latitude=1.25, longitude=-2),
                    ["altitude"],
                    {},
                    {"Keys:GPSCoordinates": alias},
                    False,
                )

        self.assertTrue(check(hor + "/", "1.25 -2"))
        self.assertRaises(ValueError, check, hor + "/", "1.25 -2 -2")
        self.assertRaises(ValueError, check, hor + "-2.000000/", "1.25 -2")
        self.assertRaises(
            ValueError, check, hor + "/", "1.25 -2", {name: ["movie", "movie"]}
        )
        self.assertRaises(ValueError, check, hor + "/", "1.25 2")

    def test_header_removal_disallows_lost_track_or_residual_values(self):
        def check(after):
            before = {"trackCreateDate": [1, 5]}
            with patch.object(
                reader,
                "container_metadata",
                side_effect=[
                    ({}, {}, before, ["content"]),
                    ({}, {}, {"trackCreateDate": after}, ["content"]),
                ],
            ):
                return reader.check_movie(
                    None, None, {}, ["trackCreateDate"], {}, {}, False
                )

        self.assertTrue(check([-2082844800] * 2))
        for bad in ([], [-2082844800], [-2082844800, 5], [0, 0]):
            self.assertRaises(ValueError, check, bad)


if __name__ == "__main__":
    unittest.main()
