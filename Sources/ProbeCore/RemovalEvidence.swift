// Swift 5.9 · RemovalEvidence.swift · iOS 17 / macOS 14 · independent selective movie readback
import Foundation

/// Read only the rebuilt movie payload. Resolve each key index against the
/// table in its own container, including non-UTF8 and repeated data items.
/// Never search compressed frames, free space or chapter text for tag strings.
struct RemovalEvidence {
    private let requested: Set<String>
    private let keys: Set<String>
    private let gps: Bool

    init(_ patch: MetadataPatch) {
        let removed = Set(patch.removals)
        requested = removed
        gps = removed.contains("latitude") || removed.contains("longitude")
        keys = Set(removed.compactMap { VideoMetadataFields.keys[$0] ?? VideoMetadataFields.trackKeys[$0] })
            .union(removed.contains("fNumber") ? [VideoMetadataFields.legacyIris] : [])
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
    private var invalid: ProbeError { .unsupported("Selected removal cannot be verified in this movie layout") }

    func verify(_ bytes: Data) throws {
        guard !requested.isEmpty else { return }
        guard bytes.count <= 16 * 1024 * 1024 else { throw invalid }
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
                try validateLegacy(tag)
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

    private func validateLegacy(_ tag: String) throws {
        if let field = Self.legacy[tag], requested.contains(field) { throw failed }
        if tag == "XMP_" || tag == "ID32" || tag == "ILST" { throw invalid }
        if gps && (tag == "©xyz" || tag == "loci") { throw failed }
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

    private func metadata(_ bytes: Data, _ area: Range<Int>) throws {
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
        for range in items {
            try eachBox(bytes, range) { id, body in
                if let names, id > 0, Int(id) <= names.count {
                    let key = names[Int(id) - 1]
                    if keys.contains(key) { throw failed }
                    if key == VideoMetadataFields.locationKey {
                        if gps { throw failed }
                        if requested.contains("altitude") { try checkAltitude(bytes, body) }
                    }
                } else {
                    guard handler != "mdta" else { throw invalid }
                    try validateLegacy(text(id))
                }
            }
        }
    }

    private func checkAltitude(_ bytes: Data, _ body: Range<Int>) throws {
        var count = 0
        try eachBox(bytes, body) { id, payload in
            if text(id) != "data" { return }
            count += 1
            guard payload.count > 8, payload.count <= 1024, word(bytes, payload.lowerBound) == 1 else { throw invalid }
            let coordinate = String(decoding: bytes[(payload.lowerBound + 8)..<payload.upperBound], as: UTF8.self)
            guard coordinate.range(of: #"^[+-][0-9]{2}(\.[0-9]+)?[+-][0-9]{3}(\.[0-9]+)?/$"#, options: .regularExpression) != nil else { throw failed }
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
