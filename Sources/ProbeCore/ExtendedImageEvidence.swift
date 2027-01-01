// Swift 5.9 · ExtendedImageEvidence.swift · iOS 17 / macOS 14 · IFD0 and GPS readback
import Foundation

/// ImageIO omits several public TIFF extensions. Read these entries directly
/// from the active directories without the writer's parser, map, or string decoder.
/// This verifies individual requested tags, never the absence of other stores.
enum ExtendedImageEvidence {
    private static let tags: [UInt32: String] = [
        0x013c: "hostComputer", 0x4746: "rating", 0x9c9b: "title",
        0x9c9c: "comments", 0x9c9d: "author", 0x9c9e: "keywords"
    ]
    static let fields = Set(tags.values)
    // The reference and the number are distinct entries. The decimal value
    // alone loses the compass basis and the hemisphere of zero coordinates.
    private static let references: [UInt32: String] = [
        1: "latitude", 3: "longitude", 5: "altitude", 16: "imageDirection"
    ]
    private static let locations = Set(references.values)
    private static var failure: ProbeError {
        .readbackFailed("Cannot verify the requested TIFF entry")
    }

    static func check(_ url: URL, kind: MediaKind, patch: MetadataPatch) throws -> [IntegrityCheck] {
        guard !patch.targetedKeys.isDisjoint(with: fields.union(locations)) else { return [] }
        let payload: Data?
        if kind == .heic { payload = try HEICMetadataWriter.exif(url) }
        else { payload = try StillContainerMetadata.layout(url, kind: kind).exif }
        return try check(payload, patch: patch)
    }

    static func check(_ payload: Data?, patch: MetadataPatch) throws -> [IntegrityCheck] {
        let requested = patch.targetedKeys.intersection(fields.union(locations))
        let requiresGPS = !requested.isDisjoint(with: locations)
        var matches = [String: Bool]()
        if let bytes = payload {
            let little = bytes.starts(with: [0x49, 0x49, 42, 0])
            guard little || bytes.starts(with: [0x4d, 0x4d, 0, 42]) else { throw failure }
            func integer(_ position: Int, _ width: Int) throws -> UInt32 {
                guard position >= 0, position <= bytes.count - width else { throw failure }
                var result: UInt32 = 0
                for index in 0..<width {
                    let delta = little ? width - 1 - index : index
                    result = (result << 8) | UInt32(bytes[bytes.startIndex + position + delta])
                }
                return result
            }
            let base = Int(try integer(4, 4))
            guard base >= 8 else { throw failure }
            let entries = Int(try integer(base, 2))
            guard base + 6 + 12 * entries <= bytes.count else { throw failure }
            var gps: Int?
            for index in 0..<entries {
                let start = base + 2 + index * 12
                let tag = try integer(start, 2)
                if tag == 0x8825, requiresGPS {
                    guard gps == nil, try integer(start + 2, 2) == 4,
                          try integer(start + 4, 4) == 1 else { throw failure }
                    gps = Int(try integer(start + 8, 4))
                    continue
                }
                guard let key = tags[tag], requested.contains(key) else { continue }
                guard matches[key] == nil else { throw failure }
                matches[key] = false
                guard let expected = patch.values[key] else { continue }
                let type = try integer(start + 2, 2)
                let count = Int(try integer(start + 4, 4))
                if key == "rating" {
                    guard type == 3, count == 1 else { throw failure }
                    matches[key] = Double(try integer(start + 8, 2)) == expected.number
                    continue
                }
                let ascii = key == "hostComputer"
                guard type == (ascii ? 2 : 1), count > 0, count <= 2050 else { throw failure }
                let offset = count <= 4 ? start + 8 : Int(try integer(start + 8, 4))
                guard offset >= 8, offset <= bytes.count - count else { throw failure }
                let location = bytes.startIndex + offset
                let raw = bytes[location..<(location + count)]
                guard let value = expected.text.data(using: ascii ? .ascii : .utf16LittleEndian,
                                                     allowLossyConversion: false) else { throw failure }
                let suffix = Data(repeating: 0, count: ascii ? 1 : 2)
                matches[key] = raw.elementsEqual(value + suffix)
            }
            if let gps {
                let count = Int(try integer(gps, 2))
                // Some writers end the child directory immediately after the
                // entries. Never treat that adjacent payload as an IFD link.
                guard gps >= 8, gps + 2 + count * 12 <= bytes.count else { throw failure }
                var offsets = [UInt32: Int]()
                for i in 0..<count {
                    let start = gps + 2 + i * 12
                    let tag = try integer(start, 2)
                    guard offsets.updateValue(start, forKey: tag) == nil else { throw failure }
                }
                for (refTag, key) in references where requested.contains(key) {
                    let ref = offsets[refTag]
                    let value = offsets[refTag + 1]
                    guard let n = patch.values[key]?.number else {
                        matches[key] = ref == nil && value == nil
                        continue
                    }
                    matches[key] = false
                    guard let ref, let value else { continue }
                    let expected: UInt32
                    switch refTag {
                    case 1: expected = n < 0 ? 83 : 78  // S or N
                    case 3: expected = n < 0 ? 87 : 69  // W or E
                    case 5: expected = n < 0 ? 1 : 0
                    default: expected = 84              // true north
                    }
                    // AltitudeRef is one BYTE. The other references are a
                    // letter followed by NUL, stored as two ASCII characters.
                    let size: UInt32 = refTag == 5 ? 1 : 2
                    let parts = refTag == 1 || refTag == 3 ? 3 : 1
                    let terminator = try integer(ref + 9, 1)
                    guard try integer(ref + 2, 2) == size, try integer(ref + 4, 4) == size,
                          try integer(ref + 8, 1) == expected, size == 1 || terminator == 0,
                          try integer(value + 2, 2) == 5,
                          try integer(value + 4, 4) == UInt32(parts) else { continue }
                    let start = Int(try integer(value + 8, 4))
                    guard start >= 8, start <= bytes.count - parts * 8 else { throw failure }
                    var result = 0.0
                    for i in 0..<parts {
                        let numerator = try integer(start + i * 8, 4)
                        let denominator = try integer(start + i * 8 + 4, 4)
                        guard denominator > 0 else { throw failure }
                        let component = Double(numerator) / Double(denominator)
                        guard i == 0 || component < 60 else { throw failure }
                        result += component / (i == 0 ? 1 : i == 1 ? 60 : 3600)
                    }
                    matches[key] = abs(result - abs(n)) <= MetadataPatch.numericTolerance(for: key, value: n)
                }
            }
        }
        return requested.sorted().map { key in
            let valid = matches[key] ?? patch.removals.contains(key)
            return IntegrityCheck(name: "TIFF target \(key)", status: valid ? .passed : .failed,
                                  detail: valid ? "Verified the active TIFF entry independently." : "The TIFF entry differs from the request.")
        }
    }
}
