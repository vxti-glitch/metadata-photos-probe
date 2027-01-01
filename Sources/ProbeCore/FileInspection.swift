import Foundation
import CryptoKit
import Darwin

public enum WholeFileDigest {
    public static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Small buffered sequential reader. File size never determines allocation size.
final class BufferedFile {
    private let handle: FileHandle
    private var buffer = Data()
    private var index = 0
    init(_ url: URL) throws { handle = try FileHandle(forReadingFrom: url) }
    deinit { try? handle.close() }

    private func available() throws -> Bool {
        if index == buffer.endIndex {
            try Task.checkCancellation()
            buffer = try handle.read(upToCount: 65_536) ?? Data()
            index = buffer.startIndex
        }
        return !buffer.isEmpty
    }

    func byte() throws -> UInt8? {
        guard try available() else { return nil }
        let value = buffer[index]
        index += 1
        return value
    }
    func requiredByte() throws -> UInt8 {
        guard let value = try byte() else { throw ProbeError.malformed("Unexpected end of file") }
        return value
    }
    func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= 65_535 else { throw ProbeError.malformed("Invalid segment length") }
        var result = Data(); result.reserveCapacity(count)
        while result.count < count {
            guard try available() else { throw ProbeError.malformed("Unexpected end of file") }
            let end = min(buffer.endIndex, index + count - result.count)
            result.append(contentsOf: buffer[index..<end])
            index = end
        }
        return result
    }

    // Hash contiguous compressed bytes in place. FF00 is escaped data and
    // FFD0...FFD7 are restart codes, both part of the original scan. Stop
    // before a real marker, fill run or split pair and inspect it below.
    func readScan() throws -> (marker: UInt8, digest: SHA256.Digest) {
        var digest = SHA256()
        while try available() {
            let start = index - buffer.startIndex
            let boundary = buffer.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
                guard let base = bytes.baseAddress else { return bytes.count }
                var cursor = start
                while cursor < bytes.count {
                    guard let hit = memchr(base.advanced(by: cursor), 0xff, bytes.count - cursor) else {
                        return bytes.count
                    }
                    let marker = base.distance(to: UnsafeRawPointer(hit))
                    guard marker + 1 < bytes.count else { return marker }
                    let code = bytes[marker + 1]
                    if code != 0 && !(0xd0...0xd7).contains(code) { return marker }
                    cursor = marker + 2
                }
                return bytes.count
            }
            if boundary > start {
                let end = buffer.startIndex + boundary
                digest.update(data: buffer[index..<end])
                index = end
            }
            if index == buffer.endIndex { continue }

            // Resolve split markers without allocating for an arbitrarily
            // long fill run. A marker's padding is not part of the scan.
            index += 1
            var prefixes = 1
            var code = try requiredByte()
            while code == 0xff {
                prefixes += 1
                code = try requiredByte()
            }
            if code != 0 && !(0xd0...0xd7).contains(code) {
                return (code, digest.finalize())
            }
            while prefixes > 0 {
                try Task.checkCancellation()
                let size = min(prefixes, 65_536)
                digest.update(data: Data(repeating: 0xff, count: size))
                prefixes -= size
            }
            digest.update(data: Data([code]))
        }
        throw ProbeError.malformed("Unexpected end of file")
    }
}

struct JPEGInventory: Equatable {
    let signatures: [String]
    let codingSignatures: [String]
    let applicationSignatures: [String]
    let scanCount: Int
    let limitations: [String]

    private let alternateCaption: Bool
    var canResolveCaption: Bool { !alternateCaption && limitations.isEmpty }

    static func read(_ url: URL, compareXMP: Bool = true) throws -> JPEGInventory {
        let reader = try BufferedFile(url)
        guard try reader.requiredByte() == 0xff, try reader.requiredByte() == 0xd8 else { throw ProbeError.malformed("Missing JPEG SOI") }
        var signatures = [String](), codingSignatures = [String](), applicationSignatures = [String](), limitations = [String](), scanCount = 0
        var alternateCaption = false
        var pending: UInt8?
        var ended = false
        func signature(_ marker: UInt8, _ payload: Data) -> String {
            "\(marker):" + SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        }
        while !ended {
            let marker: UInt8
            if let stored = pending { marker = stored; pending = nil }
            else {
                guard try reader.requiredByte() == 0xff else { throw ProbeError.malformed("Missing JPEG marker") }
                var next = try reader.requiredByte()
                while next == 0xff { next = try reader.requiredByte() }
                marker = next
            }
            if marker == 0xd9 { ended = true; continue }
            guard marker != 0x00, marker != 0xd8, !(0xd0...0xd7).contains(marker), marker != 0x01 else {
                throw ProbeError.malformed("Unexpected standalone JPEG marker")
            }
            let length = Int(try reader.requiredByte()) << 8 | Int(try reader.requiredByte())
            guard length >= 2 else { throw ProbeError.malformed("JPEG segment length below two") }
            let payload = try reader.bytes(length - 2)
            let isEXIF = marker == 0xe1 && payload.starts(with: Data("Exif\0\0".utf8))
            // Only the legacy ImageIO camera merge may rewrite standard XMP.
            // The typed JPEG writer exclusively changes the EXIF block.
            let isEditedMetadata = isEXIF || (!compareXMP && marker == 0xe1 &&
                payload.starts(with: Data("http://ns.adobe.com/xap/1.0/\0".utf8)))
            if marker == 0xed || (marker == 0xe1 && !isEXIF) { alternateCaption = true }
            if marker == 0xfe {
                // FFmpeg writes a build identifier to COM. Any actual comment
                // keeps both caption sources ambiguous. Hash every COM below.
                let text = payload.count <= 32 ? String(data: payload, encoding: .ascii) : nil
                if text?.range(of: #"\ALavc[0-9]+\.[0-9]+\.[0-9]+\x00?\z"#,
                               options: .regularExpression) == nil { alternateCaption = true }
            }
            if !isEditedMetadata {
                let fingerprint = signature(marker, payload)
                signatures.append(fingerprint)
                if (0xe0...0xef).contains(marker) || marker == 0xfe { applicationSignatures.append(fingerprint) }
                else { codingSignatures.append(fingerprint) }
            }
            // Leading-marker editing stops at SOS. Refuse edits if a later
            // APP1 or APP13 could contain a second, untouched copy.
            if scanCount > 0 && (marker == 0xe1 || marker == 0xed) {
                limitations.append("JPEG metadata after a scan needs a full multi-scan metadata rewrite.")
            }
            if marker == 0xe2 && payload.starts(with: Data("MPF\0".utf8)) {
                limitations.append("JPEG MPF/auxiliary images require additional item and offset verification.")
            }
            if marker == 0xeb { limitations.append("JPEG APP11/JUMBF is not qualified by this probe.") }
            if marker == 0xda {
                scanCount += 1
                let scan = try reader.readScan()
                pending = scan.marker
                let fingerprint = "scan:" + scan.digest.map { String(format: "%02x", $0) }.joined()
                signatures.append(fingerprint); codingSignatures.append(fingerprint)
            }
        }
        guard scanCount > 0 else { throw ProbeError.malformed("JPEG has no scan") }
        if try reader.byte() != nil { limitations.append("JPEG has trailing data; additional resources are not qualified.") }
        return JPEGInventory(signatures: signatures, codingSignatures: codingSignatures, applicationSignatures: applicationSignatures, scanCount: scanCount, limitations: limitations, alternateCaption: alternateCaption)
    }
}

struct BoxInventory {
    let types: [String]
    let payloadHashes: [String]
    let payloadRanges: [Range<UInt64>]
    /// Top-level ISO BMFF inventory, intentionally not a full HEIF graph verifier.
    static func read(_ url: URL, hashMediaPayload: Bool = true) throws -> BoxInventory {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let end = try handle.seekToEnd(); try handle.seek(toOffset: 0)
        var offset: UInt64 = 0, types = [String](), hashes = [String]()
        var ranges = [Range<UInt64>]()
        func exact(_ count: Int) throws -> Data {
            guard let data = try handle.read(upToCount: count), data.count == count else { throw ProbeError.malformed("Truncated ISO media box") }
            return data
        }
        func integer(_ bytes: Data) -> UInt64 { bytes.reduce(0) { ($0 << 8) | UInt64($1) } }
        while offset < end {
            try Task.checkCancellation()
            guard end - offset >= 8 else { throw ProbeError.malformed("Truncated box header") }
            let header = try exact(8)
            var size = integer(header.prefix(4)); var headerSize: UInt64 = 8
            let type = String(decoding: header.suffix(4), as: UTF8.self)
            if size == 1 { size = integer(try exact(8)); headerSize = 16 }
            if size == 0 { size = end - offset }
            guard size >= headerSize, size <= end - offset else { throw ProbeError.malformed("Box exceeds file bounds") }
            types.append(type)
            ranges.append((offset + headerSize)..<(offset + size))
            guard types.count <= 10_000 else { throw ProbeError.malformed("Too many top-level boxes") }
            if type == "mdat", hashMediaPayload {
                var digest = SHA256(), remaining = size - headerSize
                while remaining > 0 {
                    try Task.checkCancellation()
                    let data = try exact(Int(min(remaining, 1_048_576)))
                    digest.update(data: data); remaining -= UInt64(data.count)
                }
                hashes.append(digest.finalize().map { String(format: "%02x", $0) }.joined())
            }
            offset += size; try handle.seek(toOffset: offset)
        }
        guard !types.isEmpty else { throw ProbeError.malformed("Empty ISO media container") }
        return BoxInventory(types: types, payloadHashes: hashes, payloadRanges: ranges)
    }
}
