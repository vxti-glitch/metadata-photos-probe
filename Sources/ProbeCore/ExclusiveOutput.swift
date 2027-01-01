// Swift 5.9 · ExclusiveOutput.swift · ProbeCore on iOS 17 and macOS 14
import Darwin
import Foundation

/// A path checked before hashing or parsing may acquire a different owner.
/// Only a successful exclusive operation grants the caller cleanup rights.
enum ExclusiveOutput {
    static func create(_ url: URL) throws -> FileHandle {
        guard url.isFileURL else { throw ProbeError.invalidPatch }
        let descriptor = try url.withUnsafeFileSystemRepresentation { name -> Int32 in
            guard let name else { throw ProbeError.invalidPatch }
            let fd = Darwin.open(name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { try failure(errno) }
            return fd
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func copy(_ source: FileHandle, size: UInt64, to url: URL) throws {
        guard url.isFileURL else { throw ProbeError.invalidPatch }
        try Task.checkCancellation()
        let cloned = try url.withUnsafeFileSystemRepresentation { name -> Bool in
            guard let name else { throw ProbeError.invalidPatch }
            if fclonefileat(source.fileDescriptor, AT_FDCWD, name, 0) == 0 { return true }
            if errno == EEXIST { throw ProbeError.outputExists }
            return false
        }
        if cloned { return }
        // Volumes without cloning still require exclusive creation.
        try streamCopy(source, size: size, to: url)
    }

    static func streamCopy(_ source: FileHandle, size: UInt64, to url: URL) throws {
        try Task.checkCancellation()
        try source.seek(toOffset: 0)
        let file = try create(url)
        do {
            var remaining = size
            while remaining > 0 {
                try Task.checkCancellation()
                guard let bytes = try source.read(upToCount: Int(min(remaining, 2_097_152))), !bytes.isEmpty else {
                    throw ProbeError.writeFailed("Unexpected end of source while copying")
                }
                try file.write(contentsOf: bytes)
                remaining -= UInt64(bytes.count)
            }
            if let extra = try source.read(upToCount: 1), !extra.isEmpty {
                throw ProbeError.writeFailed("Source grew while copying")
            }
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func publish(_ from: URL, to destination: URL) throws {
        try Task.checkCancellation()
        // Both URLs are siblings on the same volume. A plain rename may replace
        // another writer's completed file in between a name check and the move.
        let result = from.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else { return Int32(EINVAL) }
                return renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
        if result == 0 { return }
        if result == ENOTSUP || result == EINVAL {
            // Link never replaces an existing file. Caller still cleans the temporary name.
            do { try FileManager.default.linkItem(at: from, to: destination) }
            catch let error as CocoaError where error.code == .fileWriteFileExists { throw ProbeError.outputExists }
            return
        }
        try failure(result)
    }

    private static func failure(_ code: Int32) throws -> Never {
        if code == EEXIST { throw ProbeError.outputExists }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
