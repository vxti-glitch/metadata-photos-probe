// Swift 5 · WorkspaceTests.swift · iOS 17 · real journal, file and engine boundaries
import XCTest
import Darwin
import Flutter
import Photos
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

    func testPhotoPromptWaitsForActiveWindowAndRespectsCancellationOrReplacedLease() async throws {
        let gate = NativeOperationGate()
        let initial = try gate.begin()
        var probes = 0
        try await gate.awaitPresentation(initial) {
            probes += 1
            return probes == 3
        }
        XCTAssertEqual(probes, 3)
        XCTAssertTrue(gate.isCurrent(initial))
        do {
            try await gate.awaitPresentation(initial) {
                gate.requestCancellation()
                return false
            }
            XCTFail("Canceled permission request reached the picker")
        } catch NativeMediaError.canceled {}
        XCTAssertTrue(gate.finish(initial))
        let replacement = try gate.begin()
        do {
            try await gate.awaitPresentation(initial) {
                XCTFail("Another lease must not be allowed to present")
                return true
            }
            XCTFail("Stale request completed")
        } catch NativeMediaError.canceled {}
        let waiting = Task { @MainActor in
            try await gate.awaitPresentation(replacement) { false }
        }
        waiting.cancel()
        do {
            try await waiting.value
            XCTFail("Cancelled task presented the picker")
        } catch is CancellationError {}
        XCTAssertTrue(gate.finish(replacement))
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

    func testReconnectStagesOnlyAnExactMatchAndReplaysWithoutConsumingAnotherSlot() async throws {
        let store = workspace()
        let id = UUID().uuidString
        let digest = try WholeFileDigest.sha256(image)
        let name = "IMG_3714.JPG"
        let fields: [String: Any] = ["version": 2, "sessionId": id, "sourceDigest": digest,
                                     "photos": false, "expectedName": name]
        let request = try WorkspaceWire.ReconnectOriginal(fields)
        let job = ["sessionId": id, "status": "interrupted", "reservedName": name,
                   "sourceDigest": digest, "planId": UUID().uuidString]
        try await store.saveEditorState(["schemaVersion": 1, "queue": [job]])
        let empty = try await store.confirmedReconnect(request)
        XCTAssertNil(empty)
        let other = folder.appendingPathComponent("other.jpg")
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).jpegData(withCompressionQuality: 0.95) { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
        try bytes.write(to: other)
        do {
            _ = try await store.importFile(other, recovery: request)
            XCTFail("Accepted another file")
        } catch ImportIssue.wrongOriginal { }
        let rejected = try await store.list()
        XCTAssertTrue(rejected.isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(leftovers.compactMap { UUID(uuidString: $0) }.isEmpty)
        XCTAssertEqual(try Data(contentsOf: other), bytes)
        let matched = try await store.importFile(image, recovery: request)
        XCTAssertEqual(matched.sourceSHA256, digest)
        XCTAssertEqual(matched.reservedOutputDisplayName, name)
        XCTAssertNotEqual(matched.id.uuidString, id)
        XCTAssertEqual(matched.reconnectedFrom?.uuidString, id)
        // Simulate process death after native commit and before the Dart checkpoint.
        let fresh = workspace()
        let replay = try await fresh.confirmedReconnect(request)
        XCTAssertEqual(replay?.id, matched.id)
        var invalid = fields
        invalid["expectedName"] = "IMG_3715.JPG"
        do {
            _ = try await fresh.confirmedReconnect(WorkspaceWire.ReconnectOriginal(invalid))
            XCTFail("Overrode the frozen name")
        } catch NativeMediaError.invalidArgument { }
        do {
            _ = try await fresh.importFile(image, recovery: request)
            XCTFail("Committed another project for the same lost reply")
        } catch NativeMediaError.busy { }
        let current = try await fresh.list()
        XCTAssertEqual(current.map(\.id), [matched.id])
        var moved = job
        moved["sessionId"] = matched.id.uuidString
        try await fresh.saveEditorState(["schemaVersion": 1, "queue": [moved]])
        do {
            _ = try await fresh.confirmedReconnect(request)
            XCTFail("Replayed an old request after recovery")
        } catch NativeMediaError.invalidArgument { }
        XCTAssertEqual(try WholeFileDigest.sha256(image), digest)
    }

    func testUnidentifiedJobDoesNotBlockRenamingOtherProjects() async throws {
        let store = workspace()
        let one = try await store.importFile(image)
        let two = try await store.importFile(image)
        let jobs: [Any] = [NSNull(), ["sessionId": two.id.uuidString, "status": "interrupted"]]
        try await store.saveEditorState(["schemaVersion": 1, "queue": jobs])
        let first = ["files": [["id": one.id.uuidString, "stem": "Other"]]]
        let names = try await store.reserveFilenames(first)
        XCTAssertEqual(names[one.id.uuidString], "Other.JPG")
        do {
            _ = try await store.reserveFilenames(["files": [["id": two.id.uuidString, "stem": "Blocked"]]])
            XCTFail("Replaced a pending reservation")
        } catch NativeMediaError.unsupported { }
    }

    private func automaticFixture(beforeCopy: @escaping @Sendable (URL) throws -> Void = { _ in }) async throws -> (NativeSessionStore, NativeSession, CameraPatch) {
        // Seed an actual JPEG with the requested camera, then run the independent
        // exact-byte comparison. This isolates auto-save and cleanup from rewriting.
        let camera = CameraPatch(make: "Apple", model: "Fixture")
        let input = folder.appendingPathComponent("with-camera.jpg")
        _ = try await MetadataEngine.process(source: image, output: input, patch: camera)
        let store = NativeSessionStore(authorize: {}, root: root, previousRoot: old,
            autoExportRoot: published, processOperation: { source, target, requested in
                try beforeCopy(target)
                try FileManager.default.copyItem(at: source, to: target)
                let before = try await MetadataEngine.inspect(source)
                let after = try await MetadataEngine.inspect(target)
                let comparison = try await MediaIntegrity.compare(source: source, output: target, patch: requested)
                return ProcessingResult(outputURL: target, sourceInspection: before,
                    outputInspection: after, integrity: comparison)
            })
        let original = try await store.importFile(input)
        return (store, original, camera)
    }

    func testRetentionIgnoresMalformedLimitsBeforeAnEditorRewrite() async throws {
        let store = workspace()
        let source = try await store.importFile(image)
        let db = try WorkspaceLedger(root: root)
        // Simulate an old or damaged row before Flutter next stores preferences.
        for (token, expected) in [("1", 1), ("3", 3), ("5", 5), ("10", 10),
                                  ("true", 10), ("false", 10), ("1.0", 10), ("3e0", 10),
                                  ("\"1\"", 10), ("2", 10), ("null", 10)] {
            let bytes = Data("{\"schemaVersion\":1,\"versionLimit\":\(token)}".utf8)
            try db.transaction { try db.set(.settings, "editor", bytes) }
            XCTAssertEqual(try db.versionLimit(), expected, token)
        }
        // Cleanup and detachment also rewrite settings independently of Flutter.
        // Shortening an invalid 1.0 or 0.0 to a JSON integer must never opt the
        // editor into pruning prior versions or switching off activity.
        let row = Data(#"{"schemaVersion":1,"versionLimit":1.0,"historyLimit":0.0,"appearance":"dark"}"#.utf8)
        let job = try WorkspaceLedger.encode(["sessionId": source.id.uuidString, "status": "completed"])
        for step in 0..<2 {
            try db.transaction {
                try db.set(.settings, "editor", row)
                try db.set(.jobs, "0", job)
                if step == 0 { try db.detachFinishedRun(containing: source.id) }
                else { try db.retire([], all: true) }
            }
            let restored = try db.loadEditor()
            XCTAssertEqual(try db.versionLimit(), 10)
            XCTAssertEqual(restored["versionLimit"] as? Int, 10)
            XCTAssertEqual(restored["historyLimit"] as? Int, 30)
            XCTAssertEqual(restored["appearance"] as? String, "dark")
        }
        for count in [0, 10, 30, 50] {
            try await store.saveEditorState(["schemaVersion": 1, "versionLimit": 3, "historyLimit": count])
            let saved = try db.loadEditor()
            XCTAssertEqual(try db.versionLimit(), 3)
            XCTAssertEqual(saved["historyLimit"] as? Int, count)
        }
        try await store.saveEditorState(["schemaVersion": 1, "versionLimit": 1.0, "historyLimit": 0.0])
        let normalized = try db.loadEditor()
        XCTAssertEqual(normalized["historyLimit"] as? Int, 30)
        XCTAssertEqual(try db.versionLimit(), 10)
        try await store.saveEditorState(["schemaVersion": 1, "versionLimit": true])
        var all = [UUID]()
        for model in ["First", "Second", "Third"] {
            let edit = MetadataPatch(values: ["make": .string("Apple"), "model": .string(model)], removals: [])
            let result = try await store.processMetadata(sessionID: source.id, patch: edit)
            XCTAssertEqual(result.history.map(\.id), all)
            all.append(try XCTUnwrap(result.processing?.id))
        }
        let restarted = try await workspace().list()
        XCTAssertEqual(restarted.first?.history.map(\.id), Array(all.dropLast()))
        XCTAssertEqual(restarted.first?.processing?.id, all.last)
    }

    func testAutomaticSaveOnlyCleansItsOwnStagingFile() async throws {
        let destination: URL = published
        let marker = Data("distinct original".utf8)
        let (store, original, camera) = try await automaticFixture { output in
            let stem = output.deletingPathExtension().lastPathComponent
            let token = try XCTUnwrap(UUID(uuidString: String(stem.dropFirst("output-".count))))
            let collision = destination.appendingPathComponent(".\(token.uuidString).partial")
            try FileManager.default.createDirectory(at: collision, withIntermediateDirectories: true)
            try marker.write(to: collision.appendingPathComponent("unrelated"), options: .withoutOverwriting)
        }
        let session = try await store.process(sessionID: original.id, patch: camera)
        let result = try XCTUnwrap(session.processing)
        let collision = destination.appendingPathComponent(".\(result.id.uuidString).partial")
        XCTAssertEqual(try Data(contentsOf: collision.appendingPathComponent("unrelated")), marker)
        XCTAssertNil(result.autoExportFolder)
        let retained = try await store.exportURL(sessionID: original.id,
            processingID: result.id, acknowledgeIncomplete: false)
        XCTAssertEqual(try WholeFileDigest.sha256(retained), result.outputSHA256)
        let visible = destination.appendingPathComponent(try XCTUnwrap(result.outputDisplayName))
        XCTAssertFalse(FileManager.default.fileExists(atPath: visible.path))
    }

    func testOnlyTheUnresolvedAutomaticCopyHasASaveWarning() async throws {
        let (store, original, camera) = try await automaticFixture()
        let blocked = Data("Destination unavailable".utf8)
        try blocked.write(to: published)
        let first = try await store.process(sessionID: original.id, patch: camera)
        let failed = try XCTUnwrap(first.processing)
        XCTAssertNil(failed.autoExportFolder)
        let alert = "Automatic Files saving could not finish"
        XCTAssertTrue(first.notes.contains { $0.hasPrefix(alert) })
        // The native Save options receipt is the one actionable warning.
        // Flutter must not also render it among original metadata or tags.
        let bridged = try await store.bridgeMap(first)
        XCTAssertEqual(bridged["notes"] as? [String], original.notes)
        XCTAssertEqual(try Data(contentsOf: published), blocked)
        let pending = try await deliveryRows(store)
        XCTAssertEqual(pending.first { $0["kind"] == "automatic" }?["state"], "pending")
        do {
            _ = try await store.process(sessionID: original.id, patch: camera)
            XCTFail("Replaced an unconfirmed automatic save")
        } catch DeliveryFailure.previous {}
        let resolve = try WorkspaceWire.ResolveDelivery(["version": 2, "processingId": failed.id.uuidString,
            "kind": "automatic", "decision": "missing", "receipt": NSNull()])
        _ = try await store.resolveDelivery(resolve)
        let live = try await store.list()
        XCTAssertEqual(live.first?.notes, original.notes)
        let checked = try await workspace().list()
        XCTAssertEqual(checked.first?.notes, original.notes)
        // Move only the blocker created inside this test's disposable folder.
        try FileManager.default.moveItem(at: published, to: folder.appendingPathComponent("blocker"))
        let second = try await store.process(sessionID: original.id, patch: camera)
        let good = try XCTUnwrap(second.processing)
        XCTAssertNotNil(good.autoExportFolder)
        XCTAssertEqual(second.notes, original.notes)
        let file = published.appendingPathComponent(try XCTUnwrap(good.outputDisplayName))
        XCTAssertEqual(try WholeFileDigest.sha256(file), good.outputSHA256)
        let switched = try await store.restoreVersion(original.id, failed.id)
        XCTAssertEqual(switched.notes, original.notes)
        let resolved = try await deliveryRows(store)
        XCTAssertEqual(resolved.first { $0["kind"] == "automatic" }?["state"], "missing")
        let saved = try await workspace().restoreVersion(original.id, good.id)
        XCTAssertEqual(saved.notes, original.notes)
        XCTAssertEqual(saved.processing?.autoExportFolder, good.autoExportFolder)
    }

    func testMismatchedProofBlocksBothReplayAndExportUntilRestored() async throws {
        let store = workspace()
        let source = try await store.importFile(image)
        let names = try await store.reserveOutputNames(sessionIDs: [source.id])
        var fields = coastRequest(source, name: try XCTUnwrap(names[source.id.uuidString]))
        fields["automaticSave"] = false
        fields["patch"] = ["values": ["make": "Apple"], "removals": [String]()] as [String: Any]
        let request = try WorkspaceWire.ExecutePlan(fields)
        let result = try await store.execute(request)
        let copy = try XCTUnwrap(result.processing)
        let db = try WorkspaceLedger(root: root)
        let key = request.planId.uuidString
        let saved = try XCTUnwrap(db.read(.prepared, key))
        for altered in [["id": UUID().uuidString, "digest": copy.outputSHA256],
                        ["id": copy.id.uuidString, "digest": String(repeating: "0", count: 64)]] {
            try db.transaction { try db.set(.prepared, key, WorkspaceLedger.encode(altered)) }
            do {
                _ = try await store.execute(request)
                XCTFail("Retried despite a different proof")
            } catch NativeMediaError.unsupported {}
            do {
                _ = try await store.exportCopyURL(sessionID: source.id, processingID: copy.id, acknowledgeIncomplete: true)
                XCTFail("Exported a mismatched proof")
            } catch NativeMediaError.storage {}
        }
        try db.transaction { try db.set(.prepared, key, saved) }
        let replay = try await workspace().execute(request)
        XCTAssertEqual(replay.processing?.id, copy.id)
        XCTAssertTrue(replay.history.isEmpty)
        let output = try await store.exportCopyURL(sessionID: source.id, processingID: copy.id, acknowledgeIncomplete: true)
        XCTAssertEqual(try WholeFileDigest.sha256(output), copy.outputSHA256)
        XCTAssertEqual(try WholeFileDigest.sha256(image), source.sourceSHA256)
    }

    func testInvalidSaveHistoryCannotEraseAnEarlierHandoff() async throws {
        let store = workspace()
        let item = try await deliveryItem(store)
        let db = try WorkspaceLedger(root: root)
        for (kind, invalid) in [(DeliveryDestination.files, "handedOff"), (.share, "saved")] {
            let key = "\(item.output.uuidString)-\(kind.rawValue)"
            let handoff = try await store.prepareDelivery(kind, items: [item])
            try await store.finishDelivery(handoff, outcome: kind == .share ? .handedOff : .saved)
            let intact = try XCTUnwrap(db.read(.deliveries, key))
            let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: intact) as? [String: String])
            for (k, v) in [("receipt", "malformed"), ("earlier", invalid), ("state", invalid),
                           ("kind", "automatic"), ("time", "unreadable"), ("id", UUID().uuidString)] {
                var damaged = parsed
                damaged[k] = v
                let bytes = try WorkspaceLedger.encode(damaged)
                try db.transaction { try db.set(.deliveries, key, bytes) }
                do {
                    _ = try await store.deliveryHistory()
                    XCTFail("Accepted invalid \(k) in \(kind)")
                } catch NativeMediaError.storage {}
                do {
                    _ = try await store.prepareDelivery(kind, items: [item])
                    XCTFail("Overwrote invalid \(k) in \(kind)")
                } catch NativeMediaError.storage {}
                XCTAssertEqual(try db.read(.deliveries, key), bytes)
            }
            try db.transaction { try db.set(.deliveries, key, intact) }
            let history = try await deliveryRows(workspace())
            XCTAssertEqual(history.first { $0["kind"] == kind.rawValue }?["receipt"], handoff.receipt.uuidString)
        }
    }

    func testCleanupRetainsConfirmedAutomaticCopyAndPrivateOutput() async throws {
        let (store, original, camera) = try await automaticFixture()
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
        // Simulate interruption between committing an automatic Files copy
        // and recording its final status. The session already proves the save.
        try await store.recordDelivery(result, kind: "automatic", state: "pending")
        let stale = try WorkspaceWire.ResolveDelivery(["version": 2, "processingId": result.id.uuidString,
                                                       "kind": "automatic", "decision": "missing", "receipt": NSNull()])
        do {
            _ = try await store.resolveDelivery(stale)
            XCTFail("A known automatic copy was marked missing")
        } catch NativeMediaError.invalidArgument {}
        let journal = try await deliveryRows(store)
        XCTAssertEqual(journal.first { $0["kind"] == "automatic" }?["state"], "saved")
    }

    func testColdReopenRestoresSavedDecisionAfterDelayedAutomaticReceipt() async throws {
        let (store, original, camera) = try await automaticFixture()
        let edited = try await store.process(sessionID: original.id, patch: camera)
        let copy = try XCTUnwrap(edited.processing)
        let visible = published.appendingPathComponent(try XCTUnwrap(copy.outputDisplayName))
        XCTAssertNotNil(copy.autoExportFolder)
        try await store.recordDelivery(copy, kind: "automatic", state: "pending")

        // A fresh store must derive this decision from the committed session,
        // without the old actor's comparison cache or a new handoff.
        let cold = workspace()
        let rows = try await deliveryRows(cold)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["state"], "saved")
        XCTAssertEqual(rows.first?["id"], copy.id.uuidString)
        XCTAssertEqual(rows.first?["kind"], "automatic")
        XCTAssertNil(rows.first?["receipt"])
        let history = try await cold.list()
        XCTAssertEqual(history.first?.processing?.id, copy.id)
        XCTAssertEqual(history.first?.processing?.autoExportFolder, copy.autoExportFolder)
        XCTAssertFalse(history.first?.notes.contains(NativeSession.automaticWarning) ?? true)
        let decision = try WorkspaceWire.ResolveDelivery(["version": 2, "processingId": copy.id.uuidString,
            "kind": "automatic", "decision": "missing", "receipt": NSNull()])
        do {
            _ = try await cold.resolveDelivery(decision)
            XCTFail("Recorded a missing decision over evidence of a completed automatic save")
        } catch NativeMediaError.invalidArgument {}
        let retained = try await cold.exportURL(sessionID: original.id, processingID: copy.id, acknowledgeIncomplete: false)
        XCTAssertEqual(try WholeFileDigest.sha256(retained), copy.outputSHA256)
        XCTAssertEqual(try WholeFileDigest.sha256(visible), copy.outputSHA256)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: published.path), [visible.lastPathComponent])
    }

    func testLostPermissionAfterZIPPreparationRemovesOnlyStagedArchive() async throws {
        let store = workspace()
        let a = try await deliveryItem(store)
        let b = try await deliveryItem(store)
        let bytes = try Data(contentsOf: image)
        let before = try await store.list()
        let staging = root.appendingPathComponent("ArchiveStaging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let sentinel = staging.appendingPathComponent("Unrelated")
        try bytes.write(to: sentinel)
        // Change the disposable provider's answer only after a complete ZIP
        // exists. Earlier import and export qualification must still succeed.
        let interrupted = NativeSessionStore(authorize: {
            let children = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            for folder in children where UUID(uuidString: folder.lastPathComponent) != nil {
                let url = folder.appendingPathComponent("Edited copies.zip")
                if FileManager.default.fileExists(atPath: url.path) {
                    throw NativeMediaError.permission
                }
            }
        }, root: root, previousRoot: old)
        do {
            _ = try await interrupted.prepareDelivery(.archive, items: [a, b])
            XCTFail("Export proceeded after the final permission check failed")
        } catch NativeMediaError.permission {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), ["Unrelated"])
        XCTAssertEqual(try Data(contentsOf: sentinel), bytes)
        let cold = workspace()
        let rows = try await deliveryRows(cold)
        XCTAssertTrue(rows.isEmpty)
        let restored = try await cold.list()
        XCTAssertEqual(Set(restored.compactMap { $0.processing?.id }), Set([a.output, b.output]))
        for source in before {
            let expected = try XCTUnwrap(source.processing)
            let copy = try await cold.exportURL(sessionID: source.id, processingID: expected.id, acknowledgeIncomplete: true)
            XCTAssertEqual(try WholeFileDigest.sha256(copy), expected.outputSHA256)
        }
        let retry = try await cold.prepareDelivery(.archive, items: [a, b])
        defer { retry.releaseArchive() }
        XCTAssertEqual(retry.files.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(retry.files.first).path))
        try await cold.finishDelivery(retry, outcome: .canceled)
        let after = try await deliveryRows(cold)
        XCTAssertEqual(after.count, 2)
        XCTAssertTrue(after.allSatisfy { $0["state"] == "canceled" && $0["receipt"] == retry.receipt.uuidString })
        XCTAssertEqual(try Data(contentsOf: image), bytes)
    }

    func testLateGroupCompletionRollsBackWhenLastOutputAlreadyReconciled() async throws {
        let store = workspace()
        let a = try await deliveryItem(store)
        let b = try await deliveryItem(store)
        let pair = try await store.prepareDelivery(.files, items: [a, b])
        let decision = try WorkspaceWire.ResolveDelivery(["version": 2, "processingId": b.output.uuidString,
            "kind": "files", "decision": "missing", "receipt": pair.receipt.uuidString])
        _ = try await store.resolveDelivery(decision)
        let replacement = try await store.prepareDelivery(.files, items: [b])
        do {
            try await store.finishDelivery(pair, outcome: .saved)
            XCTFail("A late provider callback marked unrelated attempts saved")
        } catch NativeMediaError.invalidArgument {}
        let cold = workspace()
        let rows = try await deliveryRows(cold)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0["state"] == "pending" })
        XCTAssertEqual(rows.first { $0["id"] == a.output.uuidString }?["receipt"], pair.receipt.uuidString)
        XCTAssertEqual(rows.first { $0["id"] == b.output.uuidString }?["receipt"], replacement.receipt.uuidString)
        try await cold.finishDelivery(replacement, outcome: .saved)
        let reconcile = try WorkspaceWire.ResolveDelivery(["version": 2, "processingId": a.output.uuidString,
            "kind": "files", "decision": "seen", "receipt": pair.receipt.uuidString])
        _ = try await cold.resolveDelivery(reconcile)
        let resolved = try await deliveryRows(workspace())
        XCTAssertEqual(resolved.first { $0["id"] == a.output.uuidString }?["state"], "seen")
        XCTAssertEqual(resolved.first { $0["id"] == b.output.uuidString }?["state"], "saved")
    }

    func testSupportProbesRealJournalAndGeneratedBytesEvenWhenNoMediaSelected() async throws {
        let store = workspace()
        try await store.load()
        let bytes = try Data(contentsOf: image)
        let checks = await store.localChecks(sample: bytes)
        XCTAssertEqual(checks["storage"] as? String, "ready")
        XCTAssertEqual(checks["ledger"] as? String, "ready")
        XCTAssertEqual(checks["engine"] as? String, "ready")
        let damaged = await store.localChecks(sample: Data("invalid image".utf8))
        XCTAssertEqual(damaged["engine"] as? String, "failed")
        let working = await store.sessions
        XCTAssertTrue(working.isEmpty)
        XCTAssertEqual(try Data(contentsOf: image), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))

        let locked = NativeSessionStore(authorize: { throw NativeMediaError.permission }, root: old)
        let partial = await locked.localChecks(sample: bytes)
        XCTAssertEqual(partial["storage"] as? String, "ready")
        XCTAssertEqual(partial["ledger"] as? String, "locked")
        XCTAssertEqual(partial["engine"] as? String, "skipped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.appendingPathComponent("workspace-v2.sqlite").path))
    }

    func testPublicDiagnosticComparesPinnedKeyAndNeverUsesAResponseToChangeTrust() throws {
        let expected = ZlarpLicenseConfiguration.publicKey
        func payload(_ key: Data, alg: String = "EdDSA") throws -> Data {
            let pem = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEA" + key.base64EncodedString() + "\n-----END PUBLIC KEY-----\n"
            return try JSONSerialization.data(withJSONObject: ["alg": alg, "pem": pem])
        }
        let bytes = try payload(expected)
        XCTAssertEqual(SupportNetwork.connection(status: 200, bytes: bytes), "reachable")
        XCTAssertEqual(SupportNetwork.connection(status: 200, bytes: try payload(expected, alg: "other")), "unexpected")
        XCTAssertEqual(SupportNetwork.connection(status: 429, bytes: bytes), "limited")
        XCTAssertEqual(SupportNetwork.connection(status: 500, bytes: bytes), "unavailable")
        XCTAssertEqual(SupportNetwork.connection(status: 200, bytes: try payload(Data(repeating: 0, count: 32))), "keyChanged")
        XCTAssertEqual(SupportNetwork.connection(status: 200, bytes: Data(repeating: 1, count: 65_537)), "unexpected")
        XCTAssertEqual(ZlarpLicenseConfiguration.publicKey, expected)
    }

    func testOnlyFinalEditorVersionMarkersCanAnnounceUpdates() throws {
        func marker(_ tag: String = "metadata-editor-ios-v2.0.1+27", draft: Bool = false, beta: Bool = false) throws -> [String: Any] {
            SupportNetwork.release(status: 200, bytes: try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "draft": draft, "prerelease": beta, "html_url": "https://example.invalid/", "body": "not for display"
            ]))
        }
        let result = try marker()
        XCTAssertEqual(result["tag"] as? String, "2.0.1+27")
        XCTAssertEqual(Set(result.keys), ["state", "tag"])
        XCTAssertNil(try marker(draft: true)["tag"])
        XCTAssertNil(try marker(beta: true)["tag"])
        XCTAssertNil(try marker("other-v2.0.1+27")["tag"])
        XCTAssertNil(try marker("metadata-editor-ios-v2.0.1+27\n")["tag"])
        XCTAssertNil(try marker("metadata-editor-ios-v2.0.1+27.apk")["tag"])
        XCTAssertEqual(SupportNetwork.release(status: 404, bytes: Data())["state"] as? String, "missing")
        XCTAssertEqual(SupportNetwork.update.absoluteString, "https://zlarp.com/apps/metadata-editor/update")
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

    private func deliveryItem(_ store: NativeSessionStore) async throws -> DeliveryItem {
        let source = try await store.importFile(image)
        let patch = MetadataPatch(values: ["make":.string("Apple")], removals: [])
        let output = try await store.processMetadata(sessionID: source.id, patch: patch)
        return (source.id, try XCTUnwrap(output.processing?.id), true)
    }

    private func deliveryRows(_ store: NativeSessionStore) async throws -> [[String: String]] {
        let history = try await store.deliveryHistory()
        return try XCTUnwrap(history["items"] as? [[String: String]])
    }

    func testVersionSwitchSurvivesLossOfTheFlutterReplyWithoutStaleJobs() async throws {
        let store = workspace()
        let source = try await store.importFile(image)
        let sid = source.id.uuidString
        let run = UUID().uuidString
        try await store.saveEditorState(["schemaVersion": 1, "versionLimit": 3])
        func edit(_ model: String) async throws -> (NativeProcessing, [String: Any]) {
            let names = try await store.reserveOutputNames(sessionIDs: [source.id])
            let name = try XCTUnwrap(names[sid])
            var row = coastRequest(source, name: name)
            row["automaticSave"] = false
            row["patch"] = ["values": ["make": "Apple", "model": model], "removals": [String]()] as [String: Any]
            let result = try await store.execute(WorkspaceWire.ExecutePlan(row))
            let copy = try XCTUnwrap(result.processing)
            row.removeValue(forKey: "version")
            row.removeValue(forKey: "expectedName")
            row["reservedName"] = name
            row["processingId"] = copy.id.uuidString
            row["status"] = "completed"
            return (copy, row)
        }
        let (prior, _) = try await edit("iPhone 14")
        let (current, row) = try await edit("iPhone 15")
        let summary = [["id": run, "output": current.id.uuidString]]
        let selection = [sid]
        try await store.saveEditorState(["schemaVersion": 1, "versionLimit": 3,
            "activeRun": run, "queue": [row], "selection": selection, "activity": summary,
            "appearance": "dark", "heldReceipts": [sid: [current.id.uuidString]]])
        // Drop the reply at the commit boundary. No subsequent Flutter save.
        _ = try await store.restoreVersion(source.id, prior.id)
        let fresh = workspace()
        let state = try await fresh.loadEditorState()
        let jobs = try XCTUnwrap(state["queue"] as? [Any])
        XCTAssertTrue(jobs.isEmpty)
        XCTAssertNil(state["activeRun"])
        XCTAssertEqual(state["appearance"] as? String, "dark")
        XCTAssertEqual(state["selection"] as? [String], selection)
        XCTAssertEqual(state["activity"] as? [[String: String]], summary)
        XCTAssertEqual(state["heldReceipts"] as? [String: [String]], [sid: [current.id.uuidString]])
        let restored = try await fresh.requalify(source.id, prior.id)
        XCTAssertEqual(restored.processing?.outputSHA256, prior.outputSHA256)
        XCTAssertEqual(restored.history.map(\.id), [current.id])
        XCTAssertEqual(try WholeFileDigest.sha256(image), source.sourceSHA256)
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))
    }

    func testVersionSwitchProtectsUnfinishedPlansAndLeavesUnrelatedQueuesAttached() async throws {
        let store = workspace()
        let source = try await store.importFile(image)
        let other = try await store.importFile(image)
        let run = UUID().uuidString
        try await store.saveEditorState(["schemaVersion": 1, "versionLimit": 3])
        let a = try await store.processMetadata(sessionID: source.id, patch: MetadataPatch(values: ["make": .string("A")], removals: []))
        let b = try await store.processMetadata(sessionID: source.id, patch: MetadataPatch(values: ["make": .string("B")], removals: []))
        let prior = try XCTUnwrap(a.processing?.id)
        let current = try XCTUnwrap(b.processing?.id)
        let pending = ["sessionId": other.id.uuidString, "status": "interrupted"]
        let completed = ["sessionId": source.id.uuidString, "status": "completed", "processingId": current.uuidString]
        let jobs = [completed, pending]
        try await store.saveEditorState(["schemaVersion": 1, "activeRun": run, "queue": jobs])
        do {
            _ = try await store.restoreVersion(source.id, prior)
            XCTFail("An unfinished batch must stay attached")
        } catch NativeMediaError.busy {}
        let sessions = try await store.list()
        XCTAssertEqual(sessions.first(where: { $0.id == source.id })?.processing?.id, current)
        let unchanged = try await store.loadEditorState()
        XCTAssertEqual(unchanged["queue"] as? [[String: String]], jobs)
        XCTAssertEqual(unchanged["activeRun"] as? String, run)
        try await store.saveEditorState(["schemaVersion": 1, "activeRun": run, "queue": [pending]])
        let switched = try await store.restoreVersion(source.id, prior)
        XCTAssertEqual(switched.processing?.id, prior)
        let fresh = try await workspace().loadEditorState()
        XCTAssertEqual(fresh["queue"] as? [[String: String]], [pending])
        XCTAssertEqual(fresh["activeRun"] as? String, run)
    }

    func testRetentionSwitchChecksRealImageAndRejectsCorruptPriorWithoutDisplacingCurrentEdit() async throws {
        let store = workspace()
        let original = try await store.importFile(image)
        try await store.saveEditorState(["schemaVersion":1,"versionLimit":1,
            "activity":[["id": UUID().uuidString]],"historyLimit":10])
        let apple = MetadataPatch(values: ["make":.string("Apple")], removals: [])
        let other = MetadataPatch(values: ["make":.string("Example")], removals: [])
        let a = try await store.processMetadata(sessionID: original.id, patch: apple)
        let b = try await store.processMetadata(sessionID: original.id, patch: other)
        let first = try XCTUnwrap(a.processing), second = try XCTUnwrap(b.processing)
        let switched = try await store.restoreVersion(original.id,first.id)
        XCTAssertEqual(switched.processing?.id, first.id)
        XCTAssertEqual(switched.history.map(\.id), [second.id])
        let third = try await store.processMetadata(sessionID: original.id, patch: other)
        XCTAssertEqual(third.history.map(\.id), [first.id])
        let head = try XCTUnwrap(third.processing)
        let priorURL = try await store.ownedFile(original.id, name:first.outputName)
        // Simulate storage damage only in this test's sandbox. Normal copies
        // stay read-only. Replace the fixture atomically via its test directory.
        let attrs = try FileManager.default.attributesOfItem(atPath: priorURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o400)
        guard priorURL.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/") else {
            return XCTFail("Expected a disposable fixture in the test directory")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: priorURL.path)
        try Data([1,2,3]).write(to: priorURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: priorURL.path)
        XCTAssertEqual(try Data(contentsOf: priorURL), Data([1,2,3]))
        do {
            _ = try await store.restoreVersion(original.id, first.id)
            XCTFail("Unverified earlier data replaced a good output")
        } catch NativeMediaError.processing { }
        let active = try await store.list()
        XCTAssertEqual(active.first?.processing?.id, head.id)
        let info = try await store.storageSnapshot()
        XCTAssertEqual(info["previous"] as? Int64, 3)
        let size = try XCTUnwrap(info["summaries"] as? Int)
        XCTAssertGreaterThan(size, 0)
        let restored = try await store.loadEditorState()
        XCTAssertEqual((restored["activity"] as? [[String:String]])?.count, 1)
    }

    func testLegacyDeliveryNeedsExplicitNullAndCannotConfirmAnotherAttempt() async throws {
        let store = workspace()
        let item = try await deliveryItem(store)
        let db = try WorkspaceLedger(root: root)
        let old = ["state": "pending", "kind": "files", "id": item.output.uuidString, "time": NativeJSON.timestamp(Date())]
        try db.transaction {
            try db.set(.deliveries, "\(item.output.uuidString)-files", WorkspaceLedger.encode(old))
        }
        var body: [String: Any] = ["version": 2, "processingId": item.output.uuidString,
                                   "kind": "files", "decision": "seen"]
        XCTAssertThrowsError(try WorkspaceWire.ResolveDelivery(body))
        for bad in ["", "wrong", "1"] {
            body["receipt"] = bad
            XCTAssertThrowsError(try WorkspaceWire.ResolveDelivery(body))
        }
        body["receipt"] = UUID().uuidString
        let wrong = try WorkspaceWire.ResolveDelivery(body)
        do {
            _ = try await store.resolveDelivery(wrong)
            XCTFail("A modern receipt matched a legacy row")
        } catch NativeMediaError.invalidArgument {}
        body["receipt"] = NSNull()
        let check = try WorkspaceWire.ResolveDelivery(body)
        _ = try await store.resolveDelivery(check)
        let next = try await store.prepareDelivery(.files, items: [item])
        do {
            _ = try await store.resolveDelivery(check)
            XCTFail("Legacy resolution released a newer save")
        } catch NativeMediaError.invalidArgument {}
        let rows = try await deliveryRows(store)
        let latest = try XCTUnwrap(rows.first { $0["kind"] == "files" })
        XCTAssertEqual(latest["earlier"], "seen")
        XCTAssertEqual(latest["state"], "pending")
        XCTAssertEqual(latest["receipt"], next.receipt.uuidString)
        try await store.finishDelivery(next, outcome: .saved)
    }

    func testPriorCheckDecisionCannotResolveANewerSaveOfTheSameCopy() async throws {
        let store = workspace()
        let item = try await deliveryItem(store)
        let old = try await store.prepareDelivery(.files, items: [item])
        let decision = try WorkspaceWire.ResolveDelivery([
            "version": 2, "processingId": item.output.uuidString, "kind": "files",
            "decision": "missing", "receipt": old.receipt.uuidString
        ])
        _ = try await store.resolveDelivery(decision)
        let newer = try await store.prepareDelivery(.files, items: [item])
        XCTAssertNotEqual(old.receipt, newer.receipt)
        do {
            _ = try await store.resolveDelivery(decision)
            XCTFail("Old decision released a different pending handoff")
        } catch NativeMediaError.invalidArgument {}
        let history = try await deliveryRows(store)
        let latest = try XCTUnwrap(history.first { $0["kind"] == "files" })
        XCTAssertEqual(latest["state"], "pending")
        XCTAssertEqual(latest["receipt"], newer.receipt.uuidString)
        do {
            _ = try await store.prepareDelivery(.files, items: [item])
            XCTFail("Old decision allowed a duplicate handoff")
        } catch DeliveryFailure.previous {}
    }

    func testInterruptedDeliveryRequiresCheckingBeforeRetryAndOldCallbackCannotReplaceNewReceipt() async throws {
        let store = workspace()
        let item = try await deliveryItem(store)
        let first = try await store.prepareDelivery(.files, items: [item])
        XCTAssertEqual(first.providerOutcome(count: 0), .pending)
        XCTAssertEqual(first.providerOutcome(count: 1), .saved)
        let other = workspace()
        let pending = try await deliveryRows(other)
        XCTAssertEqual(pending.first?["state"],"pending")
        XCTAssertNil(pending.first?["attempt"])
        XCTAssertEqual(pending.first?["receipt"], first.receipt.uuidString)
        XCTAssertNotEqual(first.id, first.receipt)
        XCTAssertNil(pending.first?["path"])
        do {
            _ = try await other.prepareDelivery(.files, items: [item])
            XCTFail("Repeated an unconfirmed Files handoff")
        } catch DeliveryFailure.previous { }
        do {
            _ = try await other.processMetadata(sessionID: item.id,
                patch: MetadataPatch(values:["make":.string("Replacement")],removals:[]))
            XCTFail("Lost a previous destination by starting a new edit")
        } catch DeliveryFailure.previous { }
        let resolve = try WorkspaceWire.ResolveDelivery(["version":2, "processingId":item.output.uuidString,
                                                         "kind":"files", "decision":"missing",
                                                         "receipt":first.receipt.uuidString])
        _ = try await other.resolveDelivery(resolve)
        let newer = try await other.prepareDelivery(.files, items: [item])
        do {
            try await other.finishDelivery(first, outcome: .saved)
            XCTFail("Late callback replaced the latest handoff")
        } catch NativeMediaError.invalidArgument { }
        try await other.finishDelivery(newer, outcome: .saved)
        let again = try await other.prepareDelivery(.files, items: [item])
        try await other.finishDelivery(again, outcome: .canceled)
        let rows = try await deliveryRows(other)
        XCTAssertEqual(rows.first?["state"], "canceled")
        XCTAssertEqual(rows.first?["earlier"], "saved")
        XCTAssertEqual(rows.first?["receipt"], again.receipt.uuidString)
        XCTAssertNotEqual(again.receipt, newer.receipt)
        XCTAssertNotEqual(first.receipt, newer.receipt)
        try await other.delete(item.id)
        let empty = try await deliveryRows(other)
        XCTAssertTrue(empty.isEmpty)
    }

    func testArchiveRequiresEveryMemberAndCleansOnlyStaging() async throws {
        let store = workspace()
        let a = try await deliveryItem(store)
        let b = try await deliveryItem(store)
        do {
            _ = try await store.prepareDelivery(.archive, items: [a, (b.id,b.output,false)])
            XCTFail("Missing acknowledgment")
        } catch NativeMediaError.unsupported { }
        let untouched = try await deliveryRows(store)
        XCTAssertTrue(untouched.isEmpty)
        let request = try await store.prepareDelivery(.archive, items: [a,b])
        XCTAssertEqual(request.files.count,1)
        XCTAssertEqual(request.providerOutcome(count:1),.saved)
        let url = try XCTUnwrap(request.files.first)
        XCTAssertEqual(url.pathExtension,"zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath:url.path))
        let before = try await store.storageSnapshot()
        XCTAssertGreaterThan(try XCTUnwrap(before["temporary"] as? Int64),0)
        try await store.finishDelivery(request, outcome:.canceled)
        let statuses = try await deliveryRows(store)
        XCTAssertEqual(statuses.map { $0["state"] },["canceled","canceled"])
        XCTAssertTrue(statuses.allSatisfy { $0["receipt"] == request.receipt.uuidString && $0["attempt"] == nil })
        _ = try await store.clearTemporary()
        XCTAssertFalse(FileManager.default.fileExists(atPath:url.path))
        _ = try await store.exportURL(sessionID:a.id,processingID:a.output,acknowledgeIncomplete:true)
        _ = try await store.exportURL(sessionID:b.id,processingID:b.output,acknowledgeIncomplete:true)
    }

    func testPhotoResourcePreservesSourceAndShareOnlyReportsHandoff() async throws {
        let store = workspace()
        let item = try await deliveryItem(store)
        let save = try await store.prepareDelivery(.photos, items: [item])
        let file = try XCTUnwrap(save.files.first)
        let resource = try PhotosResource(file)
        XCTAssertFalse(resource.video)
        XCTAssertFalse(resource.options().shouldMoveFile)
        XCTAssertEqual(resource.options().originalFilename,file.lastPathComponent)
        // Do not request any real permission or add to the simulator library.
        try await store.finishDelivery(save, outcome:.failed)
        let share = try await store.prepareDelivery(.share,items:[item])
        do {
            try await store.finishDelivery(share, outcome:.saved)
            XCTFail("A handoff is not proof of saving")
        } catch NativeMediaError.invalidArgument { }
        try await store.finishDelivery(share, outcome:.handedOff)
        let states = try await deliveryRows(store)
        XCTAssertEqual(states.first(where: { $0["kind"] == "share" })?["state"], "handedOff")
        XCTAssertEqual(states.first(where: { $0["kind"] == "photos" })?["state"], "failed")
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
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

    func testPortablePresetEnvelopeBoundsRoundTripWithoutFormattingOverflow() async throws {
        func presets(length: Int) -> [String: Any] {
            let detail = String(repeating: "A", count: length)
            let rows: [[String: Any]] = (1...500).map { index in
                let patch: [String: Any] = [
                    "values": ["artist": detail, "copyright": detail],
                    "removals": [String]()
                ]
                return ["id": UUID().uuidString, "name": "Studio \(index)", "schemaVersion": 1, "patch": patch]
            }
            return ["document": "presets", "version": 1, "items": rows]
        }
        let group = WorkspaceDocument.presets
        let portable = presets(length: 935)
        let compact = try JSONSerialization.data(withJSONObject: portable)
        XCTAssertLessThan(compact.count, WorkspaceDocument.maximum)
        let spaced = try JSONSerialization.data(withJSONObject: portable, options: [.prettyPrinted])
        XCTAssertGreaterThan(spaced.count, WorkspaceDocument.maximum)
        let heavy = presets(length: 1024)
        XCTAssertThrowsError(try group.encoded(heavy))
        let output = try await group.stage(portable)
        defer { group.release(output) }
        XCTAssertLessThanOrEqual(try Data(contentsOf: output).count, WorkspaceDocument.maximum)
        let reopened = try await group.read(output)
        XCTAssertEqual(NSDictionary(dictionary: reopened), NSDictionary(dictionary: portable))
    }

    func testVersionedPresetAndCancellationAreCheckedBeforeAcceptingContent() async throws {
        let exchange = WorkspaceDocument.presets
        let patch: [String: Any] = ["values": ["artist": "City"], "removals": [String]()]
        var item: [String: Any] = ["name": "Tint", "id": UUID().uuidString, "patch": patch, "schemaVersion": 1]
        let file = folder.appendingPathComponent("import.json")
        func write(_ payload: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
        }
        try write(item)
        let legacy = try await exchange.read(file)
        XCTAssertEqual((legacy["items"] as? [[String: Any]])?.first?["name"] as? String, "Tint")
        let cancelled = Task { () throws -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await exchange.read(file)
            return true
        }
        do {
            _ = try await cancelled.value
            XCTFail("A canceled request returned a configuration")
        } catch is CancellationError { }
        for invalid: Any in [true, 2, "1", NSNull()] as [Any] {
            item["schemaVersion"] = invalid
            try write(item)
            do {
                _ = try await exchange.read(file)
                XCTFail("Legacy format accepted invalid version")
            } catch NativeMediaError.unsupported { }
            try write(["version": invalid, "document": "presets", "items": [item]])
            do {
                _ = try await exchange.read(file)
                XCTFail("Unexpected envelope version reached the bridge")
            } catch NativeMediaError.unsupported { }
        }
    }

    func testBooleanLegacyVersionsAreIsolatedWithoutReplacingPriorCopies() async throws {
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let legacy = old.appendingPathComponent("editor-state.json")
        let list = old.appendingPathComponent("manifest.json")
        let malformed = Data(#"{"schemaVersion":true,"appearance":"light"}"#.utf8)
        let manifest = Data(#"{"schemaVersion":true,"sessions":[]}"#.utf8)
        try malformed.write(to: legacy)
        try manifest.write(to: list)
        let result = try await workspace().loadEditorState()
        XCTAssertNil(result["appearance"])
        XCTAssertEqual(result["isolatedNativeRecords"] as? Int, 2)
        XCTAssertEqual(result["schemaVersion"] as? Int, 1)
        XCTAssertEqual(try Data(contentsOf: legacy), malformed)
        XCTAssertEqual(try Data(contentsOf: list), manifest)
        let db = try WorkspaceLedger(root: root)
        XCTAssertEqual(try db.read(.broken, "editor"), malformed)
        XCTAssertEqual(try db.read(.broken, "manifest"), manifest)
        XCTAssertThrowsError(try db.writeEditor(["schemaVersion": true]))
    }

    func testBoundedConfigurationReadersRejectTrailingBytesWrongTypesAndCancellation() async throws {
        let patch: [String: Any] = ["values": ["iso": 200], "removals": [String]()]
        let preset: [String: Any] = ["name": "Noon", "id": UUID().uuidString, "patch": patch, "schemaVersion": 1]
        let input = folder.appendingPathComponent("document.json")
        var data = try JSONSerialization.data(withJSONObject: preset)
        try data.write(to: input)
        let item = try await WorkspaceDocument.readLegacyPreset(input)
        XCTAssertEqual(item["name"] as? String, "Noon")
        data.append(Data(repeating: 32, count: 32_768 - data.count))
        try data.write(to: input)
        _ = try await WorkspaceDocument.readLegacyPreset(input)
        data.append(32)
        try data.write(to: input)
        do {
            _ = try await WorkspaceDocument.readLegacyPreset(input)
            XCTFail("Legacy preset was larger than 32 KiB")
        } catch NativeMediaError.invalidArgument { }
        let bytes = try JSONSerialization.data(withJSONObject: ["document": "cameras", "version": 1, "profiles": []] as [String: Any])
        let current = bytes + Data(repeating: 32, count: WorkspaceDocument.maximum - bytes.count)
        try current.write(to: input)
        _ = try await WorkspaceDocument.cameras.read(input)
        try (current + Data([32])).write(to: input)
        do {
            _ = try await WorkspaceDocument.cameras.read(input)
            XCTFail("A file exceeded the read budget")
        } catch NativeMediaError.unsupported { }
        XCTAssertThrowsError(try WorkspaceDocument.cameras.encoded(["document": "cameras", "version": true]))
        let canceled = Task { () throws -> URL in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await WorkspaceDocument.presets.stage(["document": "presets", "version": 1, "items": [preset]])
        }
        do {
            let file = try await canceled.value
            WorkspaceDocument.presets.release(file)
            XCTFail("Canceled staging should not produce a file")
        } catch is CancellationError { }
    }

    func testReviewedDocumentRoundTripHasFixedNameAndBounds() async throws {
        let exchange = WorkspaceDocument.cameras
        let payload: [String: Any] = ["document": "cameras", "version": 1, "profiles": [["model": "One"]]]
        let output = try await exchange.stage(payload)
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

    private actor CleanupDuringWrite {
        weak var target: NativeSessionStore?
        var session: UUID?

        func bind(_ store: NativeSessionStore, _ id: UUID) {
            target = store
            session = id
        }

        func interrupt(_ output: URL) async throws -> Never {
            guard let target, let session else { throw NativeMediaError.invalidArgument }
            let partial = Data([1, 2, 3])
            try partial.write(to: output, options: .withoutOverwriting)
            do {
                try await target.clear()
                throw NativeMediaError.invalidArgument
            } catch NativeMediaError.busy {}
            do {
                try await target.delete(session)
                throw NativeMediaError.invalidArgument
            } catch NativeMediaError.busy {}
            do {
                _ = try await target.clearTemporary()
                throw NativeMediaError.invalidArgument
            } catch NativeMediaError.busy {}
            guard try Data(contentsOf: output) == partial else { throw NativeMediaError.storage }
            throw NativeMediaError.canceled
        }
    }

    func testCleanupWaitsForAWriterAndReleasesItsPartialOnCancellation() async throws {
        let probe = CleanupDuringWrite()
        let store = NativeSessionStore(authorize: {}, root: root, previousRoot: old,
            metadataProcessOperation: { _, url, _ in try await probe.interrupt(url) })
        let row = try await store.importFile(image)
        await probe.bind(store, row.id)
        do {
            _ = try await store.processMetadata(sessionID: row.id,
                patch: MetadataPatch(values: ["make": .string("Fixture")], removals: []))
            XCTFail("The interrupted write succeeded")
        } catch NativeMediaError.canceled {}
        let files = FileManager.default
        let dir = root.appendingPathComponent(row.id.uuidString)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dir.path), [row.sourceName])
        XCTAssertEqual(try WholeFileDigest.sha256(dir.appendingPathComponent(row.sourceName)), row.sourceSHA256)
        XCTAssertTrue(try WorkspaceLedger(root: root).cleanupTasks().isEmpty)
        try await store.delete(row.id)
        XCTAssertFalse(files.fileExists(atPath: dir.path))
        XCTAssertEqual(try WholeFileDigest.sha256(image), row.sourceSHA256)
    }

    func testRestartAfterRemovingProjectRetiresOnlyItsQueueAndPrivateBytes() async throws {
        let files = FileManager.default
        let store = workspace()
        let first = try await store.importFile(image)
        let second = try await store.importFile(image)
        let changed = try await store.processMetadata(sessionID: first.id,
            patch: MetadataPatch(values: ["make": .string("Fixture")], removals: []))
        let result = try XCTUnwrap(changed.processing)
        let link = try await store.exportCopyURL(sessionID: first.id, processingID: result.id, acknowledgeIncomplete: true)
        let dir = root.appendingPathComponent(first.id.uuidString)
        let source = dir.appendingPathComponent(first.sourceName)
        let other = dir.appendingPathComponent("unrecognized-file")
        let keep = Data([1, 3, 4])
        try keep.write(to: other, options: .withoutOverwriting)
        let secondFile = root.appendingPathComponent(second.id.uuidString).appendingPathComponent(second.sourceName)
        let selected = [first.id.uuidString, second.id.uuidString]
        try await store.saveEditorState(["schemaVersion": 1, "selection": selected, "appearance": "dark",
            "queue": selected.map { ["sessionId": $0, "status": "failed"] }, "presets": [["name": "keep"]]])
        // Stop between the ledger commit and file removal. No subsequent
        // Flutter save or defer can be relied on after a process termination.
        try await store.persist([second], retiring: [changed])
        XCTAssertTrue(files.fileExists(atPath: source.path))
        XCTAssertTrue(files.fileExists(atPath: link.path))
        let reopened = workspace()
        let rows = try await reopened.list()
        XCTAssertEqual(rows.map(\.id), [second.id])
        let settings = try await reopened.loadEditorState()
        XCTAssertEqual(settings["selection"] as? [String], [second.id.uuidString])
        XCTAssertEqual((settings["queue"] as? [[String: String]])?.compactMap { $0["sessionId"] }, [second.id.uuidString])
        XCTAssertEqual((settings["presets"] as? [[String:String]])?.first?["name"], "keep")
        XCTAssertEqual(settings["appearance"] as? String, "dark")
        XCTAssertFalse(files.fileExists(atPath: source.path))
        XCTAssertFalse(files.fileExists(atPath: link.path))
        XCTAssertFalse(files.fileExists(atPath: dir.appendingPathComponent(result.outputName).path))
        XCTAssertEqual(try Data(contentsOf: other), keep)
        XCTAssertEqual(try WholeFileDigest.sha256(image), first.sourceSHA256)
        XCTAssertEqual(try WholeFileDigest.sha256(secondFile), second.sourceSHA256)
        XCTAssertTrue(try WorkspaceLedger(root: root).cleanupTasks().isEmpty)
    }

    func testInterruptedImportAndOutputReclaimOnlyUncommittedStaging() async throws {
        let store = workspace()
        let session = try await store.importFile(image)
        let edited = try await store.processMetadata(sessionID: session.id,
            patch: MetadataPatch(values: ["make": .string("Fixture")], removals: []))
        let result = try XCTUnwrap(edited.processing)
        let db = try WorkspaceLedger(root: root)
        XCTAssertTrue(try db.cleanupTasks().isEmpty)
        let files = FileManager.default
        let abandoned = UUID(), dir = root.appendingPathComponent(abandoned.uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        let partial = dir.appendingPathComponent("source.mov")
        let failed = root.appendingPathComponent(session.id.uuidString)
            .appendingPathComponent("output-\(UUID().uuidString).jpg")
        try db.transaction {
            try db.stageCleanup(WorkspaceCleanup(importing: abandoned, sourceName: partial.lastPathComponent))
            try db.stageCleanup(WorkspaceCleanup(session: session.id, outputName: failed.lastPathComponent))
        }
        try Data([4]).write(to: partial)
        try Data([3]).write(to: failed)
        let reopened = workspace()
        let current = try await reopened.list()
        XCTAssertEqual(current.map(\.id), [session.id])
        XCTAssertFalse(files.fileExists(atPath: partial.path))
        XCTAssertFalse(files.fileExists(atPath: failed.path))
        XCTAssertFalse(files.fileExists(atPath: dir.path))
        XCTAssertTrue(try db.cleanupTasks().isEmpty)
        let copy = try await reopened.exportURL(sessionID: session.id, processingID: result.id, acknowledgeIncomplete: true)
        XCTAssertEqual(try WholeFileDigest.sha256(copy), result.outputSHA256)
        let src = root.appendingPathComponent(session.id.uuidString).appendingPathComponent(session.sourceName)
        XCTAssertEqual(try WholeFileDigest.sha256(src), session.sourceSHA256)
    }

    func testReceiptHoldsFollowTheCorrespondingProjectOnDeleteAndClear() async throws {
        let store = workspace()
        let first = try await store.importFile(image)
        let second = try await store.importFile(image)
        let firstID = first.id.uuidString, secondID = second.id.uuidString
        let holds = [firstID: [UUID().uuidString], secondID: [UUID().uuidString]]
        let unresolved = [firstID: [UUID().uuidString: ["files"]], secondID: [UUID().uuidString: ["photos"]]]
        try await store.saveEditorState(["schemaVersion": 1, "heldReceipts": holds, "uncertainSaves": unresolved])
        try await store.delete(first.id)
        let restored = workspace()
        let state = try await restored.loadEditorState()
        let remaining = try XCTUnwrap(state["heldReceipts"] as? [String: [String]])
        XCTAssertNil(remaining[firstID])
        XCTAssertEqual(remaining[secondID], holds[secondID])
        let uncertain = try XCTUnwrap(state["uncertainSaves"] as? [String: [String: [String]]])
        XCTAssertNil(uncertain[firstID])
        XCTAssertEqual(uncertain[secondID], unresolved[secondID])
        try await restored.clear()
        let cleared = try await workspace().loadEditorState()
        XCTAssertNil(cleared["heldReceipts"])
        XCTAssertNil(cleared["uncertainSaves"])
    }

    func testFailedPlanCleanupIsAtomicAndCannotRemoveALiveSource() async throws {
        let source = image
        let failing = NativeSessionStore(authorize: {}, root: root, previousRoot: old,
            metadataProcessOperation: { _, _, _ in throw NativeMediaError.processing })
        let first = try await failing.importFile(source)
        let second = try await failing.importFile(source)
        let reserved = try await failing.reserveOutputNames(sessionIDs: [first.id, second.id])
        let db = try WorkspaceLedger(root: root)
        var keys = [String]()
        for row in [first, second] {
            let name = try XCTUnwrap(reserved[row.id.uuidString])
            let id = UUID().uuidString
            keys.append(id)
            let fields: [String: Any] = ["version": 2, "sessionId":row.id.uuidString, "planId":id,
                "sourceDigest": row.sourceSHA256, "attempt": 1, "expectedName":name, "automaticSave":false,
                "patch":["values":["make":"Fixture"],"removals":[String]()] as [String:Any]]
            do {
                _ = try await failing.execute(WorkspaceWire.ExecutePlan(fields))
                XCTFail("Simulated writer error was ignored")
            } catch NativeMediaError.processing {}
            XCTAssertNotNil(try db.read(.plans, id))
            XCTAssertNotNil(try db.read(.attempts, id))
        }
        let stale = WorkspaceCleanup(removing: second)
        try db.transaction { try db.stageCleanup(stale) }
        let safe = workspace()
        let previous = try await safe.list()
        XCTAssertEqual(previous.count, 2)
        XCTAssertEqual(try db.cleanupTasks().count, 1)
        let owned = root.appendingPathComponent(second.id.uuidString).appendingPathComponent(second.sourceName)
        XCTAssertEqual(try WholeFileDigest.sha256(owned), second.sourceSHA256)
        try db.transaction { try db.remove(.control, stale.key) }
        try await safe.delete(first.id)
        XCTAssertNil(try db.read(.plans, keys[0]))
        XCTAssertNil(try db.read(.attempts, keys[0]))
        XCTAssertNotNil(try db.read(.plans, keys[1]))
        XCTAssertNotNil(try db.read(.attempts, keys[1]))
        try await safe.saveEditorState(["schemaVersion": 1, "appearance": "light",
            "queue": [["sessionId": second.id.uuidString, "status": "failed"]],
            "rejectedJobs": [["bad": "job"]], "presets": [["name": "ordinary"]],
            "selection": [second.id.uuidString], "activity": [["id": "retired"]]])
        try await safe.clear()
        let state = try await workspace().loadEditorState()
        XCTAssertEqual((state["queue"] as? [Any])?.count, 0)
        XCTAssertEqual((state["activity"] as? [Any])?.count, 0)
        XCTAssertNil(state["rejectedJobs"])
        XCTAssertNil(state["selection"])
        XCTAssertEqual(state["appearance"] as? String, "light")
        XCTAssertEqual((state["presets"] as? [[String:String]])?.first?["name"], "ordinary")
        XCTAssertNil(try db.read(.plans, keys[1]))
        XCTAssertNil(try db.read(.attempts, keys[1]))
        XCTAssertTrue(try db.cleanupTasks().isEmpty)
        XCTAssertEqual(try WholeFileDigest.sha256(source), second.sourceSHA256)
    }

    func testManyQuarantinedRecordsDoNotBlockValidEditorState() async throws {
        let first = workspace()
        let source = try await first.importFile(image)
        try await first.saveEditorState(["schemaVersion": 1, "appearance": "dark",
            "presets": [["name": "Keep me"]]])
        let db = try WorkspaceLedger(root: root)
        try db.transaction {
            for i in 0...500 { try db.set(.broken, "isolated-\(i)", Data([0xff])) }
        }
        XCTAssertThrowsError(try db.entries(.broken))
        let opened = workspace()
        let state = try await opened.loadEditorState()
        XCTAssertEqual(state["isolatedNativeRecords"] as? Int, 501)
        XCTAssertEqual(state["appearance"] as? String, "dark")
        XCTAssertEqual((state["presets"] as? [[String: String]])?.first?["name"], "Keep me")
        let restored = try await opened.list()
        XCTAssertEqual(restored.map(\.id), [source.id])
        XCTAssertEqual(try db.read(.broken, "isolated-500"), Data([0xff]))
    }

    func testOversizeReplacementRollsBackWithoutStrandingSavedWork() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try WorkspaceLedger(root: root)
        let prior = WorkspaceLedger.Entry(key: "original", bytes: Data("original".utf8))
        try db.transaction { try db.replace(.manifests, [prior]) }
        let blob = Data(repeating: 0x41, count: 4 * 1_048_576)
        // Reuse one buffer to cover the aggregate cap without allocating 52 MiB.
        let tooLarge = (0..<13).map { WorkspaceLedger.Entry(key: String($0), bytes: blob) }
        let tooMany = (0...100).map { WorkspaceLedger.Entry(key: String($0), bytes: Data([1])) }
        for rows in [tooLarge, tooMany] {
            XCTAssertThrowsError(try db.transaction {
                try db.set(.control, "receipt", Data([1]))
                try db.replace(.manifests, rows)
            })
            let reopened = try WorkspaceLedger(root: root)
            XCTAssertEqual(try reopened.entries(.manifests).map(\.key), [prior.key])
            XCTAssertEqual(try reopened.read(.manifests, prior.key), prior.bytes)
            XCTAssertNil(try reopened.read(.control, "receipt"))
        }
    }

    func testIncrementalManifestWritesCheckPositionCountAndReceipts() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try WorkspaceLedger(root: root)
        let first = WorkspaceLedger.Entry(key: "first", bytes: Data([1]))
        let second = WorkspaceLedger.Entry(key: "second", bytes: Data([2]))
        let changed = WorkspaceLedger.Entry(key: "first", bytes: Data([3]))
        XCTAssertThrowsError(try db.writeManifest(first, at: 0, existingCount: 0))
        try db.transaction {
            try db.writeManifest(first, at: 0, existingCount: 0)
            try db.writeManifest(second, at: 1, existingCount: 1)
            try db.writeManifest(changed, at: 0, existingCount: 2)
        }
        for (row, index, count) in [(first, 1, 2), (changed, 2, 2), (first, 0, 1), (second, -1, 2), (first, 3, 2)] {
            XCTAssertThrowsError(try db.transaction {
                try db.set(.control, "rolled-back", Data([7]))
                try db.writeManifest(row, at: index, existingCount: count)
            })
        }
        let reopened = try WorkspaceLedger(root: root)
        XCTAssertNil(try reopened.read(.control, "rolled-back"))
        XCTAssertEqual(try reopened.entries(.manifests).map(\.key), ["first", "second"])
        XCTAssertEqual(try reopened.entries(.manifests).map(\.bytes), [Data([3]), Data([2])])
    }

    func testIncrementalManifestLimitRollsBackUpdatesAndAppends() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try WorkspaceLedger(root: root)
        let full = Data(repeating: 0x41, count: 4 * 1_048_576)
        var rows = (0..<12).map { WorkspaceLedger.Entry(key: String($0), bytes: full) }
        rows[0] = WorkspaceLedger.Entry(key: "0", bytes: Data(full.dropLast()))
        rows.append(WorkspaceLedger.Entry(key: "12", bytes: Data([1])))
        try db.transaction { try db.replace(.manifests, rows) }
        for index in [0, 13] {
            let larger = WorkspaceLedger.Entry(key: String(index), bytes: index == 0 ? full : Data([1]))
            XCTAssertThrowsError(try db.transaction {
                try db.set(.control, "extra", Data([2]))
                try db.writeManifest(larger, at: index, existingCount: 13)
            })
        }
        let fresh = try WorkspaceLedger(root: root)
        XCTAssertNil(try fresh.read(.control, "extra"))
        XCTAssertNil(try fresh.read(.manifests, "13"))
        XCTAssertEqual(try fresh.read(.manifests, "0"), rows[0].bytes)
        // A smaller update must still succeed after both rejected transactions.
        try fresh.transaction {
            try fresh.writeManifest(WorkspaceLedger.Entry(key: "0", bytes: Data([3])), at: 0, existingCount: 13)
        }
        XCTAssertEqual(try fresh.read(.manifests, "0"), Data([3]))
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

    func testFirstSaveAfterIsolatingAProjectNormalizesPositionsBeforeIncrementalWrites() async throws {
        let first = workspace()
        let damaged = try await first.importFile(image)
        let valid = try await first.importFile(image)
        let db = try WorkspaceLedger(root: root)
        try db.transaction { try db.set(.manifests, damaged.id.uuidString, Data([0xff]), position: 0) }
        let next = workspace()
        let good = try await next.list()
        XCTAssertEqual(good.map(\.id), [valid.id])
        let extra = try await next.importFile(image)
        let last = try await next.importFile(image)
        let ordered = try db.entries(.manifests)
        XCTAssertEqual(ordered.map(\.key), [valid.id, extra.id, last.id].map(\.uuidString))
        let retained = try db.entries(.broken)
        XCTAssertTrue(retained.contains { $0.bytes == Data([0xff]) })
        let restored = try await workspace().list()
        XCTAssertEqual(Set(restored.map(\.id)), Set([valid.id, extra.id, last.id]))
        for item in restored {
            let source = root.appendingPathComponent(item.id.uuidString).appendingPathComponent(item.sourceName)
            XCTAssertEqual(try WholeFileDigest.sha256(source), item.sourceSHA256)
        }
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

    func testFreshStorageUsesPhysicalParentAndReopensWithoutLegacyFolder() async throws {
        let support = folder.appendingPathComponent("Library/Application Support", isDirectory: true)
        let fresh = support.appendingPathComponent("MediaWorkspace2", isDirectory: true)
        let previous = support.appendingPathComponent("NativeMediaSessions", isDirectory: true)
        let preview = folder.appendingPathComponent("Library/Caches/MediaPreviews2", isDirectory: true)
        let store = NativeSessionStore(authorize: {}, root: fresh, previousRoot: previous, previewRoot: preview)
        let empty = try await store.loadEditorState()
        XCTAssertTrue(empty.isEmpty)
        let physical = try XCTUnwrap(realpath(fresh.path, nil))
        defer { free(physical) }
        XCTAssertEqual(try WorkspaceLedger.databasePath(in: fresh), String(cString: physical) + "/workspace-v2.sqlite")
        try await store.saveEditorState(["schemaVersion": 1, "appearance": "light"])
        let next = NativeSessionStore(authorize: {}, root: fresh, previousRoot: previous, previewRoot: preview)
        let restored = try await next.loadEditorState()
        XCTAssertEqual(restored["appearance"] as? String, "light")
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
    }

    func testWorkspaceRefusesLinkedDatabaseAndSidecars() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = try Data(contentsOf: image)
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let link = root.appendingPathComponent("workspace-v2.sqlite" + suffix)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
            XCTAssertThrowsError(try WorkspaceLedger(root: root))
            try FileManager.default.removeItem(at: link)
            XCTAssertEqual(try Data(contentsOf: image), original)
        }
    }

    func testStartupDistinguishesFailedOpenFromDiskFull() {
        let open = NativeMediaBridge.startupError(WorkspaceLedger.OpenFailure(full: false))
        XCTAssertEqual(open.code, "workspace_open")
        XCTAssertEqual(NativeMediaBridge.startupError(NativeMediaError.storage).code, "workspace_read")
        XCTAssertEqual(NativeMediaBridge.startupError(CocoaError(.fileWriteOutOfSpace)).code, "disk_full")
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

    func testRoundedRetryUsesOriginalFrozenValuesAndDoesNotWriteTwice() async throws {
        let failing = NativeSessionStore(authorize: {}, root: root, previousRoot: old,
            metadataProcessOperation: { _, _, _ in throw NativeMediaError.processing })
        let original = try await failing.importFile(image)
        let names = try await failing.reserveOutputNames(sessionIDs: [original.id])
        let id = UUID().uuidString
        let name = try XCTUnwrap(names[original.id.uuidString])
        func request(_ exposure: Double, _ attempt: Int, make: String = "Apple", iso: Int = 320,
                     longitude: Double = 135.456789) throws -> WorkspaceWire.ExecutePlan {
            let values: [String: Any] = ["make": make, "exposureTime": exposure, "iso": iso,
                                         "latitude": -12.125, "longitude": longitude]
            return try WorkspaceWire.ExecutePlan([
                "version": 2, "sessionId": original.id.uuidString, "planId": id, "attempt": attempt,
                "sourceDigest": original.sourceSHA256, "expectedName": name, "automaticSave": false,
                "patch": ["values": values, "removals": [String]()] as [String: Any]
            ] as [String: Any])
        }
        let first = try request(1.0 / 120, 1)
        do {
            _ = try await failing.execute(first)
            XCTFail("The fixture must fail after the first checkpoint")
        } catch NativeMediaError.processing {}
        let clean = workspace()
        let rounded = try request(0.008333333333333337, 2, longitude: 135.45678900000002)
        XCTAssertNotEqual(first.patch, rounded.patch)
        for other in [try request(1.0 / 60, 2), try request(1.0 / 120, 2, make: "Other"),
                      try request(1.0 / 120, 2, iso: 321), try request(1.0 / 120, 2, longitude: 135.456790)] {
            do {
                _ = try await clean.execute(other)
                XCTFail("Changed plan accepted as a retry")
            } catch NativeMediaError.invalidArgument {}
        }
        let retry = try await clean.execute(rounded)
        let receipt = try XCTUnwrap(retry.processing)
        XCTAssertEqual(receipt.metadataPatch, first.patch)
        let reopened = workspace()
        let replay = try await reopened.execute(rounded)
        XCTAssertEqual(replay.processing?.id, receipt.id)
        XCTAssertEqual(replay.processing?.outputSHA256, receipt.outputSHA256)
        XCTAssertTrue(replay.history.isEmpty)
        XCTAssertEqual(try WholeFileDigest.sha256(image), original.sourceSHA256)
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
        // A warm cached comparison never substitutes for a durable receipt.
        let db = try WorkspaceLedger(root: root)
        let key = request.planId.uuidString
        let saved = try XCTUnwrap(db.read(.prepared, key))
        try db.transaction { try db.remove(.prepared, key) }
        do {
            _ = try await restarted.exportCopyURL(sessionID: source.id, processingID: receipt.id, acknowledgeIncomplete: true)
            XCTFail("Delivered without the committed job receipt")
        } catch NativeMediaError.storage {}
        try db.transaction { try db.set(.prepared, key, saved) }
        let restored = try await restarted.exportCopyURL(sessionID: source.id, processingID: receipt.id, acknowledgeIncomplete: true)
        XCTAssertEqual(try WholeFileDigest.sha256(restored), receipt.outputSHA256)
        fields["automaticSave"] = true
        do { _ = try await restarted.execute(WorkspaceWire.ExecutePlan(fields)); XCTFail("Accepted changed plan") }
        catch NativeMediaError.invalidArgument {}
        let output = root.appendingPathComponent(source.id.uuidString).appendingPathComponent(receipt.outputName)
        try Data([0]).write(to: output, options: .atomic)
        do { _ = try await restarted.execute(request); XCTFail("Reused modified output") }
        catch NativeMediaError.processing {}
        XCTAssertEqual(try WholeFileDigest.sha256(image),source.sourceSHA256)
    }

    // Mirrors a resolved Flutter iPhone 15 Pro Max main-camera PNG plan.
    // These inputs come from the catalog with seed 13 at 2026-10-04T00:00Z.
    private func coastRequest(_ item: NativeSession, name: String) -> [String: Any] {
        let stamp = "2026:05:20 11:14:39"
        let values: [String: Any] = [
            "make": "Apple", "model": "iPhone 15 Pro Max", "lensMake": "Apple",
            "fNumber": 1.78, "lensModel": "iPhone 15 Pro Max back triple camera 6.765mm f/1.78",
            "focalLength35mm": 24, "focalLength": 6.765, "hostComputer": "iPhone",
            "iso": 244, "exposureTime": 1.0 / 120, "exposureCompensation": 0,
            "meteringMode": 5, "flash": 16, "dateTimeOriginal": stamp, "createDate": stamp,
            "modifyDate": stamp, "offsetTime": "+00:00", "offsetTimeOriginal": "+00:00",
            "offsetTimeDigitized": "+00:00", "software": "17.4.1"
        ]
        return [
            "version": 2, "sessionId": item.id.uuidString, "planId": UUID().uuidString,
            "sourceDigest": item.sourceSHA256, "attempt": 1, "expectedName": name,
            "automaticSave": true, "patch": ["values": values, "removals": [String]()] as [String: Any]
        ]
    }

    /// Import real files, process through the same actor and journal used by
    /// the app and compare every saved byte after reopening the workspace.
    /// The three scene variants repeat with distinct names as in the phone kit.
    func testMeasuredNativeBatchesThroughOneHundredFiles() async throws {
        let files = FileManager.default
        let sources = folder.appendingPathComponent("sources")
        try files.createDirectory(at: sources, withIntermediateDirectories: true)
        let scenes = try (0..<3).map { try CoastFixtures.png($0) }
        let originals: [(URL, String)] = try (0..<100).map { index in
            let url = sources.appendingPathComponent("chart-\(index).png")
            try scenes[index % scenes.count].write(to: url, options: .withoutOverwriting)
            return (url, try WholeFileDigest.sha256(url))
        }
        for size in [1, 5, 10, 25, 50, 100] {
            let location = folder.appendingPathComponent("batch-\(size)")
            let destination = folder.appendingPathComponent("saved-\(size)")
            func openBatch() -> NativeSessionStore {
                NativeSessionStore(authorize: {}, root: location, previousRoot: old, autoExportRoot: destination)
            }
            let store = openBatch()
            let start = try ResourceSample()
            var members: [NativeSession] = []
            for (file, hash) in originals.prefix(size) {
                let session = try await store.importFile(file)
                XCTAssertEqual(session.sourceSHA256, hash)
                members.append(session)
            }
            let ids = members.map(\.id)
            let names = try await store.reserveOutputNames(sessionIDs: ids)
            XCTAssertEqual(Set(names.values).count, size)
            let plans = try members.map { item in
                try WorkspaceWire.ExecutePlan(coastRequest(item, name: XCTUnwrap(names[item.id.uuidString])))
            }
            let processing = try start.record("prepare", count: size,
                bytes: members.reduce(Int64(0)) { $0 + $1.inspection.byteCount }, batch: true)
            var copies: [UUID: String] = [:]
            var outputIDs = Set<UUID>()
            var outputBytes: Int64 = 0
            for plan in plans {
                let item = try await store.execute(plan)
                let output = try XCTUnwrap(item.processing)
                XCTAssertEqual(item.id, plan.sessionId)
                XCTAssertTrue(outputIDs.insert(output.id).inserted)
                XCTAssertTrue(NativeSessionStore.isFullyVerified(output.integrity))
                XCTAssertEqual(output.outputDisplayName, plan.expectedName)
                XCTAssertEqual(output.planID, plan.planId)
                XCTAssertEqual(output.metadataPatch?.values, plan.patch.values)
                XCTAssertNotNil(output.autoExportFolder)
                try output.metadataPatch?.validateReadback(output.outputInspection)
                XCTAssertNotEqual(output.outputSHA256, item.sourceSHA256)
                copies[item.id] = output.outputSHA256
                outputBytes += output.outputInspection.byteCount
            }
            let reload = try processing.record("writeAndSave", count: size, bytes: outputBytes, batch: true)
            let fresh = openBatch()
            let restored = try await fresh.list()
            let history = try await fresh.deliveryHistory()
            let rows = try XCTUnwrap(history["items"] as? [[String:String]])
            try reload.record("reopen", count: size, batch: true)
            XCTAssertEqual(restored.count, ids.count)
            XCTAssertEqual(Set(restored.map(\.id)), Set(ids))
            XCTAssertEqual(rows.count, size)
            XCTAssertEqual(Set(rows.compactMap { $0["id"] }), Set(outputIDs.map(\.uuidString)))
            XCTAssertTrue(rows.allSatisfy { $0["state"] == "saved" && $0["kind"] == "automatic" })
            XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: destination.path)), Set(names.values))
            let origins = Dictionary(uniqueKeysWithValues: zip(ids, originals.prefix(size)))
            for item in restored {
                let origin = try XCTUnwrap(origins[item.id])
                let output = try XCTUnwrap(item.processing)
                let name = try XCTUnwrap(names[item.id.uuidString])
                XCTAssertEqual(output.outputSHA256, copies[item.id])
                XCTAssertEqual(try WholeFileDigest.sha256(destination.appendingPathComponent(name)), output.outputSHA256)
                XCTAssertEqual(try WholeFileDigest.sha256(origin.0), origin.1)
                XCTAssertEqual(item.sourceSHA256, origin.1)
            }
            let last = try XCTUnwrap(plans.last)
            let sample = try XCTUnwrap(restored.first { $0.id == last.sessionId }?.processing)
            let replay = try await fresh.execute(last)
            XCTAssertEqual(replay.processing?.id, sample.id)
            if size == 100 {
                do {
                    _ = try await fresh.importFile(originals[0].0)
                    XCTFail("A full workspace must keep every existing session")
                } catch ImportIssue.full {}
                let retained = try await openBatch().list()
                XCTAssertEqual(retained.map(\.id), restored.map(\.id))
            }
        }
    }

    func testSharedEditPersistsThreeDistinctCopiesThroughConflictAndRestart() async throws {
        let files = FileManager.default
        let store = workspace()
        var inputs = [NativeSession]()
        var sources = [URL]()
        for index in 0..<3 {
            let source = folder.appendingPathComponent("IMG_\(4116 + index).PNG")
            try CoastFixtures.png(index).write(to: source, options: .withoutOverwriting)
            sources.append(source)
            inputs.append(try await store.importFile(source))
        }
        XCTAssertEqual(Set(inputs.map(\.sourceSHA256)).count, 3)
        let names = try await store.reserveOutputNames(sessionIDs: inputs.map(\.id))
        XCTAssertEqual(Set(names.values).count, 3)
        var plans = try inputs.map { coastRequest($0, name: try XCTUnwrap(names[$0.id.uuidString])) }
        let first = try await store.execute(WorkspaceWire.ExecutePlan(plans[0]))
        let originalID = try XCTUnwrap(first.processing?.id)
        let occupied = published.appendingPathComponent(try XCTUnwrap(names[inputs[1].id.uuidString]))
        let otherFile = Data([0x50, 0x43, 0x21])
        try files.createDirectory(at: published, withIntermediateDirectories: true)
        try otherFile.write(to: occupied, options: .withoutOverwriting)
        var failure = [String: String]()
        do {
            _ = try await store.execute(WorkspaceWire.ExecutePlan(plans[1]))
            XCTFail("A filename claimed outside the app was overwritten")
        } catch NativeMediaError.outputNameTaken {
            let error = NativeMediaBridge.flutterError(NativeMediaError.outputNameTaken)
            failure = ["code": error.code, "message": error.message ?? ""]
        }
        XCTAssertEqual(failure["code"], "name_in_use")
        XCTAssertTrue(failure["message"]?.contains("Processed Media") == true)
        XCTAssertFalse(failure["message"]?.contains(occupied.lastPathComponent) == true)
        XCTAssertEqual(try Data(contentsOf: occupied), otherFile)
        let pending = try await store.list()
        XCTAssertEqual(pending.compactMap(\.processing).map(\.id), [originalID])
        let checkpoint = try await store.deliveryHistory()
        try files.moveItem(at: occupied, to: folder.appendingPathComponent("other-file"))
        let reopened = workspace()
        let replay = try await reopened.execute(WorkspaceWire.ExecutePlan(plans[0]))
        XCTAssertEqual(replay.processing?.id, originalID)
        plans[1]["attempt"] = 2
        let retry = try await reopened.execute(WorkspaceWire.ExecutePlan(plans[1]))
        let final = try await reopened.execute(WorkspaceWire.ExecutePlan(plans[2]))
        let results = [replay, retry, final]
        let deliveries = try await reopened.deliveryHistory()
        let rows = try XCTUnwrap(deliveries["items"] as? [[String: String]])
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0["kind"] == "automatic" && $0["state"] == "saved" })
        XCTAssertEqual(Set(rows.compactMap { $0["id"] }), Set(results.compactMap { $0.processing?.id.uuidString }))
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: published.path)), Set(names.values))
        var samples = [[String: Any]]()
        for i in results.indices {
            let output = try XCTUnwrap(results[i].processing)
            let patch = try XCTUnwrap(output.metadataPatch)
            XCTAssertEqual(patch, first.processing?.metadataPatch)
            XCTAssertTrue(NativeSessionStore.isFullyVerified(output.integrity), "\(output.integrity)")
            try patch.validateReadback(output.outputInspection)
            XCTAssertEqual(output.autoExportFolder, "On My iPhone/Metadata Editor/Processed Media")
            let name = try XCTUnwrap(output.outputDisplayName)
            XCTAssertEqual(name, names[inputs[i].id.uuidString])
            let copy = published.appendingPathComponent(name)
            XCTAssertEqual(try WholeFileDigest.sha256(copy), output.outputSHA256)
            XCTAssertEqual(try WholeFileDigest.sha256(sources[i]), inputs[i].sourceSHA256)
            XCTAssertNotEqual(output.outputSHA256, inputs[i].sourceSHA256)
            let review = try await reopened.inspectOutput(sessionID: results[i].id, processingID: output.id)
            let preview = try XCTUnwrap(review["preview"] as? Data)
            let entries = try XCTUnwrap(review["entries"] as? [[String: String]])
            XCTAssertFalse(entries.isEmpty)
            XCTAssertNotNil(UIImage(data: preview))
            XCTAssertLessThanOrEqual(preview.count, 2_097_152)
            samples.append([
                "original": try inputs[i].bridgeMap(), "result": try results[i].bridgeMap(),
                "request": plans[i], "sourceBytes": try Data(contentsOf: sources[i]).base64EncodedString(),
                "outputBytes": try Data(contentsOf: copy).base64EncodedString(),
                "inspection": ["entries": entries, "preview": preview.base64EncodedString()] as [String: Any]
            ])
        }
        let fields = Dictionary(uniqueKeysWithValues: MediaKind.allCases.map {
            ($0.rawValue, MetadataPatch.supportedKeys(for: $0).sorted())
        })
        let capabilities: [String: Any] = [
            "protocolVersion": 1, "formats": MediaKind.allCases.map(\.rawValue),
            "editableFields": Array(Set(fields.values.flatMap { $0 })).sorted(),
            "editableFieldsByFormat": fields, "videoStatus": "device-validation-required"
        ]
        let package: [String: Any] = [
            "journeySchema": 1, "files": samples, "receipts": deliveries, "checkpoint": checkpoint,
            "failure": failure, "host": NativeMediaBridge.hostDevice(identifier: "iPhone16,2"),
            "capabilities": capabilities
        ]
        let data = try JSONSerialization.data(withJSONObject: package, options: [.sortedKeys])
        let item = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        item.name = "Editor-journey.json"
        item.lifetime = .keepAlways
        add(item)
    }
}
