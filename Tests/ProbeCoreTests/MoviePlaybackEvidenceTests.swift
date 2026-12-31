// Swift 5.9 · MoviePlaybackEvidenceTests.swift · macOS 14 · structural controls only
import Foundation
import XCTest
@testable import ProbeCore

/// The movie controls below are intentionally structural. Real compressed
/// AVFoundation round trips are checked in VideoMetadataWriterTests.
final class MoviePlaybackEvidenceTests: XCTestCase {
    private func word(_ n: UInt32) -> Data {
        var value = n.bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    private func box(_ type: String, _ bytes: Data) -> Data {
        word(UInt32(8 + bytes.count)) + Data(type.utf8) + bytes
    }

    private func movie(version: UInt8 = 0) -> Data {
        let dates = Data([version, 0, 0, 1]) + Data(repeating: 1, count: version == 0 ? 8 : 16)
        let header = dates + word(600) + word(3600)
        let coded = box("colr", Data("nclx".utf8) + Data([0,9,0,16,0,9,0]))
        let config = coded + box("dvcC", Data([1,0,16,4])) + box("mdcv", Data(repeating: 5, count: 24))
        let description = box("stsd", word(0) + word(1) + box("hvc1", config))
        let samples = box("stbl", description + box("stts", word(600)))
        let audio = box("stbl", box("stsd", box("mp4a", word(48_000))))
        let edits = box("edts", box("elst", word(1)))
        func track(_ media: Data) -> Data {
            let info = box("mdhd", header) + box("minf", media)
            let parts = box("tkhd", header) + edits + box("mdia", info)
            return box("trak", parts)
        }
        let movie = box("mvhd", header) + track(samples) + track(audio)
        return box("ftyp", Data("qt  ".utf8)) + box("mdat", Data([1,2,3])) +
            box("mdat", Data([4,5,6])) + box("moov", movie)
    }

    private func compare(_ original: Data, _ changed: Data, patch: MetadataPatch = MetadataPatch()) throws -> [String] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = dir.appendingPathComponent("a.mov")
        let after = dir.appendingPathComponent("b.mov")
        try original.write(to: before)
        try changed.write(to: after)
        let checks = try MoviePlaybackEvidence.checks(source: before, copy: after, patch: patch)
        XCTAssertEqual(checks.prefix(2).map(\.name), ["movie media bytes", "movie playback tables"])
        return checks.filter { $0.status != .passed }.map(\.name)
    }

    private func changed(_ data: Data, _ name: String, delta: Int = 0, last: Bool = false) throws -> Data {
        var copy = data
        let pos = try XCTUnwrap(copy.range(of: Data(name.utf8), options: last ? .backwards : [])).upperBound
        copy[pos + delta] ^= 1
        return copy
    }

    func testColorHDRTimingAudioAndEditListChangesFailEvenWithSameSamples() throws {
        let source = movie()
        XCTAssertEqual(try compare(source, source), [])
        for (tag, at) in [("colr", 7), ("dvcC", 1), ("mdcv", 14), ("mp4a", 3),
                          ("stts", 3), ("elst", 3), ("tkhd", 13), ("mdhd", 14), ("mvhd", 14)] {
            let altered = try changed(source, tag, delta: at)
            XCTAssertEqual(try compare(source, altered), ["movie playback tables"], tag)
        }
    }

    func testEveryMediaRangeAndOriginalPositionAreIndependentlyRequired() throws {
        let source = movie()
        let failure = ["movie media bytes"]
        XCTAssertEqual(try compare(source, changed(source, "mdat", last: true)), failure)
        let position = try XCTUnwrap(source.range(of: Data("mdat".utf8))).lowerBound - 4
        var shifted = source
        shifted.insert(contentsOf: box("free", Data()), at: position)
        XCTAssertEqual(try compare(source, shifted), failure)
    }

    private func replacingDate(_ data: Data, tag: String, create: Bool, last: Bool, seconds: UInt64) throws -> Data {
        let header = try XCTUnwrap(data.range(of: Data(tag.utf8), options: last ? .backwards : [])).upperBound
        let width = data[header] == 0 ? 4 : 8
        let start = header + 4 + (create ? 0 : width)
        var result = data
        var big = seconds.bigEndian
        withUnsafeBytes(of: &big) { result.replaceSubrange(start..<start + width, with: $0.suffix(width)) }
        return result
    }

    func testHeaderDatesAreComparedSeparatelyFromPlayback() throws {
        for version: UInt8 in [0, 1] {
            let source = movie(version: version)
            let width = version == 0 ? 4 : 8
            for (tag, prefix) in [("mvhd", "movie"), ("tkhd", "track"), ("mdhd", "media")] {
                for create in [true, false] {
                    let key = prefix + (create ? "CreateDate" : "ModifyDate")
                    let field = tag == "mvhd" ? (create ? "createDate" : "modifyDate") : key
                    let update = MetadataPatch(values: [field: .string("1970-01-01T00:00:00.900Z")])
                    let clear = MetadataPatch(removals: [field])
                    let wrong = ["requested movie dates"]
                    func write(_ input: Data, _ last: Bool, _ value: UInt64) throws -> Data {
                        try replacingDate(input, tag: tag, create: create, last: last, seconds: value)
                    }
                    let first = try write(source, false, 2_082_844_800)
                    let both = try write(first, true, 2_082_844_800)
                    let cleared = try write(write(source, false, 0), true, 0)
                    XCTAssertEqual(try compare(source, both, patch: update), [])
                    XCTAssertEqual(try compare(source, cleared, patch: clear), [])
                    XCTAssertEqual(try compare(source, both, patch: clear), wrong)
                    XCTAssertEqual(try compare(source, cleared, patch: update), wrong)
                    XCTAssertEqual(try compare(source, first), ["retained metadata field " + key])
                    if tag != "mvhd" {
                        let partial = try write(first, true, 0)
                        XCTAssertEqual(try compare(source, partial, patch: update), wrong)
                        let swapped = try write(write(first, false, 0), true, 2_082_844_800)
                        XCTAssertEqual(try compare(partial, swapped), ["retained metadata field " + key])
                    }
                    let speed = try changed(both, tag, delta: 4 + 2 * width)
                    XCTAssertEqual(try compare(source, speed, patch: update), ["movie playback tables"])
                }
            }
        }
    }

    func testShortExtendedAndDuplicatedHeadersAreNeverQualified() throws {
        let source = movie()
        let offset = try XCTUnwrap(source.range(of: Data("moov".utf8))).lowerBound - 4
        let start = Data(source.prefix(offset))
        for invalid in [word(1) + Data("trak".utf8), word(UInt32.max) + Data("trak".utf8),
                        box("trak", Data()), box("mvhd", word(0))] {
            XCTAssertThrowsError(try compare(source, start + box("moov", invalid)))
        }
        XCTAssertThrowsError(try compare(source, source + source.dropFirst(offset)))
    }
}
