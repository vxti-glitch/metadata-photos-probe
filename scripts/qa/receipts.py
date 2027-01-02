"""Python 3.12 · receipts.py · Define the evidence expected for each isolated QA job."""

import hashlib
import json
import re
from collections import Counter

import line_coverage
from capture_clock import verify_clock
from local import ROOT, committed_source, coverage, flutter_cases, load, local_plan
from plan import DISPLAYS, matrix, reopen_checks, series_checks
from remote import MAX_CAPACITY_ATTEMPTS, allowed, recheck

UI = {
    "Simulator": "documents denied limited library startup admission photos renewal",
    "Keychain": "startup admission renewal",
    "Visual": "layout",
    "Documents": "documents recipes",
    "Reconnect": "reconnect",
    "Presentation": "library gallery",
    "Places": "library maps inspector movie",
    "PickerControl": "inplace duplicate direct external",
    "Driven": "checkpoint restart",
    "Workflows": "workflows",
    "Performance": "profile",
}
BASE = "dependencies configure sync flutter flutter-info"
NATIVE = "generate engine screenshot-control"


def expect(condition, message):
    if not condition:
        raise ValueError("QA evidence incomplete: " + message)


RELEASE_CHECKS = frozenset(
    (
        "requiredBundleAndArm64 usageExplanations privacyManifestPresent privacyMatches "
        "frameworkPrivacy icons flutterAssets releaseManifest testHooksAbsent noRunnerOnlyFiles "
        "productionEndpoint providerMaterial frameworkLinkage releaseEntrypoint packageTree "
        "packageMatchesRunner packageMatchesApp packageMatchesFlutter"
    ).split()
)


# This digest detects missing, added or changed local evidence. It is not a
# signature. Downloads are separately matched against GitHub's artifact digest.
def windows_screens(folder):
    # A contact sheet and its source capture must never count twice.
    excluded = {
        "fixtures",
        "inputs",
        "generated",
        "controls",
        "corpus",
        "tmp",
        "review",
    }
    return sorted(
        p
        for p in folder.glob("*/*.png")
        if p.parent.name not in excluded and p.is_file()
    )


def seal(folder, campaign):
    entries = []

    def add(path):
        rel = path.resolve().relative_to(folder.resolve()).as_posix()
        if rel != path.relative_to(folder).as_posix() or path.is_symlink():
            raise ValueError("Unexpected evidence path")
        with path.open("rb") as f:
            entries.append((rel, hashlib.file_digest(f, "sha256").hexdigest()))

    w = folder / "windows"
    if w.exists():
        for child in w.iterdir():
            if child.is_file() and child.suffix in {
                ".events",
                ".log",
                ".lcov",
                ".json",
            }:
                add(child)
        for image in windows_screens(w):
            add(image)
    if campaign.get("run"):
        name = campaign["run"]
        expect(re.fullmatch(r"[0-9]+-[0-9]+", name), "run directory")
        root = folder / name
        add(root / "run.json")
        for index in root.glob("qa-*/motion/*/index.json"):
            add(index)
            video = load(index)
            expect(index.parent.name + ".mp4" == video["clip"], "clip index")
            expected = set()
            for item in video["selected"]:
                file = f'{item["ms"]:07d}ms-f{item["index"]:06d}.png'
                expect(
                    item["file"] == file and file not in expected,
                    "selected frame identity",
                )
                expected.add(file)
            expect(
                expected and expected == {p.name for p in index.parent.glob("*.png")},
                "missing extracted frame",
            )
            for file in expected:
                add(index.parent / file)
    data = {
        k: campaign.get(k)
        for k in ("mode", "target", "source", "run", "selectedFrames")
    }
    encoded = json.dumps([data, sorted(entries)], sort_keys=True, separators=(",", ":"))
    return dict(
        sha256=hashlib.sha256(encoded.encode("utf8")).hexdigest(), entries=len(entries)
    )


def verify_windows(w, local, campaign):
    stages = local["stages"]
    jobs = local_plan(campaign["mode"])
    expect(
        local["planned"] == jobs and set(stages) == set(jobs) and local["unchanged"],
        "Windows plan",
    )
    expect(
        local["mode"] == campaign["mode"] and local["source"] == campaign["source"],
        "Windows version",
    )
    python_stages = {"self-check", "signing", "packaging"}
    flutter_stages = {"ordinary", "quick", "stress", "visual", "matrix", "detail"}
    expected = (python_stages | flutter_stages) & set(jobs)
    expect(
        {p.name for p in w.glob("*.cases.json")}
        == {k + ".cases.json" for k in expected},
        "case list",
    )
    for key, stage in stages.items():
        expect(
            stage["passed"] is True and not stage.get("error"),
            "failed Windows stage " + key,
        )
        if key != "coverage":
            expect(
                stage["code"] == 0 and (w / (key + ".log")).is_file(),
                "missing stage log " + key,
            )
        if key in expected:
            cases = load(w / (key + ".cases.json"))
            expect(
                cases
                and stage["counts"] == {"passed": len(cases)}
                and all(result == "passed" for _, result in cases)
                and len({case for case, _ in cases}) == len(cases),
                "inconsistent " + key + " totals",
            )
            if key in flutter_stages:
                events, complete = flutter_cases(w / (key + ".events"))
                expect(
                    complete
                    and cases == events
                    and not stage.get("absentSuites")
                    and (w / (key + ".lcov")).stat().st_size > 0,
                    "missing Flutter events " + key,
                )
    if "corpus" in stages:
        r = load(w / "corpus.json")
        c = stages["corpus"]
        expect(
            c["fixtures"] == r["verifiedDigests"] >= 34
            and c["controls"] == len(r["controls"]) >= 7
            and c["rejections"] == len(r["rejections"]) >= 6,
            "fixture coverage",
        )
    if "visual" in stages:
        from contrast import compare_baseline
        from local import TOOLS

        # Older controls predate this gate. Bind the comparison to the tested branch.
        if campaign["source"]["dirty"]:
            ref = load(TOOLS / "reviewed.json")
        else:
            raw = committed_source(campaign["source"]["sha"], TOOLS, (".py", ".json"))
            ref = json.loads(raw.get("reviewed.json", "{}"))
        if ref or (w / "pixels.json").exists():
            pixels = load(w / "pixels.json")
            expect(
                ref
                and len(ref["rgba"]) >= 56
                and pixels
                == dict(
                    baseline=ref["revision"],
                    flutter=local["environment"]["flutter"]["frameworkRevision"],
                    checked=len(ref["rgba"]),
                    changed=[],
                    observed=ref["rgba"],
                )
                and ref["flutter"] == pixels["flutter"]
                and pixels == compare_baseline(w / "render", ref),
                "reviewed renders differ",
            )
        expect(
            len(list((w / "render").glob("*.png"))) >= 88
            and len(list((w / "matrix").glob("*.png"))) >= 182,
            "missing layout captures",
        )
    if "coverage" in stages:
        cov = local["coverage"]
        expect(
            cov
            == coverage(
                (w / (key + ".lcov") for key in sorted(flutter_stages & expected)),
                None if campaign["source"]["dirty"] else campaign["source"]["sha"],
            ),
            "Dart coverage differs from trace",
        )
        for k in ("lines", "covered"):
            expect(
                cov[k]
                == sum(
                    row[k] for row in cov["perFile"].values() if not row["generated"]
                )
                > 0,
                "Dart coverage",
            )
        expect(cov["covered"] <= cov["lines"], "covered more lines than measured")


def bound_lanes(run, plan):
    attempts = {j["name"]: j.get("attempt", run["run_attempt"]) for j in run["jobs"]}
    final = run["run_attempt"]
    retry_events = run.get("capacityRetries", [])
    expect(type(final) is int and final >= 1, "invalid run attempt")
    expect(
        all(type(t) is int and 1 <= t <= final for t in attempts.values()),
        "invalid job attempts",
    )
    expect(
        all(
            type(j["attempt"]) is int and 1 <= j["attempt"] < final
            for j in retry_events
        ),
        "invalid retry attempts",
    )
    missed = {(j["name"], j["attempt"]) for j in retry_events}
    expect(len(missed) == len(retry_events), "duplicate capacity event")
    mixed = set(attempts.values()) != {final}
    if missed or mixed:
        expect(
            2 <= final <= MAX_CAPACITY_ATTEMPTS and attempts.get("plan") == 1,
            "capacity retry needs original plan",
        )
        expect(
            missed == {(name, t) for name, k in attempts.items() for t in range(1, k)}
            and final == max(attempts.values()),
            "inconsistent capacity retry",
        )
    lanes = {}
    for job in plan:
        key = job["lane"] + " / " + job["host"]
        expect(key in attempts, "missing job " + key)
        n = attempts[key]
        lanes[f'qa-{run["id"]}-{n}-{job["host"]}-{job["lane"]}'] = dict(job, attempt=n)
    return lanes


def validate(folder, sha, mode, version=None):
    run = load(folder / "run.json")
    if run["head_sha"] != sha:
        raise ValueError("Run SHA mismatch")
    plan = matrix(mode)["include"]
    lanes = bound_lanes(run, plan)
    jobs = {j["name"]: j["result"] for j in run["jobs"]}
    required = {"plan"} | {j["lane"] + " / " + j["host"] for j in plan}
    if (
        set(jobs) != required
        or len(jobs) != len(run["jobs"])
        or any(s != "success" for s in jobs.values())
    ):
        raise ValueError("Failed, duplicated or missing workflow job")
    if set(lanes) != {a["name"] for a in run["artifacts"]} or len(lanes) != len(
        run["artifacts"]
    ):
        raise ValueError("Wrong set of lane receipts")
    expect(
        folder.name == str(run["id"]) + "-" + str(run["run_attempt"]),
        "folder/run mismatch",
    )
    expect(
        {p.name for p in folder.glob("qa-*") if p.is_dir()} == set(lanes),
        "unexpected or missing job evidence",
    )
    for artifact in run["artifacts"]:
        recheck(folder, artifact)
    for label, job in lanes.items():
        directory = folder / label
        for filename in ("inventory", "summary"):
            data = load(directory / (filename + ".json"))
            if (
                data["GITHUB_SHA"] != sha
                or data["GITHUB_RUN_ID"] != str(run["id"])
                or data["GITHUB_RUN_ATTEMPT"] != str(job["attempt"])
                or data["QA_HOST"] != job["host"]
                or data["QA_LANE"] != job["lane"]
                or data["QA_MODE"] != job["mode"]
            ):
                raise ValueError("Wrong plan or unbound evidence")
        if (
            data["failedSignals"]
            or not data["phases"]
            or any(r["code"] for r in data["phases"].values())
        ):
            raise ValueError("A required check failed")
        verify(directory, job, data, sha)
        if version and job["lane"] == "release":
            r = load(directory / "release.json")
            expect(
                str(r["version"]) + "+" + str(r["build_number"]) == version,
                "release version",
            )
    return run["conclusion"] == "success"


def required(job):
    lane, mode = job["lane"], job["mode"]
    stages = set()
    counts = {}
    if lane == "release":
        stages.update((BASE + " archive package release-checks").split())
    elif lane == "sanitizers":
        stages.update(
            (
                "generate independent-tools python-tools build-address build-thread "
                "read-address read-thread inspect-address inspect-thread undefined-probe"
            ).split()
        )
        counts.update(address=219, thread=219)
    elif lane == "corpus":
        stages.update("controls inputs readback requests".split())
        counts.update(directories=5, mirrors=2, simultaneous=2, transactions=4)
    elif lane == "native":
        stages.update("policy packaging".split())
    else:
        stages.update(
            (
                BASE
                + " boot analyze compile wire format install springboard signature device-summary"
            ).split()
        )
        if mode == "Workspace":
            return stages | {
                "workspace",
                "map-panels",
                "flutter-retry",
                "retry-panels",
            }, {"workspace": 60}
        captures = UI[mode].split()
        stages.update("screens-" + name for name in captures)
        if mode in ("Driven", "Performance", "Workflows"):
            stages.update(["drive-seed", "independent", *captures])
            if lane == "upgrade":
                stages.update(
                    "previous-source previous-dependencies previous-analysis previous-configure previous-sync previous-compile previous-version update current-version".split()
                )
        else:
            stages.update("capture-" + k for k in captures)
            counts.update({k: 1 for k in captures})
        if mode == "Visual":
            stages.update(["text-scale", "appearance", "display-ready"])
        if mode == "Keychain":
            counts["license"] = 32
        if mode == "Reconnect":
            stages.update(
                ["seed", "comparator", "disconnect", "reset", "verify-reconnect"]
            )
        if mode == "Presentation":
            stages.update(["seed", "verify-card", "open-library"])
            counts["added"] = 1
        if mode == "Places":
            stages.update(
                "seed comparator grant-location verify-inspector verify-movie verify-pins".split()
            )
            counts.update(pin=1, receipt=1)
        if mode == "PickerControl":
            stages.update(["seed", "comparator", "providers"])
        if mode == "Documents":
            stages.update(
                "seed comparator providers verify-documents verify-recipes".split()
            )
        if mode == "Simulator":
            stages.update(
                "map-panels code-coverage seed comparator providers reset full-reset verify-documents verify-photos results".split()
            )
            counts["native-tests"] = 174
    if lane == "native" or mode == "Simulator":
        stages.update(NATIVE.split())
        counts["engine"] = 219
        if mode not in ("Quick", "Native"):
            stages.add("independent")
    return stages | set(counts), counts


# All the regular test targets use one XCTestCase class per source file.
# The two extra Photos methods compile only in their own disposable lanes.
CORE_PHASES = {"engine", "address", "thread", "transactions"}
IOS_GROUPS = {
    "workspace": {"WorkspaceTests", "TransportTests", "MapInteractionTests"},
    "license": {"TransportTests", "ZlarpLicenseTests"},
    "native-tests": None,
}
SEPARATE_PHOTOS = {
    "testExportForPhotosInfoPanel",
    "testSimulatorUserInterfaceSavedExactlyOneCopy",
}


def native_scope(sources, phase):
    expected = set()
    for path, src in sources.items():
        name = path.removesuffix(".swift")
        if phase in CORE_PHASES:
            if (name == "HostedCorpusTests") != (phase == "transactions"):
                continue
            bundle = "ProbeCoreTests"
        else:
            group = IOS_GROUPS[phase]
            if group is not None and name not in group:
                continue
            bundle = "RunnerTests"
        for method in re.findall(r"^\s*func (test\w+)\(\)", src, re.M):
            if name == "PhotosFlowTests" and method in SEPARATE_PHOTOS:
                continue
            expected.add((bundle + "." + name, method))
    return expected


def confirm_native_scope(sha, phase, tests):
    path = "Tests/ProbeCoreTests" if phase in CORE_PHASES else "editor/ios/RunnerTests"
    sources = committed_source(sha, ROOT / path, ".swift")
    expected = native_scope(sources, phase)
    actual = {(t["class"], t["test"]) for t in tests}
    expect(
        expected and actual == expected,
        "XCTest selection differs from source in " + phase,
    )


def test_counts(data, minimum):
    for label, payload in data.items():
        cases = payload["tests"]
        counts = Counter(t["status"] for t in cases)
        expect(dict(counts) == payload["counts"], "inconsistent counts " + label)
        expect(not (set(counts) - {"passed"}), "failed or skipped cases " + label)
        expect(
            len({(t["class"], t["test"]) for t in cases}) == len(cases),
            "duplicate XCTest " + label,
        )
        if payload.get("flutter"):
            f = payload["flutter"]
            expect(
                f["passed"] > 0 and not f["skipped"] and not f["failed"],
                "partial Flutter results",
            )
    for name, n in minimum.items():
        expect(len(data.get(name, {}).get("tests", [])) >= n, "missing cases " + name)


def verify_lines(row, folder, stages=None, sha=None):
    """Recompute the distinct-line totals, file membership and simulator exclusions."""
    summary = line_coverage.merge([row])
    expect(summary["covered"] > 0, "empty Swift coverage")
    sources = (
        committed_source(sha, folder, ".swift")
        if sha is not None
        else {p.name: p.read_text(encoding="utf-8") for p in folder.glob("*.swift")}
    )
    names = set(sources)
    expect(set(summary["perFile"]) == names, "Swift coverage file list")
    omitted = row["omittedSimulatorOnly"]
    expect(set(omitted) <= names, "unknown Swift source")
    for name, data in summary["perFile"].items():
        code = sources[name]
        skip = (
            line_coverage.excluded(code)
            if stages is not None and folder != line_coverage.MAC
            else set()
        )
        limit = len(code.splitlines())
        ignore = omitted.get(name, [])
        expect(
            ignore == sorted(set(ignore)) and set(ignore) <= skip,
            "incorrect Swift exclusion",
        )
        for a, b in data["ranges"]:
            expect(
                b <= limit and skip.isdisjoint(range(a, b + 1)),
                "Swift production lines",
            )
    if stages is None:
        expect(set(row["functionLineTotals"]) == names, "missing SwiftPM aggregate")
        return
    sources = row["sources"]
    expect(
        not row["absentStages"] and set(sources) == stages, "incomplete Runner coverage"
    )
    for stage, (hit, total) in sources.items():
        # XCUITest opens Photos itself here, not the app under test.
        minimum = 0 if stage == "gallery" else 1
        expect(
            type(hit) is int
            and type(total) is int
            and minimum <= hit <= summary["covered"]
            and total > 0
            and hit <= total <= summary["lines"],
            "Runner profile counts",
        )
    expect(
        sum(pair[0] for pair in sources.values()) >= summary["covered"]
        and sum(pair[1] for pair in sources.values()) >= summary["lines"],
        "Runner coverage union",
    )


def recovery_steps(markers, screens, lane, sequence):
    # A cold launch, a missing proof image, or a second press cannot replace
    # the actual in-process recovery and its ordered checkpoints.
    actual = [(tag, value) for tag, value in markers]
    if sequence[0] not in actual:
        return False
    follow = actual[actual.index(sequence[0]) :]
    return (
        [entry for entry in actual if entry in sequence] == sequence
        and ("ACT", "launch") not in follow
        and all(
            lane + "-" + value in screens for tag, value in sequence if tag == "SCREEN"
        )
    )


def saved_license_feedback(markers, screens):
    # The remainder of this XCUITest deliberately terminates and relaunches.
    # The Settings round trip must finish before the second launch.
    events = []
    for item in markers:
        if item == ["ACT", "launch"] and events:
            break
        if item == ["ACT", "launch"] or events:
            events.append(item)
    return recovery_steps(
        events,
        screens,
        "admission",
        [
            ("CHECK", "live-status"),
            ("SCREEN", "license-verified"),
            ("TAP", "restore-saved"),
            ("CHECK", "cached-status"),
            ("SCREEN", "license-cached"),
            ("CHECK", "link-origin"),
            ("SCREEN", "linked-diagnostics"),
            ("CHECK", "link-unwound"),
            ("CHECK", "cached-return"),
            ("CHECK", "after-close-license"),
            ("SCREEN", "license-return"),
            ("JOURNEY", "cached-restore-and-back"),
        ],
    )


def startup_recovery(markers, screens):
    return recovery_steps(
        markers,
        screens,
        "admission",
        [
            ("CHECK", "workspace-read"),
            ("CHECK", "retry-available"),
            ("SCREEN", "locked-projects"),
            ("CHECK", "failure-retained"),
            ("TAP", "retry-projects"),
            ("CHECK", "workspace-reopened"),
            ("SCREEN", "projects-restored"),
            ("CHECK", "theme-restored"),
            ("SCREEN", "restored-appearance"),
            ("JOURNEY", "startup-recovery"),
        ],
    )


def overdue_recovery(markers, screens):
    return recovery_steps(
        markers,
        screens,
        "renewal",
        [
            ("CHECK", "late-start"),
            ("CHECK", "check-delayed"),
            ("SCREEN", "delayed"),
            ("TAP", "check-again"),
            ("CHECK", "check-restored"),
            ("SCREEN", "verified-again"),
            ("JOURNEY", "late-reply-recovery"),
        ],
    )


def photos_card(markers, host):
    matches = {value for tag, value in markers if tag == "CHECK"}
    return (
        {
            "info-" + k
            for k in "device brand lens equivalent aperture codec pixels fps info".split()
        }
        <= matches
        and matches.isdisjoint({"info-missing", "info-technical"})
        and ("info-hevc" in matches) == (host == "macos-15")
    )


def display_receipt(directory, lane, metrics, tests, screens):
    from PIL import Image

    expect(
        metrics.get("display") == DISPLAYS[lane]
        and ["CHECK", "display-ready"]
        in tests.get("display-ready", {}).get("markers", []),
        "wrong Dynamic Type or interface style",
    )
    markers = tests["layout"]["markers"]
    audits = ("gate", "home", "sheet", "settings", "defaults")
    rotations = ("defaults-wide", "end", "landscape", "sheet-portrait")
    expect(
        all(["CHECK", "audited-" + s] in markers for s in audits)
        and all(["CHECK", "rotated-" + s] in markers for s in rotations)
        and ["JOURNEY", "accessible-navigation"] in markers,
        "audit or rotation omitted",
    )
    wide = ("defaults-wide", "end-wide", "landscape", "sheet-wide")
    size = None
    for view in (*audits, "changed", "end", "sheet-portrait", *wide):
        stem = "layout-" + view
        expect(stem in screens, "missing display proof " + view)
        with Image.open(directory / "screens" / (stem + ".png")) as capture:
            dims = capture.size
            expect(capture.format == "PNG", "display capture format")
            capture.verify()
        size = size or dims
        expect(
            size[1] > size[0] and dims == (size[::-1] if view in wide else size),
            "inconsistent viewport " + view,
        )


def verify(directory, job, summary, sha=None):
    lane, mode = job["lane"], job["mode"]
    stages, counts = required(job)
    missing = stages - set(summary["phases"])
    expect(not missing, ", ".join(sorted(missing)))

    def read(name):
        return load(directory / (name + ".json"))

    tests = read("tests")
    test_counts(tests, counts)
    if sha is not None:
        for phase in sorted(counts.keys() & (CORE_PHASES | IOS_GROUPS.keys())):
            confirm_native_scope(sha, phase, tests[phase]["tests"])
    if "library" in counts:
        expect(
            ["CHECK", "full-access-confirmed"] in tests["library"]["markers"],
            "missing disposable Photos permission result",
        )
    if "engine" in counts:
        expect(
            {
                "testMoviePinWithExplicitAltitudeRemovalReplacesOpaqueISOLocation",
                "testAltitudeRemovalProofIncludesLegacyAndAlternateTuples",
                "testMapPinCannotDiscardAnUnrequestedMovieAltitude",
                "testMovieLocationUpdatesKeepUneditedPrecision",
                "testMovieCoordinateChangeRetiresStaleFieldsAtMediaScope",
                "testMovieLocationScopeAliasesAndExactDecimals",
                "testUneditedMovieBytesCannotProveAnUnwrittenEdit",
                "testPreviewLocatorPairsAndSecondaryDirectoryRemoval",
                "testTinyNonzeroExposureCannotRoundToAnExifZero",
                "testMissingStageAndMissingParentLeaveNoDestination",
                "testJpegMarkerFillAndUnexpectedMarkersBeforeAScan",
                "testMovieWriterRejectsUnknownBrandsUserDataAndDirectories",
                "testSharedExifCannotUseReferenceCodesAsImageTypes",
                "testSharedExifWithCodedToneMapInputsPreservesReferences",
                "testPartialMovieCoordinatesAreRejectedBeforeSerialization",
                "testLegacyExifDateConversionMaintainsTimeAndChecksOffsets",
                "testNoChangePngCopyAndCameraOnlyPathPreserveSamples",
                "testMovieReadbackRefusesMissingAndDuplicateMovieHeaders",
                "testRequestedMovieValuesAndRemovalsStayBlockingWithMatchingSamples",
                "testMovieSetRetiresCompetingValuesAcrossTrackAndMediaStores",
                "testTrackSetRetiresCompetingMovieAndMediaAliases",
                "testMovieSetsPreserveSiblingsNormalizeDuplicatesAndRefreshLegacyValues",
                "testNestedTrackInspectorRefusesCompetingAliases",
                "testPlayableCaptureEditsLeaveNoStaleCameraValuesInAnyScope",
                "testMediaMetadataPlaybackProofAcceptsOnlyRequestedItemRetirement",
                "testAbsentAltitudeRemovalDoesNotCreateAPoint",
                "testAltitudeOnlyRemovalOnPlayableMoviesPreservesBothStreams",
                "testRemovingCoordinatesMustExplicitlyRemoveExistingAltitude",
                "testDateAndOffsetConsumeTheWholeField",
                "testAltitudeNeedsAnExistingOrEditedVideoLocation",
            }
            <= {c["test"] for c in tests["engine"]["tests"]},
            "missing Swift location or date controls",
        )
    if "native-tests" in counts:
        expect(
            {
                "testChangedWorkingFileBlocksBothSidesOfWriteAndReportsRecovery",
                "testEditingOrClearingAQueryCancelsItsPendingResult",
                "testLargestTextLeavesRoomForAnInteractiveMap",
                "testProductionReaderEnforcesBothAnnouncedAndStreamedBounds",
                "testStorageAndInspectionFailuresKeepTheirRecoveryActions",
                "testPublicServiceReaderDistinguishesBadDataFromReachability",
                "testRedirectHandlerDeclinesEvenAnHTTPSDestination",
                "testSavedVerificationReportsCachedThroughOutageThenRecovers",
                "testUnavailableStorageDuringBackoffKeepsRecoveryReason",
                "testFailedClearPreservesRecoveryDuringInvalidAndConcurrentSubmissions",
                "testUnrecognizedProviderRefusalCannotRetainAccessOrLeakArbitraryReason",
                "testMovieAltitudeErrorsOfferSpecificOptionsWithoutRawContext",
                "testOpaqueVideoLocationFailureExplainsAltitudeChoiceWithoutLeakingDetail",
            }
            <= {c["test"] for c in tests["native-tests"]["tests"]},
            "missing required iOS regression case",
        )
    if mode in ("Workspace", "Simulator"):
        from map_stills import EXPECTED

        phase = "workspace" if mode == "Workspace" else "native-tests"
        expect(
            {
                "testMapBridgeAcceptsOnlyACompleteNumericPointOrExplicitlyEmptySelection",
                "testLegacyDeliveryNeedsExplicitNullAndCannotConfirmAnotherAttempt",
                "testPriorCheckDecisionCannotResolveANewerSaveOfTheSameCopy",
                "testRetentionIgnoresMalformedLimitsBeforeAnEditorRewrite",
                "testAutomaticSaveOnlyCleansItsOwnStagingFile",
                "testOnlyTheUnresolvedAutomaticCopyHasASaveWarning",
                "testMismatchedProofBlocksBothReplayAndExportUntilRestored",
                "testInvalidSaveHistoryCannotEraseAnEarlierHandoff",
                "testColdReopenRestoresSavedDecisionAfterDelayedAutomaticReceipt",
                "testLostPermissionAfterZIPPreparationRemovesOnlyStagedArchive",
                "testLateGroupCompletionRollsBackWhenLastOutputAlreadyReconciled",
            }
            <= {c["test"] for c in tests[phase]["tests"]},
            "missing storage, receipt, plan, or map argument checks",
        )
        expect(
            any(
                c["test"]
                == "testPhotoPromptWaitsForActiveWindowAndRespectsCancellationOrReplacedLease"
                for c in tests[phase]["tests"]
            ),
            "missing Photos authorization transition",
        )

        expect(
            ["CHECK", "native-map-layouts"] in tests["map-panels"]["markers"]
            and all(
                (directory / "screens" / (k[3:] + ".png")).stat().st_size
                for k in EXPECTED
            ),
            "missing map control views",
        )
    if lane == "native":
        for key, n in [("packaging", 47), ("policy", 11)]:
            cases = tests[key].get("pythonCases", [])
            expect(
                tests[key].get("pythonPassed", 0) == len(cases) >= n
                and all(c["status"] == "passed" for c in cases)
                and len({c["case"] for c in cases}) == len(cases),
                key,
            )
    if lane == "release":
        release = read("release")
        expect(
            not release["published"]
            and not release["signedForInstall"]
            and release["packageBytes"] > 0
            and re.fullmatch("[0-9a-f]{64}", release.get("packageSHA256", ""))
            and release["checks"].get("packageStable") is True,
            "unexpected release",
        )
        expect(
            RELEASE_CHECKS <= release["checks"].keys()
            and release.get("bundle_identifier") == "com.vxtiglitch.metadataeditor"
            and release.get("minimum_os") == "17.0"
            and set(release.get("binaries", {}))
            == {"app", "Flutter.framework", "App.framework"}
            and all(
                obj["bytes"] > 0 and obj["architectures"] == ["arm64"]
                for obj in release["binaries"].values()
            )
            and all(x is True for x in release["checks"].values()),
            "release inspection",
        )
    if lane == "sanitizers":
        checks = read("checks")
        suites = []
        for name in ("address", "thread"):
            expect(checks[name]["instrumented"] and checks[name]["runtimeLinked"], name)
            media = checks[name]["readback"]
            expect(
                media["cases"] >= 14
                and media["createOrReplace"] >= 240
                and media["removals"] >= 12,
                name + " real media",
            )
            suite = {(t["class"], t["test"]) for t in tests[name]["tests"]}
            expect(
                {
                    "testExtendedReadbackOfGeneratedMovies",
                    "testMovieLocationUpdatesKeepUneditedPrecision",
                }
                <= {t for _, t in suite},
                name + " movie coverage",
            )
            suites.append(suite)
        expect(suites[0] == suites[1], "sanitizers ran different tests")
        expect(
            checks["clangUndefinedControl"]
            and checks["trackedCSourceUnits"] == 0
            and checks["swiftUndefinedAvailable"] is False,
            "undefined-behavior probe needs review",
        )
    if lane == "corpus":
        c = read("checks")
        expect(
            c["originals"] >= 34
            and c["rejected"] >= 9
            and c["negativeControls"] >= 7
            and c["fields"] >= 140
            and c["allFields"]["isolatedPNG"] == 33
            and c["allFields"]["transactions"] == 20
            and c["allFields"]["retained"] == 271
            and c["allFields"]["writes"] == 183
            and c["allFields"]["removals"] == 158
            and c["allFields"]["failures"] == 0
            and c["edges"]["transactions"] == 20
            and c["edges"]["writes"] == 224
            and c["edges"]["failures"] == 0,
            "corpus",
        )
    if lane == "native" or mode == "Simulator":
        cov = read("coverage")["swift"]
        verify_lines(cov, line_coverage.MAC, sha=sha)
        if mode not in ("Quick", "Native"):
            media = read("media")
            expect(
                media["cases"] >= 14
                and media["createOrReplace"] >= 240
                and media["removals"] >= 12,
                "real media",
            )
    if mode == "Workspace":
        from retry_stills import CASES, SIZES

        expect(
            tests["flutter-retry"].get("flutter", {}).get("passed") == len(CASES)
            and tests["retry-panels"]["markers"]
            == [["CHECK", f"retry-case-{i}"] for i in range(len(CASES))]
            and all(
                (directory / "screens" / f"retry-{i}.png").stat().st_size for i in SIZES
            ),
            "missing host-side retry checks or captures",
        )
        metrics = read("metrics")
        expect(
            metrics["codeSign"]["identity"]
            and metrics["model"].startswith("iPhone ")
            and metrics["runtime"],
            "simulator identity",
        )
        verify_lines(
            read("coverage")["ios"]["Runner"], line_coverage.IOS, {"workspace"}, sha
        )
        cases = {c["test"] for c in tests["workspace"]["tests"]}
        expect(
            {
                "testBooleanLegacyVersionsAreIsolatedWithoutReplacingPriorCopies",
                "testVersionSwitchSurvivesLossOfTheFlutterReplyWithoutStaleJobs",
                "testVersionSwitchProtectsUnfinishedPlansAndLeavesUnrelatedQueuesAttached",
                "testEditingOrClearingAQueryCancelsItsPendingResult",
                "testLargestTextLeavesRoomForAnInteractiveMap",
                "testProductionReaderEnforcesBothAnnouncedAndStreamedBounds",
                "testBoundedConfigurationReadersRejectTrailingBytesWrongTypesAndCancellation",
                "testPortablePresetEnvelopeBoundsRoundTripWithoutFormattingOverflow",
                "testVersionedPresetAndCancellationAreCheckedBeforeAcceptingContent",
            }
            <= cases,
            "missing workspace limits",
        )
    if mode not in UI:
        return
    for phase in UI[mode].split():
        record = (
            phase
            if mode in {"Workflows", "Driven", "Performance"}
            else "capture-" + phase
        )
        expect(
            ["CHECK", "first-frame"] in tests.get(record, {}).get("markers", []),
            "Unconfirmed recording start",
        )
    if mode in {
        "Simulator",
        "Documents",
        "Reconnect",
        "Visual",
        "Keychain",
        "Places",
        "Presentation",
    }:
        extras = {
            "Simulator": {"native"},
            "Places": {"receipt", "pin"},
            "Keychain": {"license"},
            "Presentation": {"added"},
        }
        verify_lines(
            read("coverage")["ios"]["Runner"],
            line_coverage.IOS,
            set(UI[mode].split()) | extras.get(mode, set()),
            sha,
        )
    if mode in {"Workflows", "Driven", "Performance"}:
        phases = {"restart"} if lane == "upgrade" else set(UI[mode].split())
        modules = read("coverage")["ios"]
        verify_lines(modules["Runner"], line_coverage.IOS, phases, sha)
        verify_lines(modules["ProbeCore"], line_coverage.MAC, phases, sha)
    metrics = read("metrics")
    expect(
        metrics["codeSign"]["identity"]
        and metrics["runtime"]
        and metrics["model"].startswith("iPhone "),
        "simulator identity",
    )
    if mode == "Presentation":
        expect(
            read("checks") == dict(verifiedOriginals=1, fields=9, verifiedTracks=2)
            and ["CHECK", "presentation-readback"] in tests["added"]["markers"]
            and ["CHECK", "presentation-independent"] in tests["verify-card"]["markers"]
            and photos_card(tests["gallery"]["markers"], job["host"])
            and ["JOURNEY", "photos-information"] in tests["gallery"]["markers"]
            and {"gallery-information", "gallery-marker", "gallery-video"}.issubset(
                read("visual")["gallery"]["screens"]
            ),
            "Photos information and resource readback",
        )
    if mode == "Visual":
        display_receipt(
            directory, lane, metrics, tests, read("visual")["layout"]["screens"]
        )
        expect(metrics.get("rangesStored") is True, "switch persisted after one tap")
        trace = metrics.get("launchViews", [])
        expect(
            trace
            and all(
                len(sample) == 7
                and type(sample[0]) is int
                and 0 <= sample[0] < 100000
                and all(type(flag) is int and flag in (0, 1) for flag in sample[1:])
                for sample in trace
            )
            and trace[-1][1:] == [1, 1, 0, 0, 1, 0]
            and all(s[5] or not s[2] or s[6] for s in trace),
            "launch artwork removed before the first rendered view, or still attached after it",
        )
    if mode == "PickerControl":
        for label in UI[mode].split():
            expect(
                ["CHECK", "opened-control"] in tests[label]["markers"],
                "unopened " + label,
            )
    if mode == "Places":
        proof = read("checks")
        inspector, movie, d = (proof[key] for key in ("inspector", "movie", "pins"))
        expect(
            inspector["imports"] == inspector["verifiedOriginals"] == 1
            and inspector["confirmedHandoffs"] == 1
            and not inspector["manualFiles"]
            and not inspector["fromLibrary"]
            and inspector["previewChecks"] == 1
            and all(
                ["CHECK", f"{order}-{kind}-size"] in tests["inspector"]["markers"]
                for order in ("original", "swapped")
                for kind in ("movie", "image")
            )
            and all(
                ["CHECK", order + "-sides"] in tests["inspector"]["markers"]
                for order in ("original", "swapped")
            )
            and ["JOURNEY", "observe-no-export"] in tests["inspector"]["markers"]
            and ["JOURNEY", "compare-and-swap"] in tests["inspector"]["markers"],
            "inspection changed projects or did not compare",
        )
        expect(
            movie["imports"] == movie["verifiedOriginals"] == 2
            and movie["fromLibrary"] == movie["manualFiles"] == 1
            and movie["confirmedHandoffs"] == 2
            and movie["fields"] >= inspector["fields"] + 17
            and movie["previewChecks"] == 2
            and ["JOURNEY", "library-to-files"] in tests["movie"]["markers"],
            "Photos MP4 cancel then manual export",
        )
        expect(
            metrics["launchProbe"]
            and d["imports"] == d["verifiedOriginals"] == 2
            and d["checkedCopies"] == 3
            and d["retainedVersions"] == 1
            and ["CHECK", "retained-project-no-pin"] in tests["pin"]["markers"]
            and ["CHECK", "long-press-and-tap"] in tests["pin"]["markers"]
            and ["CHECK", "proxy-position"] in tests["pin"]["markers"]
            and sum(
                m in tests["pin"]["markers"]
                for m in (
                    ["CHECK", "map-result-selected"],
                    ["LIMIT", "map-provider-no-results"],
                )
            )
            == 1
            and ["TAP", "close-photos"] in tests["movie"]["markers"]
            and d["pins"] == 1
            and d["confirmedHandoffs"] == 2
            and d["fields"] >= movie["fields"] + 20
            and d["manualFiles"] == 1
            and ["JOURNEY", "photo-saved"] in tests["maps"]["markers"]
            and ["JOURNEY", "map-denied"] in tests["maps"]["markers"]
            and ["JOURNEY", "pin-applied"] in tests["pin"]["markers"]
            and ["CHECK", "photo-bytes"] in tests["receipt"]["markers"],
            "location and Photos handoff",
        )
    if mode in ("Keychain", "Simulator"):
        expect(
            saved_license_feedback(
                tests["admission"]["markers"], read("visual")["admission"]["screens"]
            ),
            "missing verified to saved transition and return to Settings",
        )
        expect(
            startup_recovery(
                tests["admission"]["markers"], read("visual")["admission"]["screens"]
            ),
            "missing locked workspace and same-process recovery",
        )
        license_stage = "license" if mode == "Keychain" else "native-tests"
        expect(
            any(
                row["test"]
                == "testRetryDuringDelayedActivationReportsProgressWithoutReposting"
                for row in tests[license_stage]["tests"]
            )
            and overdue_recovery(
                tests["renewal"]["markers"], read("visual")["renewal"]["screens"]
            ),
            "missing native duplicate check or delayed-reply recovery",
        )
        for name in ("error-reference", "service-and-device-checks"):
            expect(
                ["JOURNEY", name] in tests["admission"]["markers"], "missing " + name
            )
        expect(
            ["JOURNEY", "explicit-restore"] in tests["renewal"]["markers"],
            "missing explicit restore",
        )
    if mode == "Documents":
        expect(
            ["JOURNEY", "preset-file-delivery"] in tests["recipes"]["markers"]
            and read("checks")["recipes"]
            == dict(
                unchanged=True, exports=1, items=2, stored=4, renamed=2, clean=True
            ),
            "preset roundtrip proof",
        )
    if mode == "Reconnect":
        expect(
            ["STATE", "recovery-photos-prompt"] in tests["reconnect"]["markers"]
            and ["JOURNEY", "located-originals"] in tests["reconnect"]["markers"]
            and ["CHECK", "opened-recover"] in tests["reconnect"]["markers"]
            and ["CHECK", "opened-open-again"] in tests["reconnect"]["markers"]
            and {"reconnect-ready-recover", "reconnect-ready-open-again"}.issubset(
                read("visual")["reconnect"]["screens"]
            )
            and read("checks")["reconnect"]
            == dict(
                imports=2,
                processed=2,
                fields=4,
                originals=2,
                unchanged=True,
                plansRestored=2,
                deliveries=0,
            ),
            "matching originals from both pickers",
        )
    if mode in ("Documents", "Simulator"):
        expect(
            ["JOURNEY", "replacement-cancelled"] in tests["documents"]["markers"],
            "missing replacement cancellation",
        )
        d = read("checks")["documents"]
        expect(
            d["imports"] == d["manualFiles"] == d["verifiedOriginals"] == 1
            and d["fields"] >= 17
            and d["automatic"] == 1
            and d["confirmedHandoffs"] == 2,
            "Files handoff",
        )
    if mode == "Simulator":
        expect(
            ["JOURNEY", "selection-restored"] in tests["photos"]["markers"],
            "missing file restoration",
        )
        expect(
            any(
                t["test"] == "testVerifyOriginalPickerMatchesImportForHEIF"
                for t in tests["native-tests"]["tests"]
            ),
            "missing HEIF picker check",
        )
        expect(
            ["CHECK", "photos-read-only-seven"] in tests["native-tests"]["markers"],
            "read-only Photos resource coverage",
        )
        expect(
            ["CHECK", "confirmed-live-pair"] in tests["native-tests"]["markers"],
            "Live Photo components",
        )
        expect(metrics["workspaceChecks"], "workspace channels and cleanup")
        expect(
            metrics["launchProbe"]
            and metrics["readback"] >= 7
            and [1, 11, 1, 2, 1] in metrics["editorFlow"],
            "library readback",
        )
        expect(
            media["simulator"]["outputs"] >= 12
            and media["simulator"]["fields"] >= 216
            and media["simulator"]["inspectedCopyFields"] == 7,
            "real platform channel flow",
        )
        picker = read("checks")
        for name, n in [("documents", 1), ("photos", 2)]:
            expect(
                picker[name]["imports"] >= n
                and picker[name]["verifiedOriginals"] >= n
                and picker[name]["confirmedHandoffs"] == 2,
                "picker " + name,
            )
    if mode in ("Driven", "Performance", "Workflows"):
        c = read("checks")
        result = c["readback"]
        if mode == "Performance":
            process = metrics["process"]
            trace = process["instruments"]
            events = [e[1] for e in c["profile"]["events"]]
            expect(
                trace["status"] == "samples"
                and trace["readyBeforeResume"] is True
                and 0 < trace["uniqueStacks"] <= trace["backtraces"] <= trace["rows"]
                and process["rssKB"]["count"] >= 5
                and process["openDescriptors"]["maximum"] > 0
                and "missed-trace" not in events
                and events.index("foreground")
                < events.index("start-trace")
                < events.index("sampling")
                < events.index("continuing")
                < events.index("complete"),
                "Time Profiler and process evidence",
            )
        if lane == "upgrade":
            expect(
                ["CHECK", "old-source"] in tests["previous-source"]["markers"]
                and ["CHECK", "installed-prior"] in tests["previous-version"]["markers"]
                and ["CHECK", "installed-update"] in tests["current-version"]["markers"]
                and c["checkpoint"]["events"][-1][1] == "interrupt"
                and ["recovered", 4] in [row[1:] for row in c["restart"]["events"]]
                and "check-persisted" in [row[1] for row in c["restart"]["events"]],
                "upgrade transition",
            )
        if mode == "Driven":
            expect(
                result["confirmedNames"] == 50
                and result["zipControls"] is True
                and reopen_checks(
                    [row[1] for row in c["restart"]["events"]],
                    read("visual")["restart"]["screens"],
                )
                and [
                    row[1]
                    for row in c["restart"]["events"]
                    if row[1]
                    in ("check-failed-save-feedback", "check-recovered-save-feedback")
                ]
                == ["check-failed-save-feedback", "check-recovered-save-feedback"],
                "custom names and ZIP review",
            )
        if mode == "Workflows":
            expect(
                result["files"] == result["media"] == 14
                and result["versionRestored"] is True
                and result["retry"]
                == dict(attempts=4, confirmed=1, unchanged=True, retained=1)
                and [row[1] for row in c["workflows"]["events"]].count(
                    "check-collision-unchanged"
                )
                == 2
                and [row[1] for row in c["workflows"]["events"]].count(
                    "check-typed-clock"
                )
                == 1
                and result["workflows"]["reopen"]["removed"] == 0
                and result["workflows"]["reopen"]["alreadyAbsent"] == 4
                and result["workflows"]["removal"]["removed"] == 1
                and result["workflows"]["reopen"]["fields"] == 1
                and result["repeated"]["files"] == 10
                and result["repeated"]["batches"] == 4
                and result["repeated"]["fields"] >= 170
                and result["repeated"]["repaired"] == 2
                and result["repeated"]["customized"] == 1
                and series_checks(
                    [row[1] for row in c["workflows"]["events"]],
                    read("visual")["workflows"]["screens"],
                )
                and {
                    "check-held-names",
                    "check-preserved-default",
                    "check-only-one-exception",
                    "check-duplicate-source",
                    "check-separate-review",
                    "check-separate-exception",
                    "view-invalid-iso",
                    "check-history-exception",
                    "view-individual-iso",
                    "view-reuse-sheet",
                    "check-history-choices",
                    "check-history-preserved",
                    "check-name-taken",
                    "check-still-taken",
                    "check-source-changed",
                    "check-current-reason",
                    "check-brief-cause",
                    "check-active-before-switch",
                    "check-atomic-switch",
                    "check-switched-and-retained",
                    "check-single-recovered",
                    "view-name-taken",
                    "view-still-taken",
                    "view-source-changed",
                }.issubset({row[1] for row in c["workflows"]["events"]})
                and result["repeated"]["shifted"] == 4
                and result["repeated"]["removed"] == 2
                and result["repeated"]["alternateLens"] == 2
                and result["repeated"]["interrupted"] == 2
                and result["repeated"]["retained"] == 2
                and result["repeated"]["conflicting"] == 1
                and result["repeated"]["unique"] is True
                and result["rejected"] >= 2
                and result["manualPNG"] == 4,
                "partial batch and PNG text",
            )
        else:
            size = 100 if mode == "Performance" else 50
            expect(
                result["files"] == result["media"] == result["zip"] == size
                and result["correlated"] == 2 * size
                and (lane == "upgrade" or result["studioApplied"] == size)
                and result["shared"]
                and result["tracks"]
                and result["fields"] >= size * 94 // 5,
                "batch readback",
            )
        for name in UI[mode].split():
            expect(
                len(c[name]["events"]) > 2 and c[name]["buildUs"]["count"] > 0,
                "event trace",
            )
    visual = read("visual")
    expect(set(visual) == set(UI[mode].split()), "recording set")
    for name, v in visual.items():
        clip = directory / "clips" / (name + ".mp4")
        expect(
            clip.is_file()
            and clip.stat().st_size > 0
            and not v["errors"]
            and v["codec_name"] == "h264",
            "unreadable recording",
        )
        expect(
            int(v["nb_read_frames"]) == v["capturedFrames"] >= 5
            and 0 <= v["maxDriftMicroseconds"] <= 1000,
            "lost or mistimed frames",
        )
        verify_clock(v)
        expect(v["screens"] or name == "library", "missing screenshots")
        expect(len(set(v["screens"])) == len(v["screens"]), "duplicate screenshots")
        for stem in v["screens"]:
            relative = "screens/" + stem + ".png"
            expect(
                allowed(relative)
                and stem.startswith(name + "-")
                and (directory / relative).stat().st_size > 0,
                "missing " + stem,
            )
