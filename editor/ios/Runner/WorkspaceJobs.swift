// Swift 5 · WorkspaceJobs.swift · iOS 17 · frozen operations and receipts
import Foundation
import ProbeCore

/// Persist resolved values. Changes to defaults, the host model, or the
/// current clock cannot alter a retry.
struct FrozenPlan: Codable, Equatable {
    let schema: Int
    let policy: String
    let session: UUID
    let source: String
    let name: String
    let patch: MetadataPatch
    let automaticSave: Bool

    init(_ request: WorkspaceWire.ExecutePlan) {
        schema = 2
        policy = "preservation-2/profiles-2"
        session = request.sessionId
        source = request.sourceDigest
        name = request.expectedName
        patch = MetadataPatch(values: request.patch.values, removals: request.patch.removals.sorted())
        automaticSave = request.automaticSave
    }

    // A Flutter journal passes through JSONSerialization before a retry.
    // Accept only last-bit numeric noise, and always execute the stored plan.
    func matchesRetry(_ next: FrozenPlan) -> Bool {
        guard schema == next.schema, policy == next.policy, session == next.session,
              source == next.source, name == next.name, automaticSave == next.automaticSave,
              patch.removals == next.patch.removals, patch.values.count == next.patch.values.count else {
            return false
        }
        for (key, original) in patch.values {
            guard let incoming = next.patch.values[key] else { return false }
            if original == incoming { continue }
            guard let a = original.number, let b = incoming.number, a.isFinite, b.isFinite,
                  !["iso", "flash", "rating", "whiteBalance", "meteringMode", "focalLength35mm"].contains(key),
                  abs(a - b) <= max(abs(a), abs(b)) * 2e-15 else { return false }
        }
        return true
    }
}

extension NativeSessionStore {
    func execute(_ request: WorkspaceWire.ExecutePlan) async throws -> NativeSession {
        try await authorize()
        try load()
        guard activePlan == nil else { throw NativeMediaError.busy }
        activePlan = request.planId
        defer { activePlan = nil }
        var plan = FrozenPlan(request)
        let key = request.planId.uuidString
        guard let ledger, let item = sessions.first(where: { $0.id == plan.session }),
              item.sourceSHA256 == plan.source,
              plan.patch.targetedKeys.isSubset(of: Set(MetadataPatch.supportedKeys(for: item.inspection.kind))) else {
            throw NativeMediaError.invalidArgument
        }
        try plan.patch.validate()
        let stored = try ledger.read(.plans, key)
        if let stored {
            let frozen = try JSONDecoder().decode(FrozenPlan.self, from: stored)
            guard frozen.matchesRetry(plan) else { throw NativeMediaError.invalidArgument }
            try frozen.patch.validate()
            plan = frozen
        }
        if let receipt = try ledger.read(.prepared, key) {
            guard stored != nil, let output = item.processing, output.planID == request.planId,
                  output.outputDisplayName == plan.name,
                  output.metadataPatch == plan.patch,
                  let summary = try JSONSerialization.jsonObject(with: receipt) as? [String: String],
                  summary["id"] == output.id.uuidString, summary["digest"] == output.outputSHA256 else {
                throw NativeMediaError.unsupported("A previous copy needs review. Check its destination before starting another edit.")
            }
            return try await requalify(item.id, output.id)
        }
        guard item.reservedOutputDisplayName == plan.name, item.processing?.planID != request.planId else {
            throw NativeMediaError.unsupported("Choose an available filename before continuing.")
        }
        try requireAvailableReservation(plan.name, sessionID: item.id)
        if let data = try ledger.read(.attempts, key) {
            let attempt = try JSONDecoder().decode(Int.self, from: data)
            guard request.attempt > attempt else { throw NativeMediaError.invalidArgument }
        }
        try Task.checkCancellation()
        try ledger.transaction {
            if stored == nil { try ledger.set(.plans, key, JSONEncoder().encode(plan)) }
            try ledger.set(.attempts, key, JSONEncoder().encode(request.attempt))
        }
        return try await processInternal(sessionID: item.id, cameraPatch: nil, metadataPatch: plan.patch,
                                         planID: request.planId, automaticSave: plan.automaticSave)
    }

    func requalify(_ sessionID: UUID, _ processingID: UUID) async throws -> NativeSession {
        // Internal readback only. No URL crosses the bridge or goes to a
        // destination. Delivery always enforces its own acknowledgement.
        _ = try await exportURL(sessionID: sessionID, processingID: processingID, acknowledgeIncomplete: true)
        guard let item = sessions.first(where: { $0.id == sessionID }),
              let output = item.processing, output.id == processingID else { throw NativeMediaError.notFound }
    return item
    }

    func validatePlan(_ item: NativeSession, output: NativeProcessing) throws {
        if let planID = output.planID {
            guard let ledger, let data = try ledger.read(.plans, planID.uuidString),
                  let bytes = try ledger.read(.prepared, planID.uuidString),
                  let proof = try JSONSerialization.jsonObject(with: bytes) as? [String: String],
                  proof["id"] == output.id.uuidString, proof["digest"] == output.outputSHA256 else { throw NativeMediaError.storage }
            let plan = try JSONDecoder().decode(FrozenPlan.self, from: data)
            guard plan.session == item.id, plan.name == output.outputDisplayName, plan.source == item.sourceSHA256,
                  plan.patch == output.metadataPatch, plan.schema == 2 else { throw NativeMediaError.storage }
        }
    }

    func confirmedReconnect(_ request: WorkspaceWire.ReconnectOriginal) async throws -> NativeSession? {
        try await authorize()
        try load()
        return try reconnectCandidate(request)
    }

    // Read a single durable claim before presenting a picker and again at
    // commit. A recovered source and its name share the manifest transaction.
    func reconnectCandidate(_ request: WorkspaceWire.ReconnectOriginal) throws -> NativeSession? {
        guard let ledger, activePlan == nil,
              !sessions.contains(where: { $0.id == request.sessionId }) else {
            throw NativeMediaError.invalidArgument
        }
        let jobs = try ledger.entries(.jobs).compactMap { row -> [String: Any]? in
            (try? JSONSerialization.jsonObject(with: row.bytes)) as? [String: Any]
        }
        let pending = jobs.filter { ($0["sessionId"] as? String)?.uppercased() == request.sessionId.uuidString }
        guard pending.count == 1, let job = pending.first,
              let status = job["status"] as? String,
              ["pending", "interrupted", "running", "failed", "missing"].contains(status),
              job["sourceDigest"] as? String == request.sourceDigest,
              job["reservedName"] as? String == request.expectedName,
              job["processingId"] == nil else { throw NativeMediaError.invalidArgument }
        if let plan = job["planId"] as? String,
           try ledger.read(.prepared, plan.uppercased()) != nil {
            throw NativeMediaError.unsupported("A copy already exists. Check the previous result first.")
        }
        let matches = sessions.filter { $0.reconnectedFrom == request.sessionId }
        guard let found = matches.first else { return nil }
        guard matches.count == 1, found.processing == nil, found.history.isEmpty,
              !jobs.contains(where: { ($0["sessionId"] as? String)?.uppercased() == found.id.uuidString }),
              found.sourceSHA256 == request.sourceDigest,
              found.reservedOutputDisplayName == request.expectedName else { throw NativeMediaError.storage }
        let file = try ownedFile(found.id, name: found.sourceName)
        guard try WholeFileDigest.sha256(file) == request.sourceDigest else { throw ImportIssue.wrongOriginal }
        try requireAvailableReservation(request.expectedName, sessionID: found.id)
        return found
    }

    func recordDelivery(_ processing: NativeProcessing, kind: String, state: String) throws {
        guard let ledger else { return }
        try ledger.transaction {
            try ledger.set(.deliveries, "\(processing.id.uuidString)-\(kind)", WorkspaceLedger.encode([
                "state": state, "time": NativeJSON.timestamp(Date()), "kind": kind, "id": processing.id.uuidString
            ]))
        }
    }
}
