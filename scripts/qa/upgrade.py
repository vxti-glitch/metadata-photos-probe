"""Python 3.12 · upgrade.py · Run the pre-QA build on an isolated, disposable iPhone simulator."""

import json
import os
import plistlib
import shutil
import subprocess
import sys
from hashlib import sha256
from pathlib import Path

PRIOR = "78adbde0a610a238071d9ffa1c9bc46fee942fc2"
PRODUCT = "com.vxtiglitch.metadataeditor"


def span(text, start, end):
    if text.count(start) != 1 or text.count(end) != 1:
        raise ValueError("Unrecognized driver scope")
    return text[text.index(start) : text.index(end)]


def edit(path, replacements):
    code = path.read_text(encoding="utf8")
    for old, new in replacements:
        if code.count(old) != 1:
            raise ValueError("Old source did not match pinned revision " + path.name)
        code = code.replace(old, new)
    path.write_text(code, encoding="utf8", newline="\n")


def load_source(base, target):
    # Only the old app and its package are unpacked. No old workflow runs.
    if target.exists():
        raise ValueError("A clean previous-build folder is required")
    target.mkdir(parents=True)
    archive = subprocess.check_output(
        [
            "git",
            "-C",
            base,
            "archive",
            "--format=tar",
            PRIOR,
            "Package.swift",
            "Sources",
            "Tests",
            "editor",
        ]
    )
    subprocess.run(["tar", "-xf", "-", "-C", target], input=archive, check=True)


def prepare(current, prior, destination):
    load_source(prior, destination)
    editor = destination / "editor"
    if "version: 2.0.0+27\n" not in (editor / "pubspec.yaml").read_text(
        encoding="utf8"
    ):
        raise ValueError("Unexpected source package")
    tools = destination / "scripts"
    tools.mkdir()
    shutil.copyfile(
        current / "scripts/editor-sync-project.rb", tools / "editor-sync-project.rb"
    )
    # Only the current Debug simulator transport and input picker adapter are
    # used. Keep all build 27 storage, processing, licensing and queue code.
    previous = editor / "ios/Runner"
    provider = editor / "ios/RunnerTests/SimulatorProvider.swift"
    shutil.copyfile(
        current / "editor/ios/RunnerTests/SimulatorProvider.swift", provider
    )
    code = provider.read_text(encoding="utf8")
    edit(
        provider,
        [
            (
                span(code, "    // Observe the UIKit", "    static func mountFixtures"),
                "",
            ),
            ("        observeLaunch()\n", ""),
        ],
    )
    edit(
        previous / "ZlarpLicenseService.swift",
        [
            (
                "    static let shared = ZlarpLicenseService()",
                """    #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
    static let shared = SimulatorProvider.service()
    #else
    #error("Disposable upgrade test requires the Simulator")
    #endif""",
            )
        ],
    )
    edit(
        previous / "AppDelegate.swift",
        [
            (
                "    mediaBridge = NativeMediaBridge(messenger: engineBridge.applicationRegistrar.messenger())",
                """    mediaBridge = NativeMediaBridge(messenger: engineBridge.applicationRegistrar.messenger())
    #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
    if let mediaBridge {
        SimulatorProvider.mountFixtures(on: mediaBridge, messenger: engineBridge.applicationRegistrar.messenger())
    }
    #endif""",
            )
        ],
    )
    field = "    private let store: NativeSessionStore"
    present = "        picker.delegate = delegate; pickerDelegate = delegate; presentedPicker = picker\n        picker.presentationController?.delegate = delegate\n        controller.present(picker, animated: true)"
    edit(
        previous / "NativeMediaBridge.swift",
        [
            (
                field,
                field
                + """
    #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
    var selectDocuments: (() -> [URL])?
    var exportDocuments: (([URL]) throws -> [URL])?
    #endif""",
            ),
            (
                present,
                """        #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
        if let selectDocuments {
            let documents = selectDocuments()
            if documents.isEmpty { delegate.onCancel?(token) }
            else { delegate.onFiles?(token, documents) }
            return
        }
        #endif
"""
                + present,
            ),
        ],
    )
    qa = editor / "test/qa"
    qa.mkdir(exist_ok=True)
    source = current / "editor/test/qa"
    shutil.copyfile(source / "drive_main.dart", qa / "drive_main.dart")
    driver = qa / "driven.dart"
    shutil.copyfile(source / "driven.dart", driver)
    checkpoint_driver(driver)
    print("QA_CHECK old-source")


def checkpoint_driver(driver):
    """Keep the real interrupted checkpoint, excluding current-only test flows."""
    s = driver.read_text(encoding="utf8")
    edit(
        driver,
        [
            *[
                (f"import 'package:metadata_editor/workspace/{name}.dart';\n", "")
                for name in ("delivery", "filenames", "inspector_screen", "storage")
            ],
            (
                span(
                    s,
                    "  Future<void> Function(String id, String name)? beforeNext;",
                    "  @override\n  Future<MediaSession> executePlan(",
                ),
                "",
            ),
            (
                span(
                    s,
                    "    final before = beforeNext;",
                    "    final receipt = await super.executePlan(",
                ),
                "",
            ),
            (
                span(s, "    switch (phase) {", "  Future<void> workflows()"),
                """    check(phase == 'checkpoint', 'old-build');
    await checkpoint();
  }

""",
            ),
            (span(s, "  Future<void> workflows()", "  Future<void> assignNames()"), ""),
            (
                span(
                    s,
                    "    await change('Starting number', '', 'empty-counter');",
                    "    await change('Starting number', '41', 'first-number');",
                ),
                "",
            ),
            (
                span(
                    s,
                    "  Future<void> inspectSavedPlan()",
                    "  Future<void> checkpoint()",
                ),
                "",
            ),
            (
                span(
                    s,
                    "    if (phase == 'profile') {\n      await foregroundBatch();",
                    "    var notified = false;",
                ),
                "",
            ),
            # The older binary predates the fix that waits for journal commit.
            # Its checkpoint must be restored exactly as saved, including when
            # the old importer skipped its default. Count what it applied.
            (
                span(
                    s,
                    "    await waitFor(\n      () => find.text('Default preset · Studio')",
                    "    check(\n      c.sessions.map",
                ),
                "",
            ),
            (s[s.index("  Future<void> recover()") :], "}\n"),
        ],
    )


def inspect(device, expected, version, previous):
    sim = ["xcrun", "simctl", "get_app_container", device, PRODUCT]
    app = Path(subprocess.check_output([*sim, "app"], text=True).strip()).resolve(
        strict=True
    )
    data = Path(subprocess.check_output([*sim, "data"], text=True).strip()).resolve(
        strict=True
    )
    if not all(
        f"/CoreSimulator/Devices/{device}/data/Containers/" in str(p)
        for p in [app, data]
    ):
        raise ValueError("Unexpected device path")
    with (app / "Info.plist").open("rb") as fd:
        metadata = plistlib.load(fd)
    if (
        metadata.get("CFBundleIdentifier") != PRODUCT
        or metadata.get("CFBundleShortVersionString") != version
        or metadata.get("CFBundleVersion") != expected
        or metadata.get("DTPlatformName") != "iphonesimulator"
    ):
        raise ValueError("Installed version mismatch")
    root = data / "Library/Application Support"
    old = root / "UserInterfaceLab"
    journal = root / "MediaWorkspace2/workspace-v2.sqlite"
    if previous:
        if (
            not journal.is_file()
            or not (old / "plan.json").is_file()
            or not (old / "checkpoint.events").is_file()
        ):
            raise ValueError("Update lost the app data")
        if (
            json.loads((old / "checkpoint.events").read_text().splitlines()[-1])[1]
            != "interrupt"
        ):
            raise ValueError("Unfinished edit missing")
    elif journal.exists() or old.exists():
        raise ValueError("An empty installation was expected")
    binary = (
        app / "Runner.debug.dylib"
        if (app / "Runner.debug.dylib").is_file()
        else app / "Runner"
    )
    return sha256(binary.read_bytes()).hexdigest(), sha256(
        (app / "Frameworks/App.framework/flutter_assets/kernel_blob.bin").read_bytes()
    ).hexdigest()


if __name__ == "__main__":
    if not (
        os.environ.get("EDITOR_CI_HOST") == "github-hosted"
        and os.environ.get("QA_LANE") == "upgrade"
        and os.environ.get("EDITOR_REMOTE_QA") == "1"
        and sys.platform == "darwin"
    ):
        raise SystemExit("Expected hosted upgrade job")
    current = Path(os.environ["QA_ROOT"])
    private = Path(os.environ["QA_PRIVATE"])
    stamp = private / "previous-artifacts.json"
    task = sys.argv[1]
    if task == "prepare":
        prior = current / "build" / "qa-previous"
        if (
            subprocess.check_output(
                ["git", "-C", prior, "rev-parse", "HEAD"], text=True
            ).strip()
            != PRIOR
        ):
            raise ValueError("Unexpected prior revision")
        prepare(current, prior, private / "upgrade")
    elif task == "initial":
        stamp.write_text(json.dumps(inspect(sys.argv[2], "27", "2.0.0", False)))
        print("QA_CHECK installed-prior")
    elif task == "replace":
        release = next(
            s.split()[1]
            for s in (current / "editor/pubspec.yaml")
            .read_text(encoding="utf8")
            .splitlines()
            if s.startswith("version: ")
        )
        version, build = release.split("+")
        if version == "2.0.0" and int(build) <= 27:
            raise ValueError("Expected newer build")
        before = json.loads(stamp.read_text())
        after = inspect(sys.argv[2], build, version, True)
        if len(before) != 2 or any(a == b for a, b in zip(before, after)):
            raise ValueError("Expected both Flutter and native products to change")
        print("QA_CHECK installed-update")
    else:
        raise ValueError("Unknown task")
