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
            data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .prettyPrinted])
        }
        guard !data.isEmpty, data.count <= Self.maximum else {
            throw NativeMediaError.unsupported("This document is too large. Export fewer items at once.")
        }
        return data
    }

    // The Files picker gets a dedicated temporary document. Never reuse a source filename.
    func stage(_ payload: [String: Any]) throws -> URL {
        let data = try encoded(payload)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        let file = folder.appendingPathComponent(filename)
        do {
            try data.write(to: file, options: [.atomic, .completeFileProtection])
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

    func read(_ file: URL) async throws -> [String: Any] {
        guard readable else { throw NativeMediaError.invalidArgument }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var result: [String: Any]?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &failure) { url in
            do {
                try NativeSessionStore.requireRegularFile(url, maximumBytes: Int64(Self.maximum))
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: Self.maximum + 1), data.count <= Self.maximum,
                      let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (payload["document"] as? String == self.rawValue ||
                       (self == .presets && payload["document"] == nil && payload["schemaVersion"] as? Int == 1)) else { return }
                try NativeSessionStore.validateEditorState(payload)
                if self == .presets, payload["document"] == nil {
                    try NativeSessionStore.validatePreset(payload)
                    result = ["document": self.rawValue, "version": 1, "items": [payload]]
                } else {
                    result = payload
                }
            } catch { result = nil }
        }
        guard failure == nil, let result else {
            throw NativeMediaError.unsupported("Choose a matching Metadata Editor configuration up to 1 MB.")
        }
        return result
    }
}
