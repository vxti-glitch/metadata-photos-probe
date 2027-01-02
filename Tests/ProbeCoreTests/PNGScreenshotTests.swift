import XCTest
import Foundation
import ImageIO
import CoreGraphics
@testable import ProbeCore

func pngDiagnostics(_ source: URL, _ output: URL, key: String) throws {
    // ImageIO synthesizes fields in more than one namespace. Print only
    // schema tokens and equality flags, never metadata or source keys.
    func properties(_ url: URL) throws -> [String: Any] {
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any])
    }
    let old = try properties(source)
    let new = try properties(output)
    for (label, id) in [
        ("png", kCGImagePropertyPNGDictionary), ("iptc", kCGImagePropertyIPTCDictionary),
        ("tiff", kCGImagePropertyTIFFDictionary), ("exif", kCGImagePropertyExifDictionary),
    ] {
        let left = (old[id as String] as? [String: Any]) ?? [String: Any]()
        let right = (new[id as String] as? [String: Any]) ?? [String: Any]()
        let fields = ["Author", "Copyright", "Description", "Title", "CreationTime",
                      "ModificationTime", "Software", "Comment", "Keywords", "DateTime",
                      "Artist", "ImageDescription", "Byline", "Caption/Abstract", "CopyrightNotice",
                      "Rating", "HostComputer", "Time", "DateCreated", "Source", "Disclaimer"]
        var others = 0
        for name in Set(left.keys).union(right.keys).sorted() {
            let a = left[name] as? NSObject, b = right[name] as? NSObject
            if a == b { continue }
            if fields.contains(name) {
                let code = name.replacingOccurrences(of: "/", with: "")
                print("QA_STATE delta-\(key)-\(label)-\(code)")
            } else { others += 1 }
        }
        if others > 0 { print("QA_STATE delta-\(key)-\(label)-other-\(others)") }
    }
}

/// Valid, metadata-free PNGs model screenshots instead of camera-origin EXIF.
/// Compressed scanlines are fixed synthetic RGB/RGBA/indexed pixels. The writer
/// must retain these bytes, transparency, color and resolution chunks exactly.
final class PNGScreenshotTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func hex(_ text: String) -> Data {
        let bytes = Array(text.utf8)
        return Data(stride(from: 0, to: bytes.count, by: 2).map {
            UInt8(String(decoding: bytes[$0..<$0 + 2], as: UTF8.self), radix: 16)!
        })
    }
    private func screenshot(colorType: UInt8, text: Bool = false) -> Data {
        var bytes = Data([137, 80, 78, 71, 13, 10, 26, 10])
        bytes += StillContainerMetadata.pngChunk("IHDR", Data([0,0,0,2,0,0,0,2,8,colorType,0,0,0]))
        bytes += StillContainerMetadata.pngChunk("sRGB", Data([0]))
        bytes += StillContainerMetadata.pngChunk("gAMA", StillContainerMetadata.n32(45455))
        bytes += StillContainerMetadata.pngChunk("pHYs", StillContainerMetadata.n32(11811) + StillContainerMetadata.n32(11811) + Data([1]))
        if colorType == 3 {
            bytes += StillContainerMetadata.pngChunk("PLTE", Data([255,0,0,0,0,255]))
            bytes += StillContainerMetadata.pngChunk("tRNS", Data([0,128]))
        }
        if text { bytes += StillContainerMetadata.pngChunk("tEXt", Data("Comment\0Synthetic screenshot".utf8)) }
        let payload = colorType == 2 ? hex("789c63f8cfc0c000c20cff8100001fee05fb") :
            colorType == 6 ? hex("789c63f8cf0004ff191a402418000036e00879") : hex("789c636060044200000c0003")
        // Split the valid zlib stream across two IDATs to exercise preservation
        // of chunk boundaries, rather than merely equivalent decoded pixels.
        bytes += StillContainerMetadata.pngChunk("IDAT", Data(payload.prefix(5)))
        bytes += StillContainerMetadata.pngChunk("IDAT", Data(payload.dropFirst(5)))
        bytes += StillContainerMetadata.pngChunk("IEND", Data())
        return bytes
    }
    private func profilePatch() -> MetadataPatch {
        MetadataPatch(values: [
            "make": .string("Apple"), "model": .string("iPhone 15 Pro"),
            "software": .string("17.5.1"), "hostComputer": .string("iPhone"),
            "lensMake": .string("Apple"), "lensModel": .string("Main Camera"),
            "iso": .number(400), "exposureTime": .number(1.0 / 120),
            "fNumber": .number(1.78), "focalLength": .number(6.765),
            "focalLength35mm": .number(24), "flash": .number(16), "meteringMode": .number(5),
            "dateTimeOriginal": .string("2026:04:05 06:07:08"),
            "createDate": .string("2026:04:05 06:07:08"), "modifyDate": .string("2026:04:05 06:07:08"),
            "offsetTime": .string("-04:00"), "offsetTimeOriginal": .string("-04:00"),
            "offsetTimeDigitized": .string("-04:00")
        ])
    }
    func testNoChangePngCopyAndCameraOnlyPathPreserveSamples() async throws {
        let source = folder.appendingPathComponent("source.png")
        let output = folder.appendingPathComponent("copy.png")
        let changed = folder.appendingPathComponent("camera.png")
        let bytes = screenshot(colorType: 6)
        try bytes.write(to: source)
        let copy = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: MetadataPatch())
        XCTAssertEqual(try Data(contentsOf: output), bytes)
        XCTAssertEqual(copy.integrity.status, .verified)
        let camera = CameraPatch(make: "Apple", model: "iPhone 15 Pro", lens: "Main Camera")
        let result = try await MetadataEngine.process(source: source, output: changed, patch: camera)
        // Legacy comparison does not parse opaque eXIf. Require the documented
        // limitation as well as complete byte evidence through the typed API.
        XCTAssertEqual(result.integrity.status, .incomplete)
        XCTAssertEqual(result.integrity.limitations.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.integrity.limitations.first).contains("Opaque PNG"))
        XCTAssertTrue(result.integrity.checks.allSatisfy { $0.status == .passed })
        let patch = MetadataPatch(values: [
            "make": .string(camera.make), "model": .string(camera.model),
            "lensModel": .string(try XCTUnwrap(camera.lens))
        ])
        let proof = try await MediaIntegrity.compareMetadata(source: source, output: changed,
            patch: patch, integrityPolicy: .allowAdditionalMetadataChanges)
        XCTAssertEqual(proof.status, .verified)
        XCTAssertTrue(proof.limitations.isEmpty)
        XCTAssertTrue(proof.checks.contains { $0.name == "new EXIF bytes" })
        XCTAssertTrue(proof.checks.allSatisfy { $0.status == .passed })
        let read = try await MetadataEngine.inspect(changed)
        XCTAssertEqual(read.metadata["make"], camera.make)
        XCTAssertEqual(read.metadata["model"], camera.model)
        XCTAssertEqual(read.metadata["lens"], camera.lens)
        XCTAssertEqual(try StillContainerMetadata.pngFingerprint(source), try StillContainerMetadata.pngFingerprint(changed))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testEditorScreenshotReadbackSamples() async throws {
        let input = folder.appendingPathComponent("test-source.png")
        let edited = folder.appendingPathComponent("test-edit.png")
        let removed = folder.appendingPathComponent("test-remove.png")
        try screenshot(colorType: 6).write(to: input)
        var patch = profilePatch()
        patch.values["make"] = .string("Example Imaging")
        patch.values["model"] = .string("Test Camera 2")
        patch.values["title"] = .string("Été")
        patch.values["comments"] = .string("検証")
        patch.values["rating"] = .number(4)
        try await EditorReadbackSamples.edit(input, edited, name: "png", patch: patch)
        try await EditorReadbackSamples.edit(edited, removed, name: "png-removed",
                                             patch: MetadataPatch(removals: ["make", "model", "title", "rating"]))
        let read = try await MetadataEngine.inspect(removed)
        XCTAssertEqual(read.metadata["comments"], "検証")
        XCTAssertEqual(read.metadata["iso"], "400")
    }

    func testFirstEXIFInsertionRecordsAllNewBytesWithoutChangingPixels() async throws {
        for type: UInt8 in [2, 3, 6] {
            let input = folder.appendingPathComponent("clean-\(type).png")
            let output = folder.appendingPathComponent("new-\(type).png")
            let bytes = screenshot(colorType: type)
            try bytes.write(to: input)
            var patch = profilePatch()
            patch.values["title"] = .string("検証")
            patch.values["comments"] = .string("Été")
            patch.values["whiteBalance"] = .number(1)
            patch.values["rating"] = .number(4)
            patch.values["exposureCompensation"] = .number(-0.5)
            let result = try await MetadataEngine.processMetadataPatch(source: input, output: output, patch: patch,
                                                                        integrityPolicy: .allowAdditionalMetadataChanges)
            XCTAssertEqual(result.integrity.status, .verified, "\(result.integrity)")
            XCTAssertTrue(result.integrity.limitations.isEmpty)
            XCTAssertTrue(result.integrity.checks.allSatisfy { $0.status == .passed })
            XCTAssertTrue(result.integrity.checks.contains { $0.name == "new EXIF bytes" })
            XCTAssertEqual(try Data(contentsOf: input), bytes)
            let second = folder.appendingPathComponent("repeat-\(type).png")
            let change = MetadataPatch(values: ["iso": .number(120)])
            let replacement = try await MetadataEngine.processMetadataPatch(source: output, output: second, patch: change,
                                                                               integrityPolicy: .allowAdditionalMetadataChanges)
            XCTAssertEqual(replacement.integrity.status, .incomplete)
            XCTAssertFalse(replacement.integrity.limitations.isEmpty)
        }
    }

    func testConcurrentEditorsProduceExactlyOneVerifiedCopy() async throws {
        let input = folder.appendingPathComponent("original.png")
        let output = folder.appendingPathComponent("only-one.png")
        // A large private ancillary chunk makes reads overlap even on a two-core host.
        var original = screenshot(colorType: 6)
        original.insert(contentsOf: StillContainerMetadata.pngChunk("qaTs", Data(repeating: 0, count: 262144)), at: 33)
        try original.write(to: input)
        let results = await withTaskGroup(of: String.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let value = "Editor \(index)"
                    let patch = MetadataPatch(values: ["artist": .string(value)])
                    do {
                        let result = try await MetadataEngine.processMetadataPatch(source: input,
                            output: output, patch: patch, integrityPolicy: .allowAdditionalMetadataChanges)
                        guard result.integrity.status == .verified, result.outputURL == output,
                              result.outputInspection.metadata["artist"] == value else { return "invalid" }
                        return value
                    } catch ProbeError.outputExists {
                        return "occupied"
                    } catch {
                        return "unexpected"
                    }
                }
            }
            var results = [String]()
            for await value in group { results.append(value) }
            return results
        }
        let winners = results.filter { $0.hasPrefix("Editor ") }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(results.filter { $0 == "occupied" }.count, 15)
        let final = try await MetadataEngine.inspect(output)
        XCTAssertEqual(final.metadata["artist"], winners.first)
        XCTAssertEqual(try StillContainerMetadata.pngFingerprint(input), try StillContainerMetadata.pngFingerprint(output))
        XCTAssertEqual(try Data(contentsOf: input), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["only-one.png", "original.png"])
    }

    func testConcurrentChecksUseCurrentFileSizeAtReopen() throws {
        let file = folder.appendingPathComponent("again.png")
        let original = screenshot(colorType: 6)
        let alternate = screenshot(colorType: 6, text: true)
        try original.write(to: file)
        let first = try StillContainerMetadata.layout(file, kind: .png)
        XCTAssertFalse(first.competingMetadata)
        _ = try file.resourceValues(forKeys: [.fileSizeKey])
        try alternate.write(to: file)
        let updated = try StillContainerMetadata.layout(file, kind: .png)
        XCTAssertTrue(updated.competingMetadata)
        try (alternate + Data([0])).write(to: file)
        XCTAssertThrowsError(try StillContainerMetadata.layout(file, kind: .png))
    }

    private func textEdit(_ source: URL, _ output: URL, _ patch: MetadataPatch,
                          _ action: String, _ policy: IntegrityPolicy = .strict) async throws -> ProcessingResult {
        do {
            return try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: patch,
                                                                 integrityPolicy: policy)
        } catch ProbeError.integrityMismatch(let names) {
            // Rebuild a separate test copy after the failed transaction cleaned its own output.
            try StillContainerMetadata.write(source: source, output: output, kind: .png, patch: patch)
            let checks = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: patch,
                                                                 integrityPolicy: policy)
            for issue in checks.checks where issue.status == .failed {
                let signal: String
                switch issue.name {
                case "ImageIO non-target properties": signal = "properties"
                case "new EXIF bytes": signal = "new-exif"
                case "retained embedded metadata": signal = "retained"
                case "requested metadata": signal = "requested"
                default: signal = issue.name.hasPrefix("ImageIO target") ? "image-target" : "other"
                }
                print("QA_FAIL text-\(action)-\(signal)")
            }
            try pngDiagnostics(source, output, key: action)
            // Keep the test red but allow all independent groups to run.
            XCTFail("Unexpected PNG result on \(action) \(names)")
            return ProcessingResult(outputURL: output, sourceInspection: try await MetadataEngine.inspect(source),
                                    outputInspection: try await MetadataEngine.inspect(output), integrity: checks)
        }
    }

    func testTextMirrorsAllowSelectedWritesReplacementAndRemoval() async throws {
        let input = folder.appendingPathComponent("base.png")
        let bytes = screenshot(colorType: 6)
        try bytes.write(to: input)
        let names = ["artist", "copyright", "description", "software"]
        for group in names.map({ [$0] }) + [names] {
            let file = folder.appendingPathComponent(UUID().uuidString + ".png")
            let changed = folder.appendingPathComponent(UUID().uuidString + ".png")
            let removed = folder.appendingPathComponent(UUID().uuidString + ".png")
            var edit = MetadataPatch()
            for name in group { edit.values[name] = .string("First") }
            let label = group.count == 1 ? group[0] : "combined"
            let first = try await textEdit(input, file, edit, "add-\(label)", .allowAdditionalMetadataChanges)
            XCTAssertEqual(first.integrity.status, .verified)
            for name in group {
                XCTAssertEqual(first.outputInspection.metadata[name], "First")
                edit.values[name] = .string("Second")
            }
            let next = try await textEdit(file, changed, edit, "replace-\(label)")
            let cleared = try await textEdit(changed, removed, MetadataPatch(removals: group), "clear-\(label)")
            for name in group {
                XCTAssertEqual(next.outputInspection.metadata[name], "Second")
                XCTAssertNil(cleared.outputInspection.metadata[name])
            }
            for target in [file, changed, removed] {
                XCTAssertEqual(try StillContainerMetadata.pngFingerprint(input),
                               try StillContainerMetadata.pngFingerprint(target))
            }
        }
        XCTAssertEqual(try Data(contentsOf: input), bytes)
    }

    func testMirrorRecognitionRequiresSingleExactStoredCaptionWithoutOtherSources() throws {
        let input = folder.appendingPathComponent("source.png")
        let edited = folder.appendingPathComponent("edited.png")
        let extra = folder.appendingPathComponent("additional.png")
        try screenshot(colorType: 6).write(to: input)
        let patch = MetadataPatch(values: ["description": .string("Example")])
        try StillContainerMetadata.write(source: input, output: edited, kind: .png, patch: patch)
        var bytes = try Data(contentsOf: edited)
        bytes.insert(contentsOf: StillContainerMetadata.pngChunk("iTXt", Data("Title\0\0\0\0\0Caption".utf8)), at: 33)
        try bytes.write(to: extra)

        let caption = kCGImagePropertyIPTCCaptionAbstract as String
        let iptc = kCGImagePropertyIPTCDictionary as String
        func after(_ value: Any, _ file: URL, _ text: String = "Example", tiff: String? = nil) -> [String: Any]? {
            var fields: [String: Any] = [
                iptc: [caption: value, "Headline": "Keep"],
                kCGImagePropertyPNGDictionary as String: ["Description": text],
            ]
            if let tiff { fields[kCGImagePropertyTIFFDictionary as String] = ["ImageDescription": tiff] }
            return MediaIntegrity.removingDerivedCaption(fields, url: file, kind: .png)[iptc] as? [String: Any]
        }
        XCTAssertNil(after("Example", edited)?[caption])
        XCTAssertNil(after(["Example"], edited, tiff: "Example")?[caption])
        XCTAssertEqual(after("Example", edited)?["Headline"] as? String, "Keep")
        XCTAssertNotNil(after("Other", edited)?[caption])
        XCTAssertNotNil(after(["Example", "Other"], edited)?[caption])
        XCTAssertNotNil(after("Other", edited, "Other")?[caption])
        XCTAssertNotNil(after("Example", edited, tiff: "Other")?[caption])
        XCTAssertNotNil(after("Example", input)?[caption])
        XCTAssertNotNil(after("Example", extra)?[caption])
    }

    func testTextMirrorsDoNotHideOtherPropertiesOrChangedTextChunks() async throws {
        let input = folder.appendingPathComponent("base.png")
        let edited = folder.appendingPathComponent("edited.png")
        let altered = folder.appendingPathComponent("altered.png")
        try screenshot(colorType: 6).write(to: input)
        let artist = MetadataPatch(values: ["artist": .string("First")])
        try StillContainerMetadata.write(source: input, output: edited, kind: .png, patch: artist)
        try StillContainerMetadata.write(source: edited, output: altered, kind: .png,
                                         patch: MetadataPatch(values: ["software": .string("New"), "artist": .string("Other")]))
        let comparison = try await MediaIntegrity.compareMetadata(source: edited, output: altered,
                                                                  patch: MetadataPatch(values: ["software": .string("New")]))
        XCTAssertEqual(comparison.status, .mismatch)
        XCTAssertTrue(comparison.checks.contains { $0.name == "ImageIO non-target properties" && $0.status == .failed })
        let extra = folder.appendingPathComponent("competing.png")
        var bytes = try Data(contentsOf: edited)
        bytes.insert(contentsOf: StillContainerMetadata.pngChunk("tEXt", Data("Author\0Extra".utf8)), at: 33)
        try bytes.write(to: extra)
        _ = try StillContainerMetadata.layout(extra, kind: .png)
        let changed = try await MediaIntegrity.compareMetadata(source: input, output: extra, patch: artist,
                                                               integrityPolicy: .allowAdditionalMetadataChanges)
        XCTAssertEqual(changed.status, .mismatch)
        XCTAssertTrue(changed.checks.contains { $0.name == "PNG compressed pixels and non-target chunks" && $0.status == .failed })
    }

    func testNewEXIFOnlyQualifiesFullyAccountedChanges() throws {
        var patch = profilePatch()
        patch.values["title"] = .string("測試")
        patch.values["comments"] = .string("ABC")
        patch.values["author"] = .string("Author")
        patch.values["keywords"] = .string("A; B")
        patch.values["rating"] = .number(4)
        patch.values["description"] = .string("Synthetic")
        patch.values["artist"] = .string("Editor")
        patch.values["copyright"] = .string("Test")
        patch.values["whiteBalance"] = .number(1)
        patch.values["exposureCompensation"] = .number(-0.125)
        patch.values["latitude"] = .number(-12.345)
        patch.values["longitude"] = .number(0)
        patch.values["imageDirection"] = .number(359.125)
        patch.values["altitude"] = .number(-25.5)
        XCTAssertEqual(Set(patch.values.keys), Set(MetadataPatch.supportedKeys(for: .png)))
        let data = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: patch)
        XCTAssertTrue(NewExifEvidence.matches(data, patch: patch))
        for key in patch.values.keys {
            var missing = patch
            missing.values.removeValue(forKey: key)
            XCTAssertFalse(NewExifEvidence.matches(data, patch: missing), key)
        }
        var north = patch
        north.values["latitude"] = .number(12.345)
        XCTAssertFalse(NewExifEvidence.matches(data, patch: north))
        var west = patch
        west.values["longitude"] = .number(-1.25)
        XCTAssertFalse(NewExifEvidence.matches(data, patch: west))
        XCTAssertFalse(NewExifEvidence.matches(data + Data([1]), patch: patch))
        var hidden = data
        hidden[8] = 1
        XCTAssertFalse(NewExifEvidence.matches(hidden, patch: patch))
        var dangling = data
        dangling[dangling.count - 4] = 8
        XCTAssertFalse(NewExifEvidence.matches(dangling, patch: patch))
        var altered = data
        let make = try XCTUnwrap(data.range(of: Data("Apple\0".utf8)))
        altered[make.lowerBound] ^= 1
        XCTAssertFalse(NewExifEvidence.matches(altered, patch: patch))
        for count in [0, 1, 2, 4, 8, 16, 32, data.count / 2, data.count - 1] {
            XCTAssertFalse(NewExifEvidence.matches(Data(data.prefix(count)), patch: patch))
        }
        let cleared = MetadataPatch(values: ["iso": .number(160)], removals: ["lensMake", "latitude", "longitude", "model"])
        XCTAssertTrue(NewExifEvidence.matches(try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: cleared), patch: cleared))
    }

    func testUnrequestedFieldAndNonEXIFBytesBlockNewInsertionProof() async throws {
        let input = folder.appendingPathComponent("src.png")
        let changed = folder.appendingPathComponent("more.png")
        try screenshot(colorType: 6).write(to: input)
        let patch = MetadataPatch(values: ["model": .string("Test Camera")])
        var other = patch
        other.values["author"] = .string("Another field")
        try StillContainerMetadata.write(source: input, output: changed, kind: .png, patch: other)
        XCTAssertEqual(try NewExifEvidence.check(source: input, output: changed, kind: .png, patch: patch), .mismatch)
        let report = try await MediaIntegrity.compareMetadata(source: input, output: changed, patch: patch,
                                                              integrityPolicy: .allowAdditionalMetadataChanges)
        XCTAssertEqual(report.status, .mismatch)
        XCTAssertTrue(report.checks.contains { $0.name == "new EXIF bytes" && $0.status == .failed })
        let different = folder.appendingPathComponent("different.png")
        try screenshot(colorType: 2).write(to: different)
        XCTAssertEqual(try NewExifEvidence.check(source: different, output: changed, kind: .png, patch: other), .mismatch)
        let text = folder.appendingPathComponent("text.png")
        try screenshot(colorType: 6, text: true).write(to: text)
        XCTAssertEqual(try NewExifEvidence.check(source: text, output: changed, kind: .png, patch: other), .outsideScope)
    }

    func testMetadataFreeRGBRGBAAndPaletteScreenshotsAcceptFullProfileWithoutConversion() async throws {
        for colorType in [UInt8(2), 6, 3] {
            let source = folder.appendingPathComponent("screenshot-\(colorType).png")
            let output = folder.appendingPathComponent("IMG_000\(colorType).PNG")
            let original = screenshot(colorType: colorType)
            try original.write(to: source)
            XCTAssertNil(try StillContainerMetadata.layout(source, kind: .png).exif)
            let imageSource = try XCTUnwrap(CGImageSourceCreateWithURL(source as CFURL, nil))
            let originalImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
            XCTAssertEqual(originalImage.width, 2); XCTAssertEqual(originalImage.height, 2)
            let result = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: profilePatch())
            try profilePatch().validateReadback(result.outputInspection)
            XCTAssertEqual(result.outputInspection.kind, .png)
            XCTAssertEqual(result.outputInspection.structure, result.sourceInspection.structure)
            XCTAssertFalse(result.integrity.checks.contains { $0.status == .failed }, "\(result.integrity.checks)")
            XCTAssertEqual(result.integrity.status, .incomplete, "Opaque TIFF qualification remains disclosed")
            XCTAssertEqual(try StillContainerMetadata.pngFingerprint(source), try StillContainerMetadata.pngFingerprint(output))
            XCTAssertEqual(try Data(contentsOf: source), original)
            let editedSource = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
            let editedImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(editedSource, 0, nil))
            XCTAssertEqual(editedImage.alphaInfo, originalImage.alphaInfo)
            XCTAssertEqual(editedImage.bitsPerComponent, originalImage.bitsPerComponent)
        }
    }
    func testScreenshotTextChunksSurviveProfileAddAndSafeRemovalRemainsExplicit() async throws {
        let source = folder.appendingPathComponent("screenshot.png"), output = folder.appendingPathComponent("edited.png")
        let original = screenshot(colorType: 6, text: true)
        try original.write(to: source)
        let result = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: profilePatch())
        XCTAssertFalse(result.integrity.checks.contains { $0.status == .failed })
        XCTAssertEqual(try StillContainerMetadata.pngFingerprint(source), try StillContainerMetadata.pngFingerprint(output))
        let scrubbed = folder.appendingPathComponent("scrubbed.png")
        do {
            _ = try await MetadataEngine.processMetadataPatch(source: output, output: scrubbed, patch: MetadataPatch(removals: ["software"]))
            XCTFail("Opaque text copies must not be advertised as scrubbed")
        } catch ProbeError.unsupported { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: scrubbed.path))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
    func testScreenshotSelectedRemovalPreservesTransparencyAndRetainedFields() async throws {
        let source = folder.appendingPathComponent("screenshot.png"), edited = folder.appendingPathComponent("edited.png"), removed = folder.appendingPathComponent("removed.png")
        let original = screenshot(colorType: 6)
        try original.write(to: source)
        _ = try await MetadataEngine.processMetadataPatch(source: source, output: edited, patch: profilePatch())
        let result = try await MetadataEngine.processMetadataPatch(source: edited, output: removed, patch: MetadataPatch(removals: ["iso", "lensModel", "software", "dateTimeOriginal"]))
        XCTAssertNil(result.outputInspection.metadata["iso"])
        XCTAssertNil(result.outputInspection.metadata["lensModel"])
        XCTAssertEqual(result.outputInspection.metadata["model"], "iPhone 15 Pro")
        XCTAssertEqual(try StillContainerMetadata.pngFingerprint(source), try StillContainerMetadata.pngFingerprint(removed))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
