import Foundation
import XCTest
import CryptoKit
@testable import Runner

private final class MemoryLicenseStorage: ZlarpLicenseStorage {
    var data: Data?
    var fails = false
    var writeFailure: LicenseFailure?
    func load() throws -> Data? { if fails { throw LicenseFailure.storage }; return data }
    func save(_ data: Data) throws {
        if let writeFailure { throw writeFailure }
        if fails { throw LicenseFailure.storage }
        self.data = data
    }
    func delete() throws { data = nil }
}

#if targetEnvironment(simulator)
// Real verification of a test lease. The signer, clock and storage never enter Runner.
@MainActor
func editorTestLicense() async throws -> ZlarpLicenseService {
    let signing = Curve25519.Signing.PrivateKey()
    let now = Date()
    let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { now },
                                      publicKey: signing.publicKey.rawRepresentation) { request in
        guard let body = request.httpBody,
              let sent = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let device = sent["device"], let nonce = sent["nonce"] else { throw LicenseFailure.invalidResponse }
        func part(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let expires = Int(now.timeIntervalSince1970) + 3600
        let claims: [String: Any] = ["iss": "zlarp", "aud": "metadata-editor", "ent": "active",
                                    "dev": device, "nonce": nonce, "exp": expires]
        let header = part(try JSONSerialization.data(withJSONObject: ["alg": "EdDSA", "typ": "JWT"]))
        let payload = part(try JSONSerialization.data(withJSONObject: claims))
        let input = header + "." + payload
        let token = input + "." + part(try signing.signature(for: Data(input.utf8)))
        let response = try XCTUnwrap(HTTPURLResponse(url: ZlarpLicenseConfiguration.endpoint,
            statusCode: 200, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: ["ok": true, "token": token, "expires_at": expires]), response)
    }
    _ = await service.refresh(key: "test-only")
    return service
}
#endif

@MainActor
final class ZlarpLicenseTests: XCTestCase {
    private let clock = Date(timeIntervalSince1970: 2_000_000_000)
    private func response(_ status: Int = 200, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: ZlarpLicenseConfiguration.endpoint, statusCode: status, httpVersion: nil, headerFields: headers)!
    }
    private func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private func lease(_ request: URLRequest, signing: Curve25519.Signing.PrivateKey,
                       change: ([String: Any]) -> [String: Any] = { $0 }, algorithm: String = "EdDSA") throws -> Data {
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let header = encode(try JSONSerialization.data(withJSONObject: ["alg": algorithm, "typ": "JWT"]))
        let claims = change(["iss": "zlarp", "aud": "metadata-editor", "ent": "active",
                             "dev": sent["device"]!, "nonce": sent["nonce"]!,
                             "exp": clock.timeIntervalSince1970 + 3600])
        let payload = encode(try JSONSerialization.data(withJSONObject: claims))
        let body = "\(header).\(payload)"
        let token = "\(body).\(encode(try signing.signature(for: Data(body.utf8))))"
        return try JSONSerialization.data(withJSONObject: ["ok": true, "token": token, "expires_at": clock.timeIntervalSince1970 + 3600])
    }

    func testKeychainRoundTripAndColdIdentityWithoutNetwork() throws {
        // Isolate this test from the host installation and any personal data.
        let account = "test-" + UUID().uuidString
        let storage = ZlarpKeychainStorage(account: account)
        defer { try? storage.delete() }
        XCTAssertNil(try storage.load())
        let first = ZlarpLicenseService(storage: storage)
        XCTAssertEqual(first.status["reason"] as? String, "activation_required")
        XCTAssertFalse(first.allowsAccess)
        let persisted = try XCTUnwrap(storage.load())
        let reopened = ZlarpKeychainStorage(account: account)
        let second = ZlarpLicenseService(storage: reopened)
        XCTAssertFalse(second.allowsAccess)
        XCTAssertEqual(try reopened.load(), persisted)
        try reopened.save(Data([1, 2, 3]))
        XCTAssertEqual(try storage.load(), Data([1, 2, 3]))
        try reopened.delete()
        XCTAssertNil(try storage.load())
    }

    func testWriteErrorsKeepSpecificRecoveryAdviceWithoutNetworkRequests() async throws {
        for (failure, reason) in [(LicenseFailure.locked,"protected_data"),
                                  (LicenseFailure.signing,"installation_identity"),
                                  (LicenseFailure.storage,"secure_storage_unavailable")] {
            let storage = MemoryLicenseStorage()
            let service = ZlarpLicenseService(storage: storage, transport: { _ in
                XCTFail("An unpersisted account cannot start a request")
                throw LicenseFailure.invalidResponse
            })
            let stable = storage.data
            storage.writeFailure = failure
            let afterWrite = await service.refresh(key: "test-only")
            XCTAssertEqual(afterWrite["reason"] as? String, reason)
            XCTAssertFalse(service.allowsAccess)
            XCTAssertEqual(storage.data, stable)
            storage.writeFailure = nil
            let reset = await service.refresh()
            XCTAssertEqual(reset["reason"] as? String, "activation_required")
            XCTAssertEqual(reset["allowed"] as? Bool, false)
        }
    }

    func testValidSignatureActivatesAndRequestContainsOnlyLicenseBindingFields() async throws {
        let signing = Curve25519.Signing.PrivateKey()
        let storage = MemoryLicenseStorage()
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            XCTAssertEqual(request.url, ZlarpLicenseConfiguration.endpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(Set(sent.keys), Set(["key", "app", "device", "nonce"]))
            XCTAssertEqual(sent["key"] as? String, "test-key")
            XCTAssertEqual(sent["app"] as? String, "metadata-editor")
            return (try self.lease(request, signing: signing), self.response())
        }
        let state = await service.refresh(key: "test-key")
        XCTAssertEqual(state["allowed"] as? Bool, true)
        XCTAssertEqual(state["reason"] as? String, "active")
        XCTAssertTrue(service.allowsAccess)
        XCTAssertNil(state["key"]); XCTAssertNil(state["token"]); XCTAssertNil(state["device"])
    }

    func testWrongSignatureCannotActivate() async throws {
        let pinned = Curve25519.Signing.PrivateKey(), impostor = Curve25519.Signing.PrivateKey()
        let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { self.clock }, publicKey: pinned.publicKey.rawRepresentation) {
            (try self.lease($0, signing: impostor), self.response())
        }
        _ = await service.refresh(key: "test-key")
        XCTAssertFalse(service.allowsAccess)
        XCTAssertEqual(service.status["reason"] as? String, "verification_failed")
    }

    func testEveryRequiredClaimIsValidatedIncludingBooleanExpiry() async throws {
        let signing = Curve25519.Signing.PrivateKey()
        let changes: [(String, Any)] = [("iss", "other"), ("aud", "other"), ("ent", "inactive"),
                                        ("dev", UUID().uuidString), ("nonce", "replay"),
                                        ("exp", clock.timeIntervalSince1970), ("exp", true),
                                        ("nbf", true), ("nbf", "tomorrow"), ("nbf", clock.timeIntervalSince1970 + 10)]
        for (field, value) in changes {
            let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
                (try self.lease(request, signing: signing, change: { original in
                    var changed = original; changed[field] = value; return changed
                }), self.response())
            }
            _ = await service.refresh(key: "test-key")
            XCTAssertFalse(service.allowsAccess, "Accepted invalid claim \(field)")
        }
    }

    func testWrongAlgorithmAndMalformedResponseFailClosed() async throws {
        let signing = Curve25519.Signing.PrivateKey()
        for malformed in [false, true] {
            let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
                let data = malformed ? Data("not-json".utf8) : (try self.lease(request, signing: signing, algorithm: "none"))
                return (data, self.response())
            }
            _ = await service.refresh(key: "test-key")
            XCTAssertFalse(service.allowsAccess)
        }
    }

    func testAuthenticCachePermitsOfflineUseOnlyUntilExpiry() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) {
            (try self.lease($0, signing: signing), self.response())
        }
        _ = await service.refresh(key: "test-key")
        var time = clock
        let offline = ZlarpLicenseService(storage: storage, now: { time }, publicKey: signing.publicKey.rawRepresentation) { _ in
            throw URLError(.notConnectedToInternet)
        }
        _ = await offline.refresh()
        XCTAssertTrue(offline.allowsAccess)
        XCTAssertEqual(offline.status["reason"] as? String, "offline")
        time = clock.addingTimeInterval(3600)
        XCTAssertFalse(offline.allowsAccess)
        XCTAssertEqual(offline.status["reason"] as? String, "expired")
    }

    func testRefusalRevokesCacheAndPersistsAcrossLaunches() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var refuse = false
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            if refuse { return (Data("{\"reason\":\"device_limit\"}".utf8), self.response(403)) }
            return (try self.lease(request, signing: signing), self.response())
        }
        _ = await service.refresh(key: "test-key")
        refuse = true
        _ = await service.refresh()
        XCTAssertFalse(service.allowsAccess)
        XCTAssertEqual(service.status["reason"] as? String, "device_limit")
        let recovered = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation)
        XCTAssertFalse(recovered.allowsAccess)
    }

    func testNewAccountCannotReuseOldAccountsCachedLeaseOnConnectionFailure() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var offline = false
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            if offline { throw URLError(.notConnectedToInternet) }
            return (try self.lease(request, signing: signing), self.response())
        }
        _ = await service.refresh(key: "first-key")
        offline = true
        _ = await service.refresh(key: "different-key")
        XCTAssertFalse(service.allowsAccess)
    }

    func testRateLimitUsesValidCacheAndBackoffWithoutCallingTransportAgain() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var calls = 0
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            calls += 1
            if calls == 1 { return (try self.lease(request, signing: signing), self.response()) }
            return (Data(), self.response(429, headers: ["Retry-After": "120"]))
        }
        _ = await service.refresh(key: "test-key")
        _ = await service.refresh()
        XCTAssertTrue(service.allowsAccess)
        XCTAssertEqual(service.status["retryAfterSeconds"] as? Double, 120)
        _ = await service.refresh()
        XCTAssertEqual(calls, 2)
        _ = await service.refresh(key: "test-key")
        XCTAssertEqual(calls, 2, "Typing the same key must not bypass Retry-After")
        _ = await service.refresh(key: "another-key")
        XCTAssertEqual(calls, 2, "Changing accounts must not bypass Retry-After")
        XCTAssertFalse(service.allowsAccess)
        _ = service.clear()
        _ = await service.refresh(key: "third-key")
        XCTAssertEqual(calls, 2, "Clearing the key must not bypass Retry-After")
    }

    func testMalformedOnlineResponseInvalidatesPreviouslyGoodCache() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var malformed = false
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            let data = malformed ? Data("{}".utf8) : (try self.lease(request, signing: signing))
            return (data, self.response())
        }
        _ = await service.refresh(key: "test-key")
        malformed = true
        _ = await service.refresh()
        XCTAssertFalse(service.allowsAccess)
    }

    func testKeychainFailuresFailClosedAndClearRetainsStableDeviceIdentity() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var devices: [String] = []
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            devices.append(try XCTUnwrap(body["device"] as? String))
            return (try self.lease(request, signing: signing), self.response())
        }
        _ = await service.refresh(key: "test-key")
        XCTAssertFalse((service.clear()["allowed"] as? Bool) ?? true)
        _ = await service.refresh(key: "next-key")
        XCTAssertEqual(devices.count, 2); XCTAssertEqual(devices.first, devices.last)
        storage.fails = true
        _ = service.clear()
        XCTAssertFalse(service.allowsAccess)
        XCTAssertEqual(service.status["reason"] as? String, "secure_storage_unavailable")
        let locked = ZlarpLicenseService(storage: storage)
        XCTAssertFalse(locked.allowsAccess)
    }

    func testClockRollbackDoesNotExtendAnOfflineLease() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var time = clock
        let service = ZlarpLicenseService(storage: storage, now: { time }, publicKey: signing.publicKey.rawRepresentation) {
            (try self.lease($0, signing: signing), self.response())
        }
        _ = await service.refresh(key: "test-key")
        time = clock.addingTimeInterval(1200)
        XCTAssertTrue(service.allowsAccess)
        time = clock
        XCTAssertFalse(service.allowsAccess)
        let recovered = ZlarpLicenseService(storage: storage, now: { time }, publicKey: signing.publicKey.rawRepresentation)
        XCTAssertFalse(recovered.allowsAccess)
    }

    func testClearDuringInFlightVerificationCannotReactivateTheAccount() async throws {
        let signing = Curve25519.Signing.PrivateKey()
        var pending: CheckedContinuation<Void, Never>?
        let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            await withCheckedContinuation { pending = $0 }
            return (try self.lease(request, signing: signing), self.response())
        }
        let request = Task { await service.refresh(key: "old-key") }
        while pending == nil { await Task.yield() }
        _ = service.clear()
        pending?.resume()
        _ = await request.value
        XCTAssertFalse(service.allowsAccess)
    }

    func testConcurrentNewKeyDoesNotExposeTheOldAccount() async throws {
        let signing = Curve25519.Signing.PrivateKey()
        var pending: CheckedContinuation<Void, Never>?
        var wait = false
        let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            if wait { await withCheckedContinuation { pending = $0 } }
            return (try self.lease(request, signing: signing), self.response())
        }
        _ = await service.refresh(key: "old-key")
        wait = true
        let request = Task { await service.refresh() }
        while pending == nil { await Task.yield() }
        let newState = await service.refresh(key: "new-key")
        XCTAssertEqual(newState["allowed"] as? Bool, false)
        pending?.resume()
        _ = await request.value
        XCTAssertFalse(service.allowsAccess)
    }

    func testServiceUnavailableCannotGrantAccessWithoutAnAuthenticCache() async throws {
        let service = ZlarpLicenseService(storage: MemoryLicenseStorage(), now: { self.clock }) { _ in
            (Data(), self.response(503))
        }
        let state = await service.refresh(key: "test-key")
        XCTAssertEqual(state["allowed"] as? Bool, false)
        XCTAssertEqual(state["reason"] as? String, "temporarily_unavailable")
    }

    func testMalformedKeychainRecordNeverAllowsAccess() {
        let storage = MemoryLicenseStorage()
        storage.data = Data("{\"device\":\"not-a-uuid\",\"key\":\"test-key\",\"token\":\"forged\"}".utf8)
        let service = ZlarpLicenseService(storage: storage)
        XCTAssertFalse(service.allowsAccess)
        XCTAssertEqual(service.status["reason"] as? String, "secure_storage_unavailable")
    }

    func testStorageCanRecoverOnUnlockWithoutReplacingTheInstallation() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var devices = [String]()
        func build() -> ZlarpLicenseService {
            ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
                let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                devices.append(try XCTUnwrap(sent["device"] as? String))
                return (try self.lease(request, signing: signing), self.response())
            }
        }
        _ = await build().refresh(key: "test-only")
        let original = storage.data
        storage.fails = true
        let service = build()
        XCTAssertFalse(service.allowsAccess)
        XCTAssertEqual(storage.data, original)
        storage.fails = false
        let state = await service.refresh()
        XCTAssertEqual(state["allowed"] as? Bool, true)
        XCTAssertEqual(state["verifiedAt"] as? Double, clock.timeIntervalSince1970)
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices.first, devices.last)
        XCTAssertNil(state["device"])
        XCTAssertNil(state["key"])
        XCTAssertNil(state["token"])
    }

    func testRateLimitAndTimeoutSurviveReopenWithoutTransport() async throws {
        let storage = MemoryLicenseStorage()
        var calls = 0
        var now = clock
        func build() -> ZlarpLicenseService {
            ZlarpLicenseService(storage: storage, now: { now }) { _ in
                calls += 1
                if calls > 1 { throw URLError(.timedOut) }
                return (Data(), self.response(429, headers:["Retry-After":"93"]))
            }
        }
        let state = await build().refresh(key: "test-only")
        XCTAssertEqual(state["reason"] as? String,"rate_limited")
        now.addTimeInterval(30)
        let reloaded = build()
        let second = await reloaded.refresh()
        XCTAssertEqual(second["retryAfterSeconds"] as? Double,63)
        XCTAssertEqual(calls,1)
        now.addTimeInterval(64)
        let timeout = await reloaded.refresh()
        XCTAssertEqual(timeout["reason"] as? String,"timeout")
        XCTAssertEqual(calls,2)
        XCTAssertFalse(reloaded.allowsAccess)
    }

    func testBackoffAcceptsStandardDateAndRejectsNonFinite() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(ZlarpLicenseService.retryDelay("Thu, 01 Jan 1970 00:02:00 GMT", now: now),120)
        XCTAssertEqual(ZlarpLicenseService.retryDelay("nan", now: now),60)
        XCTAssertEqual(ZlarpLicenseService.retryDelay("7200", now: now),7200)
    }

    func testVerificationHasATotalTransferLimitAndDoesNotRetainCookies() {
        let config = LicenseNetwork.configuration()
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertFalse(config.waitsForConnectivity)
        XCTAssertEqual(config.timeoutIntervalForRequest, 20)
        XCTAssertEqual(config.timeoutIntervalForResource, 25)
    }

    func testServiceBackoffKeepsAuthenticGrantOnlyForDocumentedTemporaryReply() async throws {
        let signing = Curve25519.Signing.PrivateKey()
        for (cause, expected, allowed) in [("try_again", "offline", true), ("not_configured", "not_configured", false),
                                           ("unexpected", "temporarily_unavailable", false)] {
            let storage = MemoryLicenseStorage()
            var fail = false
            let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
                if fail {
                    return (try JSONSerialization.data(withJSONObject: ["reason": cause]),
                            self.response(503, headers: ["Retry-After": "17"]))
                }
                return (try self.lease(request, signing: signing), self.response())
            }
            _ = await service.refresh(key: "test-only")
            XCTAssertTrue(service.allowsAccess)
            fail = true
            let response = await service.refresh()
            XCTAssertEqual(response["reason"] as? String, expected)
            XCTAssertEqual(response["retryAfterSeconds"] as? Double, 17)
            XCTAssertEqual(service.allowsAccess, allowed)
            let restarted = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { _ in
                XCTFail("Must respect the saved backoff")
                throw URLError(.cancelled)
            }
            _ = await restarted.refresh()
            XCTAssertEqual(restarted.allowsAccess, allowed)
        }
    }

    func testOversizedVerificationResponseCannotRenewAnOldGrant() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var large = false
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            var body = try self.lease(request, signing: signing)
            if large { body.append(Data(repeating: 32, count: LicenseNetwork.responseLimit)) }
            return (body, self.response())
        }
        _ = await service.refresh(key: "test-key")
        large = true
        let state = await service.refresh()
        XCTAssertEqual(state["reason"] as? String,"verification_failed")
        XCTAssertFalse(service.allowsAccess)
    }

    func testTLSFailureIsNotTreatedAsOfflineGrace() async throws {
        let signing = Curve25519.Signing.PrivateKey(), storage = MemoryLicenseStorage()
        var fail = false
        let service = ZlarpLicenseService(storage: storage, now: { self.clock }, publicKey: signing.publicKey.rawRepresentation) { request in
            if fail { throw URLError(.serverCertificateUntrusted) }
            return (try self.lease(request, signing: signing), self.response())
        }
        _ = await service.refresh(key: "test-key")
        fail = true
        _ = await service.refresh()
        XCTAssertFalse(service.allowsAccess)
    }
}
