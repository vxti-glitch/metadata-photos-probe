import Foundation
import Darwin
import ImageIO
import Photos
import UniformTypeIdentifiers
import ProbeCore

enum NativeMediaError: Error {
    case busy, canceled, permission, invalidArgument, notFound, storage, unsupported(String), processing
    case outputNameTaken, sourceChanged
}

struct NativeProcessing: Codable, Sendable {
    let id: UUID
    let createdAt: Date
    let patch: CameraPatch?
    var metadataPatch: MetadataPatch? = nil
    var outputDisplayName: String? = nil
    var autoExportFolder: String? = nil
    let outputName: String
    let outputInspection: MediaInspection
    let integrity: IntegrityComparison
    let outputSHA256: String
    var planID: UUID? = nil
}

struct NativeSession: Codable, Sendable {
    let id: UUID
    let displayName: String
    let origin: String
    let createdAt: Date
    let sourceName: String
    let sourceSHA256: String
    let inspection: MediaInspection
    let details: [String: String]
    static let automaticWarning = "Automatic Files saving could not finish. Check Processed Media before saving another copy."
    var notes: [String]
    var previewName: String? = nil
    var reservedOutputDisplayName: String? = nil
    var reconnectedFrom: UUID? = nil
    var processing: NativeProcessing?
    var history: [NativeProcessing]

    func bridgeMap(previewPath: String? = nil, needsRecheck: Bool = false) throws -> [String: Any] {
        var map: [String: Any] = ["id": id.uuidString, "displayName": displayName,
            "sourceDigest": sourceSHA256, "origin": origin, "createdAt": NativeJSON.timestamp(createdAt),
            "inspection": try NativeJSON.object(inspection), "details": details, "notes": notes]
        if let processing {
            let patchObject: Any
            if let patch = processing.metadataPatch { patchObject = try NativeJSON.object(patch) }
            else if let patch = processing.patch { patchObject = try NativeJSON.object(patch) }
            else { throw NativeMediaError.storage }
            var processed: [String: Any] = ["id": processing.id.uuidString,
                "createdAt": NativeJSON.timestamp(processing.createdAt),
                "patch": patchObject, "outputDigest": processing.outputSHA256,
                "outputInspection": try NativeJSON.object(processing.outputInspection),
                "integrity": try NativeJSON.object(processing.integrity)]
            if needsRecheck { processed["needsRecheck"] = true }
            if let planID = processing.planID { processed["planId"] = planID.uuidString }
            if let name = processing.outputDisplayName { processed["outputDisplayName"] = name }
            if let folder = processing.autoExportFolder { processed["autoExportFolder"] = folder }
            map["processing"] = processed
        }
        if !history.isEmpty {
            map["previous"] = history.reversed().map { ["id": $0.id.uuidString, "date": NativeJSON.timestamp($0.createdAt)] }
        }
        if let previewPath { map["previewPath"] = previewPath }
        return map
    }
}

enum NativeJSON {
    static func timestamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
}

/// URL equality includes directory hints/trailing URL separators. Confinement
/// concerns filesystem components instead; resolve links separately before
/// comparing them so identical directory URLs do not produce false failures.
enum NativeFileSystem {
    static func samePath(_ left: URL, _ right: URL) -> Bool {
        left.isFileURL && right.isFileURL
            && left.standardizedFileURL.pathComponents == right.standardizedFileURL.pathComponents
    }
    static func isDescendant(_ candidate: URL, of root: URL) -> Bool {
        guard candidate.isFileURL, root.isFileURL else { return false }
        let components = candidate.standardizedFileURL.pathComponents
        let parent = root.standardizedFileURL.pathComponents
        return components.count > parent.count && components.starts(with: parent)
    }
}

/// Serializes the local journal. Native-only generated relative names are the
/// sole authority for disk access. Flutter can request a validated name stem.
actor NativeSessionStore {
    private struct QualificationKey: Hashable { let session: UUID; let processing: UUID }
    static let maximumSessions = 100
    static let maximumManifestBytes = 2 * 1_048_576
    static let maximumMediaBytes: Int64 = 4 * 1_073_741_824
    private struct Manifest: Codable { let schemaVersion: Int; let sessions: [NativeSession] }
    let root: URL
    let previewRoot: URL
    let autoExportRoot: URL?
    let authorize: @Sendable () async throws -> Void
    let mediaSizeLimit: Int64
    private let processOperation: @Sendable (URL, URL, CameraPatch) async throws -> ProcessingResult
    private let metadataProcessOperation: @Sendable (URL, URL, MetadataPatch) async throws -> ProcessingResult
    private let previousRoot: URL?
    private(set) var ledger: WorkspaceLedger?
    var activePlan: UUID?
    // Actor isolation permits another call while a provider or writer awaits.
    private(set) var stagingWrites = 0
    private var loaded = false
    private(set) var sessions: [NativeSession] = []
    // Recovery can filter damaged rows, so the first commit normalizes the snapshot.
    private var manifestOrderCommitted = false
    private var qualifiedComparisons = [QualificationKey: IntegrityComparison]()
    // Internal diagnostic only; never exposed through the Flutter channel.
    var cachedQualificationCount: Int { qualifiedComparisons.count }

    init(authorize: @escaping @Sendable () async throws -> Void = {
        try await MainActor.run {
            guard ZlarpLicenseService.shared.allowsAccess else {
                throw NativeMediaError.unsupported("Activate your Zlarp license to continue.")
            }
        }
    }, root: URL, previousRoot: URL? = nil, previewRoot: URL? = nil, autoExportRoot: URL? = nil, mediaSizeLimit: Int64 = NativeSessionStore.maximumMediaBytes,
         processOperation: @escaping @Sendable (URL, URL, CameraPatch) async throws -> ProcessingResult = {
        try await MetadataEngine.process(source: $0, output: $1, patch: $2)
    }, metadataProcessOperation: @escaping @Sendable (URL, URL, MetadataPatch) async throws -> ProcessingResult = {
        try await MetadataEngine.processMetadataPatch(source: $0, output: $1, patch: $2, integrityPolicy: .allowAdditionalMetadataChanges)
    }) {
        self.root = root.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(root.lastPathComponent, isDirectory: true)
        self.previousRoot = previousRoot.map { url in
            url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
                .appendingPathComponent(url.lastPathComponent, isDirectory: true)
        }
        self.previewRoot = (previewRoot ?? root.deletingLastPathComponent().appendingPathComponent("NativeMediaPreviews", isDirectory: true))
            .standardizedFileURL.resolvingSymlinksInPath()
        // Keep the unresolved destination so a Files-visible symlink is refused.
        self.autoExportRoot = autoExportRoot?.standardizedFileURL
        self.authorize = authorize
        self.processOperation = processOperation
        self.metadataProcessOperation = metadataProcessOperation
        self.mediaSizeLimit = max(1, min(mediaSizeLimit, Self.maximumMediaBytes))
    }

    // The delivery row is the durable decision. Do not create a second
    // transaction just to retire the warning originally stored on the input.
    func reconcileAutomaticWarning(at index: Int) {
        guard sessions[index].notes.contains(NativeSession.automaticWarning) else { return }
        if let output = sessions[index].processing, output.autoExportFolder == nil {
            guard let row = try? previousDelivery(output.id, kind: .automatic),
                  let state = row["state"], ["missing", "seen", "saved"].contains(state)
            else { return }
        }
        sessions[index].notes.removeAll { $0 == NativeSession.automaticWarning }
    }

    func list() throws -> [NativeSession] {
        try load()
        return sessions.sorted { $0.createdAt > $1.createdAt }
    }

    func bridgeList() throws -> [[String: Any]] { try list().map { try bridgeMap($0) } }

    func bridgeMap(_ session: NativeSession) throws -> [String: Any] {
        var previewPath: String?
        // Previews are optional cached derivatives. Never forward
        // an invalid path or let one stale thumbnail block project recovery.
        if let name = session.previewName,
           let url = try? confinedPreview(session.id, name: name),
           (try? Self.requireRegularFile(url, maximumBytes: 2 * 1_048_576)) != nil {
            previewPath = url.path
        }
        let needsRecheck = session.processing.map {
            qualifiedComparisons[QualificationKey(session: session.id, processing: $0.id)] == nil
        } ?? false
        var displayed = session
        // Flutter shows an actionable destination check for an outstanding
        // receipt. Do not copy that transient message into original metadata.
        if let id = session.processing?.id,
           session.notes.contains(NativeSession.automaticWarning),
           let row = try? previousDelivery(id, kind: .automatic), row["state"] == "pending" {
            displayed.notes.removeAll { $0 == NativeSession.automaticWarning }
        }
        return try displayed.bridgeMap(previewPath: previewPath, needsRecheck: needsRecheck)
    }

    func importFile(_ providerURL: URL, progress: ImportFeedback? = nil,
                    recovery: WorkspaceWire.ReconnectOriginal? = nil) async throws -> NativeSession {
        try Task.checkCancellation()
        try load()
        guard sessions.count < Self.maximumSessions else { throw ImportIssue.full }
        let id = UUID()
        guard let ext = try? allowedExtension(providerURL.pathExtension) else { throw ImportIssue.format }
        let directory = try createDirectory(id)
        let target = directory.appendingPathComponent("source.\(ext)")
        let staging = WorkspaceCleanup(importing: id, sourceName: target.lastPathComponent)
        try registerStaging(staging)
        stagingWrites += 1
        defer { stagingWrites -= 1 }
        var committed = false
        defer { if !committed { discardStaging(staging) } }
        let scoped = providerURL.startAccessingSecurityScopedResource()
        defer { if scoped { providerURL.stopAccessingSecurityScopedResource() } }
        progress?(.preparing, nil)
        try await ProviderLease().copy(providerURL, to: target, limit: mediaSizeLimit, progress: progress)
        try Task.checkCancellation()
        progress?(.inspecting, nil)
        let session = try await finalizeImport(id: id, target: target,
            displayName: providerURL.lastPathComponent, origin: ImportSource.files.origin,
                                               notes: ImportSource.files.notes, recovery: recovery)
        committed = true
        return session
    }

    func importPhotoResource(_ resource: PHAssetResource, source: ImportSource = .original,
                             progress: ImportFeedback? = nil, recovery: WorkspaceWire.ReconnectOriginal? = nil) async throws -> NativeSession {
        try Task.checkCancellation()
        try load()
        guard sessions.count < Self.maximumSessions else { throw ImportIssue.full }
        guard let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension,
              let safeExtension = try? allowedExtension(ext) else { throw ImportIssue.format }
        let id = UUID(), directory = try createDirectory(id)
        let target = directory.appendingPathComponent("source.\(safeExtension)")
        let staging = WorkspaceCleanup(importing: id, sourceName: target.lastPathComponent)
        try registerStaging(staging)
        stagingWrites += 1
        defer { stagingWrites -= 1 }
        var committed = false
        defer { if !committed { discardStaging(staging) } }
        try await copyPhotoResource(resource, to: target, progress: progress)
        progress?(.inspecting, nil)
        let session = try await finalizeImport(id: id, target: target,
                                               displayName: resource.originalFilename, origin: source.origin, notes: source.notes, recovery: recovery)
        committed = true
        return session
    }

    func copyPhotoResource(_ resource: PHAssetResource, to target: URL, progress: ImportFeedback?) async throws {
        try Task.checkCancellation()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let stream = try NativePhotoStream(target: target, maximumBytes: mediaSizeLimit)
        let transfer = PhotoImportTask(stream: stream, progress: progress)
        options.progressHandler = { transfer.note($0) }
        progress?(.preparing, nil)
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard transfer.begin(continuation) else { return }
                let requestID = PHAssetResourceManager.default().requestData(for: resource, options: options,
                    dataReceivedHandler: { transfer.receive($0) },
                    completionHandler: { transfer.end($0) })
                stream.install(requestID)
            }
        }, onCancel: { transfer.end(CancellationError()) })
        try Task.checkCancellation()
    }

    private func finalizeImport(id: UUID, target: URL, displayName: String, origin: String, notes: [String],
                                recovery: WorkspaceWire.ReconnectOriginal?) async throws -> NativeSession {
        try Self.requireRegularFile(target, maximumBytes: mediaSizeLimit)
        let inspection = try await MetadataEngine.inspect(target)
        try Task.checkCancellation()
        let details = NativeReadableMetadata.details(target, inspection: inspection)
        var session = NativeSession(id: id, displayName: Self.displayName(displayName), origin: origin,
            createdAt: Date(), sourceName: target.lastPathComponent,
            sourceSHA256: try WholeFileDigest.sha256(target), inspection: inspection, details: details,
            notes: notes, processing: nil, history: [])
        if let recovery, recovery.sourceDigest != session.sourceSHA256 { throw ImportIssue.wrongOriginal }
        // This optional decoded, oriented <=512px PNG is for display only.
        // Source bytes remain the sole input to processing and integrity checks.
        do {
            let previewName = "\(id.uuidString).png"
            let preview = try confinedPreview(id, name: previewName)
            let madePreview: Bool
            if inspection.kind.isImage {
                madePreview = NativeReadableMetadata.createPreview(source: target, output: preview)
            } else {
                madePreview = await InspectionReport.moviePreview(target, output: preview)
                try Task.checkCancellation()
            }
            if madePreview {
                session.previewName = previewName
                session.notes.append("The display preview is a separate image capped at 512 pixels; it is never processed or exported as media.")
            }
        }
        if let recovery {
            try await authorize()
            guard try reconnectCandidate(recovery) == nil else { throw NativeMediaError.busy }
            let ext = Self.outputExtension(kind: inspection.kind, original: target.pathExtension).uppercased()
            guard recovery.expectedName.hasSuffix(".\(ext)") else { throw NativeMediaError.invalidArgument }
            try requireAvailableReservation(recovery.expectedName, sessionID: id)
            session.reservedOutputDisplayName = recovery.expectedName
            session.reconnectedFrom = recovery.sessionId
        }
        // Two transfers can start with one free place. The other may finish
        // while inspection awaits a preview. Report capacity, not disk damage.
        guard sessions.count < Self.maximumSessions else { throw ImportIssue.full }
        try Task.checkCancellation()
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: target.path)
        try persistSession(session, at: sessions.count, accepting: WorkspaceCleanup(importing: id, sourceName: session.sourceName))
        return session
    }

    func process(sessionID: UUID, patch: CameraPatch) async throws -> NativeSession {
        try patch.validate()
        return try await processInternal(sessionID: sessionID, cameraPatch: patch, metadataPatch: nil)
    }

    /// Extensions and destinations are always native decisions. Explicit stems
    /// have a separate route so reviewing a plan can never accidentally rename it.
    func reserveOutputNames(sessionIDs: [UUID]) throws -> [String: String] {
        try allocate(sessionIDs: sessionIDs, stems: nil)
    }

    func reserveFilenames(_ selection: [String: Any]) throws -> [String: String] {
        try load()
        guard activePlan == nil, selection.count == 1,
              let rows = selection["files"] as? [[String: String]], !rows.isEmpty,
              rows.count <= Self.maximumSessions else { throw NativeMediaError.invalidArgument }
        var ids: [UUID] = []
        var stems: [UUID: String] = [:]
        for row in rows {
            guard row.count == 2, let raw = row["id"], let id = UUID(uuidString: raw), id.uuidString == raw,
                  let stem = row["stem"], Self.validStem(stem), stems[id] == nil else { throw NativeMediaError.invalidArgument }
            ids.append(id)
            stems[id] = stem
        }
        if let ledger {
            for row in try ledger.entries(.jobs) {
                // An isolated row with no usable ID cannot own another project's name.
                guard let job = (try? JSONSerialization.jsonObject(with: row.bytes)) as? [String: Any],
                      let id = job["sessionId"] as? String, let key = UUID(uuidString: id) else { continue }
                let status = (job["status"] as? String) ?? ""
                if stems[key] != nil && !["completed", "skipped"].contains(status) {
                    throw NativeMediaError.unsupported("Resume or finish the earlier job before renaming its copies.")
                }
            }
        }
        return try allocate(sessionIDs: ids, stems: stems)
    }

    private func allocate(sessionIDs: [UUID], stems: [UUID: String]?) throws -> [String: String] {
        try load()
        guard !sessionIDs.isEmpty, sessionIDs.count <= Self.maximumSessions,
              Set(sessionIDs).count == sessionIDs.count else { throw NativeMediaError.invalidArgument }
        var replacement = sessions
        var names = [String: String]()
        var used = try usedOutputNames(omitting: Set(sessionIDs))
        let indexes = Dictionary(uniqueKeysWithValues: sessions.enumerated().map { ($0.element.id, $0.offset) })
        // Recheck all held names before generating new ones, regardless of order.
        if stems == nil {
            for id in sessionIDs {
                guard let index = indexes[id] else { throw NativeMediaError.notFound }
                if let existing = replacement[index].reservedOutputDisplayName {
                    try Self.validateOutputDisplayName(existing)
                    guard used.insert(existing.uppercased()).inserted else { throw NativeMediaError.outputNameTaken }
                    names[id.uuidString] = existing
                }
            }
        }
        var changed = false
        for id in sessionIDs where names[id.uuidString] == nil {
            guard let index = indexes[id] else { throw NativeMediaError.notFound }
            let session = replacement[index]
            let ext = Self.outputExtension(kind: session.inspection.kind, original: (session.sourceName as NSString).pathExtension).uppercased()
            let name: String
            if let stem = stems?[id] {
                var candidate = "\(stem).\(ext)"
                var n = 1
                while used.contains(candidate.uppercased()) {
                    n += 1
                    guard n <= 99_999 else { throw NativeMediaError.storage }
                    candidate = "\(stem)-\(n).\(ext)"
                }
                try Self.validateOutputDisplayName(candidate)
                name = candidate
            } else {
                name = try nextOutputDisplayName(extension: ext, excluding: used)
            }
            if session.reservedOutputDisplayName != name {
                replacement[index].reservedOutputDisplayName = name
                changed = true
            }
            used.insert(name.uppercased())
            names[id.uuidString] = name
        }
        if changed { try persist(replacement) }
        return names
    }

    func processMetadata(sessionID: UUID, patch: MetadataPatch) async throws -> NativeSession {
        try patch.validate()
        return try await processInternal(sessionID: sessionID, cameraPatch: nil, metadataPatch: patch)
    }

    func processInternal(sessionID: UUID, cameraPatch: CameraPatch?, metadataPatch: MetadataPatch?, planID: UUID? = nil, automaticSave: Bool = true) async throws -> NativeSession {
        try await authorize()
        try load()
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { throw NativeMediaError.notFound }
        let original = sessions[index]
        try checkCapacity(for: original.inspection.byteCount)
        if let reserved = original.reservedOutputDisplayName { try requireAvailableReservation(reserved, sessionID: sessionID) }
        guard original.inspection.kind.isImage || cameraPatch?.lens == nil else { throw NativeMediaError.invalidArgument }
        let source = try ownedFile(sessionID, name: original.sourceName)
        guard try WholeFileDigest.sha256(source) == original.sourceSHA256 else { throw NativeMediaError.sourceChanged }
        // Persist the loss of active output before starting. If processing fails
        // or the app terminates, an earlier successful result cannot be exported
        // under the new request. Prior successful files remain native history.
        if let active = original.processing { try requireResolved(active) }
        let versionLimit = try ledger?.versionLimit() ?? 10
        var pending = original
        if let prior = pending.processing { pending.history.append(prior) }
        pending.processing = nil
        pending.notes.removeAll { $0 == NativeSession.automaticWarning }
        let discardedHistory = pending.history.dropLast(versionLimit).map {
            WorkspaceCleanup(session: sessionID, outputName: $0.outputName, link: $0.outputDisplayName)
        }
        pending.history = Array(pending.history.suffix(versionLimit))

        let processingID = UUID()
        let outputExtension = Self.outputExtension(kind: original.inspection.kind, original: source.pathExtension)
        let outputName = "output-\(processingID.uuidString).\(outputExtension)"
        let output = try confinedFile(sessionID, name: outputName)
        guard !FileManager.default.fileExists(atPath: output.path) else { throw NativeMediaError.storage }
        let staging = WorkspaceCleanup(session: sessionID, outputName: outputName)
        try persistSession(pending, at: index, staging: discardedHistory + [staging])
        stagingWrites += 1
        defer { stagingWrites -= 1 }
        for item in discardedHistory { discardStaging(item) }
        var committed = false
        defer { if !committed { discardStaging(staging) } }
        let result: ProcessingResult
        if let metadataPatch { result = try await metadataProcessOperation(source, output, metadataPatch) }
        else if let cameraPatch { result = try await processOperation(source, output, cameraPatch) }
        else { throw NativeMediaError.invalidArgument }
        try Task.checkCancellation()
        try Self.requireRegularFile(output, maximumBytes: mediaSizeLimit)
        try await authorize()
        guard try WholeFileDigest.sha256(source) == original.sourceSHA256 else { throw NativeMediaError.sourceChanged }
        guard result.integrity.status != .mismatch,
              !result.integrity.checks.contains(where: { $0.status == .failed }) else {
            let names = result.integrity.checks.filter { $0.status == .failed }.map(\.name)
            throw ProbeError.integrityMismatch(names.isEmpty
                ? "Processing report status mismatch" : names.joined(separator: ", "))
        }
        guard Self.isConsistentReport(result.integrity, allowMetadataWarnings: metadataPatch != nil) else {
            throw ProbeError.integrityMismatch("Processing returned an inconsistent integrity report")
        }
        let outputDisplayName: String
        if let reserved = original.reservedOutputDisplayName {
            try requireAvailableReservation(reserved, sessionID: sessionID)
            outputDisplayName = reserved
        } else { outputDisplayName = try nextOutputDisplayName(extension: outputExtension) }
        let processing = NativeProcessing(id: processingID, createdAt: Date(), patch: cameraPatch,
            metadataPatch: metadataPatch, outputDisplayName: outputDisplayName,
            outputName: outputName, outputInspection: result.outputInspection, integrity: result.integrity,
            outputSHA256: try WholeFileDigest.sha256(output), planID: planID)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: output.path)

        // Actor reentrancy does not permit replacement work: the bridge gate
        // remains held throughout the await. Verify the session still exists.
        guard let finalIndex = sessions.firstIndex(where: { $0.id == sessionID }), sessions[finalIndex].processing == nil,
              sessions[finalIndex].reservedOutputDisplayName == original.reservedOutputDisplayName else {
            throw NativeMediaError.processing
        }
        var finishedSession = sessions[finalIndex]
        finishedSession.processing = processing
        finishedSession.reservedOutputDisplayName = nil
        finishedSession.reconnectedFrom = nil
        try persistSession(finishedSession, at: finalIndex, accepting: staging)
        committed = true
        qualifiedComparisons[QualificationKey(session: sessionID, processing: processingID)] = result.integrity
        // Publishing is an export: incomplete results stay private until the
        // explicit export gate receives an acknowledgement. Commit first so a
        // failed journal write never leaks an uncommitted output into Files.
        if automaticSave, autoExportRoot != nil, Self.isFullyVerified(result.integrity) {
            try await authorize()
            do {
                try recordDelivery(processing, kind: "automatic", state: "pending")
                _ = try publishVerifiedCopy(output, processing: processing)
                var publishedSession = finishedSession
                publishedSession.processing?.autoExportFolder = "On My iPhone/Metadata Editor/Processed Media"
                try persistSession(publishedSession, at: finalIndex)
                finishedSession = publishedSession
                try? recordDelivery(processing, kind: "automatic", state: "saved")
            } catch {
                // The qualified private result is still usable for explicit
                // export. Never claim a Files copy exists after failed saving.
                let note = NativeSession.automaticWarning
                if !finishedSession.notes.contains(note) { finishedSession.notes.append(note) }
                try? persistSession(finishedSession, at: finalIndex)
            }
        }

        return finishedSession
    }

    func exportURL(sessionID: UUID, processingID: UUID, acknowledgeIncomplete: Bool) async throws -> URL {
        try await authorize()
        try load()
        guard let session = sessions.first(where: { $0.id == sessionID }), let output = session.processing else { throw NativeMediaError.notFound }
        guard output.id == processingID else { throw NativeMediaError.invalidArgument }
        try validatePlan(session, output: output)
        try Task.checkCancellation()
        let qualificationKey = QualificationKey(session: sessionID, processing: output.id)
        var comparison = qualifiedComparisons[qualificationKey] ?? output.integrity
        guard !comparison.checks.isEmpty, comparison.status != .mismatch,
              !comparison.checks.contains(where: { $0.status == .failed }) else { throw NativeMediaError.processing }
        guard Self.isConsistentReport(comparison, allowMetadataWarnings: output.metadataPatch != nil) else { throw NativeMediaError.processing }
        let incomplete = comparison.status == .incomplete || !comparison.limitations.isEmpty
            || comparison.checks.contains(where: { $0.status == .notChecked })
        guard !incomplete || acknowledgeIncomplete else {
            throw NativeMediaError.unsupported("Review and explicitly acknowledge the incomplete integrity checks before export.")
        }
        let url = try ownedFile(sessionID, name: output.outputName)
        guard try WholeFileDigest.sha256(url) == output.outputSHA256 else { throw NativeMediaError.processing }
        let source = try ownedFile(sessionID, name: session.sourceName)
        guard try WholeFileDigest.sha256(source) == session.sourceSHA256 else { throw NativeMediaError.processing }
        try Task.checkCancellation()
        if qualifiedComparisons[qualificationKey] == nil {
            let checked = try await verifyContents(session: session, output: output, source: source, url: url)
            comparison = checked.integrity
            try Task.checkCancellation()
            guard let index = sessions.firstIndex(where: {
                $0.id == sessionID && $0.sourceSHA256 == session.sourceSHA256 &&
                $0.processing?.id == processingID && $0.processing?.outputSHA256 == output.outputSHA256
            }) else { throw NativeMediaError.processing }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if try encoder.encode(checked) != encoder.encode(output) {
                var replacement = sessions[index]
                replacement.processing = checked
                try persistSession(replacement, at: index)
            }
            qualifiedComparisons[qualificationKey] = comparison
            guard comparison.status != .mismatch, !comparison.checks.isEmpty,
                  !comparison.checks.contains(where: { $0.status == .failed }) else { throw NativeMediaError.processing }
            guard Self.isConsistentReport(comparison, allowMetadataWarnings: output.metadataPatch != nil) else { throw NativeMediaError.processing }
            let actuallyIncomplete = comparison.status == .incomplete || !comparison.limitations.isEmpty
                || comparison.checks.contains(where: { $0.status == .notChecked })
            guard !actuallyIncomplete || acknowledgeIncomplete else {
                throw NativeMediaError.unsupported("Recovered media has incomplete integrity checks; review and acknowledge them before export.")
            }
        }
        try await authorize()
        try Task.checkCancellation()
        guard sessions.contains(where: {
            $0.id == sessionID && $0.sourceSHA256 == session.sourceSHA256 &&
            $0.processing?.id == processingID && $0.processing?.outputSHA256 == output.outputSHA256
        }) else { throw NativeMediaError.processing }
        return url
    }

    private func verifyContents(session: NativeSession, output: NativeProcessing, source: URL, url: URL) async throws -> NativeProcessing {
        // A recovered JSON report is not proof. Reinspect the real immutable
        // media and recompute the canonical comparison once per launch.
        let inspection = try await MetadataEngine.inspect(url)
        guard inspection.kind == session.inspection.kind else { throw NativeMediaError.processing }
        let comparison: IntegrityComparison
        if let patch = output.metadataPatch {
            try patch.validateReadback(inspection)
            comparison = try await MediaIntegrity.compareMetadata(source: source, output: url, patch: patch, integrityPolicy: .allowAdditionalMetadataChanges)
        } else if let patch = output.patch {
            guard inspection.metadata["make"] == patch.make,
                  inspection.metadata["model"] == patch.model,
                  patch.lens == nil || inspection.metadata["lens"] == patch.lens else { throw NativeMediaError.processing }
            comparison = try await MediaIntegrity.compare(source: source, output: url, patch: patch)
        } else { throw NativeMediaError.processing }
        try Task.checkCancellation()
        guard comparison.status != .mismatch, !comparison.checks.isEmpty,
              !comparison.checks.contains(where: { $0.status == .failed }),
              Self.isConsistentReport(comparison, allowMetadataWarnings: output.metadataPatch != nil)
        else { throw NativeMediaError.processing }
        return NativeProcessing(id: output.id, createdAt: output.createdAt,
            patch: output.patch, metadataPatch: output.metadataPatch, outputDisplayName: output.outputDisplayName,
            autoExportFolder: output.autoExportFolder,
            outputName: output.outputName, outputInspection: inspection,
            integrity: comparison, outputSHA256: output.outputSHA256, planID: output.planID)
    }

    func restoreVersion(_ id: UUID, _ outputID: UUID) async throws -> NativeSession {
        try await authorize()
        try load()
        guard activePlan == nil, let item = sessions.first(where: { $0.id == id }),
              let prior = item.history.first(where: { $0.id == outputID }) else { throw NativeMediaError.notFound }
        if let active = item.processing { try requireResolved(active) }
        try requireResolved(prior)
        try validatePlan(item, output: prior)
        let source = try ownedFile(id, name: item.sourceName)
        let url = try ownedFile(id, name: prior.outputName)
        guard try WholeFileDigest.sha256(url) == prior.outputSHA256,
              try WholeFileDigest.sha256(source) == item.sourceSHA256 else { throw NativeMediaError.processing }
        let verified = try await verifyContents(session: item, output: prior, source: source, url: url)
        try await authorize()
        try Task.checkCancellation()
        guard activePlan == nil, let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].processing?.id == item.processing?.id,
              sessions[index].history.contains(where: { $0.id == outputID }) else { throw NativeMediaError.busy }
        if let current = sessions[index].processing { try requireResolved(current) }
        var next = sessions[index]
        next.history.removeAll { $0.id == outputID }
        if let current = item.processing { next.history.append(current) }
        next.processing = verified
        next.notes.removeAll { $0 == NativeSession.automaticWarning }
        next.reservedOutputDisplayName = nil
        // Commit only the verified switch. Keep the current edit as a recoverable version.
        try persistSession(next, at: index, switchingVersion: true)
        qualifiedComparisons[QualificationKey(session: id, processing: outputID)] = verified.integrity
        return next
    }

    /// Internal names remain UUID-bound; only qualified exports get consumer names.
    func exportCopyURL(sessionID: UUID, processingID: UUID, acknowledgeIncomplete: Bool) async throws -> URL {
        let source = try await exportURL(sessionID: sessionID, processingID: processingID, acknowledgeIncomplete: acknowledgeIncomplete)
        guard let output = sessions.first(where: { $0.id == sessionID })?.processing,
              output.id == processingID else { throw NativeMediaError.notFound }
        let name: String
        if let saved = output.outputDisplayName { name = saved }
        else {
            name = try nextOutputDisplayName(extension: Self.outputExtension(kind: output.outputInspection.kind, original: source.pathExtension))
            guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { throw NativeMediaError.notFound }
            var replacement = sessions[index]
            replacement.processing?.outputDisplayName = name
            try persistSession(replacement, at: index)
        }
        try Self.validateOutputDisplayName(name)
        let folder = try exportsDirectory()
        let target = folder.appendingPathComponent(name)
        guard NativeFileSystem.samePath(target.resolvingSymlinksInPath(), target) else { throw NativeMediaError.storage }
        if FileManager.default.fileExists(atPath: target.path) {
            try Self.requireRegularFile(target, maximumBytes: mediaSizeLimit)
            guard try WholeFileDigest.sha256(target) == output.outputSHA256 else { throw NativeMediaError.storage }
        } else {
            // Same-volume hard link avoids retaining another complete 4 GiB copy.
            // Both app-owned names are immutable; Files exports its own copy.
            try FileManager.default.linkItem(at: source, to: target)
        }
        return target
    }

    func verifyOriginal(sessionID: UUID, processingID: UUID, providerURL: URL) async throws -> [String: Any] {
        let expected = try await exportURL(sessionID: sessionID, processingID: processingID, acknowledgeIncomplete: true)
        let expectedHash = try WholeFileDigest.sha256(expected)
        let expectedBytes = try expected.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let scoped = providerURL.startAccessingSecurityScopedResource()
        defer { if scoped { providerURL.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?, readError: Error?
        var actualHash = "", actualBytes = 0
        NSFileCoordinator().coordinate(readingItemAt: providerURL, options: [], error: &coordinationError) { url in
            do {
                try Self.requireRegularFile(url, maximumBytes: mediaSizeLimit)
                actualHash = try WholeFileDigest.sha256(url)
                actualBytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            } catch { readError = error }
        }
        if let coordinationError { throw coordinationError }
        if let readError { throw readError }
        try Task.checkCancellation()
        return ["exactMatch": expectedHash == actualHash && expectedBytes == actualBytes,
            "expectedSHA256": expectedHash, "actualSHA256": actualHash,
            "expectedBytes": expectedBytes, "actualBytes": actualBytes]
    }

    func loadEditorState() throws -> [String: Any] {
        try load()
        if let ledger {
            var state = try ledger.loadEditor()
            let isolated = try ledger.isolatedCount()
            if isolated > 0 {
                state["schemaVersion"] = 1
                state["isolatedNativeRecords"] = isolated
            } else { state.removeValue(forKey: "isolatedNativeRecords") }
            return state
        }
        let url = root.appendingPathComponent("editor-state.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        try Self.requireRegularFile(url, maximumBytes: 262_144)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let state = object as? [String: Any] else { throw NativeMediaError.storage }
        try Self.validateEditorState(state)
        return state
    }

    func saveEditorState(_ state: [String: Any]) throws {
        try load(); try Self.validateEditorState(state)
        if let ledger {
            try ledger.transaction { try ledger.writeEditor(state) }
            return
        }
        let url = root.appendingPathComponent("editor-state.json")
        if FileManager.default.fileExists(atPath: url.path) { try Self.requireRegularFile(url, maximumBytes: 262_144) }
        let data = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        guard data.count <= 262_144 else { throw NativeMediaError.invalidArgument }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func validateEditorState(_ value: Any, depth: Int = 0) throws {
        guard depth <= 12 else { throw NativeMediaError.invalidArgument }
        if let map = value as? [String: Any] {
            guard map.count <= 256 else { throw NativeMediaError.invalidArgument }
            for (key, child) in map {
                guard key.utf8.count <= 128 else { throw NativeMediaError.invalidArgument }
                try validateEditorState(child, depth: depth + 1)
            }
        } else if let list = value as? [Any] {
            guard list.count <= 500 else { throw NativeMediaError.invalidArgument }
            for child in list { try validateEditorState(child, depth: depth + 1) }
        } else if let text = value as? String {
            guard text.utf8.count <= 8192 else { throw NativeMediaError.invalidArgument }
        } else if let number = value as? NSNumber {
            guard number.doubleValue.isFinite else { throw NativeMediaError.invalidArgument }
        } else if !(value is NSNull) { throw NativeMediaError.invalidArgument }
    }

    func presetExportURL(_ preset: [String: Any]) throws -> URL {
        try load(); try Self.validatePreset(preset)
        let data = try JSONSerialization.data(withJSONObject: preset, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= 32_768 else { throw NativeMediaError.invalidArgument }
        let url = try exportsDirectory().appendingPathComponent("Metadata-Preset.json")
        if FileManager.default.fileExists(atPath: url.path) { try Self.requireRegularFile(url, maximumBytes: 32_768) }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    // JSON booleans also bridge to NSNumber and true casts to Int(1).
    static func isVersionOne(_ raw: Any?) -> Bool {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
        return n as? Int == 1
    }

    static func validatePreset(_ preset: [String: Any]) throws {
        try validateEditorState(preset)
        guard isVersionOne(preset["schemaVersion"]),
              let id = preset["id"] as? String, UUID(uuidString: id) != nil,
              let name = preset["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 128, let raw = preset["patch"] as? [String: Any] else { throw NativeMediaError.invalidArgument }
        let bytes = try JSONSerialization.data(withJSONObject: raw)
        guard bytes.count <= 16_384 else { throw NativeMediaError.invalidArgument }
        try JSONDecoder().decode(MetadataPatch.self, from: bytes).validate()
    }

    private func exportsDirectory() throws -> URL {
        let folder = root.appendingPathComponent("Exports", isDirectory: true).standardizedFileURL
        guard NativeFileSystem.isDescendant(folder, of: root),
              NativeFileSystem.samePath(folder.resolvingSymlinksInPath(), folder) else { throw NativeMediaError.storage }
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw NativeMediaError.storage }
        return folder
    }

    private func usedOutputNames(omitting: Set<UUID> = []) throws -> Set<String> {
        var used = Set(sessions.flatMap { $0.history + ($0.processing.map { [$0] } ?? []) }.compactMap(\.outputDisplayName).map { $0.uppercased() })
        used.formUnion(sessions.filter { !omitting.contains($0.id) }.compactMap(\.reservedOutputDisplayName).map { $0.uppercased() })
        let names = try FileManager.default.contentsOfDirectory(atPath: exportsDirectory().path)
        guard names.count <= 1200 else { throw NativeMediaError.storage }
        used.formUnion(names.map { $0.uppercased() })
        if let autoExportRoot, NativeFileSystem.samePath(autoExportRoot.resolvingSymlinksInPath(), autoExportRoot),
           let autoNames = try? FileManager.default.contentsOfDirectory(atPath: autoExportRoot.path) {
            used.formUnion(autoNames.map { $0.uppercased() })
        }
        return used
    }

    func requireAvailableReservation(_ name: String, sessionID: UUID) throws {
        try Self.validateOutputDisplayName(name)
        guard !(try usedOutputNames(omitting: [sessionID])).contains(name.uppercased()) else {
            throw NativeMediaError.outputNameTaken
        }
    }

    private func nextOutputDisplayName(extension ext: String, excluding names: Set<String>? = nil) throws -> String {
        let safe = try allowedExtension(ext).uppercased()
        let used = try names ?? usedOutputNames()
        let start = Int.random(in: 1000...9999)
        for offset in 0..<9000 {
            let digits = 1000 + (start - 1000 + offset) % 9000
            let name = "IMG_\(digits).\(safe)"
            if !used.contains(name) { return name }
        }
        throw NativeMediaError.storage
    }

    static func isConsistentReport(_ comparison: IntegrityComparison, allowMetadataWarnings: Bool) -> Bool {
        guard !comparison.checks.isEmpty, !comparison.checks.contains(where: { $0.status == .failed }) else { return false }
        let warnings = comparison.checks.filter { $0.status == .warning }
        guard warnings.isEmpty || (allowMetadataWarnings && warnings.allSatisfy { IntegrityPolicy.isAdditionalMetadataCheck($0.name) }) else { return false }
        let incomplete = !comparison.limitations.isEmpty || comparison.checks.contains { $0.status == .notChecked }
        let expected: IntegrityStatus = incomplete ? .incomplete : (warnings.isEmpty ? .verified : .warning)
        return comparison.status == expected
    }

    static func isFullyVerified(_ comparison: IntegrityComparison) -> Bool {
        comparison.status == .verified && comparison.limitations.isEmpty
            && !comparison.checks.isEmpty && comparison.checks.allSatisfy { $0.status == .passed }
    }

    private func publishVerifiedCopy(_ source: URL, processing: NativeProcessing) throws -> URL {
        guard var folder = autoExportRoot, let name = processing.outputDisplayName,
              Self.isFullyVerified(processing.integrity),
              NativeFileSystem.samePath(folder.resolvingSymlinksInPath(), folder),
              !NativeFileSystem.samePath(folder, root), !NativeFileSystem.isDescendant(folder, of: root) else {
            throw NativeMediaError.storage
        }
        try Self.validateOutputDisplayName(name)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        // Files can change the destination while the app remains open.
        folder.removeAllCachedResourceValues()
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw NativeMediaError.storage }
        let target = folder.appendingPathComponent(name)
        let staging = folder.appendingPathComponent(".\(processing.id.uuidString).partial")
        // A public hard link would let a Files editor mutate the private output.
        // Stage the separate copy, then move without overwriting collisions.
        try FileManager.default.copyItem(at: source, to: staging)
        // Only a successful copy gives us a staging file to clean up. Never
        // recursively remove an entry in Files, including a conflicting folder.
        var published = false
        defer {
            if !published {
                staging.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = Darwin.unlink(path) }
                }
            }
        }
        try Self.requireRegularFile(staging, maximumBytes: mediaSizeLimit)
        guard try WholeFileDigest.sha256(staging) == processing.outputSHA256 else { throw NativeMediaError.storage }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        try FileManager.default.moveItem(at: staging, to: target)
        published = true
        return target
    }

    static func validStem(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 144, !value.contains(".."),
              !value.hasSuffix("."), !value.hasSuffix(" "),
              value.range(of: #"\A[\p{L}\p{N}_()\-][\p{L}\p{M}\p{N} _().\-]*\z"#, options: .regularExpression) != nil else { return false }
        return value.range(of: #"\A(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|\z)"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    static func validateOutputDisplayName(_ name: String) throws {
        guard let dot = name.lastIndex(of: "."), validStem(String(name[..<dot])),
              ["JPG","JPEG","HEIC","HEIF","PNG","MP4","MOV"].contains(String(name[name.index(after: dot)...])) else {
            throw NativeMediaError.storage
        }
    }

    static func outputExtension(kind: MediaKind, original: String) -> String {
        let original = original.lowercased()
        switch kind {
        case .jpeg: return ["jpg", "jpeg"].contains(original) ? original : "jpg"
        case .heic: return ["heic", "heif"].contains(original) ? original : "heic"
        case .png: return "png"
        case .mp4: return "mp4"
        case .mov: return "mov"
        }
    }

    func removeExports() throws {
        let folder = try exportsDirectory()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard files.count <= 1200 else { throw NativeMediaError.storage }
        for file in files {
            if file.lastPathComponent != "Metadata-Preset.json" { try Self.validateOutputDisplayName(file.lastPathComponent) }
            try Self.requireRegularFile(file, maximumBytes: Int64.max, minimumBytes: 0)
        }
        for file in files { try FileManager.default.removeItem(at: file) }
    }

    func delete(_ id: UUID) throws {
        try load()
        guard activePlan == nil, stagingWrites == 0 else { throw NativeMediaError.busy }
        try recoverOrphans()
        guard let session = sessions.first(where: { $0.id == id }) else { throw NativeMediaError.notFound }
        if ledger != nil {
            try persist(sessions.filter { $0.id != id }, retiring: [session])
            do { try reclaimPending() } catch { throw CleanupFailure.pending }
        } else {
            let names = (session.history + (session.processing.map { [$0] } ?? [])).compactMap(\.outputDisplayName)
            try persist(sessions.filter { $0.id != id })
            try removeDirectory(id)
            try removePreview(id)
            for name in names { try removeExport(name) }
        }
    }

    func clear() throws {
        try load()
        guard activePlan == nil, stagingWrites == 0 else { throw NativeMediaError.busy }
        try recoverOrphans()
        if ledger != nil {
            try persist([], retiring: sessions, clearing: true)
            do {
                try reclaimPending()
                try removeExports()
                _ = try archiveStaging(clean: true)
            } catch { throw CleanupFailure.pending }
        } else {
            let identifiers = sessions.map(\.id)
            try persist([])
            for id in identifiers { try removeDirectory(id); try removePreview(id) }
            try removeExports()
            _ = try archiveStaging(clean: true)
        }
    }

    func load() throws {
        guard !loaded else { return }
        InspectionScratch.prepare()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard NativeFileSystem.samePath(root.resolvingSymlinksInPath(), root) else { throw NativeMediaError.storage }
        try FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard NativeFileSystem.samePath(previewRoot.resolvingSymlinksInPath(), previewRoot),
              !NativeFileSystem.samePath(previewRoot, root), !NativeFileSystem.isDescendant(previewRoot, of: root) else { throw NativeMediaError.storage }
        var excluded = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        if let previousRoot {
            let proposed = try WorkspaceLedger(root: root)
            let migration = WorkspaceMigration(root: root, previous: previousRoot, ledger: proposed, sizeLimit: mediaSizeLimit)
            let restored = try migration.open()
            ledger = proposed
            sessions = restored
            for index in sessions.indices { reconcileAutomaticWarning(at: index) }
            loaded = true
            // One inaccessible staging item must not block opening intact work.
            try? reclaimPending()
            return
        }
        let manifestURL = root.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            try Self.requireRegularFile(manifestURL, maximumBytes: Int64(Self.maximumManifestBytes))
            let data = try Data(contentsOf: manifestURL, options: .mappedIfSafe)
            let manifest: Manifest
            do { manifest = try JSONDecoder().decode(Manifest.self, from: data) }
            catch { throw NativeMediaError.storage }
            guard manifest.schemaVersion == 1, manifest.sessions.count <= Self.maximumSessions,
                  Set(manifest.sessions.map(\.id)).count == manifest.sessions.count else { throw NativeMediaError.storage }
            var reservedNames = Set<String>()
            let outputNames = Set(manifest.sessions.flatMap { $0.history + ($0.processing.map { [$0] } ?? []) }.compactMap(\.outputDisplayName).map { $0.uppercased() })
            for session in manifest.sessions {
                guard session.history.count <= 10, session.notes.count <= 100 else { throw NativeMediaError.storage }
                _ = try ownedFile(session.id, name: session.sourceName)
                if let previewName = session.previewName { _ = try confinedPreview(session.id, name: previewName) }
                if let name = session.reservedOutputDisplayName {
                    try Self.validateOutputDisplayName(name)
                    let ext = Self.outputExtension(kind: session.inspection.kind, original: URL(fileURLWithPath: session.sourceName).pathExtension).uppercased()
                    guard name.hasSuffix(".\(ext)"), reservedNames.insert(name.uppercased()).inserted,
                          !outputNames.contains(name.uppercased()) else { throw NativeMediaError.storage }
                }
                for processing in session.history + (session.processing.map { [$0] } ?? []) {
                    guard (processing.patch != nil) != (processing.metadataPatch != nil) else { throw NativeMediaError.storage }
                    if let patch = processing.metadataPatch { try patch.validate() }
                    if let name = processing.outputDisplayName { try Self.validateOutputDisplayName(name) }
                    guard processing.autoExportFolder == nil || processing.autoExportFolder == "On My iPhone/Metadata Editor/Processed Media" else {
                        throw NativeMediaError.storage
                    }
                    _ = try ownedFile(session.id, name: processing.outputName)
                    guard processing.outputName.hasPrefix("output-\(processing.id.uuidString).") else { throw NativeMediaError.storage }
                }
            }
            sessions = manifest.sessions
        }
        // A termination before journal commit can leave owned staging files.
        // Recover only after validating the entire manifest, and never follow
        // links or recurse into foreign directories while discarding orphans.
        try recoverOrphans()
        loaded = true
    }

    private func persistSession(_ item: NativeSession, at index: Int, switchingVersion: Bool = false,
                                staging: [WorkspaceCleanup] = [], accepting: WorkspaceCleanup? = nil) throws {
        var next = sessions
        if index == next.count {
            guard !next.contains(where: { $0.id == item.id }) else { throw NativeMediaError.storage }
            next.append(item)
        } else {
            guard next.indices.contains(index), next[index].id == item.id else { throw NativeMediaError.storage }
            next[index] = item
        }
        try commit(next, changed: manifestOrderCommitted ? index : nil,
                   staging: staging, accepting: accepting, retiring: [], clearing: false,
                   switched: switchingVersion ? item.id : nil)
    }

    func persist(_ replacement: [NativeSession], staging: [WorkspaceCleanup] = [],
                 accepting: WorkspaceCleanup? = nil, retiring: [NativeSession] = [],
                 clearing: Bool = false) throws {
        try commit(replacement, changed: nil, staging: staging, accepting: accepting,
                   retiring: retiring, clearing: clearing)
    }

    private func commit(_ replacement: [NativeSession], changed: Int?, staging: [WorkspaceCleanup],
                        accepting: WorkspaceCleanup?, retiring: [NativeSession], clearing: Bool, switched: UUID? = nil) throws {
        guard replacement.count <= Self.maximumSessions else { throw NativeMediaError.storage }
        if let ledger {
            let rows = try WorkspaceMigration.entries(changed.map { [replacement[$0]] } ?? replacement)
            try ledger.transaction {
                if let changed, let row = rows.first {
                    try ledger.writeManifest(row, at: changed, existingCount: sessions.count)
                } else {
                    try ledger.replace(.manifests, rows)
                }
                for task in staging { try ledger.stageCleanup(task) }
                if let accepting { try ledger.remove(.control, accepting.key) }
                if let switched { try ledger.detachFinishedRun(containing: switched) }
                if clearing || !retiring.isEmpty { try ledger.retire(retiring, all: clearing) }
                let retained = Set(replacement.flatMap { $0.history + ($0.processing.map { [$0] } ?? []) }.map(\.id))
                for removed in sessions.flatMap({ $0.history + ($0.processing.map { [$0] } ?? []) }) where !retained.contains(removed.id) {
                    for kind in DeliveryDestination.allCases {
                        try ledger.remove(.deliveries, "\(removed.id.uuidString)-\(kind.rawValue)")
                    }
                    if let plan = removed.planID {
                        for bucket in [WorkspaceLedger.Bucket.plans, .attempts, .prepared] {
                            try ledger.remove(bucket, plan.uuidString)
                        }
                    }
                }
                if let plan = activePlan,
                   let receipt = replacement.compactMap(\.processing).first(where: { $0.planID == plan }) {
                    try ledger.set(.prepared, plan.uuidString, WorkspaceLedger.encode([
                        "id": receipt.id.uuidString, "digest": receipt.outputSHA256
                    ]))
                }
            }
            manifestOrderCommitted = true
        } else {
            try persistLegacy(replacement)
        }
        sessions = replacement
        pruneCache(replacement)
    }

    private func persistLegacy(_ replacement: [NativeSession]) throws {
        let data = try JSONEncoder().encode(Manifest(schemaVersion: 1, sessions: replacement))
        guard data.count <= Self.maximumManifestBytes else { throw NativeMediaError.storage }
        let url = root.appendingPathComponent("manifest.json")
        // Refuse existing links before atomic replacement; no backup restore or
        // path sent by Flutter can change the journal's destination.
        if FileManager.default.fileExists(atPath: url.path) { try Self.requireRegularFile(url, maximumBytes: Int64(Self.maximumManifestBytes)) }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func pruneCache(_ replacement: [NativeSession]) {
        // Qualification applies only to each session's current frozen output.
        // History remains on disk without retaining its potentially large check
        // reports in this additional cache. Replacement/deletion/clear all use
        // this same journal transition, bounding cache entries by live sessions.
        let liveKeys = Set(replacement.compactMap { session in
            session.processing.map { QualificationKey(session: session.id, processing: $0.id) }
        })
        qualifiedComparisons = qualifiedComparisons.filter { liveKeys.contains($0.key) }
    }

    private func createDirectory(_ id: UUID) throws -> URL {
        let directory = try confinedDirectory(id)
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw NativeMediaError.storage }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return directory
    }

    func confinedDirectory(_ id: UUID) throws -> URL {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true).standardizedFileURL
        guard NativeFileSystem.isDescendant(directory, of: root),
              NativeFileSystem.samePath(directory.resolvingSymlinksInPath(), directory) else { throw NativeMediaError.storage }
        return directory
    }

    func confinedFile(_ id: UUID, name: String) throws -> URL {
        guard !name.contains("/"), !name.contains("\\"), !name.hasPrefix(".") else { throw NativeMediaError.storage }
        let base = (name as NSString).deletingPathExtension
        if base != "source" {
            guard base.hasPrefix("output-"), let outputID = UUID(uuidString: String(base.dropFirst(7))),
                  base == "output-\(outputID.uuidString)" else { throw NativeMediaError.storage }
        }
        _ = try allowedExtension((name as NSString).pathExtension)
        let directory = try confinedDirectory(id)
        let url = directory.appendingPathComponent(name).standardizedFileURL
        guard NativeFileSystem.samePath(url.deletingLastPathComponent(), directory),
              NativeFileSystem.samePath(url.resolvingSymlinksInPath(), url) else { throw NativeMediaError.storage }
        return url
    }

    func ownedFile(_ id: UUID, name: String) throws -> URL {
        let url = try confinedFile(id, name: name)
        try Self.requireRegularFile(url, maximumBytes: mediaSizeLimit)
        return url
    }

    func removeFile(_ id: UUID, name: String) throws {
        let url = try confinedFile(id, name: name)
        if FileManager.default.fileExists(atPath: url.path) { try Self.requireRegularFile(url, maximumBytes: Int64.max, minimumBytes: 0); try FileManager.default.removeItem(at: url) }
    }

    private func removeDirectory(_ id: UUID) throws {
        let directory = try confinedDirectory(id)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        // Do not traverse attacker-controlled nested directories or links.
        let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard children.count <= 32 else { throw NativeMediaError.storage }
        for child in children { try Self.requireRegularFile(child, maximumBytes: Int64.max, minimumBytes: 0) }
        for child in children { try FileManager.default.removeItem(at: child) }
        try FileManager.default.removeItem(at: directory)
    }

    func recoverOrphans() throws {
        // Unknown 2.0 objects may be isolates or files from a staged migration.
        // Reclaim only explicit session IDs and known temporary objects there.
        if ledger != nil { return }
        let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        guard children.count <= 512 else { throw NativeMediaError.storage }
        let known = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        for child in children where child.lastPathComponent != "manifest.json" {
            guard let id = UUID(uuidString: child.lastPathComponent), child.lastPathComponent == id.uuidString else { continue }
            _ = try confinedDirectory(id)
            guard let session = known[id] else { try removeDirectory(id); continue }
            let retained = Set([session.sourceName] + session.history.map(\.outputName) + (session.processing.map { [$0.outputName] } ?? []))
            let files = try FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)
            guard files.count <= 32 else { throw NativeMediaError.storage }
            for file in files where !retained.contains(file.lastPathComponent) {
                try Self.requireRegularFile(file, maximumBytes: Int64.max, minimumBytes: 0)
                try FileManager.default.removeItem(at: file)
            }
        }
        let previews = try FileManager.default.contentsOfDirectory(at: previewRoot, includingPropertiesForKeys: nil)
        guard previews.count <= 512 else { throw NativeMediaError.storage }
        let retainedPreviews = Set(sessions.compactMap(\.previewName))
        for preview in previews where !retainedPreviews.contains(preview.lastPathComponent) {
            guard preview.pathExtension == "png", let id = UUID(uuidString: preview.deletingPathExtension().lastPathComponent),
                  preview.lastPathComponent == "\(id.uuidString).png" else { continue }
            try removePreview(id)
        }
        // Remove stale consumer links left by replacement/interrupted deletion.
        let exports = try exportsDirectory()
        let files = try FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
        guard files.count <= 1200 else { throw NativeMediaError.storage }
        let retainedNames = Set(sessions.flatMap { $0.history + ($0.processing.map { [$0] } ?? []) }.compactMap(\.outputDisplayName))
        for file in files where file.lastPathComponent != "Metadata-Preset.json" && !retainedNames.contains(file.lastPathComponent) {
            try removeExport(file.lastPathComponent)
        }
    }

    func removeExport(_ name: String) throws {
        try Self.validateOutputDisplayName(name)
        let file = try exportsDirectory().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) {
            try Self.requireRegularFile(file, maximumBytes: Int64.max, minimumBytes: 0)
            try FileManager.default.removeItem(at: file)
        }
    }

    private func confinedPreview(_ id: UUID, name: String) throws -> URL {
        guard name == "\(id.uuidString).png" else { throw NativeMediaError.storage }
        let url = previewRoot.appendingPathComponent(name).standardizedFileURL
        guard NativeFileSystem.samePath(url.deletingLastPathComponent(), previewRoot),
              NativeFileSystem.samePath(url.resolvingSymlinksInPath(), url) else { throw NativeMediaError.storage }
        return url
    }

    func removePreview(_ id: UUID) throws {
        let url = try confinedPreview(id, name: "\(id.uuidString).png")
        if FileManager.default.fileExists(atPath: url.path) { try Self.requireRegularFile(url, minimumBytes: 0); try FileManager.default.removeItem(at: url) }
    }

    private func allowedExtension(_ value: String) throws -> String {
        let ext = value.lowercased()
        guard ["jpg", "jpeg", "heic", "heif", "png", "mp4", "mov"].contains(ext) else { throw NativeMediaError.unsupported("Choose a JPEG, HEIC, PNG, MP4 or MOV file.") }
        return ext
    }

    static func requireRegularFile(_ url: URL, maximumBytes: Int64 = maximumMediaBytes, minimumBytes: Int64 = 1) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let count = values.fileSize, Int64(count) >= minimumBytes, Int64(count) <= maximumBytes else { throw NativeMediaError.storage }
    }

    private static func displayName(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map { String($0) }.joined().prefix(256))
    }
}

/// PhotoKit may deliver callbacks on different queues. The lock protects the
/// stream, byte limit and cancellation ID; no complete media Data is retained.
final class NativePhotoStream: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let maximumBytes: Int64
    private var count: Int64 = 0
    private var requestID: PHAssetResourceDataRequestID?
    private var failure: Error?
    private var finished = false

    init(target: URL, maximumBytes: Int64) throws {
        guard !FileManager.default.fileExists(atPath: target.path), maximumBytes > 0,
              FileManager.default.createFile(atPath: target.path, contents: nil) else { throw NativeMediaError.storage }
        handle = try FileHandle(forWritingTo: target)
        self.maximumBytes = maximumBytes
    }
    deinit { try? handle.close() }
    func install(_ id: PHAssetResourceDataRequestID) {
        lock.lock(); requestID = id; let shouldCancel = failure != nil; lock.unlock()
        if shouldCancel { PHAssetResourceManager.default().cancelDataRequest(id) }
    }
    func accept(_ data: Data) {
        lock.lock()
        guard !finished, failure == nil else { lock.unlock(); return }
        if Int64(data.count) > maximumBytes - count { failure = ImportIssue.tooLarge }
        else {
            do { try handle.write(contentsOf: data); count += Int64(data.count) }
            catch { failure = NativeMediaError.storage }
        }
        let cancellation = failure == nil ? nil : requestID
        lock.unlock()
        if let cancellation { PHAssetResourceManager.default().cancelDataRequest(cancellation) }
    }
    func cancel() {
        lock.lock(); if !finished { failure = CancellationError() }; let cancellation = finished ? nil : requestID; lock.unlock()
        if let cancellation { PHAssetResourceManager.default().cancelDataRequest(cancellation) }
    }
    func finish(_ error: Error?) -> Error? {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return failure }
        finished = true
        if failure == nil, let error { failure = error }
        if failure == nil && count == 0 { failure = NativeMediaError.storage }
        do { try handle.synchronize(); try handle.close() } catch { if failure == nil { failure = NativeMediaError.storage } }
        return failure
    }
}

enum NativeReadableMetadata {
    static func createPreview(source url: URL, output: URL) -> Bool {
        guard !FileManager.default.fileExists(atPath: output.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceShouldCacheImmediately: false] as CFDictionary),
              image.width <= 512, image.height <= 512,
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { try? FileManager.default.removeItem(at: output); return false }
        return true
    }
    static func details(_ url: URL, inspection: MediaInspection) -> [String: String] {
        var details = inspection.metadata
        guard inspection.kind.isImage,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return details }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let fields: [(String, Any?)] = [
            ("dateTime", tiff[kCGImagePropertyTIFFDateTime as String]),
            ("dateTimeOriginal", exif[kCGImagePropertyExifDateTimeOriginal as String]),
            ("exposureTime", exif[kCGImagePropertyExifExposureTime as String]),
            ("fNumber", exif[kCGImagePropertyExifFNumber as String]),
            ("focalLength", exif[kCGImagePropertyExifFocalLength as String]),
            ("focalLength35mm", exif[kCGImagePropertyExifFocalLenIn35mmFilm as String]),
            ("exposureBias", exif[kCGImagePropertyExifExposureBiasValue as String])]
        for (key, value) in fields {
            if let string = value as? String { details[key] = String(string.prefix(256)) }
            else if let number = value as? NSNumber, number.doubleValue.isFinite { details[key] = number.stringValue }
        }
        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = iso.first, first.doubleValue.isFinite { details["iso"] = first.stringValue }
        // GPS stays in canonical structured location evidence. Opaque MakerNote,
        // IPTC blobs and arbitrary metadata dictionaries are never flattened.
        return details
    }
}
