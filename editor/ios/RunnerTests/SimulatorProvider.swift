// Swift 5 · SimulatorProvider.swift · XCTest process and the isolated iOS Debug Simulator only.
#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
import CryptoKit
import Foundation
import Flutter

@MainActor
enum SimulatorProvider {
    static func mountFixtures(on media: NativeMediaBridge, messenger: FlutterBinaryMessenger) {
        let args = ProcessInfo.processInfo.arguments
        guard let phase = ["checkpoint", "restart", "workflows", "profile"].first(where: {
            args.contains("--qa-drive-" + $0)
        }) else { return }
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UserInterfaceLab", isDirectory: true)
        guard fm.fileExists(atPath: root.appendingPathComponent("disposable").path) else { return }
        let setup = FlutterMethodChannel(name: "editor.qa.disposable.v1", binaryMessenger: messenger)
        fm.createFile(atPath: root.appendingPathComponent(phase + ".native").path, contents: nil)
        setup.setMethodCallHandler { call, result in
            guard call.method == "setup" else { return result(FlutterMethodNotImplemented) }
            fm.createFile(atPath: root.appendingPathComponent(phase + ".handshake").path, contents: nil)
            result([phase, root.path])
        }
        media.selectDocuments = {
            guard let name = try? String(contentsOf: root.appendingPathComponent("source"), encoding: .utf8),
                  ["volume", "partial", "video", "photo", "removal", "odd", "conflict"].contains(name) else { return [] }
            let input = root.appendingPathComponent(name, isDirectory: true)
            guard let listing = fm.enumerator(at: input, includingPropertiesForKeys: [.isRegularFileKey],
                                               options: [.skipsHiddenFiles]) else { return [] }
            let selected = listing.compactMap { item -> URL? in
                guard let url = item as? URL,
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
                return url
            }
            return selected.sorted { $0.path < $1.path }
        }
        media.exportDocuments = { urls in
            let mode = try String(contentsOf: root.appendingPathComponent("sink"), encoding: .utf8)
            guard mode != "reject" else { throw NativeMediaError.storage }
            guard ["copies", "bundle", "saved", "solo"].contains(mode) else { throw NativeMediaError.invalidArgument }
            let destination = root.appendingPathComponent(mode, isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            return try urls.map { value in
                let output = destination.appendingPathComponent(value.lastPathComponent)
                try fm.copyItem(at: value, to: output)
                return output
            }
        }
    }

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
