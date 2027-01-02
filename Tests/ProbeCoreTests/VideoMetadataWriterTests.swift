import XCTest
import Foundation
import AVFoundation
import CoreVideo
import AudioToolbox
@testable import ProbeCore

final class VideoMetadataWriterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testDirectNativeMOVEditsExistingCameraAndRetainsLocationAndTitle() async throws {
        try await assertNativeMOV(includeMetadata: true)
    }

    func testDirectNativeMOVAddsCameraWithoutEngineCleanup() async throws {
        try await assertNativeMOV(includeMetadata: false)
    }

    func testAVFoundationReadsBothCameraRepresentationsInMOV() async throws {
        try await assertAVFoundationCameraRepresentations(kind: .mov)
    }

    func testAVFoundationReadsKeyedCameraRepresentationInMP4() async throws {
        try await assertAVFoundationCameraRepresentations(kind: .mp4)
    }

    func testNestedVersionedCameraMetadataMovesToNativeMovieScopeWithoutLosingContent() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("nested-camera.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            let metadata = try layoutFixtureMetadata()
            let sibling = box("free", Data("retained user data".utf8))
            let otherMeta = box("meta", box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 13)))
            try rewriteFixtureMovie(source, metadata: metadata, nested: true, sibling: sibling + otherMeta)
            let sourceHash = try WholeFileDigest.sha256(source)
            let original = try Data(contentsOf: source)
            let output = directory.appendingPathComponent("normalized-camera.\(kind.rawValue)")
            let patch = MetadataPatch(values: ["make": .string("Apple"), "model": .string("iPhone 15 Pro Max")])
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
            let edited = try Data(contentsOf: output)
            let direct = try onlyDirectCameraMetadata(edited)
            XCTAssertEqual(Data(direct.prefix(4)), word(33), "Direct metadata begins with the hdlr atom, not full-box flags")
            let originalChildren = try boxes(Data(metadata.dropFirst(12)))
            let newChildren = try boxes(direct)
            for type in ["mhdr", "ctry", "lang", "free"] {
                let before = try XCTUnwrap(originalChildren.first { $0.type == type })
                let after = try XCTUnwrap(newChildren.first { $0.type == type })
                XCTAssertEqual(Data(metadata.dropFirst(12)).subdata(in: before.range), direct.subdata(in: after.range))
            }
            // Item 3 is deliberately non-UTF8 with a nonzero locale and a name
            // child. Its entire raw bytes, not just a decoded string, must survive.
            let beforeItems = Data(metadata.dropFirst(12)).subdata(in: try XCTUnwrap(originalChildren.first { $0.type == "ilst" }).payload)
            let afterItems = direct.subdata(in: try XCTUnwrap(newChildren.first { $0.type == "ilst" }).payload)
            let retainedBefore = try XCTUnwrap(boxes(beforeItems).first { $0.code == 3 })
            let retainedAfter = try XCTUnwrap(boxes(afterItems).first { $0.code == 3 })
            XCTAssertEqual(beforeItems.subdata(in: retainedBefore.range), afterItems.subdata(in: retainedAfter.range))
            let userData = try movieUserData(edited)
            XCTAssertTrue(userData.range(of: sibling) != nil)
            XCTAssertTrue(userData.range(of: otherMeta) != nil)
            XCTAssertEqual(try boxes(userData).filter { $0.type == "meta" }.count, 1, "Only the unrelated namespace remains nested")
            let asset = AVURLAsset(url: output)
            let readable = try await asset.load(.isReadable)
            XCTAssertTrue(readable)
            let items = try await asset.loadMetadata(for: .quickTimeMetadata)
            for (identifier, value) in [(AVMetadataIdentifier.quickTimeMetadataMake, "Apple"), (.quickTimeMetadataModel, "iPhone 15 Pro Max")] {
                let matches = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier)
                XCTAssertEqual(matches.count, 1)
                let item = try XCTUnwrap(matches.first)
                let actual = try await item.load(.stringValue)
                XCTAssertEqual(actual, value)
            }
            XCTAssertEqual(try movieTrackBytes(original), try movieTrackBytes(edited))
            let beforeInspection = try await MetadataEngine.inspect(source)
            let afterInspection = try await MetadataEngine.inspect(output)
            XCTAssertEqual(beforeInspection.metadata["mdta/com.example.retained.counter"], "42")
            XCTAssertEqual(afterInspection.metadata["mdta/com.example.retained.counter"], "42")
            XCTAssertNil(beforeInspection.metadata["itsk/%00%00%00%03"])
            let comparison = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: patch)
            XCTAssertFalse(comparison.checks.contains { $0.status == .failed }, "\(comparison.checks)")
            XCTAssertEqual(comparison.checks.filter { $0.name.contains("compressed data") && $0.status == .passed }.count, 2)
            let repeated = directory.appendingPathComponent("normalized-again.\(kind.rawValue)")
            _ = try await VideoMetadataWriter.write(source: output, output: repeated, patch: patch)
            XCTAssertEqual(try onlyDirectCameraMetadata(Data(contentsOf: repeated)), direct)
            XCTAssertEqual(try WholeFileDigest.sha256(source), sourceHash)
        }
    }

    func testDirectVersionedCameraMetadataNormalizesForEditsAndRemovals() async throws {
        for (remove, nested) in [(false, false), (true, false), (true, true)] {
            let source = directory.appendingPathComponent("direct-versioned-\(remove)-\(nested).mov")
            try structuralMovie(userData: Data()).write(to: source)
            try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: nested)
            let output = directory.appendingPathComponent("direct-normalized-\(remove)-\(nested).mov")
            let patch = remove ? MetadataPatch(removals: ["make", "model"]) : MetadataPatch(values: ["model": .string("Selected Camera")])
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
            _ = try onlyDirectCameraMetadata(Data(contentsOf: output))
            let values = try VideoMetadataWriter.inspect(output)
            XCTAssertEqual(values["make"], remove ? nil : "Old Maker")
            XCTAssertEqual(values["model"], remove ? nil : "Selected Camera")
        }
    }

    func testIndexedMovieMetadataAliasesRequireUnambiguousDefinitionsAndMatchingValues() throws {
        let source = directory.appendingPathComponent("indexed-alias.mov")
        try structuralMovie(userData: Data()).write(to: source)
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: true)
        let aliases = try VideoMetadataWriter.indexedMovieMetadataAliases(source)
        let index = "itsk/%00%00%00%03"
        XCTAssertEqual(aliases.count, 3)
        XCTAssertEqual(aliases[index]?.identity, "mdta/com.example.retained.counter")
        XCTAssertEqual(aliases[index]?.value, "42")
        XCTAssertEqual(MetadataEngine.canonicalVideoMetadataIdentity(index, value: "42", aliases: aliases), "mdta/com.example.retained.counter")
        XCTAssertEqual(MetadataEngine.canonicalVideoMetadataIdentity(index, value: "43", aliases: aliases), index)
        XCTAssertEqual(MetadataEngine.canonicalVideoMetadataIdentity("itsk/%00%00%00%04", value: "42", aliases: aliases), "itsk/%00%00%00%04")
        XCTAssertEqual(MetadataEngine.canonicalVideoMetadataIdentity(index, value: "42", aliases: [index: (identity: "other/key", value: "42")]), index)
        let itemPayload = box("data", word(21) + word(0) + word(42))
        let item = word(UInt32(itemPayload.count + 8)) + word(3) + itemPayload
        let competing = box("meta", box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 13)) + box("ilst", item))
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: true, sibling: competing)
        let colliding = try VideoMetadataWriter.indexedMovieMetadataAliases(source)
        XCTAssertNil(colliding[index], "An overlapping index in a separate namespace is not proven to belong to mdta")
        XCTAssertNotNil(colliding["itsk/%00%00%00%01"])
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(counterType: 22), nested: true)
        XCTAssertNil(try VideoMetadataWriter.indexedMovieMetadataAliases(source)[index], "Unsupported value encoding stays unresolved")
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(duplicateCounterItem: true), nested: true)
        XCTAssertNil(try VideoMetadataWriter.indexedMovieMetadataAliases(source)[index], "Duplicate items stay unresolved")
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(duplicateCounterKey: true), nested: true)
        XCTAssertNil(try VideoMetadataWriter.indexedMovieMetadataAliases(source)[index], "Duplicate key declarations stay unresolved")
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(counter: UInt32.max), nested: true)
        XCTAssertEqual(try VideoMetadataWriter.indexedMovieMetadataAliases(source)[index]?.value, "-1")
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: false)
        XCTAssertEqual(try VideoMetadataWriter.indexedMovieMetadataAliases(source)[index]?.value, "42")
        let unversioned = box("meta", Data(try layoutFixtureMetadata().dropFirst(12)))
        try rewriteFixtureMovie(source, metadata: unversioned, nested: false)
        XCTAssertTrue(try VideoMetadataWriter.indexedMovieMetadataAliases(source).isEmpty, "Native unversioned tables do not produce alias evidence")
    }

    func testIndexedAliasResolutionDoesNotHideUnselectedMetadataChanges() async throws {
        let source = directory.appendingPathComponent("retained-counter.mov")
        try await makeNativeMOV(source, includeMetadata: false, includeAudio: true)
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: true)
        let output = directory.appendingPathComponent("changed-counter.mov")
        _ = try await VideoMetadataWriter.write(source: source, output: output,
            patch: MetadataPatch(values: ["make": .string("Apple"), "model": .string("iPhone 15 Pro Max")]))
        try rewriteFixtureMovie(output, metadata: layoutFixtureMetadata(counter: 43), nested: false)
        let patch = MetadataPatch(values: ["make": .string("Old Maker"), "model": .string("Old Model")])
        let comparison = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: patch)
        XCTAssertTrue(comparison.checks.contains { $0.name == "retained embedded metadata" && $0.status == .failed })
        XCTAssertTrue(comparison.checks.contains { $0.name == "requested metadata" && $0.status == .passed })
        XCTAssertEqual(comparison.checks.filter { $0.name.contains("compressed data") && $0.status == .passed }.count, 2)
    }

    func testMovieDateAliasesAgreeBeforeAnyFileIsCreated() async throws {
        let bytes = structuralMovie(userData: Data())
        let source = directory.appendingPathComponent("alias-source.mov")
        try bytes.write(to: source)
        let stamp = MetadataValue.string("2026-05-15T11:00:00Z")
        for (common, movie) in [("createDate", "movieCreateDate"), ("modifyDate", "movieModifyDate")] {
            for invalid in [
                MetadataPatch(values: [common: stamp, movie: .string("2026-05-15T12:00:00Z")]),
                MetadataPatch(values: [common: stamp], removals: [movie]),
                MetadataPatch(values: [movie: stamp], removals: [common]),
                MetadataPatch(values: [movie: .string("1904-01-01T00:00:00.500Z")]),
                MetadataPatch(values: [common: .string("1904-01-01T00:00:00Z")])
            ] {
                let output = directory.appendingPathComponent(UUID().uuidString + ".mov")
                do {
                    _ = try await VideoMetadataWriter.write(source: source, output: output, patch: invalid)
                    XCTFail("An unrepresentable date reached a saved output")
                } catch ProbeError.unsupported { }
                XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
                XCTAssertEqual(try Data(contentsOf: source), bytes)
            }
            let equal = MetadataPatch(values: [common: stamp, movie: .string("2026-05-15T13:00:00+02:00")])
            let output = directory.appendingPathComponent(UUID().uuidString + ".mov")
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: equal)
            let fields = try VideoMetadataWriter.inspect(output)
            XCTAssertEqual(fields[common], stamp.text)
            XCTAssertEqual(fields[movie], stamp.text)
            XCTAssertNoThrow(try VideoMetadataFields.values(
                MetadataPatch(removals: [common, movie]), existing: [:], track: false
            ))
        }
    }

    func testUnrelatedEditsKeepNestedVersionedMetadataLayout() async throws {
        for patch in [MetadataPatch(values: ["movieCreateDate": .string("2026-04-05T06:07:08Z")]), MetadataPatch(removals: ["latitude", "longitude", "altitude"])] {
            let source = directory.appendingPathComponent(UUID().uuidString + ".mov")
            try structuralMovie(userData: Data()).write(to: source)
            try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: true)
            let output = directory.appendingPathComponent(UUID().uuidString + ".mov")
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
            let userData = try movieUserData(Data(contentsOf: output))
            let meta = try XCTUnwrap(boxes(userData).first { $0.type == "meta" })
            XCTAssertEqual(userData.subdata(in: meta.payload).prefix(4), word(0))
        }
    }

    func testMultipleMovieCameraContainersRemainAmbiguous() async throws {
        for duplicateDirect in [false, true] {
            let source = directory.appendingPathComponent("ambiguous-\(duplicateDirect).mov")
            try structuralMovie(userData: Data()).write(to: source)
            let metadata = try layoutFixtureMetadata()
            try rewriteFixtureMovie(source, metadata: metadata, nested: true,
                sibling: duplicateDirect ? Data() : metadata, extraDirect: duplicateDirect ? metadata : Data())
            try await assertRefused(Data(contentsOf: source))
        }
    }

    func testCameraMigrationPreservesDirectNonMdtaContainer() async throws {
        let source = directory.appendingPathComponent("separate-namespace.mov")
        try structuralMovie(userData: Data()).write(to: source)
        let other = box("meta", box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 13)))
        try rewriteFixtureMovie(source, metadata: layoutFixtureMetadata(), nested: true, extraDirect: other)
        let output = directory.appendingPathComponent("separate-namespace-edited.mov")
        _ = try await VideoMetadataWriter.write(source: source, output: output,
            patch: MetadataPatch(values: ["model": .string("Selected Camera")]))
        let bytes = try Data(contentsOf: output)
        _ = try onlyDirectCameraMetadata(bytes)
        let movie = try XCTUnwrap(boxes(bytes).last { $0.type == "moov" })
        let body = bytes.subdata(in: movie.payload)
        XCTAssertTrue(try boxes(body).contains { body.subdata(in: $0.range) == other })
    }

    func testSignedLocationUsesASCIIPeriodsOnEveryLocale() throws {
        let patch = MetadataPatch(values: ["latitude": .number(-0.125), "longitude": .number(9.5),
                                          "altitude": .number(-1.25)])
        let encoded = try VideoMetadataFields.values(patch, existing: [:], track: false)
        let entry = try XCTUnwrap(encoded[VideoMetadataFields.locationKey])
        XCTAssertEqual(entry, "-00.125000+009.500000-1.250000/")
    }

    func testExtraUnreferencedMediaFailsEvenWhenAllExposedSamplesPass() async throws {
        let source = directory.appendingPathComponent("test-source.mp4")
        let edited = directory.appendingPathComponent("test-edit.mp4")
        let damaged = directory.appendingPathComponent("extra-payload.mp4")
        try await makeNativeMOV(source, includeMetadata: false, kind: .mp4, includeAudio: true)
        let patch = MetadataPatch(values: ["make": .string("Test brand")])
        let copy = try await MetadataEngine.processMetadataPatch(source: source, output: edited, patch: patch)
        XCTAssertTrue(copy.integrity.checks.contains { $0.name == "movie media bytes" && $0.status == .passed })
        var altered = try Data(contentsOf: edited)
        altered.append(box("mdat", Data([9,8,7,6])))
        try altered.write(to: damaged, options: .withoutOverwriting)
        let report = try await MediaIntegrity.compareMetadata(source: source, output: damaged, patch: patch,
                                                             integrityPolicy: .allowAdditionalMetadataChanges)
        XCTAssertEqual(report.status, .mismatch)
        XCTAssertTrue(report.checks.contains { $0.name == "movie media bytes" && $0.status == .failed })
        XCTAssertTrue(report.checks.contains { $0.name == "movie playback tables" && $0.status == .passed })
        XCTAssertEqual(report.checks.filter { $0.name.contains("compressed data") && $0.status == .passed }.count, 2)
        XCTAssertTrue(report.checks.contains { $0.name == "requested metadata" && $0.status == .passed })
    }

    private func movieReadbackPatch() -> MetadataPatch {
        var values: [String: MetadataValue] = [
            "make": .string("Example Imaging"), "model": .string("Test Camera 2"),
            "lensModel": .string("Lab Prime"), "focalLength35mm": .number(24),
            "iso": .number(320), "exposureTime": .number(0.004), "fNumber": .number(1.78),
            "software": .string("Synthetic 2.0"), "comments": .string("Été"),
            "description": .string("Readback chart"), "author": .string("検証"),
            "artist": .string("Test Unit"), "latitude": .number(0), "longitude": .number(0)
        ]
        for key in VideoMetadataFields.dateKeys.union(["dateTimeOriginal"]) {
            values[key] = .string("2026-04-05T06:07:08-04:00")
        }
        return MetadataPatch(values: values)
    }

    func testExtendedReadbackOfGeneratedMovies() async throws {
        // Native Swift controls remain mandatory even where the additional
        // macOS arm64 generator is unavailable. These six run on the editor CI.
        guard ProcessInfo.processInfo.environment["EDITOR_GENERATED_MOVIES"] == "1",
              ProcessInfo.processInfo.environment["EDITOR_SYNTHETIC_READBACK"] == "1" else {
            throw XCTSkip("Additional generated movie suite is enabled in the macOS arm64 editor lane")
        }
        for input in try EditorReadbackSamples.generatedMovies() {
            let name = input.deletingPathExtension().lastPathComponent
            print("Generated movie control \(name)")
            let copy = directory.appendingPathComponent(input.lastPathComponent)
            try await EditorReadbackSamples.edit(input, copy, name: name, patch: movieReadbackPatch())
        }
    }

    func testEditorMovieReadbackSamples() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let name = kind.rawValue
            let input = directory.appendingPathComponent("test-source." + name)
            let edited = directory.appendingPathComponent("test-edit." + name)
            let removed = directory.appendingPathComponent("test-remove." + name)
            let rotate = kind == .mov
            try await makeNativeMOV(input, includeMetadata: false, kind: kind, includeAudio: true, fastStart: true,
                                    frameCount: 90, audioSampleRate: 48_000, noisyAudio: true,
                                    width: 320, height: 180, quarterTurn: rotate)
            try await EditorReadbackSamples.edit(input, edited, name: name, patch: movieReadbackPatch())
            try await EditorReadbackSamples.edit(edited, removed, name: name + "-removed",
                patch: MetadataPatch(removals: ["artist", "description", "latitude", "longitude"]))
            let result = try await MetadataEngine.inspect(removed)
            XCTAssertEqual(result.metadata["author"], "検証")
            XCTAssertEqual(result.metadata["comments"], "Été")
            XCTAssertEqual(result.metadata["model"], "Test Camera 2")
            XCTAssertEqual(result.metadata["iso"], "320")
        }
    }

    func testMovieCreditsAndNotesStayDistinctAcrossSetAndRemove() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("credit-\(kind.rawValue).\(kind.rawValue)")
            let first = directory.appendingPathComponent("all-\(kind.rawValue).\(kind.rawValue)")
            let second = directory.appendingPathComponent("two-\(kind.rawValue).\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            let patch = MetadataPatch(values: [
                "author": .string("Élodie"), "artist": .string("Actor"),
                "description": .string("Winter"), "comments": .string("夜景")
            ])
            let initial = try await MetadataEngine.processMetadataPatch(source: source, output: first, patch: patch)
            try patch.validateReadback(initial.outputInspection)
            XCTAssertTrue(initial.integrity.checks.allSatisfy { $0.status != .failed })
            let remove = MetadataPatch(removals: ["artist", "description"])
            let result = try await MetadataEngine.processMetadataPatch(source: first, output: second, patch: remove)
            try remove.validateReadback(result.outputInspection)
            XCTAssertEqual(result.outputInspection.metadata["author"], "Élodie")
            XCTAssertEqual(result.outputInspection.metadata["comments"], "夜景")
            try VideoMetadataWriter.verifyRemovals(second, patch: remove)
        }
    }

    func testLegacyCommentAndAuthorAreNotDeletedWithOtherCredits() async throws {
        let source = directory.appendingPathComponent("legacy-credits.mov")
        let one = directory.appendingPathComponent("legacy-selected.mov")
        let two = directory.appendingPathComponent("legacy-final.mov")
        func credit(_ atom: UInt32, _ value: String) -> Data {
            let bytes = Data(value.utf8)
            return word(UInt32(8 + bytes.count)) + word(atom) + bytes
        }
        let keep = credit(0xa9636d74, "a comment") + credit(0xa9617574, "an author") + box("auth", Data("author".utf8))
        let drop = credit(0xa9646573, "description") + credit(0xa9415254, "artist")
        try structuralMovie(userData: keep + drop).write(to: source)
        let other = MetadataPatch(removals:["artist","description"])
        _ = try await VideoMetadataWriter.write(source: source, output: one, patch: other)
        try VideoMetadataWriter.verifyRemovals(one, patch: other)
        XCTAssertEqual(try movieUserData(Data(contentsOf: one)), keep)
        let erase = MetadataPatch(removals:["comments","author"])
        XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(one, patch: erase))
        _ = try await VideoMetadataWriter.write(source: one, output: two, patch: erase)
        try VideoMetadataWriter.verifyRemovals(two, patch: erase)
    }

    func testSelectedMovieCopyrightAndDescriptionDoNotTriggerRetainedMetadataFailure() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("text-source.\(kind.rawValue)")
            let output = directory.appendingPathComponent("text-edited.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            let patch = MetadataPatch(values: ["copyright": .string("Synthetic owner"),
                                               "description": .string("Synthetic description")])
            let result = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: patch)
            XCTAssertFalse(result.integrity.checks.contains { $0.status == .failed }, "\(result.integrity.checks)")
            try patch.validateReadback(try await MetadataEngine.inspect(output))
        }
    }

    func testVideoApertureCanonicalizationPreservesRawAndMalformedValues() {
        XCTAssertEqual(VideoMetadataFields.canonicalValue("F1.78", for: "fNumber"), "1.78")
        XCTAssertEqual(VideoMetadataFields.canonicalValue("1.78", for: "fNumber"), "1.78")
        for value in ["F", "FNaN", "Finf", "F-1.78", "Funknown"] {
            XCTAssertEqual(VideoMetadataFields.canonicalValue(value, for: "fNumber"), value)
        }
        XCTAssertNil(VideoMetadataFields.canonicalValue(nil, for: "fNumber"))
        XCTAssertEqual(VideoMetadataFields.canonicalValue("F1.78", for: "lensModel"), "F1.78")
    }

    func testSynthetic4KWithAudioPreservesSamplesAndRecordsProcessingTime() async throws {
        let source = directory.appendingPathComponent("synthetic-4k.mp4"), output = directory.appendingPathComponent("synthetic-4k-edited.mp4")
        try await makeNativeMOV(source, includeMetadata: true, kind: .mp4, includeAudio: true,
                                fastStart: true, frameCount: 15, width: 3840, height: 2160)
        let originalHash = try WholeFileDigest.sha256(source)
        let start = Date()
        let result = try await MetadataEngine.processMetadataPatch(source: source, output: output,
            patch: MetadataPatch(values: ["make": .string("Apple"), "model": .string("Synthetic 4K Camera")]))
        let encoded = result.integrity.checks.filter { $0.name.contains("compressed data") }
        XCTAssertEqual(encoded.count, 2)
        XCTAssertTrue(encoded.allSatisfy { $0.status == .passed })
        XCTAssertFalse(result.integrity.checks.contains { $0.status == .failed })
        XCTAssertEqual(try WholeFileDigest.sha256(source), originalHash)
        print("Synthetic 4K H264/AAC metadata rewrite plus verification: \(Date().timeIntervalSince(start)) seconds; \(result.sourceInspection.byteCount) input bytes; 15 generated frames. This is a host fixture measurement, not a physical-device benchmark.")
    }

    func testMovieReadbackRefusesMissingAndDuplicateMovieHeaders() async throws {
        func brand(_ code: String) -> Data {
            Data([0, 0, 0, 16]) + Data("ftyp".utf8) + Data(code.utf8) + Data(repeating: 0, count: 4)
        }
        let atom = Data([0, 0, 0, 8]) + Data("moov".utf8)
        let media = Data([0, 0, 0, 9]) + Data("mdat".utf8) + Data([5])
        for count in [0, 2] {
            let file = directory.appendingPathComponent("header-\(count).mp4")
            let bytes = brand("mp42") + (count == 0 ? Data() : atom + atom) + media
            try bytes.write(to: file)
            XCTAssertEqual(try MetadataEngine.videoKind(file), .mp4)
            XCTAssertThrowsError(try VideoMetadataWriter.inspect(file))
            XCTAssertThrowsError(try VideoMetadataWriter.indexedMovieMetadataAliases(file))
            XCTAssertThrowsError(try VideoMetadataWriter.inspectVideoTrackMetadata(file))
            XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(file, patch: MetadataPatch(removals: ["make"])))
            if count == 0 {
                do {
                    _ = try await MetadataEngine.inspect(file)
                    XCTFail("Missing movie header was accepted")
                } catch ProbeError.unsupported { }
            }
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
        let unknown = directory.appendingPathComponent("unknown.mp4")
        try brand("XXXX").write(to: unknown)
        XCTAssertThrowsError(try MetadataEngine.videoKind(unknown))
    }

    func testMovieWriterRejectsUnknownBrandsUserDataAndDirectories() async throws {
        let brands = Data("XXXX".utf8) + word(0) + Data("ZZZZ".utf8) + word(0)
        try await assertRefused(structuralMovie(ftypPayload: brands))
        try await assertRefused(structuralMovie(userData: box("ZZZZ", Data([0]))))
        let output = directory.appendingPathComponent("unused.mov")
        do {
            _ = try await VideoMetadataWriter.write(source: directory, output: output, patch: CameraPatch())
            XCTFail("Directory accepted as a video file")
        } catch ProbeError.malformed { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testUneditedMovieBytesCannotProveAnUnwrittenEdit() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("source-empty.\(kind.rawValue)")
            let output = directory.appendingPathComponent("copy-empty.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            let original = try WholeFileDigest.sha256(source)
            let copy = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: MetadataPatch())
            XCTAssertEqual(copy.integrity.status, .verified)
            XCTAssertEqual(try WholeFileDigest.sha256(output), original)
            XCTAssertTrue(copy.integrity.checks.contains { $0.name == "exact complete file bytes" && $0.status == .passed })
            // Exact bytes satisfy the media check but cannot substitute for selected fields.
            let patch = MetadataPatch(values: [
                "make": .string("Example Imaging"), "lensModel": .string("Example Lens"),
                "iso": .number(320), "movieCreateDate": .string("2019-04-01T12:34:56Z")
            ])
            let report = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: patch,
                                                                 integrityPolicy: .allowAdditionalMetadataChanges)
            XCTAssertEqual(report.status, .mismatch)
            for name in ["requested movie dates", "requested metadata", "AVFoundation target make",
                         "AVFoundation target lensModel", "AVFoundation target iso"] {
                XCTAssertEqual(report.checks.first { $0.name == name }?.status, CheckStatus.failed, name)
            }
            XCTAssertEqual(try WholeFileDigest.sha256(source), original)
            XCTAssertEqual(try WholeFileDigest.sha256(output), original)
        }
    }

    func testRequestedMovieValuesAndRemovalsStayBlockingWithMatchingSamples() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("input-values.\(kind.rawValue)")
            let output = directory.appendingPathComponent("copy-values.\(kind.rawValue)")
            let cleared = directory.appendingPathComponent("cleared-values.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            let original = try WholeFileDigest.sha256(source)
            let patch = MetadataPatch(values: [
                "make": .string("Example Imaging"), "model": .string("Test Camera"),
                "lensModel": .string("Lab Prime"), "iso": .number(320),
                "fNumber": .number(1.78), "dateTimeOriginal": .string("2026-05-01T06:00:00-04:00")
            ])
            let seeded = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: patch,
                                                                       integrityPolicy: .allowAdditionalMetadataChanges)
            try patch.validateReadback(seeded.outputInspection)
            let seededHash = try WholeFileDigest.sha256(output)
            var wrong = patch
            wrong.values["make"] = .string("Different maker")
            wrong.values["iso"] = .number(321)
            wrong.values["fNumber"] = .number(1.8)
            wrong.values["dateTimeOriginal"] = .string("2026-05-01T10:00:01Z")
            let erase = MetadataPatch(removals: patch.targetedKeys.sorted())
            for supplied in [wrong, erase] {
                let report = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: supplied,
                                                                     integrityPolicy: .allowAdditionalMetadataChanges)
                XCTAssertEqual(report.status, .mismatch)
                XCTAssertEqual(report.checks.first { $0.name == "requested metadata" }?.status, CheckStatus.failed)
                for key in ["make", "iso", "fNumber", "dateTimeOriginal"] {
                    XCTAssertEqual(report.checks.first { $0.name == "AVFoundation target " + key }?.status,
                                   CheckStatus.failed, key)
                }
                if !supplied.removals.isEmpty {
                    XCTAssertEqual(report.checks.first { $0.name == "requested removal across movie stores" }?.status,
                                   CheckStatus.failed)
                }
                let streams = report.checks.filter { $0.name.contains("compressed data") }
                XCTAssertEqual(streams.count, 2)
                XCTAssertTrue(streams.allSatisfy { $0.status == .passed })
            }
            let result = try await MetadataEngine.processMetadataPatch(source: output, output: cleared, patch: erase,
                                                                       integrityPolicy: .allowAdditionalMetadataChanges)
            try erase.validateReadback(result.outputInspection)
            try VideoMetadataWriter.verifyRemovals(cleared, patch: erase)
            XCTAssertEqual(result.integrity.checks.first { $0.name == "requested removal across movie stores" }?.status,
                           CheckStatus.passed)
            XCTAssertEqual(try WholeFileDigest.sha256(source), original)
            XCTAssertEqual(try WholeFileDigest.sha256(output), seededHash)
        }
    }

    func testAutomaticProfileOnUntaggedNativeMoviesPreservesEncodedSamples() async throws {
        // No user fixture is used or uploaded. This covers the first edit of an
        // ordinary movie with no camera mdta and the full automatic camera plan.
        for (kind, includeAudio) in [(MediaKind.mov, false), (.mp4, false), (.mov, true), (.mp4, true)] {
            let suffix = includeAudio ? "audio" : "video"
            let source = directory.appendingPathComponent("automatic-source-\(suffix).\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: includeAudio, fastStart: includeAudio)
            let original = try WholeFileDigest.sha256(source)
            for (index, iso) in [123.0, 65535.0].enumerated() {
                let output = directory.appendingPathComponent("automatic-edited-\(suffix)-\(index).\(kind.rawValue)")
                var values: [String: MetadataValue] = [
                    "make": .string("Apple"), "model": .string("iPhone 15 Pro Max"),
                    "software": .string("18.6.2"),
                    "lensModel": .string("iPhone 15 Pro Max back triple camera 6.765mm f/1.78"),
                    "focalLength35mm": .number(24), "iso": .number(iso),
                    "exposureTime": .number(index == 0 ? 1.0 / 250 : 1.0 / 1000),
                    "fNumber": .number(1.78)
                ]
                for key in VideoMetadataFields.dateKeys.union(["dateTimeOriginal"]) {
                    values[key] = .string("2026-04-05T06:07:08-04:00")
                }
                let patch = MetadataPatch(values: values)
                // Keep the writer's diagnostic copy for this synthetic test so
                // every failing check can identify its layer without bypassing
                // MetadataEngine's production cleanup and rejection gate.
                _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
                let inspected = try await MetadataEngine.inspect(output)
                try patch.validateReadback(inspected)
                let raw = try VideoMetadataWriter.inspect(output)
                XCTAssertEqual(raw[VideoMetadataFields.trackKeys["fNumber"]!], "F1.78")
                XCTAssertEqual(raw["fNumber"], "1.78")
                let comparison = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: patch)
                XCTAssertFalse(comparison.checks.contains { $0.status == .failed }, "Synthetic \(kind) \(suffix): \(comparison.checks)")
                XCTAssertTrue(comparison.checks.contains { $0.name.contains("compressed data") && $0.status == .passed })
                let encodedChecks = comparison.checks.filter { $0.name.contains("compressed data") }
                XCTAssertEqual(encodedChecks.count, includeAudio ? 2 : 1)
                XCTAssertTrue(encodedChecks.allSatisfy { $0.status == .passed })
                XCTAssertEqual(try WholeFileDigest.sha256(source), original)
            }
        }
    }

    func testAutomaticProfileOnLongMultiChunkMoviesPreservesEveryAudioAndVideoSample() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("generated-multichunk-source.\(kind.rawValue)")
            let output = directory.appendingPathComponent("generated-multichunk-edited.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true,
                fastStart: true, frameCount: 240, audioSampleRate: 44_100, noisyAudio: true)
            let sourceBytes = try Data(contentsOf: source)
            let sourceBoxes = try boxes(sourceBytes)
            let movie = try XCTUnwrap(sourceBoxes.first { $0.type == "moov" })
            let media = try XCTUnwrap(sourceBoxes.first { $0.type == "mdat" })
            XCTAssertLessThan(movie.range.lowerBound, media.range.lowerBound, "Fixture must exercise fast-start relocation")
            let chunkCounts = try movieChunkCounts(sourceBytes)
            XCTAssertEqual(chunkCounts.count, 2)
            XCTAssertTrue(chunkCounts.allSatisfy { $0 > 1 }, "Fixture must contain multiple chunks on both tracks: \(chunkCounts)")
            var values: [String: MetadataValue] = [
                "make": .string("Apple"), "model": .string("iPhone 15 Pro Max"),
                "software": .string("18.6.2"),
                "lensModel": .string("iPhone 15 Pro Max back triple camera 6.765mm f/1.78"),
                "focalLength35mm": .number(24), "iso": .number(317),
                "exposureTime": .number(1.0 / 320), "fNumber": .number(1.78)
            ]
            for key in VideoMetadataFields.dateKeys.union(["dateTimeOriginal"]) {
                values[key] = .string("2026-04-05T06:07:08-04:00")
            }
            let patch = MetadataPatch(values: values)
            let report = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
            XCTAssertEqual(report.validatedTracks, 2)
            XCTAssertEqual(report.validatedChunks, chunkCounts.reduce(0, +))
            let inspected = try await MetadataEngine.inspect(output)
            try patch.validateReadback(inspected)
            let comparison = try await MediaIntegrity.compareMetadata(source: source, output: output, patch: patch)
            XCTAssertFalse(comparison.checks.contains { $0.status == .failed }, "Synthetic long \(kind): \(comparison.checks)")
            let encoded = comparison.checks.filter { $0.name.contains("compressed data") }
            XCTAssertEqual(encoded.count, 2)
            XCTAssertTrue(encoded.allSatisfy { $0.status == .passed })
            XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
            XCTAssertEqual(try movieChunkCounts(Data(contentsOf: output)), chunkCounts)
        }
    }

    func testSelfContainedAliasKeepsChunksAndTrackBytesAtOriginalOffsets() async throws {
        // A structural parser control, not a playable video or quality proof.
        let bytes = structuralMovie(referenceType: "alis")
        let source = directory.appendingPathComponent("source.mov")
        let output = directory.appendingPathComponent("output.mov")
        try bytes.write(to: source)
        let report = try await VideoMetadataWriter.write(source: source, output: output, patch: CameraPatch())
        let edited = try Data(contentsOf: output)
        let before = try boxes(bytes), after = try boxes(edited)
        let oldMovie = try XCTUnwrap(before.first { $0.type == "moov" })
        let newMovie = try XCTUnwrap(after.last { $0.type == "moov" })
        XCTAssertEqual(report.validatedTracks, 1)
        XCTAssertEqual(report.validatedChunks, 1)
        let media = try XCTUnwrap(before.first { $0.type == "mdat" })
        XCTAssertEqual(bytes.subdata(in: media.range), edited.subdata(in: media.range))
        let retired = try XCTUnwrap(after.first { $0.range.lowerBound == oldMovie.range.lowerBound })
        XCTAssertEqual(retired.type, "free")
        XCTAssertEqual(retired.range, oldMovie.range)
        XCTAssertTrue(edited.subdata(in: retired.payload).allSatisfy { $0 == 0 })
        let originalTrack = try XCTUnwrap(boxes(bytes.subdata(in: oldMovie.payload)).first { $0.type == "trak" })
        let editedTrack = try XCTUnwrap(boxes(edited.subdata(in: newMovie.payload)).first { $0.type == "trak" })
        XCTAssertEqual(bytes.subdata(in: oldMovie.payload).subdata(in: originalTrack.range),
                       edited.subdata(in: newMovie.payload).subdata(in: editedTrack.range))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testMovieWithCsgmCompactSampleToGroupBoxesIsAcceptedAndRewritten() async throws {
        let csgmBoxes = box("csgm", word(0) + Data([1, 2, 3, 4])) + box("csgm", word(0) + Data([5, 6, 7, 8]))
        let bytes = structuralMovie(sampleTableExtra: csgmBoxes)
        let source = directory.appendingPathComponent("csgm-source.mov")
        let output = directory.appendingPathComponent("csgm-output.mov")
        try bytes.write(to: source)
        let report = try await VideoMetadataWriter.write(
            source: source,
            output: output,
            patch: MetadataPatch(values: ["make": .string("Apple"), "model": .string("iPhone 15 Pro")])
        )
        XCTAssertEqual(report.validatedTracks, 1)
        XCTAssertEqual(report.validatedChunks, 1)
        let edited = try Data(contentsOf: output)
        let before = try boxes(bytes), after = try boxes(edited)
        let oldMovie = try XCTUnwrap(before.first { $0.type == "moov" })
        let newMovie = try XCTUnwrap(after.last { $0.type == "moov" })
        XCTAssertGreaterThan(newMovie.range.count, 0)

        // Verify media data payload in mdat is byte-for-byte immutable
        let media = try XCTUnwrap(before.first { $0.type == "mdat" })
        XCTAssertEqual(bytes.subdata(in: media.range), edited.subdata(in: media.range))

        // Verify retired old movie is converted to zeroed free space
        let retired = try XCTUnwrap(after.first { $0.range.lowerBound == oldMovie.range.lowerBound })
        XCTAssertEqual(retired.type, "free")
        XCTAssertEqual(retired.range, oldMovie.range)
        XCTAssertTrue(edited.subdata(in: retired.payload).allSatisfy { $0 == 0 })

        // Verify csgm atoms are retained intact inside new movie's sample table
        let moovData = edited.subdata(in: newMovie.payload)
        let newTrak = try XCTUnwrap(boxes(moovData).first { $0.type == "trak" })
        let trakData = moovData.subdata(in: newTrak.payload)
        let newMdia = try XCTUnwrap(boxes(trakData).first { $0.type == "mdia" })
        let mdiaData = trakData.subdata(in: newMdia.payload)
        let newMinf = try XCTUnwrap(boxes(mdiaData).first { $0.type == "minf" })
        let minfData = mdiaData.subdata(in: newMinf.payload)
        let newStbl = try XCTUnwrap(boxes(minfData).first { $0.type == "stbl" })
        let stblData = minfData.subdata(in: newStbl.payload)
        let stblChildren = try boxes(stblData)
        let csgmChildren = stblChildren.filter { $0.type == "csgm" }
        XCTAssertEqual(csgmChildren.count, 2)
        XCTAssertEqual(stblData.subdata(in: csgmChildren[0].payload), word(0) + Data([1, 2, 3, 4]))
        XCTAssertEqual(stblData.subdata(in: csgmChildren[1].payload), word(0) + Data([5, 6, 7, 8]))
    }

    func testApertureUsesAppleKeyAndRetiresOnlySelectedLegacyIris() async throws {
        let apple = "com.apple.quicktime.camera.lens_irisfnumber"
        let legacy = "org.smpte.rdd18.lens.irisfnumber"
        XCTAssertEqual(VideoMetadataFields.trackKeys["fNumber"], apple)
        let keys = box("keys", word(0) + word(1) + box("mdta", Data(legacy.utf8)))
        let value = box("data", word(1) + word(0) + Data("F2.8".utf8))
        let items = box("ilst", word(UInt32(value.count + 8)) + word(1) + value)
        let handler = box("hdlr", word(0) + word(0) + Data("mdta".utf8) + Data(repeating: 0, count: 13))
        let metadata = box("meta", handler + keys + items)
        let source = directory.appendingPathComponent("old-aperture.mov")
        let edited = directory.appendingPathComponent("new-aperture.mov")
        let retained = directory.appendingPathComponent("retained-aperture.mov")
        let erased = directory.appendingPathComponent("removed-aperture.mov")
        let bytes = structuralMovie(userData: metadata, mediaUserData: metadata, videoTrackCount: 2, trackMeta: metadata)
        try bytes.write(to: source)
        let removal = MetadataPatch(removals: ["fNumber"])
        XCTAssertEqual(try VideoMetadataWriter.inspect(source)["fNumber"], "2.8")
        XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(source, patch: removal))
        _ = try await VideoMetadataWriter.write(source: source, output: retained,
            patch: MetadataPatch(values: ["model": .string("Updated")]))
        XCTAssertEqual(try VideoMetadataWriter.inspect(retained)[legacy], "F2.8")
        _ = try await VideoMetadataWriter.write(source: source, output: edited,
            patch: MetadataPatch(values: ["fNumber": .number(1.78)]))
        let tracks = try VideoMetadataWriter.inspectVideoTrackMetadata(edited)
        XCTAssertEqual(tracks.count, 2)
        for track in tracks {
            XCTAssertEqual(track[apple], "F1.78")
            XCTAssertNil(track[legacy])
        }
        XCTAssertNil(try Data(contentsOf: edited).range(of: Data("F2.8".utf8)))
        XCTAssertEqual(try VideoMetadataWriter.inspect(edited)["fNumber"], "1.78")
        XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(edited, patch: removal))
        for file in [source, edited] {
            let clean = erased.appendingPathExtension(file.lastPathComponent)
            _ = try await VideoMetadataWriter.write(source: file, output: clean, patch: removal)
            try VideoMetadataWriter.verifyRemovals(clean, patch: removal)
            XCTAssertNil(try VideoMetadataWriter.inspect(clean)["fNumber"])
        }
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testTrackMetadataInspectorKeepsValuesSeparateAcrossVideoTracks() async throws {
        let source = directory.appendingPathComponent("two-video-track-source.mov")
        let output = directory.appendingPathComponent("two-video-track-output.mov")
        let removed = directory.appendingPathComponent("two-video-track-removed.mov")
        try structuralMovie(videoTrackCount: 2).write(to: source)
        _ = try await VideoMetadataWriter.write(source: source, output: output,
            patch: MetadataPatch(values: ["lensModel": .string("Requested Lens")]))

        let tracks = try VideoMetadataWriter.inspectVideoTrackMetadata(output)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0]["com.apple.quicktime.camera.lens_model"], "Requested Lens")
        XCTAssertEqual(tracks[1]["com.apple.quicktime.camera.lens_model"], "Requested Lens")

        _ = try await VideoMetadataWriter.write(source: output, output: removed,
            patch: MetadataPatch(removals: ["lensModel"]))
        let removedTracks = try VideoMetadataWriter.inspectVideoTrackMetadata(removed)
        XCTAssertEqual(removedTracks.count, 2)
        let removalStatuses = removedTracks.map {
            $0["com.apple.quicktime.camera.lens_model"] == nil && $0["lensModel"] == nil ? CheckStatus.passed : .failed
        }
        XCTAssertEqual(MediaIntegrity.videoTrackReadbackStatus(removalStatuses, expectedTrackCount: 2), .passed)
    }

    func testTrackEditPreservesNonMdtaMetaAndRefusesDuplicateMdtaContainers() async throws {
        let nonMdta = box("meta", word(0) + box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 12)) + box("free", Data([1, 2, 3, 4])))
        let source = directory.appendingPathComponent("track-non-mdta.mov")
        let output = directory.appendingPathComponent("track-non-mdta-edited.mov")
        try structuralMovie(trackMeta: nonMdta).write(to: source)
        _ = try await VideoMetadataWriter.write(source: source, output: output,
            patch: MetadataPatch(values: ["lensModel": .string("Requested Lens")]))
        let edited = try Data(contentsOf: output)
        let movie = try XCTUnwrap(boxes(edited).last { $0.type == "moov" })
        let track = try XCTUnwrap(boxes(edited.subdata(in: movie.payload)).first { $0.type == "trak" })
        XCTAssertTrue(try boxes(edited.subdata(in: movie.payload).subdata(in: track.payload)).contains {
            $0.type == "meta" && edited.subdata(in: movie.payload).subdata(in: track.payload).subdata(in: $0.range) == nonMdta
        })

        let seed = directory.appendingPathComponent("track-metadata-seed.mov")
        let seedSource = directory.appendingPathComponent("track-metadata-seed-source.mov")
        let duplicateSource = directory.appendingPathComponent("track-metadata-duplicate.mov")
        // Keep the first fixture immutable. Reusing and overwriting `source` here
        // can leave URL.resourceValues with its earlier, larger cached file size.
        try structuralMovie().write(to: seedSource)
        _ = try await VideoMetadataWriter.write(source: seedSource, output: seed,
            patch: MetadataPatch(values: ["lensModel": .string("Existing Lens")]))
        let trackMetadata = try firstTrackMetadataAtom(Data(contentsOf: seed))
        let duplicateBytes = structuralMovie(trackUserData: trackMetadata, trackMeta: trackMetadata)
        try duplicateBytes.write(to: duplicateSource)
        let duplicateOutput = directory.appendingPathComponent("track-metadata-duplicate-output.mov")
        do {
            _ = try await VideoMetadataWriter.write(source: duplicateSource, output: duplicateOutput,
                patch: MetadataPatch(values: ["lensModel": .string("Requested Lens")]))
            XCTFail("Editing ambiguous track metadata must be refused")
        } catch ProbeError.unsupported { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicateOutput.path))
        XCTAssertEqual(try Data(contentsOf: duplicateSource), duplicateBytes)
    }

    func testConcurrentMovieWritersRefuseTheOtherOwnersDestination() async throws {
        let source = directory.appendingPathComponent("original.mov")
        let output = directory.appendingPathComponent("single.mov")
        let bytes = structuralMovie(userData: Data()) + box("free", Data(repeating: 0, count: 2_097_152))
        try bytes.write(to: source)
        let labels = await withTaskGroup(of: String.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let value = "Lab \(index)"
                    do {
                        _ = try await VideoMetadataWriter.write(source: source, output: output,
                            patch: MetadataPatch(values: ["model": .string(value)]))
                        return value
                    } catch ProbeError.outputExists {
                        return "occupied"
                    } catch {
                        return "unexpected"
                    }
                }
            }
            var labels = [String]()
            for await label in group { labels.append(label) }
            return labels
        }
        let winners = labels.filter { $0.hasPrefix("Lab ") }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(labels.filter { $0 == "occupied" }.count, 15)
        XCTAssertEqual(try VideoMetadataWriter.inspect(output)["model"], winners.first)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["original.mov", "single.mov"])
    }

    func testWriterUsesOpenedFileLengthWhenURLHasStaleCachedSize() async throws {
        let source = directory.appendingPathComponent("stale-size-source.mov")
        let output = directory.appendingPathComponent("stale-size-output.mov")
        let handler = box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 12))
        let retainedMetadata = box("meta", word(0) + handler + box("free", Data(repeating: 0, count: 128)))
        let largeFixture = structuralMovie(trackMeta: retainedMetadata)
        let currentFixture = structuralMovie(userData: Data())
        try largeFixture.write(to: source)
        let cachedSize = try XCTUnwrap(source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertGreaterThan(cachedSize, currentFixture.count)

        // Deliberately replace the file after priming URL's larger cached size.
        // This reproduces stale URL.resourceValues without mutating a writer input.
        try currentFixture.write(to: source)
        XCTAssertEqual(try Data(contentsOf: source), currentFixture)
        _ = try await VideoMetadataWriter.write(source: source, output: output,
            patch: MetadataPatch(values: ["model": .string("Fresh File Size")]))

        XCTAssertEqual(try Data(contentsOf: source), currentFixture)
        XCTAssertEqual(try VideoMetadataWriter.inspect(output)["model"], "Fresh File Size")
    }

    func testExtendedSizeFtypWorksAndInvalidCompatibleBrandPaddingIsRefused() async throws {
        let extended = directory.appendingPathComponent("extended-ftyp.mov")
        let output = directory.appendingPathComponent("extended-ftyp-edited.mov")
        // Extended ftyp adds eight bytes before mdat, so the chunk must point to
        // the mdat payload at byte 40 rather than the ordinary fixture's byte 32.
        try structuralMovie(chunkOffset: 40, extendedFtyp: true).write(to: extended)
        _ = try await VideoMetadataWriter.write(source: extended, output: output, patch: CameraPatch())
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))

        let malformed = structuralMovie(ftypPayload: Data("qt  ".utf8) + word(0) + Data([0x71]))
        try await assertRefused(malformed)
    }

    func testMovieWithUnqualifiedSampleTableAtomIsStrictlyRefused() async throws {
        let unqualifiedBox = box("unkn", Data([1, 2, 3, 4]))
        let bytes = structuralMovie(sampleTableExtra: unqualifiedBox)
        try await assertRefused(bytes)
    }

    func testExternalAliasesAndURLsAndUnknownReferenceFlagsAreRefused() async throws {
        for type in ["alis", "url "] {
            try await assertRefused(structuralMovie(referenceType: type, referencePayload: word(0) + Data("external".utf8)))
            try await assertRefused(structuralMovie(referenceType: type, referencePayload: word(1) + Data([0])))
            try await assertRefused(structuralMovie(referenceType: type, referencePayload: word(3)))
            try await assertRefused(structuralMovie(referenceType: type, referencePayload: word(0x01000001)))
        }
        try await assertRefused(structuralMovie(referenceType: "rsrc"))
    }

    func testRemovalChecksLegacyRecordsAtMovieTrackAndMediaLevels() async throws {
        func text(_ id: UInt32) -> Data {
            let bytes = Data("synthetic selected value".utf8)
            return word(UInt32(8 + bytes.count)) + word(id) + bytes
        }
        let chapter = box("chpl", Data("keep chapter bytes".utf8))
        let metadata = text(0xa9646573) + text(0xa9637072) + text(0xa9646179) + box("kywd", Data("synthetic keywords".utf8))
        let bytes = structuralMovie(userData: metadata + chapter, trackUserData: metadata, mediaUserData: metadata)
        let source = directory.appendingPathComponent("legacy-input.mov")
        let output = directory.appendingPathComponent("legacy-output.mov")
        try bytes.write(to: source)
        let selected = MetadataPatch(removals: ["description", "copyright", "dateTimeOriginal", "keywords"])
        for field in selected.removals {
            XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(source, patch: MetadataPatch(removals: [field])))
        }
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: selected)
        try VideoMetadataWriter.verifyRemovals(output, patch: selected)
        let result = try Data(contentsOf: output)
        XCTAssertNil(result.range(of: Data("synthetic selected value".utf8)))
        XCTAssertNil(result.range(of: Data("synthetic keywords".utf8)))
        XCTAssertEqual(try movieUserData(result), chapter)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        let media = try XCTUnwrap(boxes(bytes).first { $0.type == "mdat" })
        XCTAssertEqual(result.subdata(in: media.range), bytes.subdata(in: media.range))
    }

    private func indexedText(_ key: String, _ text: String, copies: Int = 1) -> Data {
        let keys = box("keys", word(0) + word(1) + box("mdta", Data(key.utf8)))
        let data = box("data", word(1) + word(0) + Data(text.utf8))
        let item = word(UInt32(data.count + 8)) + word(1) + data
        let list = (0..<copies).reduce(into: Data()) { bytes, _ in bytes.append(item) }
        let handler = box("hdlr", word(0) + word(0) + Data("mdta".utf8) + Data(repeating: 0, count: 13))
        return box("meta", handler + keys + box("ilst", list))
    }

    private func countedTag(_ name: UInt32, _ text: String) -> Data {
        let bytes = Data(text.utf8)
        return word(UInt32(bytes.count + 12)) + word(name) + word(UInt32(bytes.count) << 16) + bytes
    }

    func testMovieSetRetiresCompetingValuesAcrossTrackAndMediaStores() async throws {
        let metadata = try layoutFixtureMetadata()
        let legacy = countedTag(0xa96d6f64, "Old Legacy Model")
        let keep = countedTag(0xa9637079, "Keep copyright") + countedTag(0xa96e616d, "Track title")
        let source = directory.appendingPathComponent("scoped-set-in.mov")
        let output = directory.appendingPathComponent("scoped-set-out.mov")
        let selected = MetadataPatch(values: ["model": .string("Selected model")])
        let original = structuralMovie(userData: metadata, trackUserData: legacy + keep,
                                       mediaUserData: metadata + legacy, videoTrackCount: 2, trackMeta: metadata)
        try original.write(to: source)
        let before = try WholeFileDigest.sha256(source)
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: selected)
        let result = try Data(contentsOf: output)
        XCTAssertNil(result.range(of: Data("Old Model".utf8)))
        XCTAssertNil(result.range(of: Data("Old Legacy Model".utf8)))
        XCTAssertNotNil(result.range(of: keep))
        let tracks = try VideoMetadataWriter.inspectVideoTrackMetadata(output)
        XCTAssertEqual(tracks.count, 2)
        for track in tracks {
            XCTAssertNil(track["com.apple.quicktime.model"])
            XCTAssertEqual(track["com.apple.quicktime.make"], "Old Maker")
        }
        XCTAssertEqual(try VideoMetadataWriter.inspect(output)["model"], "Selected model")
        let media = try XCTUnwrap(boxes(original).first { $0.type == "mdat" })
        XCTAssertEqual(result.subdata(in: media.range), original.subdata(in: media.range))
        XCTAssertEqual(try WholeFileDigest.sha256(source), before)
    }

    func testTrackSetRetiresCompetingMovieAndMediaAliases() async throws {
        let lens = try XCTUnwrap(VideoMetadataFields.trackKeys["lensModel"])
        let stale = indexedText(lens, "Stale lens")
        let kept = box("free", Data("Keep header".utf8))
        let source = directory.appendingPathComponent("scoped-lens-in.mov")
        let output = directory.appendingPathComponent("scoped-lens-out.mov")
        let original = structuralMovie(userData: stale + kept, trackUserData: stale, videoTrackCount: 2, mediaMeta: stale)
        try original.write(to: source)
        let before = try WholeFileDigest.sha256(source)
        let patch = MetadataPatch(values: ["lensModel": .string("New lens")])
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
        let result = try Data(contentsOf: output)
        XCTAssertNil(result.range(of: Data("Stale lens".utf8)))
        XCTAssertNotNil(result.range(of: kept))
        XCTAssertEqual(try VideoMetadataWriter.inspect(output)["lensModel"], "New lens")
        let tracks = try VideoMetadataWriter.inspectVideoTrackMetadata(output)
        XCTAssertEqual(tracks.compactMap { $0[lens] }, ["New lens", "New lens"])
        XCTAssertEqual(try WholeFileDigest.sha256(source), before)
    }

    func testMovieSetsPreserveSiblingsNormalizeDuplicatesAndRefreshLegacyValues() async throws {
        let source = directory.appendingPathComponent("old-tags.mov")
        let output = directory.appendingPathComponent("new-tags.mov")
        let removed = directory.appendingPathComponent("tags-cleared.mov")
        let title = try XCTUnwrap(VideoMetadataFields.keys["title"])
        let legacyCamera = countedTag(0xa96d616b, "Maker") + countedTag(0xa96d6f64, "Model")
        let legacyText = countedTag(0xa96e616d, "Prior title") + countedTag(0xa9637079, "Prior rights")
        let siblings = legacyCamera + legacyPoint("+11.000000+071.000000/")
        let sourceBytes = structuralMovie(userData: siblings + legacyText + legacyText + indexedText(title, "Prior title", copies: 2))
        try sourceBytes.write(to: source)
        let before = try WholeFileDigest.sha256(source)
        XCTAssertThrowsError(try VideoMetadataWriter.inspect(source))
        let patch = MetadataPatch(values: ["title": .string("Revised"), "copyright": .string("Updated rights")])
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
        let metadata = try VideoMetadataWriter.inspect(output)
        XCTAssertEqual(metadata["title"], "Revised")
        XCTAssertEqual(metadata["copyright"], "Updated rights")
        XCTAssertEqual(metadata["make"], "Maker")
        XCTAssertEqual(metadata["model"], "Model")
        XCTAssertTrue(metadata["latitude"] == "11" && metadata["longitude"] == "71")
        let result = try Data(contentsOf: output)
        let userData = try movieUserData(result)
        XCTAssertTrue(userData.starts(with: siblings))
        let records = try boxes(userData)
        XCTAssertEqual(records.filter { $0.code == 0xa96e616d }.count, 1)
        XCTAssertEqual(records.filter { $0.code == 0xa9637079 }.count, 1)
        XCTAssertNil(result.range(of: Data("Prior".utf8)))
        let clear = MetadataPatch(removals: ["title", "copyright"])
        _ = try await VideoMetadataWriter.write(source: output, output: removed, patch: clear)
        try VideoMetadataWriter.verifyRemovals(removed, patch: clear)
        XCTAssertTrue(try movieUserData(Data(contentsOf: removed)).starts(with: siblings))
        XCTAssertEqual(try WholeFileDigest.sha256(source), before)
    }

    func testNestedTrackInspectorRefusesCompetingAliases() throws {
        let lens = try XCTUnwrap(VideoMetadataFields.trackKeys["lensModel"])
        let direct = indexedText(lens, "Preferred")
        for key in [lens, "lensModel"] {
            let source = directory.appendingPathComponent("alias-\(key.count).mov")
            let bytes = structuralMovie(trackUserData: indexedText(key, "Other"), trackMeta: direct)
            try bytes.write(to: source)
            XCTAssertThrowsError(try VideoMetadataWriter.inspectVideoTrackMetadata(source))
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
    }

    func testPlayableCaptureEditsLeaveNoStaleCameraValuesInAnyScope() async throws {
        let model = try XCTUnwrap(VideoMetadataFields.keys["model"])
        let lens = try XCTUnwrap(VideoMetadataFields.trackKeys["lensModel"])
        let wrongModel = indexedText(model, "Earlier camera model")
        let wrongLens = indexedText(lens, "Earlier camera lens")
        let selected = MetadataPatch(values: ["model": .string("Selected camera"), "lensModel": .string("Selected lens")])
        let erase = MetadataPatch(removals: ["model", "lensModel"])
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("alternate-camera.\(kind.rawValue)")
            let output = directory.appendingPathComponent("updated-camera.\(kind.rawValue)")
            let removed = directory.appendingPathComponent("erased-camera.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            var bytes = try Data(contentsOf: source)
            let movie = try XCTUnwrap(boxes(bytes).last { $0.type == "moov" })
            let body = bytes.subdata(in: movie.payload)
            var replacement = Data()
            var count = 0
            for child in try boxes(body) {
                if child.type == "trak" {
                    let track = body.subdata(in: child.payload)
                    var rebuilt = Data()
                    for item in try boxes(track) {
                        if item.type == "mdia" {
                            let media = track.subdata(in: item.payload)
                            rebuilt.append(box("mdia", media + box("udta", wrongLens)))
                        } else { rebuilt.append(track.subdata(in: item.range)) }
                    }
                    replacement.append(box("trak", rebuilt + wrongModel))
                    count += 1
                } else if child.type != "meta" && child.type != "udta" {
                    replacement.append(body.subdata(in: child.range))
                }
            }
            XCTAssertEqual(count, 2)
            bytes.replaceSubrange(movie.range.lowerBound + 4..<movie.range.lowerBound + 8, with: Data("free".utf8))
            bytes.replaceSubrange(movie.payload, with: Data(repeating: 0, count: movie.payload.count))
            bytes.append(box("moov", replacement + wrongLens))
            try bytes.write(to: source)
            let digest = try WholeFileDigest.sha256(source)
            let original = try await MetadataEngine.inspect(source)
            XCTAssertEqual(original.metadata["model"], "Earlier camera model")
            XCTAssertEqual(original.metadata["lensModel"], "Earlier camera lens")
            XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(source, patch: erase))
            let changed = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: selected)
            try selected.validateReadback(changed.outputInspection)
            XCTAssertTrue(changed.integrity.checks.allSatisfy { $0.status != .failed })
            XCTAssertEqual(changed.integrity.checks.filter { $0.name.contains("compressed data") && $0.status == .passed }.count, 2)
            let edited = try Data(contentsOf: output)
            XCTAssertNil(edited.range(of: Data("Earlier camera".utf8)))
            let media = try XCTUnwrap(boxes(bytes).first { $0.type == "mdat" })
            XCTAssertEqual(edited.subdata(in: media.range), bytes.subdata(in: media.range))
            XCTAssertEqual(try VideoMetadataWriter.inspectVideoTrackMetadata(output).compactMap { $0[lens] }, ["Selected lens"])
            let clean = try await MetadataEngine.processMetadataPatch(source: output, output: removed, patch: erase)
            XCTAssertEqual(clean.integrity.checks.filter { $0.name.contains("compressed data") && $0.status == .passed }.count, 2)
            try VideoMetadataWriter.verifyRemovals(removed, patch: erase)
            XCTAssertEqual(try WholeFileDigest.sha256(source), digest)
        }
    }

    func testMediaMetadataPlaybackProofAcceptsOnlyRequestedItemRetirement() async throws {
        let originalMetadata = try layoutFixtureMetadata()
        let source = directory.appendingPathComponent("media-proof-in.mov")
        let output = directory.appendingPathComponent("media-proof-out.mov")
        let damaged = directory.appendingPathComponent("media-proof-different.mov")
        let keep = box("free", Data("unchanged".utf8))
        let original = structuralMovie(userData: keep, mediaMeta: originalMetadata)
        try original.write(to: source)
        let before = try WholeFileDigest.sha256(source)
        let remove = MetadataPatch(removals: ["model"])
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: remove)
        try VideoMetadataWriter.verifyRemovals(output, patch: remove)
        func proof(_ copy: URL, _ patch: MetadataPatch) throws -> [CheckStatus] {
            try MoviePlaybackEvidence.checks(source: source, copy: copy, patch: patch)
                .filter { $0.name == "movie playback tables" }.map(\.status)
        }
        XCTAssertEqual(try proof(source, MetadataPatch()), [.passed])
        XCTAssertEqual(try proof(source, remove), [.failed])
        XCTAssertEqual(try proof(output, remove), [.passed])
        XCTAssertEqual(try proof(output, MetadataPatch()), [.failed])
        XCTAssertEqual(try proof(output, MetadataPatch(removals: ["make"])), [.failed])
        var altered = try Data(contentsOf: output)
        let field = try XCTUnwrap(altered.range(of: Data("Old Maker".utf8)))
        altered[field.lowerBound] ^= 1
        try altered.write(to: damaged)
        XCTAssertEqual(try proof(damaged, remove), [.failed])
        let replace = MetadataPatch(values: ["model": .string("Another model")])
        let changed = directory.appendingPathComponent("media-proof-set.mov")
        _ = try await VideoMetadataWriter.write(source: source, output: changed, patch: replace)
        XCTAssertEqual(try proof(changed, replace), [.passed])
        XCTAssertEqual(try VideoMetadataWriter.inspect(changed)["model"], "Another model")
        let title = MetadataPatch(values: ["title": .string("A film")])
        let other = directory.appendingPathComponent("media-proof-title.mov")
        _ = try await VideoMetadataWriter.write(source: source, output: other, patch: title)
        XCTAssertEqual(try proof(other, title), [.passed])
        XCTAssertNotNil(try Data(contentsOf: other).range(of: originalMetadata))
        XCTAssertEqual(try WholeFileDigest.sha256(source), before)
    }

    func testRemovalFindsMovieKeyRepeatedInTrackAndMediaMetadata() async throws {
        let duplicate = try layoutFixtureMetadata()
        let source = directory.appendingPathComponent("multiple-scopes.mov")
        let output = directory.appendingPathComponent("multiple-scopes-clean.mov")
        let bytes = structuralMovie(userData: duplicate, mediaUserData: duplicate, videoTrackCount: 2, trackMeta: duplicate)
        try bytes.write(to: source)
        let selected = MetadataPatch(removals: ["model"])
        XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(source, patch: selected))
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: selected)
        try VideoMetadataWriter.verifyRemovals(output, patch: selected)
        let result = try Data(contentsOf: output)
        XCTAssertNil(result.range(of: Data("Old Model".utf8)))
        XCTAssertNotNil(result.range(of: Data("Old Maker".utf8)))
        XCTAssertNotNil(result.range(of: Data("Retained label".utf8)))
        XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(output, patch: MetadataPatch(removals: ["make"])))
    }

    func testFullGPSReplacementCannotLeaveAnAlternateLocation() async throws {
        let other = "+11.123456-029.654321+41.5/"
        let patch = MetadataPatch(values: ["latitude": .number(-12.5), "longitude": .number(44.25), "altitude": .number(2.5)])
        let handler = box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 13))
        let data = box("data", word(1) + word(0) + Data(other.utf8))
        let item = word(UInt32(data.count + 8)) + word(0xa978797a) + data
        let store = box("meta", word(0) + handler + box("ilst", item))
        let sources = [structuralMovie(userData: store), structuralMovie(trackUserData: store),
                       structuralMovie(mediaUserData: store), structuralMovie(trackMeta: store),
                       structuralMovie(userData: box("ID32", data)), structuralMovie(mediaUserData: box("ILST", data))]
        for (index, bytes) in sources.enumerated() {
            let source = directory.appendingPathComponent("supplemental-\(index).mov")
            let allowed = directory.appendingPathComponent("retained-\(index).mov")
            let blocked = directory.appendingPathComponent("conflict-\(index).mov")
            try bytes.write(to: source)
            _ = try await VideoMetadataWriter.write(source: source, output: allowed, patch: MetadataPatch(values: ["title": .string("Edited")]))
            XCTAssertTrue(try Data(contentsOf: allowed).contains(data))
            do {
                _ = try await VideoMetadataWriter.write(source: source, output: blocked, patch: patch)
                XCTFail("GPS change would preserve an unchecked location in store \(index)")
            } catch ProbeError.unsupported { }
            XCTAssertFalse(FileManager.default.fileExists(atPath: blocked.path))
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
    }

    func testVerifyGPSChangesAcrossEverySupportedStore() async throws {
        let original = directory.appendingPathComponent("gps-aliases.mov")
        let output = directory.appendingPathComponent("gps-complete.mov")
        let wrong = "+11.123456-029.654321+41.5/"
        let point = "-12.500000+044.250000+2.500000/"
        let patch = MetadataPatch(values: ["latitude": .number(-12.5), "longitude": .number(44.25), "altitude": .number(2.5)])
        try structuralMovie(userData: legacyPoint(wrong), trackMeta: indexedPoint(wrong)).write(to: original)
        _ = try await VideoMetadataWriter.write(source: original, output: output, patch: patch)
        XCTAssertNoThrow(try VideoMetadataWriter.verifyRemovals(output, patch: patch))
        XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(original, patch: patch))
        let valid = indexedPoint(point)
        let checker = RemovalEvidence(patch)
        XCTAssertNoThrow(try checker.verify(valid + box("udta", legacyPoint(point))))
        XCTAssertThrowsError(try checker.verify(box("free", Data(point.utf8))))
        for stale in [wrong, "-12.500000+044.250000/", "-12.500000+044.250000+2.501000/"] {
            let rival = box("udta", legacyPoint(stale))
            let embedded = box("trak", box("mdia", indexedPoint(stale)))
            XCTAssertThrowsError(try checker.verify(valid + rival))
            XCTAssertThrowsError(try checker.verify(valid + embedded))
        }
    }

    func testAlternateItemListBlocksOnlyConflictingRemoval() async throws {
        let source = directory.appendingPathComponent("item-list.mov")
        let blocked = directory.appendingPathComponent("item-list-blocked.mov")
        let allowed = directory.appendingPathComponent("item-list-allowed.mov")
        let handler = box("hdlr", word(0) + word(0) + Data("mdir".utf8) + Data(repeating: 0, count: 13))
        let list = box("ilst", box("desc", box("data", word(1) + word(0) + Data("test string".utf8))))
        let other = box("meta", word(0) + handler + list)
        try structuralMovie(userData: other).write(to: source)
        do {
            _ = try await VideoMetadataWriter.write(source: source, output: blocked, patch: MetadataPatch(removals: ["description"]))
            XCTFail("A competing ItemList value survived removal")
        } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: blocked.path)) }
        _ = try await VideoMetadataWriter.write(source: source, output: allowed, patch: MetadataPatch(removals: ["model"]))
        XCTAssertEqual(try movieUserData(Data(contentsOf: allowed)), other)
    }

    func testIndependentRemovalChecksAllVersionedDatesAndRejectsTruncation() throws {
        let dates = word(0x01000000) + qword(0) + qword(42)
        let movie = box("mvhd", dates) + box("trak", box("tkhd", dates) + box("mdia", box("mdhd", dates)))
        let created = RemovalEvidence(MetadataPatch(removals: ["createDate", "mediaCreateDate", "trackCreateDate"]))
        XCTAssertNoThrow(try created.verify(movie))
        for key in ["movieModifyDate", "modifyDate", "trackModifyDate", "mediaModifyDate"] {
            XCTAssertThrowsError(try RemovalEvidence(MetadataPatch(removals: [key])).verify(movie))
        }
        XCTAssertThrowsError(try created.verify(Data(movie.dropLast())))
        XCTAssertThrowsError(try created.verify(box("mvhd", word(0))))
    }

    func testCoordinateRemovalRetiresISOLocationAndPreservesOtherUserDataAndMedia() async throws {
        let retained = box("chpl", Data("retained chapter bytes".utf8))
        let original = structuralMovie(userData: box("loci", Data("opaque ISO location".utf8)) + retained)
        let source = directory.appendingPathComponent("iso-source.mov"), output = directory.appendingPathComponent("iso-removed.mov")
        try original.write(to: source)
        _ = try await VideoMetadataWriter.write(source: source, output: output,
            patch: MetadataPatch(removals: ["latitude", "longitude", "altitude"]))
        let edited = try Data(contentsOf: output)
        XCTAssertEqual(try movieUserData(edited), retained)
        let media = try XCTUnwrap(boxes(original).first { $0.type == "mdat" })
        XCTAssertEqual(edited.subdata(in: media.range), original.subdata(in: media.range))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testUnrelatedRemovalPreservesISOLocationBytes() async throws {
        let location = box("loci", Data("opaque ISO location".utf8))
        let source = directory.appendingPathComponent("iso-source.mov"), output = directory.appendingPathComponent("software-removed.mov")
        try structuralMovie(userData: location).write(to: source)
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: MetadataPatch(removals: ["software"]))
        XCTAssertEqual(try movieUserData(Data(contentsOf: output)), location)
    }

    func testCoordinateEditsRetireISORecordsAtMovieTrackAndMediaScopes() async throws {
        let location = box("loci", Data("old opaque ISO location".utf8))
        let retained = box("chpl", Data("retained chapter bytes".utf8))
        let original = structuralMovie(userData: location + retained, trackUserData: location + retained, mediaUserData: location + retained)
        let source = directory.appendingPathComponent("nested-iso-source.mov")
        try original.write(to: source)
        let patches = [MetadataPatch(removals: ["latitude", "longitude", "altitude"]),
                       MetadataPatch(values: ["latitude": .number(-12.5), "longitude": .number(44.25), "altitude": .number(-10)])]
        for (index, patch) in patches.enumerated() {
            let output = directory.appendingPathComponent("nested-iso-edited-\(index).mov")
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
            let edited = try Data(contentsOf: output)
            let movie = try XCTUnwrap(boxes(edited).last { $0.type == "moov" })
            let movieData = edited.subdata(in: movie.payload)
            let track = try XCTUnwrap(boxes(movieData).first { $0.type == "trak" })
            let trackData = movieData.subdata(in: track.payload)
            let media = try XCTUnwrap(boxes(trackData).first { $0.type == "mdia" })
            for (scopeIndex, scope) in [movieData, trackData, trackData.subdata(in: media.payload)].enumerated() {
                let userData = try XCTUnwrap(boxes(scope).first { $0.type == "udta" })
                let payload = scope.subdata(in: userData.payload)
                if index == 0 || scopeIndex > 0 {
                    XCTAssertEqual(payload, retained)
                } else {
                    XCTAssertTrue(payload.contains(retained))
                    let userBoxes = try boxes(payload)
                    XCTAssertTrue(userBoxes.contains { $0.type == "©xyz" })
                    XCTAssertFalse(userBoxes.contains { $0.type == "loci" })
                }
            }
            let mdat = try XCTUnwrap(boxes(original).first { $0.type == "mdat" })
            XCTAssertEqual(edited.subdata(in: mdat.range), original.subdata(in: mdat.range))
            let readback = try VideoMetadataWriter.inspect(output)
            if index == 0 { XCTAssertNil(readback["latitude"]); XCTAssertNil(readback["longitude"]); XCTAssertNil(readback["altitude"]) }
            else { XCTAssertEqual(readback["latitude"], "-12.5"); XCTAssertEqual(readback["longitude"], "44.25"); XCTAssertEqual(readback["altitude"], "-10") }
        }
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testVideoMetadataWriterSynthesizesDualChannelUserDataAtoms() async throws {
        let source = directory.appendingPathComponent("dual-channel-source.mov")
        let output = directory.appendingPathComponent("dual-channel-output.mov")
        try structuralMovie(userData: Data()).write(to: source)

        let patch = MetadataPatch(values: [
            "make": .string("Apple"),
            "model": .string("iPhone 15 Pro Max"),
            "software": .string("17.5.1"),
            "lensModel": .string("iPhone 15 Pro Max back triple camera 6.765mm f/1.78"),
            "latitude": .number(37.7749),
            "longitude": .number(-122.4194),
            "altitude": .number(10.0)
        ])
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
        let edited = try Data(contentsOf: output)
        let movie = try XCTUnwrap(boxes(edited).last { $0.type == "moov" })
        let movieData = edited.subdata(in: movie.payload)
        let movieBoxes = try boxes(movieData)

        XCTAssertEqual(movieBoxes.first?.type, "mvhd")
        XCTAssertEqual(movieBoxes.dropFirst().first?.type, "meta")

        let userData = try XCTUnwrap(movieBoxes.first { $0.type == "udta" })
        let userBoxes = try boxes(movieData.subdata(in: userData.payload))
        XCTAssertTrue(userBoxes.contains { $0.code == 0xa96d616b || $0.type == "©mak" })
        XCTAssertTrue(userBoxes.contains { $0.code == 0xa96d6f64 || $0.type == "©mod" })
        XCTAssertTrue(userBoxes.contains { $0.code == 0xa9737772 || $0.type == "©swr" })
        XCTAssertTrue(userBoxes.contains { $0.code == 0xa978797a || $0.type == "©xyz" })

        let track = try XCTUnwrap(movieBoxes.first { $0.type == "trak" })
        let trackData = movieData.subdata(in: track.payload)
        let trackMetadata = try XCTUnwrap(boxes(trackData).first { $0.type == "meta" })
        XCTAssertGreaterThan(trackMetadata.range.count, 0)
        let videoTrackValues = try VideoMetadataWriter.inspectVideoTrackMetadata(output)
        XCTAssertFalse(videoTrackValues.isEmpty)
        XCTAssertEqual(videoTrackValues[0]["com.apple.quicktime.camera.lens_model"], "iPhone 15 Pro Max back triple camera 6.765mm f/1.78")

        let inspected = try VideoMetadataWriter.inspect(output)
        XCTAssertEqual(inspected["make"], "Apple")
        XCTAssertEqual(inspected["model"], "iPhone 15 Pro Max")
        XCTAssertEqual(inspected["software"], "17.5.1")
        XCTAssertEqual(inspected["latitude"], "37.7749")
        XCTAssertEqual(inspected["longitude"], "-122.4194")
    }

    private func legacyPoint(_ point: String, extra: Data = Data()) -> Data {
        let bytes = Data(point.utf8)
        let body = word(UInt32(bytes.count) << 16) + bytes + extra
        return word(UInt32(body.count + 8)) + word(0xa978797a) + body
    }

    private func indexedPoint(_ point: String, dataType: UInt32 = 1) -> Data {
        let identifier = Data(VideoMetadataFields.locationKey.utf8)
        let keys = box("keys", word(0) + word(1) + box("mdta", identifier))
        let data = box("data", word(dataType) + word(0) + Data(point.utf8))
        let item = word(UInt32(data.count + 8)) + word(1) + data
        let handler = box("hdlr", word(0) + word(0) + Data("mdta".utf8) + Data(repeating: 0, count: 13))
        return box("meta", handler + keys + box("ilst", item))
    }

    func testAltitudeRemovalProofIncludesLegacyAndAlternateTuples() throws {
        let removal = RemovalEvidence(MetadataPatch(removals: ["altitude"]))
        let flat = "+12.125-034.5/"
        let elevated = "+12.125-034.5+41.5/"
        let fields = indexedPoint(flat)
        XCTAssertNoThrow(try removal.verify(fields + box("udta", legacyPoint(flat))))
        XCTAssertThrowsError(try removal.verify(indexedPoint(elevated)))
        XCTAssertThrowsError(try removal.verify(indexedPoint(flat, dataType: 21)))
        XCTAssertThrowsError(try removal.verify(indexedPoint(flat + "\n")))
        XCTAssertThrowsError(try removal.verify(indexedPoint("+95.0-182.0/")))
        XCTAssertThrowsError(try RemovalEvidence(MetadataPatch(removals: ["latitude", "longitude"])).verify(fields))
        for other in [legacyPoint(elevated), legacyPoint(flat, extra: legacyPoint(elevated)),
                      legacyPoint(""), box("loci", Data([0, 1, 2]))] {
            let udta = box("udta", other)
            for record in [udta, box("trak", udta), box("trak", box("mdia", udta))] {
                XCTAssertThrowsError(try removal.verify(fields + record))
            }
        }
    }

    func testMapPinCannotDiscardAnUnrequestedMovieAltitude() async throws {
        let flat = "+12.125-034.5/"
        let elevated = "+12.125-034.5+41.5/"
        let pin = MetadataPatch(values: ["latitude": .number(8), "longitude": .number(20)])
        let conflicting = indexedPoint(flat) + legacyPoint(elevated)
        let samples = [
            structuralMovie(userData: conflicting),
            structuralMovie(userData: legacyPoint(flat) + legacyPoint(elevated)),
            structuralMovie(userData: legacyPoint(flat, extra: legacyPoint(elevated))),
            structuralMovie(userData: legacyPoint("opaque")),
            structuralMovie(userData: indexedPoint("opaque")),
            structuralMovie(userData: indexedPoint(elevated, dataType: 21)),
            structuralMovie(userData: indexedPoint(flat), mediaUserData: indexedPoint(elevated)),
            structuralMovie(userData: indexedPoint(flat), mediaMeta: indexedPoint(elevated)),
            structuralMovie(userData: indexedPoint(elevated), trackUserData: legacyPoint(flat)),
            structuralMovie(userData: legacyPoint(flat + "\n")),
            structuralMovie(userData: legacyPoint("+91.5-142.0/")),
            structuralMovie(userData: legacyPoint("+00.0-000.0+100001/")),
        ]
        for bytes in samples {
            let original = directory.appendingPathComponent(UUID().uuidString + ".mov")
            let output = directory.appendingPathComponent(UUID().uuidString + ".mov")
            try bytes.write(to: original)
            do {
                _ = try await VideoMetadataWriter.write(source: original, output: output, patch: pin)
                XCTFail("A partial change must not overwrite an uncertain altitude")
            } catch ProbeError.unsupported { }
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            XCTAssertTrue(try Data(contentsOf: original) == bytes)
        }
    }

    func testMovieLocationUpdatesKeepUneditedPrecision() async throws {
        let origin = "+12.12345678-034.51111111+41.51234567/"
        let seeded = directory.appendingPathComponent("fine.mov")
        let moved = directory.appendingPathComponent("moved.mov")
        let flattened = directory.appendingPathComponent("flat.mov")
        try structuralMovie(userData: indexedPoint(origin) + legacyPoint(origin)).write(to: seeded)
        let before = try WholeFileDigest.sha256(seeded)
        let old = try VideoMetadataWriter.inspect(seeded)
        let remove = MetadataPatch(removals: ["altitude"])
        _ = try await VideoMetadataWriter.write(source: seeded, output: flattened, patch: remove)
        try VideoMetadataWriter.verifyRemovals(flattened, patch: remove)
        let flat = try VideoMetadataWriter.inspect(flattened)
        XCTAssertTrue(flat["latitude"] == old["latitude"] && flat["longitude"] == old["longitude"])
        XCTAssertNil(flat["altitude"])
        let pin = MetadataPatch(values: ["latitude": .number(8), "longitude": .number(20)])
        _ = try await VideoMetadataWriter.write(source: seeded, output: moved, patch: pin)
        let changed = try VideoMetadataWriter.inspect(moved)
        XCTAssertTrue(changed["altitude"] == old["altitude"])
        XCTAssertTrue(changed["latitude"] == "8" && changed["longitude"] == "20")
        XCTAssertEqual(try WholeFileDigest.sha256(seeded), before)
    }

    func testMovieCoordinateChangeRetiresStaleFieldsAtMediaScope() async throws {
        let source = directory.appendingPathComponent("nested.mov")
        let output = directory.appendingPathComponent("nested-updated.mov")
        let old = "+12.125-034.5+41.5/"
        let other = try layoutFixtureMetadata()
        let media = indexedPoint(old)
        let bytes = structuralMovie(userData: other, mediaUserData: media)
        try bytes.write(to: source)
        let pin = MetadataPatch(values: ["latitude": .number(8), "longitude": .number(20), "altitude": .number(15)])
        _ = try await VideoMetadataWriter.write(source: source, output: output, patch: pin)
        let result = try Data(contentsOf: output)
        XCTAssertTrue(result.range(of: Data(old.utf8)) == nil)
        XCTAssertNotNil(result.range(of: Data("Old Model".utf8)))
        XCTAssertTrue(try VideoMetadataWriter.inspect(output)["altitude"] == "15")
        XCTAssertTrue(try Data(contentsOf: source) == bytes)
    }

    func testMovieLocationScopeAliasesAndExactDecimals() async throws {
        let initial = "+09.100-125.1250005-0.0123456700/"
        let equivalent = "+09.1-125.1250005-0.01234567/"
        let pin = MetadataPatch(values: ["latitude": .number(10)])
        let first = indexedPoint(initial)
        let duplicate = legacyPoint(equivalent)
        let samples = [
            structuralMovie(userData: first + duplicate),
            structuralMovie(trackUserData: duplicate, mediaUserData: first),
            structuralMovie(userData: first, mediaMeta: indexedPoint(equivalent)),
            structuralMovie(userData: first, mediaHandler: "soun", trackMeta: indexedPoint(equivalent))
        ]
        for bytes in samples {
            let source = directory.appendingPathComponent(UUID().uuidString + ".mov")
            let out = directory.appendingPathComponent(UUID().uuidString + ".mov")
            try bytes.write(to: source)
            _ = try await VideoMetadataWriter.write(source: source, output: out, patch: pin)
            let result = try Data(contentsOf: out)
            for raw in [initial, equivalent] { XCTAssertNil(result.range(of: Data(raw.utf8))) }
            let fields = try VideoMetadataWriter.inspect(out)
            let location = try XCTUnwrap(fields[VideoMetadataFields.locationKey])
            XCTAssertTrue(location == "+10.000000-125.1250005-0.0123456700/" ||
                          location == "+10.000000-125.1250005-0.01234567/")
            XCTAssertTrue(try Data(contentsOf: source) == bytes)
        }
    }

    func testAbsentAltitudeRemovalDoesNotCreateAPoint() async throws {
        let original = directory.appendingPathComponent("empty-point.mov")
        let out = directory.appendingPathComponent("empty-check.mov")
        let bytes = try structuralMovie(userData: layoutFixtureMetadata())
        try bytes.write(to: original)
        let erase = MetadataPatch(removals: ["altitude"])
        _ = try await VideoMetadataWriter.write(source: original, output: out, patch: erase)
        try VideoMetadataWriter.verifyRemovals(out, patch: erase)
        let fields = try VideoMetadataWriter.inspect(out)
        XCTAssertNil(fields[VideoMetadataFields.locationKey])
        XCTAssertEqual(fields["model"], "Old Model")
        XCTAssertTrue(try Data(contentsOf: original) == bytes)
    }

    func testMoviePinWithExplicitAltitudeRemovalReplacesOpaqueISOLocation() async throws {
        // Replace the entire legacy tuple. There is no third component to retain.
        let patch = MetadataPatch(values: ["latitude": .number(-8.1), "longitude": .number(1.2)],
                                  removals: ["altitude"])
        let retained = box("free", Data("keep this chapter".utf8))
        let old = box("loci", Data("opaque legacy tuple".utf8))
        for kind in [MediaKind.mov, .mp4] {
            let source = directory.appendingPathComponent("opaque-pin.\(kind.rawValue)")
            let output = directory.appendingPathComponent("pin-only.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: false, kind: kind, includeAudio: true)
            try rewriteFixtureMovie(source, metadata: old, nested: true, sibling: retained)
            let before = try WholeFileDigest.sha256(source)
            let result = try await MetadataEngine.processMetadataPatch(
                source: source, output: output, patch: patch, integrityPolicy: .allowAdditionalMetadataChanges)
            let data = try Data(contentsOf: output)
            let userData = try movieUserData(data)
            XCTAssertTrue(userData.contains(retained))
            XCTAssertFalse(userData.contains(old))
            try VideoMetadataWriter.verifyRemovals(output, patch: patch)
            let fields = result.outputInspection.metadata
            XCTAssertTrue(fields["latitude"] == "-8.1" && fields["longitude"] == "1.2")
            XCTAssertNil(fields["altitude"])
            let streams = result.integrity.checks.filter { $0.name.contains("compressed data") }
            XCTAssertEqual(streams.count, 2)
            XCTAssertTrue(streams.allSatisfy { $0.status == .passed })
            XCTAssertTrue(result.integrity.checks.contains { $0.name == "requested removal across movie stores" && $0.status == .passed })
            XCTAssertEqual(try WholeFileDigest.sha256(source), before)
        }
    }

    func testAltitudeOnlyRemovalOnPlayableMoviesPreservesBothStreams() async throws {
        for kind in [MediaKind.mov, .mp4] {
            let original = directory.appendingPathComponent("origin.\(kind.rawValue)")
            let seeded = directory.appendingPathComponent("seeded.\(kind.rawValue)")
            let output = directory.appendingPathComponent("level.\(kind.rawValue)")
            try await makeNativeMOV(original, includeMetadata: false, kind: kind, includeAudio: true)
            let seed = MetadataPatch(values: ["latitude": .number(-8.1), "longitude": .number(1.2),
                                              "altitude": .number(-12), "title": .string("Keep this")])
            _ = try await MetadataEngine.processMetadataPatch(source: original, output: seeded, patch: seed,
                                                             integrityPolicy: .allowAdditionalMetadataChanges)
            let before = try WholeFileDigest.sha256(seeded)
            let erase = MetadataPatch(removals: ["altitude"])
            XCTAssertThrowsError(try VideoMetadataWriter.verifyRemovals(seeded, patch: erase))
            let result = try await MetadataEngine.processMetadataPatch(source: seeded, output: output, patch: erase)
            try VideoMetadataWriter.verifyRemovals(output, patch: erase)
            let metadata = result.outputInspection.metadata
            XCTAssertNil(metadata["altitude"])
            XCTAssertTrue(metadata["latitude"] == "-8.1" && metadata["longitude"] == "1.2")
            XCTAssertEqual(metadata["title"], "Keep this")
            let encoded = result.integrity.checks.filter { $0.name.contains("compressed data") }
            XCTAssertEqual(encoded.count, 2)
            XCTAssertTrue(encoded.allSatisfy { $0.status == .passed })
            XCTAssertTrue(result.integrity.checks.contains { $0.name == "requested removal across movie stores" && $0.status == .passed })
            XCTAssertEqual(try WholeFileDigest.sha256(seeded), before)
        }
    }

    func testRemovingCoordinatesMustExplicitlyRemoveExistingAltitude() async throws {
        let source = directory.appendingPathComponent("gps-tuple-source.mov")
        let seeded = directory.appendingPathComponent("gps-tuple-seeded.mov")
        let partial = directory.appendingPathComponent("gps-tuple-partial-removal.mov")
        let complete = directory.appendingPathComponent("gps-tuple-complete-removal.mov")
        // GPS write/readback inspects movie and track dates as well; include valid
        // version-0 date headers even though this fixture starts without metadata.
        try structuralMovie(userData: Data()).write(to: source)
        _ = try await VideoMetadataWriter.write(source: source, output: seeded,
            patch: MetadataPatch(values: ["latitude": .number(12.5), "longitude": .number(44.25), "altitude": .number(10)]))

        do {
            _ = try await VideoMetadataWriter.write(source: seeded, output: partial,
                patch: MetadataPatch(removals: ["latitude", "longitude"]))
            XCTFail("Removing the coordinate pair must not silently erase an untargeted altitude")
        } catch ProbeError.unsupported { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(try VideoMetadataWriter.inspect(seeded)["altitude"], "10")

        _ = try await VideoMetadataWriter.write(source: seeded, output: complete,
            patch: MetadataPatch(removals: ["latitude", "longitude", "altitude"]))
        let readback = try VideoMetadataWriter.inspect(complete)
        XCTAssertNil(readback["latitude"])
        XCTAssertNil(readback["longitude"])
        XCTAssertNil(readback["altitude"])
    }

    func testGPSChangesRefuseTimedMetadataTrackWithoutDeletingSamples() async throws {
        let source = directory.appendingPathComponent("timed-source.mov"), output = directory.appendingPathComponent("timed-refused.mov")
        let original = structuralMovie(userData: Data(), mediaHandler: "meta")
        try original.write(to: source)
        do {
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: MetadataPatch(removals: ["latitude", "longitude"]))
            XCTFail("GPS changes must refuse unqualified timed metadata")
        } catch ProbeError.unsupported { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testOpaqueLegacyLocationRequiresExplicitActionForAllGPSComponents() async throws {
        let source = directory.appendingPathComponent("opaque-location-source.mov")
        let partial = directory.appendingPathComponent("opaque-location-partial.mov")
        let full = directory.appendingPathComponent("opaque-location-full.mov")
        let original = structuralMovie(userData: box("loci", Data("opaque ISO location with unknown altitude".utf8)))
        try original.write(to: source)

        do {
            _ = try await VideoMetadataWriter.write(source: source, output: partial,
                patch: MetadataPatch(removals: ["latitude", "longitude"]))
            XCTFail("An opaque ISO location may contain an altitude that must not be silently erased")
        } catch ProbeError.unsupported { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(try Data(contentsOf: source), original)

        _ = try await VideoMetadataWriter.write(source: source, output: full,
            patch: MetadataPatch(removals: ["latitude", "longitude", "altitude"]))
        XCTAssertNil(try VideoMetadataWriter.inspect(full)["latitude"])
    }

    func testAltitudeOnlyISOLocationAndOpaqueXMPRemovalRemainRefused() async throws {
        let source = directory.appendingPathComponent("iso-source.mov"), seeded = directory.appendingPathComponent("iso-seeded.mov")
        try structuralMovie(userData: box("loci", Data("opaque ISO location".utf8))).write(to: source)
        _ = try await VideoMetadataWriter.write(source: source, output: seeded,
            patch: MetadataPatch(values: ["latitude": .number(12.5), "longitude": .number(44.25), "altitude": .number(10)]))
        // Add a competing legacy tuple to the generated container after seeding:
        // GPS setting intentionally removes it, so it must be restored for this
        // altitude-only refusal control to reach the unqualified ISO record.
        var seededBytes = try Data(contentsOf: seeded)
        let movie = try XCTUnwrap(boxes(seededBytes).last { $0.type == "moov" })
        let restoredMovie = box("moov", seededBytes.subdata(in: movie.payload) + box("udta", box("loci", Data("opaque ISO location".utf8))))
        seededBytes.replaceSubrange(movie.range, with: restoredMovie)
        try seededBytes.write(to: seeded)
        for (name, input, patch) in [("altitude", seeded, MetadataPatch(removals: ["altitude"])),
                                      ("xmp", directory.appendingPathComponent("xmp-source.mov"), MetadataPatch(removals: ["software"]))] {
            if name == "xmp" { try structuralMovie(userData: box("XMP_", Data("opaque XMP".utf8))).write(to: input) }
            let output = directory.appendingPathComponent("\(name)-refused.mov")
            do {
                _ = try await VideoMetadataWriter.write(source: input, output: output, patch: patch)
                XCTFail("Unqualified partial/opaque metadata removal must be refused")
            } catch ProbeError.unsupported { }
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testChunksOutsideMediaOrCrossingMediaBoundaryAreRefused() async throws {
        try await assertRefused(structuralMovie(chunkOffset: 0))
        try await assertRefused(structuralMovie(chunkOffset: 34))
        try await assertRefused(structuralMovie(sampleSize: 5))
        try await assertRefused(structuralMovie(sampleCount: 2))
    }

    func testFragmentedUnknownAndEOFSizeLayoutsAreRefused() async throws {
        try await assertRefused(structuralMovie() + box("moof", Data()))
        try await assertRefused(structuralMovie() + box("uuid", Data(repeating: 0, count: 16)))
        var eof = structuralMovie()
        eof.replaceSubrange(24..<28, with: word(0))
        try await assertRefused(eof)
        var escaped = structuralMovie()
        escaped.replaceSubrange(24..<28, with: word(UInt32.max))
        try await assertRefused(escaped)
    }

    func testExistingOutputIsNeverReplacedAndSameSourceIsRefused() async throws {
        let source = directory.appendingPathComponent("source.mov"), output = directory.appendingPathComponent("output.mov")
        let original = structuralMovie(), sentinel = Data("existing file".utf8)
        try original.write(to: source); try sentinel.write(to: output)
        do {
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: CameraPatch())
            XCTFail("Must refuse existing output")
        } catch ProbeError.outputExists { }
        do {
            _ = try await VideoMetadataWriter.write(source: source, output: source, patch: CameraPatch())
            XCTFail("Must refuse source overwrite")
        } catch ProbeError.sameFile { }
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
    }

    private func assertRefused(_ bytes: Data, file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = directory.appendingPathComponent(UUID().uuidString + ".mov")
        let output = directory.appendingPathComponent(UUID().uuidString + ".mov")
        try bytes.write(to: source)
        do {
            _ = try await VideoMetadataWriter.write(source: source, output: output, patch: CameraPatch())
            XCTFail("Unsafe structural control was accepted", file: file, line: line)
        } catch let error as ProbeError {
            switch error {
            case .unsupported, .malformed: break
            default: XCTFail("Unexpected refusal: \(error)", file: file, line: line)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: source), bytes, file: file, line: line)
    }

    private func assertAVFoundationCameraRepresentations(kind: MediaKind) async throws {
        // Generate disposable, playable fixtures. Read the output through Apple's
        // parser rather than the writer's own BMFF inspector. This establishes
        // embedded-tag compatibility, not physical Photos indexing or lens UI.
        for includeMetadata in [false, true] {
            let suffix = includeMetadata ? "existing" : "untagged"
            let source = directory.appendingPathComponent("camera-readback-\(suffix).\(kind.rawValue)")
            let output = directory.appendingPathComponent("camera-readback-\(suffix)-edited.\(kind.rawValue)")
            try await makeNativeMOV(source, includeMetadata: includeMetadata, kind: kind, includeAudio: true)
            let originalDigest = try WholeFileDigest.sha256(source)
            _ = try await VideoMetadataWriter.write(source: source, output: output,
                patch: MetadataPatch(values: ["make": .string("Apple"), "model": .string("iPhone 15 Pro Max")]))

            let asset = AVURLAsset(url: output)
            let readable = try await asset.load(.isReadable)
            XCTAssertTrue(readable)
            let formats = try await asset.load(.availableMetadataFormats)
            if kind == .mov {
                XCTAssertTrue(formats.contains(.quickTimeUserData), "MOV must expose classic camera tags")
            }
            XCTAssertTrue(formats.contains(.quickTimeMetadata), "Keyed camera metadata must remain exposed in \(kind.rawValue)")
            let userData = try await asset.loadMetadata(for: .quickTimeUserData)
            let keyedMetadata = try await asset.loadMetadata(for: .quickTimeMetadata)
            // AVFoundation exposes classic camera user data for MOV, but not
            // necessarily MP4. Both containers must expose the primary mdta
            // camera fields through Apple's parser; there is no binary fallback.
            var expected: [(AVMetadataIdentifier, [AVMetadataItem], String)] = [
                (.quickTimeMetadataMake, keyedMetadata, "Apple"),
                (.quickTimeMetadataModel, keyedMetadata, "iPhone 15 Pro Max")
            ]
            if kind == .mov {
                expected += [(.quickTimeUserDataMake, userData, "Apple"),
                             (.quickTimeUserDataModel, userData, "iPhone 15 Pro Max")]
            }
            for (identifier, items, value) in expected {
                let matches = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier)
                XCTAssertEqual(matches.count, 1, "Expected one independently readable \(identifier.rawValue) in \(kind.rawValue)")
                let item = try XCTUnwrap(matches.first)
                let actual = try await item.load(.stringValue)
                XCTAssertEqual(actual, value, "Independent readback of \(identifier.rawValue) in \(kind.rawValue)")
            }
            XCTAssertEqual(try WholeFileDigest.sha256(source), originalDigest)
        }
    }

    private func assertNativeMOV(includeMetadata: Bool) async throws {
        let source = directory.appendingPathComponent("direct-source.mov")
        let output = directory.appendingPathComponent("direct-output.mov")
        try await makeNativeMOV(source, includeMetadata: includeMetadata)
        let originalDigest = try WholeFileDigest.sha256(source)
        let patch = CameraPatch(make: "Direct Probe Maker", model: "Direct Probe Model")
        // This calls the writer directly: there is no MetadataEngine.process cleanup
        // that could obscure an unsupported-layout or file-writing failure.
        let report = try await VideoMetadataWriter.write(source: source, output: output, patch: patch)
        XCTAssertEqual(report.validatedTracks, 1)
        XCTAssertGreaterThan(report.validatedChunks, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        let after = try await MetadataEngine.inspect(output)
        XCTAssertEqual(after.kind, .mov)
        XCTAssertEqual(after.metadata["make"], patch.make)
        XCTAssertEqual(after.metadata["model"], patch.model)
        if includeMetadata {
            let items = try await AVURLAsset(url: output).load(.metadata)
            let title = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .quickTimeMetadataTitle).first
            let location = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .quickTimeMetadataLocationISO6709).first
            let savedTitle = try await title?.load(.stringValue)
            let savedLocation = try await location?.load(.stringValue)
            XCTAssertEqual(savedTitle, "Retained synthetic title")
            XCTAssertEqual(savedLocation, "+12.5000-044.2500/")
        }
        let comparison = try await MediaIntegrity.compare(source: source, output: output, patch: patch)
        XCTAssertTrue(comparison.checks.contains { $0.name.contains("compressed data") && $0.status == .passed })
        XCTAssertFalse(comparison.checks.contains { $0.status == .failed })
        XCTAssertEqual(comparison.status, .incomplete)
        XCTAssertEqual(try WholeFileDigest.sha256(source), originalDigest)
    }

    private func makeNativeMOV(_ url: URL, includeMetadata: Bool, kind: MediaKind = .mov, includeAudio: Bool = false, fastStart: Bool = false,
                               frameCount: Int = 3, audioSampleRate: Int = 48_000, noisyAudio: Bool = false,
                               width: Int = 32, height: Int = 32, quarterTurn: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: kind == .mp4 ? .mp4 : .mov)
        writer.shouldOptimizeForNetworkUse = fastStart
        if includeMetadata {
            writer.metadata = [(.quickTimeMetadataMake, "Source Maker"), (.quickTimeMetadataModel, "Source Movie"),
                (.quickTimeMetadataTitle, "Retained synthetic title"), (.quickTimeMetadataLocationISO6709, "+12.5000-044.2500/")].map { identifier, value in
                let item = AVMutableMetadataItem(); item.identifier = identifier; item.value = value as NSString
                item.dataType = "com.apple.metadata.datatype.UTF-8"; return item
            }
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height])
        if quarterTurn { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(input) else { throw ProbeError.writeFailed("Cannot add native MOV fixture input") }
        writer.add(input)
        let audioInput: AVAssetWriterInput?
        if includeAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            guard writer.canAdd(audio) else { throw ProbeError.writeFailed("Cannot add synthetic AAC fixture") }
            writer.add(audio); audioInput = audio
        } else { audioInput = nil }
        guard writer.startWriting() else { throw writer.error ?? ProbeError.writeFailed("Cannot start native MOV fixture") }
        defer {
            if writer.status == .writing { writer.cancelWriting() }
        }
        writer.startSession(atSourceTime: .zero)
        var videoFrame = 0, audioFrame = 0
        var deadline = Date().addingTimeInterval(10)
        while videoFrame < frameCount || (audioInput != nil && audioFrame < frameCount) {
            guard writer.status == .writing else {
                throw writer.error ?? ProbeError.writeFailed("Synthetic movie writer stopped")
            }
            var advanced = false
            // Each track advances independently. Waiting on video before feeding
            // ready audio can deadlock the writer's interleaving backpressure.
            if videoFrame < frameCount && input.isReadyForMoreMediaData {
                var pixel: CVPixelBuffer?
                guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess,
                      let pixel else { throw ProbeError.writeFailed("Fixture pixel buffer unavailable") }
                CVPixelBufferLockBaseAddress(pixel, [])
                if let address = CVPixelBufferGetBaseAddress(pixel) {
                    memset(address, Int32((videoFrame * 70) % 256), CVPixelBufferGetBytesPerRow(pixel) * height)
                }
                CVPixelBufferUnlockBaseAddress(pixel, [])
                guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(videoFrame), timescale: 30)) else {
                    throw writer.error ?? ProbeError.writeFailed("Cannot append native MOV frame")
                }
                videoFrame += 1
                advanced = true
                if videoFrame == frameCount { input.markAsFinished() }
            }
            if let audioInput, audioFrame < frameCount && audioInput.isReadyForMoreMediaData {
                let samplesPerFrame = audioSampleRate / 30
                guard audioInput.append(try syntheticPCM(samples: samplesPerFrame,
                    sampleRate: audioSampleRate, noisy: noisyAudio, startSample: audioFrame * samplesPerFrame)) else {
                    throw writer.error ?? ProbeError.writeFailed("Cannot append synthetic PCM fixture")
                }
                audioFrame += 1
                advanced = true
                if audioFrame == frameCount { audioInput.markAsFinished() }
            }
            if advanced {
                deadline = Date().addingTimeInterval(10)
            } else {
                guard Date() < deadline else { throw ProbeError.writeFailed("Synthetic movie fixture stalled") }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ProbeError.writeFailed("Native MOV fixture unfinished") }
    }

    private func syntheticPCM(samples: Int, sampleRate: Int, noisy: Bool, startSample: Int) throws -> CMSampleBuffer {
        // Encode generated PCM once solely to create the source fixture. The
        // metadata operation never decodes or re-encodes either media track.
        let bytesPerSample = 2
        var description: CMAudioFormatDescription?
        var stream = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &stream,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &description) == noErr, let description else {
            throw ProbeError.writeFailed("Synthetic PCM format unavailable")
        }
        var block: CMBlockBuffer?
        let length = samples * bytesPerSample
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block) == noErr,
            let block else { throw ProbeError.writeFailed("Synthetic PCM block unavailable") }
        guard CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0,
            dataLength: length) == noErr else { throw ProbeError.writeFailed("Synthetic PCM initialization failed") }
        if noisy {
            // Deterministic generated noise gives AAC variable, nonempty packets
            // instead of relying solely on short/silence packet controls.
            var seed: UInt32 = 0x12345678 ^ UInt32(startSample)
            var pcm = Data(count: length)
            pcm.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                let values = raw.bindMemory(to: UInt16.self)
                for index in 0..<samples {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    values[index] = UInt16(truncatingIfNeeded: seed >> 16).littleEndian
                }
            }
            let copied = pcm.withUnsafeBytes { raw in
                CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                    offsetIntoDestination: 0, dataLength: length)
            }
            guard copied == noErr else { throw ProbeError.writeFailed("Synthetic PCM data copy failed") }
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(sampleRate)),
            presentationTimeStamp: CMTime(value: Int64(startSample), timescale: Int32(sampleRate)),
            decodeTimeStamp: .invalid)
        var size = bytesPerSample
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
            formatDescription: description, sampleCount: samples, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr, let sample else {
            throw ProbeError.writeFailed("Synthetic PCM sample unavailable")
        }
        return sample
    }

    func testFixtureBoxParserSupportsExtendedAndTerminalBoxSizes() throws {
        let extended = word(1) + Data("free".utf8) + qword(19) + Data([1, 2, 3])
        let terminal = word(0) + Data("mdat".utf8) + Data([4, 5])
        let parsed = try boxes(extended + terminal)
        XCTAssertEqual(parsed.map(\.type), ["free", "mdat"])
        XCTAssertEqual(parsed[0].payload, 16..<19)
        XCTAssertEqual(parsed[1].payload, 27..<29)
        XCTAssertThrowsError(try boxes(word(1) + Data("free".utf8)))
        XCTAssertThrowsError(try boxes(word(1) + Data("free".utf8) + qword(UInt64.max)))
        XCTAssertThrowsError(try boxes(word(1) + Data("free".utf8) + qword(15)))
    }

    private struct Box { let type: String; let code: UInt32; let range: Range<Int>; let payload: Range<Int> }

    private func layoutFixtureMetadata(counter: UInt32 = 42, counterType: UInt32 = 21,
                                       duplicateCounterItem: Bool = false, duplicateCounterKey: Bool = false) throws -> Data {
        var definitions = ["com.apple.quicktime.make", "com.apple.quicktime.model", "com.example.retained.counter"]
        if duplicateCounterKey { definitions.append("com.example.retained.counter") }
        var keys = word(0) + word(UInt32(definitions.count))
        for key in definitions { keys += word(UInt32(key.utf8.count + 8)) + Data("mdta".utf8) + Data(key.utf8) }
        func item(_ index: UInt32, _ payload: Data) -> Data { word(UInt32(payload.count + 8)) + word(index) + payload }
        let retained = box("name", Data("Retained label".utf8)) + box("data", word(counterType) + word(0x01020304) + word(counter))
        var items = item(1, box("data", word(1) + word(0) + Data("Old Maker".utf8)))
            + item(2, box("data", word(1) + word(0) + Data("Old Model".utf8))) + item(3, retained)
        if duplicateCounterItem { items.append(item(3, retained)) }
        let hdlr = box("hdlr", word(0) + word(0) + Data("mdta".utf8) + Data(repeating: 0, count: 13))
        return box("meta", word(0) + hdlr + box("keys", keys) + box("ilst", items)
            + box("mhdr", word(0)) + box("ctry", word(1)) + box("lang", word(2)) + box("free", Data([1, 3, 5, 7])))
    }

    /// Change only a disposable generated fixture's movie header. Keeping the
    /// original header as free space leaves every absolute chunk offset valid.
    private func rewriteFixtureMovie(_ url: URL, metadata: Data, nested: Bool, sibling: Data = Data(), extraDirect: Data = Data()) throws {
        var bytes = try Data(contentsOf: url)
        let movie = try XCTUnwrap(boxes(bytes).last { $0.type == "moov" })
        let body = bytes.subdata(in: movie.payload)
        var replacement = Data()
        for child in try boxes(body) where child.type != "meta" && child.type != "udta" {
            replacement.append(body.subdata(in: child.range))
        }
        replacement.append(nested ? box("udta", metadata + sibling) : metadata + (sibling.isEmpty ? Data() : box("udta", sibling)))
        replacement.append(extraDirect)
        bytes.replaceSubrange(movie.range.lowerBound + 4..<movie.range.lowerBound + 8, with: Data("free".utf8))
        bytes.replaceSubrange(movie.payload, with: Data(repeating: 0, count: movie.payload.count))
        bytes.append(box("moov", replacement))
        try bytes.write(to: url)
    }

    private func onlyDirectCameraMetadata(_ bytes: Data) throws -> Data {
        let movie = try XCTUnwrap(boxes(bytes).last { $0.type == "moov" })
        let body = bytes.subdata(in: movie.payload)
        let metadata = try boxes(body).filter { child in
            guard child.type == "meta" else { return false }
            let payload = body.subdata(in: child.payload)
            let contents = payload.prefix(4) == word(0) ? Data(payload.dropFirst(4)) : payload
            guard let handler = try boxes(contents).first(where: { $0.type == "hdlr" }) else { return false }
            let data = contents.subdata(in: handler.payload)
            return data.count >= 12 && data.subdata(in: 8..<12) == Data("mdta".utf8)
        }
        XCTAssertEqual(metadata.count, 1)
        let item = try XCTUnwrap(metadata.first)
        let payload = body.subdata(in: item.payload)
        XCTAssertEqual(try boxes(payload).first?.type, "hdlr", "Camera metadata is direct and unversioned")
        return payload
    }

    private func movieTrackBytes(_ bytes: Data) throws -> [Data] {
        let movie = try XCTUnwrap(boxes(bytes).last { $0.type == "moov" })
        let body = bytes.subdata(in: movie.payload)
        return try boxes(body).filter { $0.type == "trak" }.map { body.subdata(in: $0.range) }
    }
    private func boxes(_ data: Data) throws -> [Box] {
        var result = [Box](), offset = 0
        while offset < data.count {
            guard offset <= data.count - 8 else { throw ProbeError.malformed("Test box header truncated") }
            let declared = data[offset..<offset+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let code = data[offset+4..<offset+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            var header = 8
            let length: Int
            if declared == 1 {
                guard data.count - offset >= 16 else { throw ProbeError.malformed("Extended test box header truncated") }
                let extended = data[offset+8..<offset+16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                guard extended <= UInt64(data.count - offset) else { throw ProbeError.malformed("Extended test box exceeds bounds") }
                header = 16
                length = Int(extended)
            } else {
                length = declared == 0 ? data.count - offset : Int(declared)
            }
            guard length >= header, length <= data.count - offset else { throw ProbeError.malformed("Test box bounds invalid") }
            let type = String(data: Data(data[offset+4..<offset+8]), encoding: .isoLatin1)
                ?? String(decoding: data[offset+4..<offset+8], as: UTF8.self)
            result.append(Box(type: type, code: code, range: offset..<offset+length, payload: offset+header..<offset+length))
            offset += length
        }
        return result
    }

    private func movieChunkCounts(_ bytes: Data) throws -> [Int] {
        let movie = try XCTUnwrap(boxes(bytes).first { $0.type == "moov" })
        let movieData = bytes.subdata(in: movie.payload)
        var result = [Int]()
        for track in try boxes(movieData) where track.type == "trak" {
            let trackData = movieData.subdata(in: track.payload)
            let mdia = try XCTUnwrap(boxes(trackData).first { $0.type == "mdia" })
            let mdiaData = trackData.subdata(in: mdia.payload)
            let minf = try XCTUnwrap(boxes(mdiaData).first { $0.type == "minf" })
            let minfData = mdiaData.subdata(in: minf.payload)
            let stbl = try XCTUnwrap(boxes(minfData).first { $0.type == "stbl" })
            let tableData = minfData.subdata(in: stbl.payload)
            let offset = try XCTUnwrap(boxes(tableData).first { $0.type == "stco" || $0.type == "co64" })
            let payload = tableData.subdata(in: offset.payload)
            guard payload.count >= 8 else { throw ProbeError.malformed("Fixture offset table truncated") }
            result.append(Int(payload[4..<8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }))
        }
        return result
    }

    private func word(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)])
    }
    private func qword(_ value: UInt64) -> Data {
        Data((0..<8).map { UInt8((value >> ((7 - $0) * 8)) & 255) })
    }
    private func box(_ type: String, _ payload: Data) -> Data { word(UInt32(payload.count + 8)) + Data(type.utf8) + payload }

    private func movieUserData(_ data: Data) throws -> Data {
        let movie = try XCTUnwrap(boxes(data).last { $0.type == "moov" })
        let children = data.subdata(in: movie.payload)
        let userData = try XCTUnwrap(boxes(children).first { $0.type == "udta" })
        return children.subdata(in: userData.payload)
    }

    private func firstTrackMetadataAtom(_ data: Data) throws -> Data {
        let movie = try XCTUnwrap(boxes(data).last { $0.type == "moov" })
        let moviePayload = data.subdata(in: movie.payload)
        let movieChildren = try boxes(moviePayload)
        guard let track = movieChildren.first(where: { $0.type == "trak" }) else { throw ProbeError.malformed("No test track") }
        let trackPayload = moviePayload.subdata(in: track.payload)
        guard let metadata = try boxes(trackPayload).first(where: { $0.type == "meta" }) else { throw ProbeError.malformed("No test track metadata") }
        return trackPayload.subdata(in: metadata.range)
    }

    private func structuralMovie(referenceType: String = "url ", referencePayload: Data? = nil,
                                 chunkOffset: UInt32 = 32, sampleSize: UInt32 = 4, sampleCount: UInt32 = 1,
                                 userData: Data? = nil, trackUserData: Data? = nil, mediaUserData: Data? = nil,
                                 mediaHandler: String = "vide", sampleTableExtra: Data = Data(), videoTrackCount: Int = 1,
                                 trackMeta: Data? = nil, mediaMeta: Data? = nil, ftypPayload: Data? = nil, extendedFtyp: Bool = false) -> Data {
        let brands = ftypPayload ?? (Data("qt  ".utf8) + word(0) + Data("qt  ".utf8) + word(0))
        let ftyp = extendedFtyp
            ? word(1) + Data("ftyp".utf8) + qword(UInt64(brands.count + 16)) + brands
            : box("ftyp", brands)
        let mdat = box("mdat", Data([1,2,3,4]))
        let dref = box("dref", word(0) + word(1) + box(referenceType, referencePayload ?? word(1)))
        let sample = box("avc1", Data(repeating: 0, count: 6) + Data([0,1]))
        let stsd = box("stsd", word(0) + word(1) + sample)
        let stsc = box("stsc", word(0) + word(1) + word(1) + word(1) + word(1))
        let stsz = box("stsz", word(0) + word(sampleSize) + word(sampleCount))
        let stco = box("stco", word(0) + word(1) + word(chunkOffset))
        let stbl = box("stbl", stsd + stsc + stsz + stco + sampleTableExtra)
        let minf = box("minf", box("dinf", dref) + stbl)
        // Date headers make the ISO location controls inspectable by the bounded
        // metadata reader. These remain structural controls, not playable media.
        let hasMetadata = userData != nil || trackUserData != nil || mediaUserData != nil
        let dates = hasMetadata ? Data(repeating: 0, count: 12) : Data()
        let handler = box("hdlr", word(0) + word(0) + Data(mediaHandler.utf8) + Data(repeating: 0, count: 12))
        let media = (hasMetadata ? box("mdhd", dates) : Data()) + minf + handler + (mediaMeta ?? Data()) + (mediaUserData.map { box("udta", $0) } ?? Data())
        let track = box("trak", box("tkhd", dates) + box("mdia", media) + (trackUserData.map { box("udta", $0) } ?? Data()) + (trackMeta ?? Data()))
        let tracks = (0..<max(1, videoTrackCount)).reduce(into: Data()) { result, _ in result.append(track) }
        return ftyp + mdat + box("moov", box("mvhd", dates) + tracks + (userData.map { box("udta", $0) } ?? Data()))
    }
}
