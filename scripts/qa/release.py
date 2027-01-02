"""Python 3.12 · release.py · inspect a disposable device archive without uploading it."""

import importlib.util
import json
import os
import plistlib
import re
import subprocess
from pathlib import Path
from zipfile import ZipFile

root = Path(__file__).resolve().parents[2]


# The release script is launched with python -I. Resolve only the two
# reviewed files relative to this checkout, without extending sys.path.
def load_tool(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    tool = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tool)
    return tool


sealed_return = load_tool("sealed_return", root / "scripts/qa/sealed_return.py")
pack = load_tool("release_package", root / "scripts/editor-package.py")
private = Path(os.environ["QA_PRIVATE"])
out = private / "release.json"
record = {"checks": {}, "published": False, "signedForInstall": False}


def check(label, condition):
    record["checks"][label] = bool(condition)
    out.write_text(json.dumps(record))
    if not condition:
        raise ValueError("Failed device check: " + label)


def main():
    lab = root / "build/editor"
    archive = root / "editor/build/ios/archive/Runner.xcarchive"
    (app,) = (archive / "Products/Applications").glob("*.app")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    inspected = json.loads((lab / "evidence/archive-inspection.json").read_bytes())
    toolchain = json.loads((private / "flutter-info.log").read_bytes())
    pack.validate_toolchain(toolchain, inspected)
    for k in (
        "version",
        "build_number",
        "minimum_os",
        "sdk",
        "xcode_build",
        "app_signature",
        "bundle_identifier",
    ):
        record[k] = inspected[k]
    record["flutter"] = {
        k: toolchain[k]
        for k in (
            "frameworkVersion",
            "frameworkRevision",
            "dartSdkVersion",
            "engineRevision",
        )
    }
    record["catalog"] = {
        k: inspected["camera_catalog"][k] for k in ("profiles", "cameras", "revision")
    }
    record["binaries"] = {
        k: dict(bytes=v["bytes"], architectures=v["architectures"])
        for k, v in inspected["framework_binaries"].items()
    }
    check(
        "requiredBundleAndArm64",
        inspected["bundle_identifier"] == pack.BUNDLE_ID
        and inspected["minimum_os"] == "17.0"
        and not inspected["provisioning_profile_embedded"],
    )
    check(
        "usageExplanations",
        all(
            str(info.get(k, "")).strip()
            for k in [
                "NSLocationWhenInUseUsageDescription",
                "NSPhotoLibraryAddUsageDescription",
                "NSPhotoLibraryUsageDescription",
            ]
        ),
    )
    check("privacyManifestPresent", (app / "PrivacyInfo.xcprivacy").is_file())
    manifest = plistlib.loads((app / "PrivacyInfo.xcprivacy").read_bytes())
    source = plistlib.loads(
        (root / "editor/ios/Runner/PrivacyInfo.xcprivacy").read_bytes()
    )
    check(
        "privacyMatches", manifest == source and manifest["NSPrivacyTracking"] is False
    )
    manifests = list(app.rglob("*.xcprivacy"))
    record["privacyManifestCount"] = len(manifests)
    check(
        "frameworkPrivacy",
        len(manifests) >= 2
        and all(isinstance(plistlib.loads(m.read_bytes()), dict) for m in manifests),
    )
    check(
        "icons",
        info.get("CFBundleIcons", {})
        .get("CFBundlePrimaryIcon", {})
        .get("CFBundleIconName")
        == "AppIcon"
        and (app / "Assets.car").stat().st_size > 100,
    )
    flutter_assets = app / "Frameworks/App.framework/flutter_assets"
    check(
        "flutterAssets",
        all(
            (flutter_assets / f).is_file()
            for f in ("AssetManifest.bin", "FontManifest.json", "NOTICES.Z")
        ),
    )
    check(
        "releaseManifest",
        "NSBonjourServices" not in info
        and "NSLocalNetworkUsageDescription" not in info
        and not (flutter_assets / "kernel_blob.bin").exists(),
    )
    bad = (
        "simulator_flow.dart",
        "EditorFlowTests",
        "SimulatorProvider",
        "SimulatorSupport",
        "metadata-editor-ios-v2.1.0+321",
        "EDITOR_CHANNELS_OK",
        "EDITOR_INPUTS_OK",
        "EDITOR_TAGS_OK",
        "EDITOR_CLEANUP_OK",
        "--qa-reset",
        "--qa-offline",
        "--qa-offline-on-restore",
        "--qa-clock",
        "--qa-locked-projects",
        "--qa-late-answer",
        "--qa-hold",
        "StartupContention",
        "editor-launch-clock.json",
        "--qa-drive-",
        "editor.qa.disposable.v1",
        "drive_main.dart",
        "UserInterfaceLab",
        "EDITOR_REMOTE_QA",
        "EDITOR_DISPOSABLE_PHOTOS",
        "ui-lab-disposable",
        "ui-lab-provider",
        "editor.qa.control.v1",
        "--editor-qa-photos",
        "editorTestLicense",
        "FakeMediaBridge",
        "flutter_test.dart",
        "QA_JOURNEY",
        "org.swift.swiftpm.xctest",
        "libclang_rt.asan",
        "libclang_rt.tsan",
        "libclang_rt.ubsan",
        "XCTest.framework",
    )
    bins = [
        app / info["CFBundleExecutable"],
        app / "Frameworks/App.framework/App",
        app / "Frameworks/Flutter.framework/Flutter",
    ]
    check(
        "testHooksAbsent",
        not any(
            any(m.encode() in data for m in bad)
            for data in (exe.read_bytes() for exe in bins)
        ),
    )
    check(
        "noRunnerOnlyFiles",
        not any(
            p.name.endswith(
                (
                    ".dart",
                    ".swift",
                    ".xctest",
                    "-source.png.bin",
                    "-source.mp4.bin",
                    ".mobileprovision",
                )
            )
            or "fixture-checksums" in p.name
            for p in app.rglob("*")
        ),
    )
    exe = bins[0].read_bytes()
    service = (root / "editor/ios/Runner/ZlarpLicenseService.swift").read_text()
    key = re.search(r'publicKey = Data\(base64Encoded: "([A-Za-z0-9+/=]+)"', service)[1]
    check("productionEndpoint", b"https://zlarp.com/api/license/verify" in exe)
    check(
        "providerMaterial",
        key.encode() in exe and 'static let app = "metadata-editor"' in service,
    )
    dependencies = subprocess.check_output(["xcrun", "otool", "-L", bins[0]], text=True)
    check(
        "frameworkLinkage",
        "Flutter.framework/Flutter" in dependencies
        and "XCTest" not in dependencies
        and "Simulator" not in dependencies,
    )
    check(
        "releaseEntrypoint",
        "FLUTTER_TARGET=lib/main.dart"
        in (root / "editor/ios/Flutter/Generated.xcconfig").read_text(),
    )
    (ipa,) = lab.glob("*.ipa")
    record["packageBytes"] = ipa.stat().st_size
    with ZipFile(ipa) as package:
        names = [n for n in package.namelist() if not n.endswith("/")]
        check(
            "packageTree",
            package.testzip() is None
            and len(set(names)) == len(names)
            and all(
                n.startswith("Payload/" + app.name + "/") or n.startswith("__MACOSX/")
                for n in names
            ),
        )
        for exe in bins:
            key = "Payload/" + app.name + "/" + exe.relative_to(app).as_posix()
            check("packageMatches" + exe.name, package.read(key) == exe.read_bytes())
    record["packageSHA256"] = sealed_return.digest(ipa)
    record.update(sealed_return.return_if_requested(root, ipa))
    check("packageStable", record["packageSHA256"] == sealed_return.digest(ipa))


if __name__ == "__main__":
    main()
