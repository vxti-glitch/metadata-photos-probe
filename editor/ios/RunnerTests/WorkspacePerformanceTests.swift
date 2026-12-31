// Swift 5 · WorkspacePerformanceTests.swift · iOS 17 · measured synthetic workloads only
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import ProbeCore
import UniformTypeIdentifiers
import XCTest
@testable import Runner

/// Timings are observations from the host running the tests. They are not
/// device SLAs. Assertions concern the work performed and the data retained.
struct ResourceSample {
    let uptime: TimeInterval
    let cpu: Int64
    let resident: UInt64
    let peak: UInt64

    init() throws {
        var usage = rusage()
        guard getrusage(0, &usage) == 0 else { throw NativeMediaError.storage }
        func micros(_ value: timeval) -> Int64 {
            Int64(value.tv_sec) * 1_000_000 + Int64(value.tv_usec)
        }
        cpu = micros(usage.ru_utime) + micros(usage.ru_stime)
        var info = mach_task_basic_info()
        let capacity = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { raw in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), raw, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw NativeMediaError.storage }
        resident = info.resident_size
        peak = info.resident_size_max
        uptime = ProcessInfo.processInfo.systemUptime
    }

    @discardableResult
    func record(_ task: String, count: Int = 1, bytes: Int64 = 0, batch: Bool = false) throws -> ResourceSample {
        let end = try ResourceSample()
        let wall = Int64((end.uptime - uptime) * 1_000_000)
        let fields: [String: Any] = ["stage": task, "wallUs": wall, "cpuUs": end.cpu - cpu,
            "startResident": resident, "endResident": end.resident, "processPeak": end.peak,
            "bytes": bytes, "count": count]
        let line = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        let prefix = batch ? "EDITOR_BATCH " : "EDITOR_PERFORMANCE "
        print(prefix + String(decoding: line, as: UTF8.self))
        return end
    }
}

extension RunnerTests {
    private static func photo(_ url: URL, width: Int, height: Int, type: UTType) throws {
        let color = CGColorSpaceCreateDeviceRGB()
        let surface = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: color,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for y in stride(from: 0, to: height, by: 4) {
            surface.setFillColor(red: CGFloat(y % 191) / 191, green: CGFloat(y % 71) / 71,
                blue: CGFloat(y % 251) / 251, alpha: 1)
            surface.fill(CGRect(x: 0, y: CGFloat(y), width: CGFloat(width), height: 4))
        }
        let image = try XCTUnwrap(surface.makeImage())
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,
            type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
    }

    func measureMixedMediaAndDeferredRecovery() async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let jpeg = base.appendingPathComponent("gradient.jpg")
        let png = base.appendingPathComponent("screen.png")
        let mp4 = base.appendingPathComponent("moving.mp4")
        let movie = base.appendingPathComponent("clip.mov")
        try autoreleasepool {
            try Self.photo(jpeg, width: 4032, height: 3024, type: .jpeg)
            try Self.photo(png, width: 1170, height: 2532, type: .png)
        }
        try await syntheticMP4(mp4, side: 720, frames: 120)
        try await syntheticMP4(movie, fileType: .mov, side: 480, frames: 60)
        let root = base.appendingPathComponent("measured")
        let old = base.appendingPathComponent("previous")
        let files = [jpeg, png, mp4, movie]
        let expected = try files.map { try WholeFileDigest.sha256($0) }
        let start = try ResourceSample()
        let store = NativeSessionStore(authorize: {}, root: root, previousRoot: old)
        let empty = try await store.bridgeList()
        XCTAssertTrue(empty.isEmpty)
        try start.record("emptyWorkspace")
        for url in files {
            let point = try ResourceSample()
            let inspection = try await store.observeFile(url)
            try point.record("observe-" + url.pathExtension, bytes: inspection.byteCount)
            XCTAssertFalse(inspection.entries.isEmpty)
            XCTAssertNotNil(inspection.preview)
        }
        let beginning = try ResourceSample()
        var pending: [(UUID, UUID, String, String)] = []
        var names = Set<String>()
        for index in 0..<8 {
            let n = index % files.count
            let url = files[n]
            let point = try ResourceSample()
            let item = try await store.importFile(url)
            let bytes = item.inspection.byteCount
            try point.record("import-" + url.pathExtension, bytes: bytes)
            XCTAssertEqual(item.sourceSHA256, expected[n])
            let reservation = try await store.reserveOutputNames(sessionIDs: [item.id])
            let name = try XCTUnwrap(reservation[item.id.uuidString])
            XCTAssertTrue(names.insert(name).inserted)
            let request = try WorkspaceWire.ExecutePlan([
                "version": 2, "sessionId": item.id.uuidString, "planId": UUID().uuidString,
                "sourceDigest": item.sourceSHA256, "attempt": 1, "expectedName": name, "automaticSave": false,
                "patch": ["values": ["make": "Apple", "model": "Test camera"], "removals": []] as [String: Any]
            ])
            let process = try ResourceSample()
            let edited = try await store.execute(request)
            try process.record("process-" + url.pathExtension, bytes: bytes)
            let output = try XCTUnwrap(edited.processing)
            XCTAssertFalse(output.integrity.checks.contains { $0.status == .failed })
            XCTAssertEqual(output.outputInspection.metadata["model"], "Test camera")
            pending.append((item.id, output.id, output.outputSHA256, url.pathExtension))
        }
        try beginning.record("mixedImportWrite", count: pending.count)
        let startCold = try ResourceSample()
        let restarted = NativeSessionStore(authorize: {}, root: root, previousRoot: old)
        let cold = try await restarted.bridgeList()
        let startWarm = try startCold.record("coldWorkspace", count: cold.count)
        let warm = try await restarted.bridgeList()
        try startWarm.record("warmWorkspace", count: warm.count)
        XCTAssertEqual(cold.count, pending.count)
        XCTAssertEqual(warm.count, pending.count)
        let initial = await restarted.cachedQualificationCount
        XCTAssertEqual(initial, 0)
        for (id, output, digest, ext) in pending {
            let point = try ResourceSample()
            let refreshed = try await restarted.requalify(id, output)
            try point.record("recheck-" + ext)
            XCTAssertEqual(refreshed.processing?.outputSHA256, digest)
            let export = try ResourceSample()
            let final = try await restarted.exportCopyURL(sessionID: id, processingID: output, acknowledgeIncomplete: true)
            try export.record("stage-" + ext)
            XCTAssertEqual(try WholeFileDigest.sha256(final), digest)
        }
        let checked = await restarted.cachedQualificationCount
        XCTAssertEqual(checked, pending.count)
        let before = try await restarted.storageSnapshot()
        let cleanup = try ResourceSample()
        let after = try await restarted.clearTemporary()
        let temp = try XCTUnwrap(before["temporary"] as? Int64)
        let previews = try XCTUnwrap(before["previews"] as? Int64)
        try cleanup.record("temporaryCleanup", count: pending.count, bytes: temp + previews)
        XCTAssertGreaterThan(previews, 0)
        XCTAssertEqual(after["temporary"] as? Int64, 0)
        XCTAssertEqual(before["sources"] as? Int64, after["sources"] as? Int64)
        XCTAssertEqual(before["history"] as? Int64, after["history"] as? Int64)
        XCTAssertEqual(try files.map { try WholeFileDigest.sha256($0) }, expected)
    }
}
