import Foundation
import ImageIO
import AVFoundation
import CryptoKit

public enum MediaIntegrity {
    private static let jpegCaveat = "Opaque EXIF maker notes and XMP fields not exposed by ImageIO are not fully qualified; this result cannot certify arbitrary originals."
    private static let pngCaveat = "Opaque PNG eXIf/TIFF tags, maker notes and SubIFD graphs are not fully qualified; this result cannot certify arbitrary originals."

    /// A nil patch means an exact preservation comparison, including camera fields.
    /// A supplied patch excludes only deliberately edited fields and verifies their new values.
    public static func compare(source: URL, output: URL, patch: CameraPatch? = nil) async throws -> IntegrityComparison {
        try patch?.validate()
        let before = try await MetadataEngine.inspect(source)
        let after = try await MetadataEngine.inspect(output)
        return try await compare(source: source, output: output, before: before, after: after, patch: patch)
    }

    // Within one comparison the strict and typed checks use the same snapshot.
    // Never retain it across requests or skip reinspection of a restored file.
    private static func compare(source: URL, output: URL, before: MediaInspection, after: MediaInspection,
                                patch: CameraPatch?, moviePatch: MetadataPatch? = nil,
                                jpegPair: (JPEGInventory, JPEGInventory)? = nil) async throws -> IntegrityComparison {
        var checks = [IntegrityCheck](), limitations = [String]()
        func check(_ name: String, _ matches: Bool, _ detail: String) {
            checks.append(IntegrityCheck(name: name, status: matches ? .passed : .failed, detail: detail))
        }
        check("container", before.kind == after.kind, "Source \(before.kind.rawValue), output \(after.kind.rawValue)")
        if let patch {
            let matches = after.metadata["make"] == patch.make && after.metadata["model"] == patch.model &&
                (patch.lens == nil || after.metadata["lens"] == patch.lens)
            check("requested camera metadata", matches, "Read back exactly the requested make/model and any explicitly edited lens.")
        }
        check("retained embedded metadata", retainedMetadata(before.metadata, patch: patch) == retainedMetadata(after.metadata, patch: patch),
              "Preserve inspected non-target fields; a nil patch preserves all inspected camera fields too.")
        check("exposed embedded location", before.location == after.location,
              "Compare exposed embedded location independently from the Photos library location; absent fields do not prove there is no location elsewhere.")
        if before.byteCount == after.byteCount,
           try WholeFileDigest.sha256(source) == WholeFileDigest.sha256(output) {
            if !before.kind.isImage, let moviePatch,
               !moviePatch.targetedKeys.isDisjoint(with: VideoMetadataFields.dateKeys) {
                checks += try MoviePlaybackEvidence.checks(source: source, copy: output, patch: moviePatch)
            }
            check("exact complete file bytes", true, "Whole-file SHA-256 and byte count match. No container, compressed media or opaque metadata bytes changed. Photos UI/provenance remains a separate device observation.")
            return IntegrityComparison(status: checks.contains { $0.status == .failed } ? .mismatch : .verified, checks: checks, limitations: [])
        }
        if before.kind.isImage {
            check("image presentation", before.structure == after.structure, "Compare dimensions, bit depth, orientation, color model/profile and container type.")
            check("ImageIO exposed non-target properties", (try? retainedImageProperties(source, patch: patch) == retainedImageProperties(output, patch: patch)) ?? false,
                  "Compare properties after excluding only requested camera/lens fields. Unknown private tags are outside this comparison.")
            if before.kind == .jpeg && after.kind == .jpeg {
                let original = try jpegPair?.0 ?? JPEGInventory.read(source, compareXMP: patch == nil)
                let edited = try jpegPair?.1 ?? JPEGInventory.read(output, compareXMP: patch == nil)
                check("JPEG compressed scans and coding segments", original.codingSignatures == edited.codingSignatures,
                    "Independent scan/coding comparison. Source markers: \(markerLabels(original.codingSignatures)); output: \(markerLabels(edited.codingSignatures)).")
                check("JPEG non-target application/color blocks", original.applicationSignatures == edited.applicationSignatures,
                    "Compare ICC, JFIF, comments and all other non-target APP payloads. Source markers: \(markerLabels(original.applicationSignatures)); output: \(markerLabels(edited.applicationSignatures)).")
                limitations += Array(Set(original.limitations + edited.limitations)).sorted()
                limitations.append(jpegCaveat)
            } else if before.kind == .png && after.kind == .png {
                check("PNG compressed pixels and non-target chunks", try StillContainerMetadata.pngFingerprint(source) == StillContainerMetadata.pngFingerprint(output),
                    "Hash every PNG chunk except the deliberately edited eXIf chunk. IDAT, alpha, palette, profile and presentation bytes remain exact.")
                limitations.append(pngCaveat)
            } else {
                do {
                    let original = try HEICMetadataWriter.inventory(source), edited = try HEICMetadataWriter.inventory(output)
                    limitations += Array(Set(original.limitations + edited.limitations)).sorted()
                    check("HEIC non-Exif item bytes", original.nonExifItemSHA256 == edited.nonExifItemSHA256,
                          "Independently hash all non-Exif item extents, including coded image, thumbnail and auxiliary items.")
                    check("HEIC item graph and properties", original.itemGraphSHA256 == edited.itemGraphSHA256 &&
                          original.primaryItemID == edited.primaryItemID && original.exifItemID == edited.exifItemID,
                          "Compare the container metadata graph and properties, excluding only the selected Exif locator fields.")
                } catch ProbeError.unsupported(let detail) {
                    checks.append(IntegrityCheck(name: "HEIC item graph", status: .notChecked, detail: detail))
                }
                limitations.append("HEIC iloc/iinf/iref/iprp item graph, primary item, transformations, tiles, auxiliary images, depth and HDR gain maps require an independent full HEIF verifier.")
            }
        } else if !after.kind.isImage {
            // Known inventory loss remains a failure even if an opaque sample stops
            // compressed verification later. Never put these checks in that catch.
            checks += videoStructureChecks(source: before, output: after)
            // Only edited files have this writer's strict layout contract.
            // Preserve arbitrary unedited comparisons, including external remuxes.
            if moviePatch != nil || patch != nil {
                checks += try MoviePlaybackEvidence.checks(source: source, copy: output, patch: moviePatch ?? MetadataPatch())
            }
            do {
                let original = try await videoFingerprints(source), edited = try await videoFingerprints(output)
                check("video track count", original.count == edited.count, "Inventory every AVFoundation-exposed track, including audio and metadata.")
                for index in 0..<min(original.count, edited.count) {
                    check("track \(index + 1) compressed data / timing / format", original[index] == edited[index],
                        "Compare encoded samples/timing/format/transform. Source: \(original[index].payloadBytes) encoded bytes, \(original[index].sampleBuffers) buffers, \(original[index].emptyMarkers) empty no-image markers; output: \(edited[index].payloadBytes) encoded bytes, \(edited[index].sampleBuffers) buffers, \(edited[index].emptyMarkers) empty no-image markers. Empty markers have no compressed bytes to verify.")
                }
            } catch {
                // The broader catch below is a resilience boundary for cases where
                // AVAssetReader cannot expose encoded samples. Cancellation is a
                // control signal, however, and must never be downgraded to an
                // incomplete-but-exportable comparison. AVFoundation may surface
                // its own reader error after the task was canceled, so inspect both.
                let detail = try videoFingerprintFailureDetail(error, taskIsCancelled: Task.isCancelled)
                checks.append(IntegrityCheck(name: "video compressed samples", status: .notChecked, detail: detail))
                limitations.append("Compressed verification unsupported for this structure: \(detail)")
            }
            limitations.append("Track signatures do not prove preservation of all opaque container atoms, edit-list semantics, Dolby Vision/HDR side data, metadata namespaces or AVFoundation-invisible tracks.")
        }
        let status: IntegrityStatus = checks.contains { $0.status == .failed } ? .mismatch : (limitations.isEmpty ? .verified : .incomplete)
        return IntegrityComparison(status: status, checks: checks, limitations: limitations)
    }
    /// Reuses independent encoded-media checks, replacing only the legacy
    /// three-field metadata checks with the exact typed target set.
    public static func compareMetadata(source: URL, output: URL, patch: MetadataPatch, integrityPolicy: IntegrityPolicy = .strict) async throws -> IntegrityComparison {
        try patch.validate()
        let before = try await MetadataEngine.inspect(source), after = try await MetadataEngine.inspect(output)
        let jpegPair: (JPEGInventory, JPEGInventory)?
        if before.kind == .jpeg, after.kind == .jpeg, patch.targetedKeys.contains("description") {
            jpegPair = try (JPEGInventory.read(source), JPEGInventory.read(output))
        } else { jpegPair = nil }
        let baseline = try await compare(source: source, output: output, before: before, after: after, patch: nil,
                                         moviePatch: patch.targetedKeys.isEmpty ? nil : patch, jpegPair: jpegPair)
        let excluded = Set(["retained embedded metadata", "exposed embedded location", "ImageIO exposed non-target properties"])
        var checks = baseline.checks.filter { !excluded.contains($0.name) }
        do { try patch.validateReadback(after); checks.append(IntegrityCheck(name: "requested metadata", status: .passed, detail: "Every selected value and removal was independently read back.")) }
        catch { checks.append(IntegrityCheck(name: "requested metadata", status: .failed, detail: error.localizedDescription)) }
        var keys = patch.targetedKeys
        if keys.contains("lensModel") {
            keys.insert("lens")
            keys.insert("com.apple.quicktime.camera.lens_model")
            keys.insert("mdta/com.apple.quicktime.camera.lens_model")
            keys.insert("quickTimeMetadata/com.apple.quicktime.camera.lens_model")
            keys.insert("commonIdentifier/cameraLensModel")
            keys.insert("common/cameraLensModel")
            keys.insert("cameraLensModel")
        }
        for (key, raw) in VideoMetadataFields.keys.merging(VideoMetadataFields.trackKeys, uniquingKeysWith: { a, _ in a }) where keys.contains(key) {
            keys.insert(raw)
            keys.insert("mdta/" + raw)
            keys.insert("quickTimeMetadata/" + raw)
            keys.insert("quickTimeUserData/" + raw)
        }
        if keys.contains("fNumber") {
            for prefix in ["", "mdta/", "quickTimeMetadata/", "quickTimeUserData/"] {
                keys.insert(prefix + VideoMetadataFields.legacyIris)
            }
        }
        keys.formUnion(retainedMetadataLegacyAliases(for: keys))
        if !keys.isDisjoint(with: VideoMetadataFields.gpsKeys) {
            // The serialized tuple changes, but unselected normalized components
            // (notably altitude for a map-only edit) must still compare exactly.
            keys.insert(VideoMetadataFields.locationKey); keys.insert("mdta/" + VideoMetadataFields.locationKey)
            // The writer normalizes or retires ISO `loci`, QuickTime legacy `©xyz`, and
            // container-level ISO 6709 location. Exclude Apple's synthesized common identifier
            // and exact container representations for those selected locations so non-target
            // preservation accurately isolates unselected metadata.
            keys.insert(AVMetadataIdentifier.identifier3GPUserDataLocation.rawValue)
            keys.insert(AVMetadataIdentifier.quickTimeUserDataLocationISO6709.rawValue)
            keys.insert(AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue)
            keys.insert(AVMetadataIdentifier.commonIdentifierLocation.rawValue)
            keys.insert("common/location")
            keys.insert("location")
            keys.insert("udta/©xyz")
            keys.insert("udta/%A9xyz")
            keys.insert("©xyz")
            keys.insert("%A9xyz")
            keys.insert("quickTimeUserData/©xyz")
            keys.insert("quickTimeUserData/%A9xyz")
            keys.insert("udta/loci")
            keys.insert("loci")
            keys.insert("3gp/loci")
        }
        let dateAliases: [Set<String>] = [["createDate", "movieCreateDate"], ["modifyDate", "movieModifyDate"]]
        for aliases in dateAliases {
            if !patch.targetedKeys.isDisjoint(with: aliases) {
                keys.formUnion(aliases)
            }
        }
        let retained = before.metadata.filter { !keys.contains($0.key) } == after.metadata.filter { !keys.contains($0.key) }
        checks.append(IntegrityCheck(name: "retained embedded metadata", status: retained ? .passed : .failed, detail: "Compare all exposed non-target metadata keys; exclude only selected fields and their documented aliases."))
        if !retained {
            let reported = Set(checks.map(\.name))
            checks += retainedMetadataDifferenceChecks(before: before.metadata, after: after.metadata, excluding: keys)
                .filter { !reported.contains($0.name) }
        }
        var limitations = baseline.limitations.filter { !$0.contains("Unreferenced original Exif bytes remain") }
        if patch.targetedKeys.isDisjoint(with: Set(["latitude", "longitude", "altitude", "imageDirection"])) {
            let locMatches = before.location == after.location
            checks.append(IntegrityCheck(name: "exposed embedded location", status: locMatches ? .passed : .failed, detail: "Unedited embedded location remains unchanged."))
        }
        if before.kind.isImage {
            let matches = (try? retainedImageProperties(source, kind: before.kind, metadataPatch: patch, jpeg: jpegPair?.0)
                == retainedImageProperties(output, kind: after.kind, metadataPatch: patch, jpeg: jpegPair?.1)) ?? false
            checks.append(IntegrityCheck(name: "ImageIO non-target properties", status: matches ? .passed : .failed, detail: "Exclude exact TIFF/EXIF/GPS target property paths; compare all other exposed properties."))
            var insertedEXIFVerified = false
            if integrityPolicy == .allowAdditionalMetadataChanges,
               before.kind == after.kind, before.kind == .jpeg || before.kind == .png,
               limitations == [before.kind == .png ? pngCaveat : jpegCaveat] {
                switch try NewExifEvidence.check(source: source, output: output, kind: before.kind, patch: patch) {
                case .outsideScope: break
                case .matched:
                    checks.append(IntegrityCheck(name: "new EXIF bytes", status: .passed,
                        detail: "All new fields and their storage match. Every original byte is intact."))
                    if checks.allSatisfy({ $0.status == .passed }) {
                        insertedEXIFVerified = true
                        limitations = []
                    }
                case .mismatch:
                    checks.append(IntegrityCheck(name: "new EXIF bytes", status: .failed,
                        detail: "The new field block or a byte outside it differed from the requested edit."))
                }
            }
            checks += try imageTargetReadback(output, kind: before.kind, patch: patch,
                                              insertedEXIFVerified: insertedEXIFVerified)
        } else {
            checks += try await videoTargetReadback(output, patch: patch)
            if RemovalEvidence.needsProof(patch) {
                let valid: Bool
                do {
                    try VideoMetadataWriter.verifyRemovals(output, patch: patch)
                    valid = true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    valid = false
                }
                let check = patch.removals.isEmpty ? "requested location across movie stores" : "requested removal across movie stores"
                checks.append(IntegrityCheck(name: check, status: valid ? .passed : .failed,
                    detail: "Independent movie, track, media and legacy tag inspection for the requested fields."))
            }
        }
        return integrityPolicy.applying(to: IntegrityComparison(status: checks.contains(where: { $0.status == .failed }) ? .mismatch : (limitations.isEmpty && !checks.contains(where: { $0.status == .notChecked }) ? .verified : .incomplete), checks: checks, limitations: limitations))
    }

    /// Only selected logical fields may exempt their equivalent user-data tags.
    /// Keep both older aliases and the actual atom names emitted by our writer.
    static func retainedMetadataLegacyAliases(for targets: Set<String>) -> Set<String> {
        let legacyUserDataMap: [String: [String]] = [
            "make": ["©mak", "%A9mak", "udta/©mak", "udta/%A9mak", "quickTimeUserData/©mak", "quickTimeUserData/%A9mak", "commonIdentifier/make", "common/make"],
            "model": ["©mod", "%A9mod", "udta/©mod", "udta/%A9mod", "quickTimeUserData/©mod", "quickTimeUserData/%A9mod", "commonIdentifier/model", "common/model"],
            "software": ["©swr", "%A9swr", "udta/©swr", "udta/%A9swr", "quickTimeUserData/©swr", "quickTimeUserData/%A9swr", "commonIdentifier/software", "common/software"],
            "title": ["©nam", "%A9nam", "udta/©nam", "udta/%A9nam", "quickTimeUserData/©nam", "quickTimeUserData/%A9nam", "titl", "udta/titl", "quickTimeUserData/titl", "commonIdentifier/title", "common/title"],
            "copyright": ["©cpr", "%A9cpr", "udta/©cpr", "udta/%A9cpr", "quickTimeUserData/©cpr", "quickTimeUserData/%A9cpr", "©cpy", "%A9cpy", "udta/©cpy", "udta/%A9cpy", "quickTimeUserData/©cpy", "quickTimeUserData/%A9cpy", "cprt", "udta/cprt", "quickTimeUserData/cprt", "commonIdentifier/copyrights", "common/copyright"],
            "artist": ["©ART", "%A9ART", "udta/©ART", "udta/%A9ART", "quickTimeUserData/©ART", "quickTimeUserData/%A9ART", "perf", "udta/perf", "quickTimeUserData/perf", "commonIdentifier/artist", "common/artist"],
            "author": ["©aut", "%A9aut", "udta/©aut", "udta/%A9aut", "quickTimeUserData/©aut", "quickTimeUserData/%A9aut", "auth", "udta/auth", "quickTimeUserData/auth", "3gp/auth", "commonIdentifier/author", "common/author"],
            "description": ["©des", "%A9des", "udta/©des", "udta/%A9des", "quickTimeUserData/©des", "quickTimeUserData/%A9des", "dscp", "udta/dscp", "quickTimeUserData/dscp", "commonIdentifier/description", "common/description"],
            "comments": ["©cmt", "%A9cmt", "udta/©cmt", "udta/%A9cmt", "quickTimeUserData/©cmt", "quickTimeUserData/%A9cmt", "common/comment"],
            "dateTimeOriginal": ["commonIdentifier/creationDate", "common/creationDate", "©day", "%A9day", "udta/©day", "udta/%A9day", "quickTimeUserData/©day", "quickTimeUserData/%A9day"],
            "keywords": ["kywd", "udta/kywd", "quickTimeUserData/kywd", "3gp/kywd"]
        ]
        return legacyUserDataMap.reduce(into: Set<String>()) { aliases, entry in
            if targets.contains(entry.key) { aliases.formUnion(entry.value) }
        }
    }

    /// Closed diagnostic names only. Raw keys and values may contain personal
    /// metadata and must never become an error name or cross the Flutter bridge.
    /// These checks supplement the failed preservation gate; they do not exempt
    /// any difference or qualify a previously mismatching output.
    static func retainedMetadataDifferenceChecks(before: [String: String], after: [String: String],
                                                 excluding: Set<String>) -> [IntegrityCheck] {
        let changed = Set(before.keys).union(after.keys).subtracting(excluding).filter { before[$0] != after[$0] }
        let names = Set(changed.map { key -> String in
            if retainedMetadataLocationTuple(key) { return "retained metadata location tuple" }
            if let field = retainedMetadataDiagnosticField(key) { return "retained metadata field " + field }
            if key == "nil" || key == "Optional(nil)" { return "retained metadata unnamed key" }
            if key.range(of: "^(?:[-+]?[0-9]+|Optional\\([-+]?[0-9]+\\))$", options: .regularExpression) != nil {
                return "retained metadata numeric key"
            }
            return "retained metadata unrecognized key"
        })
        return names.sorted().prefix(16).map {
            IntegrityCheck(name: $0, status: .failed,
                detail: "An unselected metadata entry was added, removed or changed. Its private key and value are omitted.")
        }
    }

    private static func retainedMetadataDiagnosticField(_ key: String) -> String? {
        if MetadataPatch.allKeys.contains(key) { return key }
        if key == "lens" { return "lensModel" }
        var rawKey = key
        for prefix in ["mdta/", "quickTimeMetadata/", "quickTimeUserData/", "udta/", "commonIdentifier/", "common/"] {
            if rawKey.hasPrefix(prefix) { rawKey = String(rawKey.dropFirst(prefix.count)); break }
        }
        if rawKey.hasPrefix("%A9") {
            rawKey = "©" + rawKey.dropFirst(3)
        }
        if rawKey == VideoMetadataFields.legacyIris { return "fNumber" }
        if MetadataPatch.allKeys.contains(rawKey) { return rawKey }
        for (field, raw) in VideoMetadataFields.keys.merging(VideoMetadataFields.trackKeys, uniquingKeysWith: { a, _ in a }) {
            if rawKey == raw { return field }
        }
        let aliases: [String: String] = [
            "©mak": "make", "©mod": "model", "©swr": "software", "©nam": "title", "titl": "title",
            "©cpr": "copyright", "©cpy": "copyright", "cprt": "copyright", "copyrights": "copyright",
            "©ART": "artist", "auth": "author", "perf": "artist", "©aut": "author",
            "©des": "description", "©cmt": "comments", "comment": "comments", "dscp": "description",
            "creationDate": "dateTimeOriginal", "©day": "dateTimeOriginal", "cameraLensModel": "lensModel"
        ]
        if let field = aliases[rawKey] { return field }
        return nil
    }

    private static func retainedMetadataLocationTuple(_ key: String) -> Bool {
        var rawKey = key
        for prefix in ["mdta/", "quickTimeMetadata/", "quickTimeUserData/", "udta/", "commonIdentifier/", "common/", "3gp/"] {
            if rawKey.hasPrefix(prefix) { rawKey = String(rawKey.dropFirst(prefix.count)); break }
        }
        if rawKey.hasPrefix("%A9") {
            rawKey = "©" + rawKey.dropFirst(3)
        }
        return [VideoMetadataFields.locationKey, "©xyz", "loci", "location"].contains(rawKey)
    }
    static func matchesVideoNumber(_ text: String, for key: String, expected: Double) -> Bool {
        guard let normalized = VideoMetadataFields.canonicalValue(text, for: key),
              let number = Double(normalized), number.isFinite, expected.isFinite else { return false }
        return abs(number - expected) <= MetadataPatch.numericTolerance(for: key, value: expected)
    }

    private static func videoTargetReadback(_ url: URL, patch: MetadataPatch) async throws -> [IntegrityCheck] {
        let asset = MetadataEngine.stagedMovie(url)
        var checks = [IntegrityCheck]()
        var movieItems = [AVMetadataItem]()
        for format in try await asset.load(.availableMetadataFormats) { movieItems += try await asset.loadMetadata(for: format) }
        let tracks = (try await asset.load(.tracks)).filter { $0.mediaType == .video }
        var trackItems = [[AVMetadataItem]]()
        for track in tracks {
            var items = [AVMetadataItem]()
            for format in try await track.load(.availableMetadataFormats) { items += try await track.loadMetadata(for: format) }
            if items.isEmpty {
                items = (try? await track.load(.metadata)) ?? []
            }
            trackItems.append(items)
        }
        let containerInspected = try? VideoMetadataWriter.inspect(url)
        let perVideoTrackInspected = try? VideoMetadataWriter.inspectVideoTrackMetadata(url)
        for (key, atom) in VideoMetadataFields.keys.merging(VideoMetadataFields.trackKeys, uniquingKeysWith: { a, _ in a }) where patch.targetedKeys.contains(key) {
            let isTrackKey = VideoMetadataFields.trackKeys[key] != nil
            let collections = isTrackKey ? trackItems : [movieItems]
            guard !collections.isEmpty else { checks.append(IntegrityCheck(name: "AVFoundation target \(key)", status: .failed, detail: "No video track is available for target readback.")); continue }
            var statuses = [CheckStatus]()
            if let target = patch.values[key] {
                for (index, collection) in collections.enumerated() {
                    let found = collection.filter {
                        $0.identifier?.rawValue == "mdta/" + atom ||
                        $0.identifier?.rawValue == "quickTimeMetadata/" + atom ||
                        $0.identifier?.rawValue == atom ||
                        $0.identifier?.rawValue.hasSuffix("/" + atom) == true ||
                        ($0.key as? String) == atom
                    }
                    if found.isEmpty {
                        // Fallback: If AVFoundation does not deserialize track-level mdta items,
                        // verify directly against the binary container inspector.
                        let binaryMetadata: [String: String]?
                        if isTrackKey {
                            if let perVideoTrackInspected, perVideoTrackInspected.indices.contains(index) {
                                binaryMetadata = perVideoTrackInspected[index]
                            } else { binaryMetadata = nil }
                        } else { binaryMetadata = containerInspected }
                        let containerVal = binaryMetadata?[atom] ?? binaryMetadata?[key]
                        if let containerVal {
                            if let n = target.number {
                                statuses.append(matchesVideoNumber(containerVal, for: key, expected: n) ? .passed : .failed)
                            } else {
                                let trimmed = containerVal.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                                let matches = containerVal == target.text || trimmed == target.text
                                statuses.append(matches ? .passed : .failed)
                            }
                        } else {
                            statuses.append(binaryMetadata == nil ? .notChecked : .failed)
                        }
                    } else {
                        var allItemsMatch = true
                        for item in found {
                            guard let value = try? await item.load(.stringValue) else { allItemsMatch = false; break }
                            if let n = target.number {
                                if !matchesVideoNumber(value, for: key, expected: n) { allItemsMatch = false; break }
                            } else if key.lowercased().contains("date") {
                                let actualDate = try? MetadataPatch.date(value)
                                let targetDate = try? MetadataPatch.date(target.text)
                                if let actualDate, let targetDate {
                                    if abs(actualDate.timeIntervalSince(targetDate)) >= 1 { allItemsMatch = false; break }
                                } else {
                                    let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                                    if value != target.text && trimmed != target.text { allItemsMatch = false; break }
                                }
                            } else {
                                let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                                if value != target.text && trimmed != target.text { allItemsMatch = false; break }
                            }
                        }
                        statuses.append(allItemsMatch ? .passed : .failed)
                    }
                }
            } else {
                let avFoundationShowsTarget = collections.contains { collection in
                    collection.filter {
                        $0.identifier?.rawValue == "mdta/" + atom ||
                        $0.identifier?.rawValue == "quickTimeMetadata/" + atom ||
                        $0.identifier?.rawValue == atom ||
                        $0.identifier?.rawValue.hasSuffix("/" + atom) == true ||
                        ($0.key as? String) == atom
                    }.isEmpty == false
                }
                if avFoundationShowsTarget {
                    statuses = [.failed]
                } else if isTrackKey {
                    if let perVideoTrackInspected, perVideoTrackInspected.count == collections.count {
                        statuses = perVideoTrackInspected.map {
                            $0[atom] == nil && $0[key] == nil ? .passed : .failed
                        }
                    } else {
                        if let perVideoTrackInspected,
                           perVideoTrackInspected.contains(where: { $0[atom] != nil || $0[key] != nil }) {
                            statuses = [.failed]
                        } else {
                            statuses = [.notChecked]
                        }
                    }
                } else {
                    if let containerInspected {
                        statuses = [containerInspected[atom] == nil && containerInspected[key] == nil ? .passed : .failed]
                    } else {
                        statuses = [.notChecked]
                    }
                }
            }
            let status = isTrackKey
                ? videoTrackReadbackStatus(statuses, expectedTrackCount: collections.count)
                : (statuses.contains(.failed) ? .failed : (statuses.contains(.notChecked) ? .notChecked : .passed))
            checks.append(IntegrityCheck(name: "AVFoundation target \(key)", status: status,
                detail: "Verify each selected value in its movie/video-track key space; use bounded container readback only when AVFoundation omits that value."))
        }
        return checks
    }
    /// Independent ImageIO tag mapping deliberately does not share the TIFF tag
    /// registry or parser used by the writer. Numeric tolerances reflect the
    /// rational quantization of the typed writer, not approximate file quality.
    private static func imageTargetReadback(_ url: URL, kind: MediaKind, patch: MetadataPatch,
                                            insertedEXIFVerified: Bool) throws -> [IntegrityCheck] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { throw ProbeError.readbackFailed("ImageIO cannot read edited image") }
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:], exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:], gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
        let tiffNames = ["make": "Make", "model": "Model", "software": "Software", "modifyDate": "DateTime", "description": "ImageDescription", "artist": "Artist", "copyright": "Copyright"]
        let exifNames = ["lensMake": "LensMake", "lensModel": "LensModel", "iso": "ISOSpeedRatings", "exposureTime": "ExposureTime", "fNumber": "FNumber", "exposureCompensation": "ExposureBiasValue", "focalLength": "FocalLength", "focalLength35mm": "FocalLenIn35mmFilm", "meteringMode": "MeteringMode", "flash": "Flash", "whiteBalance": "WhiteBalance", "dateTimeOriginal": "DateTimeOriginal", "createDate": "DateTimeDigitized", "offsetTime": "OffsetTime", "offsetTimeOriginal": "OffsetTimeOriginal", "offsetTimeDigitized": "OffsetTimeDigitized"]
        var checks = try ExtendedImageEvidence.check(url, kind: kind, patch: patch)
        for key in patch.targetedKeys.subtracting(ExtendedImageEvidence.fields).sorted() {
            var actual: Any?
            if let name = tiffNames[key] { actual = tiff[name] }
            else if let name = exifNames[key] { actual = exif[name] }
            else if let name = ["latitude": "Latitude", "longitude": "Longitude", "altitude": "Altitude", "imageDirection": "ImgDirection"][key] {
                actual = gps[name]
                if let value = actual as? NSNumber {
                    let negative = key == "latitude" ? gps["LatitudeRef"] as? String == "S" : key == "longitude" ? gps["LongitudeRef"] as? String == "W" : key == "altitude" ? (gps["AltitudeRef"] as? NSNumber)?.intValue == 1 : false
                    actual = NSNumber(value: negative ? -value.doubleValue : value.doubleValue)
                }
            } else {
                checks.append(IntegrityCheck(name: "ImageIO target \(key)", status: .notChecked, detail: "This field is read back by the bounded TIFF reader; ImageIO does not expose its public tag in the supported mapping.")); continue
            }
            var matches = false
            if let target = patch.values[key] {
                if let number = target.number {
                    if let array = actual as? [NSNumber] { actual = array.first }
                    if let actual = actual as? NSNumber { matches = abs(actual.doubleValue - number) <= MetadataPatch.numericTolerance(for: key, value: number) }
                } else if let actual = actual as? String {
                    let trimmed = actual.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                    matches = key.lowercased().contains("date") ? actual == (try MetadataPatch.exifDate(target.text)) : (actual == target.text || trimmed == target.text)
                }
            } else { matches = actual == nil }
            let checkStatus: CheckStatus
            if matches {
                checkStatus = .passed
            } else if actual == nil && patch.values[key] != nil {
                if insertedEXIFVerified {
                    // Only a full raw proof can supply a value omitted from the ImageIO dictionary.
                    // A different value exposed by ImageIO remains a blocking contradiction.
                    checks.append(IntegrityCheck(name: "TIFF target \(key)", status: .passed,
                        detail: "Verified the new field bytes independently. ImageIO did not expose this field."))
                    continue
                }
                checkStatus = .notChecked
            } else {
                checkStatus = .failed
            }
            checks.append(IntegrityCheck(name: "ImageIO target \(key)", status: checkStatus, detail: checkStatus == .passed ? "Read the selected field through Apple's independent image metadata reader." : checkStatus == .notChecked ? "ImageIO reader omitted public dictionary mapping for \(key); verified via primary container parser." : "ImageIO readback differed from requested value."))
        }
        return checks
    }
    private static func hasNoAlternateTIFFText(_ bytes: Data) -> Bool {
        guard let tiff = try? ExifMetadataEditor.TIFF(bytes),
              let directories = try? tiff.allDirectories() else { return false }
        return !directories.values.contains { directory in
            directory.entries.contains { [0x02bc, 0x83bb, 0x8649, 0x014a].contains($0.tag) || $0.type == 13 }
        }
    }

    // HEIF may derive a byline from a TIFF artist. The item graph and XMP
    // checks remain independent of any dictionary-level comparison.
    private static func containsNoOtherTextStore(_ url: URL) -> Bool {
        guard (try? HEICMetadataWriter.canResolveDescriptiveMirrors(url)) == true,
              let bytes = try? HEICMetadataWriter.exif(url) else { return false }
        return hasNoAlternateTIFFText(bytes)
    }

    // ImageIO can expose TIFF ImageDescription as an IPTC caption, even
    // without a TIFF dictionary. Require the exact raw value, a single
    // source and (for PNG) the matching exposed PNG field.
    static func removingDerivedCaption(_ properties: [String: Any], url: URL, kind: MediaKind,
                                       inventory: JPEGInventory? = nil) -> [String: Any] {
        let key = kCGImagePropertyIPTCDictionary as String
        let caption = kCGImagePropertyIPTCCaptionAbstract as String
        guard var iptc = properties[key] as? [String: Any], let value = iptc[caption],
              kind == .png || (kind == .jpeg && inventory?.canResolveCaption == true),
              let layout = try? StillContainerMetadata.layout(url, kind: kind),
              !layout.competingMetadata, let exif = layout.exif, hasNoAlternateTIFFText(exif),
              let parsed = try? ExifMetadataEditor.inspect(exif),
              let text = parsed["description"], !text.isEmpty else { return properties }
        if kind == .png {
            guard let png = properties[kCGImagePropertyPNGDictionary as String] as? [String: Any],
                  let description = png["Description"] as? String,
                  description.utf8.elementsEqual(text.utf8) else { return properties }
        }
        let captions = (value as? String).map { [$0] } ?? (value as? [String]) ?? []
        guard captions.count == 1, captions[0].utf8.elementsEqual(text.utf8) else { return properties }
        if let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
           let other = tiff["ImageDescription"] {
            guard let original = other as? String, original.utf8.elementsEqual(text.utf8) else { return properties }
        }
        iptc.removeValue(forKey: caption)
        var result = properties
        if iptc.isEmpty { result.removeValue(forKey: key) } else { result[key] = iptc }
        return result
    }

    static func removingDerivedIPTC(_ properties: [String: Any], targeted: Set<String>,
                                     noAlternateStore: Bool) -> [String: Any] {
        let key = kCGImagePropertyIPTCDictionary as String
        guard noAlternateStore, let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
              var iptc = properties[key] as? [String: Any] else { return properties }
        let mirrors = [
            ("artist", "Artist", kCGImagePropertyIPTCByline as String),
            ("description", "ImageDescription", kCGImagePropertyIPTCCaptionAbstract as String),
            ("copyright", "Copyright", kCGImagePropertyIPTCCopyrightNotice as String)
        ]
        for (field, original, mirror) in mirrors where targeted.contains(field) {
            guard let text = tiff[original] as? String, !text.isEmpty else { continue }
            let values: [String]
            if let single = iptc[mirror] as? String { values = [single] }
            else if let array = iptc[mirror] as? [String] { values = array }
            else { continue }
            if values.count == 1, values[0].utf8.elementsEqual(text.utf8) {
                iptc.removeValue(forKey: mirror)
            }
        }
        var result = properties
        if iptc.isEmpty { result.removeValue(forKey: key) } else { result[key] = iptc }
        return result
    }

    private static func retainedImageProperties(_ url: URL, kind: MediaKind, metadataPatch: MetadataPatch,
                                                jpeg: JPEGInventory?) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { throw ProbeError.malformed("No image properties") }
        if metadataPatch.targetedKeys.contains("description") {
            properties = removingDerivedCaption(properties, url: url, kind: kind, inventory: jpeg)
        }
        if kind == .heic, properties[kCGImagePropertyIPTCDictionary as String] != nil,
           !metadataPatch.targetedKeys.isDisjoint(with: ["artist", "copyright", "description"]) {
            properties = removingDerivedIPTC(properties, targeted: metadataPatch.targetedKeys,
                                             noAlternateStore: containsNoOtherTextStore(url))
        }
        let tiffKeys = ["make": "Make", "model": "Model", "software": "Software", "hostComputer": "HostComputer", "modifyDate": "DateTime", "description": "ImageDescription", "artist": "Artist", "copyright": "Copyright", "title": "XPTitle", "keywords": "XPKeywords", "comments": "XPComment", "author": "XPAuthor", "rating": "Rating"]
        let exifKeys = ["lensMake": "LensMake", "lensModel": "LensModel", "iso": "ISOSpeedRatings", "exposureTime": "ExposureTime", "fNumber": "FNumber", "exposureCompensation": "ExposureBiasValue", "focalLength": "FocalLength", "focalLength35mm": "FocalLenIn35mmFilm", "meteringMode": "MeteringMode", "flash": "Flash", "whiteBalance": "WhiteBalance", "dateTimeOriginal": "DateTimeOriginal", "createDate": "DateTimeDigitized", "offsetTime": "OffsetTime", "offsetTimeOriginal": "OffsetTimeOriginal", "offsetTimeDigitized": "OffsetTimeDigitized"]
        let gpsKeys = ["latitude": ["Latitude", "LatitudeRef"], "longitude": ["Longitude", "LongitudeRef"], "altitude": ["Altitude", "AltitudeRef"], "imageDirection": ["ImgDirection", "ImgDirectionRef"]]
        for (dictionaryKey, mapping) in [(kCGImagePropertyTIFFDictionary as String, tiffKeys), (kCGImagePropertyExifDictionary as String, exifKeys)] {
            if var dictionary = properties[dictionaryKey] as? [String: Any] {
                for key in metadataPatch.targetedKeys { if let name = mapping[key] { dictionary.removeValue(forKey: name) } }
                if dictionary.isEmpty { properties.removeValue(forKey: dictionaryKey) } else { properties[dictionaryKey] = dictionary }
            }
        }
        if var gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any] {
            for key in metadataPatch.targetedKeys { for name in gpsKeys[key] ?? [] { gps.removeValue(forKey: name) } }
            // Introduced GPSVersionID identifies the schema, not capture data.
            if !metadataPatch.targetedKeys.isDisjoint(with: Set(gpsKeys.keys)) { gps.removeValue(forKey: kCGImagePropertyGPSVersion as String) }
            if gps.isEmpty { properties.removeValue(forKey: kCGImagePropertyGPSDictionary as String) } else { properties[kCGImagePropertyGPSDictionary as String] = gps }
        }
        // ImageIO mirrors selected TIFF fields into PNG even without text chunks.
        // pngFingerprint separately checks every non-eXIf byte, including real text.
        if kind == .png, var png = properties[kCGImagePropertyPNGDictionary as String] as? [String: Any] {
            let mirrors = ["software": kCGImagePropertyPNGSoftware as String, "artist": "Author",
                           "copyright": "Copyright", "description": "Description"]
            for key in metadataPatch.targetedKeys {
                if let name = mirrors[key] { png.removeValue(forKey: name) }
            }
            if png.isEmpty { properties.removeValue(forKey: kCGImagePropertyPNGDictionary as String) }
            else { properties[kCGImagePropertyPNGDictionary as String] = png }
        }
        return canonicalValue(properties)
    }

    static func videoStructureChecks(source: MediaInspection, output: MediaInspection) -> [IntegrityCheck] {
        let tracksMatch = source.structure["tracks"] == output.structure["tracks"] &&
            source.structure["trackTypes"] == output.structure["trackTypes"]
        let durationMatches = source.structure["duration"] == output.structure["duration"]
        return [
            IntegrityCheck(name: "video exposed track inventory", status: tracksMatch ? .passed : .failed,
                detail: "Source tracks/types: \(source.structure["tracks"] ?? "missing") / \(source.structure["trackTypes"] ?? "missing"); output: \(output.structure["tracks"] ?? "missing") / \(output.structure["trackTypes"] ?? "missing"). Independent of compressed sample support."),
            IntegrityCheck(name: "video exposed duration", status: durationMatches ? .passed : .failed,
                detail: "Source \(source.structure["duration"] ?? "missing"), output \(output.structure["duration"] ?? "missing"). Independent of compressed sample support.")
        ]
    }

    static func videoTrackReadbackStatus(_ perTrackResults: [CheckStatus], expectedTrackCount: Int) -> CheckStatus {
        if perTrackResults.contains(.failed) { return .failed }
        guard expectedTrackCount > 0, perTrackResults.count == expectedTrackCount,
              perTrackResults.allSatisfy({ $0 == .passed }) else { return .notChecked }
        return .passed
    }

    static func videoFingerprintFailureDetail(_ error: Error, taskIsCancelled: Bool) throws -> String {
        guard !taskIsCancelled, !(error is CancellationError) else { throw CancellationError() }
        if let probe = error as? ProbeError { return probe.localizedDescription }
        // Framework descriptions can contain sandbox paths or resource names.
        // These reports cross the Flutter channel, so retain only safe codes.
        let native = error as NSError
        let domains = [NSCocoaErrorDomain, NSOSStatusErrorDomain, "AVFoundationErrorDomain"]
        let domain = domains.contains(native.domain) ? native.domain : "other"
        return "Compressed sample inspection unavailable (\(domain), code \(native.code))"
    }

    private static func markerLabels(_ signatures: [String]) -> String {
        signatures.map { String($0.prefix(24)) }.joined(separator: ",")
    }

    private static func retainedMetadata(_ metadata: [String: String], patch: CameraPatch?) -> [String: String] {
        guard let patch else { return metadata }
        var retained = metadata
        let cameraKeys: Set<String> = [
            "make", "model",
            "com.apple.quicktime.make", "com.apple.quicktime.model",
            "mdta/com.apple.quicktime.make", "mdta/com.apple.quicktime.model",
            "quickTimeMetadata/com.apple.quicktime.make", "quickTimeMetadata/com.apple.quicktime.model",
            "quickTimeUserData/©mak", "quickTimeUserData/©mod",
            "quickTimeUserData/%A9mak", "quickTimeUserData/%A9mod",
            "commonIdentifier/make", "commonIdentifier/model",
            "common/make", "common/model",
            "©mak", "©mod", "%A9mak", "%A9mod",
            "udta/©mak", "udta/©mod", "udta/%A9mak", "udta/%A9mod",
            AVMetadataIdentifier.quickTimeMetadataMake.rawValue,
            AVMetadataIdentifier.quickTimeMetadataModel.rawValue
        ]
        for key in cameraKeys { retained.removeValue(forKey: key) }
        if patch.lens != nil {
            let lensKeys: Set<String> = [
                "lens", "lensModel",
                "com.apple.quicktime.camera.lens_model",
                "mdta/com.apple.quicktime.camera.lens_model",
                "quickTimeMetadata/com.apple.quicktime.camera.lens_model"
            ]
            for key in lensKeys { retained.removeValue(forKey: key) }
        }
        return retained
    }

    private static func retainedImageProperties(_ url: URL, patch: CameraPatch?) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { throw ProbeError.malformed("No image properties") }
        if patch != nil, var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFMake as String)
            tiff.removeValue(forKey: kCGImagePropertyTIFFModel as String)
            if tiff.isEmpty { properties.removeValue(forKey: kCGImagePropertyTIFFDictionary as String) }
            else { properties[kCGImagePropertyTIFFDictionary as String] = tiff }
        }
        if patch?.lens != nil, var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifLensModel as String)
            if exif.isEmpty { properties.removeValue(forKey: kCGImagePropertyExifDictionary as String) }
            else { properties[kCGImagePropertyExifDictionary as String] = exif }
        }
        return canonicalValue(properties)
    }

    private struct TrackFingerprint: Equatable {
        let hash: String
        let payloadBytes: Int64
        let sampleBuffers: Int
        let emptyMarkers: Int
    }

    private static func videoFingerprints(_ url: URL) async throws -> [TrackFingerprint] {
        let asset = MetadataEngine.stagedMovie(url)
        let tracks = try await asset.load(.tracks)
        guard tracks.count <= 64 else { throw ProbeError.unsupported("More than 64 tracks exceeds controlled-fixture bounds") }
        var fingerprints = [TrackFingerprint]()
        for track in tracks {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ProbeError.unsupported("Compressed reader unavailable for track \(track.trackID)") }
            reader.add(output)
            let range = try await track.load(.timeRange)
            let transform = try await track.load(.preferredTransform)
            let dimensions = try await track.load(.naturalSize)
            var digest = SHA256(), count = 0, emptyMarkers = 0
            var payloadBytes: Int64 = 0
            func update(_ string: String) { digest.update(data: Data((string + "\n").utf8)) }
            update(track.mediaType.rawValue)
            update(canonicalTime(range.start)); update(canonicalTime(range.duration))
            update("\(transform.a),\(transform.b),\(transform.c),\(transform.d),\(transform.tx),\(transform.ty)")
            update("\(dimensions.width),\(dimensions.height)")
            guard reader.startReading() else { throw reader.error ?? ProbeError.malformed("Cannot start compressed reader") }
            do {
                while let sample = output.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    count += 1
                    guard count <= 1_000_000 else { throw ProbeError.unsupported("Sample count exceeds controlled-fixture bounds") }
                    update("buffer \(count) samples \(CMSampleBufferGetNumSamples(sample))")
                    update(canonicalTime(CMSampleBufferGetPresentationTimeStamp(sample)))
                    update(canonicalTime(CMSampleBufferGetDecodeTimeStamp(sample)))
                    update(canonicalTime(CMSampleBufferGetDuration(sample)))
                    for index in 0..<CMSampleBufferGetNumSamples(sample) {
                        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
                        let code = CMSampleBufferGetSampleTimingInfo(sample, at: index, timingInfoOut: &timing)
                        guard code == noErr else { throw ProbeError.malformed("Cannot inspect sample timing: \(code)") }
                        update("\(CMSampleBufferGetSampleSize(sample, at: index)):\(canonicalTime(timing.presentationTimeStamp)):\(canonicalTime(timing.decodeTimeStamp)):\(canonicalTime(timing.duration))")
                    }
                    if let format = CMSampleBufferGetFormatDescription(sample) {
                        update("\(CMFormatDescriptionGetMediaType(format)):\(CMFormatDescriptionGetMediaSubType(format))")
                        if let extensions = CMFormatDescriptionGetExtensions(format) {
                            update(canonicalValue(extensions as NSDictionary))
                        } else { update("no format extensions") }
                    }
                    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) {
                        update(canonicalValue(attachments as NSArray))
                    }
                    if let block = CMSampleBufferGetDataBuffer(sample) {
                        let length = CMBlockBufferGetDataLength(block)
                        payloadBytes += Int64(length)
                        var offset = 0
                        while offset < length {
                            let amount = min(1_048_576, length - offset)
                            var bytes = Data(count: amount)
                            let status = bytes.withUnsafeMutableBytes { pointer in
                                CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: amount, destination: pointer.baseAddress!)
                            }
                            guard status == noErr else { throw ProbeError.malformed("Cannot inspect compressed sample bytes: \(status)") }
                            digest.update(data: bytes); offset += amount
                        }
                    } else {
                        let totalSize = CMSampleBufferGetTotalSampleSize(sample)
                        let hasImage = CMSampleBufferGetImageBuffer(sample) != nil
                        guard totalSize == 0, !hasImage else {
                            throw ProbeError.unsupported("Track \(track.trackID) sample \(count) lacks a compressed data block: count=\(CMSampleBufferGetNumSamples(sample)), totalSize=\(totalSize), imageBuffer=\(hasImage), mediaType=\(track.mediaType.rawValue). Decoded/opaque data cannot be certified.")
                        }
                        emptyMarkers += 1
                        update("empty-no-image-marker")
                    }
                }
                guard reader.status == .completed else { throw reader.error ?? ProbeError.malformed("Compressed reader did not complete") }
            } catch { reader.cancelReading(); throw error }
            if (track.mediaType == .video || track.mediaType == .audio), payloadBytes == 0,
               CMTimeCompare(range.duration, .zero) > 0 {
                throw ProbeError.unsupported("Track \(track.trackID) has positive duration but zero independently accessible encoded bytes (\(emptyMarkers) empty markers). Encoded preservation cannot be certified.")
            }
            update("total \(count)")
            fingerprints.append(TrackFingerprint(hash: digest.finalize().map { String(format: "%02x", $0) }.joined(), payloadBytes: payloadBytes, sampleBuffers: count, emptyMarkers: emptyMarkers))
        }
        return fingerprints
    }
}

/// Stable representation independent of NSDictionary iteration order.
func canonicalValue(_ value: Any) -> String {
    if let data = value as? Data { return "data:" + data.base64EncodedString() }
    if let dictionary = value as? [String: Any] {
        return "{" + dictionary.keys.sorted().map { "\($0.utf8.count):\($0)=\(canonicalValue(dictionary[$0]!))" }.joined(separator: ";") + "}"
    }
    if let array = value as? [Any] { return "[" + array.map(canonicalValue).joined(separator: ";") + "]" }
    if let string = value as? String { return "s\(string.utf8.count):\(string)" }
    if let number = value as? NSNumber { return "n\(String(cString: number.objCType)):\(number.stringValue)" }
    return "\(type(of: value)):\(String(describing: value))"
}
