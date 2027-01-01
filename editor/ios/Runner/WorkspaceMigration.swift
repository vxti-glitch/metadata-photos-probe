// Swift 5 · WorkspaceMigration.swift · iOS 17 · private shadow import
import Foundation
import ProbeCore

/// Called by NativeSessionStore while opening its private workspace. Prior
/// session files, settings and public copies are never migration destinations.
struct WorkspaceMigration {
    let root: URL
    let previous: URL
    let ledger: WorkspaceLedger
    let sizeLimit: Int64
    private let files = FileManager.default
    private enum Fault: Error { case damaged }
    private static let active = Data("workspace-2".utf8)

    func open() throws -> [NativeSession] {
        try ledger.check()
        if let marker = try ledger.read(.control, "active") {
            guard marker == Self.active else { throw NativeMediaError.storage }
        } else {
            guard !NativeFileSystem.samePath(root, previous),
                  !NativeFileSystem.isDescendant(root, of: previous),
                  !NativeFileSystem.isDescendant(previous, of: root),
                  NativeFileSystem.samePath(previous.resolvingSymlinksInPath(), previous) else {
                throw NativeMediaError.storage
            }
            let rawManifest = try legacy("manifest.json", Int64(NativeSessionStore.maximumManifestBytes))
            let rawSettings = try legacy("editor-state.json", 262_144)
            let list = try sourceRows(rawManifest)
            let settings = try editor(rawSettings)
            let valid = try restore(list, importing: true)
            try Task.checkCancellation()
            try ledger.transaction {
                try ledger.replace(.manifests, Self.entries(valid))
                if let settings { try ledger.writeEditor(settings) }
                try ledger.set(.control, "migration", WorkspaceLedger.encode([
                    "previous": rawSettings != nil || rawManifest != nil,
                    "sessions": valid.count, "examined": list.count
                ]))
            }
            try ledger.check()
            let saved = try ledger.entries(.manifests)
            guard saved.map(\.key) == valid.map({ $0.id.uuidString }) else { throw NativeMediaError.storage }
            _ = try ledger.loadEditor()
            try ledger.transaction { try ledger.set(.control, "active", Self.active) }
            return valid
        }
        let records = try ledger.entries(.manifests, limit: NativeSessionStore.maximumSessions)
        return try restore(records, importing: false)
    }

    static func entries(_ sessions: [NativeSession]) throws -> [WorkspaceLedger.Entry] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try sessions.map { session in
            WorkspaceLedger.Entry(key: session.id.uuidString, bytes: try encoder.encode(session))
        }
    }

    private func legacy(_ name: String, _ limit: Int64) throws -> Data? {
        let url = previous.appendingPathComponent(name)
        guard (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw NativeMediaError.storage }
        do {
            try NativeSessionStore.requireRegularFile(url, maximumBytes: limit, minimumBytes: 0)
            return try Data(contentsOf: url)
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return nil
        }
    }

    private func isolate(_ key: String, _ bytes: Data) throws {
        let body = bytes.isEmpty ? Data("null".utf8) : bytes
        try ledger.transaction { try ledger.set(.broken, key, body) }
    }

    private func sourceRows(_ bytes: Data?) throws -> [WorkspaceLedger.Entry] {
        guard let bytes else { return [] }
        let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String:Any]
        if let version = object?["schemaVersion"] as? Int, version > 1 { throw NativeMediaError.storage }
        guard NativeSessionStore.isVersionOne(object?["schemaVersion"]), let rows = object?["sessions"] as? [Any],
              rows.count <= NativeSessionStore.maximumSessions else {
            try isolate("manifest", bytes)
            return []
        }
        return try rows.enumerated().map { index, item in
            WorkspaceLedger.Entry(key: "legacy-\(index)", bytes: try WorkspaceLedger.encode(item))
        }
    }

    private func editor(_ bytes: Data?) throws -> [String:Any]? {
        guard let bytes else { return nil }
        let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String:Any]
        if let version = object?["schemaVersion"] as? Int, version > 1 { throw NativeMediaError.storage }
        guard var object, NativeSessionStore.isVersionOne(object["schemaVersion"]) else {
            try isolate("editor", bytes)
            return nil
        }
        for key in Array(object.keys) {
            guard let value = object[key] else { continue }
            do { try NativeSessionStore.validateEditorState([key: value]) }
            catch {
                try isolate("editor", bytes)
                object.removeValue(forKey: key)
            }
        }
        return object
    }

    private func restore(_ rows: [WorkspaceLedger.Entry], importing: Bool) throws -> [NativeSession] {
        var result = [NativeSession]()
        var names = Set<String>()
        var identifiers = Set<UUID>()
        let decoded = rows.map { try? JSONDecoder().decode(NativeSession.self, from: $0.bytes) }
        let counts = Dictionary(grouping: decoded.compactMap { $0?.id }, by: { $0 })
        for (index, entry) in rows.enumerated() {
            try Task.checkCancellation()
            do {
                guard var session = decoded[index], importing || entry.key == session.id.uuidString,
                      counts[session.id]?.count == 1, identifiers.insert(session.id).inserted,
                      session.history.count <= 10, session.notes.count <= 100,
                      session.sourceName.hasPrefix("source."), session.sourceName.filter({ $0 == "." }).count == 1,
                      Self.validDigest(session.sourceSHA256) else { throw Fault.damaged }
                try check(session.id, session.sourceName, digest: session.sourceSHA256, importing: importing)
                var repair = false
                var outputs = Set<UUID>()
                func qualifies(_ output: NativeProcessing) throws -> Bool {
                    do {
                        guard outputs.insert(output.id).inserted, (output.patch != nil) != (output.metadataPatch != nil),
                              Self.validDigest(output.outputSHA256),
                              output.outputName.hasPrefix("output-\(output.id.uuidString)."),
                              output.outputName.filter({ $0 == "." }).count == 1,
                              output.autoExportFolder == nil || output.autoExportFolder == "On My iPhone/Metadata Editor/Processed Media"
                        else { throw Fault.damaged }
                        if let patch = output.metadataPatch, (try? patch.validate()) == nil { throw Fault.damaged }
                        if let name = output.outputDisplayName {
                            guard (try? NativeSessionStore.validateOutputDisplayName(name)) != nil else { throw Fault.damaged }
                        }
                        try check(session.id, output.outputName, digest: output.outputSHA256, importing: importing)
                        if let name = output.outputDisplayName { names.insert(name.uppercased()) }
                        return true
                    } catch Fault.damaged { repair = true; return false }
                }
                let kept = try session.history.filter(qualifies)
                session.history = kept
                if let output = session.processing, !(try qualifies(output)) { session.processing = nil }
                if session.previewName != "\(session.id.uuidString).png" || importing { session.previewName = nil }
                if repair { try isolate("outputs-\(session.id.uuidString)", entry.bytes) }
                result.append(session)
            } catch Fault.damaged {
                try isolate("session-\(entry.key)", entry.bytes)
            }
        }
        for index in result.indices {
            guard let name = result[index].reservedOutputDisplayName else { continue }
            let ext = NativeSessionStore.outputExtension(kind: result[index].inspection.kind,
                original: (result[index].sourceName as NSString).pathExtension).uppercased()
            if (try? NativeSessionStore.validateOutputDisplayName(name)) == nil || !name.hasSuffix(".\(ext)") ||
                !names.insert(name.uppercased()).inserted {
                try isolate("reservation-\(result[index].id.uuidString)", try JSONEncoder().encode(result[index]))
                result[index].reservedOutputDisplayName = nil
            }
        }
        return result
    }

    static func validDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // A previous attempt may already have committed this copy. Validate it
    // again before reusing it. Filesystem failures such as protected storage
    // and low disk space propagate, so they can never become an empty library.
    private func check(_ id: UUID, _ name: String, digest: String, importing: Bool) throws {
        guard name.utf8.count <= 60, !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0),
              ["jpg","jpeg","png","heic","heif","mov","mp4"].contains((name as NSString).pathExtension.lowercased())
            else { throw Fault.damaged }
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let target = directory.appendingPathComponent(name)
        func regular(_ file: URL) throws {
            guard NativeFileSystem.samePath(file.resolvingSymlinksInPath(), file) else { throw Fault.damaged }
            do { try NativeSessionStore.requireRegularFile(file, maximumBytes: sizeLimit) }
            catch let error as CocoaError where [.fileNoSuchFile,.fileReadNoSuchFile].contains(error.code) { throw Fault.damaged }
            catch NativeMediaError.storage { throw Fault.damaged }
        }
        guard NativeFileSystem.samePath(directory.resolvingSymlinksInPath(), directory),
              NativeFileSystem.samePath(target.deletingLastPathComponent(), directory) else { throw Fault.damaged }
        if importing {
            let source = previous.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(name)
            try regular(source)
            guard try WholeFileDigest.sha256(source) == digest else { throw Fault.damaged }
            if !files.fileExists(atPath: target.path) {
                if !files.fileExists(atPath: directory.path) {
                    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                }
                let stage = directory.appendingPathComponent(".import-\(UUID().uuidString)")
                try files.copyItem(at: source, to: stage)
                defer { if files.fileExists(atPath: stage.path) { try? files.removeItem(at: stage) } }
                try regular(stage)
                guard try WholeFileDigest.sha256(stage) == digest else { throw NativeMediaError.storage }
                try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: stage.path)
                try files.moveItem(at: stage, to: target)
            }
        }
        try regular(target)
        if importing, try WholeFileDigest.sha256(target) != digest { throw Fault.damaged }
    }
}
