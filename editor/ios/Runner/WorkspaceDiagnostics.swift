// Swift 5 · WorkspaceDiagnostics.swift · iOS 17 · explicit support and update checks
import Foundation
import UIKit
import Photos
import CoreLocation
import ProbeCore

/// This client never sees the license service, other than the already pinned PUBLIC key.
/// A successful diagnostic cannot issue, extend, or restore a grant.
enum SupportNetwork {
    static let update = URL(string: "https://zlarp.com/apps/metadata-editor/update")!
    private static let keyURL = URL(string: "https://zlarp.com/api/license/public-key")!
    private static let releaseURL = URL(string: "https://api.github.com/repos/vxti-glitch/metadata-photos-probe/releases/latest")!
    private static let limit = 65_536

    private static func fetch(_ url: URL) async throws -> (Int, Data) {
        #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
        // Entire isolated scheme is offline for support requests. Exercise
        // production parsers and the real storage/permission/engine checks.
        return try SimulatorSupport.response(url, key: keyURL, release: releaseURL)
        #else
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: ZlarpNoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("MetadataEditor", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, raw) = try await session.bytes(for: request)
        return try await read(bytes, response: raw, expected: url)
        #endif
    }

    static func read(_ bytes: URLSession.AsyncBytes, response raw: URLResponse, expected url: URL) async throws -> (Int, Data) {
        guard let response = raw as? HTTPURLResponse, response.url == url else {
            throw URLError(.badServerResponse)
        }
        guard response.statusCode == 200 else { return (response.statusCode, Data()) }
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (response.statusCode, data)
    }

    static func connection(status: Int, bytes: Data) -> String {
        guard status == 200 else { return status == 429 ? "limited" : "unavailable" }
        struct PublicKey: Decodable { let alg: String; let pem: String }
        guard bytes.count <= limit, let key = try? JSONDecoder().decode(PublicKey.self, from: bytes),
              key.alg == "EdDSA" else { return "unexpected" }
        let lines = key.pem.split(whereSeparator: { $0.isNewline })
        guard lines.count >= 3, lines.first == "-----BEGIN PUBLIC KEY-----",
              lines.last == "-----END PUBLIC KEY-----" else { return "unexpected" }
        let expected = "MCowBQYDK2VwAyEA" + ZlarpLicenseConfiguration.publicKey.base64EncodedString()
        return lines.dropFirst().dropLast().joined() == expected ? "reachable" : "keyChanged"
    }

    static func checkService() async -> String {
        do {
            let (status, data) = try await fetch(keyURL)
            return connection(status: status, bytes: data)
        } catch { return unavailable(error) }
    }

    static func unavailable(_ error: Error) -> String {
        guard let transport = error as? URLError else { return "unavailable" }
        switch transport.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "offline"
        case .timedOut: return "timeout"
        case .badServerResponse, .dataLengthExceedsMaximum: return "unexpected"
        default: return "unavailable"
        }
    }

    static func release(status: Int, bytes: Data) -> [String: Any] {
        struct Marker: Decodable { let tag_name: String; let draft: Bool; let prerelease: Bool }
        if status == 404 { return ["state": "missing"] }
        if status == 429 || status == 403 { return ["state": "limited"] }
        guard status == 200, bytes.count <= limit,
              let marker = try? JSONDecoder().decode(Marker.self, from: bytes),
              !marker.draft, !marker.prerelease, marker.tag_name.hasPrefix("metadata-editor-ios-v") else {
            return ["state": "unavailable"]
        }
        let tag = String(marker.tag_name.dropFirst("metadata-editor-ios-v".count))
        guard let match = tag.range(of: #"^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}\+[1-9][0-9]{0,8}$"#,
                                    options: .regularExpression), match == tag.startIndex..<tag.endIndex else {
            return ["state": "unavailable"]
        }
        // Neither a download URL nor any free text may come from this feed.
        return ["state": "published", "tag": tag]
    }

    static func latest() async -> [String: Any] {
        do {
            let (status, data) = try await fetch(releaseURL)
            return release(status: status, bytes: data)
        } catch { return ["state": "unavailable"] }
    }
}

@MainActor
enum WorkspaceDiagnostics {
    private static func photos(_ access: PHAccessLevel) -> String {
        switch PHPhotoLibrary.authorizationStatus(for: access) {
        case .notDetermined: return "notAsked"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorized: return "allowed"
        case .limited: return "limited"
        @unknown default: return "unknown"
        }
    }

    private static func location() -> String {
        switch CLLocationManager().authorizationStatus {
        case .notDetermined: return "notAsked"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorizedAlways, .authorizedWhenInUse: return "allowed"
        @unknown default: return "unknown"
        }
    }

    static func run(store: NativeSessionStore) async -> [String: Any] {
        async let service = SupportNetwork.checkService()
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).jpegData(withCompressionQuality: 0.95) { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
        var info = await store.localChecks(sample: sample)
        info["ios"] = UIDevice.current.systemVersion
        info["model"] = NativeMediaBridge.detectHostDevice()["model"] ?? "iPhone"
        info["app"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        info["build"] = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        info["photos"] = photos(.readWrite)
        info["additions"] = photos(.addOnly)
        info["location"] = location()
        info["formats"] = MediaKind.allCases.filter { !MetadataPatch.supportedKeys(for: $0).isEmpty }.map(\.rawValue).sorted()
        info["connection"] = await service
        return info
    }
}

extension NativeSessionStore {
    /// All test bytes are generated inside the app. No selected media or file names are read here.
    func localChecks(sample: Data) async -> [String: Any] {
        var status: [String: Any] = ["storage": "failed", "engine": "skipped", "ledger": "locked"]
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.resolvingSymlinksInPath()
        if let available = try? temporary.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            status["available"] = available // Settings display only. Omitted from all reports.
        }
        let folder = temporary.appendingPathComponent("Check-\(UUID().uuidString)", isDirectory: true)
        let source = folder.appendingPathComponent("sample.jpg")
        let output = folder.appendingPathComponent("copy.jpg")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
        } catch { return status }
        defer { try? fm.removeItem(at: folder) }
        do {
            guard !sample.isEmpty, sample.count < 1_048_576 else { return status }
            try sample.write(to: source, options: [.withoutOverwriting, .completeFileProtection])
            guard try Data(contentsOf: source) == sample else { return status }
            status["storage"] = "ready"
        } catch { return status }
        do { try await authorize() } catch { return status }
        if let ledger {
            do { try ledger.check(); status["ledger"] = "ready" }
            catch { status["ledger"] = "failed" }
        } else { status["ledger"] = "notOpen" }
        do {
            let patch = MetadataPatch(values: ["make": .string("Apple")], removals: [])
            let result = try await MetadataEngine.processMetadataPatch(source: source, output: output, patch: patch,
                                                                       integrityPolicy: .allowAdditionalMetadataChanges)
            let readback = try await MetadataEngine.inspect(output)
            try patch.validateReadback(readback)
            guard result.integrity.status != .mismatch, !result.integrity.checks.isEmpty,
                  !result.integrity.checks.contains(where: { $0.status == .failed }),
                  try Data(contentsOf: source) == sample else { throw NativeMediaError.processing }
            status["engine"] = "ready"
        } catch { status["engine"] = "failed" }
        return status
    }
}
