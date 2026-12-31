// Swift 5 · InspectionScratch.swift · iOS 17 · single-use, protected inspection copies
import Foundation
import Darwin

struct InspectionScratch {
    private static let area = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("MetadataEditorInspect-v2", isDirectory: true)
    // Swift initializes this once for all stores, before this process can
    // create its first scratch folder. A new read cannot sweep a live one.
    private static let cleaned: Void = sweep(in: area)
    static func prepare() { _ = cleaned }

    let id = UUID()
    let directory: URL
    let sample: URL
    let thumb: URL

    init(suffix: String) throws {
        Self.prepare()
        let fm = FileManager.default
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        let base = Self.area
        guard NativeFileSystem.samePath(base.resolvingSymlinksInPath(), base) else {
            throw NativeMediaError.storage
        }
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: protection)
        let target = base.appendingPathComponent(id.uuidString, isDirectory: true)
        guard !fm.fileExists(atPath: target.path),
              NativeFileSystem.samePath(target.resolvingSymlinksInPath(), target) else {
            throw NativeMediaError.storage
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: protection)
        let name = "source." + suffix.lowercased()
        directory = target
        sample = target.appendingPathComponent(Self.sourceName(name) ? name : "source.media")
        thumb = target.appendingPathComponent("preview.png")
    }

    private static func sourceName(_ name: String) -> Bool {
        name.range(of: #"\Asource\.[a-z0-9]{1,12}\z"#, options: .regularExpression) != nil
    }

    func close() { Self.clear(directory, in: Self.area) }

    static func sweep(in base: URL) {
        guard NativeFileSystem.samePath(base.resolvingSymlinksInPath(), base),
              let folders = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        else { return }
        for folder in folders { clear(folder, in: base) }
    }

    private static func clear(_ folder: URL, in base: URL) {
        guard let uuid = UUID(uuidString: folder.lastPathComponent),
              uuid.uuidString == folder.lastPathComponent,
              NativeFileSystem.samePath(folder.deletingLastPathComponent(), base),
              NativeFileSystem.samePath(folder.resolvingSymlinksInPath(), folder),
              let info = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              files.count <= 2 else { return }
        for file in files {
            guard sourceName(file.lastPathComponent) || file.lastPathComponent == "preview.png",
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false else { return }
        }
        // Never recurse into unexpected storage, even if it changed during cleanup.
        for file in files { _ = Darwin.unlink(file.path) }
        _ = Darwin.rmdir(folder.path)
    }
}
