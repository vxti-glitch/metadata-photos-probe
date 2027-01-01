// Swift 5 · StoredMediaArchiveTests.swift · macOS 14 · standard extractor and transaction evidence
import Foundation
import XCTest
@testable import ProbeCore

final class StoredMediaArchiveTests: XCTestCase {
    private var folder: URL!
    private var zip: URL { folder.appendingPathComponent("copies.zip") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }
    private func sample(_ name: String, _ bytes: Data) throws -> StoredMediaArchive.Item {
        let source = folder.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: source)
        return try StoredMediaArchive.Item(file: source, name: name, size: Int64(bytes.count),
                                           digest: WholeFileDigest.sha256(source))
    }

    #if os(macOS)
    func testOperatingSystemExtractorReadsExactMembersOverChunkBoundary() throws {
        let first = Data(repeating: 72, count: 1_048_582)
        let second = Data([1,9,10,20,30,0,0,0,89])
        let items = try [sample("First photo.JPG",first), sample("second.MP4",second)]
        try StoredMediaArchive.write(items, to: zip)
        let size = try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize
        XCTAssertEqual(size, Int(try StoredMediaArchive.size(items)))
        let out = folder.appendingPathComponent("extracted")
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        tool.arguments = ["-qq", zip.path, "-d", out.path]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("First photo.JPG")),first)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("second.MP4")),second)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).count,2)
    }
    #endif

    func testBadPathsCollisionsSizeAndStaleInputLeaveNoOutput() throws {
        let a = try sample("Event 1.MOV", Data([1,2,3]))
        let b = try sample("event 1.MOV", Data([3,2,1]))
        XCTAssertThrowsError(try StoredMediaArchive.write([a,b], to: zip))
        XCTAssertThrowsError(try StoredMediaArchive.write([], to: zip))
        XCTAssertThrowsError(try StoredMediaArchive.size(Array(repeating: a, count: 101)))
        for bad in ["../input.JPG", "/out.JPG", "X\\Y.MOV", "X\u{0000}x.MOV", "file.JSON", "A.JPG\n"] {
            XCTAssertThrowsError(try sample(bad, Data([1])))
        }
        let huge = try StoredMediaArchive.Item(file: b.file, name: "huge.MOV", size: Int64(UInt32.max)-1, digest: b.digest)
        XCTAssertThrowsError(try StoredMediaArchive.write([huge], to: zip))
        try Data([1,2,4]).write(to: a.file)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertThrowsError(try StoredMediaArchive.write([a], to: zip))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),before.sorted())
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
        try StoredMediaArchive.write([b], to: zip)
        let original = try Data(contentsOf: zip)
        XCTAssertThrowsError(try StoredMediaArchive.write([b], to: zip))
        XCTAssertEqual(try Data(contentsOf: zip),original)
    }

    func testChangedArchiveSourceWithIdenticalPrefixIsRefused() throws {
        let bytes = Data([4, 3, 2, 1])
        let item = try sample("member.PNG", bytes)
        XCTAssertEqual(try item.file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes.count)
        try (bytes + Data([7])).write(to: item.file)
        XCTAssertThrowsError(try StoredMediaArchive.write([item], to: zip))
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testCurrentArchiveInputReplacesEarlierSizeAtSameURL() throws {
        let url = folder.appendingPathComponent("member")
        try Data([0]).write(to: url)
        XCTAssertEqual(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, 1)
        let bytes = Data([1, 3, 2, 8])
        try bytes.write(to: url)
        let item = try StoredMediaArchive.Item(file: url, name: "member.PNG", size: Int64(bytes.count),
                                               digest: WholeFileDigest.sha256(url))
        try StoredMediaArchive.write([item], to: zip)
        XCTAssertEqual(try Data(contentsOf: zip).count, Int(try StoredMediaArchive.size([item])))
        let rejected = folder.appendingPathComponent("refused.zip")
        try (bytes + Data([7])).write(to: url)
        XCTAssertThrowsError(try StoredMediaArchive.write([item], to: rejected))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.path))
    }

    func testConcurrentArchiveWritersPublishOnceWithoutPartialFiles() async throws {
        let item = try sample("member.PNG", Data(repeating: 0x42, count: 512_000))
        let dest = zip
        let outcomes = await withTaskGroup(of: String.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    do {
                        try StoredMediaArchive.write([item], to: dest)
                        return "saved"
                    } catch ProbeError.outputExists {
                        return "occupied"
                    } catch let error as CocoaError where error.code == .fileWriteFileExists {
                        return "occupied"
                    } catch {
                        return "unexpected"
                    }
                }
            }
            var all = [String]()
            for await status in group { all.append(status) }
            return all
        }
        XCTAssertEqual(outcomes.filter { $0 == "saved" }.count, 1)
        XCTAssertEqual(outcomes.filter { $0 == "occupied" }.count, 11)
        XCTAssertEqual(try Data(contentsOf: dest).count, Int(try StoredMediaArchive.size([item])))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    func testCancellationDoesNotPublishPartialArchive() async throws {
        let file = try sample("Grève.HEIC", Data([1,2,3,4]))
        let target = zip
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try StoredMediaArchive.write([file], to: target)
        }
        do { try await task.value; XCTFail("Canceled ZIP committed") }
        catch is CancellationError { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count,1)
    }
}
