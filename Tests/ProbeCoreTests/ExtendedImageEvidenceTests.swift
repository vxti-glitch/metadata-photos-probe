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

    func testGPSReferenceAndQuantityAgreeInBothByteOrders() throws {
        let big = Data([77,77,0,42,0,0,0,8, 0,0,0,0,0,0])
        for source in [ExifMetadataEditor.empty, big] {
            let edit = MetadataPatch(values: [
                "title": .string("Known"), "longitude": .number(-122.012345678),
                "latitude": .number(-35.35), "altitude": .number(-10.2),
                "imageDirection": .number(359.999999)
            ])
            let copy = try ExifMetadataEditor.patch(source, patch: edit)
            let proof = try ExtendedImageEvidence.check(copy, patch: edit)
            XCTAssertEqual(proof.count, 5)
            XCTAssertTrue(proof.allSatisfy { $0.status == .passed })
            let gpsOnly = MetadataPatch(removals: ["altitude", "imageDirection", "latitude", "longitude"])
            XCTAssertEqual(try ExtendedImageEvidence.check(copy, patch: gpsOnly).filter { $0.status == .failed }.count, 4)
            let clean = try ExifMetadataEditor.patch(copy, patch: gpsOnly)
            XCTAssertEqual(try ExtendedImageEvidence.check(clean, patch: gpsOnly).filter { $0.status == .passed }.count, 4)
            XCTAssertEqual(try ExtendedImageEvidence.check(clean, patch: edit).filter { $0.status == .failed }.count, 4)
            let changed = MetadataPatch(values: [
                "longitude": .number(122.012345678), "latitude": .number(35.35),
                "altitude": .number(10.2), "imageDirection": .number(358)
            ])
            XCTAssertEqual(try ExtendedImageEvidence.check(copy, patch: changed).filter { $0.status == .failed }.count, 4)
        }
    }

    func testMissingOrMalformedGPSReferencesNeverQualify() throws {
        let request = MetadataPatch(values: ["imageDirection": .number(17)])
        let written = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: request)
        let tiff = try ExifMetadataEditor.TIFF(written)
        let pointer = try XCTUnwrap(tiff.directory(tiff.root).entries.first { $0.tag == 0x8825 })
        let gps = try tiff.directory(XCTUnwrap(tiff.directoryFor(0x8825)))
        let ref = try XCTUnwrap(gps.entries.first { $0.tag == 16 })
        let value = try XCTUnwrap(gps.entries.first { $0.tag == 17 })
        for byte in [ref.offset, ref.offset + 2, ref.offset + 4, ref.offset + 8, ref.offset + 9,
                     value.offset, value.offset + 2, value.offset + 4] {
            var invalid = written
            invalid[byte] = 70
            XCTAssertEqual(try ExtendedImageEvidence.check(invalid, patch: request).first?.status, .failed)
        }
        let remove = MetadataPatch(removals: ["imageDirection"])
        for entry in [ref, value] {
            var orphaned = written
            orphaned[entry.offset] = 70
            XCTAssertEqual(try ExtendedImageEvidence.check(orphaned, patch: remove).first?.status, .failed)
        }
        for offset in [pointer.offset + 8, value.offset + 8] {
            var outOfBounds = written
            outOfBounds[offset + 3] = 0xff
            XCTAssertThrowsError(try ExtendedImageEvidence.check(outOfBounds, patch: request))
        }
        var duplicate = written
        duplicate[ref.offset] = 17
        XCTAssertThrowsError(try ExtendedImageEvidence.check(duplicate, patch: request))
        var denominator = written
        for byte in value.payloadRange.suffix(4) { denominator[byte] = 0 }
        XCTAssertThrowsError(try ExtendedImageEvidence.check(denominator, patch: request))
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
