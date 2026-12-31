// Swift 5 · StoredMediaArchive.swift · iOS 17 and macOS 14 · bounded ZIP export
import Foundation
import CryptoKit
import zlib

/// Creates only flat, uncompressed archives. The only inputs are app-owned
/// qualified copies. No extraction or parsing of arbitrary ZIPs is performed.
public enum StoredMediaArchive {
    public struct Item: Sendable {
        let file: URL
        let name: Data
        let size: UInt32
        let digest: String
        public init(file: URL, name: String, size: Int64, digest: String) throws {
            let label = name.precomposedStringWithCanonicalMapping
            guard file.isFileURL, !label.isEmpty, label.utf8.count <= 180,
                  label.range(of: #"\A[\p{L}\p{N}_()\-][\p{L}\p{M}\p{N} _().\-]*\.(?:JPG|JPEG|HEIC|HEIF|PNG|MOV|MP4)\z"#,
                              options: .regularExpression) != nil,
                  !label.contains(".."), !label.contains("\\"),
                  digest.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else {
                throw ProbeError.invalidPatch
            }
            guard size > 0, size < Int64(UInt32.max) else {
                throw ProbeError.unsupported("ZIP size limit")
            }
            self.file = file
            self.size = UInt32(size)
            self.name = Data(label.utf8)
            self.digest = digest
        }
    }

    private struct Member {
        let item: Item
        let offset: UInt32
        let crc: UInt32

        func header(central: Bool) -> Data {
            var data = Data()
            if central {
                data.appendLE(UInt32(0x02014b50))
                data.appendLE(UInt16(20))
            } else {
                data.appendLE(UInt32(0x04034b50))
            }
            data.appendLE(UInt16(20))
            data.appendLE(UInt16(0x0800)) // UTF-8
            data.appendLE(UInt16(0))      // stored
            data.appendLE(UInt16(0))
            data.appendLE(UInt16(33))     // Jan 1, 1980. No disclosure of local file times.
            data.appendLE(crc)
            data.appendLE(item.size)
            data.appendLE(item.size)
            data.appendLE(UInt16(item.name.count))
            data.appendLE(UInt16(0))
            if central {
                data.appendLE(UInt16(0))
                data.appendLE(UInt16(0))
                data.appendLE(UInt16(0))
                data.appendLE(UInt32(0))
                data.appendLE(offset)
            }
            data.append(item.name)
            return data
        }
    }

    public static func size(_ items: [Item]) throws -> Int64 {
        guard (1...100).contains(items.count),
              Set(items.map { String(decoding: $0.name, as: UTF8.self).uppercased() }).count == items.count
            else { throw ProbeError.invalidPatch }
        let count = items.reduce(Int64(22)) { $0 + Int64($1.size) + Int64(76 + 2 * $1.name.count) }
        guard count < Int64(UInt32.max) else { throw ProbeError.unsupported("ZIP size limit") }
        return count
    }

    private static func check(_ test: Bool) throws {
        if !test { throw ProbeError.readbackFailed("ZIP verification") }
    }

    private static func transfer(_ file: FileHandle, item: Item, to output: FileHandle?) throws -> UInt32 {
        var digest = SHA256()
        var crc: uLong = 0
        var remaining = Int(item.size)
        while remaining > 0 {
            try Task.checkCancellation()
            let count = min(1_048_576, remaining)
            guard let data = try file.read(upToCount: count), !data.isEmpty else {
                throw ProbeError.readbackFailed("Incomplete ZIP entry")
            }
            let initial = crc
            crc = data.withUnsafeBytes { bytes in
                zlib.crc32(initial, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(data.count))
            }
            digest.update(data: data)
            try output?.write(contentsOf: data)
            remaining -= data.count
        }
        let sha = digest.finalize().map { String(format: "%02x", $0) }.joined()
        try check(sha == item.digest)
        return UInt32(truncatingIfNeeded: crc)
    }

    /// Consume bounded chunks and verify every member against its independent
    /// processing receipt a second time from the staged archive before exposing it.
    public static func write(_ items: [Item], to output: URL) throws {
        let total = try size(items)
        guard output.isFileURL, !FileManager.default.fileExists(atPath: output.path) else { throw ProbeError.outputExists }
        let partial = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
        try Data().write(to: partial, options: .withoutOverwriting)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: partial) } }
        let file = try FileHandle(forUpdating: partial)
        defer { try? file.close() }
        var entries = [Member]()
        var position: UInt32 = 0
        for item in items {
            try Task.checkCancellation()
            let attrs = try item.file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == Int(item.size)
                else { throw ProbeError.readbackFailed("ZIP input changed") }
            let member = try writeMember(item, in: file, at: position)
            entries.append(member)
            position += UInt32(30 + item.name.count) + item.size
        }
        var directory = Data()
        for member in entries { directory.append(member.header(central: true)) }
        let directorySize = UInt32(directory.count)
        directory.appendLE(UInt32(0x06054b50))
        directory.appendLE(UInt16(0))
        directory.appendLE(UInt16(0))
        directory.appendLE(UInt16(entries.count))
        directory.appendLE(UInt16(entries.count))
        directory.appendLE(directorySize)
        directory.appendLE(position)
        directory.appendLE(UInt16(0))
        try file.write(contentsOf: directory)
        try file.synchronize()
        try check(try file.offset() == UInt64(total))
        try file.seek(toOffset: 0)
        for member in entries {
            try check(try file.offset() == UInt64(member.offset))
            let header = member.header(central: false)
            try check(try file.read(upToCount: header.count) == header)
            try check(try transfer(file, item: member.item, to: nil) == member.crc)
        }
        try check(try file.read(upToCount: directory.count + 1) == directory)
        try file.close()
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: partial, to: output)
        committed = true
    }

    private static func writeMember(_ item: Item, in file: FileHandle, at position: UInt32) throws -> Member {
        let source = try FileHandle(forReadingFrom: item.file)
        defer { try? source.close() }
        try file.write(contentsOf: Data(count: 30 + item.name.count))
        let crc = try transfer(source, item: item, to: file)
        try check((try source.read(upToCount: 1))?.isEmpty ?? true)
        let entry = Member(item: item, offset: position, crc: crc)
        let end = try file.offset()
        try file.seek(toOffset: UInt64(position))
        try file.write(contentsOf: entry.header(central: false))
        try file.seek(toOffset: end)
        return entry
    }
}

private extension Data {
    mutating func appendLE<Value: FixedWidthInteger>(_ integer: Value) {
        var little = integer.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
