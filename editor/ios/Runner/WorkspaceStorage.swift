// Swift 5 · WorkspaceStorage.swift · iOS 17 · local capacity and post-write review
import Foundation
import ProbeCore

extension NativeSessionStore {
    /// This value is local UI information. Never serialize it to a support report.
    func availableBytes() -> Int64? {
        guard let value = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, value >= 0 else { return nil }
        return value
    }

    func checkCapacity(for bytes: Int64) throws {
        if let available = availableBytes(), available < bytes {
            throw NativeMediaError.unsupported("Free up space on this iPhone, then retry this file. Your original is unchanged.")
        }
    }

    func storageSnapshot() throws -> [String: Any] {
        try load()
        // Report logical media sizes. A hard-linked staging item isn't a second copy.
        let fm = FileManager.default
        func size(_ url: URL) throws -> Int64 {
            guard NativeFileSystem.samePath(url, url.resolvingSymlinksInPath()) else { throw NativeMediaError.storage }
            guard fm.fileExists(atPath: url.path) else { return 0 }
            try Self.requireRegularFile(url, maximumBytes: Int64.max, minimumBytes: 0)
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .linkCountKey])
            if (values.linkCount ?? 1) > 1 && url.deletingLastPathComponent().lastPathComponent == "Exports" { return 0 }
            return Int64(values.fileSize ?? 0)
        }
        var preview: Int64 = 0
        var sources: Int64 = 0
        var history: Int64 = 0, previous: Int64 = 0
        let summaryBytes = try ledger?.entries(.history).reduce(0) { $0 + $1.bytes.count } ?? 0
        var staging = try archiveStaging(clean: false)
        for item in sessions {
            let dir = root.appendingPathComponent(item.id.uuidString, isDirectory: true)
            sources += try size(dir.appendingPathComponent(item.sourceName))
            if let name = item.previewName { preview += try size(previewRoot.appendingPathComponent(name)) }
            for copy in item.history + (item.processing.map { [$0] } ?? []) {
                let bytes = try size(dir.appendingPathComponent(copy.outputName))
                history += bytes
                if item.processing?.id != copy.id { previous += bytes }
            }
        }
        let exports = root.appendingPathComponent("Exports", isDirectory: true)
        if fm.fileExists(atPath: exports.path) {
            guard NativeFileSystem.samePath(exports, exports.resolvingSymlinksInPath()) else {
                throw NativeMediaError.storage
            }
            let files = try fm.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
            guard files.count <= 1200 else { throw NativeMediaError.storage }
            for file in files { staging += try size(file) }
        }
        var response: [String: Any] = ["sources":sources, "history":history, "previews":preview,
                                       "temporary":staging, "count":sessions.count, "previous":previous, "summaries":summaryBytes]
        if let capacity = availableBytes() { response["available"] = capacity }
        return response
    }

    func clearTemporary() throws -> [String: Any] {
        try load()
        guard activePlan == nil, stagingWrites == 0 else { throw NativeMediaError.busy }
        try recoverOrphans()
        do { try reclaimPending() } catch { throw NativeMediaError.storage }
        try removeExports()
        _ = try archiveStaging(clean: true)
        for item in sessions where item.previewName != nil { try removePreview(item.id) }
        return try storageSnapshot()
    }

    func inspectOutput(sessionID: UUID, processingID: UUID) async throws -> [String: Any] {
        try await authorize()
        try load()
        guard let item = sessions.first(where: { $0.id == sessionID }),
              let copy = item.processing, copy.id == processingID else { throw NativeMediaError.notFound }
        let url = try ownedFile(sessionID, name: copy.outputName)
        guard try WholeFileDigest.sha256(url) == copy.outputSHA256 else { throw NativeMediaError.processing }
        let tags: [[String: String]]
        let image = copy.outputInspection.kind.isImage
        if image { tags = try InspectionReport.image(url) }
        else { tags = try await InspectionReport.movie(url) }
        try Task.checkCancellation()
        guard NativeFileSystem.samePath(previewRoot, previewRoot.resolvingSymlinksInPath()) else {
            throw NativeMediaError.storage
        }
        let thumbnail = previewRoot.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: thumbnail) }
        let ok: Bool
        if image { ok = NativeReadableMetadata.createPreview(source: url, output: thumbnail) }
        else { ok = await InspectionReport.moviePreview(url, output: thumbnail) }
        guard sessions.contains(where: { $0.id == sessionID && $0.processing?.id == processingID })
            else { throw NativeMediaError.notFound }
        var response: [String: Any] = ["entries":tags]
        if ok, (try? Self.requireRegularFile(thumbnail, maximumBytes: 2_097_152)) != nil,
           let preview = try? Data(contentsOf: thumbnail) {
            response["preview"] = preview
        }
        return response
    }
}
