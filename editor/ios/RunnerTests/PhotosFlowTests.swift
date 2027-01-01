// Swift · PhotosFlowTests.swift · iOS Simulator · hosted runner's disposable library only
#if targetEnvironment(simulator) && EDITOR_DISPOSABLE_PHOTOS
import Photos
import ProbeCore
import XCTest
@testable import Runner

@MainActor
final class PhotosFlowTests: XCTestCase {
    private func original(_ name: String, isVideo: Bool) async throws -> PHAssetResource {
        // The hosted simulator is discarded after the job. Query only assets
        // created under this test's unique filenames. Do not modify originals.
        for _ in 0..<30 {
            let assets = PHAsset.fetchAssets(with: isVideo ? .video : .image, options: nil)
            for index in 0..<assets.count {
                let asset = assets.object(at: index)
                let resources = PHAssetResource.assetResources(for: asset)
                if resources.contains(where: { $0.originalFilename == name }) {
                    let chosen = try ImportSource.original.photoIndex(video: isVideo,
                        live: asset.mediaSubtypes.contains(.photoLive), types: resources.map(\.type))
                    XCTAssertEqual(resources[chosen].originalFilename, name)
                    return resources[chosen]
                }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw NativeMediaError.notFound
    }

    #if EDITOR_QA_PRESENTATION
    // Separate disposable library, one synthetic video, no map data. Keep a
    // local byte-for-byte copy for the independent readers on this runner.
    func testExportForPhotosInfoPanel() async throws {
        XCTAssertEqual(PHPhotoLibrary.authorizationStatus(for: .readWrite), .authorized)
        let fm = FileManager.default
        let documents = try XCTUnwrap(fm.urls(for: .documentDirectory, in: .userDomainMask).first)
        #if EDITOR_QA_PORTRAIT
        let format = "mov", width = 1080, height = 1920
        #else
        let format = "mp4", width = 576, height = 1024
        #endif
        let source = documents.appendingPathComponent("Sample." + format)
        let before = try WholeFileDigest.sha256(source)
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let service = try await editorTestLicense()
        let store = NativeSessionStore(authorize: {
            try await MainActor.run {
                guard service.allowsAccess else { throw NativeMediaError.invalidArgument }
            }
        }, root: folder.appendingPathComponent("workspace"), previousRoot: folder.appendingPathComponent("prior"))
        let imported = try await store.importFile(source)
        XCTAssertEqual(imported.sourceSHA256, before)
        let patch = MetadataPatch(values: [
            "make": .string("Apple"), "model": .string("iPhone 15 Pro Max"),
            "lensModel": .string("iPhone 15 Pro Max back triple camera 6.765mm f/1.78"),
            "fNumber": .number(1.78), "focalLength35mm": .number(24),
            "software": .string("17.4.1"), "iso": .number(275), "exposureTime": .number(1.0/120),
            "dateTimeOriginal": .string("2026-12-01T14:24:38+00:00")
        ])
        let result = try await store.processMetadata(sessionID: imported.id, patch: patch)
        let output = try XCTUnwrap(result.processing)
        let pending = try await store.prepareDelivery(.photos, items: [(imported.id, output.id, true)])
        let copy = try XCTUnwrap(pending.files.first)
        try await PhotosResource.addPermission()
        try await PhotosResource.add(pending.files)
        try await store.finishDelivery(pending, outcome: .saved)
        let resource = try await original(copy.lastPathComponent, isVideo: true)
        let verified = try await store.importPhotoResource(resource)
        try patch.validateReadback(verified.inspection)
        XCTAssertEqual(verified.sourceSHA256, output.outputSHA256)
        XCTAssertNotEqual(verified.sourceSHA256, before)
        XCTAssertEqual(try WholeFileDigest.sha256(source), before)
        let assets = PHAsset.fetchAssets(with: .video, options: nil)
        let saved = (0..<assets.count).map { assets.object(at: $0) }.filter { asset in
            PHAssetResource.assetResources(for: asset).contains { $0.originalFilename == copy.lastPathComponent }
        }
        XCTAssertEqual(saved.count, 1)
        let clip = try XCTUnwrap(saved.first)
        XCTAssertEqual(clip.duration, 6, accuracy: 0.1)
        XCTAssertEqual(clip.pixelWidth, width)
        XCTAssertEqual(clip.pixelHeight, height)
        XCTAssertNil(clip.location)
        try fm.copyItem(at: copy, to: documents.appendingPathComponent("Evidence." + format))
        print("QA_CHECK presentation-readback")
    }
    #endif

    #if EDITOR_QA_PLACES
    func testSimulatorUserInterfaceSavedExactlyOneCopy() async throws {
        XCTAssertEqual(PHPhotoLibrary.authorizationStatus(for: .readWrite), .authorized)
        let fm = FileManager.default
        let root = try XCTUnwrap(fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let store = NativeSessionStore(root: root.appendingPathComponent("MediaWorkspace2", isDirectory: true),
                                       previousRoot: root.appendingPathComponent("NativeMediaSessions", isDirectory: true),
                                       autoExportRoot: fm.urls(for: .documentDirectory, in: .userDomainMask).first?
                                        .appendingPathComponent("Processed Media", isDirectory: true))
        let sessions = try await store.list()
        XCTAssertEqual(sessions.count, 1)
        let output = try XCTUnwrap(sessions.first?.processing)
        let receipt = try await store.previousDelivery(output.id, kind: .photos)
        XCTAssertEqual(receipt?["state"], "saved")
        let name = try XCTUnwrap(output.outputDisplayName)
        let saved = try await original(name, isVideo: false)
        let assets = PHAsset.fetchAssets(with: .image, options: nil)
        let count = (0..<assets.count).filter { index in
            PHAssetResource.assetResources(for: assets.object(at: index)).contains { $0.originalFilename == name }
        }.count
        XCTAssertEqual(count, 1)
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let service = try await editorTestLicense()
        let vault = NativeSessionStore(authorize: {
            try await MainActor.run {
                guard service.allowsAccess else { throw NativeMediaError.invalidArgument }
            }
        }, root: folder.appendingPathComponent("readback"))
        let verified = try await vault.importPhotoResource(saved)
        XCTAssertEqual(verified.sourceSHA256, output.outputSHA256)
        XCTAssertEqual(verified.inspection.metadata["model"], "iPhone 15 Pro Max")
        let patch = try XCTUnwrap(output.metadataPatch)
        try patch.validateReadback(verified.inspection)
        print("QA_CHECK photo-bytes")
    }
    #endif

    func testDisposablePhotosOriginalEditSaveAndReimport() async throws {
        let read = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let add = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        print("EDITOR_PHOTOS read=\(read.rawValue) add=\(add.rawValue)")
        guard read == .authorized, add == .authorized else {
            return XCTFail("Disposable simulator permissions read=\(read.rawValue), add=\(add.rawValue)")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let service = try await editorTestLicense()
        let store = NativeSessionStore(authorize: {
            try await MainActor.run {
                guard service.allowsAccess else { throw NativeMediaError.invalidArgument }
            }
        }, root: folder.appendingPathComponent("workspace"), previousRoot: folder.appendingPathComponent("prior"))
        let inputs = try EditorTestInputs.load(Bundle(for: Self.self), into: folder)
        let fixtures = [("screen", "png"), ("jpeg", "jpeg"), ("heic", "heic"),
                        ("portrait20", "mp4"), ("variable44", "mp4"), ("audio-first", "mp4"), ("mov", "mov")]
        var roundTrips = 0
        for (sample, ext) in fixtures {
            print("EDITOR_PHOTOS \(sample) start")
            let source = try XCTUnwrap(inputs[sample + "-source." + ext])
            let input = folder.appendingPathComponent("Test_\(UUID().uuidString).\(ext.uppercased())")
            try fm.copyItem(at: source, to: input)
            let video = ext == "mp4" || ext == "mov"
            let firstDigest = try WholeFileDigest.sha256(input)
            try await PhotosResource.addPermission()
            try await PhotosResource.add([input])
            let first = try await original(input.lastPathComponent, isVideo: video)
            let imported = try await store.importPhotoResource(first)
            XCTAssertEqual(imported.sourceSHA256, firstDigest)
            XCTAssertEqual(imported.origin, "Photos original")
            let stamp = video ? "2026-05-19T14:24:38+00:00" : "2026:05:19 14:24:38"
            let patch = MetadataPatch(values: [
                "make": .string("Apple"), "model": .string("iPhone 15 Pro Max"),
                "iso": .number(275), "exposureTime": .number(1.0/120), "dateTimeOriginal": .string(stamp),
                "latitude": .number(-35.35), "longitude": .number(179.8)
            ])
            let result = try await store.processMetadata(sessionID: imported.id, patch: patch)
            let output = try XCTUnwrap(result.processing)
            let pending = try await store.prepareDelivery(.photos, items: [(imported.id, output.id, true)])
            let copy = try XCTUnwrap(pending.files.first)
            try await PhotosResource.add(pending.files)
            try await store.finishDelivery(pending, outcome: .saved)
            let second = try await original(copy.lastPathComponent, isVideo: video)
            let verified = try await store.importPhotoResource(second)
            XCTAssertEqual(verified.sourceSHA256, output.outputSHA256)
            XCTAssertNotEqual(verified.sourceSHA256, firstDigest)
            XCTAssertEqual(verified.inspection.metadata["model"], "iPhone 15 Pro Max")
            XCTAssertEqual(verified.inspection.metadata["make"], "Apple")
            try patch.validateReadback(verified.inspection)
            XCTAssertEqual(try WholeFileDigest.sha256(input), firstDigest)
            XCTAssertEqual(try WholeFileDigest.sha256(copy), output.outputSHA256)
            print("EDITOR_PHOTOS \(sample) reimported")
            roundTrips += 1
        }
        XCTAssertEqual(roundTrips, fixtures.count)
    }
}
#endif
