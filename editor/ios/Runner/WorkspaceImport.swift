// Swift 5 · WorkspaceImport.swift · iOS 17 · file-backed Photos and Files acquisition
import Foundation
import Photos

enum ImportSource: String, Sendable {
    case files, original, edited

    // Use the stored, full-resolution derivative only. No implicit rendering,
    // Live Photo flattening or substituting a proxy for a requested master.
    func photoIndex(video: Bool, live: Bool, types: [PHAssetResourceType]) throws -> Int {
        guard self != .files else { throw NativeMediaError.invalidArgument }
        guard !live, !types.contains(.pairedVideo), !types.contains(.fullSizePairedVideo) else { throw ImportIssue.livePair }
        let wanted: PHAssetResourceType
        if self == .edited {
            wanted = video ? .fullSizeVideo : .fullSizePhoto
        } else {
            wanted = video ? .video : .photo
        }
        let matches = types.indices.filter { types[$0] == wanted }
        guard matches.count == 1, let chosen = matches.first else {
            throw self == .edited ? ImportIssue.noRendition : ImportIssue.noOriginal
        }
        return chosen
    }

    var origin: String {
        switch self {
        case .files: return "Files"
        case .original: return "Photos original"
        case .edited: return "Photos edit"
        }
    }

    var notes: [String] {
        switch self {
        case .files: return ["An immutable copy of the selected Files resource is used. Provider originals are never modified."]
        case .original: return ["Original Photos resource. Current Photos adjustments are not applied.",
                                "Photos library location and importing-app attribution are separate from embedded metadata."]
        case .edited: return ["The full-size edited version from Photos is the source for this project.",
                              "Edits in Photos may already have changed the file format or metadata. Your original is unchanged."]
        }
    }
}

enum ImportIssue: Error, Sendable {
    case noRendition, noOriginal, livePair, changed, tooLarge, timeout, full, noSpace, format, unavailable
    case wrongOriginal

    var message: String {
        switch self {
        case .noRendition: return "Photos has no single full-size edit for this item. Choose Photos for the original, or export the edit to Files."
        case .noOriginal: return "Photos could not identify one original. Save the version you want to Files and select it there."
        case .livePair: return "Choose Inspect in Photos to view both parts of a Live Photo. To edit only the still, export it separately to Files."
        case .changed: return "This file changed during copying. Wait for it to finish syncing and select it again."
        case .wrongOriginal: return "That file doesn’t match. Choose the unedited original."
        case .tooLarge: return "This file exceeds the size limit. Select a file up to 4 GB."
        case .timeout: return "The download stopped responding. Download it in Photos or Files, then select it again."
        case .full: return "This device has 100 projects. Remove finished projects in Settings, then try again."
        case .noSpace: return "There isn’t enough space for a private copy. Free up space on your iPhone and retry."
        case .format: return "Choose a JPEG, HEIC, supported HEIF, PNG, MOV or MP4. For TIFF, DNG, RAW or M4V, choose Inspect files."
        case .unavailable: return "The provider could not open this file. Check its download and access, then select it again."
        }
    }
}

enum ImportPhase: String, Sendable {
    case preparing, downloading, copying, inspecting
}
typealias ImportFeedback = @Sendable (ImportPhase, Double?) -> Void

struct ImportStep: Sendable {
    let phase: ImportPhase
    let percent: Int?
    init(_ phase: ImportPhase, _ fraction: Double? = nil) {
        self.phase = phase
        if let fraction, fraction.isFinite, (0...1).contains(fraction),
           phase == .downloading || phase == .copying {
            percent = Int((fraction * 100).rounded(.down))
        } else { percent = nil }
    }
}

// A late provider callback may arrive after the next item starts.
struct ImportMeter {
    let id: UUID
    let total: Int
    private(set) var current: Int = 0
    private var previous: ImportStep?

    init(id: UUID, total: Int) {
        self.id = id
        self.total = total
    }

    mutating func advance(_ item: Int, _ step: ImportStep) -> [String: Any]? {
        guard item > 0, item <= total, item >= current else { return nil }
        if item == current, let old = previous {
            if old.phase == .inspecting { return nil }
            if old.phase == step.phase {
                guard let p = step.percent, p > (old.percent ?? -1) else { return nil }
            } else if step.phase == .preparing { return nil }
        }
        current = item
        previous = step
        var value: [String: Any] = ["version": 2, "requestId": id.uuidString.lowercased(),
                                    "index": item, "total": total, "phase": step.phase.rawValue]
        if let p = step.percent { value["percent"] = p }
        return value
    }
}

enum ProviderCopy {
    // The file coordinator retains its read lease through the final byte.
    // File protection and attributes on the destination are app-controlled.
    static func write(_ input: URL, to output: URL, limit: Int64,
                      progress: ImportFeedback?) throws {
        try Task.checkCancellation()
        let info = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0 else { throw NativeMediaError.storage }
        guard Int64(size) <= limit else { throw ImportIssue.tooLarge }
        if let capacity = try? output.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, Int64(size) > capacity {
            throw ImportIssue.noSpace
        }
        let source = try FileHandle(forReadingFrom: input)
        defer { try? source.close() }
        try Data().write(to: output, options: [.withoutOverwriting])
        let destination = try FileHandle(forWritingTo: output)
        defer { try? destination.close() }
        var received: Int64 = 0
        var percent = -1
        while true {
            try Task.checkCancellation()
            guard let bytes = try source.read(upToCount: 1_048_576), !bytes.isEmpty else { break }
            guard Int64(bytes.count) <= Int64(size) - received else { throw ImportIssue.changed }
            try destination.write(contentsOf: bytes)
            received += Int64(bytes.count)
            let next = Int(received * 100 / Int64(size))
            if next != percent {
                percent = next
                progress?(.copying, Double(received) / Double(size))
            }
        }
        guard received == Int64(size) else { throw ImportIssue.changed }
        try Task.checkCancellation()
        try destination.synchronize()
    }
}


// NSFileCoordinator.cancel() interrupts a pending provider read. The in-flight
// read lease is retained until the accessor exits, including after cancellation.
final class ProviderLease: @unchecked Sendable {
    private let coordinator = NSFileCoordinator()
    private let lock = NSLock()
    private var expired = false
    private var done = false

    private func timeout() {
        lock.lock()
        let pending = !done
        if pending { expired = true }
        lock.unlock()
        if pending { coordinator.cancel() }
    }

    func copy(_ input: URL, to output: URL, limit: Int64, progress: ImportFeedback?) async throws {
        try await coordinated(input) { url in
            try ProviderCopy.write(url, to: output, limit: limit, progress: progress)
        }
    }

    func coordinated<T: Sendable>(_ input: URL, _ access: @Sendable (URL) throws -> T) async throws -> T {
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try read(input, access)
        }, onCancel: { self.coordinator.cancel() })
    }

    private func read<T>(_ input: URL, _ access: (URL) throws -> T) throws -> T {
        let deadline = DispatchWorkItem { [weak self] in self?.timeout() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 180, execute: deadline)
        defer { deadline.cancel() }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: input, options: [], error: &coordinationError) { coordinated in
            lock.lock()
            done = true
            let stopped = expired
            lock.unlock()
            guard !stopped else { return }
            result = Result {
                try Task.checkCancellation()
                return try access(coordinated)
            }
        }
        lock.lock()
        done = true
        let timedOut = expired
        lock.unlock()
        try Task.checkCancellation()
        if timedOut { throw ImportIssue.timeout }
        guard coordinationError == nil, let result else { throw ImportIssue.unavailable }
        return try result.get()
    }
}

// Keep a single terminal result across PhotoKit completion, cancellation, and
// an idle network transfer. Late data is refused before its file can be reused.
final class PhotoImportTask: @unchecked Sendable {
    private let lock = NSLock()
    private let stream: NativePhotoStream
    private let progress: ImportFeedback?
    private var completion: CheckedContinuation<Void, Error>?
    private var ended = false
    private var deadline: DispatchWorkItem?
    private var sequence: UInt64 = 0
    private var lastPercent = -1
    private var lastHeartbeat = ContinuousClock.now
    private let idleSeconds: Int

    init(stream: NativePhotoStream, progress: ImportFeedback?, idleSeconds: Int = 120) {
        self.stream = stream
        self.progress = progress
        self.idleSeconds = idleSeconds
    }

    private func arm() {
        sequence &+= 1
        let marker = sequence
        deadline?.cancel()
        let next = DispatchWorkItem { [weak self] in self?.end(ImportIssue.timeout, at: marker) }
        deadline = next
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(idleSeconds), execute: next)
    }

    func begin(_ callback: CheckedContinuation<Void, Error>) -> Bool {
        lock.lock()
        guard !ended, completion == nil else {
            lock.unlock()
            callback.resume(throwing: CancellationError())
            return false
        }
        completion = callback
        arm()
        lock.unlock()
        return true
    }

    func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        guard !ended else { lock.unlock(); return }
        let instant = ContinuousClock.now
        if lastHeartbeat.duration(to: instant) > .seconds(1) {
            lastHeartbeat = instant
            arm()
        }
        lock.unlock()
        stream.accept(data)
    }

    func note(_ fraction: Double) {
        guard fraction.isFinite, (0...1).contains(fraction) else { return }
        lock.lock()
        let percent = Int(fraction * 100)
        guard !ended, percent > lastPercent else { lock.unlock(); return }
        lastPercent = percent
        arm()
        lock.unlock()
        progress?(.downloading, fraction)
    }

    func end(_ error: Error?, at marker: UInt64? = nil) {
        lock.lock()
        guard !ended, marker == nil || marker == sequence else { lock.unlock(); return }
        ended = true
        deadline?.cancel()
        deadline = nil
        let reply = completion
        completion = nil
        lock.unlock()
        let shouldCancel = error is CancellationError || marker != nil
        if shouldCancel { stream.cancel() }
        let failure = stream.finish(error)
        if marker != nil { reply?.resume(throwing: ImportIssue.timeout) }
        else if let failure { reply?.resume(throwing: failure) }
        else { reply?.resume() }
    }
}
