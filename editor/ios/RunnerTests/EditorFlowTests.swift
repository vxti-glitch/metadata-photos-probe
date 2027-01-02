// Swift · EditorFlowTests.swift · XCTest · simulator-only editor qualification
#if targetEnvironment(simulator)
import Flutter
import ProbeCore
import UIKit
import XCTest
@testable import Runner

/// A second engine runs the production editor over the actual method channels.
/// Provider choices and the signed test lease are local to this test process.
@MainActor
final class EditorFlowTests: XCTestCase {
    private var bridge: NativeMediaBridge?
    private var licenseBridge: ZlarpLicenseBridge?
    private var samples: [URL] = []
    private var directory: URL!
    private var saved: [String: String] = [:]
    private var archives = 0
    private var visits = 0
    private var plans: [[String: Any]] = []
    private var sourcePNG = Data()
    private var copyPNG = Data()
    private var exportZIP = Data()

    func testEditorThroughPlatformChannels() async throws {
        let bundle = Bundle(for: Self.self)
        guard bundle.url(forResource: "fixture-checksums", withExtension: "txt") != nil else {
            throw XCTSkip("Use build-editor-macos.sh to supply synthetic media and the simulator target.")
        }
        let fileManager = FileManager.default
        directory = fileManager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }
        let inputs = try EditorTestInputs.load(bundle, into: directory)
        #if EDITOR_REMOTE_QA
        // Keep this generated file inside the disposable XCTest workspace. Re-read
        // through ImageIO and the real editor bridge. Only the count is reported.
        let tagSource = try XCTUnwrap(inputs["jpeg-source.jpeg"])
        let before = try WholeFileDigest.sha256(tagSource)
        let comparison = directory.appendingPathComponent("FieldReadback.jpg")
        let fields: [String: MetadataValue] = [
            "latitude": .number(-0.25), "longitude": .number(-1.5),
            "altitude": .number(-2.5), "imageDirection": .number(170),
            "exposureCompensation": .number(-0.5), "exposureTime": .number(1.0 / 60),
            "focalLength35mm": .number(24)
        ]
        _ = try await MetadataEngine.processMetadataPatch(source: tagSource, output: comparison,
                                                          patch: MetadataPatch(values: fields, removals: []))
        XCTAssertEqual(try WholeFileDigest.sha256(tagSource), before)
        #endif
        let engine = FlutterEngine(name: "editor-journey")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let service = try await editorTestLicense()
        XCTAssertTrue(service.allowsAccess)
        guard engine.run(withEntrypoint: "exerciseEditor") else { return XCTFail("Simulator target did not start") }
        let channel = FlutterMethodChannel(name: "editor.qa.control.v1", binaryMessenger: engine.binaryMessenger)
        let done = expectation(description: "Editor, native writer, recovery and export")
        let host = UIWindow(windowScene: scene)
        defer {
            channel.setMethodCallHandler(nil)
            host.isHidden = true
            host.rootViewController = nil
            previous?.makeKeyAndVisible()
            bridge = nil
            licenseBridge = nil
            engine.destroyContext()
        }
        licenseBridge = ZlarpLicenseBridge(messenger: engine.binaryMessenger, license: service)
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let self else { return }
            do {
                switch call.method {
                case "start":
                    reply(true)
                case "workspace":
                    let name = try XCTUnwrap(call.arguments as? String)
                    guard ["single", "mixed", "resume"].contains(name) else { throw NativeMediaError.invalidArgument }
                    let root = directory.appendingPathComponent(name == "single" ? "one" : "batch")
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    let store = NativeSessionStore(authorize: {
                        try await MainActor.run {
                            guard service.allowsAccess else { throw NativeMediaError.invalidArgument }
                        }
                    }, root: root.appendingPathComponent("Workspace", isDirectory: true),
                       previousRoot: root.appendingPathComponent("NativeMediaSessions", isDirectory: true),
                       autoExportRoot: root.appendingPathComponent("Processed Media", isDirectory: true))
                    let media = NativeMediaBridge(messenger: engine.binaryMessenger, store: store, license: service)
                    bridge = media
                    samples = try files(for: name, inputs: inputs)
                    let count = samples.count
                    media.selectDocuments = { [weak self] in
                        guard let self else { return [] }
                        defer { self.samples = [] }
                        return self.samples
                    }
                    media.exportDocuments = { [weak self] urls in
                        guard let self else { throw NativeMediaError.invalidArgument }
                        return try self.copyToProvider(urls)
                    }
                    visits += 1
                    reply(count)
                case "isolatedSupport":
                    #if EDITOR_REMOTE_QA
                    reply(true)
                    #else
                    reply(false)
                    #endif
                case "observe":
                    let a = try XCTUnwrap(inputs["jpeg-source.jpeg"])
                    let b = try XCTUnwrap(inputs["mp4-source.mp4"])
                    let media = try XCTUnwrap(bridge)
                    let originalPicker = media.selectDocuments
                    media.selectDocuments = { [weak media] in
                        media?.selectDocuments = originalPicker
                        return [a, b]
                    }
                    reply(nil)
                #if EDITOR_REMOTE_QA
                case "tagInput":
                    let media = try XCTUnwrap(bridge)
                    let originalPicker = media.selectDocuments
                    media.selectDocuments = { [weak media] in
                        media?.selectDocuments = originalPicker
                        return [comparison]
                    }
                    reply(nil)
                case "tagsChecked":
                    XCTAssertEqual(call.arguments as? Int, fields.count)
                    print("EDITOR_TAGS_OK transferred=7")
                    reply(nil)
                #endif
                case "checkedChannels":
                    XCTAssertEqual(call.arguments as? Int, 63)
                    print("EDITOR_CHANNELS_OK invalid=63 diagnostics=1 marker=1 observations=2")
                    reply(nil)
                case "checkedHandoffs":
                    XCTAssertEqual(call.arguments as? Int, 17)
                    print("EDITOR_INPUTS_OK rejected=17")
                    reply(nil)
                case "checkedStorage":
                    XCTAssertEqual(call.arguments as? Int, plans.count - 1)
                    print("EDITOR_CLEANUP_OK inspection=2")
                    reply(nil)
                case "step":
                    print("EDITOR_FLOW \(call.arguments as? String ?? "")")
                    reply(nil)
                case "check":
                    let record = try XCTUnwrap(call.arguments as? [String: Any])
                    let expected = try XCTUnwrap(record["outputs"] as? [String: String])
                    let batch = try XCTUnwrap(record["plans"] as? [[String: Any]])
                    XCTAssertEqual(batch.count, expected.count)
                    for record in batch {
                        let rejected = try XCTUnwrap(record["rejected"] as? [String])
                        XCTAssertEqual(rejected, [], "Unexpected failed edit or additional metadata warning")
                        if visits == 1 {
                            #if EDITOR_DISPOSABLE_PHOTOS
                            XCTAssertEqual(record["status"] as? String, "verified", "First EXIF block must fully verify")
                            #endif
                        }
                    }
                    plans += batch
                    XCTAssertEqual(saved, expected, "Files provider did not receive every verified byte stream")
                    XCTAssertTrue(samples.isEmpty)
                    saved = [:]
                    reply(nil)
                case "passed":
                    XCTAssertEqual(visits, 3)
                    XCTAssertEqual(archives, 1)
                    XCTAssertFalse(copyPNG.isEmpty || sourcePNG.isEmpty || exportZIP.isEmpty)
                    // Only the synthetic inputs supplied by this class can enter these two workspaces.
                    var evidence: [String: Any] = [
                        "editorFlowSchema": 1, "plans": plans, "screenshot": sourcePNG.base64EncodedString(),
                        "copy": copyPNG.base64EncodedString(), "archive": exportZIP.base64EncodedString()
                    ]
                    #if EDITOR_REMOTE_QA
                    evidence["tagRoundTrip"] = try Data(contentsOf: comparison).base64EncodedString()
                    #endif
                    let item = XCTAttachment(data: try JSONSerialization.data(withJSONObject: evidence, options: .sortedKeys),
                                             uniformTypeIdentifier: "public.json")
                    item.name = "Editor-flow.json"
                    item.lifetime = .keepAlways
                    add(item)
                    print("EDITOR_FLOW_OK \(call.arguments as? String ?? "")")
                    reply(nil)
                    done.fulfill()
                case "failed":
                    XCTFail("Editor flow failed at \(call.arguments as? String ?? "unknown")")
                    reply(nil)
                    done.fulfill()
                default: reply(FlutterMethodNotImplemented)
                }
            } catch {
                reply(FlutterError(code: "test_host", message: String(describing: error), details: nil))
            }
        }
        host.rootViewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
        host.makeKeyAndVisible()
        await fulfillment(of: [done], timeout: 240)
    }

    private func files(for name: String, inputs: [String: URL]) throws -> [URL] {
        if name == "resume" { return [] }
        if name == "single" {
            if let url = inputs["screen-source.png"] {
                sourcePNG = try Data(contentsOf: url)
                let image = try XCTUnwrap(UIImage(data: sourcePNG)?.cgImage)
                XCTAssertEqual(image.width, 1125)
                XCTAssertEqual(image.height, 2436)
                return [url]
            }
            let format = UIGraphicsImageRendererFormat()
            format.opaque = true
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1125, height: 2436), format: format)
            let png = renderer.pngData { context in
                for row in 0..<84 {
                    UIColor(hue: CGFloat(row % 16) / 16, saturation: 0.63, brightness: 0.8, alpha: 1).setFill()
                    context.fill(CGRect(x: 0, y: CGFloat(row * 29), width: 1125, height: 29))
                }
            }
            let path = directory.appendingPathComponent("Screenshot.png")
            try png.write(to: path, options: .withoutOverwriting)
            sourcePNG = png
            return [path]
        }
        let kinds = ["mp4", "jpeg", "heic", "png", "mov"]
        var result = try kinds.map { try XCTUnwrap(inputs[$0 + "-source." + $0]) }
        for (sample, ext) in [("portrait20","mp4"), ("variable44","mp4"), ("two-tracks","mp4"),
                              ("pq10","mov"), ("prores","mov"), ("audio-first","mp4")] {
            if let url = inputs[sample + "-source." + ext] {
                result.append(url)
            }
        }
        return result
    }

    private func copyToProvider(_ urls: [URL]) throws -> [URL] {
        let target = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return try urls.map { url in
            let copy = target.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: copy)
            let digest = try WholeFileDigest.sha256(copy)
            XCTAssertEqual(digest, try WholeFileDigest.sha256(url))
            if copy.pathExtension.lowercased() == "zip" {
                archives += 1
                let data = try Data(contentsOf: copy, options: .mappedIfSafe)
                XCTAssertTrue(data.starts(with: [0x50, 0x4b, 3, 4]))
                exportZIP = data
            } else {
                if visits == 1 { copyPNG = try Data(contentsOf: copy) }
                XCTAssertNil(saved.updateValue(digest, forKey: copy.lastPathComponent))
            }
            return copy
        }
    }
}
#endif
