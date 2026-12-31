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
}

extension NativeSessionStore {
    func execute(_ request: WorkspaceWire.ExecutePlan) async throws -> NativeSession {
        try await authorize()
        try load()
        guard activePlan == nil else { throw NativeMediaError.busy }
        activePlan = request.planId
        defer { activePlan = nil }
        let plan = FrozenPlan(request)
        let key = request.planId.uuidString
        guard let ledger, let item = sessions.first(where: { $0.id == plan.session }),
              item.sourceSHA256 == plan.source,
              plan.patch.targetedKeys.isSubset(of: Set(MetadataPatch.supportedKeys(for: item.inspection.kind))) else {
            throw NativeMediaError.invalidArgument
        }
        try plan.patch.validate()
        let stored = try ledger.read(.plans, key)
        if let stored {
            guard try JSONDecoder().decode(FrozenPlan.self, from: stored) == plan else { throw NativeMediaError.invalidArgument }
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
        try validatePlan(item, output: output)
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

    func reconnect(_ request: WorkspaceWire.ReconnectOriginal) async throws -> NativeSession {
        try await authorize()
        try load()
        guard ledger != nil, activePlan == nil,
              !sessions.contains(where: { $0.id == request.sessionId }),
              let index = sessions.firstIndex(where: { $0.id == request.replacementId }),
              sessions[index].processing == nil, sessions[index].history.isEmpty,
              sessions[index].reservedOutputDisplayName == nil || sessions[index].reservedOutputDisplayName == request.expectedName else {
            throw NativeMediaError.invalidArgument
        }
        let replacement = sessions[index]
        let file = try ownedFile(replacement.id, name: replacement.sourceName)
        guard replacement.sourceSHA256 == request.sourceDigest, try WholeFileDigest.sha256(file) == request.sourceDigest else {
            throw NativeMediaError.unsupported("That file doesn’t match the missing original. Choose the unedited file.")
        }
        let ext = Self.outputExtension(kind: replacement.inspection.kind, original: file.pathExtension).uppercased()
        guard request.expectedName.hasSuffix(".\(ext)") else { throw NativeMediaError.invalidArgument }
        try requireAvailableReservation(request.expectedName, sessionID: replacement.id)
        var changed = sessions
        changed[index].reservedOutputDisplayName = request.expectedName
        try persist(changed)
        return changed[index]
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
