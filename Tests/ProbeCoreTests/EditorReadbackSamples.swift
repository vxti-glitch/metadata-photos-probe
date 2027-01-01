// Swift 5.9 · EditorReadbackSamples.swift · XCTest on macOS · synthetic samples only
import Foundation
import XCTest
@testable import ProbeCore

/// Actual metadata editor output for a second implementation to read. This file
/// belongs only to the test target. It never inspects files from outside a test.
enum EditorReadbackSamples {
    struct Record: Encodable {
        let name: String
        let sourceSHA256: String
        let copySHA256: String
        let expected: MetadataPatch
        let status: IntegrityStatus
        let checks: [IntegrityCheck]
        let limitations: [String]
        let elapsedMilliseconds: Double
    }

    static func generatedMovies() throws -> [URL] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("build/editor-video-controls", isDirectory: true)
        let files = ["portrait20.mp4", "variable44.mp4", "two-tracks.mp4", "pq10.mov", "prores.mov", "audio-first.mp4"]
        let manifest = folder.appendingPathComponent("fixtures.json")
        guard manifest.standardizedFileURL.path == manifest.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw ProbeError.invalidPatch
        }
        let hashes = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: manifest))
        guard Set(files) == Set(hashes.keys) else { throw ProbeError.invalidPatch }
        return try files.map { file in
            let url = folder.appendingPathComponent(file)
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path,
                  info.isRegularFile == true, let size = info.fileSize, size > 1024, size < 32 * 1024 * 1024,
                  let expected = hashes[file], try WholeFileDigest.sha256(url) == expected else {
                throw ProbeError.invalidPatch
            }
            return url
        }
    }

    static func edit(_ input: URL, _ output: URL, name: String, patch: MetadataPatch) async throws {
        let digest = try WholeFileDigest.sha256(input)
        let start = ContinuousClock.now
        let result = try await MetadataEngine.processMetadataPatch(
            source: input, output: output, patch: patch, integrityPolicy: .allowAdditionalMetadataChanges
        )
        let elapsed = start.duration(to: ContinuousClock.now).components
        try patch.validateReadback(result.outputInspection)
        let structure = result.sourceInspection.structure
        if result.sourceInspection.kind.isImage {
            XCTAssertEqual(structure, result.outputInspection.structure)
        } else {
            for invariant in ["movie playback tables", "movie media bytes"] {
                XCTAssertTrue(result.integrity.checks.contains { $0.name == invariant && $0.status == .passed }, invariant)
            }
            if !patch.targetedKeys.isDisjoint(with: VideoMetadataFields.dateKeys) {
                XCTAssertTrue(result.integrity.checks.contains { $0.name == "requested movie dates" && $0.status == .passed })
            }
            XCTAssertEqual(result.integrity.status, .incomplete)
            // New metadata stores legitimately change boxes and metadataFormats.
            for key in ["duration", "tracks", "trackTypes"] {
                XCTAssertNotNil(structure[key])
                XCTAssertEqual(structure[key], result.outputInspection.structure[key], key)
            }
        }
        XCTAssertEqual(result.sourceInspection.kind, result.outputInspection.kind)
        XCTAssertTrue(result.integrity.checks.contains { $0.name == "requested metadata" && $0.status == .passed })
        XCTAssertFalse(result.integrity.checks.contains { $0.status == .failed })
        let copyDigest = try WholeFileDigest.sha256(output)
        XCTAssertEqual(try WholeFileDigest.sha256(input), digest)
        XCTAssertNotEqual(digest, copyDigest)
        guard ProcessInfo.processInfo.environment["EDITOR_SYNTHETIC_READBACK"] == "1" else { return }
        let ext = result.sourceInspection.kind.rawValue
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("build/editor/evidence/readback", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path,
              name.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil else {
            throw ProbeError.invalidPatch
        }
        try manager.copyItem(at: input, to: folder.appendingPathComponent(name + "-source." + ext))
        try manager.copyItem(at: output, to: folder.appendingPathComponent(name + "-copy." + ext))
        let record = Record(name: name, sourceSHA256: digest, copySHA256: copyDigest,
                            expected: patch, status: result.integrity.status,
                            checks: result.integrity.checks, limitations: result.integrity.limitations,
                            elapsedMilliseconds: Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
        let writer = JSONEncoder()
        writer.outputFormatting = [.sortedKeys, .prettyPrinted]
        try writer.encode(record).write(to: folder.appendingPathComponent(name + ".json"), options: .withoutOverwriting)
    }
}
