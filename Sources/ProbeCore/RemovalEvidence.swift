// Swift 5.9 · RemovalEvidence.swift · iOS 17 / macOS 14 · independent selective movie readback
import Foundation

/// Read a movie payload without modifying it. Resolve each key index against the
/// table in its own container, including non-UTF8 and repeated data items.
/// Never search compressed frames, free space or chapter text for tag strings.
struct RemovalEvidence {
    private let requested: Set<String>
    private let keys: Set<String>
    private let gps: Bool
    private let points: [String: Double]
    static func needsProof(_ patch: MetadataPatch) -> Bool {
        !patch.removals.isEmpty || !VideoMetadataFields.gpsKeys.isDisjoint(with: patch.values.keys)
    }

    private let location: ((String) throws -> Void)?

    init(_ patch: MetadataPatch, location: ((String) throws -> Void)? = nil) {
        self.location = location
        points = patch.values.filter { VideoMetadataFields.gpsKeys.contains($0.key) }.compactMapValues { $0.number }
        let removed = Set(patch.removals)
        requested = removed
        gps = removed.contains("latitude") || removed.contains("longitude")
        keys = Set(removed.compactMap { VideoMetadataFields.keys[$0] ?? VideoMetadataFields.trackKeys[$0] })
            .union(removed.contains("fNumber") ? [VideoMetadataFields.legacyIris] : [])
    }

    /// The ordinary inspector flattens aliases. Before merging a partial edit,
    /// visit every tuple and require agreement on each unedited component.
    static func existingLocation(in movie: Data, for patch: MetadataPatch) throws -> [String: String] {
        let edits = patch.targetedKeys.intersection(VideoMetadataFields.gpsKeys)
        let keep = VideoMetadataFields.gpsKeys.subtracting(edits)
        guard !edits.isEmpty, !keep.isEmpty else { return [:] }
        var source: String?
        var first: [String: String]?
        let reader = RemovalEvidence(MetadataPatch()) { raw in
            guard let fields = VideoMetadataFields.components(raw) else { throw opaque }
            if let first {
                // Compare decimals exactly, without rounding through Double.
                for key in keep where normalized(first[key]) != normalized(fields[key]) {
                    throw opaque
                }
            } else {
                source = raw
                first = fields
            }
        }
        do {
            try reader.verify(movie)
        } catch ProbeError.unsupported(let detail) {
            if detail == Self.supplemental { throw ProbeError.unsupported(detail) }
            throw opaque
        }
        guard let source, var result = first else { return [:] }
        result[VideoMetadataFields.locationKey] = source
        return result
    }

    private static var opaque: ProbeError {
        .unsupported("Legacy movie location is opaque; explicitly set or remove latitude, longitude, and altitude together")
    }

    private static func normalized(_ text: String?) -> String? {
        guard var value = text, value.contains(".") else { return text }
        while value.last == "0" { value.removeLast() }
        if value.last == "." { value.removeLast() }
        return value
    }

    private static let legacy: [String: String] = [
        "©mak": "make", "©mod": "model", "©swr": "software", "©nam": "title", "titl": "title",
        "©cpy": "copyright", "©cpr": "copyright", "cprt": "copyright",
        "©ART": "artist", "perf": "artist", "auth": "author", "©aut": "author",
        "©des": "description", "©cmt": "comments", "dscp": "description",
        "desc": "description", "ldes": "description", "©day": "dateTimeOriginal",
        "kywd": "keywords", "keyw": "keywords"
    ]

    private var failed: ProbeError { .readbackFailed("A selected field remains in another movie metadata record") }
    static let supplemental = "Supplemental movie location records cannot be checked"
    private var inconsistent: ProbeError { .readbackFailed("Movie location records disagree with the requested edit") }
    private var invalid: ProbeError { .unsupported("Selected removal cannot be verified in this movie layout") }

    func verify(_ bytes: Data) throws {
        guard location != nil || !requested.isEmpty || !points.isEmpty else { return }
        guard bytes.count <= 16 * 1024 * 1024 else { throw invalid }
        // A set and a removal both need independent evidence. Flattened
        // readback can choose the updated tuple while hiding stale copies.
        if !points.isEmpty {
            var found: [String: String]?
            let reader = RemovalEvidence(MetadataPatch(removals: Array(requested))) { [self] raw in
                guard let parts = VideoMetadataFields.components(raw) else { throw invalid }
                if let first = found {
                    guard parts == first else { throw inconsistent }
                } else {
                    for (axis, value) in points {
                        guard let field = parts[axis], let number = Double(field),
                              abs(value - number) <= 0.000001 else { throw inconsistent }
                    }
                    found = parts
                }
            }
            try reader.scan(bytes, area: bytes.startIndex..<bytes.endIndex, parent: "moov")
            guard found != nil else { throw inconsistent }
            return
        }
        try scan(bytes, area: bytes.startIndex..<bytes.endIndex, parent: "moov")
    }

    private func scan(_ bytes: Data, area: Range<Int>, parent: String) throws {
        try eachBox(bytes, area) { id, body in
            let tag = text(id)
            switch (parent, tag) {
            case ("moov", "trak"), ("trak", "mdia"), ("moov", "udta"), ("trak", "udta"), ("mdia", "udta"):
                try scan(bytes, area: body, parent: tag)
            case (_, "meta"):
                try metadata(bytes, body)
            case ("udta", _):
                try validateLegacy(tag, bytes, body, counted: true)
            case ("moov", "mvhd"):
                try checkDates(bytes, body, created: ["movieCreateDate", "createDate"], modified: ["movieModifyDate", "modifyDate"])
            case ("trak", "tkhd"):
                try checkDates(bytes, body, created: ["trackCreateDate"], modified: ["trackModifyDate"])
            case ("mdia", "mdhd"):
                try checkDates(bytes, body, created: ["mediaCreateDate"], modified: ["mediaModifyDate"])
            default: break
            }
        }
    }

    private func validateLegacy(_ tag: String, _ bytes: Data, _ body: Range<Int>, counted: Bool) throws {
        if let field = Self.legacy[tag], requested.contains(field) { throw failed }
        if tag == "XMP_" || tag == "ID32" || tag == "ILST" {
            if location != nil || gps || requested.contains("altitude") { throw ProbeError.unsupported(Self.supplemental) }
            throw invalid
        }
        guard tag == "©xyz" || tag == "loci" else { return }
        if !counted, gps || requested.contains("altitude") || location != nil {
            throw ProbeError.unsupported(Self.supplemental)
        }
        if gps { throw failed }
        guard requested.contains("altitude") || location != nil else { return }
        // A QuickTime user-data string has a UInt16 length and language.
        // An item-list entry or ISO loci record has a different layout.
        guard counted, tag == "©xyz", body.count > 4, body.count <= 1028,
              Int(word(bytes, body.lowerBound) >> 16) == body.count - 4 else { throw invalid }
        try inspectPoint(bytes, body.lowerBound + 4..<body.upperBound)
    }

    private func checkDates(_ bytes: Data, _ area: Range<Int>, created: Set<String>, modified: Set<String>) throws {
        let needCreate = !requested.isDisjoint(with: created)
        let needModify = !requested.isDisjoint(with: modified)
        guard needCreate || needModify else { return }
        guard !area.isEmpty, bytes[area.lowerBound] <= 1 else { throw invalid }
        let width = bytes[area.lowerBound] == 1 ? 8 : 4
        guard area.count >= 4 + width * 2 else { throw invalid }
        let start = area.lowerBound + 4
        for (offset, selected) in [(start, needCreate), (start + width, needModify)] where selected {
            guard bytes[offset..<(offset + width)].allSatisfy({ $0 == 0 }) else { throw failed }
        }
    }

    /// In a direct mdia/meta box only selected values may disappear. Build
    /// the expected bytes from the source with the independent reader. Keep
    /// the full key table, flags, namespaces, ordering and every other record.
    func expectedMediaBox(_ bytes: Data, body: Range<Int>, retiring: Set<String>) throws -> Data? {
        guard !retiring.isEmpty else { return nil }
        let layout = try metadataLayout(bytes, body)
        guard layout.handler == "mdta", let names = layout.names else { return nil }
        guard layout.items.count == 1, let list = layout.items.first else { throw invalid }
        var start = list.lowerBound
        var surviving = Data()
        var changed = false
        try eachBox(bytes, list) { id, record in
            guard id > 0, Int(id) <= names.count else { throw invalid }
            if retiring.contains(names[Int(id) - 1]) {
                changed = true
            } else {
                surviving.append(bytes[start..<record.upperBound])
            }
            start = record.upperBound
        }
        guard changed else { return nil }
        // The writer emits ordinary 32-bit sizes for rewritten parents.
        // Both the original header and the smaller copy fit the 16 MiB limit.
        func header(_ tag: String, length: Int) -> Data {
            var size = UInt32(length + 8).bigEndian
            return withUnsafeBytes(of: &size) { Data($0) } + Data(tag.utf8)
        }
        var cursor = layout.start
        var expected = Data(bytes[body.lowerBound..<cursor])
        try eachBox(bytes, layout.start..<body.upperBound) { _, child in
            if child == list {
                expected.append(header("ilst", length: surviving.count))
                expected.append(surviving)
            } else {
                expected.append(bytes[cursor..<child.upperBound])
            }
            cursor = child.upperBound
        }
        return header("meta", length: expected.count) + expected
    }

    private func metadataLayout(_ bytes: Data, _ area: Range<Int>) throws
        -> (start: Int, handler: String?, names: [String]?, items: [Range<Int>]) {
        guard area.count >= 4 else { throw invalid }
        let start = area.lowerBound + (word(bytes, area.lowerBound) == 0 ? 4 : 0)
        var items = [Range<Int>]()
        var names: [String]?
        var handler: String?
        try eachBox(bytes, start..<area.upperBound) { id, body in
            switch text(id) {
            case "keys":
                guard names == nil, body.count >= 8, word(bytes, body.lowerBound) == 0 else { throw invalid }
                let count = Int(word(bytes, body.lowerBound + 4))
                guard count <= 4096 else { throw invalid }
                var table = [String]()
                try eachBox(bytes, body.lowerBound + 8..<body.upperBound) { namespace, key in
                    guard table.count < count, key.count <= 4096 else { throw invalid }
                    let name = String(decoding: bytes[key], as: UTF8.self)
                    table.append(text(namespace) == "mdta" ? name : "")
                }
                guard table.count == count else { throw invalid }
                names = table
            case "hdlr":
                guard body.count >= 12, handler == nil else { throw invalid }
                handler = text(word(bytes, body.lowerBound + 8))
            case "ilst": items.append(body)
            case "xml ", "bxml", "XMP_": throw invalid
            default: break
            }
        }
        if handler == "mdta", names == nil { throw invalid }
        return (start, handler, names, items)
    }

    private func metadata(_ bytes: Data, _ area: Range<Int>) throws {
        let (_, handler, names, items) = try metadataLayout(bytes, area)
        for range in items {
            try eachBox(bytes, range) { id, body in
                if let names, id > 0, Int(id) <= names.count {
                    let key = names[Int(id) - 1]
                    if keys.contains(key) { throw failed }
                    if key == VideoMetadataFields.locationKey {
                        if handler != "mdta", gps || requested.contains("altitude") || location != nil {
                            throw ProbeError.unsupported(Self.supplemental)
                        }
                        if gps { throw failed }
                        if requested.contains("altitude") || location != nil {
                            try checkLocationItem(bytes, body)
                        }
                    }
                } else {
                    guard handler != "mdta" else { throw invalid }
                    try validateLegacy(text(id), bytes, body, counted: false)
                }
            }
        }
    }

    private func inspectPoint(_ bytes: Data, _ area: Range<Int>) throws {
        guard let coordinate = String(bytes: bytes[area], encoding: .utf8) else { throw invalid }
        try location?(coordinate)
        guard requested.contains("altitude") else { return }
        // Independent removal proof. Accept only a bounded, complete two-axis
        // point, even when a reader would stop at a newline or invalid byte.
        guard coordinate.range(of: #"^[+-][0-9]{2}(\.[0-9]+)?[+-][0-9]{3}(\.[0-9]+)?/\z"#,
                               options: .regularExpression) != nil else { throw failed }
        let axes = coordinate.dropLast().split { $0 == "+" || $0 == "-" }
        guard axes.count == 2, let lat = Double(axes[0]), let lon = Double(axes[1]),
              lat <= 90, lon <= 180 else { throw invalid }
    }

    private func checkLocationItem(_ bytes: Data, _ body: Range<Int>) throws {
        var count = 0
        try eachBox(bytes, body) { id, payload in
            if ["name", "itif"].contains(text(id)) { return }
            count += 1
            guard text(id) == "data", payload.count > 8, payload.count <= 1032,
                  word(bytes, payload.lowerBound) == 1 else { throw invalid }
            try inspectPoint(bytes, payload.lowerBound + 8..<payload.upperBound)
        }
        guard count == 1 else { throw invalid }
    }

    private func text(_ raw: UInt32) -> String {
        String(bytes: [24,16,8,0].map { UInt8(truncatingIfNeeded: raw >> $0) }, encoding: .isoLatin1) ?? ""
    }

    private func word(_ bytes: Data, _ index: Int) -> UInt32 {
        bytes[index..<(index + 4)].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
    }

    private func eachBox(_ bytes: Data, _ area: Range<Int>, visit: (UInt32, Range<Int>) throws -> Void) throws {
        var i = area.lowerBound, count = 0
        while i < area.upperBound {
            if count % 128 == 0 { try Task.checkCancellation() }
            guard count < 100_000, area.upperBound - i >= 8 else { throw invalid }
            let size = Int(word(bytes, i)), tag = word(bytes, i + 4)
            let wide = size == 1
            guard !wide || (area.upperBound - i >= 16 && word(bytes, i + 8) == 0) else { throw invalid }
            let length = wide ? Int(word(bytes, i + 12)) : size
            let header = wide ? 16 : 8
            guard length >= header && length <= area.upperBound - i else { throw invalid }
            try visit(tag, (i + header)..<(i + length))
            i += length
            count += 1
        }
    }
}
