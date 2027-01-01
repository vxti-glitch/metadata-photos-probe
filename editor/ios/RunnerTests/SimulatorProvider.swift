// Swift 5 · SimulatorProvider.swift · XCTest process and the isolated iOS Debug Simulator only.
#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
import CryptoKit
import Foundation

@MainActor
enum SimulatorProvider {
    static func service() -> ZlarpLicenseService {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(where: { $0.hasPrefix("--qa-") }) else {
            return ZlarpLicenseService { _ in throw URLError(.notConnectedToInternet) }
        }
        let store = ZlarpKeychainStorage(account: "ui-lab-disposable")
        do {
            if arguments.contains("--qa-reset") { try store.delete() }
            // The ephemeral test identity survives process restarts on this disposable simulator.
            let pair = ZlarpKeychainStorage(account: "ui-lab-provider")
            let signer: Curve25519.Signing.PrivateKey
            if let data = try pair.load() {
                signer = try Curve25519.Signing.PrivateKey(rawRepresentation: data)
            } else {
                signer = Curve25519.Signing.PrivateKey()
                try pair.save(signer.rawRepresentation)
            }
            return ZlarpLicenseService(storage: store, publicKey: signer.publicKey.rawRepresentation) { request in
                guard request.url == ZlarpLicenseConfiguration.endpoint, request.httpMethod == "POST",
                      let body = request.httpBody,
                      let sent = try JSONSerialization.jsonObject(with: body) as? [String: String],
                      sent["app"] == "metadata-editor", let device = sent["device"],
                      let nonce = sent["nonce"] else { throw LicenseFailure.invalidResponse }
                if arguments.contains("--qa-offline") { throw URLError(.notConnectedToInternet) }
                if arguments.contains("--qa-hold") { try await Task.sleep(nanoseconds: 15_000_000_000) }
                try await Task.sleep(nanoseconds: 320_000_000)
                let revoked = arguments.contains("--qa-revoked")
                let valid = sent["key"] == "sample" && !revoked
                guard let response = HTTPURLResponse(url: ZlarpLicenseConfiguration.endpoint,
                    statusCode: valid ? 200 : 403, httpVersion: nil, headerFields: nil)
                else { throw LicenseFailure.invalidResponse }
                guard valid else {
                    return (try JSONSerialization.data(withJSONObject: [
                        "reason": revoked ? "not_entitled" : "invalid_key"
                    ]), response)
                }
                func part(_ data: Data) -> String {
                    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
                }
                let expires = Int(Date().timeIntervalSince1970) + 3600
                let claims: [String: Any] = [
                    "iss": "zlarp", "aud": "metadata-editor", "ent": "active",
                    "dev": device, "nonce": nonce, "exp": expires
                ]
                let header = part(try JSONSerialization.data(withJSONObject: ["alg": "EdDSA", "typ": "JWT"]))
                let payload = part(try JSONSerialization.data(withJSONObject: claims))
                let input = header + "." + payload
                let token = input + "." + part(try signer.signature(for: Data(input.utf8)))
                return (try JSONSerialization.data(withJSONObject: [
                    "ok": true, "token": token, "expires_at": expires
                ]), response)
            }
        } catch {
            // Surface a failing simulated Keychain through the real storage diagnostics.
            return ZlarpLicenseService(storage: store) { _ in throw LicenseFailure.storage }
        }
    }
}
#endif
