import Foundation
import CryptoKit
import Security
import CoreFoundation

enum ZlarpLicenseConfiguration {
    static let app = "metadata-editor"
    static let endpoint = URL(string: "https://zlarp.com/api/license/verify")!
    // Pinned Zlarp Ed25519 public key; this is public verification material.
    static let publicKey = Data(base64Encoded: "V/bkaVCVHW97GQW9ACZIcOh0MJTBx+qY56gpYenjkyk=")!
}

protocol ZlarpLicenseStorage {
    func load() throws -> Data?
    func save(_ data: Data) throws
    func delete() throws
}

struct ZlarpKeychainStorage: ZlarpLicenseStorage {
    private let account: String

    init(account: String = "license-v1") {
        self.account = account
    }

    private static func requireSuccess(_ code: OSStatus) throws {
        switch code {
        case errSecSuccess: return
        case errSecInteractionNotAllowed: throw LicenseFailure.locked
        case errSecMissingEntitlement: throw LicenseFailure.signing
        default: throw LicenseFailure.storage
        }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.vxtiglitch.metadataeditor.zlarp",
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
    func load() throws -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let code = SecItemCopyMatching(lookup as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        try Self.requireSuccess(code)
        guard let data = result as? Data else { throw LicenseFailure.storage }
        return data
    }
    func save(_ data: Data) throws {
        let code = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if code == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            try Self.requireSuccess(SecItemAdd(item as CFDictionary, nil))
        } else {
            try Self.requireSuccess(code)
        }
    }
    func delete() throws {
        let code = SecItemDelete(query as CFDictionary)
        if code != errSecItemNotFound { try Self.requireSuccess(code) }
    }
}

enum LicenseFailure: Error { case storage, locked, signing, invalidToken, invalidResponse }

final class ZlarpNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

// Both the idle wait and the entire transfer are bounded. Do not collect a
// response into unbounded Data before inspecting its size.
enum LicenseNetwork {
    static let responseLimit = 65_536
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        return configuration
    }

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: configuration(), delegate: ZlarpNoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        return try await read(bytes, response: response)
    }

    static func read(_ bytes: URLSession.AsyncBytes, response: URLResponse) async throws -> (Data, HTTPURLResponse) {
        guard let http = response as? HTTPURLResponse, http.url == ZlarpLicenseConfiguration.endpoint,
              http.expectedContentLength <= responseLimit else { throw LicenseFailure.invalidResponse }
        var result = Data()
        for try await byte in bytes {
            guard result.count < responseLimit else { throw LicenseFailure.invalidResponse }
            result.append(byte)
        }
        return (result, http)
    }
}

/// No credential or token is exposed through the Flutter status dictionary.
@MainActor
final class ZlarpLicenseService {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
    static let shared = SimulatorProvider.service()
    #else
    static let shared = ZlarpLicenseService()
    #endif
    private struct Record: Codable {
        var device: String
        var key: String?
        var token: String?
        var nonce: String?
        var lastSeen: Double?
        var verifiedAt: Double?
        var nextAttempt: Double?
        var deferredReason: String?
    }
    private let storage: ZlarpLicenseStorage
    private let transport: Transport
    private let now: () -> Date
    private let publicKey: Data
    private var record: Record?
    private var reason = "activation_required"
    private var retryUntil: Date?
    private var refreshing = false
    private var generation = UUID()
    private var discardPreviousGrant = false
    private var pendingClear = false

    init(storage: ZlarpLicenseStorage = ZlarpKeychainStorage(),
         now: @escaping () -> Date = Date.init,
         publicKey: Data = ZlarpLicenseConfiguration.publicKey,
         transport: @escaping Transport = { request in try await LicenseNetwork.send(request) }) {
        self.storage = storage; self.now = now; self.publicKey = publicKey; self.transport = transport
        loadIdentity()
    }

    private func storageUnavailable(_ failure: Error) {
        record = nil
        switch failure {
        case LicenseFailure.locked: reason = "protected_data"
        case LicenseFailure.signing: reason = "installation_identity"
        default: reason = "secure_storage_unavailable"
        }
    }

    private func loadIdentity() {
        guard record == nil else { return }
        do {
            if let data = try storage.load() {
                guard !data.isEmpty, data.count < 131072 else { throw LicenseFailure.storage }
                record = try JSONDecoder().decode(Record.self, from: data)
                guard let device = record?.device, UUID(uuidString: device) != nil else { throw LicenseFailure.storage }
                if discardPreviousGrant || pendingClear {
                    record?.nonce = nil; record?.token = nil; record?.verifiedAt = nil
                    if pendingClear { record?.key = nil }
                    try persist()
                    discardPreviousGrant = false; pendingClear = false
                }
                if let retry = record?.nextAttempt, retry.isFinite, retry > now().timeIntervalSince1970 {
                    retryUntil = Date(timeIntervalSince1970: retry)
                    reason = record?.deferredReason ?? "temporarily_unavailable"
                } else { reason = "activation_required" }
            } else {
                record = Record(device: UUID().uuidString, lastSeen: now().timeIntervalSince1970)
                try persist()
            }
        } catch { storageUnavailable(error) }
    }

    var allowsAccess: Bool { validExpiry() != nil }
    var status: [String: Any] {
        let expiry = validExpiry()
        var result: [String: Any] = ["allowed": expiry != nil,
                                    "reason": expiry != nil ? (reason == "active" ? "active" : "offline") :
                                        (record?.token != nil ? "expired" : reason)]
        if let expiry { result["expiresAt"] = expiry }
        if let verified = record?.verifiedAt { result["verifiedAt"] = verified }
        if let token = record?.token, !token.isEmpty, expiry == nil,
           now().timeIntervalSince1970 < (record?.lastSeen ?? 0) - 5 { result["reason"] = "clock_changed" }
        result["hasStoredKey"] = record?.key != nil
        if let condition = record?.deferredReason, let retryUntil, retryUntil > now() { result["condition"] = condition }
        if let retryUntil { result["retryAfterSeconds"] = max(0, retryUntil.timeIntervalSince(now())) }
        return result
    }

    func clear() -> [String: Any] {
        generation = UUID()
        // Keep the stable per-install device identity across account changes.
        pendingClear = true
        if record == nil { loadIdentity() }
        guard record != nil else { return status }
        record?.key = nil; record?.token = nil; record?.nonce = nil; record?.verifiedAt = nil
        reason = "activation_required"
        do { try persist(); pendingClear = false } catch { storageUnavailable(error) }
        return status
    }

    func refresh(key: String? = nil) async -> [String: Any] {
        guard !refreshing else {
            if key != nil {
                _ = clear()
                if record != nil { reason = "verification_in_progress" }
                return status
            }
            // The UI may have reached its deadline while the first submission
            // is still pending. A keyless retry must not ask for the key again.
            var current = status
            if current["allowed"] as? Bool == false, current["hasStoredKey"] as? Bool == true {
                current["reason"] = "verification_in_progress"
            }
            return current
        }
        loadIdentity()
        guard record != nil else { return status }
        if let key {
            let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.utf8.count <= 256 else {
                _ = clear()
                if record != nil { reason = "invalid_key" }
                return status
            }
            if clean != record?.key {
                // Invalidate the previous account before submitting another key.
                // Server backoff applies to this client even when the key changes.
                generation = UUID()
                record?.key = clean; record?.token = nil; record?.nonce = nil; record?.verifiedAt = nil
                do { try persist() } catch { discardPreviousGrant = true; storageUnavailable(error); return status }
            }
        }
        guard let key = record?.key, let device = record?.device else { reason = "activation_required"; return status }
        if let retryUntil, retryUntil > now() {
            let savedAccess = allowsAccess
            guard record != nil else { return status }
            reason = savedAccess ? "offline" : (record?.deferredReason ?? "temporarily_unavailable")
            return status
        }
        retryUntil = nil; record?.nextAttempt = nil; record?.deferredReason = nil
        refreshing = true
        defer { refreshing = false }
        let current = generation
        let nonce = UUID().uuidString
        var request = URLRequest(url: ZlarpLicenseConfiguration.endpoint)
        request.httpMethod = "POST"; request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["key": key, "app": ZlarpLicenseConfiguration.app, "device": device, "nonce": nonce])
        do {
            let (data, response) = try await transport(request)
            guard current == generation else { return status }
            guard data.count <= LicenseNetwork.responseLimit, response.url == request.url else {
                throw LicenseFailure.invalidResponse
            }
            if response.statusCode == 429 || response.statusCode == 503 {
                let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let reported = payload?["reason"] as? String
                let delay = Self.retryDelay(response.value(forHTTPHeaderField: "Retry-After"), now: now())
                if response.statusCode == 429 {
                    backoff("rate_limited", seconds: delay)
                } else if reported == "try_again" {
                    backoff("temporarily_unavailable", seconds: delay)
                } else {
                    let cause = reported == "not_configured" ? "not_configured" : "temporarily_unavailable"
                    try invalidate(reason: cause)
                    backoff(cause, seconds: delay)
                }
                return status
            }
            guard response.statusCode == 200 else {
                let body = data.count <= 65536 ? (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) : nil
                let reported = body?["reason"] as? String
                let refusalReasons = ["invalid_key", "not_entitled", "device_limit", "unavailable"]
                if response.statusCode == 403, let reported, refusalReasons.contains(reported) {
                    try invalidate(reason: reported)
                } else {
                    try invalidate(reason: response.statusCode == 400 ? "bad_request" : "verification_failed")
                }
                return status
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ok = json["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
                  let token = json["token"] as? String else { throw LicenseFailure.invalidResponse }
            _ = try verify(token: token, device: device, nonce: nonce)
            record?.token = token; record?.nonce = nonce
            let lastSeen = max(record?.lastSeen ?? 0, now().timeIntervalSince1970)
            record?.lastSeen = lastSeen
            record?.verifiedAt = now().timeIntervalSince1970
            do { try persist() }
            catch { discardPreviousGrant = true; storageUnavailable(error); return status }
            reason = "active"; retryUntil = nil
        } catch let error as URLError {
            guard current == generation else { return status }
            // Only connectivity errors permit a still-authentic, unexpired lease.
            let connectivity: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .timedOut,
                                                .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                                                .internationalRoamingOff, .dataNotAllowed]
            if connectivity.contains(error.code) {
                backoff(error.code == .timedOut ? "timeout" : "connection_required", seconds: 30)
            } else { try? invalidate(reason: "verification_failed") }
        } catch {
            guard current == generation, record != nil else { return status }
            do { try invalidate(reason: "verification_failed") }
            catch { storageUnavailable(error) }
        }
        return status
    }

    static func retryDelay(_ header: String?, now: Date) -> TimeInterval {
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty else { return 60 }
        if header.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = Double(header), seconds.isFinite {
            return max(1, min(seconds, 86_400 * 365))
        }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        if let retry = date.date(from: header) { return max(1, min(retry.timeIntervalSince(now), 86_400 * 365)) }
        return 60
    }

    private func backoff(_ cause: String, seconds: Double) {
        retryUntil = now().addingTimeInterval(seconds)
        record?.nextAttempt = retryUntil?.timeIntervalSince1970
        record?.deferredReason = cause
        // Checking an older grant can persist its clock and encounter a locked Keychain.
        let savedAccess = allowsAccess
        guard record != nil else { return }
        reason = savedAccess ? "offline" : cause
        do { try persist() } catch { storageUnavailable(error) }
    }

    private func persist() throws {
        guard let record else { throw LicenseFailure.storage }
        try storage.save(JSONEncoder().encode(record))
    }
    private func invalidate(reason: String) throws {
        record?.token = nil; record?.nonce = nil; self.reason = reason
        do { try persist() } catch {
            discardPreviousGrant = true; storageUnavailable(error); throw error
        }
    }
    private func validExpiry() -> Double? {
        guard let saved = record, saved.key != nil, let token = saved.token, let nonce = saved.nonce else { return nil }
        let instant = now().timeIntervalSince1970
        guard instant >= (saved.lastSeen ?? instant) - 5,
              let expiry = try? verify(token: token, device: saved.device, nonce: nonce) else { return nil }
        if instant - (saved.lastSeen ?? 0) >= 60 {
            record?.lastSeen = instant
            do { try persist() } catch { storageUnavailable(error); return nil }
        }
        return expiry
    }
    private func verify(token: String, device: String, nonce: String) throws -> Double {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, token.utf8.count <= 32768,
              let headerData = Self.decode(String(parts[0])), let claimsData = Self.decode(String(parts[1])),
              let signature = Self.decode(String(parts[2])), signature.count == 64,
              let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] as? String == "EdDSA", header["crit"] == nil,
              let claims = try JSONSerialization.jsonObject(with: claimsData) as? [String: Any],
              claims["iss"] as? String == "zlarp", claims["aud"] as? String == ZlarpLicenseConfiguration.app,
              claims["dev"] as? String == device, claims["nonce"] as? String == nonce,
              claims["ent"] as? String == "active",
              let exp = claims["exp"] as? NSNumber, CFGetTypeID(exp) != CFBooleanGetTypeID(),
              exp.doubleValue.isFinite, exp.doubleValue > now().timeIntervalSince1970 else { throw LicenseFailure.invalidToken }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        guard key.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)) else { throw LicenseFailure.invalidToken }
        if let raw = claims["nbf"] {
            guard let nbf = raw as? NSNumber, CFGetTypeID(nbf) != CFBooleanGetTypeID(),
                  nbf.doubleValue.isFinite, nbf.doubleValue <= now().timeIntervalSince1970 else { throw LicenseFailure.invalidToken }
        }
        return exp.doubleValue
    }
    private static func decode(_ value: String) -> Data? {
        guard !value.isEmpty, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
    }
}
