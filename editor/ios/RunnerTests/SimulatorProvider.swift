// Swift 5 · SimulatorProvider.swift · XCTest process and the isolated iOS Debug Simulator only.
#if targetEnvironment(simulator) && EDITOR_REMOTE_QA
import CryptoKit
import Foundation
import Flutter
import UIKit
import SQLite3

enum SimulatorSupport {
    static func response(_ url: URL, key: URL, release: URL) throws -> (Int, Data) {
        if url == key { return (429, Data()) }
        guard url == release else { throw URLError(.unsupportedURL) }
        let response = try JSONSerialization.data(withJSONObject: [
            "tag_name": "metadata-editor-ios-v2.1.0+321", "draft": false, "prerelease": false
        ])
        return (200, response)
    }
}

@MainActor
enum SimulatorProvider {
    // Observe the UIKit launch transition and exercise recovery on the
    // disposable device. Lock only an existing ledger, without changing it.
    @MainActor private final class StartupContention: NSObject {
        private var handle: OpaquePointer?

        func begin() {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let root = support.appendingPathComponent("MediaWorkspace2", isDirectory: true)
            guard let path = try? WorkspaceLedger.databasePath(in: root) else { return }
            var database: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
            guard sqlite3_open_v2(path, &database, flags, nil) == SQLITE_OK, let database else {
                if let database { sqlite3_close_v2(database) }
                return
            }
            guard sqlite3_exec(database, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK else {
                sqlite3_close_v2(database)
                return
            }
            handle = database
            let events = [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification]
            for event in events {
                NotificationCenter.default.addObserver(self, selector: #selector(releaseLock(_:)),
                                                       name: event, object: nil)
            }
        }

        @objc private func releaseLock(_ notification: Notification) {
            NotificationCenter.default.removeObserver(self)
            if let handle {
                sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
                sqlite3_close_v2(handle)
                self.handle = nil
            }
        }
    }

    private static let startupContention = StartupContention()

    static func observeLaunch() {
        if ProcessInfo.processInfo.arguments.contains("--qa-locked-projects") {
            startupContention.begin()
        }
        // Record elapsed times, view state and two bounded presentation traits.
        guard ProcessInfo.processInfo.arguments.contains("--qa-clock") else { return }
        let start = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            var samples: [[Int]] = []
            var appearance: [String] = []
            for _ in 0..<600 {
                let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                guard let controller = windows.compactMap({ $0.rootViewController as? FlutterViewController }).first else {
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    continue
                }
                let t = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                let view = controller.viewIfLoaded
                let splash = controller.splashScreenView
                let state = [
                    view == nil ? 0 : 1, view?.window == nil ? 0 : 1,
                    splash == nil ? 0 : 1, splash?.window == nil ? 0 : 1,
                    controller.isDisplayingFlutterUI ? 1 : 0,
                    (controller as? EditorViewController)?.launchBackdrop?.window == nil ? 0 : 1
                ]
                if samples.last.map({ Array($0.dropFirst()) }) != state {
                    samples.append([t] + state)
                }
                if controller.isDisplayingFlutterUI && state.last == 0 {
                    let traits = controller.traitCollection
                    let styles: [UIUserInterfaceStyle: String] = [.dark: "dark", .light: "light"]
                    let levels: [UIContentSizeCategory: String] = [
                        .accessibilityMedium: "accessibility-medium", .large: "large",
                        .extraExtraExtraLarge: "extra-extra-extra-large", .accessibilityLarge: "accessibility-large"
                    ]
                    appearance = [styles[traits.userInterfaceStyle] ?? "other", levels[traits.preferredContentSizeCategory] ?? "other"]
                    break
                }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            let fm = FileManager.default
            guard let root = fm.urls(for: .cachesDirectory, in: .userDomainMask).first,
                  let data = try? JSONSerialization.data(withJSONObject: samples) else { return }
            try? data.write(to: root.appendingPathComponent("editor-launch-clock.json"), options: .atomic)
            if let data = try? JSONEncoder().encode(appearance) {
                try? data.write(to: root.appendingPathComponent("editor-display.json"), options: .atomic)
            }
        }
    }

    static func mountFixtures(on media: NativeMediaBridge, messenger: FlutterBinaryMessenger) {
        observeLaunch()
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
                  ["volume", "partial", "video", "photo", "removal", "odd", "conflict", "clock", "custom"].contains(name) else { return [] }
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
            guard ["copies", "bundle", "saved", "solo", "timed", "individual"].contains(mode) else { throw NativeMediaError.invalidArgument }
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
            return ZlarpLicenseService(transport: { _ in throw URLError(.notConnectedToInternet) })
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
            var delayFirstAnswer = arguments.contains("--qa-late-answer")
            var offline = arguments.contains("--qa-offline")
            return ZlarpLicenseService(storage: store, publicKey: signer.publicKey.rawRepresentation) { request in
                guard request.url == ZlarpLicenseConfiguration.endpoint, request.httpMethod == "POST",
                      let body = request.httpBody,
                      let sent = try JSONSerialization.jsonObject(with: body) as? [String: String],
                      sent["app"] == "metadata-editor", let device = sent["device"],
                      let nonce = sent["nonce"] else { throw LicenseFailure.invalidResponse }
                if offline { throw URLError(.notConnectedToInternet) }
                if delayFirstAnswer {
                    delayFirstAnswer = false
                    try await Task.sleep(nanoseconds: 32_000_000_000)
                }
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
                if arguments.contains("--qa-offline-on-restore") { offline = true }
                return (try JSONSerialization.data(withJSONObject: [
                    "ok": true, "token": token, "expires_at": expires
                ]), response)
            }
        } catch {
            // Surface a failing simulated Keychain through the real storage diagnostics.
            return ZlarpLicenseService(storage: store, transport: { _ in throw LicenseFailure.storage })
        }
    }
}
#endif
