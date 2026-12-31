// Swift 5.9 · ExtendedImageEvidenceTests.swift · iOS 17 / macOS 14 · exact field evidence
import XCTest
@testable import ProbeCore

final class ExtendedImageEvidenceTests: XCTestCase {
    private let additions = MetadataPatch(values: [
        "whiteBalance": .number(1), "rating": .number(4),
        "author": .string("Élodie 史"), "comments": .string("Nuit ☾"),
        "hostComputer": .string("Mac"), "title": .string("冬"),
        "keywords": .string("hiver;雪"), "artist": .string("Avery"),
        "description": .string("Winter")
    ])

    func testExtendedFieldsReadBackForBothByteOrdersAndRemoveIndependently() throws {
        let big = Data([0x4d,0x4d,0,42,0,0,0,8, 0,0,0,0,0,0])
        for source in [ExifMetadataEditor.empty, big] {
            let written = try ExifMetadataEditor.patch(source, patch: additions)
            let parsed = try ExifMetadataEditor.inspect(written)
            for (key, value) in additions.values { XCTAssertEqual(parsed[key], value.text, key) }
            let proof = try ExtendedImageEvidence.check(written, patch: additions)
            XCTAssertEqual(proof.count, 6)
            XCTAssertTrue(proof.allSatisfy { $0.status == .passed })
            let erase = MetadataPatch(removals: ["author", "comments", "rating", "whiteBalance"])
            let cleaned = try ExifMetadataEditor.patch(written, patch: erase)
            let kept = try ExifMetadataEditor.inspect(cleaned)
            for key in erase.removals { XCTAssertNil(kept[key], key) }
            for key in ["description", "artist", "title", "keywords", "hostComputer"] {
                XCTAssertEqual(kept[key], parsed[key])
            }
            XCTAssertTrue(try ExtendedImageEvidence.check(cleaned, patch: erase).allSatisfy { $0.status == .passed })
            XCTAssertTrue(try ExtendedImageEvidence.check(written, patch: erase).allSatisfy { $0.status == .failed })
            XCTAssertNil(cleaned.range(of: try XCTUnwrap("Élodie 史".data(using: .utf16LittleEndian))))
        }
    }

    func testIndependentTIFFProofRefusesCorruptOffsetsAndMismatches() throws {
        let request = MetadataPatch(values:["comments": .string("Hello")])
        let hostile = Data([73,73,42,0,8,0,0,0,1,0, 0x9c,0x9c,1,0, 12,0,0,0, 255,255,255,255,0,0,0,0])
        XCTAssertThrowsError(try ExtendedImageEvidence.check(hostile, patch: request))
        let written = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: additions)
        XCTAssertEqual(try ExtendedImageEvidence.check(written, patch: request).first?.status, .failed)
        XCTAssertEqual(try ExtendedImageEvidence.check(nil, patch: request).first?.status, .failed)
    }

    func testUnsupportedTextAndInvalidNumbersAreNeverFoldedOrClamped() throws {
        let unicode = MetadataPatch(values: ["artist": .string("José")])
        XCTAssertThrowsError(try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: unicode))
        let lossy = MediaInspection(kind: .mov, byteCount: 16, metadata:["artist": "Jose"], notes: [], structure: [:])
        XCTAssertThrowsError(try unicode.validateReadback(lossy))
        for (key, number) in [("whiteBalance", -1.0), ("whiteBalance", 0.5), ("whiteBalance", 2.0),
                              ("rating", 0.0), ("rating", 5.5), ("rating", 6.0)] {
            XCTAssertThrowsError(try MetadataPatch(values:[key:.number(number)]).validate())
        }
        XCTAssertThrowsError(try MetadataPatch.date("0000:01:01 00:00:00"))
    }
}
