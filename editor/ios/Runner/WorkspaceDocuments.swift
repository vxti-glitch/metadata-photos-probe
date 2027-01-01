// Swift 5 · WorkspaceDocuments.swift · iOS 17 · reviewed report and configuration exchange
import Foundation

enum WorkspaceDocument: String, CaseIterable {
    case reportJSON, reportText, cameras, presets, diagnostics

    var filename: String {
        switch self {
        case .reportJSON: return "Metadata-Report.json"
        case .reportText: return "Metadata-Report.txt"
        case .cameras: return "Camera-Profiles.json"
        case .presets: return "Metadata-Presets.json"
        case .diagnostics: return "Metadata-Support.json"
        }
    }

    var readable: Bool { self == .cameras || self == .presets }
    static let maximum = 1_048_576

    init(kind: String) throws {
        guard let decoded = Self(rawValue: kind) else { throw NativeMediaError.invalidArgument }
        self = decoded
    }

    func encoded(_ payload: [String: Any]) throws -> Data {
        try NativeSessionStore.validateEditorState(payload)
        guard payload["document"] as? String == rawValue else { throw NativeMediaError.invalidArgument }
        let data: Data
        if self == .reportText {
            guard let lines = payload["lines"] as? [String], !lines.isEmpty else {
                throw NativeMediaError.invalidArgument
            }
            data = Data((lines.joined(separator: "\n") + "\n").utf8)
        } else {
            // Portable files use the same compact UTF-8 and literal slashes
            // as the size check in Flutter. Keep reports easy to read.
            if readable, !NativeSessionStore.isVersionOne(payload["version"]) {
                throw NativeMediaError.invalidArgument
            }
            let options: JSONSerialization.WritingOptions = readable
                ? [.sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .prettyPrinted]
            data = try JSONSerialization.data(withJSONObject: payload, options: options)
        }
        guard !data.isEmpty, data.count <= Self.maximum else {
            throw NativeMediaError.unsupported("This document is too large. Export fewer items at once.")
        }
        return data
    }

    // The Files picker gets a dedicated temporary document. Never reuse a source filename.
    func stage(_ payload: [String: Any]) async throws -> URL {
        try Task.checkCancellation()
        let data = try encoded(payload)
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        let file = folder.appendingPathComponent(filename)
        do {
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            try Task.checkCancellation()
            return file
        } catch {
            release(file)
            throw error
        }
    }

    func release(_ file: URL) {
        let parent = file.deletingLastPathComponent()
        guard file.lastPathComponent == filename, UUID(uuidString: parent.lastPathComponent) != nil,
              NativeFileSystem.samePath(parent.deletingLastPathComponent(), FileManager.default.temporaryDirectory),
              (try? parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return }
        try? FileManager.default.removeItem(at: file)
        if (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    // The acquiring task owns the security scope until the File Provider
    // releases its accessor, even if a waiting request is canceled.
    private static func configuration(_ file: URL, limit: Int) async throws -> [String: Any] {
        try Task.checkCancellation()
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let data = try await ProviderLease().coordinated(file) { url -> Data in
            try NativeSessionStore.requireRegularFile(url, maximumBytes: Int64(limit))
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var bytes = Data()
            while let chunk = try handle.read(upToCount: min(65_536, limit + 1 - bytes.count)), !chunk.isEmpty {
                try Task.checkCancellation()
                bytes.append(chunk)
                guard bytes.count <= limit else { throw NativeMediaError.invalidArgument }
            }
            return bytes
        }
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NativeMediaError.invalidArgument
        }
        try NativeSessionStore.validateEditorState(payload)
        try Task.checkCancellation()
        return payload
    }

    static func readLegacyPreset(_ file: URL) async throws -> [String: Any] {
        do {
            let payload = try await configuration(file, limit: 32_768)
            try NativeSessionStore.validatePreset(payload)
            return payload
        } catch is CancellationError { throw CancellationError() }
        catch let issue as ImportIssue { throw issue }
        catch { throw NativeMediaError.invalidArgument }
    }

    func read(_ file: URL) async throws -> [String: Any] {
        guard readable else { throw NativeMediaError.invalidArgument }
        do {
            let payload = try await Self.configuration(file, limit: Self.maximum)
            if self == .presets, payload["document"] == nil {
                try NativeSessionStore.validatePreset(payload)
                return ["document": rawValue, "version": 1, "items": [payload]]
            }
            guard payload["document"] as? String == rawValue,
                  NativeSessionStore.isVersionOne(payload["version"]) else { throw NativeMediaError.invalidArgument }
            return payload
        } catch is CancellationError { throw CancellationError() }
        catch let issue as ImportIssue { throw issue }
        catch {
            throw NativeMediaError.unsupported("Choose a matching Metadata Editor configuration up to 1 MB.")
        }
    }
}
