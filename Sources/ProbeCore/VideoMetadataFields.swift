import Foundation
import AVFoundation

enum VideoMetadataFields {
    static let keys: [String: String] = ["make": "com.apple.quicktime.make", "model": "com.apple.quicktime.model", "software": "com.apple.quicktime.software", "title": "com.apple.quicktime.title", "description": "com.apple.quicktime.description", "artist": "com.apple.quicktime.artist",
        "author": movieKey(.quickTimeMetadataAuthor), "comments": movieKey(.quickTimeMetadataComment), "copyright": "com.apple.quicktime.copyright", "keywords": "com.apple.quicktime.keywords", "dateTimeOriginal": "com.apple.quicktime.creationdate"]
    private static func movieKey(_ identifier: AVMetadataIdentifier) -> String {
        let raw = identifier.rawValue
        return raw.hasPrefix("mdta/") ? String(raw.dropFirst(5)) : raw
    }
    // iOS 26's AVFoundation identifier and native camera recordings use
    // this iris key. Older editor builds on earlier runtimes used SMPTE.
    static let iris = "com.apple.quicktime.camera.lens_irisfnumber"
    static let legacyIris = "org.smpte.rdd18.lens.irisfnumber"
    static var trackKeys: [String: String] {
        var keys = ["lensModel": "com.apple.quicktime.camera.lens_model", "focalLength35mm": "com.apple.quicktime.camera.focal_length.35mm_equivalent", "iso": "org.smpte.rdd18.camera.isosensitivity", "exposureTime": "org.smpte.rdd18.camera.shutterspeed_time", "fNumber": iris]
        // Use Apple's SDK identifiers on the actual target OS rather than
        // guessing keys introduced with its camera metadata API in iOS 26.
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            func key(_ identifier: AVMetadataIdentifier) -> String {
                let raw = identifier.rawValue
                return raw.hasPrefix("mdta/") ? String(raw.dropFirst(5)) : raw
            }
            keys["iso"] = key(.quickTimeMetadataCameraISOSensitivity)
            keys["exposureTime"] = key(.quickTimeMetadataCameraShutterSpeedTime)
            keys["fNumber"] = key(.quickTimeMetadataCameraLensIrisFNumber)
            keys["lensModel"] = key(.quickTimeMetadataCameraLensModel)
            keys["focalLength35mm"] = key(.quickTimeMetadataCameraFocalLength35mmEquivalent)
        }
        #endif
        return keys
    }
    static let dateKeys = Set(["movieCreateDate", "movieModifyDate", "trackCreateDate", "trackModifyDate", "mediaCreateDate", "mediaModifyDate", "createDate", "modifyDate"])
    static let gpsKeys = Set(["latitude", "longitude", "altitude"])
    static let supported = Set(keys.keys).union(trackKeys.keys).union(dateKeys).union(gpsKeys)
    static let locationKey = "com.apple.quicktime.location.ISO6709"
    static func values(_ patch: MetadataPatch, existing: [String: String], track: Bool) throws -> [String: String?] {
        // The general and movie names reference the same mvhd counters. No
        // field may silently win over a different Set or Remove for those bytes.
        for (general, movie) in [("createDate", "movieCreateDate"), ("modifyDate", "movieModifyDate")] {
            guard patch.targetedKeys.contains(general), patch.targetedKeys.contains(movie) else { continue }
            if patch.removals.contains(general), patch.removals.contains(movie) { continue }
            guard let a = patch.values[general], let b = patch.values[movie],
                  try MetadataPatch.date(a.text) == MetadataPatch.date(b.text) else {
                throw ProbeError.unsupported("The general and movie dates must agree for the same movie header")
            }
        }
        let removesLatitude = patch.removals.contains("latitude")
        let removesLongitude = patch.removals.contains("longitude")
        guard removesLatitude == removesLongitude else {
            throw ProbeError.unsupported("Movie location is stored as a latitude/longitude pair; remove both coordinates together")
        }
        if removesLatitude, existing["altitude"] != nil, !patch.removals.contains("altitude") {
            throw ProbeError.unsupported("Removing a movie location also removes its altitude; explicitly remove altitude too")
        }
        if removesLatitude, !Set(patch.values.keys).isDisjoint(with: gpsKeys) {
            throw ProbeError.unsupported("A movie location pair cannot be removed while setting another coordinate")
        }
        for key in dateKeys.union(["dateTimeOriginal"]) {
            guard let value = patch.values[key] else { continue }
            let iso = ISO8601DateFormatter()
            var instant = iso.date(from: value.text)
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            instant = instant ?? iso.date(from: value.text)
            guard instant != nil, value.text.range(of: "(?:Z|[+-][0-9]{2}:[0-9]{2})$", options: .regularExpression) != nil else {
                throw ProbeError.unsupported("Video dates require ISO 8601 with an explicit time zone; EXIF wall times must be converted with their offsets")
            }
            _ = try MetadataPatch.date(value.text)
        }
        var result = [String: String?]()
        for (key, atom) in (track ? trackKeys : keys) where patch.targetedKeys.contains(key) {
            var text = patch.values[key]?.text
            // Apple's camera files use the UTF-8 iris convention F1.78.
            // Keep the public numeric patch API independent of this encoding.
            if key == "fNumber", let value = text { text = "F" + value }
            result[atom] = .some(text)
        }
        if !track, !patch.targetedKeys.isDisjoint(with: gpsKeys) {
            if removesLatitude || (patch.removals.contains("altitude") && existing["latitude"] == nil &&
                                    patch.values["latitude"] == nil && patch.values["longitude"] == nil) {
                result[locationKey] = .some(nil)
            }
            else {
                let lat = patch.values["latitude"]?.number ?? existing["latitude"].flatMap(Double.init)
                let lon = patch.values["longitude"]?.number ?? existing["longitude"].flatMap(Double.init)
                guard let lat, let lon else {
                    if patch.values["altitude"] != nil {
                        throw ProbeError.unsupported("Altitude requires a movie location")
                    }
                    throw ProbeError.invalidPatch
                }
                let altitude = patch.removals.contains("altitude") ? nil : patch.values["altitude"]?.number ?? existing["altitude"].flatMap(Double.init)
                func coordinate(_ value: Double, digits: Int) -> String {
                    // Explicit ASCII sign and degree padding avoid Foundation's
                    // localized sign/zero-padding interaction with ISO 6709.
                    let parts = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), abs(value)).split(separator: ".", omittingEmptySubsequences: false)
                    let degrees = String(repeating: "0", count: max(0, digits - parts[0].count)) + parts[0]
                    return (value.sign == .minus ? "-" : "+") + degrees + "." + parts[1]
                }
                // A map pin edits two parts of one text value. Keep every byte
                // of the unselected component, including sub-microdegree precision.
                let original = existing[locationKey].flatMap(components) ?? [:]
                func encode(_ name: String, _ number: Double, _ width: Int) -> String {
                    if patch.values[name] == nil, let raw = original[name] { return raw }
                    return coordinate(number, digits: width)
                }
                let base = encode("latitude", lat, 2) + encode("longitude", lon, 3)
                let tuple = base + (altitude.map { encode("altitude", $0, 1) } ?? "") + "/"
                guard tuple.utf8.count <= 1024 else { throw ProbeError.unsupported("Edited movie location exceeds the readback budget") }
                result[locationKey] = .some(tuple)
            }
        }
        return result
    }
    static func canonicalValue(_ text: String?, for key: String) -> String? {
        guard key == "fNumber", let text, text.hasPrefix("F") else { return text }
        let number = String(text.dropFirst())
        guard let value = Double(number), value.isFinite, value > 0 else { return text }
        return number
    }
    private static let point = try? NSRegularExpression(
        pattern: #"^([+-][0-9]{2}(?:\.[0-9]+)?)([+-][0-9]{3}(?:\.[0-9]+)?)([+-][0-9]+(?:\.[0-9]+)?)?/\z"#)

    static func components(_ text: String) -> [String: String]? {
        guard text.utf8.count <= 1024,
              let match = point?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        var result = [String: String]()
        for (index, key) in [(1, "latitude"), (2, "longitude"), (3, "altitude")] {
            guard let range = Range(match.range(at: index), in: text) else { continue }
            guard let value = Double(text[range]), MetadataPatch.numericRanges[key]?.contains(value) == true else { return nil }
            result[key] = String(text[range])
        }
        return result
    }

    static func decodeLocation(_ text: String) -> [String: String] {
        (components(text) ?? [:]).compactMapValues { Double($0).map { MetadataValue.number($0).text } }
    }
}
