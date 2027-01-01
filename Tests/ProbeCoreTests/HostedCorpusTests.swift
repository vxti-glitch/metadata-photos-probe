// Swift 5.9 · HostedCorpusTests.swift · macOS test target, explicitly opted in on disposable QA workers.
#if EDITOR_REMOTE_CORPUS && os(macOS)
import Foundation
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
