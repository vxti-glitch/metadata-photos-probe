// Swift 5.9 · ExtendedImageEvidence.swift · iOS 17 / macOS 14 · IFD0 readback
import Foundation

/// ImageIO omits several public TIFF extensions. Read these entries directly
/// from the active IFD0 without the writer's TIFF parser, map, or string decoder.
/// This verifies individual requested tags, never the absence of other stores.
enum ExtendedImageEvidence {
    private static let tags: [UInt32: String] = [
        0x013c: "hostComputer", 0x4746: "rating", 0x9c9b: "title",
        0x9c9c: "comments", 0x9c9d: "author", 0x9c9e: "keywords"
    ]
    static let fields = Set(tags.values)
    private static var failure: ProbeError {
        .readbackFailed("Cannot verify the requested TIFF entry")
    }

    static func check(_ url: URL, kind: MediaKind, patch: MetadataPatch) throws -> [IntegrityCheck] {
        guard !patch.targetedKeys.isDisjoint(with: fields) else { return [] }
        let payload: Data?
        if kind == .heic { payload = try HEICMetadataWriter.exif(url) }
        else { payload = try StillContainerMetadata.layout(url, kind: kind).exif }
        return try check(payload, patch: patch)
    }

    static func check(_ payload: Data?, patch: MetadataPatch) throws -> [IntegrityCheck] {
        let requested = patch.targetedKeys.intersection(fields)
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
            for index in 0..<entries {
                let start = base + 2 + index * 12
                guard let key = tags[try integer(start, 2)], requested.contains(key) else { continue }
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
        }
        return requested.sorted().map { key in
            let valid = matches[key] ?? patch.removals.contains(key)
            return IntegrityCheck(name: "TIFF target \(key)", status: valid ? .passed : .failed,
                                  detail: valid ? "Verified the active TIFF entry independently." : "The TIFF entry differs from the request.")
        }
    }
}
