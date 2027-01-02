// Swift 5.9 · CompactDirectoryTests.swift · ProbeCore, macOS and iOS.
import Foundation
import XCTest
@testable import ProbeCore

final class CompactDirectoryTests: XCTestCase {
    private func image(little: Bool, compact: Bool, signed: Bool = false,
                       numerator: UInt32 = 1, denominator: UInt32 = 125, amount: UInt32 = 1) -> Data {
        var result = Data((little ? "II" : "MM").utf8)
        func word(_ value: UInt32, _ width: Int = 4) {
            result.append(ExifMetadataEditor.number(value, width: width, little: little))
        }
        word(42, 2)
        word(8)
        word(1, 2)
        word(0x8769, 2)
        word(4, 2)
        word(1)
        word(26)
        word(0)
        word(1, 2)
        word(signed ? 0x9204 : 0x829a, 2)
        word(signed ? 10 : 5, 2)
        word(amount)
        word(compact ? 40 : 44)
        if !compact { word(0) }
        word(numerator)
        word(denominator)
        return result
    }

    func testPreviewLocatorPairsAndSecondaryDirectoryRemoval() throws {
        for little in [true, false] {
            func word(_ value: UInt32, _ width: Int = 4) -> Data {
                ExifMetadataEditor.number(value, width: width, little: little)
            }
            let head = Data((little ? "II" : "MM").utf8) + word(42, 2) + word(8)
            let make = MetadataPatch(values: ["make": .string("Studio")])
            let address = word(0x0201, 2) + word(4, 2) + word(1) + word(38)
            let length = word(0x0202, 2) + word(4, 2) + word(1) + word(4)
            let tail = word(0) + Data([0xff, 0xd8, 0xff, 0xd9])
            let original = head + word(2, 2) + address + length + tail
            let result = try ExifMetadataEditor.patch(original, patch: make)
            XCTAssertEqual(result.subdata(in: 38..<42), tail.suffix(4))
            XCTAssertEqual(try ExifMetadataEditor.inspect(result)["make"], "Studio")

            let wrongType = word(0x0201, 2) + word(1, 2) + word(1) + word(38)
            let unpaired = head + word(1, 2) + address + tail
            let wrong = head + word(2, 2) + wrongType + length + tail
            for broken in [wrong, unpaired] {
                XCTAssertThrowsError(try ExifMetadataEditor.patch(broken, patch: make)) { error in
                    guard case ProbeError.unsupported(let why) = error else { return XCTFail("Unexpected refusal") }
                    XCTAssertTrue(why.contains("preview locator"))
                }
            }

            let entry = word(0x010f, 2) + word(2, 2) + word(2) + Data([65, 0, 0, 0])
            let primary = head + word(1, 2) + entry + word(26)
            let repeated = primary + word(1, 2) + entry + word(0)
            XCTAssertEqual(try ExifMetadataEditor.inspect(repeated)["make"], "A")
            XCTAssertThrowsError(try ExifMetadataEditor.patch(repeated, patch: MetadataPatch(removals: ["make"]))) { error in
                guard case ProbeError.unsupported(let why) = error else { return XCTFail("Unexpected refusal") }
                XCTAssertTrue(why.contains("secondary EXIF"))
            }
        }
    }

    func testTinyNonzeroExposureCannotRoundToAnExifZero() throws {
        for little in [false, true] {
            XCTAssertThrowsError(try ExifMetadataEditor.rational(1e-12, signed: false, little: little))
            XCTAssertThrowsError(try ExifMetadataEditor.rational(-1e-12, signed: true, little: little))
            let shutter = try ExifMetadataEditor.rational(1.0 / 12000, signed: false, little: little)
            let numerator = ExifMetadataEditor.number(1, width: 4, little: little)
            XCTAssertEqual(shutter, numerator + ExifMetadataEditor.number(12000, width: 4, little: little))
        }
    }

    func testChildOwnDataStartsExactlyAtEntryEnd() throws {
        for little in [false, true] {
            for compact in [false, true] {
                let original = image(little: little, compact: compact)
                let before = try ExifMetadataEditor.inspect(original)
                XCTAssertEqual(before["exposureTime"], "0.008")
                let withRoot = try ExifMetadataEditor.patch(original, patch: MetadataPatch(values: ["model": .string("Lab")]))
                XCTAssertEqual(try ExifMetadataEditor.inspect(withRoot)["exposureTime"], "0.008")
                let edited = try ExifMetadataEditor.patch(withRoot, patch: MetadataPatch(values: ["exposureTime": .number(1.0 / 50)]))
                let fields = try ExifMetadataEditor.inspect(edited)
                XCTAssertEqual(fields["model"], "Lab")
                XCTAssertEqual(fields["exposureTime"], "0.02")
                let directory = try ExifMetadataEditor.TIFF(edited)
                let offset = try XCTUnwrap(directory.directoryFor(0x8769))
                XCTAssertEqual(try directory.directory(offset).next, 0)
                let removed = try ExifMetadataEditor.patch(edited, patch: MetadataPatch(removals: ["exposureTime"]))
                XCTAssertEqual(try ExifMetadataEditor.inspect(removed), ["model": "Lab"])
                XCTAssertEqual(try ExifMetadataEditor.inspect(original), before)
            }
        }
    }

    func testCompactInterpretationCannotHideDirectoryOverlapOrPartialPayload() {
        let patch = MetadataPatch(values: ["iso": .number(240)])
        for little in [false, true] {
            for offset in [UInt32(8), 26, 40] {
                let ambiguous = image(little: little, compact: true, numerator: offset)
                XCTAssertThrowsError(try ExifMetadataEditor.patch(ambiguous, patch: patch))
            }
            for offset in [UInt32(8), 24, 26, 35, 37, 38, 39, 41, 42, 43] {
                var shifted = image(little: little, compact: false, numerator: 0)
                shifted.replaceSubrange(36..<40, with: ExifMetadataEditor.number(offset, width: 4, little: little))
                XCTAssertThrowsError(try ExifMetadataEditor.patch(shifted, patch: patch), "Offset \(offset)")
            }
            var root = image(little: little, compact: false)
            root.replaceSubrange(10..<12, with: ExifMetadataEditor.number(0x010f, width: 2, little: little))
            root.replaceSubrange(12..<14, with: ExifMetadataEditor.number(2, width: 2, little: little))
            root.replaceSubrange(14..<18, with: ExifMetadataEditor.number(8, width: 4, little: little))
            root.replaceSubrange(18..<22, with: ExifMetadataEditor.number(22, width: 4, little: little))
            XCTAssertThrowsError(try ExifMetadataEditor.patch(root, patch: patch))
            let packed = image(little: little, compact: true)
            for length in 0..<packed.count {
                XCTAssertThrowsError(try ExifMetadataEditor.patch(Data(packed.prefix(length)), patch: patch))
            }
        }
    }

    func testSignedDenominatorAndInvalidRationalCounts() throws {
        for little in [false, true] {
            let compensation = image(little: little, compact: false, signed: true, denominator: UInt32(bitPattern: -2))
            XCTAssertEqual(try ExifMetadataEditor.inspect(compensation)["exposureCompensation"], "-0.5")
            XCTAssertThrowsError(try ExifMetadataEditor.inspect(image(little: little, compact: false, amount: 0)))
            XCTAssertThrowsError(try ExifMetadataEditor.inspect(image(little: little, compact: true, denominator: 0)))
        }
    }
}
