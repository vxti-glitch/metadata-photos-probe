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
    let dates: [String: [UInt64]]

    static func checks(source: URL, copy: URL, patch: MetadataPatch) throws -> [IntegrityCheck] {
        // Movie-level edits can retire competing records inside mdia/meta.
        // Apply that expectation to the source alone. A missing removal,
        // added field, or change to another item must still fail comparison.
        let fields = Set(patch.removals).union(patch.targetedKeys.intersection(
            Set(VideoMetadataFields.trackKeys.keys).union(["make", "model"])))
        var retired = Set(fields.compactMap { VideoMetadataFields.keys[$0] ?? VideoMetadataFields.trackKeys[$0] })
        if fields.contains("fNumber") { retired.insert(VideoMetadataFields.legacyIris) }
        if !patch.targetedKeys.isDisjoint(with: VideoMetadataFields.gpsKeys) {
            retired.insert(VideoMetadataFields.locationKey)
        }
        let before = try read(source, retiring: retired)
        let after = try read(copy)
        let intact = before.dataRanges == after.dataRanges && before.dataHashes == after.dataHashes
        var result = [
            IntegrityCheck(name: "movie media bytes", status: intact ? .passed : .failed,
                           detail: "Compare every media payload, including bytes outside exposed samples, at its original position."),
            IntegrityCheck(name: "movie playback tables", status: before.presentation == after.presentation ? .passed : .failed,
                           detail: "Compare format, track order, edit lists, transforms, sample descriptions and timing tables separately from date metadata.")
        ]
        // Preserve order and zero values. The public inspection dictionary
        // collapses repeated dates and omits zero, so it cannot detect a
        // missing stamp or a swap between two tracks by itself.
        let selected = patch.targetedKeys
        var requestedMatch = true
        for key in Set(before.dates.keys).union(after.dates.keys).sorted() {
            var names = [key]
            if key == "movieCreateDate" { names.append("createDate") }
            if key == "movieModifyDate" { names.append("modifyDate") }
            let fields = names.filter { selected.contains($0) }
            if fields.isEmpty {
                if before.dates[key] != after.dates[key] {
                    result.append(IntegrityCheck(name: "retained metadata field " + key, status: .failed,
                        detail: "An unselected movie header date changed."))
                }
                continue
            }
            for field in fields {
                let expected: UInt64
                if let value = patch.values[field] {
                    let seconds = try MetadataPatch.date(value.text).timeIntervalSince1970 + 2_082_844_800
                    guard seconds >= 1, seconds < Double(UInt64.max) else {
                        requestedMatch = false
                        continue
                    }
                    expected = UInt64(seconds.rounded(.down))
                } else {
                    expected = 0
                }
                guard let output = after.dates[key], !output.isEmpty,
                      output.count == before.dates[key]?.count, output.allSatisfy({ $0 == expected }) else {
                    requestedMatch = false
                    continue
                }
            }
        }
        if !selected.isDisjoint(with: VideoMetadataFields.dateKeys) {
            result.append(IntegrityCheck(name: "requested movie dates", status: requestedMatch ? .passed : .failed,
                detail: "Check the requested date or removal in every applicable movie, track and media header."))
        }
        return result
    }

    private static func read(_ file: URL, retiring: Set<String> = []) throws -> Self {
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
        var proof = Presentation(retiring: retiring)
        let brands = try body("ftyp")
        proof.add(brands)
        let movie = try body("moov")
        try proof.visit(movie, bounds: 0..<movie.count, scope: .movie)
        guard proof.trackCount > 0 else { throw ProbeError.malformed("No track in playback inventory") }
        return Self(dataRanges: dataRanges, dataHashes: inventory.payloadHashes,
                    presentation: Data(proof.digest.finalize()), dates: proof.dates)
    }

    /// Walk only the three levels containing editable headers. Hash each minf
    /// verbatim, including every codec extension, color box and sample table.
    /// Bound accumulated work, index into one header buffer and use unambiguous
    /// framing so changing a parent or a track boundary changes the proof.
    private struct Presentation {
        enum Scope: UInt8 { case movie, track, media }
        let retiring: Set<String>
        var dates: [String: [UInt64]] = [:]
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
                case (.media, "meta") where !retiring.isEmpty:
                    let reader = RemovalEvidence(MetadataPatch())
                    let expected: Data?
                    do {
                        expected = try reader.expectedMediaBox(bytes, body: range, retiring: retiring)
                    } catch ProbeError.unsupported {
                        // If no independent interpretation is available,
                        // require the entire original box byte-for-byte.
                        expected = nil
                    }
                    add(expected ?? bytes[cursor..<end])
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
            let prefix: String
            switch scope {
            case .movie: prefix = "movie"
            case .track: prefix = "track"
            case .media: prefix = "media"
            }
            guard let version = input.first, version <= 1 else { throw ProbeError.malformed("Unsupported playback date version") }
            let width = version == 1 ? 8 : 4
            guard input.count >= 4 + width * 2 else { throw ProbeError.malformed("Truncated playback dates") }
            for (index, suffix) in ["CreateDate", "ModifyDate"].enumerated() {
                let start = 4 + width * index
                let stamp = input[start..<start + width].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                dates[prefix + suffix, default: []].append(stamp)
            }
            var header = input
            header.resetBytes(in: 4..<4 + 2 * width)
            add(header)
        }
    }
}
