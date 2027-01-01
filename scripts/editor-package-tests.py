#!/usr/bin/env python3
"""Portable tests of release architecture, identity and version validation."""
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("editor_package", Path(__file__).with_name("editor-package.py"))
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)
ARM64 = 0x0100000C
X64 = 0x01000007


class CatalogSourceTests(unittest.TestCase):
    def test_host_phone_lookup_and_catalog_agree(self):
        root = package.ROOT / "editor"
        source = (root / "ios/Runner/NativeMediaBridge.swift").read_text(encoding="utf-8")
        rows = re.findall(r'"(iPhone\d+,\d+)": \("([^"]+)", "([^"]+)"\)', source)
        keys = [identifier for identifier, _, _ in rows]
        self.assertEqual(len(set(keys)), len(keys))
        catalog = json.loads((root / "assets/camera_profiles.json").read_bytes())
        expected = {(p["id"], p["model"]) for p in catalog["profiles"] if p["brand"] == "Apple"}
        self.assertEqual({(slug, model) for _, slug, model in rows}, expected)

    def test_generator_matches_shipping_catalog(self):
        generator = Path(__file__).with_name("editor-camera-profiles.py")
        generated = subprocess.check_output([sys.executable, "-I", str(generator)])
        asset = package.ROOT / "editor/assets/camera_profiles.json"
        expected = asset.read_bytes().replace(b"\r\n", b"\n")
        self.assertEqual(generated, expected, "Regenerated catalog differs from the shipping asset")


def editor_form():
    """Follow actual library declarations so unrelated files cannot satisfy layout checks."""
    root = package.ROOT / "editor/lib"
    library = (root / "metadata_form.dart").read_text(encoding="utf-8")
    pieces = [library]
    for relative in re.findall(r"^part '(workspace/[a-z_]+\.dart)';$", library, re.MULTILINE):
        content = (root / relative).read_text(encoding="utf-8")
        if "part of '../metadata_form.dart';" not in content.splitlines():
            raise ValueError(f"Detached form part {relative}")
        pieces.append(content)
    return "\n".join(pieces)


class SimulatorExportTests(unittest.TestCase):
    def setUp(self):
        tests = importlib.util.spec_from_file_location(
            "test_results", Path(__file__).with_name("editor-test-results.py"))
        self.collector = importlib.util.module_from_spec(tests)
        tests.loader.exec_module(self.collector)
        self.package = {"journeySchema": 1, "files": [{}, {}, {}], "receipts": {}, "checkpoint": {},
                        "failure": {}, "host": {}, "capabilities": {}}

    def capture(self, payloads):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)

            def tool(args, **options):
                self.assertEqual(args[0:4], ["xcrun", "xcresulttool", "export", "attachments"])
                output = Path(args[-1])
                output.mkdir()
                (output / "manifest.json").write_text("[]")
                (output / "other.png").write_bytes(b"\x89PNG")
                for i, payload in enumerate(payloads):
                    (output / f"data-{i}").write_text(json.dumps(payload))
                return subprocess.CompletedProcess(args, 0, stdout="", stderr="")

            with patch.object(subprocess, "run", side_effect=tool):
                self.collector.export_journey(root / "tests.xcresult", root, io.StringIO())
            return {p.name: json.loads(p.read_bytes()) for p in root.iterdir()}

    def test_export_only_known_single_attachment(self):
        self.assertEqual(self.capture([self.package]), {"native-journey.json": self.package})
        self.assertEqual(self.capture([self.package, self.package]), {})
        self.assertEqual(self.capture([{"journeySchema": 2}]), {})

    def test_require_one_generated_screen_and_batch_evidence(self):
        batch = {"editorFlowSchema": 1, "plans": [{}] * 12, "screenshot": "", "copy": "", "archive": ""}
        result = self.capture([self.package, batch])
        self.assertEqual(result, {"editor-flow.json": batch, "native-journey.json": self.package})
        for invalid in ([batch, batch], [dict(batch, plans=[])], [dict(batch, archive="/private/var/data")]):
            with self.assertRaises(ValueError):
                self.capture(invalid)

    def test_extra_readback_is_required_only_in_disposable_qa(self):
        base = {"editorFlowSchema": 1, "plans": [{}] * 12, "screenshot": "", "copy": "", "archive": ""}
        extended = dict(base, tagRoundTrip="/9j/AA==")
        with patch.dict("os.environ", {"EDITOR_REMOTE_QA": "1"}):
            self.assertEqual(self.capture([extended]), {"editor-flow.json": extended})
            for data in (base, dict(extended, tagRoundTrip="abc"), dict(extended, unknown=1)):
                with self.assertRaises(ValueError):
                    self.capture([data])
        with patch.dict("os.environ", {"EDITOR_REMOTE_QA": "0"}):
            with self.assertRaises(ValueError):
                self.capture([extended])

    def test_large_synthetic_screen_is_rgb_without_exif(self):
        import zlib
        spec = importlib.util.spec_from_file_location("screen", package.ROOT / "scripts/editor-screen-control.py")
        screen = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(screen)
        data = screen.generate()
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        offset, chunks = 8, []
        while offset < len(data):
            size, code = struct.unpack_from(">I4s", data, offset)
            payload = data[offset + 8:offset + size + 8]
            self.assertEqual(zlib.crc32(code + payload), struct.unpack_from(">I", data, offset + size + 8)[0])
            chunks.append((code, payload))
            offset += size + 12
        self.assertEqual([c for c,_ in chunks], [b"IHDR"] + [b"IDAT"] * 472 + [b"IEND"])
        self.assertEqual(struct.unpack(">IIBBBBB", chunks[0][1]), (1125, 2436, 8, 2, 0, 0, 0))
        self.assertEqual(len(chunks[-2][1]), 6)
        raw = zlib.decompress(b"".join(p for _,p in chunks[1:-1]))
        self.assertEqual(len(raw), 2436 * 3376)
        self.assertFalse(any(raw[::3376]))

    def test_reject_wrong_shape_and_local_paths(self):
        for bad in [dict(self.package, extra=""), dict(self.package, files=[]),
                    dict(self.package, files=[{}, {"previewPath": "/tmp/file.jpg"}, {}])]:
            with self.assertRaises(ValueError):
                self.capture([bad])


class EditorPackagingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.app = Path(self.temporary.name) / "Runner.app"
        self.app.mkdir()
        self.catalog_source = Path(self.temporary.name) / "editor/assets/camera_profiles.json"
        self.catalog_packaged = self.app / "Frameworks/App.framework/flutter_assets/assets/camera_profiles.json"
        self.catalog = {"schemaVersion": 1, "revision": "2026-10-08",
                        "profiles": [{"id": "synthetic-camera", "cameras": [{"id": "main"}]}]}
        self.write_catalog()
        for name in ("guide-front-hd.png", "guide-rear-hd.png"):
            for parent in (self.catalog_source.parent, self.catalog_packaged.parent):
                (parent / name).write_bytes(b"\x89PNG\r\n\x1a\n" + name.encode("ascii"))
        self.info = {
            "CFBundleIdentifier": package.BUNDLE_ID, "CFBundleShortVersionString": "0.3.0",
            "CFBundleVersion": "4", "CFBundleExecutable": "Runner", "MinimumOSVersion": "17.0",
            "CFBundleDisplayName": package.DISPLAY_NAME, "CFBundleName": package.BUNDLE_NAME,
            "DTPlatformName": "iphoneos",
            "NSPhotoLibraryUsageDescription": "Test description",
            "NSPhotoLibraryAddUsageDescription": "Save a copy",
            "NSLocationWhenInUseUsageDescription": "Place a pin on request",
            "UIFileSharingEnabled": True, "LSSupportsOpeningDocumentsInPlace": True,
            "UIApplicationSceneManifest": {"UIApplicationSupportsMultipleScenes": False},
        }
        self.write_info()
        self.binaries = [self.app / "Runner", self.app / "Frameworks/Flutter.framework/Flutter",
                         self.app / "Frameworks/App.framework/App"]
        for binary in self.binaries:
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_bytes(self.device_binary())

    @staticmethod
    def device_binary(platform=2, cpu=ARM64, subtype=0):
        header = b"\xcf\xfa\xed\xfe" + struct.pack("<IIIIIII", cpu, subtype, 2, 1, 24, 0, 0)
        return header + struct.pack("<IIIIII", 0x32, 24, platform, 0x110000, 0x1A0200, 0)

    @staticmethod
    def fat_binary(slices, wide=False, endian=">"):
        magic = {(">", False): b"\xca\xfe\xba\xbe", ("<", False): b"\xbe\xba\xfe\xca",
                 (">", True): b"\xca\xfe\xba\xbf", ("<", True): b"\xbf\xba\xfe\xca"}[endian, wide]
        width = 32 if wide else 20
        data = bytearray(128 * (len(slices) + 1))
        data[:8] = magic + struct.pack(endian + "I", len(slices))
        for index, payload in enumerate(slices):
            offset = 128 * (index + 1)
            cpu, subtype = struct.unpack_from("<II", payload, 4)
            entry = struct.pack(endian + ("IIQQII" if wide else "IIIII"),
                                cpu, subtype, offset, len(payload), 7, *([0] if wide else []))
            data[8 + index * width:8 + (index + 1) * width] = entry
            data[offset:offset + len(payload)] = payload
        return bytes(data)

    def write_info(self):
        with (self.app / "Info.plist").open("wb") as stream:
            plistlib.dump(self.info, stream)

    def write_catalog(self):
        payload = (json.dumps(self.catalog) + "\n").encode("utf-8")
        for location in (self.catalog_source, self.catalog_packaged):
            location.parent.mkdir(parents=True, exist_ok=True)
            location.write_bytes(payload)

    def inspect(self, signature=None):
        signature = signature or subprocess.CompletedProcess([], 1, "", "code object is not signed at all")
        with patch.object(package, "expected_version", return_value=("0.3.0", "4")), \
                patch.object(package, "ROOT", Path(self.temporary.name)), \
                patch.object(package.subprocess, "run", return_value=signature):
            return package.inspect_app(self.app)

    def test_unsigned_device_archive_records_framework_hashes(self):
        result = self.inspect()
        self.assertEqual(result["app_signature"], "unsigned")
        self.assertFalse(result["provisioning_profile_embedded"])
        self.assertEqual(set(result["framework_binaries"]), {"app", "Flutter.framework", "App.framework"})
        self.assertEqual(len(result["framework_binaries"]["app"]["sha256"]), 64)
        self.assertEqual(result["camera_catalog"]["profiles"], 1)
        self.assertEqual(result["camera_catalog"]["cameras"], 1)
        self.assertEqual(result["camera_catalog"]["sha256"], package.sha256(self.catalog_source))

    def test_missing_or_stale_packaged_catalog_rejected(self):
        self.catalog_packaged.unlink()
        with self.assertRaisesRegex(ValueError, "catalog is missing"):
            self.inspect()
        self.write_catalog()
        self.catalog_packaged.write_text("{}", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "catalog differs"):
            self.inspect()

    def test_empty_duplicate_and_unknown_catalogs_rejected(self):
        for change, error in [({"profiles": []}, "profile list"),
                              ({"schemaVersion": 99}, "schema"),
                              ({"revision": ""}, "revision"),
                              ({"profiles": [{"id": "duplicate", "cameras": [{}]}] * 2}, "duplicate")]:
            with self.subTest(change=change):
                original = dict(self.catalog)
                self.catalog.update(change)
                self.write_catalog()
                with self.assertRaisesRegex(ValueError, error):
                    self.inspect()
                self.catalog = original

    def test_oversized_catalog_rejected_before_reading(self):
        self.catalog_packaged.write_bytes(b" " * (2 * 1024 * 1024 + 1))
        with self.assertRaisesRegex(ValueError, "size bound"):
            self.inspect()

    def test_simulator_framework_rejected(self):
        self.binaries[1].write_bytes(b"\xcf\xfa\xed\xfe" + struct.pack("<I", X64) + bytes(24))
        with self.assertRaisesRegex(ValueError, "device-only arm64"):
            self.inspect()

    def test_arm64_simulator_framework_rejected(self):
        self.binaries[1].write_bytes(self.device_binary(platform=7))
        with self.assertRaisesRegex(ValueError, "iOS device platform"):
            self.inspect()

    def test_provisioning_profile_rejected(self):
        (self.app / "embedded.mobileprovision").write_bytes(b"synthetic profile")
        with self.assertRaisesRegex(ValueError, "provisioning profile"):
            self.inspect()

    def test_unexpected_signing_identity_rejected(self):
        signed = subprocess.CompletedProcess([], 0, "", "Authority=Apple Development\nTeamIdentifier=ABCD123456\n")
        with self.assertRaisesRegex(ValueError, "identity-signed"):
            self.inspect(signed)

    def test_ad_hoc_signature_is_reported_as_needing_resigning(self):
        signature = subprocess.CompletedProcess([], 0, "", "Signature=adhoc\nTeamIdentifier=not set\n")
        self.assertIn("must re-sign", self.inspect(signature)["app_signature"])

    def test_wrong_version_or_missing_photos_reason_rejected(self):
        self.info["CFBundleVersion"] = "99"
        self.write_info()
        with self.assertRaisesRegex(ValueError, "CFBundleVersion"):
            self.inspect()
        self.info["CFBundleVersion"] = "4"
        del self.info["NSPhotoLibraryUsageDescription"]
        self.write_info()
        with self.assertRaisesRegex(ValueError, "Photos"):
            self.inspect()

    def test_missing_save_to_photos_reason_rejected(self):
        del self.info["NSPhotoLibraryAddUsageDescription"]
        self.write_info()
        with self.assertRaisesRegex(ValueError, "Photos add"):
            self.inspect()

    def test_old_branding_rejected_even_when_identifier_and_version_match(self):
        for key, old_value in [("CFBundleDisplayName", "Zlarp Metadata"),
                               ("CFBundleName", "zlarp_metadata_editor"),
                               ("CFBundleDisplayName", "Framevell"), ("CFBundleName", "framevell")]:
            with self.subTest(key=key):
                original = self.info[key]
                self.info[key] = old_value
                self.write_info()
                with self.assertRaisesRegex(ValueError, key):
                    self.inspect()
                self.info[key] = original
                self.write_info()
    def test_missing_flutter_engine_rejected(self):
        self.binaries[1].unlink()
        with self.assertRaisesRegex(ValueError, "Flutter.framework"):
            self.inspect()

    def test_malformed_or_truncated_macho_rejected(self):
        self.binaries[0].write_bytes(b"\xcf\xfa")
        with self.assertRaisesRegex(ValueError, "Truncated"):
            package.macho_architectures(self.binaries[0])
        self.binaries[0].write_bytes(b"\xca\xfe\xba\xbe" + struct.pack(">I", 99))
        with self.assertRaisesRegex(ValueError, "Invalid fat"):
            package.macho_architectures(self.binaries[0])

    def test_fat_macho_returns_all_cpu_types_for_rejection(self):
        payload = self.fat_binary([self.device_binary(), self.device_binary(platform=7, cpu=X64)])
        self.binaries[0].write_bytes(payload)
        self.assertEqual(package.macho_architectures(self.binaries[0]), [ARM64, X64])
        with self.assertRaisesRegex(ValueError, "device-only arm64"):
            self.inspect()

    def test_fat_device_framework_supports_both_widths_and_table_endianness(self):
        for wide in [False, True]:
            for endian in [">", "<"]:
                for count in [1, 2]:
                    with self.subTest(wide=wide, endian=endian, count=count):
                        payloads = [self.device_binary(subtype=index) for index in range(count)]
                        self.binaries[2].write_bytes(self.fat_binary(payloads, wide=wide, endian=endian))
                        result = self.inspect()
                        self.assertEqual(result["framework_binaries"]["App.framework"]["platform"], "iOS device")
                        self.assertEqual(result["framework_binaries"]["App.framework"]["slice_count"], count)

    def test_fat_arm64_device_and_simulator_slices_are_rejected(self):
        self.binaries[2].write_bytes(self.fat_binary([self.device_binary(), self.device_binary(platform=7)]))
        with self.assertRaisesRegex(ValueError, "iOS device platform"):
            self.inspect()

    def test_fat_slice_outside_file_and_overlap_are_rejected(self):
        for wide in [False, True]:
            with self.subTest(wide=wide):
                data = bytearray(self.fat_binary([self.device_binary()], wide=wide))
                struct.pack_into(">Q" if wide else ">I", data, 16, (1 << 63) if wide else len(data) + 128)
                self.binaries[2].write_bytes(data)
                with self.assertRaisesRegex(ValueError, "slice exceeds file bounds"):
                    self.inspect()
        data = bytearray(self.fat_binary([self.device_binary(), self.device_binary()]))
        struct.pack_into(">I", data, 36, 128)
        self.binaries[2].write_bytes(data)
        with self.assertRaisesRegex(ValueError, "Overlapping"):
            self.inspect()

    def test_fat_declared_cpu_must_match_actual_slice(self):
        data = bytearray(self.fat_binary([self.device_binary()]))
        struct.pack_into(">I", data, 8, X64)
        self.binaries[2].write_bytes(data)
        with self.assertRaisesRegex(ValueError, "CPU declaration differs"):
            self.inspect()

    def test_load_commands_cannot_read_outside_fat_slice(self):
        data = bytearray(self.fat_binary([self.device_binary(), self.device_binary()]))
        struct.pack_into(">I", data, 20, 32)
        self.binaries[2].write_bytes(data)
        with self.assertRaisesRegex(ValueError, "load commands exceed slice bounds"):
            self.inspect()

    def test_malformed_platform_tool_table_is_rejected(self):
        data = bytearray(self.device_binary())
        struct.pack_into("<I", data, 52, 99)
        self.binaries[2].write_bytes(data)
        with self.assertRaisesRegex(ValueError, "build-tool table"):
            self.inspect()

    def test_document_sharing_and_file_provider_flags_enabled(self):
        info_plist_path = package.ROOT / "editor/ios/Runner/Info.plist"
        with info_plist_path.open("rb") as stream:
            plist = plistlib.load(stream)
        self.assertTrue(plist.get("UIFileSharingEnabled"), "UIFileSharingEnabled must be true for Files app visibility")
        self.assertTrue(plist.get("LSSupportsOpeningDocumentsInPlace"), "LSSupportsOpeningDocumentsInPlace must be true")
        self.assertNotIn("CFBundleDocumentTypes", plist, "No incoming document URL handler is installed")

    def test_compiled_app_exports_to_files_without_claiming_incoming_urls(self):
        self.inspect()
        for key in ("UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace"):
            with self.subTest(key=key):
                self.info[key] = False
                self.write_info()
                with self.assertRaisesRegex(ValueError, "Files"):
                    self.inspect()
                self.info[key] = True
        self.info["CFBundleDocumentTypes"] = [
            {"CFBundleTypeRole": "Editor", "LSItemContentTypes": ["public.image", "public.movie"]}
        ]
        self.write_info()
        with self.assertRaisesRegex(ValueError, "document"):
            self.inspect()

    def test_missing_current_location_reason_rejected(self):
        del self.info["NSLocationWhenInUseUsageDescription"]
        self.write_info()
        with self.assertRaisesRegex(ValueError, "location"):
            self.inspect()

    def test_mark_svg_and_brand_theme_color(self):
        svg_path = package.ROOT / "editor/branding/mark.svg"
        svg_content = svg_path.read_text(encoding="utf-8")
        self.assertIn("#0A84FF", svg_content.upper())
        self.assertIn("#1C1C1E", svg_content.upper())
        self.assertNotIn("#84E4C7", svg_content.upper(), "Legacy green theme must not be in mark.svg")

    def test_native_bridge_and_store_contracts(self):
        bridge_swift = (package.ROOT / "editor/ios/Runner/NativeMediaBridge.swift").read_text(encoding="utf-8")
        self.assertIn('case "shareFiles":', bridge_swift)
        self.assertIn('case "shareFilesBatch":', bridge_swift)
        self.assertIn('static func parseBatchItems(', bridge_swift)
        store_swift = (package.ROOT / "editor/ios/Runner/NativeSessionStore.swift").read_text(encoding="utf-8")
        self.assertIn('Processed Media', store_swift)
        self.assertIn('autoExportFolder', store_swift)

    def test_video_metadata_writer_csgm_qualification(self):
        writer_swift = (package.ROOT / "Sources/ProbeCore/VideoMetadataWriter.swift").read_text(encoding="utf-8")
        self.assertIn('"csgm"', writer_swift, "csgm box must be qualified in validateSampleTable")

    def test_photos_workflow_card_uses_shared_readable_light_and_dark_styles(self):
        app_dart = (package.ROOT / "editor/lib/editor_app.dart").read_text(encoding="utf-8")
        self.assertIn("0xFF132720", app_dart, "WorkflowNote background must be #132720")
        self.assertIn("0xFF224436", app_dart, "WorkflowNote border must be #224436")
        self.assertIn("0xFF84E4C7", app_dart, "WorkflowNote accent must be #84E4C7")
        self.assertIn("0xFFEAF5EE", app_dart, "Light WorkflowNote must have its own readable surface")
        self.assertIn("Theme.of(context).brightness == Brightness.dark", app_dart)
        form_dart = editor_form()
        self.assertIn("import 'editor_app.dart' show WorkflowNote;", form_dart)
        self.assertIn("WorkflowNote()", form_dart, "Post-processing guidance must reuse the qualified shared card")

    def test_batch_editing_navigation_and_queue_layout(self):
        ctrl_dart = (package.ROOT / "editor/lib/editor_controller.dart").read_text(encoding="utf-8")
        self.assertIn("bool isBatchMode", ctrl_dart)
        self.assertIn("void startBatchEditing()", ctrl_dart)
        self.assertIn("void exitBatchEditing()", ctrl_dart)
        app_dart = (package.ROOT / "editor/lib/editor_app.dart").read_text(encoding="utf-8")
        self.assertIn("controller.isBatchMode", app_dart)
        self.assertIn("key: const Key('backToHome')", app_dart)
        self.assertIn("tooltip: 'Back to Home'", app_dart)
        form_dart = editor_form()
        recovery = (package.ROOT / "editor/lib/workspace/batch_screen.dart").read_text(encoding="utf-8")
        self.assertIn("Retry failed files", form_dart)
        self.assertRegex(form_dart, r"final scope = _attemptedBatchIds\s*\.intersection\(controller\.batchSelection\)\s*\.difference\(_excluded\)")
        for action in ("retryFailures", "resumeWaiting"):
            self.assertIn(f"controller.{action}(only: scope)", form_dart)
            self.assertNotIn(f"controller.{action}()", form_dart)
        self.assertNotIn("controller.retryBatch()", form_dart)
        self.assertIn("controller.retryFile(item.sessionId)", recovery)
        self.assertIn("c.exportSelectedBatch(onlyReady: true)", recovery)

    def test_metadata_form_unconstrained_tab_and_camera_rows(self):
        form_dart = editor_form()
        self.assertNotIn("SizedBox(height: 460", form_dart, "Fixed 460px height barrier must be removed")
        selector = (package.ROOT / "editor/lib/workspace/camera_choices.dart").read_text(encoding="utf-8")
        self.assertIn("part 'workspace/camera_choices.dart';", form_dart)
        self.assertRegex(selector, r"(?m)^\s*constraints: const BoxConstraints\(minHeight: 52\.0\),$")
        camera = package.ROOT / "editor/lib/camera"
        browser = (camera / "profile_browser.dart").read_text(encoding="utf-8")
        self.assertIn("ProfileBrowser(", form_dart)
        self.assertIn("Select Camera Model", browser)
        self.assertIn("Search models and lenses", browser)
        self.assertIn("LensPicker(", form_dart)

    def test_lens_assets_are_in_the_device_archive_and_match_source(self):
        receipt = self.inspect()["lens_illustrations"]
        self.assertEqual(len(receipt), 2)
        for side in ("front", "rear"):
            file = self.catalog_packaged.parent / ("guide-" + side + "-hd.png")
            original = file.read_bytes()
            file.write_bytes(original + b"unexpected")
            with self.assertRaisesRegex(ValueError, "illustration"):
                self.inspect()
            file.write_bytes(original)

    def test_manifest_pins_flutter_engine_dart_sdk_and_archive_toolchain(self):
        flutter = {"frameworkRevision": package.FLUTTER_COMMIT, "frameworkVersion": "3.47.6",
                   "engineRevision": "692136cb6582dbfc5af3fb33c2515a069f2f66d0", "dartSdkVersion": "3.13.5"}
        archive = {"sdk": "iphoneos26.2", "xcode_build": "17C52"}
        package.validate_toolchain(flutter, archive)
        for key in flutter:
            with self.subTest(key=key), self.assertRaises(ValueError):
                package.validate_toolchain(dict(flutter, **{key:"changed"}), archive)
        for key in archive:
            with self.subTest(key=key), self.assertRaises(ValueError):
                package.validate_toolchain(flutter, dict(archive, **{key:"changed"}))
        alternate = {"sdk":"iphoneos18.5", "xcode_build":"16F6"}
        package.validate_toolchain(flutter, alternate, True)
        with self.assertRaises(ValueError):
            package.validate_toolchain(flutter, alternate)

    def test_selects_only_target_ios_runtime_and_available_phone(self):
        spec = importlib.util.spec_from_file_location("sim", Path(__file__).with_name("select-simulator.py"))
        sim = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sim)
        def phone(name, available=True):
            return {"name": name, "udid": name, "isAvailable": available}
        base = "com.apple.CoreSimulator.SimRuntime."
        state = {"devices": {base + "iOS-26-10": [phone("iPhone 17")],
                             base + "iOS-26-2": [phone("iPhone 15 Pro Max"), phone("iPhone SE (3rd generation)")],
                             base + "iOS-26-3": [phone("iPhone 17", False), phone("iPad Pro")],
                             base + "tvOS-26-2": [phone("iPhone 16")]}}
        self.assertEqual(sim.choose(state)[0], "iPhone 17")
        self.assertEqual(sim.choose(state, "26.2")[0], "iPhone SE (3rd generation)")
        with self.assertRaises(ValueError):
            sim.choose(state, "26.3")

    def test_simulator_ui_product_has_its_own_name_and_cannot_replace_the_app(self):
        sync = (package.ROOT / "scripts/editor-sync-project.rb").read_text(encoding="utf-8")
        settings = sync.split("ui.build_configurations.each do |configuration|", 1)[1].split("project.save", 1)[0]
        self.assertIn("'PRODUCT_NAME' => 'RunnerUITests'", settings)
        self.assertIn("'TEST_TARGET_NAME' => 'Runner'", settings)
        self.assertIn("'SUPPORTED_PLATFORMS' => 'iphonesimulator'", settings)
        self.assertIn("'SKIP_INSTALL' => 'YES'", settings)
        self.assertIn("saved_ui.build_configurations", sync)
        self.assertIn("scheme.add_test_target(ui)", sync)
        self.assertIn("scheme.add_build_target(ui, false)", sync)

    def test_simulator_channel_cannot_ship(self):
        binary = self.app / "Frameworks/App.framework/App"
        with binary.open("ab") as output:
            output.write(b"editor.qa.control.v1")
        with self.assertRaisesRegex(ValueError, "Simulator test control"):
            self.inspect()

    def test_simulator_photo_permission_controls_cannot_ship(self):
        binary = self.app / "Runner"
        original = binary.read_bytes()
        for marker in (b"--editor-qa-photos", b"editor.library."):
            with self.subTest(marker=marker):
                binary.write_bytes(original + marker)
                with self.assertRaisesRegex(ValueError, "Simulator test control"):
                    self.inspect()

    def test_disposable_library_is_simulator_only_and_required_on_hosted_ci(self):
        root = package.ROOT
        builder = (root / "scripts/build-editor-macos.sh").read_text(encoding="utf-8")
        delegate = (root / "editor/ios/Runner/AppDelegate.swift").read_text(encoding="utf-8")
        self.assertIn('"${EDITOR_CI_HOST:-}" == github-hosted', builder)
        self.assertIn("testDisposableLibraryAccess.*passed", builder)
        self.assertIn("testDisposablePhotosOriginalEditSaveAndReimport.*passed", builder)
        self.assertIn("EDITOR_FIXTURES_OK 12", builder)
        for segment in delegate.split("#if targetEnvironment(simulator) && EDITOR_DISPOSABLE_PHOTOS"):
            if "#endif" in segment:
                segment = segment.split("#endif", 1)[1]
            self.assertNotIn("PHPhotoLibrary", segment)
            self.assertNotIn("--editor-qa-photos", segment)

    def test_ui_tests_never_ship_and_os_floor_stays_compatible(self):
        bundle = self.app / "PlugIns/RunnerUITests.xctest"
        bundle.mkdir(parents=True)
        with self.assertRaisesRegex(ValueError, "Test bundles"):
            self.inspect()
        bundle.rmdir()
        self.info["MinimumOSVersion"] = "18.0"
        self.write_info()
        with self.assertRaisesRegex(ValueError, "deployment target"):
            self.inspect()

    def test_readback_is_opt_in_synthetic_and_required_for_all_output_kinds(self):
        root = Path(__file__).resolve().parent.parent
        builder = (root / "scripts/build-editor-macos.sh").read_text(encoding="utf-8")
        self.assertIn("EDITOR_SYNTHETIC_READBACK=1 swift test", builder)
        self.assertIn("for sample in jpeg heic png png-removed mov mov-removed mp4 mp4-removed;", builder)
        self.assertIn('[[ -s "$task_build/evidence/readback/$file" ]]', builder)
        writer = (root / "Tests/ProbeCoreTests/EditorReadbackSamples.swift").read_text(encoding="utf-8")
        self.assertIn('guard ProcessInfo.processInfo.environment["EDITOR_SYNTHETIC_READBACK"] == "1"', writer)
        self.assertIn('folder.resolvingSymlinksInPath()', writer)
        self.assertIn('options: .withoutOverwriting', writer)
        self.assertNotIn("EDITOR_SYNTHETIC_READBACK", (root / "Package.swift").read_text(encoding="utf-8"))
        for path in (root / "Sources").rglob("*.swift"):
            self.assertNotIn("EDITOR_SYNTHETIC_READBACK", path.read_text(encoding="utf-8"), path.name)

    def test_movie_fixtures_are_synthetic_test_only_and_pinned(self):
        spec = importlib.util.spec_from_file_location("movie_controls", package.ROOT / "scripts/editor-video-controls.py")
        controls = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controls)
        self.assertEqual(controls.BASE, package.ROOT / "build/editor-video-controls")
        self.assertTrue(controls.WHEEL.startswith("https://files.pythonhosted.org/"))
        for digest in (controls.WHEEL_HASH, controls.EXEC_HASH):
            with self.assertRaises(ValueError):
                controls.checked(b"altered", digest)
        script = (package.ROOT / "scripts/build-editor-macos.sh").read_text(encoding="utf-8")
        self.assertIn('python3 -I scripts/editor-video-controls.py', script)
        self.assertIn('export EDITOR_GENERATED_MOVIES=1', script)
        swift = (package.ROOT / "Tests/ProbeCoreTests/EditorReadbackSamples.swift").read_text(encoding="utf-8")
        self.assertIn("try WholeFileDigest.sha256(url) == expected", swift)
        for name in controls.CASES:
            self.assertIn('"' + name + '"', swift)
            self.assertIn(name, script)
        for folder in ("Sources", "editor/ios/Runner"):
            for path in (package.ROOT / folder).rglob("*.swift"):
                self.assertNotIn("EDITOR_GENERATED_MOVIES", path.read_text(encoding="utf-8"))

    def test_movie_generator_never_reads_media_or_replaces_a_previous_run(self):
        spec = importlib.util.spec_from_file_location("movie_controls", package.ROOT / "scripts/editor-video-controls.py")
        controls = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controls)
        observed = []

        def fake(args, **opts):
            observed.append(Path(args[-1]).name)
            if observed[-1] == "audio-first.mp4":
                self.assertEqual([args[i+1] for i,v in enumerate(args) if v == "-map"], ["1:a","0:v"])
                self.assertEqual(args[args.index("-ar")+1], "44100")
                self.assertEqual(args[args.index("-ac:a")+1], "2")
            for index, item in enumerate(args):
                if item == "-i":
                    self.assertEqual(args[index-2:index], ["-f", "lavfi"])
                    self.assertTrue(args[index+1].startswith(("testsrc2=", "aevalsrc=", "nullsrc=")))
            self.assertIn("-n", args)
            self.assertIn("-nostdin", args)
            self.assertTrue(opts["check"])
            self.assertLessEqual(opts["timeout"], 180)
            Path(args[-1]).write_bytes(b"synthetic" * 256)

        with tempfile.TemporaryDirectory() as scratch, patch.object(controls.subprocess, "run", side_effect=fake):
            folder = Path(scratch) / "new"
            controls.generate("ffmpeg", folder)
            self.assertEqual(observed, list(controls.CASES))
            self.assertTrue((folder / "fixtures.json").exists())
            with self.assertRaises(FileExistsError):
                controls.generate("ffmpeg", folder)
            self.assertEqual(len(observed), 6)

    def test_codemagic_ci_configuration(self):
        cm_path = package.ROOT / "codemagic.yaml"
        self.assertTrue(cm_path.exists(), "codemagic.yaml must exist at repository root")
        cm_text = cm_path.read_text(encoding="utf-8")
        self.assertIn("metadata-editor-ios:", cm_text)
        self.assertIn("mac_mini_m2", cm_text)
        self.assertIn("xcode: 16.4", cm_text)
        self.assertIn("flutter: 3.47.6", cm_text)
        self.assertIn("bash scripts/build-editor-macos.sh", cm_text)
        self.assertIn("build/editor/*.ipa", cm_text)
        self.assertIn("build/editor/evidence/**", cm_text)
        self.assertIn(".tools/flutter-3.47.6", cm_text)
        try:
            import yaml
            parsed = yaml.safe_load(cm_text)
            self.assertIn("workflows", parsed)
            self.assertIn("metadata-editor-ios", parsed["workflows"])
            wf = parsed["workflows"]["metadata-editor-ios"]
            self.assertEqual(wf["instance_type"], "mac_mini_m2")
            self.assertEqual(str(wf["environment"]["xcode"]), "16.4")
            self.assertEqual(str(wf["environment"]["flutter"]), "3.47.6")
        except ImportError:
            pass


if __name__ == "__main__":
    unittest.main()
