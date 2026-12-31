// Swift 5.9 | NewExifEvidence.swift | ProbeCore | iOS 17 and macOS 14
import Foundation

/// Proves one narrowly defined edit: insert the first EXIF segment into an
/// otherwise unchanged JPEG or PNG. The original has no EXIF namespace to
/// merge. Existing TIFF graphs and competing metadata stay on the review path.
enum NewExifEvidence {
    enum Result: Equatable { case outsideScope, matched, mismatch }

    static func check(source: URL, output: URL, kind: MediaKind, patch: MetadataPatch) throws -> Result {
        guard kind == .jpeg || kind == .png, !patch.values.isEmpty else { return .outsideScope }
        let old = try StillContainerMetadata.layout(source, kind: kind)
        guard old.exif == nil, !old.competingMetadata else { return .outsideScope }
        let new = try StillContainerMetadata.layout(output, kind: kind)
        guard let exif = new.exif, !new.competingMetadata,
              new.region.offset == old.region.offset, old.region.length == 0,
              new.region.length == UInt64(exif.count + (kind == .jpeg ? 10 : 12)),
              matches(exif, patch: patch) else { return .mismatch }
        // The layout parser checks JPEG lengths and all PNG CRCs. Compare every
        // byte before and after the inserted segment, including marker padding.
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let copy = try FileHandle(forReadingFrom: output)
        defer { try? copy.close() }
        let originalLength = try input.seekToEnd()
        let copyLength = try copy.seekToEnd()
        let start = new.region.offset
        guard start <= originalLength, copyLength >= originalLength,
              copyLength - originalLength == new.region.length else { return .mismatch }
        try input.seek(toOffset: 0)
        try copy.seek(toOffset: 0)
        func equal(_ count: UInt64) throws -> Bool {
            var left = count
            while left > 0 {
                try Task.checkCancellation()
                let amount = Int(min(left, 1_048_576))
                guard let a = try input.read(upToCount: amount), a.count == amount,
                      let b = try copy.read(upToCount: amount), b == a else { return false }
                left -= UInt64(amount)
            }
            return true
        }
        guard try equal(start) else { return .mismatch }
        try copy.seek(toOffset: start + new.region.length)
        return try equal(originalLength - start) ? .matched : .mismatch
    }

    /// This registry is deliberately separate from the writing implementation.
    /// Its proof covers concrete tag, directory, type, bytes and decoded value.
    private enum Field {
        case ascii(String), unicode(String), short(String), rational(String)
        case signed(String), coordinate(String), bytes([UInt8]), pointer(Int)
    }

    private static let root: [Int: Field] = [
        0x010e: .ascii("description"), 0x010f: .ascii("make"), 0x0110: .ascii("model"),
        0x0131: .ascii("software"), 0x0132: .ascii("modifyDate"), 0x013b: .ascii("artist"),
        0x013c: .ascii("hostComputer"), 0x8298: .ascii("copyright"), 0x4746: .short("rating"),
        0x9c9b: .unicode("title"), 0x9c9c: .unicode("comments"), 0x9c9d: .unicode("author"),
        0x9c9e: .unicode("keywords"), 0x8769: .pointer(1), 0x8825: .pointer(2)
    ]
    private static let camera: [Int: Field] = [
        0x829a: .rational("exposureTime"), 0x829d: .rational("fNumber"), 0x8827: .short("iso"),
        0x9003: .ascii("dateTimeOriginal"), 0x9004: .ascii("createDate"),
        0x9010: .ascii("offsetTime"), 0x9011: .ascii("offsetTimeOriginal"),
        0x9012: .ascii("offsetTimeDigitized"), 0x9204: .signed("exposureCompensation"),
        0x9207: .short("meteringMode"), 0x9209: .short("flash"), 0x920a: .rational("focalLength"),
        0xa403: .short("whiteBalance"), 0xa405: .short("focalLength35mm"),
        0xa433: .ascii("lensMake"), 0xa434: .ascii("lensModel")
    ]
    private static let gps: [Int: Field] = [
        0: .bytes([2, 3, 0, 0]), 2: .coordinate("latitude"), 4: .coordinate("longitude"),
        6: .rational("altitude"), 17: .rational("imageDirection")
    ]

    private struct Target {
        let key: String
        let type: Int
        let count: Int
        let length: Int
        let matches: (Data) -> Bool
    }

    private static func target(_ field: Field, patch: MetadataPatch) -> Target? {
        func exact(_ key: String, _ type: Int, _ data: Data) -> Target {
            Target(key: key, type: type, count: data.count, length: data.count) { $0 == data }
        }
        switch field {
        case .ascii(let key):
            guard let text = patch.values[key]?.text, let body = text.data(using: .ascii) else { return nil }
            return exact(key, 2, body + Data([0]))
        case .unicode(let key):
            guard let text = patch.values[key]?.text, let body = text.data(using: .utf16LittleEndian) else { return nil }
            return exact(key, 1, body + Data([0, 0]))
        case .short(let key):
            guard let n = patch.values[key]?.number else { return nil }
            return Target(key: key, type: 3, count: 1, length: 2) { Double(integer($0)) == n }
        case .coordinate(let key):
            guard let n = patch.values[key]?.number else { return nil }
            return Target(key: key, type: 5, count: 3, length: 24) { payload in
                guard let d = fraction(payload.prefix(8)), let m = fraction(payload.dropFirst(8).prefix(8)),
                      let s = fraction(payload.suffix(8)), d.rounded() == d, m.rounded() == m, m < 60, s <= 60 else { return false }
                return abs(d + m / 60 + s / 3600 - abs(n)) <= 0.000001
            }
        case .signed(let key), .rational(let key):
            guard let n = patch.values[key]?.number else { return nil }
            let signed = key == "exposureCompensation"
            return Target(key: key, type: signed ? 10 : 5, count: 1, length: 8) { payload in
                guard let value = fraction(payload, signed: signed) else { return false }
                return abs(value - (key == "altitude" ? abs(n) : n)) <= max(1e-12, abs(n) * 1e-6)
            }
        case .bytes(let bytes): return exact("", 1, Data(bytes))
        case .pointer: return nil
        }
    }

    private static func integer(_ data: Data) -> Int {
        data.reversed().reduce(0) { $0 * 256 + Int($1) }
    }

    private static func fraction(_ data: Data, signed: Bool = false) -> Double? {
        let high = integer(data.prefix(4))
        let low = integer(data.suffix(4))
        guard low > 0, !signed || low <= Int(Int32.max) else { return nil }
        let numerator = signed ? Int(Int32(bitPattern: UInt32(high))) : high
        return Double(numerator) / Double(low)
    }

    /// Checks all bytes of the new classic little-endian TIFF. No thumbnails,
    /// unknown tags, aliases, dangling payloads, gaps or nonzero padding.
    static func matches(_ data: Data, patch: MetadataPatch) -> Bool {
        guard !patch.values.isEmpty, (14...65_535).contains(data.count),
              data.prefix(4).elementsEqual([0x49, 0x49, 42, 0]),
              data.dropFirst(8).prefix(6).allSatisfy({ $0 == 0 }) else { return false }
        let bytes = Data(data)
        func read(_ at: Int, _ length: Int) -> Int {
            integer(bytes[at..<(at + length)])
        }
        var required = [[Int: Target]]()
        var found = Set<String>()
        let hasGPS = !Set(patch.values.keys).isDisjoint(with: ["latitude", "longitude", "altitude", "imageDirection"])
        for fields in [root, camera, gps] {
            var targets = [Int: Target]()
            for (tag, field) in fields {
                if case .pointer = field { continue }
                if case .bytes = field, !hasGPS { continue }
                if let item = target(field, patch: patch) {
                    targets[tag] = item
                    if !item.key.isEmpty { found.insert(item.key) }
                }
            }
            required.append(targets)
        }
        guard found == Set(patch.values.keys) else { return false }
        for (tag, key) in [(1, "latitude"), (3, "longitude"), (5, "altitude"), (16, "imageDirection")] {
            guard let n = patch.values[key]?.number else { continue }
            let ref: Data
            switch tag {
            case 1: ref = Data([n < 0 ? 83 : 78, 0])
            case 3: ref = Data([n < 0 ? 87 : 69, 0])
            case 5: ref = Data([n < 0 ? 1 : 0])
            default: ref = Data([84, 0])
            }
            required[2][tag] = Target(key: key, type: tag == 5 ? 1 : 2, count: ref.count, length: ref.count) { $0 == ref }
        }
        var expectedChildren = Set<Int>()
        if !required[1].isEmpty || !cameraFields.isDisjoint(with: patch.removals) {
            expectedChildren.insert(1)
        }
        if hasGPS || !Set(patch.removals).isDisjoint(with: ["latitude", "longitude", "altitude", "imageDirection"]) {
            expectedChildren.insert(2)
        }
        var ranges = [Range<Int>]()
        var pending = [(0, read(4, 4))]
        while let (index, at) = pending.popLast() {
            guard at >= 14, at % 2 == 0, at <= bytes.count - 6 else { return false }
            let count = read(at, 2)
            let ptr = at + 2 + 12 * count
            guard ptr <= bytes.count - 4, read(ptr, 4) == 0 else { return false }
            ranges.append(at..<(ptr + 4))
            var last = -1
            for entry in stride(from: at + 2, to: ptr, by: 12) {
                let tag = read(entry, 2), type = read(entry + 2, 2), items = read(entry + 4, 4)
                guard tag > last else { return false }
                last = tag
                if index == 0, case .pointer(let child)? = root[tag] {
                    guard expectedChildren.remove(child) != nil, type == 4, items == 1 else { return false }
                    pending.append((child, read(entry + 8, 4)))
                    continue
                }
                guard let check = required[index].removeValue(forKey: tag), type == check.type,
                      items == check.count else { return false }
                let start: Int
                if check.length <= 4 {
                    start = entry + 8
                    guard bytes[(start + check.length)..<(start + 4)].allSatisfy({ $0 == 0 }) else { return false }
                } else {
                    start = read(entry + 8, 4)
                    guard start >= 14, start % 2 == 0, start <= bytes.count - check.length else { return false }
                    ranges.append(start..<(start + check.length))
                }
                guard check.matches(bytes[start..<(start + check.length)]) else { return false }
            }
        }
        guard expectedChildren.isEmpty, required.allSatisfy({ $0.isEmpty }) else { return false }
        var position = 14
        for region in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if position % 2 == 1 {
                guard position < bytes.count, bytes[position] == 0 else { return false }
                position += 1
            }
            guard position == region.lowerBound else { return false }
            position = region.upperBound
        }
        return position == bytes.count
    }

    private static let cameraFields = Set(camera.values.compactMap { field -> String? in
        switch field {
        case .ascii(let key), .unicode(let key), .short(let key), .rational(let key),
             .signed(let key), .coordinate(let key): return key
        case .bytes, .pointer: return nil
        }
    })
}
