// Swift 5.9 · MoviePlaybackEvidence.swift · iOS 17 and macOS 14 · ProbeCore
import CryptoKit
import Foundation

/// Extra invariants of this editor's in-place-offset movie layout. These checks
/// never replace AVAssetReader, target readback or the incomplete status.
/// https://developer.apple.com/documentation/quicktime-file-format/track_atom
struct MoviePlaybackEvidence: Equatable {
    let dataRanges: [Range<UInt64>]
    let dataHashes: [String]
    let presentation: Data

    static func checks(source: URL, copy: URL, targets: Set<String>) throws -> [IntegrityCheck] {
        let before = try read(source, targets: targets)
        let after = try read(copy, targets: targets)
        let intact = before.dataRanges == after.dataRanges && before.dataHashes == after.dataHashes
        return [
            IntegrityCheck(name: "movie media bytes", status: intact ? .passed : .failed,
                           detail: "Compare every media payload, including bytes outside exposed samples, at its original position."),
            IntegrityCheck(name: "movie playback tables", status: before.presentation == after.presentation ? .passed : .failed,
                           detail: "Compare format, track order, edit lists, transforms, sample descriptions and timing tables outside the chosen date fields.")
        ]
    }

    private static func read(_ file: URL, targets: Set<String>) throws -> Self {
        let inventory = try BoxInventory.read(file)
        let boxes = Array(zip(inventory.types, inventory.payloadRanges))
        let dataRanges = boxes.filter { $0.0 == "mdat" }.map { $0.1 }
        guard !dataRanges.isEmpty, dataRanges.count == inventory.payloadHashes.count,
              boxes.allSatisfy({ ["ftyp", "moov", "mdat", "free", "skip", "wide"].contains($0.0) }) else {
            throw ProbeError.malformed("Unexpected movie layout during playback comparison")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        func body(_ type: String) throws -> Data {
            try Task.checkCancellation()
            let candidates = boxes.filter { $0.0 == type }
            guard candidates.count == 1, let bounds = candidates.first?.1,
                  bounds.upperBound - bounds.lowerBound <= 16 * 1024 * 1024 else {
                throw ProbeError.malformed("Expected one bounded \(type) box")
            }
            try handle.seek(toOffset: bounds.lowerBound)
            let size = Int(bounds.upperBound - bounds.lowerBound)
            guard size > 0, let bytes = try handle.read(upToCount: size), bytes.count == size else {
                throw ProbeError.malformed("Incomplete \(type) readback")
            }
            return bytes
        }
        var proof = Presentation(targets: targets)
        let brands = try body("ftyp")
        proof.add(brands)
        let movie = try body("moov")
        try proof.visit(movie, bounds: 0..<movie.count, scope: .movie)
        guard proof.trackCount > 0 else { throw ProbeError.malformed("No track in playback inventory") }
        return Self(dataRanges: dataRanges, dataHashes: inventory.payloadHashes, presentation: Data(proof.digest.finalize()))
    }

    /// Walk only the three levels containing editable headers. Hash each minf
    /// verbatim, including every codec extension, color box and sample table.
    /// Bound accumulated work, index into one header buffer and use unambiguous
    /// framing so changing a parent or a track boundary changes the proof.
    private struct Presentation {
        enum Scope: UInt8 { case movie, track, media }
        let targets: Set<String>
        var digest = SHA256()
        var count = 0
        var trackCount = 0

        mutating func add(_ bytes: Data) {
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { digest.update(bufferPointer: $0) }
            digest.update(data: bytes)
        }

        mutating func visit(_ bytes: Data, bounds: Range<Int>, scope: Scope) throws {
            add(Data([0xf0, scope.rawValue]))
            var cursor = bounds.lowerBound
            var headers = 0
            var requiredChildren = 0
            while cursor < bounds.upperBound {
                try Task.checkCancellation()
                count += 1
                let left = bounds.upperBound - cursor
                guard count <= 300_000, left >= 8 else { throw ProbeError.malformed("Invalid playback box count or header") }
                let small = bytes[cursor..<cursor + 4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                let width = small == 1 ? 16 : 8
                guard left >= width else { throw ProbeError.malformed("Short playback box header") }
                let size = small == 1 ? bytes[cursor + 8..<cursor + 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } : small
                guard size >= UInt64(width), size <= UInt64(left) else {
                    throw ProbeError.malformed("Playback box exceeds parent")
                }
                let type = String(decoding: bytes[cursor + 4..<cursor + 8], as: UTF8.self)
                let end = cursor + Int(size)
                let range = cursor + width..<end
                switch (scope, type) {
                case (.movie, "trak"):
                    trackCount += 1
                    try visit(bytes, bounds: range, scope: .track)
                case (.track, "mdia"):
                    requiredChildren += 1
                    try visit(bytes, bounds: range, scope: .media)
                case (.movie, "mvhd"), (.track, "tkhd"), (.media, "mdhd"):
                    headers += 1
                    add(Data(type.utf8))
                    try addHeader(bytes.subdata(in: range), scope: scope)
                case (_, "udta"), (.movie, "meta"), (.track, "meta"):
                    // Editable metadata is compared by the field-specific readers.
                    break
                default:
                    if scope == .media && type == "minf" { requiredChildren += 1 }
                    add(bytes[cursor..<end])
                }
                cursor = end
            }
            guard headers == 1, scope == .movie || requiredChildren == 1 else {
                throw ProbeError.malformed("Missing or ambiguous playback header")
            }
            add(Data([0xf1, scope.rawValue]))
        }

        private mutating func addHeader(_ input: Data, scope: Scope) throws {
            let create: Bool
            let modify: Bool
            switch scope {
            case .movie:
                create = targets.contains("movieCreateDate") || targets.contains("createDate")
                modify = targets.contains("movieModifyDate") || targets.contains("modifyDate")
            case .track:
                create = targets.contains("trackCreateDate")
                modify = targets.contains("trackModifyDate")
            case .media:
                create = targets.contains("mediaCreateDate")
                modify = targets.contains("mediaModifyDate")
            }
            guard create || modify else { add(input); return }
            guard let version = input.first, version <= 1 else { throw ProbeError.malformed("Unsupported playback date version") }
            let width = version == 1 ? 8 : 4
            guard input.count >= 4 + width * 2 else { throw ProbeError.malformed("Truncated playback dates") }
            var header = input
            if create { header.resetBytes(in: 4..<4 + width) }
            if modify { header.resetBytes(in: 4 + width..<4 + 2 * width) }
            add(header)
        }
    }
}
