// Swift 5 · WorkspaceDelivery.swift · iOS 17 · durable destination intents and receipts
import Foundation
import Photos
import ProbeCore

enum DeliveryFailure: Error {
    case addAccess, photos, destination, uncertain, previous, limit
}

enum DeliveryDestination: String, CaseIterable, Sendable {
    case files, photos, share, archive, automatic
}

enum DeliveryOutcome: String, Sendable {
    case pending, saved, handedOff, canceled, failed, seen, missing
}

typealias DeliveryItem = (id: UUID, output: UUID, acknowledged: Bool)

struct DeliveryRequest: Sendable {
    let id: UUID
    // This public correlation value carries no authority. Keep the native
    // attempt token used by finishDelivery private, even for old receipts.
    let receipt = UUID()
    let kind: DeliveryDestination
    let outputs: [UUID]
    let files: [URL]

    init(_ kind: DeliveryDestination, outputs: [UUID], files: [URL]) throws {
        guard kind != .automatic, !outputs.isEmpty, outputs.count <= NativeSessionStore.maximumSessions,
              Set(outputs).count == outputs.count,
              files.count == (kind == .archive ? 1 : outputs.count),
              Set(files.map { $0.lastPathComponent.uppercased() }).count == files.count
            else { throw NativeMediaError.invalidArgument }
        self.id = UUID()
        self.kind = kind
        self.outputs = outputs
        self.files = files
    }

    func providerOutcome(count: Int) -> DeliveryOutcome {
        // A partial list does not tell us which original request(s) landed.
        count == files.count ? .saved : .pending
    }

    func releaseArchive() {
        guard kind == .archive, let file = files.first,
              file.lastPathComponent == "Edited copies.zip",
              UUID(uuidString: file.deletingLastPathComponent().lastPathComponent) != nil,
              file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "ArchiveStaging",
              NativeFileSystem.samePath(file, file.resolvingSymlinksInPath()) else { return }
        try? FileManager.default.removeItem(at: file)
        let parent = file.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: parent)
        }
    }
}

struct PhotosResource: Sendable {
    let url: URL
    let video: Bool

    init(_ url: URL) throws {
        try NativeSessionStore.validateOutputDisplayName(url.lastPathComponent)
        try NativeSessionStore.requireRegularFile(url)
        self.url = url
        self.video = ["MOV", "MP4"].contains(url.pathExtension)
    }

    func options() -> PHAssetResourceCreationOptions {
        let config = PHAssetResourceCreationOptions()
        config.shouldMoveFile = false
        config.originalFilename = url.lastPathComponent
        return config
    }

    static func addPermission() async throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let authorization: PHAuthorizationStatus
        if status == .notDetermined {
            authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        } else {
            authorization = status
        }
        guard authorization == .authorized || authorization == .limited else { throw DeliveryFailure.addAccess }
    }

    static func add(_ files: [URL]) async throws {
        let resources = try files.map { try PhotosResource($0) }
        try Task.checkCancellation()
        // One public PhotoKit transaction. No originals, prior library assets,
        // album membership, library attributes or Apple IDs are modified.
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for resource in resources {
                    let create = PHAssetCreationRequest.forAsset()
                    create.addResource(with: resource.video ? .video : .photo, fileURL: resource.url, options: resource.options())
                }
            }
        } catch {
            throw DeliveryFailure.photos
        }
    }
}

extension NativeSessionStore {
    func previousDelivery(_ output: UUID, kind: DeliveryDestination) throws -> [String: String]? {
        guard let ledger else { throw NativeMediaError.storage }
        guard let data = try ledger.read(.deliveries, "\(output.uuidString)-\(kind.rawValue)") else { return nil }
        return try Self.deliveryRecord(data, output: output, kind: kind)
    }

    private static func deliveryRecord(_ data: Data, output: UUID, kind: DeliveryDestination) throws -> [String: String] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: String],
              value["id"] == output.uuidString, value["kind"] == kind.rawValue,
              let raw = value["state"], let outcome = DeliveryOutcome(rawValue: raw),
              !(kind == .share && outcome == .saved),
              !(kind != .share && outcome == .handedOff),
              let time = value["time"], ISO8601DateFormatter().date(from: time) != nil
        else { throw NativeMediaError.storage }
        if let raw = value["receipt"], UUID(uuidString: raw)?.uuidString != raw {
            throw NativeMediaError.storage
        }
        if let prior = value["earlier"], prior != "seen",
           prior != (kind == .share ? "handedOff" : "saved") {
            throw NativeMediaError.storage
        }
        return value
    }

    func requireResolved(_ output: NativeProcessing) throws {
        guard ledger != nil else { return }
        for kind in DeliveryDestination.allCases {
            if kind == .automatic, output.autoExportFolder != nil { continue }
            if try previousDelivery(output.id, kind: kind)?["state"] == "pending" {
                throw DeliveryFailure.previous
            }
        }
    }

    func deliveryHistory() throws -> [String: Any] {
        try load()
        guard let ledger else { throw NativeMediaError.storage }
        let records = Dictionary(uniqueKeysWithValues: try ledger.entries(.deliveries, limit: Self.maximumSessions * 11 * DeliveryDestination.allCases.count).map { ($0.key, $0.bytes) })
        var entries = [[String: String]]()
        for output in sessions.compactMap(\.processing) {
            for kind in DeliveryDestination.allCases {
                guard let bytes = records["\(output.id.uuidString)-\(kind.rawValue)"] else { continue }
                var value = try Self.deliveryRecord(bytes, output: output.id, kind: kind)
                value.removeValue(forKey: "attempt")
                // A fully journaled automatic Files save is also evidenced
                // by the immutable session if the second receipt write failed.
                if kind == .automatic, value["state"] == "pending", output.autoExportFolder != nil {
                    value["state"] = "saved"
                }
                entries.append(value)
            }
        }
        return ["items": entries]
    }

    func resolveDelivery(_ request: WorkspaceWire.ResolveDelivery) throws -> [String: Any] {
        try load()
        guard let ledger, let kind = DeliveryDestination(rawValue: request.kind),
              request.decision == "seen" || request.decision == "missing",
              let output = sessions.compactMap(\.processing).first(where: { $0.id == request.processingId }),
              kind != .automatic || output.autoExportFolder == nil else {
            throw NativeMediaError.invalidArgument
        }
        try ledger.transaction {
            // A second attempt can target the same destination in the same second.
            // An older row without a receipt can only match another explicit null.
            guard var record = try previousDelivery(request.processingId, kind: kind),
                  record["state"] == "pending", record["receipt"] == request.receipt?.uuidString
            else { throw NativeMediaError.invalidArgument }
            record["state"] = request.decision
            record["time"] = NativeJSON.timestamp(Date())
            try ledger.set(.deliveries, "\(request.processingId.uuidString)-\(kind.rawValue)", WorkspaceLedger.encode(record))
        }
        if kind == .automatic, let index = sessions.firstIndex(where: { $0.processing?.id == request.processingId }) {
            reconcileAutomaticWarning(at: index)
        }
        return try deliveryHistory()
    }

    func prepareDelivery(_ kind: DeliveryDestination, items: [DeliveryItem]) async throws -> DeliveryRequest {
        try await authorize()
        try load()
        guard let ledger, kind != .automatic, activePlan == nil, !items.isEmpty,
              items.count <= Self.maximumSessions, Set(items.map { $0.id }).count == items.count,
              Set(items.map { $0.output }).count == items.count else { throw NativeMediaError.invalidArgument }
        var urls = [URL]()
        var members = [StoredMediaArchive.Item]()
        for item in items {
            try Task.checkCancellation()
            if try previousDelivery(item.output, kind: kind)?["state"] == "pending" {
                throw DeliveryFailure.previous
            }
            let file = try await exportCopyURL(sessionID: item.id, processingID: item.output,
                                               acknowledgeIncomplete: item.acknowledged)
            guard let receipt = sessions.first(where: { $0.id == item.id })?.processing, receipt.id == item.output else {
                throw NativeMediaError.notFound
            }
            if kind == .archive {
                do {
                    members.append(try StoredMediaArchive.Item(file: file, name: file.lastPathComponent,
                        size: receipt.outputInspection.byteCount, digest: receipt.outputSHA256))
                } catch ProbeError.unsupported { throw DeliveryFailure.limit }
            }
            urls.append(file)
        }
        if kind == .archive { urls = [try writeArchive(members)] }
        let request = try DeliveryRequest(kind, outputs: items.map { $0.output }, files: urls)
        do {
            try await authorize()
            try Task.checkCancellation()
            try ledger.transaction {
                for item in items {
                    guard sessions.contains(where: { $0.id == item.id && $0.processing?.id == item.output })
                        else { throw NativeMediaError.notFound }
                    let prior = try previousDelivery(item.output, kind: kind)
                    guard prior?["state"] != "pending" else { throw DeliveryFailure.previous }
                    var row = ["state": "pending", "time": NativeJSON.timestamp(Date()), "kind": kind.rawValue,
                               "id": item.output.uuidString, "attempt": request.id.uuidString,
                               "receipt": request.receipt.uuidString]
                    if let state = prior?["state"], ["saved", "handedOff", "seen"].contains(state) {
                        row["earlier"] = state
                    } else if let previous = prior?["earlier"] { row["earlier"] = previous }
                    try ledger.set(.deliveries, "\(item.output.uuidString)-\(kind.rawValue)", WorkspaceLedger.encode(row))
                }
            }
            return request
        } catch {
            request.releaseArchive()
            throw error
        }
    }

    func finishDelivery(_ request: DeliveryRequest, outcome: DeliveryOutcome) throws {
        guard let ledger, outcome != .seen, outcome != .missing,
              !(request.kind == .share && outcome == .saved),
              !(request.kind != .share && outcome == .handedOff) else { throw NativeMediaError.invalidArgument }
        if outcome == .pending { return }
        try ledger.transaction {
            for id in request.outputs {
                guard var current = try previousDelivery(id, kind: request.kind),
                      current["state"] == "pending", current["attempt"] == request.id.uuidString
                else { throw NativeMediaError.invalidArgument }
                current["state"] = outcome.rawValue
                current["time"] = NativeJSON.timestamp(Date())
                try ledger.set(.deliveries, "\(id.uuidString)-\(request.kind.rawValue)", WorkspaceLedger.encode(current))
            }
        }
    }

    /// Scoped to the app's internal ZIP staging directory. Only random, generated
    /// folder names and a fixed output or known temporary file are eligible.
    func archiveStaging(clean: Bool) throws -> Int64 {
        let fm = FileManager.default
        let directory = root.appendingPathComponent("ArchiveStaging", isDirectory: true)
        guard fm.fileExists(atPath: directory.path) else { return 0 }
        guard NativeFileSystem.samePath(directory, directory.resolvingSymlinksInPath()) else { throw NativeMediaError.storage }
        var count: Int64 = 0
        for folder in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  NativeFileSystem.samePath(folder, folder.resolvingSymlinksInPath()),
                  try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                guard file.lastPathComponent == "Edited copies.zip" ||
                        (file.pathExtension == "partial" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil),
                      NativeFileSystem.samePath(file, file.resolvingSymlinksInPath()) else { continue }
                try Self.requireRegularFile(file, maximumBytes: Int64(UInt32.max), minimumBytes: 0)
                if clean { try fm.removeItem(at: file) }
                else { count += Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
            }
            if clean, try fm.contentsOfDirectory(atPath: folder.path).isEmpty { try fm.removeItem(at: folder) }
        }
        return count
    }

    private func writeArchive(_ members: [StoredMediaArchive.Item]) throws -> URL {
        _ = try archiveStaging(clean: true)
        do { try checkCapacity(for: StoredMediaArchive.size(members)) }
        catch ProbeError.unsupported { throw DeliveryFailure.limit }
        let parent = root.appendingPathComponent("ArchiveStaging", isDirectory: true)
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard NativeFileSystem.samePath(parent, parent.resolvingSymlinksInPath()) else { throw NativeMediaError.storage }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        let target = folder.appendingPathComponent("Edited copies.zip")
        do {
            try StoredMediaArchive.write(members, to: target)
            return target
        } catch {
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                try? FileManager.default.removeItem(at: folder)
            }
            throw error
        }
    }
}
