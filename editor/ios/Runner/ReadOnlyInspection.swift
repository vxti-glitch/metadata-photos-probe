// Swift 5 · ReadOnlyInspection.swift · iOS 17 · Files reports without a project or mutable media
import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Flutter

struct FileObservation: Sendable {
    let id: UUID
    let name: String
    let format: String
    let image: Bool
    let byteCount: Int64
    let entries: [[String: String]]
    let preview: Data?

    @MainActor func bridgeMap() -> [String: Any] {
        var result: [String: Any] = [
            "id": id.uuidString.lowercased(), "name": name, "format": format,
            "image": image, "byteCount": byteCount, "entries": entries
        ]
        if let preview { result["preview"] = FlutterStandardTypedData(bytes: preview) }
        return result
    }
}

enum ReadOnlyIssue: Error {
    case count, unreadable, protected
    var message: String {
        switch self {
        case .count: return "Choose one file to inspect or two to compare."
        case .unreadable: return "iOS could not read this image or movie. Try the original from Files."
        case .protected: return "Protected movies cannot be inspected. Choose a local, unprotected file."
        }
    }
}

extension NativeSessionStore {
    /// Distinct from a session. No record, original path or full media bytes
    /// survive the read. Only the optional thumbnail and bounded text cross.
    func observeFile(_ provider: URL, progress: ImportFeedback? = nil) async throws -> FileObservation {
        try Task.checkCancellation()
        try await authorize()
        guard provider.isFileURL else { throw NativeMediaError.invalidArgument }
        let scoped = provider.startAccessingSecurityScopedResource()
        defer { if scoped { provider.stopAccessingSecurityScopedResource() } }
        let id = UUID()
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.resolvingSymlinksInPath()
        let directory = temporary.appendingPathComponent("Inspect-" + id.uuidString, isDirectory: true)
        guard !manager.fileExists(atPath: directory.path),
              NativeFileSystem.samePath(directory.resolvingSymlinksInPath(), directory) else { throw NativeMediaError.storage }
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        let ext = provider.pathExtension.lowercased()
        let suffix = ext.range(of: "^[a-z0-9]{1,12}$", options: .regularExpression) == nil ? "media" : ext
        let sample = directory.appendingPathComponent("source." + suffix)
        let thumb = directory.appendingPathComponent("preview.png")
        defer {
            try? manager.removeItem(at: sample)
            try? manager.removeItem(at: thumb)
            try? manager.removeItem(at: directory)
        }
        try await ProviderLease().copy(provider, to: sample, limit: mediaSizeLimit, progress: progress)
        try Task.checkCancellation()
        progress?(.inspecting, nil)
        try Self.requireRegularFile(sample, maximumBytes: mediaSizeLimit)
        let bytes = try sample.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0 else { throw ReadOnlyIssue.unreadable }
        let clean = provider.lastPathComponent.unicodeScalars.prefix(256).filter { !CharacterSet.controlCharacters.contains($0) }
        let name = String(String.UnicodeScalarView(clean)).replacingOccurrences(of: "\\", with: "_")
        guard !name.isEmpty else { throw ReadOnlyIssue.unreadable }
        let image: Bool, format: String, tags: [[String: String]], hasPreview: Bool
        if let source = CGImageSourceCreateWithURL(sample as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           CGImageSourceGetCount(source) > 0, let identifier = CGImageSourceGetType(source) as String?,
           let type = UTType(identifier), type.conforms(to: .image) {
            image = true
            format = type.preferredFilenameExtension?.uppercased() ?? identifier
            tags = try InspectionReport.image(sample)
            try Task.checkCancellation()
            hasPreview = NativeReadableMetadata.createPreview(source: sample, output: thumb)
        } else {
            image = false
            let handle = try FileHandle(forReadingFrom: sample)
            let header = try handle.read(upToCount: 24) ?? Data()
            try handle.close()
            guard header.count >= 12, header[4..<8].elementsEqual("ftyp".utf8) else { throw ReadOnlyIssue.unreadable }
            let offset = header.prefix(4).elementsEqual([0, 0, 0, 1]) ? 16 : 8
            guard header.count >= offset + 4 else { throw ReadOnlyIssue.unreadable }
            let brand = String(decoding: header[offset..<(offset + 4)], as: UTF8.self)
            let asset = InspectionReport.localAsset(sample)
            let locked = try await asset.load(.hasProtectedContent)
            if locked { throw ReadOnlyIssue.protected }
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty, try await asset.load(.isReadable) else { throw ReadOnlyIssue.unreadable }
            switch brand {
            case "M4V ", "M4VH", "M4VP": format = "M4V"
            case "qt  ": format = "MOV"
            case "mp41", "mp42": format = "MP4"
            default: format = "ISO base media video"
            }
            tags = try await InspectionReport.movie(sample)
            try Task.checkCancellation()
            hasPreview = await InspectionReport.moviePreview(sample, output: thumb)
        }
        try Task.checkCancellation()
        var preview: Data?
        if hasPreview {
            try Self.requireRegularFile(thumb, maximumBytes: 2 * 1_048_576)
            preview = try Data(contentsOf: thumb)
        }
        try await authorize()
        return FileObservation(id: id, name: name, format: format, image: image,
                               byteCount: Int64(bytes), entries: tags, preview: preview)
    }
}
