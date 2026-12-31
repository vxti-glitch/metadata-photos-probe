// Swift 5 · ReadOnlyInspectionTests.swift · iOS 17 · synthetic inputs and bounded reports
import XCTest
import UIKit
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
        let scratch = temporary.appendingPathComponent("Inspect-" + value.id.uuidString)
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
