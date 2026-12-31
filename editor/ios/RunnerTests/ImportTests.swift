// Swift 5 · ImportTests.swift · iOS 17 · acquisition without access to the test device’s library
import XCTest
import Photos
import UIKit
import ProbeCore
@testable import Runner

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list = [ImportStep]()
    func receive(_ phase: ImportPhase, _ value: Double?) {
        lock.lock()
        list.append(ImportStep(phase, value))
        lock.unlock()
    }
    var events: [ImportStep] {
        lock.lock()
        defer { lock.unlock() }
        return list
    }
}

@MainActor
final class ImportTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func testResourcesDistinguishOriginalEditedUnavailableAndLive() throws {
        for video in [true, false] {
            let master: PHAssetResourceType = video ? .video : .photo
            let rendered: PHAssetResourceType = video ? .fullSizeVideo : .fullSizePhoto
            let adjustment: PHAssetResourceType = video ? .adjustmentBaseVideo : .adjustmentBasePhoto
            let wrong: PHAssetResourceType = video ? .fullSizePhoto : .fullSizeVideo
            let types: [PHAssetResourceType] = [rendered, adjustment, .adjustmentData, master, wrong]
            XCTAssertEqual(try ImportSource.original.photoIndex(video: video, live: false, types: types), 3)
            XCTAssertEqual(try ImportSource.edited.photoIndex(video: video, live: false, types: types), 0)
            XCTAssertThrowsError(try ImportSource.edited.photoIndex(video: video, live: false, types: [master, adjustment, wrong]))
            XCTAssertThrowsError(try ImportSource.original.photoIndex(video: video, live: false, types: [rendered, adjustment]))
            XCTAssertThrowsError(try ImportSource.edited.photoIndex(video: video, live: false, types: types + [rendered]))
            XCTAssertThrowsError(try ImportSource.original.photoIndex(video: video, live: false, types: types + [master]))
            XCTAssertThrowsError(try ImportSource.files.photoIndex(video: video, live: false, types: types))
            for source in [ImportSource.edited, .original] {
                XCTAssertThrowsError(try source.photoIndex(video: video, live: true, types: types + [.pairedVideo]))
            }
        }
        XCTAssertNotEqual(ImportSource.edited.origin, ImportSource.original.origin)
    }

    func testProgressValidatesOrderAndWireIdentity() throws {
        let id = UUID()
        let body: [String: Any] = ["source":"edited", "requestId":id.uuidString, "version":2]
        let decoded = try WorkspaceWire.Acquire(body)
        XCTAssertEqual(decoded.requestId, id)
        XCTAssertEqual(decoded.source, "edited")
        var polluted = body
        polluted["rawURL"] = "unknown"
        XCTAssertThrowsError(try WorkspaceWire.Acquire(polluted))
        var meter = ImportMeter(id: id, total: 3)
        XCTAssertNil(meter.advance(0, ImportStep(.preparing)))
        XCTAssertNil(meter.advance(4, ImportStep(.preparing)))
        XCTAssertNil(ImportStep(.downloading, .nan).percent)
        XCTAssertNil(ImportStep(.copying, 1.2).percent)
        let step = try XCTUnwrap(meter.advance(1, ImportStep(.downloading, 0.48)))
        XCTAssertEqual(step["percent"] as? Int, 48)
        XCTAssertEqual(step["requestId"] as? String, id.uuidString.lowercased())
        XCTAssertEqual(Set(step.keys), ["version","requestId","index","total","phase","percent"])
        XCTAssertNil(meter.advance(1, ImportStep(.downloading, 0.18)))
        XCTAssertNil(meter.advance(1, ImportStep(.downloading, 0.48)))
        XCTAssertNotNil(meter.advance(1, ImportStep(.inspecting)))
        XCTAssertNil(meter.advance(1, ImportStep(.downloading, 0.99)))
        XCTAssertNotNil(meter.advance(2, ImportStep(.preparing)))
        XCTAssertNil(meter.advance(1, ImportStep(.inspecting)))
    }

    func testProviderCopyChecksLengthPreservesBytesAndRefusesToOverwrite() async throws {
        let source = folder.appendingPathComponent("external.MOV")
        let target = folder.appendingPathComponent("local.MOV")
        let short = folder.appendingPathComponent("short.MOV")
        let bytes = Data(repeating: 0x86, count: 2_100_003)
        try bytes.write(to: source)
        let log = ProgressLog()
        try await ProviderLease().copy(source, to: target, limit: Int64(bytes.count), progress: { log.receive($0,$1) })
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertEqual(log.events.last?.percent, 100)
        XCTAssertGreaterThanOrEqual(log.events.count, 3)
        XCTAssertTrue(log.events.allSatisfy { $0.phase == .copying })
        XCTAssertThrowsError(try ProviderCopy.write(source, to: short, limit: 100, progress: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: short.path))
        try Data([1,2]).write(to: source)
        XCTAssertThrowsError(try ProviderCopy.write(source, to: target, limit: 4, progress: nil))
        XCTAssertEqual(try Data(contentsOf: source), Data([1,2]))
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        let link = folder.appendingPathComponent("link.MOV")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try ProviderCopy.write(link, to: short, limit: 4, progress: nil))
    }

    func testCancellationDuringChunkedReadStopsAndDoesNotTouchOriginal() async throws {
        let source = folder.appendingPathComponent("provider.mp4")
        let target = folder.appendingPathComponent("uncommitted.mp4")
        let bytes = Data(repeating: 0x77, count: 4_194_304)
        try bytes.write(to: source)
        let work = Task.detached {
            try ProviderCopy.write(source, to: target, limit: Int64(bytes.count)) { phase, _ in
                if phase == .copying { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            try await work.value
            XCTFail("Canceled read completed")
        } catch is CancellationError {}
        XCTAssertLessThan(try Data(contentsOf: target).count, bytes.count)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testStreamResolvesOnceAndIgnoresLateDataAndCallbacks() async throws {
        let path = folder.appendingPathComponent("received.jpg")
        let file = try NativePhotoStream(target: path, maximumBytes: 10)
        let log = ProgressLog()
        let job = PhotoImportTask(stream: file, progress: { log.receive($0,$1) })
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            XCTAssertTrue(job.begin(reply))
            job.note(.nan)
            job.note(0.28)
            job.note(0.1)
            job.receive(Data([1,2,3]))
            job.end(nil)
            job.end(CancellationError())
            job.receive(Data([4,5]))
            job.note(1)
        }
        XCTAssertEqual(try Data(contentsOf: path), Data([1,2,3]))
        XCTAssertEqual(log.events.count, 1)
        XCTAssertEqual(log.events.first?.phase, .downloading)
    }

    func testCloudStallAndCancellationBeforeRequestCannotCommit() async throws {
        for early in [true, false] {
            let url = folder.appendingPathComponent("\(UUID()).jpg")
            let file = try NativePhotoStream(target: url, maximumBytes: 5)
            let job = PhotoImportTask(stream: file, progress: nil, idleSeconds: 0)
            if early { job.end(CancellationError()) }
            do {
                try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                    let started = job.begin(reply)
                    XCTAssertEqual(started, !early)
                }
                XCTFail("A stalled transfer was certified")
            } catch is CancellationError {
                XCTAssertTrue(early)
            } catch ImportIssue.timeout {
                XCTAssertFalse(early)
            }
            job.receive(Data([5]))
            job.end(nil)
            XCTAssertTrue(try Data(contentsOf: url).isEmpty)
        }
    }

    func testDiskAcquisitionPersistsProvenanceAndRollsBackFailedInspection() async throws {
        let root = folder.appendingPathComponent("projects", isDirectory: true)
        let url = folder.appendingPathComponent("control.jpg")
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 12)).jpegData(withCompressionQuality: 1) { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0,y: 0,width: 14,height: 12))
        }
        try jpeg.write(to: url)
        let store = NativeSessionStore(authorize: {}, root: root)
        let log = ProgressLog()
        let item = try await store.importFile(url, progress: { log.receive($0,$1) })
        XCTAssertEqual(item.sourceSHA256, try WholeFileDigest.sha256(url))
        XCTAssertEqual(item.origin, "Files")
        XCTAssertEqual(log.events.first?.phase, .preparing)
        XCTAssertEqual(log.events.last?.phase, .inspecting)
        let failed = folder.appendingPathComponent("invalid.jpg")
        try Data([0,1,2,3]).write(to: failed)
        do {
            _ = try await store.importFile(failed)
            XCTFail("Corrupt bytes were accepted as an image")
        } catch { XCTAssertFalse(error is CancellationError) }
        let recovered = try await NativeSessionStore(authorize: {}, root: root).list()
        XCTAssertEqual(recovered.map(\.id), [item.id])
        let remaining = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.filter { UUID(uuidString: $0.lastPathComponent) != nil }.count, 1)
        XCTAssertEqual(try Data(contentsOf: url), jpeg)
    }
}
