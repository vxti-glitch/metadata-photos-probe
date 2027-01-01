// Swift 5.9 · HostedCorpusTests.swift · macOS test target, explicitly opted in on disposable QA workers.
#if EDITOR_REMOTE_CORPUS && os(macOS)
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ProbeCore

final class HostedCorpusTests: XCTestCase {
    private struct Manifest: Decodable {
        struct Item: Decodable {
            let id: String
            let file: String
            let bytes: Int
            let sha256: String
        }
        let cases: [Item]
    }

    private struct Report: Encodable {
        let id: String
        let outcome: String
        let source: String
        let output: String?
        let kind: String?
        let patch: MetadataPatch?
        let elapsedMS: Double
    }

    private func category(_ error: Error) -> String {
        guard let problem = error as? ProbeError else { return "unexpected" }
        switch problem {
        case .unsupported: return "unsupported"
        case .malformed: return "malformed"
        case .integrityMismatch: return "mismatch"
        case .readbackFailed: return "readback"
        default: return "unexpected"
        }
    }

    private struct FieldCase: Decodable {
        let id: String
        let original: String
        let kind: String
        let edits: [MetadataPatch]
    }

    // Build one additional HEIC fixture with ImageIO, including orientation and a
    // populated EXIF item. Run with a .heif suffix as well to exercise detection.
    private func makePhoto(_ url: URL) throws {
        let width = 576, height = 320
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: color,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        image.setFillColor(CGColor(red: 0.16, green: 0.58, blue: 0.3, alpha: 1))
        image.fill(CGRect(x: 0, y: 0, width: 576, height: 320))
        image.setFillColor(CGColor(red: 0.85, green: 0.2, blue: 0.25, alpha: 1))
        image.fill(CGRect(x: 20, y: 60, width: 310, height: 120))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 1, nil))
        let properties: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFMake as String: "Lab Camera"],
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifFNumber as String: 2.8],
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.makeImage()), properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ProbeError.writeFailed("HEIC encoder") }
    }

    func testIndividualScreenshotFields() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EDITOR_CI_HOST"] == "github-hosted")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/qa-private")
        let folder = root.appendingPathComponent("fixtures")
        let files = root.appendingPathComponent("field-only")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: false)
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        let table = try JSONDecoder().decode([FieldCase].self, from: Data(contentsOf: root.appendingPathComponent("requests.json")))
        let plan = try XCTUnwrap(table.first { $0.kind == "png" })
        let item = try XCTUnwrap(manifest.cases.first { $0.id == plan.original })
        let input = folder.appendingPathComponent(item.file)
        XCTAssertEqual(try WholeFileDigest.sha256(input), item.sha256)
        let first = try XCTUnwrap(plan.edits.first)
        let fields = Set(MetadataPatch.supportedKeys(for: .png))
        XCTAssertEqual(Set(first.values.keys), fields)
        for key in fields.sorted() {
            let patch = MetadataPatch(values: [key: try XCTUnwrap(first.values[key])])
            let copy = files.appendingPathComponent(key + ".png")
            try StillContainerMetadata.write(source: input, output: copy, kind: .png, patch: patch)
            let r = try await MediaIntegrity.compareMetadata(source: input, output: copy,
                                                            patch: patch, integrityPolicy: .allowAdditionalMetadataChanges)
            for issue in r.checks where issue.status == .failed {
                let code: String
                switch issue.name {
                case "ImageIO non-target properties": code = "properties"
                case "new EXIF bytes": code = "new-exif"
                case "image presentation": code = "presentation"
                case "requested metadata": code = "requested"
                case "exposed embedded location": code = "location"
                default: code = issue.name.hasPrefix("ImageIO target") ? "image-target" : "other"
                }
                print("QA_FAIL single-\(key)-\(code)")
            }
            if r.status == .mismatch { try pngDiagnostics(input, copy, key: key) }
            XCTAssertNotEqual(r.status, .mismatch, key)
            try patch.validateReadback(try await MetadataEngine.inspect(copy))
        }
        XCTAssertEqual(try WholeFileDigest.sha256(input), item.sha256)
        print("QA_CHECK PNG-isolated-\(fields.count)")
    }

    func testEveryDeclaredFieldThroughRepeatedFileTransactions() async throws {
        try await verifyTransactions(boundaries: false)
    }

    func testNumericAndTextBoundariesOnUnmodifiedSources() async throws {
        try await verifyTransactions(boundaries: true)
    }

    private func verifyTransactions(boundaries: Bool) async throws {
        let label = boundaries ? "edge" : "full"
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EDITOR_CI_HOST"] == "github-hosted")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/qa-private")
        let folder = root.appendingPathComponent("fixtures")
        let files = root.appendingPathComponent(boundaries ? "edge-edits" : "field-edits")
        let fm = FileManager.default
        try fm.createDirectory(at: files, withIntermediateDirectories: false)
        let nativePhoto = files.appendingPathComponent("chart.heif")
        try makePhoto(nativePhoto)
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        let table = try JSONDecoder().decode([FieldCase].self, from: Data(contentsOf: root.appendingPathComponent(boundaries ? "edge-requests.json" : "requests.json")))
        XCTAssertEqual(table.count, 5)
        var reports: [Report] = []
        for entry in table {
            let input: URL
            if entry.original == "H01" {
                input = nativePhoto
                let image = try XCTUnwrap(CGImageSourceCreateWithURL(input as CFURL, nil))
                let uti = CGImageSourceGetType(image) as String?
                let selected = uti == UTType.heif.identifier ? "generic" : uti == UTType.heic.identifier ? "coded" : "other"
                print("QA_CHECK \(label)-heif-\(selected)")
            } else {
                let item = try XCTUnwrap(manifest.cases.first { $0.id == entry.original })
                input = folder.appendingPathComponent(item.file)
                XCTAssertEqual(try WholeFileDigest.sha256(input), item.sha256)
            }
            var source = input
            let initialHash = try WholeFileDigest.sha256(input)
            let before = try await MetadataEngine.inspect(input)
            let allowed = Set(MetadataPatch.supportedKeys(for: before.kind))
            XCTAssertEqual(before.kind.rawValue, entry.kind)
            guard entry.edits.count == 4 else { return XCTFail("Wrong transaction count") }
            if boundaries {
                let numeric = allowed.intersection(MetadataPatch.numericRanges.keys)
                for field in numeric {
                    let limits = try XCTUnwrap(MetadataPatch.numericRanges[field])
                    XCTAssertEqual(entry.edits[0].values[field]?.number, limits.lowerBound, field)
                    XCTAssertEqual(entry.edits[1].values[field]?.number, limits.upperBound, field)
                    XCTAssertNotNil(entry.edits[2].values[field]?.number, field)
                }
                XCTAssertEqual(entry.edits[3].values["comments"]?.text.utf8.count, 1024)
            } else {
                XCTAssertEqual(Set(entry.edits.flatMap { $0.values.keys }), allowed, entry.id)
                XCTAssertEqual(Set(entry.edits.flatMap(\.removals)), allowed, entry.id)
            }
            for (step, patch) in entry.edits.enumerated() {
                let id = "\(entry.id)-\(step)"
                let hash = try WholeFileDigest.sha256(source)
                let out = files.appendingPathComponent(id + "." + entry.kind)
                let start = ContinuousClock.now
                do {
                    let edit = try await MetadataEngine.processMetadataPatch(
                        source: source, output: out, patch: patch, integrityPolicy: .allowAdditionalMetadataChanges)
                    try patch.validateReadback(edit.outputInspection)
                    XCTAssertEqual(edit.outputInspection.kind, before.kind, id)
                    XCTAssertNotEqual(edit.integrity.status, .mismatch, id)
                    XCTAssertTrue(edit.integrity.checks.contains { $0.name == "requested metadata" && $0.status == .passed }, id)
                    XCTAssertFalse(edit.integrity.checks.contains { $0.status == .failed }, id)
                    XCTAssertEqual(try WholeFileDigest.sha256(source), hash, id)
                    let outputHash = try WholeFileDigest.sha256(out)
                    XCTAssertNotEqual(hash, outputHash, id)
                    let d = start.duration(to: .now).components
                    reports.append(Report(id: id, outcome: edit.integrity.status.rawValue, source: hash,
                                          output: outputHash, kind: entry.kind, patch: patch,
                                          elapsedMS: Double(d.seconds)*1000 + Double(d.attoseconds)/1e15))
                    print("QA_CHECK \(label)-\(id)-\(edit.integrity.status.rawValue)")
                    if !boundaries { source = out }
                } catch {
                    let reason = category(error)
                    print("QA_STATE \(label)-\(id)-\(reason)")
                    // Only field names from the static schema are eligible for diagnostic evidence.
                    let message = String(describing: error)
                    for key in allowed.sorted() where message.contains(key) { print("QA_STATE field-\(key)") }
                    XCTFail("Field transaction \(id) failed at \(reason)")
                    XCTAssertFalse(fm.fileExists(atPath: out.path), id)
                    guard boundaries || step == 0 else { break }
                    var visitedLocation = false
                    let location: Set<String> = ["latitude", "longitude", "altitude"]
                    for key in patch.values.keys.sorted() {
                        let isLocation = location.contains(key)
                        if isLocation && visitedLocation { continue }
                        if isLocation { visitedLocation = true }
                        let selected = isLocation ? location : Set([key])
                        let single = MetadataPatch(values: patch.values.filter { selected.contains($0.key) })
                        let sample = root.appendingPathComponent("unit-\(id)-\(key).\(entry.kind)")
                        do {
                            let isolated = try await MetadataEngine.processMetadataPatch(
                                source: input, output: sample, patch: single,
                                integrityPolicy: .allowAdditionalMetadataChanges)
                            try single.validateReadback(isolated.outputInspection)
                        } catch {
                            print("QA_STATE isolated-\(id)-\(key)-\(category(error))")
                        }
                    }
                    if !boundaries { break }
                }
            }
            XCTAssertEqual(try WholeFileDigest.sha256(input), initialHash)
        }
        try JSONEncoder().encode(reports).write(to: root.appendingPathComponent(boundaries ? "edge-results.json" : "field-results.json"), options: .withoutOverwriting)
        XCTAssertEqual(reports.count, 20)
    }

    func testFileTransactionsAcrossIndependentFormats() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/qa-private")
        let folder = root.appendingPathComponent("fixtures")
        let outputs = root.appendingPathComponent("results")
        let fm = FileManager.default
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EDITOR_CI_HOST"] == "github-hosted")
        XCTAssertFalse(fm.fileExists(atPath: outputs.path))
        try fm.createDirectory(at: outputs, withIntermediateDirectories: false)
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        let images: Set<String> = ["J00","J02","J48","J01","JRX","JTH","S00","S16","S01","S11","SAA","S25","CX1"]
        let movies: Set<String> = ["V20","V44","V10","V00","V02","V90","V4K"]
        let invalid: Set<String> = ["CB1","CJ1","CS1","CX0","CX2","DX1","VFRG","W01","T01"]
        let expected = images.union(movies).union(invalid)
        XCTAssertEqual(manifest.cases.count, 34)
        var reports: [Report] = []
        for item in manifest.cases where expected.contains(item.id) {
            let current = item.id
            let file = folder.appendingPathComponent(item.file)
            let attrs = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard file.standardizedFileURL.path.hasPrefix(folder.path + "/"),
                  file.standardizedFileURL.path == file.resolvingSymlinksInPath().standardizedFileURL.path,
                  attrs.isRegularFile == true, attrs.fileSize == item.bytes,
                  (0...32_000_000).contains(item.bytes),
                  try WholeFileDigest.sha256(file) == item.sha256 else {
                return XCTFail("Input changed")
            }
            let still = images.contains(current)
            // CX1 uses PNG bytes under an MP4 suffix. Identify by content.
            let kind = still ? (current.hasPrefix("J") ? "jpeg" : "png") : file.pathExtension.lowercased()
            let out = outputs.appendingPathComponent(current + "." + kind)
            let patch = MetadataPatch(values: [
                "make": .string("Apple"), "model": .string("iPhone 15 Pro Max"),
                "iso": .number(357), "exposureTime": .number(1.0/60),
                "lensModel": .string("iPhone 15 Pro Max back triple camera 6.765mm f/1.78"),
                "fNumber": .number(1.78), "focalLength35mm": .number(24)
            ])
            let begin = ContinuousClock.now
            func elapsed() -> Double {
                let d = begin.duration(to: .now).components
                return Double(d.seconds)*1000 + Double(d.attoseconds)/1e15
            }
            do {
                let result = try await MetadataEngine.processMetadataPatch(
                    source: file, output: out, patch: patch, integrityPolicy: .allowAdditionalMetadataChanges
                )
                XCTAssertFalse(invalid.contains(current), "Accepted unsupported \(current)")
                XCTAssertEqual(result.sourceInspection.kind.rawValue, kind, current)
                XCTAssertEqual(result.outputInspection.kind, result.sourceInspection.kind, current)
                XCTAssertNotEqual(result.integrity.status, .mismatch, current)
                XCTAssertTrue(result.integrity.checks.contains { $0.name == "requested metadata" && $0.status == .passed }, current)
                XCTAssertFalse(result.integrity.checks.contains { $0.status == .failed }, current)
                if movies.contains(current) { XCTAssertEqual(result.integrity.status, .incomplete, current) }
                try patch.validateReadback(result.outputInspection)
                let hash = try WholeFileDigest.sha256(out)
                XCTAssertNotEqual(item.sha256, hash, current)
                reports.append(Report(id: current, outcome: result.integrity.status.rawValue, source: item.sha256,
                                      output: hash, kind: kind, patch: patch, elapsedMS: elapsed()))
                print("QA_CHECK edit-\(current)-\(result.integrity.status.rawValue)")
            } catch {
                let reason = category(error)
                print("QA_STATE reject-\(current)-\(reason)")
                XCTAssertTrue(invalid.contains(current), "Unexpected rejection at \(current)")
                XCTAssertTrue(["unsupported", "malformed", "mismatch", "readback"].contains(reason), current)
                XCTAssertFalse(fm.fileExists(atPath: out.path), "Partial copy at \(current)")
                reports.append(Report(id: current, outcome: reason, source: item.sha256,
                                      output: nil, kind: nil, patch: nil, elapsedMS: elapsed()))
            }
            XCTAssertEqual(try WholeFileDigest.sha256(file), item.sha256, "Changed input \(current)")
        }
        XCTAssertEqual(Set(reports.map(\.id)),expected)
        XCTAssertEqual(reports.count,expected.count)
        try JSONEncoder().encode(reports).write(to: root.appendingPathComponent("transactions.json"), options: .withoutOverwriting)
    }
}
#endif
