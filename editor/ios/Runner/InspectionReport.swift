// Swift 5 · InspectionReport.swift · iOS 17 · on-demand read-only tags
import AVFoundation
import UIKit
import Foundation
import ImageIO
import ProbeCore
import UniformTypeIdentifiers

extension NativeSessionStore {
    func reportFields(for id: UUID) async throws -> [[String: String]] {
        try load()
        guard let item = sessions.first(where: { $0.id == id }) else { throw NativeMediaError.notFound }
        let url = try ownedFile(id, name: item.sourceName)
        let result: [[String: String]]
        if item.inspection.kind.isImage {
            result = try InspectionReport.image(url)
        } else {
            result = try await InspectionReport.movie(url)
        }
        try Task.checkCancellation()
        guard sessions.contains(where: { $0.id == id && $0.sourceSHA256 == item.sourceSHA256 }) else {
            throw NativeMediaError.notFound
        }
        return result
    }
}

struct InspectionReport {
    // Descriptions are display evidence only. Opaque bytes never enter the Flutter channel.
    private(set) var rows = [[String: String]]()
    private var limited = false
    private var bytes = 0

    private var full: Bool { rows.count >= 300 || bytes >= 128 * 1024 }

    mutating func add(_ group: String, _ name: String, _ raw: Any?) {
        guard let raw else { return }
        if full { limited = true; return }
        let value: String
        switch raw {
        case let a as String:
            value = Self.capped(a, count: 1024)
        case let a as NSNumber where a.doubleValue.isFinite: value = a.stringValue
        case let a as Data: value = "\(a.count) bytes (binary)"
        case let a as [NSNumber] where a.count <= 16:
            value = a.map(\.stringValue).joined(separator: ", ")
        case let a as [String] where a.count <= 16:
            value = Self.capped(a.map { Self.capped($0, count: 256) }.joined(separator: ", "), count: 1024)
        case let a as [Any]: value = "\(a.count) entries (structured)"
        case let a as [String: Any]: value = "\(a.count) fields (structured)"
        default: return
        }
        guard !value.isEmpty else { return }
        let key = Self.capped(name, count: 120)
        let category = Self.capped(group, count: 64)
        guard !key.isEmpty, !category.isEmpty else { return }
        bytes += value.utf8.count + key.utf8.count + category.utf8.count
        rows.append(["group": category, "name": key, "value": value])
    }

    private static func capped(_ value: String, count: Int) -> String {
        let text = value.unicodeScalars.prefix(count + 1).filter {
            !CharacterSet.controlCharacters.contains($0) || $0.value == 10
        }
        return String(String.UnicodeScalarView(text.prefix(count))) + (text.count > count ? "…" : "")
    }

    private var entries: [[String: String]] {
        limited ? rows + [["group":"Inspection","name":"Limit","value":"Additional tags were omitted."]] : rows
    }

    static func image(_ url: URL, initial: InspectionReport = InspectionReport()) throws -> [[String: String]] {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any] else {
            throw NativeMediaError.unsupported("The original image could not be read.")
        }
        var report = initial
        report.add("Image", "Images in container", CGImageSourceGetCount(source))
        for key in properties.keys.sorted() {
            try Task.checkCancellation()
            if report.full { report.limited = true; break }
            let group = key.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
            if let values = properties[key] as? [String: Any] {
                if group.lowercased().hasPrefix("maker") {
                    report.add("Proprietary", group, "\(values.count) fields (read only)")
                    continue
                }
                for field in values.keys.sorted() {
                    if report.full { report.limited = true; break }
                    report.add(group, field, values[field])
                }
            } else {
                report.add("Image", group, properties[key])
            }
        }
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, options),
           let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] {
            if tags.count > 300 { report.limited = true }
            for tag in tags.prefix(300) {
                if report.full { report.limited = true; break }
                try Task.checkCancellation()
                guard let name = CGImageMetadataTagCopyName(tag) as String? else { continue }
                let prefix = (CGImageMetadataTagCopyPrefix(tag) as String?) ?? "Tag"
                report.add("ImageIO tags", "\(prefix):\(name)", CGImageMetadataTagCopyValue(tag))
            }
        }
        // Request embedded thumbnails only. Never manufacture one as evidence.
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) {
            report.add("Image", "Embedded preview", thumb.width > 0 ? "Present" : "Unknown")
        }
        for (kind, name) in [
            (kCGImageAuxiliaryDataTypeHDRGainMap,"HDR gain map"),
            (kCGImageAuxiliaryDataTypeDepth,"Depth"),
            (kCGImageAuxiliaryDataTypeDisparity,"Disparity"),
            (kCGImageAuxiliaryDataTypePortraitEffectsMatte,"Portrait effects matte"),
        ] {
            if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kind) != nil {
                report.add("Auxiliary", name, "Present")
            }
        }
        return report.entries
    }

    static func moviePreview(_ url: URL, output: URL) async -> Bool {
        let asset = localAsset(url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 512, height: 512)
        // A fade or leader can leave the opening frame black. Keep the
        // request close to the start, with a bounded decode window.
        var thumbnail: CGImage?
        if let duration = try? await asset.load(.duration),
           duration.seconds.isFinite, duration.seconds > 0.12, !Task.isCancelled {
            let time = CMTime(seconds: min(0.6, duration.seconds / 4), preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
            generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
            thumbnail = try? await generator.image(at: time).image
        }
        if thumbnail == nil && !Task.isCancelled {
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            thumbnail = try? await generator.image(at: .zero).image
        }
        guard let frame = thumbnail, !Task.isCancelled,
              frame.width <= 512, frame.height <= 512,
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, frame, nil)
        return CGImageDestinationFinalize(destination)
    }

    static func localAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
    }

    static func movie(_ url: URL, initial: InspectionReport = InspectionReport()) async throws -> [[String: String]] {
        let asset = localAsset(url)
        var report = initial
        let duration = try await asset.load(.duration)
        if duration.seconds.isFinite {
            report.add("Video", "Duration", String(format:"%.3f seconds", duration.seconds))
        }
        let tracks = try await asset.load(.tracks)
        if tracks.count > 64 { report.limited = true }
        for (index, track) in tracks.prefix(64).enumerated() {
            try Task.checkCancellation()
            if report.full { report.limited = true; break }
            let group = "Track \(index + 1) · \(track.mediaType.rawValue)"
            report.add(group, "Media type", track.mediaType.rawValue)
            if track.mediaType == .video {
                let size = try? await track.load(.naturalSize)
                let transform = try? await track.load(.preferredTransform)
                if let size, let transform {
                    let display = CGRect(origin: .zero, size: size).applying(transform).standardized.size
                    if display.width.isFinite && display.height.isFinite {
                        report.add(group, "Dimensions", String(format: "%.0f × %.0f", abs(display.width), abs(display.height)))
                    }
                    let coefficients = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
                    if coefficients.allSatisfy({ $0.isFinite }) {
                        report.add(group, "Orientation transform",
                                   coefficients.map { String(Double($0)) }.joined(separator: ", "))
                    }
                }
                let rate = (try? await track.load(.nominalFrameRate)) ?? 0
                if rate.isFinite, rate > 0 {
                    report.add(group, "Nominal frame rate", String(format: "%.3g fps", rate))
                }
            }
            let descriptions = (try? await track.load(.formatDescriptions)) ?? []
            if descriptions.count > 8 { report.limited = true }
            if !descriptions.isEmpty {
                for description in descriptions.prefix(8) {
                    let type = CMFormatDescriptionGetMediaSubType(description)
                    let octets: [UInt8] = [24,16,8,0].map { UInt8(truncatingIfNeeded: type >> $0) }
                    let tag = String(bytes: octets, encoding: .ascii)
                    report.add(group, "Codec", tag ?? String(type))
                    if let properties = CMFormatDescriptionGetExtensions(description) as? [String: Any] {
                        for key in properties.keys.sorted() {
            try Task.checkCancellation()
            if report.full { report.limited = true; break }
                            report.add(group, key, properties[key])
                        }
                    }
                }
            }
            let items = (try? await track.load(.metadata)) ?? []
            if items.count > 48 { report.limited = true }
            for item in items.prefix(48) {
                if report.full { report.limited = true; break }
                try Task.checkCancellation()
                let name = item.identifier?.rawValue ?? (item.key as? String) ?? "Tag"
                let text = try? await item.load(.stringValue)
                report.add(group, name, text)
            }
        }
        let formats = try await asset.load(.availableMetadataFormats)
        if formats.count > 32 { report.limited = true }
        for format in formats.prefix(32) {
            if report.full { report.limited = true; break }
            let items = (try? await asset.loadMetadata(for: format)) ?? []
            if items.count > 100 { report.limited = true }
            for item in items.prefix(100) {
                if report.full { report.limited = true; break }
                try Task.checkCancellation()
                let name = item.identifier?.rawValue ?? (item.key as? String) ?? "Tag"
                let text = try? await item.load(.stringValue)
                report.add("QuickTime · " + format.rawValue, name, text)
            }
        }
        return report.entries
    }
}
