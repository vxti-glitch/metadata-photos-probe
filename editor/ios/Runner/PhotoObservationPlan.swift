// Swift 5 · PhotoObservationPlan.swift · iOS 17 · original resource roles, no library identifiers
import Photos
import UniformTypeIdentifiers

struct PhotoObservationPlan {
    struct Part {
        let index: Int
        let image: Bool
        let role: String
    }
    let parts: [Part]
    private let attributes: [String]
    private let resourceCount: Int
    private let alternates: Int
    private let adjusted: Bool

    init(video: Bool, subtypes: PHAssetMediaSubtype, types: [PHAssetResourceType]) throws {
        let paired = subtypes.contains(.photoLive) || types.contains(.pairedVideo) || types.contains(.fullSizePairedVideo)
        func part(_ type: PHAssetResourceType, image: Bool, role: String) throws -> Part {
            let candidates = types.indices.filter { types[$0] == type }
            guard candidates.count == 1, let index = candidates.first else {
                if paired { throw ReadOnlyIssue.missingPair }
                throw ImportIssue.noOriginal
            }
            return Part(index: index, image: image, role: role)
        }
        if paired {
            guard !video else { throw ReadOnlyIssue.missingPair }
            parts = try [
                part(.photo, image: true, role: "Live Photo · Still"),
                part(.pairedVideo, image: false, role: "Live Photo · Motion")
            ]
        } else if video {
            parts = [try part(.video, image: false, role: "Original video")]
        } else {
            parts = [try part(.photo, image: true, role: "Original photo")]
        }
        let labels: [(PHAssetMediaSubtype, String)] = [
            (.photoHDR, "HDR photo"), (.photoDepthEffect, "Depth effect"), (.photoScreenshot, "Screenshot"),
            (.photoPanorama, "Panorama"), (.videoCinematic, "Cinematic"), (.videoHighFrameRate, "High frame rate"),
            (.videoTimelapse, "Time-lapse"), (.videoScreenRecording, "Screen recording")
        ]
        attributes = labels.compactMap { subtypes.contains($0.0) ? $0.1 : nil }
        resourceCount = types.count
        alternates = types.filter { $0 == .alternatePhoto }.count
        adjusted = types.contains(.adjustmentData) || types.contains(.fullSizePhoto)
            || types.contains(.fullSizeVideo) || types.contains(.fullSizePairedVideo)
    }

    func report(for part: Part) -> InspectionReport {
        var report = InspectionReport()
        report.add("Photos library", "Component", part.role)
        report.add("Photos library", "Asset resources", String(resourceCount))
        if !attributes.isEmpty { report.add("Photos library", "Library flags", attributes.joined(separator: ", ")) }
        if alternates > 0 { report.add("Photos library", "Alternate photos not inspected", String(alternates)) }
        if adjusted { report.add("Photos library", "Adjustments", "Original resources shown without edits") }
        return report
    }
}

extension NativeSessionStore {
    /// One selected asset, at most two original components. Release each
    /// private staged file before asking iCloud for another one.
    func observePhoto(_ identifier: String?,
                      report: @escaping @Sendable (Int, Int, ImportStep) -> Void) async throws -> [FileObservation] {
        try Task.checkCancellation()
        try await authorize()
        guard let identifier, Self.canReadPhotos,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { throw NativeMediaError.permission }
        guard asset.mediaType == .image || asset.mediaType == .video else { throw ReadOnlyIssue.unreadable }
        let resources = PHAssetResource.assetResources(for: asset)
        let plan = try PhotoObservationPlan(video: asset.mediaType == .video,
                                            subtypes: asset.mediaSubtypes, types: resources.map(\.type))
        var results = [FileObservation]()
        let total = plan.parts.count
        for (position, part) in plan.parts.enumerated() {
            try Task.checkCancellation()
            guard Self.canReadPhotos else { throw NativeMediaError.permission }
            let resource = resources[part.index]
            let feedback: ImportFeedback = { phase, fraction in
                report(position + 1, total, ImportStep(phase, fraction))
            }
            let suffix = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "media"
            let scratch = try InspectionScratch(suffix: suffix)
            defer { scratch.close() }
            try await copyPhotoResource(resource, to: scratch.sample, progress: feedback)
            let observation = try await observeStaged(scratch, filename: resource.originalFilename,
                                                      initial: plan.report(for: part), progress: feedback)
            guard observation.image == part.image else { throw ReadOnlyIssue.unreadable }
            results.append(observation)
        }
        try Task.checkCancellation()
        guard Self.canReadPhotos,
              PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).count == 1 else {
            throw NativeMediaError.permission
        }
        return results
    }

    private static var canReadPhotos: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }
}
