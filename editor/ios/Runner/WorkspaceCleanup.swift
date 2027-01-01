// Swift 5 · WorkspaceCleanup.swift · iOS 17 · restartable private media cleanup
import Foundation
import Darwin

/// A receipt authorizes cleanup of named app-owned objects only. Never infer
/// ownership from a directory scan. In particular, migration isolates coexist
/// with current sessions and published files live outside this root.
struct WorkspaceCleanup: Codable {
    let session: UUID
    let source: String?
    let outputs: [String]
    let links: [String]

    init(removing row: NativeSession) {
        let copies = row.history + (row.processing.map { [$0] } ?? [])
        session = row.id
        source = row.sourceName
        outputs = copies.map(\.outputName)
        links = copies.compactMap(\.outputDisplayName)
    }

    init(importing id: UUID, sourceName: String) {
        session = id
        source = sourceName
        outputs = []
        links = []
    }

    init(session: UUID, outputName: String, link: String? = nil) {
        self.session = session
        source = nil
        outputs = [outputName]
        links = link.map { [$0] } ?? []
    }

    var key: String {
        if source != nil { return "cleanup-source-\(session.uuidString)" }
        return "cleanup-output-\(session.uuidString)-\(outputs.first ?? "")"
    }
}

extension WorkspaceLedger {
    func stageCleanup(_ task: WorkspaceCleanup) throws {
        try set(.control, task.key, JSONEncoder().encode(task))
    }

    func cleanupTasks() throws -> [WorkspaceCleanup] {
        try entries(.control, limit: 4096).compactMap { entry in
            guard entry.key.hasPrefix("cleanup-") else { return nil }
            let item = try JSONDecoder().decode(WorkspaceCleanup.self, from: entry.bytes)
            guard item.key == entry.key else { throw NativeMediaError.storage }
            return item
        }
    }

    /// Commit the removal of a project and its queue record in the same
    /// transaction. Flutter may never receive the reply if iOS ends the app.
    func retire(_ items: [NativeSession], all: Bool) throws {
        let ids = Set(items.map(\.id))
        for row in items { try stageCleanup(WorkspaceCleanup(removing: row)) }
        var detach = all
        if all {
            for bucket in [Bucket.jobs, .plans, .prepared, .attempts, .deliveries, .history] {
                try replace(bucket, [])
            }
        } else {
            // Attempts which failed before creating an output have no
            // processing record to remove in the normal receipt cleanup.
            for entry in try entries(.plans, limit: 4096) {
                guard let plan = try? JSONDecoder().decode(FrozenPlan.self, from: entry.bytes),
                      ids.contains(plan.session) else { continue }
                for bucket in [Bucket.plans, .prepared, .attempts] {
                    try remove(bucket, entry.key)
                }
            }
            for job in try entries(.jobs) {
                guard let record = try? JSONSerialization.jsonObject(with: job.bytes) as? [String:Any],
                      let raw = record["sessionId"] as? String,
                      let id = UUID(uuidString: raw), ids.contains(id) else { continue }
                detach = true
                try remove(.jobs, job.key)
            }
        }
        guard let data = try read(.settings, "editor") else { return }
        guard var settings = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              NativeSessionStore.isVersionOne(settings["schemaVersion"]) else { throw NativeMediaError.storage }
        if all {
            settings.removeValue(forKey: "selection")
            settings.removeValue(forKey: "rejectedJobs")
            settings.removeValue(forKey: "heldReceipts")
            settings.removeValue(forKey: "uncertainSaves")
        } else if let selection = settings["selection"] as? [String] {
            settings["selection"] = selection.filter { raw in
                guard let id = UUID(uuidString: raw) else { return true }
                return !ids.contains(id)
            }
        }
        for field in ["heldReceipts", "uncertainSaves"] {
            if let held = settings[field] as? [String: Any] {
                settings[field] = held.filter { key, _ in
                    guard let id = UUID(uuidString: key) else { return true }
                    return !ids.contains(id)
                }
            }
        }
        if detach { settings.removeValue(forKey: "activeRun") }
        try set(.settings, "editor", Self.encode(settings))
    }
}

enum CleanupFailure: Error { case pending }

extension NativeSessionStore {
    func registerStaging(_ task: WorkspaceCleanup) throws {
        if let ledger { try ledger.transaction { try ledger.stageCleanup(task) } }
    }

    /// Only the private files named at creation or explicit removal are eligible.
    /// Do not sweep other contents, even when their names look like UUIDs.
    private func reclaim(_ task: WorkspaceCleanup) throws {
        let id = task.session
        let live = sessions.first { $0.id == id }
        let active = sessions.flatMap { $0.history + ($0.processing.map { [$0] } ?? []) }
        let staged = Set(active.compactMap { $0.outputDisplayName?.uppercased() })
        guard task.outputs.count <= 11, task.links.count <= 11,
              task.source != nil || task.outputs.count == 1 else { throw NativeMediaError.storage }
        if let source = task.source {
            guard live == nil, source.hasPrefix("source."), source.filter({ $0 == "." }).count == 1 else {
                throw NativeMediaError.storage
            }
            _ = try confinedFile(id, name: source)
        }
        for name in task.outputs {
            guard name.hasPrefix("output-"), !active.contains(where: { $0.outputName == name })
                else { throw NativeMediaError.storage }
            _ = try confinedFile(id, name: name)
        }
        for name in task.links { try Self.validateOutputDisplayName(name) }
        for name in task.links where !staged.contains(name.uppercased()) { try removeExport(name) }
        for name in task.outputs { try removeFile(id, name: name) }
        if let source = task.source {
            try removeFile(id, name: source)
            try removePreview(id)
            let dir = try confinedDirectory(id)
            // rmdir cannot remove unknown or nested content, even on a race.
            if Darwin.rmdir(dir.path) != 0,
               errno != ENOENT, errno != ENOTEMPTY { throw NativeMediaError.storage }
        }
    }

    func reclaimPending() throws {
        guard stagingWrites == 0 else { throw NativeMediaError.busy }
        guard let ledger else { return }
        var done = [String](), pending = false
        for task in try ledger.cleanupTasks() {
            do {
                try reclaim(task)
                done.append(task.key)
            } catch { pending = true }
        }
        if !done.isEmpty {
            try ledger.transaction { for key in done { try ledger.remove(.control, key) } }
        }
        if pending { throw CleanupFailure.pending }
    }

    func discardStaging(_ task: WorkspaceCleanup) {
        do {
            try reclaim(task)
            if let ledger { try ledger.transaction { try ledger.remove(.control, task.key) } }
        } catch {
            // The marker stays in the ledger until startup or explicit cleanup.
        }
    }
}
