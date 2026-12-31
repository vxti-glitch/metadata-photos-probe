// Swift 5 · ReadOnlyInspectionTests.swift · iOS 17 · synthetic inputs and bounded reports
import XCTest
import UIKit
import Photos
import ImageIO
import UniformTypeIdentifiers
@testable import Runner

@MainActor
final class ReadOnlyInspectionTests: XCTestCase {
    private var folder: URL!
    private var input: URL { folder.appendingPathComponent("example.jpeg") }
    private var root: URL { folder.appendingPathComponent("read-workspace", isDirectory: true) }
    private var temporary: URL { FileManager.default.temporaryDirectory.resolvingSymlinksInPath() }

    override func setUpWithError() throws {
        folder = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func testOriginalPhotoPlanReportsBothPartsAndKeepsLibraryDataSeparate() throws {
        let types: [PHAssetResourceType] = [.fullSizePairedVideo, .adjustmentData, .pairedVideo, .photo, .alternatePhoto, .fullSizePhoto]
        let pair = try PhotoObservationPlan(video: false, subtypes: [.photoLive, .photoDepthEffect], types: types)
        XCTAssertEqual(pair.parts.map(\.index), [3, 2])
        XCTAssertEqual(pair.parts.map(\.image), [true, false])
        XCTAssertEqual(pair.parts.map(\.role), ["Live Photo · Still", "Live Photo · Motion"])
        for part in pair.parts {
            let fields = pair.report(for: part).rows
            XCTAssertTrue(fields.allSatisfy { $0["group"] == "Photos library" })
            XCTAssertEqual(fields.first?["value"], part.role)
            XCTAssertTrue(fields.contains { $0["value"] == "Depth effect" })
            XCTAssertTrue(fields.contains { $0["name"] == "Alternate photos not inspected" && $0["value"] == "1" })
            XCTAssertTrue(fields.contains { $0["name"] == "Adjustments" })
        }
        let movie = try PhotoObservationPlan(video: true, subtypes: [.videoHighFrameRate],
                                             types: [.adjustmentData, .video, .fullSizeVideo])
        XCTAssertEqual(movie.parts.map(\.index), [1])
        XCTAssertEqual(movie.parts.first?.role, "Original video")
        XCTAssertTrue(movie.report(for: movie.parts[0]).rows.contains { $0["value"] == "High frame rate" })
        let photo = try PhotoObservationPlan(video: false, subtypes: [], types: [.photo, .alternatePhoto])
        XCTAssertEqual(photo.parts.map(\.role), ["Original photo"])
    }

    func testLivePhotoCannotSilentlyBecomeAStillOrAnEdit() throws {
        let invalid: [[PHAssetResourceType]] = [
            [.photo], [.pairedVideo], [.photo, .fullSizePairedVideo], [.photo, .video],
            [.photo, .photo, .pairedVideo], [.photo, .pairedVideo, .pairedVideo]
        ]
        for types in invalid {
            XCTAssertThrowsError(try PhotoObservationPlan(video: false, subtypes: [.photoLive], types: types))
        }
        let types: [PHAssetResourceType] = [.photo, .pairedVideo, .fullSizePhoto]
        let byResources = try PhotoObservationPlan(video: false, subtypes: [], types: types)
        XCTAssertEqual(byResources.parts.count, 2)
        for choice in [ImportSource.original, .edited] {
            XCTAssertThrowsError(try choice.photoIndex(video: false, live: false, types: types))
        }
        XCTAssertThrowsError(try PhotoObservationPlan(video: true, subtypes: [], types: types + [.video]))
        XCTAssertThrowsError(try PhotoObservationPlan(video: false, subtypes: [], types: [.fullSizePhoto]))
    }

    func testScratchCleanupIsScopedAndLeavesUnknownFilesAndLinksAlone() throws {
        let fm = FileManager.default
        let first = try InspectionScratch(suffix: "PNG")
        defer { first.close() }
        let second = try InspectionScratch(suffix: "../../other")
        XCTAssertEqual(second.sample.lastPathComponent, "source.media")
        try Data([1]).write(to: first.sample)
        second.close()
        XCTAssertTrue(fm.fileExists(atPath: first.sample.path))
        XCTAssertFalse(fm.fileExists(atPath: second.directory.path))
        first.close()
        XCTAssertFalse(fm.fileExists(atPath: first.directory.path))
        func make(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        let discarded = try make(UUID().uuidString)
        let foreign = try make(UUID().uuidString)
        let linked = try make(UUID().uuidString)
        let keep = try make("unrelated")
        for directory in [discarded, foreign, keep] {
            try Data([2]).write(to: directory.appendingPathComponent("source.mov"))
        }
        try Data([3]).write(to: foreign.appendingPathComponent("different"))
        let target = try writeTIFF()
        try fm.createSymbolicLink(at: linked.appendingPathComponent("preview.png"), withDestinationURL: input)
        try fm.createSymbolicLink(at: folder.appendingPathComponent(UUID().uuidString), withDestinationURL: keep)
        InspectionScratch.sweep(in: folder)
        XCTAssertFalse(fm.fileExists(atPath: discarded.path))
        for directory in [foreign, keep] {
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("source.mov")), Data([2]))
        }
        XCTAssertTrue(fm.fileExists(atPath: linked.path))
        XCTAssertEqual(try Data(contentsOf: input), target)
    }

    private func writeTIFF() throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pixels = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 18), format: format).image { ctx in
            UIColor.green.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        }
        let bytes = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(pixels.cgImage), [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Read only camera"]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try (bytes as Data).write(to: input, options: .withoutOverwriting)
        return bytes as Data
    }

    func testTIFFMetadataIsReadByContentAndStagedCopyDoesNotBecomeAnEdit() async throws {
        let original = try writeTIFF()
        let store = NativeSessionStore(authorize: {}, root: root)
        let value = try await store.observeFile(input)
        XCTAssertEqual(value.name, "example.jpeg")
        XCTAssertTrue(value.image)
        XCTAssertTrue(["TIF", "TIFF"].contains(value.format))
        XCTAssertEqual(value.byteCount, Int64(original.count))
        XCTAssertTrue(value.entries.contains { $0["name"] == "PixelWidth" && $0["value"] == "32" })
        XCTAssertTrue(value.entries.contains { $0["name"] == "Make" && $0["value"] == "Read only camera" })
        let thumbnail = try XCTUnwrap(value.preview)
        XCTAssertEqual(Array(thumbnail.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertEqual(Set(value.bridgeMap().keys), Set(["id", "name", "format", "image", "byteCount", "entries", "preview"]))
        let scratch = temporary.appendingPathComponent("MetadataEditorInspect-v2").appendingPathComponent(value.id.uuidString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(try Data(contentsOf: input), original)
        let rows = try await store.list()
        XCTAssertTrue(rows.isEmpty)
    }

    func testInvalidDataAndOverLimitNeverCreateProjects() async throws {
        let bytes = Data("not a jpeg or movie".utf8)
        try bytes.write(to: input, options: .withoutOverwriting)
        let store = NativeSessionStore(authorize: {}, root: root)
        do {
            _ = try await store.observeFile(input)
            XCTFail("Unreadable file accepted.")
        } catch ReadOnlyIssue.unreadable {}
        let limited = NativeSessionStore(authorize: {}, root: root, mediaSizeLimit: 4)
        do {
            _ = try await limited.observeFile(input)
            XCTFail("Byte limit ignored.")
        } catch ImportIssue.tooLarge {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(try Data(contentsOf: input), bytes)
    }

    func testDeniedAndCancelledReportsDoNotReadOrReturnMedia() async throws {
        let original = try writeTIFF()
        enum Denied: Error { case stopped }
        let locked = NativeSessionStore(authorize: { throw Denied.stopped }, root: root)
        do {
            _ = try await locked.observeFile(input)
            XCTFail("Access check ignored.")
        } catch Denied.stopped {}
        let store = NativeSessionStore(authorize: {}, root: root)
        let address = input
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.observeFile(address)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled report returned.")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(try Data(contentsOf: input), original)
    }
}
