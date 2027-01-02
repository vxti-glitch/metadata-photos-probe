// Swift 5.9 · ExclusiveOutputTests.swift · ProbeCore on Apple filesystems
import Foundation
import XCTest
@testable import ProbeCore

final class ExclusiveOutputTests: XCTestCase {
    private var folder: URL!
    private var input: URL { folder.appendingPathComponent("source") }
    private var output: URL { folder.appendingPathComponent("destination") }
    private var original: Data { Data(repeating: 0xfa, count: 2_097_153) }
    private let sentinel = Data([1, 2, 3])
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try original.write(to: input)
    }
    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func testMissingStageAndMissingParentLeaveNoDestination() throws {
        let missing = folder.appendingPathComponent("absent")
        XCTAssertThrowsError(try ExclusiveOutput.publish(missing, to: output)) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .ENOENT)
        }
        XCTAssertThrowsError(try ExclusiveOutput.publish(input, to: missing.appendingPathComponent("target")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertEqual(try Data(contentsOf: input), original)
    }

    func testJpegMarkerFillAndUnexpectedMarkersBeforeAScan() throws {
        let start = Data([0xff, 0xd8])
        let scan = Data([0xff, 0xda, 0, 2, 8, 0xff, 0xd9])
        let app = Data([0xff, 0xff, 0xed, 0, 4, 7, 9])
        let padded = start + app + scan
        try padded.write(to: input)
        try (start + scan).write(to: output)
        XCTAssertEqual(try JPEGInventory.read(input).scanCount, 1)
        try JPEGMetadataPreserver.restoreOriginalAPP13(source: input, output: output)
        XCTAssertEqual(try Data(contentsOf: output), padded)
        for marker: UInt8 in [0x00, 0xd8, 0xd0, 0xd7, 0x01] {
            let invalid = start + Data([0xff, marker]) + scan
            try invalid.write(to: input)
            XCTAssertThrowsError(try JPEGInventory.read(input))
            XCTAssertThrowsError(try JPEGMetadataPreserver.restoreOriginalAPP13(source: input, output: output))
            XCTAssertEqual(try Data(contentsOf: input), invalid)
            XCTAssertEqual(try Data(contentsOf: output), padded)
        }
    }

    func testExistingDestinationIsNeverOpenedTruncatedOrRemoved() throws {
        try sentinel.write(to: output)
        let source = try FileHandle(forReadingFrom: input)
        defer { try? source.close() }
        let size = UInt64(original.count)
        for action: () throws -> Void in [
            { try ExclusiveOutput.publish(self.input, to: self.output) },
            { try ExclusiveOutput.create(self.output).close() },
            { try ExclusiveOutput.copy(source, size: size, to: self.output) },
            { try ExclusiveOutput.streamCopy(source, size: size, to: self.output) },
        ] {
            do {
                try action()
                XCTFail("A competing owner was overwritten")
            } catch ProbeError.outputExists { }
            XCTAssertEqual(try Data(contentsOf: output), sentinel)
            XCTAssertEqual(try Data(contentsOf: input), original)
        }
    }

    func testFallbackDetectsBothChangedLengthsAndCleansOnlyItsPartialFile() throws {
        let source = try FileHandle(forReadingFrom: input)
        defer { try? source.close() }
        let size = UInt64(original.count)
        for length in [size - 1, size + 1] {
            XCTAssertThrowsError(try ExclusiveOutput.streamCopy(source, size: length, to: output))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            XCTAssertEqual(try Data(contentsOf: input), original)
        }
        try ExclusiveOutput.streamCopy(source, size: size, to: output)
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testReservedNameRefusesAFileFromAnotherOwnerArrivingDuringProcessing() throws {
        let stage = folder.appendingPathComponent("pending")
        try sentinel.write(to: stage)
        try ExclusiveOutput.publish(stage, to: output)
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
        XCTAssertThrowsError(try ExclusiveOutput.publish(input, to: output))
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
        XCTAssertEqual(try Data(contentsOf: input), original)
    }
}
