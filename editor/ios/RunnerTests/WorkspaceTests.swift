// Swift 5 · WorkspaceTests.swift · iOS 17 · real journal, file and engine boundaries
import XCTest
import UIKit
import ProbeCore
@testable import Runner

@MainActor
final class WorkspaceTests: XCTestCase {
    private var folder: URL!
    private var old: URL { folder.appendingPathComponent("prior", isDirectory: true) }
    private var root: URL { folder.appendingPathComponent("workspace", isDirectory: true) }
    private var published: URL { folder.appendingPathComponent("published", isDirectory: true) }
    private var image: URL { folder.appendingPathComponent("test.jpg") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).jpegData(withCompressionQuality: 0.95) { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
        try bytes.write(to: image)
    }

    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    private func workspace() -> NativeSessionStore {
        NativeSessionStore(authorize: {}, root: root, previousRoot: old, autoExportRoot: published)
    }

    func testNameTemplatesReserveOnceWithoutReplacingSavedCopiesOrInterruptedWork() async throws {
        let store = workspace()
        let first = try await store.importFile(image)
        let second = try await store.importFile(image)
        let ids = [first.id, second.id]
        let key = first.id.uuidString
        let alt = second.id.uuidString
        let file = published.appendingPathComponent("Studio 2026.JPG")
        try FileManager.default.createDirectory(at: published, withIntermediateDirectories: true)
        let bytes = Data([0x01,0x02,0x03])
        try bytes.write(to: file)
        let selection = ["files":[["id":key,"stem":"Studio 2026"],["id":alt,"stem":"studio 2026"]]]
        let names = try await store.reserveFilenames(selection)
        XCTAssertEqual(names[key], "Studio 2026-2.JPG")
        XCTAssertEqual(names[alt], "studio 2026-3.JPG")
        let fresh = workspace()
        let again = try await fresh.reserveOutputNames(sessionIDs: Array(ids.reversed()))
        XCTAssertEqual(names, again)
        for unsafe in ["../other", ".hidden", "A:B", "a\u{0}", "aux", "a\n", String(repeating: "x", count: 146)] {
            do {
                _ = try await fresh.reserveFilenames(["files":[["id":key,"stem":"Other"],["id":alt,"stem":unsafe]]])
                XCTFail("Invalid stem")
            } catch NativeMediaError.invalidArgument { }
        }
        try await fresh.saveEditorState(["schemaVersion":1,"queue":[["sessionId":key,"status":"failed"]]])
        do {
            _ = try await fresh.reserveFilenames(selection)
            XCTFail("Changed a pending recovery name")
        } catch NativeMediaError.unsupported { }
        let intact = try await fresh.reserveOutputNames(sessionIDs: ids)
        XCTAssertEqual(intact, names)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testCleanupRetainsConfirmedAutomaticCopyAndPrivateOutput() async throws {
        // Seed an actual JPEG with the requested camera, then run the independent
        // exact-byte comparison. This isolates auto-save and cleanup from rewriting.
        let camera = CameraPatch(make: "Apple", model: "Fixture")
        let input = folder.appendingPathComponent("with-camera.jpg")
        _ = try await MetadataEngine.process(source: image, output: input, patch: camera)
        let store = NativeSessionStore(authorize: {}, root: root, previousRoot: old,
            autoExportRoot: published, processOperation: { source, target, requested in
                try FileManager.default.copyItem(at: source, to: target)
                let before = try await MetadataEngine.inspect(source)
                let after = try await MetadataEngine.inspect(target)
                let comparison = try await MediaIntegrity.compare(source: source, output: target, patch: requested)
                return ProcessingResult(outputURL: target, sourceInspection: before,
                    outputInspection: after, integrity: comparison)
            })
        let original = try await store.importFile(input)
        let session = try await store.process(sessionID: original.id, patch: camera)
        let result = try XCTUnwrap(session.processing)
        XCTAssertNotNil(result.autoExportFolder)
        XCTAssertEqual(result.integrity.status, .verified)
        let visible = published.appendingPathComponent(try XCTUnwrap(result.outputDisplayName))
        let staged = try await store.exportCopyURL(sessionID: original.id, processingID: result.id, acknowledgeIncomplete: false)
        _ = try await store.clearTemporary()
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertEqual(try WholeFileDigest.sha256(visible), result.outputSHA256)
        let retained = try await store.exportURL(sessionID: original.id, processingID: result.id, acknowledgeIncomplete: false)
        XCTAssertEqual(try WholeFileDigest.sha256(retained), result.outputSHA256)
    }

    func testEditedJPEGRemainsPrivateAndReviewableAfterCleanup() async throws {
        let store = workspace()
        let original = try await store.importFile(image)
        let patch = MetadataPatch(values: ["make":.string("Apple")], removals: [])
        let edited = try await store.processMetadata(sessionID: original.id, patch: patch)
        let output = try XCTUnwrap(edited.processing)
        let name = try XCTUnwrap(output.outputDisplayName)
        let publicURL = published.appendingPathComponent(name)
        XCTAssertEqual(output.integrity.status, .incomplete)
        XCTAssertNil(output.autoExportFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: publicURL.path))
        do {
            _ = try await store.exportCopyURL(sessionID: original.id, processingID: output.id, acknowledgeIncomplete: false)
            XCTFail("Opened the handoff without acknowledgment")
        } catch NativeMediaError.unsupported { }
        let copy = try await store.exportCopyURL(sessionID: original.id, processingID: output.id, acknowledgeIncomplete: true)
        let approved = try Data(contentsOf: copy)
        let info = try await store.storageSnapshot()
        XCTAssertEqual(info["count"] as? Int, 1)
        XCTAssertEqual(info["sources"] as? Int64, original.inspection.byteCount)
        XCTAssertEqual(info["history"] as? Int64, output.outputInspection.byteCount)
        let clean = try await store.clearTemporary()
        XCTAssertEqual(clean["previews"] as? Int64, 0)
        XCTAssertEqual(clean["temporary"] as? Int64, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: publicURL.path))
        let details = try await store.inspectOutput(sessionID: original.id, processingID: output.id)
        let tags = try XCTUnwrap(details["entries"] as? [[String: String]])
        XCTAssertTrue(tags.contains { $0["value"] == "Apple" })
        XCTAssertNotNil(details["preview"] as? Data)
        do {
            _ = try await store.inspectOutput(sessionID: original.id, processingID: UUID())
            XCTFail("Accepted an unrelated output")
        } catch NativeMediaError.notFound { }
        let available = try await store.exportURL(sessionID: original.id, processingID: output.id, acknowledgeIncomplete: true)
        XCTAssertEqual(try Data(contentsOf: available), approved)
    }

    func testReportsUseTheSelectedSourceWithoutEmbeddingPathOrBinaryData() async throws {
        let store = workspace()
        let imported = try await store.importFile(image)
        let rows = try await store.reportFields(for: imported.id)
        XCTAssertTrue(rows.contains { $0["group"] == "Image" && $0["name"] == "PixelWidth" })
        XCTAssertFalse(rows.contains { $0["value"]?.contains(folder.path) == true })
        XCTAssertTrue(rows.allSatisfy { $0.count == 3 && $0["value"] != nil })
        do {
            _ = try await store.reportFields(for: UUID())
            XCTFail("Unknown session")
        } catch NativeMediaError.notFound { }
        var many = InspectionReport()
        for i in 0..<512 { many.add("XMP", "\(i)", String(repeating: "a", count: 4000)) }
        XCTAssertLessThanOrEqual(many.rows.count, 300)
        XCTAssertLessThan(many.rows[0]["value"]?.utf8.count ?? 9999, 1100)
    }

    func testReviewedDocumentRoundTripHasFixedNameAndBounds() async throws {
        let exchange = WorkspaceDocument.cameras
        let payload: [String: Any] = ["document": "cameras", "version": 1, "profiles": [["model": "One"]]]
        let output = try exchange.stage(payload)
        defer { exchange.release(output) }
        XCTAssertEqual(output.lastPathComponent, "Camera-Profiles.json")
        let data = try await exchange.read(output)
        XCTAssertEqual(data["document"] as? String, "cameras")
        do {
            _ = try await WorkspaceDocument.presets.read(output)
            XCTFail("Wrong configuration type")
        } catch { }
        XCTAssertThrowsError(try WorkspaceDocument(kind: "../presets"))
        XCTAssertThrowsError(try WorkspaceDocument.reportJSON.encoded(payload))
        XCTAssertThrowsError(try exchange.encoded(["document": "cameras", "a": String(repeating:"!", count:9000)]))
        let report = try WorkspaceDocument.reportText.encoded(["document": "reportText", "lines": ["1","2"]])
        XCTAssertEqual(String(data: report, encoding:.utf8), "1\n2\n")
    }

    func testFailureBeforeCommitAndReopen() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try WorkspaceLedger(root: root)
        try db.transaction { try db.set(.jobs, "safe", Data([123,125])) }
        XCTAssertThrowsError(try db.transaction {
            try db.remove(.jobs, "safe")
            try db.set(.jobs, "broken", Data())
        })
        let fresh = try WorkspaceLedger(root: root)
        XCTAssertEqual(try fresh.read(.jobs, "safe"), Data([123,125]))
        XCTAssertNil(try fresh.read(.jobs, "broken"))
        XCTAssertThrowsError(try fresh.set(.settings, "outside", Data([1])))
        try fresh.check()
    }

    func testSplitEditorRowsIsolateOneDamagedPreset() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try WorkspaceLedger(root: root)
        try db.transaction {
            try db.writeEditor(["schemaVersion": 1, "appearance": "dark", "presets": [["name":"one"],["name":"two"]], "queue": [["id":"queue"]]])
            try db.set(.presets, "1", Data([0xff]), position: 1)
        }
        let state = try db.loadEditor()
        XCTAssertEqual(state["appearance"] as? String, "dark")
        let rows = try XCTUnwrap(state["presets"] as? [Any])
        XCTAssertEqual((rows.first as? [String:String])?["name"], "one")
        XCTAssertTrue(rows.last is NSNull)
        XCTAssertEqual((state["queue"] as? [[String:String]])?.first?["id"], "queue")
        XCTAssertEqual(try db.read(.broken, "presets-1"), Data([0xff]))
    }

    func testMigrationMissingSourceAndRelaunchLeavePriorStoreIntact() async throws {
        let legacy = NativeSessionStore(authorize: {}, root: old)
        let first = try await legacy.importFile(image)
        let other = try await legacy.importFile(image)
        try await legacy.saveEditorState(["schemaVersion": 1, "appearance":"light","queue":[["sessionId":other.id.uuidString]]])
        let manifest = old.appendingPathComponent("manifest.json")
        let before = try Data(contentsOf: manifest)
        let priorFile = old.appendingPathComponent(first.id.uuidString).appendingPathComponent(first.sourceName)
        let missing = old.appendingPathComponent(other.id.uuidString).appendingPathComponent(other.sourceName)
        try FileManager.default.removeItem(at: missing)
        let current = workspace()
        let items = try await current.list()
        XCTAssertEqual(items.map(\.id), [first.id])
        let state = try await current.loadEditorState()
        XCTAssertEqual(state["appearance"] as? String, "light")
        XCTAssertEqual(state["isolatedNativeRecords"] as? Int, 1)
        XCTAssertEqual((state["queue"] as? [[String: String]])?.first?["sessionId"], other.id.uuidString)
        let restored = try await workspace().list()
        XCTAssertEqual(restored.map(\.id), [first.id])
        try await current.clear()
        let empty = try await workspace().list()
        XCTAssertEqual(empty.count, 0)
        XCTAssertEqual(try Data(contentsOf: manifest), before)
        XCTAssertEqual(try WholeFileDigest.sha256(priorFile), first.sourceSHA256)
    }

    func testFutureStateRemainsUntouched() async throws {
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let newer = Data(#"{"schemaVersion":99}"#.utf8)
        let file = old.appendingPathComponent("editor-state.json")
        try newer.write(to: file)
        do { _ = try await workspace().list(); XCTFail("Future state was ignored") }
        catch NativeMediaError.storage {}
        XCTAssertEqual(try Data(contentsOf: file), newer)
        XCTAssertNil(try WorkspaceLedger(root: root).read(.control, "active"))
    }

    func testTypedContractRejectsBadVersionTypesAndPaths() throws {
        let input: [String: Any] = ["version": 2, "sessionId":UUID().uuidString, "planId":UUID().uuidString,
            "sourceDigest":String(repeating:"0", count:64), "attempt":1, "expectedName":"IMG_4500.JPG",
            "patch":["values":["make":"Apple"],"removals":[]] as [String:Any], "automaticSave":true]
        XCTAssertNoThrow(try WorkspaceWire.ExecutePlan(input))
        let invalid: [(String, Any)] = [("version", 1),("extra", "ignored"),("sessionId","bad"),("sourceDigest","xxx"),
            ("attempt",true),("attempt",1.0),("attempt",0),("automaticSave",1),("expectedName","../IMG_4500.JPG"),
            ("patch",["values":["iso":true],"removals":[]] as [String:Any])]
        for (field,value) in invalid {
            var copy = input
            copy[field] = value
            XCTAssertThrowsError(try WorkspaceWire.ExecutePlan(copy), field)
        }
    }

    func testRealEditCrashReplayAndNoDuplicateDelivery() async throws {
        let store = workspace()
        let source = try await store.importFile(image)
        let reserved = try await store.reserveOutputNames(sessionIDs: [source.id])
        let name = try XCTUnwrap(reserved[source.id.uuidString])
        var fields: [String: Any] = ["version": 2, "sessionId":source.id.uuidString, "planId":UUID().uuidString,
            "sourceDigest":source.sourceSHA256, "attempt":1, "expectedName":name, "automaticSave":false,
            "patch":["values":["make":"Apple","model":"iPhone 15 Pro Max"],"removals":[]] as [String:Any]]
        let request = try WorkspaceWire.ExecutePlan(fields)
        let result = try await store.execute(request)
        let receipt = try XCTUnwrap(result.processing)
        XCTAssertEqual(receipt.planID, request.planId)
        XCTAssertEqual(receipt.outputDisplayName,name)
        XCTAssertNil(receipt.autoExportFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))
        let restarted = workspace()
        let duplicate = try await restarted.execute(request)
        XCTAssertEqual(duplicate.processing?.id, receipt.id)
        XCTAssertEqual(duplicate.history.count,0)
        fields["automaticSave"] = true
        do { _ = try await restarted.execute(WorkspaceWire.ExecutePlan(fields)); XCTFail("Accepted changed plan") }
        catch NativeMediaError.invalidArgument {}
        let output = root.appendingPathComponent(source.id.uuidString).appendingPathComponent(receipt.outputName)
        try Data([0]).write(to: output, options: .atomic)
        do { _ = try await restarted.execute(request); XCTFail("Reused modified output") }
        catch NativeMediaError.processing {}
        XCTAssertEqual(try WholeFileDigest.sha256(image),source.sourceSHA256)
    }
}
