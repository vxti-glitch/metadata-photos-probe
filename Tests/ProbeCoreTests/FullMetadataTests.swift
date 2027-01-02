import XCTest
import Foundation
@testable import ProbeCore

final class FullMetadataTests: XCTestCase {
    func testPartialMovieCoordinatesAreRejectedBeforeSerialization() throws {
        let partial = [
            MetadataPatch(removals: ["latitude"]),
            MetadataPatch(values: ["altitude": .number(3)], removals: ["latitude", "longitude"]),
            MetadataPatch(values: ["longitude": .number(5)])
        ]
        for patch in partial {
            XCTAssertThrowsError(try VideoMetadataFields.values(patch, existing: [:], track: false))
        }
    }

    func testLegacyExifDateConversionMaintainsTimeAndChecksOffsets() throws {
        let leapDay = "2024:02:29 04:10:00"
        XCTAssertEqual(try MetadataPatch.exifDate(leapDay), leapDay)
        XCTAssertEqual(try MetadataPatch.exifDate("2024-03-01T00:10:00+02:00"), "2024:02:29 22:10:00")
        for text in ["2023:02:29 12:00:00", "2024-03-01T00:10:00+14:01", "2024:02:29 24:00:00"] {
            XCTAssertThrowsError(try MetadataPatch.exifDate(text))
        }
    }

    func testTrackReadbackRejectsInvalidNumbersAndUnrelatedPrefixes() {
        for raw in ["NaN", "FNaN", "inf", "-inf", "", "1e9999", "F", "F-1.78", "1.79"] {
            XCTAssertFalse(MediaIntegrity.matchesVideoNumber(raw, for: "fNumber", expected: 1.78), raw)
        }
        for raw in ["1.78", "F1.78", "F1.7800001"] {
            XCTAssertTrue(MediaIntegrity.matchesVideoNumber(raw, for: "fNumber", expected: 1.78), raw)
        }
        XCTAssertFalse(MediaIntegrity.matchesVideoNumber("F400", for: "iso", expected: 400))
        XCTAssertTrue(MediaIntegrity.matchesVideoNumber("400", for: "iso", expected: 400))
        XCTAssertFalse(MediaIntegrity.matchesVideoNumber("0.000126", for: "exposureTime", expected: 0.000125))
        XCTAssertTrue(MediaIntegrity.matchesVideoNumber("0.000125", for: "exposureTime", expected: 0.000125))
        XCTAssertFalse(MediaIntegrity.matchesVideoNumber("400", for: "iso", expected: .infinity))
    }

    private func scriptPatch() -> MetadataPatch {
        MetadataPatch(values: ["make": .string("Apple"), "model": .string("iPhone 15 Pro Max"), "hostComputer": .string("iPhone"), "software": .string("17.5.1"), "lensMake": .string("Apple"), "lensModel": .string("iPhone 15 Pro Max back triple camera 6.765mm f/1.78"), "fNumber": .number(1.78), "exposureCompensation": .number(-0.5), "focalLength": .number(6.765), "focalLength35mm": .number(24), "meteringMode": .number(5), "flash": .number(16), "exposureTime": .number(1.0 / 120), "iso": .number(800), "dateTimeOriginal": .string("2026:01:02 03:04:05"), "createDate": .string("2026:01:02 03:04:05"), "modifyDate": .string("2026:01:02 03:04:05"), "offsetTime": .string("-04:00"), "offsetTimeOriginal": .string("-04:00"), "offsetTimeDigitized": .string("-04:00"), "latitude": .number(-12.5), "longitude": .number(44.25), "altitude": .number(-10.2), "imageDirection": .number(120.55), "title": .string("Résumé"), "keywords": .string("travel;portrait"), "description": .string("Synthetic description"), "artist": .string("Synthetic artist"), "copyright": .string("Synthetic copyright")])
    }
    func testAllScriptStillFieldsReadBackWithNumericAndGPSReferences() throws {
        let patch = scriptPatch(), output = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: patch)
        let fields = try ExifMetadataEditor.inspect(output)
        let inspection = MediaInspection(kind: .jpeg, byteCount: Int64(output.count), metadata: fields, notes: [], structure: [:])
        XCTAssertNoThrow(try patch.validateReadback(inspection))
        XCTAssertEqual(fields["latitude"], "-12.5"); XCTAssertEqual(fields["longitude"], "44.25")
        XCTAssertEqual(fields["altitude"], "-10.2"); XCTAssertEqual(fields["title"], "Résumé")
        XCTAssertEqual(Set(fields.keys), Set(patch.values.keys))
    }
    func testSelectedRemovalScrubsOldValuesAndRetainsOtherTags() throws {
        let first = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: scriptPatch())
        let patch = MetadataPatch(values: ["model": .string("Replacement")], removals: ["description", "latitude", "altitude", "iso", "lensModel"])
        let output = try ExifMetadataEditor.patch(first, patch: patch), fields = try ExifMetadataEditor.inspect(output)
        for key in patch.removals { XCTAssertNil(fields[key]) }
        XCTAssertEqual(fields["model"], "Replacement"); XCTAssertEqual(fields["longitude"], "44.25"); XCTAssertEqual(fields["fNumber"], "1.78")
        for retired in ["Synthetic description", "iPhone 15 Pro Max back triple camera", "iPhone 15 Pro Max\0"] { XCTAssertNil(output.range(of: Data(retired.utf8))) }
        XCTAssertEqual(try ExifMetadataEditor.inspect(first)["model"], "iPhone 15 Pro Max", "Source bytes remain immutable")
    }
    func testPreviewAndIndirectTagByteOwnershipBeforeScrubbing() throws {
        for little in [true, false] {
            var bytes = Data(repeating: 0, count: 128)
            bytes.replaceSubrange(0..<2, with: Data((little ? "II" : "MM").utf8))
            func put(_ value: UInt32, _ width: Int, _ pos: Int) {
                bytes.replaceSubrange(pos..<(pos + width), with: ExifMetadataEditor.number(value, width: width, little: little))
            }
            func entry(_ pos: Int, _ tag: UInt32, _ type: UInt32, _ count: UInt32, _ value: UInt32) {
                put(tag, 2, pos); put(type, 2, pos + 2); put(count, 4, pos + 4); put(value, 4, pos + 8)
            }
            put(42, 2, 2); put(8, 4, 4); put(1, 2, 8)
            entry(10, 0x010f, 2, 5, 100)
            put(48, 4, 22); put(2, 2, 48)
            bytes.replaceSubrange(100..<105, with: Data("Old!\0".utf8))
            bytes.replaceSubrange(108..<113, with: Data([0xff, 0xd8, 1, 0xff, 0xd9]))
            let patch = MetadataPatch(values: ["make": .string("New")])
            for base in [UInt32(0x0201), 0x0111, 0x0144] {
                entry(50, base, 4, 1, 108)
                entry(62, base == 0x0111 ? 0x0117 : base + 1, 4, 1, 5)
                let copy = try ExifMetadataEditor.patch(bytes, patch: patch)
                XCTAssertEqual(copy[108..<113], bytes[108..<113])
                XCTAssertEqual(try ExifMetadataEditor.inspect(copy)["make"], "New")
                for overlap in [UInt32(4), 10, 18, 53, 99, 104, 126] {
                    put(overlap, 4, 58)
                    XCTAssertThrowsError(try ExifMetadataEditor.patch(bytes, patch: patch))
                }
            }
            // The make value is inline, but a preserved payload references
            // its entry. Zeroing the entry would also change the other tag.
            entry(10, 0x010f, 2, 2, 0)
            entry(50, 0x013b, 2, 5, 16)
            entry(62, 0x0112, 3, 1, 0)
            XCTAssertThrowsError(try ExifMetadataEditor.patch(bytes, patch: patch))
        }
    }

    func testSubIFDAliasingTargetPayloadIsRefusedBeforeErasure() throws {
        var bytes = Data(repeating: 0, count: 105)
        bytes.replaceSubrange(0..<2, with: Data("II".utf8))
        func put(_ value: UInt32, width: Int, at position: Int) {
            bytes.replaceSubrange(position..<position + width, with: ExifMetadataEditor.number(value, width: width, little: true))
        }
        func entry(_ position: Int, tag: UInt32, type: UInt32, count: UInt32, value: UInt32) {
            put(tag, width: 2, at: position); put(type, width: 2, at: position + 2)
            put(count, width: 4, at: position + 4); put(value, width: 4, at: position + 8)
        }
        put(42, width: 2, at: 2); put(8, width: 4, at: 4); put(2, width: 2, at: 8)
        entry(10, tag: 0x010f, type: 2, count: 5, value: 100)
        entry(22, tag: 0x014a, type: 4, count: 1, value: 50)
        put(1, width: 2, at: 50)
        entry(52, tag: 0x013b, type: 2, count: 5, value: 100)
        bytes.replaceSubrange(100..<105, with: Data("Old!\0".utf8))
        let original = bytes
        XCTAssertThrowsError(try ExifMetadataEditor.patch(bytes, patch: MetadataPatch(values: ["make": .string("New")]))) { error in
            guard case ProbeError.unsupported(let reason) = error else { return XCTFail("Unexpected failure: \(error)") }
            XCTAssertTrue(reason.contains("SubIFD"))
        }
        XCTAssertEqual(bytes, original)
    }
    func testPrimitiveJSONRoundTripAndUnknownTypeRejection() throws {
        let json = Data("{\"values\":{\"iso\":800,\"make\":\"Apple\"},\"removals\":[\"software\"]}".utf8)
        let patch = try JSONDecoder().decode(MetadataPatch.self, from: json)
        try patch.validate(); XCTAssertEqual(try JSONDecoder().decode(MetadataPatch.self, from: JSONEncoder().encode(patch)), patch)
        XCTAssertThrowsError(try JSONDecoder().decode(MetadataPatch.self, from: Data("{\"values\":{\"iso\":true},\"removals\":[]}".utf8)))
    }
    func testInvalidFieldRangesAndConflictingOperationsRejected() {
        for p in [MetadataPatch(values: ["iso": .number(0)]), MetadataPatch(values: ["iso": .number(2.5)]), MetadataPatch(values: ["width": .number(12)]), MetadataPatch(values: ["make": .number(1)]), MetadataPatch(values: ["latitude": .number(91)]), MetadataPatch(values: ["offsetTime": .string("EST")]), MetadataPatch(values: ["createDate": .string("2026:02:30 03:04:05")]), MetadataPatch(values: ["make": .string("Apple")], removals: ["make"]), MetadataPatch(removals: ["model", "model"])] {
            XCTAssertThrowsError(try p.validate())
        }
    }
    func testDateAndOffsetConsumeTheWholeField() throws {
        let fields = [
            "offsetTime": "+14:00", "offsetTimeDigitized": "-03:30",
            "offsetTimeOriginal": "+00:00", "movieModifyDate": "2024-02-29T00:00:00.100Z",
            "dateTimeOriginal": "2024:02:29 00:01:02",
            "createDate": "2024-02-29T00:00:00-04:00"
        ]
        for (field, text) in fields {
            XCTAssertNoThrow(try MetadataPatch(values: [field: .string(text)]).validate())
            for tail in ["\r", "\n", "\r\n", "\u{2028}", "\u{2029}", " ", "\t", "Z"] {
                XCTAssertThrowsError(try MetadataPatch(values: [field: .string(text + tail)]).validate(),
                                     "Unexpected suffix accepted on \(field)")
            }
        }
        XCTAssertNoThrow(try MetadataPatch(values: ["description": .string("First\nSecond\n")]).validate())
    }

    func testAltitudeNeedsAnExistingOrEditedVideoLocation() throws {
        let change = MetadataPatch(values: ["altitude": .number(15)])
        XCTAssertThrowsError(try VideoMetadataFields.values(change, existing: [:], track: false)) { error in
            guard case ProbeError.unsupported(let detail) = error else {
                return XCTFail("Altitude without a point needs a correctable location error")
            }
            XCTAssertTrue(detail.contains("Altitude requires a movie location"))
        }
        let point = ["latitude": "1.25", "longitude": "1.5"]
        let result = try VideoMetadataFields.values(change, existing: point, track: false)
        let tuple = try XCTUnwrap(result[VideoMetadataFields.locationKey] ?? nil)
        let decoded = VideoMetadataFields.decodeLocation(tuple)
        XCTAssertEqual(decoded["altitude"].flatMap(Double.init), 15)
        XCTAssertEqual(decoded["latitude"].flatMap(Double.init), 1.25)
        XCTAssertEqual(decoded["longitude"].flatMap(Double.init), 1.5)
    }

    func testFractionalISODatesAndMaximumOffsets() throws {
        XCTAssertNoThrow(try MetadataPatch(values: ["movieCreateDate": .string("2026-01-02T03:04:05.123Z"), "offsetTime": .string("+14:00")]).validate())
        XCTAssertThrowsError(try MetadataPatch(values: ["offsetTime": .string("+14:59")]).validate())
    }
    func testStillISODateWithSeparateOffsetIsRefusedInsteadOfChangingCaptureInstant() throws {
        XCTAssertThrowsError(try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: MetadataPatch(values: ["dateTimeOriginal": .string("2026-01-02T03:04:05-04:00"), "offsetTimeOriginal": .string("-04:00")])))
        let bytes = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: MetadataPatch(values: ["dateTimeOriginal": .string("2026:01:02 03:04:05"), "offsetTimeOriginal": .string("-04:00")]))
        let readback = try ExifMetadataEditor.inspect(bytes)
        XCTAssertEqual(readback["dateTimeOriginal"], "2026:01:02 03:04:05"); XCTAssertEqual(readback["offsetTimeOriginal"], "-04:00")
    }
    func testNanosecondAndCommonShuttersDoNotQuantizeToZero() throws {
        let shutters: [Double] = [1e-9, 1.0 / 240, 1.0 / 120, 1.0 / 1000, 1.0 / 6000,
                        1.0 / 7500, 1.0 / 12000, 1.0 / 48000, 3.0 / 65536, 1.17e-7]
        for shutter in shutters {
            let patch = MetadataPatch(values: ["exposureTime": .number(shutter)])
            let bytes = try ExifMetadataEditor.patch(ExifMetadataEditor.empty, patch: patch)
            let fields = try ExifMetadataEditor.inspect(bytes)
            let value = try XCTUnwrap(fields["exposureTime"])
            let read: Double = try XCTUnwrap(Double(value))
            XCTAssertGreaterThan(read, 0)
            XCTAssertLessThanOrEqual(abs(read - shutter), MetadataPatch.numericTolerance(for: "exposureTime", value: shutter))
            XCTAssertThrowsError(try patch.validateReadback(MediaInspection(kind: .jpeg, byteCount: 1, metadata: ["exposureTime": "0"], notes: [], structure: [:])))
        }
    }
    func testGPSMinuteBoundariesHaveCanonicalComponentsInBothByteOrders() throws {
        let bigEndian = Data([77, 77, 0, 42, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0])
        for original in [ExifMetadataEditor.empty, bigEndian] {
            for (lat, lon) in [(-35.35, 179.8), (12.1, -13.2), (-89.999999999999, -179.999999999999),
                               (0.0, 0.0), (90.0, -180.0), (-0.0000001, 0.0000001), (37.4, -122.012345678)] {
                let patch = MetadataPatch(values: ["latitude": .number(lat), "longitude": .number(lon)])
                let bytes = try ExifMetadataEditor.patch(original, patch: patch)
                let fields = try ExifMetadataEditor.inspect(bytes)
                XCTAssertEqual(try XCTUnwrap(fields["latitude"].flatMap(Double.init)), lat, accuracy: 1e-9)
                XCTAssertEqual(try XCTUnwrap(fields["longitude"].flatMap(Double.init)), lon, accuracy: 1e-9)
                let tiff = try ExifMetadataEditor.TIFF(bytes)
                let offset = try XCTUnwrap(tiff.directoryFor(0x8825))
                let gps = try tiff.directory(offset)
                for tag: UInt16 in [2, 4] {
                    let item = try XCTUnwrap(gps.entries.first { $0.tag == tag })
                    XCTAssertEqual(item.count, 3)
                    for i in [1, 2] {
                        let start = item.payloadRange.lowerBound + i * 8
                        let n = try tiff.n(start, 4)
                        let d = try tiff.n(start + 4, 4)
                        XCTAssertGreaterThan(d, 0)
                        XCTAssertLessThan(UInt64(n), 60 * UInt64(d))
                    }
                }
                if tiff.little { XCTAssertTrue(NewExifEvidence.matches(bytes, patch: patch)) }
            }
        }
    }

    func testJPEGMPFAndJUMBFRequireDedicatedOffsetAwareWriter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        for (marker, payload) in [(UInt8(0xe2), Data("MPF\0placeholder".utf8)), (UInt8(0xeb), Data("JUMBF placeholder".utf8))] {
            let source = dir.appendingPathComponent("source-\(marker).jpg"), output = dir.appendingPathComponent("output-\(marker).jpg")
            let count = payload.count + 2
            let bytes = Data([255,216,255,marker,UInt8(count >> 8),UInt8(count & 255)]) + payload + Data([255,218,0,3,1,1,2,255,217])
            try bytes.write(to: source)
            XCTAssertThrowsError(try StillContainerMetadata.write(source: source, output: output, kind: .jpeg, patch: MetadataPatch(values: ["make": .string("Apple")])))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
    }
    func testReadbackRejectsMissingChangedAndUnremovedValues() {
        let patch = MetadataPatch(values: ["iso": .number(800)], removals: ["make"])
        for fields in [[String: String](), ["iso": "801"], ["iso": "800", "make": "Apple"]] {
            XCTAssertThrowsError(try patch.validateReadback(MediaInspection(kind: .jpeg, byteCount: 1, metadata: fields, notes: [], structure: [:])))
        }
    }
    func testSupportedFieldRegistryDoesNotPromiseStillOnlyVideoTags() {
        XCTAssertTrue(MetadataPatch.supportedKeys(for: .png).contains("iso"))
        XCTAssertTrue(MetadataPatch.supportedKeys(for: .mov).contains("lensModel"))
        XCTAssertTrue(MetadataPatch.supportedKeys(for: .mp4).contains("iso"))
        XCTAssertTrue(MetadataPatch.supportedKeys(for: .mp4).contains("exposureTime"))
        XCTAssertTrue(MetadataPatch.supportedKeys(for: .mp4).contains("fNumber"))
        XCTAssertFalse(MetadataPatch.supportedKeys(for: .mp4).contains("flash"))
        XCTAssertFalse(MetadataPatch.allKeys.contains("frameRate")); XCTAssertFalse(MetadataPatch.allKeys.contains("codec"))
    }
    func testPNGChunkRewritePreservesCompressedPayloadAndAllOtherChunks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.png"), output = dir.appendingPathComponent("output.png")
        var bytes = Data([137, 80, 78, 71, 13, 10, 26, 10])
        bytes.append(StillContainerMetadata.pngChunk("IHDR", Data([0,0,0,1,0,0,0,1,8,6,0,0,0])))
        bytes.append(StillContainerMetadata.pngChunk("IDAT", Data([120,156,99,0,0,0,1,0,1])))
        bytes.append(StillContainerMetadata.pngChunk("IEND", Data()))
        try bytes.write(to: source)
        try StillContainerMetadata.write(source: source, output: output, kind: .png, patch: scriptPatch())
        XCTAssertEqual(try StillContainerMetadata.pngFingerprint(source), try StillContainerMetadata.pngFingerprint(output))
        XCTAssertEqual(try StillContainerMetadata.metadata(output, kind: .png)["iso"], "800")
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }
    func testPNGInvalidCRCAndCompetingMetadataRemovalFailClosed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.png"), output = dir.appendingPathComponent("output.png")
        var bytes = Data([137, 80, 78, 71, 13, 10, 26, 10]) + StillContainerMetadata.pngChunk("IHDR", Data(repeating: 0, count: 13))
        bytes += StillContainerMetadata.pngChunk("tEXt", Data("Description\0Sensitive".utf8))
        bytes += StillContainerMetadata.pngChunk("IDAT", Data([1,2,3])) + StillContainerMetadata.pngChunk("IEND", Data())
        try bytes.write(to: source)
        XCTAssertThrowsError(try StillContainerMetadata.write(source: source, output: output, kind: .png, patch: MetadataPatch(removals: ["description"])))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        bytes[bytes.count - 1] ^= 1; try bytes.write(to: source)
        XCTAssertThrowsError(try StillContainerMetadata.layout(source, kind: .png))
    }
    func testVideoGPSRepresentationSignedCoordinatesAndAltitudeRemoval() throws {
        let patch = MetadataPatch(values: ["latitude": .number(-12.5), "longitude": .number(44.25), "altitude": .number(-10.2)])
        let values = try VideoMetadataFields.values(patch, existing: [:], track: false)
        let text = try XCTUnwrap(values[VideoMetadataFields.locationKey] ?? nil)
        XCTAssertEqual(text, "-12.500000+044.250000-10.200000/")
        XCTAssertEqual(VideoMetadataFields.decodeLocation(text), ["latitude": "-12.5", "longitude": "44.25", "altitude": "-10.2"])
        let removed = try VideoMetadataFields.values(MetadataPatch(removals: ["altitude"]), existing: ["latitude": "-12.5", "longitude": "44.25"], track: false)
        XCTAssertNil(VideoMetadataFields.decodeLocation(try XCTUnwrap(removed[VideoMetadataFields.locationKey] ?? nil))["altitude"])
    }
    func testVideoFractionalAltitudeRoundtripMatchesValidatedTolerance() throws {
        for altitude in [-10.2004, 12.345678901, -0.0000007, 99999.87654321] {
            let patch = MetadataPatch(values: ["latitude": .number(-12.5), "longitude": .number(44.25), "altitude": .number(altitude)])
            let values = try VideoMetadataFields.values(patch, existing: [:], track: false)
            let decoded = VideoMetadataFields.decodeLocation(try XCTUnwrap(values[VideoMetadataFields.locationKey] ?? nil))
            let actual = try XCTUnwrap(decoded["altitude"].flatMap(Double.init))
            XCTAssertEqual(actual, altitude, accuracy: MetadataPatch.numericTolerance(for: "altitude", value: altitude))
            try patch.validateReadback(MediaInspection(kind: .mp4, byteCount: 0, metadata: decoded, notes: [], structure: [:]))
        }
    }
    func testVideoDatesRejectWallTimesWithoutExplicitISOInstant() throws {
        for key in VideoMetadataFields.dateKeys.union(["dateTimeOriginal"]) {
            XCTAssertThrowsError(try VideoMetadataFields.values(MetadataPatch(values: [key: .string("2026:04:05 06:07:08")]), existing: [:], track: false))
            XCTAssertThrowsError(try VideoMetadataFields.values(MetadataPatch(values: [key: .string("2026-04-05T06:07:08")]), existing: [:], track: false))
            XCTAssertNoThrow(try VideoMetadataFields.values(MetadataPatch(values: [key: .string("2026-04-05T06:07:08-04:00")]), existing: [:], track: false))
        }
        for text in ["2026-02-30T06:07:08Z", "2026-02-29T06:07:08-04:00", "2026-04-05T24:07:08Z", "2026-04-05T06:07:08+14:01"] {
            XCTAssertThrowsError(try MetadataPatch.date(text))
            XCTAssertThrowsError(try VideoMetadataFields.values(MetadataPatch(values: ["dateTimeOriginal": .string(text)]), existing: [:], track: false))
        }
        XCTAssertNoThrow(try MetadataPatch.date("2024-02-29T06:07:08.123+05:30"))
    }
}
