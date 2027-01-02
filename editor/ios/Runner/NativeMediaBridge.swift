import Flutter
import UIKit
import Photos
import PhotosUI
import UniformTypeIdentifiers
import ProbeCore
import CoreFoundation
import MapKit
import Darwin

/// A canceled operation retains its lease until the real OS/engine completion.
/// Token checks also make late picker callbacks harmless after dismissal.
@MainActor
final class NativeOperationGate {
    private(set) var token: UUID?
    private(set) var canceled = false
    var busy: Bool { token != nil }
    func begin() throws -> UUID {
        guard token == nil else { throw NativeMediaError.busy }
        let fresh = UUID(); token = fresh; canceled = false
        return fresh
    }
    func requestCancellation() { if token != nil { canceled = true } }
    func isCurrent(_ candidate: UUID) -> Bool { token == candidate }
    // The Photos authorization reply can arrive while the permission alert
    // still owns the key window. Only resume this operation on its own screen.
    func awaitPresentation(_ lease: UUID, ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while true {
            try Task.checkCancellation()
            guard isCurrent(lease), !canceled else { throw NativeMediaError.canceled }
            guard clock.now < deadline else { throw NativeMediaError.busy }
            if ready() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
    }
    @discardableResult func finish(_ candidate: UUID) -> Bool {
        guard token == candidate else { return false }
        token = nil; canceled = false
        return true
    }
}

@MainActor
final class NativeMediaBridge: NSObject {
    // A fixed destination keeps arbitrary mail recipients, attachments and body
    // content out of the bridge. Spaces are percent encoded for mailto handlers.
    static let supportEmailURL = URL(string: "mailto:vxti.dev@gmail.com?subject=Metadata%20Editor%20Support")!
    private let channel: FlutterMethodChannel
    private let store: NativeSessionStore
    private let gate = NativeOperationGate()
    private var currentDelivery: (request: DeliveryRequest, includeReceipt: Bool)?
    private var finishingDelivery: UUID?
    private var documentToRelease: (WorkspaceDocument, URL)?
    private var importMeter: ImportMeter?
    private var pendingResult: FlutterResult?
    private var task: Task<Void, Never>?
    private var pickerDelegate: NativePickerDelegate?
    private weak var presentedPicker: UIViewController?

    private let license: ZlarpLicenseService
    #if targetEnvironment(simulator)
    // Only the OS file selection/copy is provided by the simulator test host.
    var selectDocuments: (() -> [URL])?
    var exportDocuments: (([URL]) throws -> [URL])?
    #endif

    convenience init(messenger: FlutterBinaryMessenger) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let store = NativeSessionStore(root: support.appendingPathComponent("MediaWorkspace2", isDirectory: true),
            previousRoot: support.appendingPathComponent("NativeMediaSessions", isDirectory: true),
            previewRoot: cache.appendingPathComponent("MediaPreviews2", isDirectory: true),
            autoExportRoot: documents.appendingPathComponent("Processed Media", isDirectory: true))
        self.init(messenger: messenger, store: store, license: .shared)
    }

    init(messenger: FlutterBinaryMessenger, store: NativeSessionStore, license: ZlarpLicenseService) {
        channel = FlutterMethodChannel(name: "com.vxtiglitch.metadataeditor/media_v1", binaryMessenger: messenger)
        self.store = store
        self.license = license
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self else { result(FlutterError(code: "storage", message: "Native media service is unavailable.", details: nil)); return }
            self.handle(call, result: result)
        }
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        do {
            // Native enforcement is independent of the Flutter activation screen.
            // Keep cancellation/support and read-only capability discovery usable.
            if !["capabilities", "cancel", "openSupportEmail", "getHostDevice", WorkspaceWire.RunDiagnostics.method, WorkspaceWire.OpenUpdate.method].contains(call.method),
               !self.license.allowsAccess {
                result(FlutterError(code: "license_required", message: "Activate your Zlarp license to continue.", details: nil))
                return
            }
            switch call.method {
            case "capabilities":
                let fields = Dictionary(uniqueKeysWithValues: MediaKind.allCases.map { ($0.rawValue, MetadataPatch.supportedKeys(for: $0).sorted()) })
                result(["protocolVersion": 1, "formats": MediaKind.allCases.map(\.rawValue),
                        "editableFields": Array(Set(fields.values.flatMap { $0 })).sorted(),
                        "editableFieldsByFormat": fields, "videoStatus": "device-validation-required"])
            case "listSessions":
                Task {
                    do { result(try await store.bridgeList()) }
                    catch { result(Self.flutterError(error)) }
                }
            case "importFiles": try presentFiles(result: result)
            case "importPhotos": try presentPhotos(result: result)
            case "importFilesBatch": try presentFiles(result: result, batch: true)
            case "importPhotosBatch": try presentPhotos(result: result, batch: true)
            case WorkspaceWire.Acquire.method:
                let request = try WorkspaceWire.Acquire(call.arguments)
                guard let source = ImportSource(rawValue: request.source) else { throw NativeMediaError.invalidArgument }
                let completed: FlutterResult = { value in
                    if let record = value as? [String: Any] { result(WorkspaceWire.reply(record)) }
                    else { result(value) }
                }
                if source == .files {
                    try presentFiles(result: completed, batch: true, request: request.requestId)
                } else {
                    try presentPhotos(result: completed, batch: true, source: source, request: request.requestId)
                }
            case "loadEditorState":
                Task {
                    do { result(try await store.loadEditorState()) }
                    catch { result(Self.startupError(error)) }
                }
            case "saveEditorState":
                let arguments = try Self.arguments(call.arguments)
                guard let state = arguments["state"] as? [String: Any] else { throw NativeMediaError.invalidArgument }
                try NativeSessionStore.validateEditorState(state)
                try perform(result: result) { try await self.store.saveEditorState(state); return nil }
            case "importPreset": try presentPresetImport(result: result)
            case "exportPreset":
                let arguments = try Self.arguments(call.arguments)
                guard let preset = arguments["preset"] as? [String: Any] else { throw NativeMediaError.invalidArgument }
                try NativeSessionStore.validatePreset(preset)
                let token = try start(result)
                task = Task {
                    do {
                        let url = try await store.presetExportURL(preset)
                        try Task.checkCancellation()
                        try presentExport(urls: [url], token: token); task = nil
                    } catch { finish(token, value: Self.flutterError(error)) }
                }
            case WorkspaceWire.RunDiagnostics.method:
                _ = try WorkspaceWire.RunDiagnostics(call.arguments)
                try perform(result: result) {
                    let result = await WorkspaceDiagnostics.run(store: self.store)
                    try Task.checkCancellation()
                    return WorkspaceWire.reply(result)
                }
            case WorkspaceWire.OpenUpdate.method:
                _ = try WorkspaceWire.OpenUpdate(call.arguments)
                guard !gate.busy else { throw NativeMediaError.busy }
                UIApplication.shared.open(SupportNetwork.update, options: [:]) { opened in
                    result(WorkspaceWire.reply(["opened": opened]))
                }
            case WorkspaceWire.CheckUpdates.method:
                _ = try WorkspaceWire.CheckUpdates(call.arguments)
                Task {
                    // Checking a public release marker needs no access to the media queue.
                    let status = await SupportNetwork.latest()
                    result(WorkspaceWire.reply(status))
                }
            case WorkspaceWire.StorageSnapshot.method:
                _ = try WorkspaceWire.StorageSnapshot(call.arguments)
                try perform(result: result) { WorkspaceWire.reply(try await self.store.storageSnapshot()) }
            case WorkspaceWire.ClearTemporary.method:
                _ = try WorkspaceWire.ClearTemporary(call.arguments)
                try perform(result: result) { WorkspaceWire.reply(try await self.store.clearTemporary()) }
            case WorkspaceWire.InspectOutput.method:
                let request = try WorkspaceWire.InspectOutput(call.arguments)
                try perform(result: result) {
                    var info = try await self.store.inspectOutput(sessionID: request.sessionId, processingID: request.processingId)
                    if let data = info["preview"] as? Data { info["preview"] = FlutterStandardTypedData(bytes: data) }
                    return WorkspaceWire.reply(info)
                }
            case WorkspaceWire.InspectFiles.method:
                let request = try WorkspaceWire.InspectFiles(call.arguments)
                try presentFiles(result: result, batch: true, request: request.requestId, inspection: true)
            case WorkspaceWire.InspectPhotos.method:
                let request = try WorkspaceWire.InspectPhotos(call.arguments)
                try presentPhotos(result: result, request: request.requestId, inspection: true)
            case WorkspaceWire.InspectTags.method:
                let request = try WorkspaceWire.InspectTags(call.arguments)
                try perform(result: result) {
                    let fields = try await self.store.reportFields(for: request.sessionId)
                    return WorkspaceWire.reply(["entries": fields])
                }
            case WorkspaceWire.ShareDocument.method:
                let request = try WorkspaceWire.ShareDocument(call.arguments)
                let document = try WorkspaceDocument(kind: request.kind)
                try sendDocument(document, payload: request.payload, share: true, result: result)
            case WorkspaceWire.WriteDocument.method:
                let request = try WorkspaceWire.WriteDocument(call.arguments)
                let document = try WorkspaceDocument(kind: request.kind)
                try sendDocument(document, payload: request.payload, share: false, result: result)
            case WorkspaceWire.ReadDocument.method:
                let request = try WorkspaceWire.ReadDocument(call.arguments)
                let document = try WorkspaceDocument(kind: request.kind)
                guard document.readable else { throw NativeMediaError.invalidArgument }
                try presentSingleFile(types: [.json], result: { reply in
                    if reply == nil { result(WorkspaceWire.reply(["canceled": true])) }
                    else { result(reply) }
                }) { url in
                    let payload = try await document.read(url)
                    return WorkspaceWire.reply(["document": payload])
                }
            case WorkspaceWire.ReserveFilenames.method:
                let request = try WorkspaceWire.ReserveFilenames(call.arguments)
                try perform(result: result) {
                    let names = try await self.store.reserveFilenames(request.selection)
                    return WorkspaceWire.reply(["names": names])
                }
            case WorkspaceWire.ExecutePlan.method:
                let plan = try WorkspaceWire.ExecutePlan(call.arguments)
                try perform(result: result) {
                    let item = try await self.store.execute(plan)
                    return WorkspaceWire.reply(try await self.store.bridgeMap(item))
                }
            case WorkspaceWire.RestoreVersion.method:
                let request = try WorkspaceWire.RestoreVersion(call.arguments)
                try perform(result: result) {
                    let item = try await self.store.restoreVersion(request.sessionId, request.processingId)
                    return WorkspaceWire.reply(try await self.store.bridgeMap(item))
                }
            case WorkspaceWire.VerifyReceipt.method:
                let request = try WorkspaceWire.VerifyReceipt(call.arguments)
                try perform(result: result) {
                    let item = try await self.store.requalify(request.sessionId, request.processingId)
                    return WorkspaceWire.reply(try await self.store.bridgeMap(item))
                }
        case WorkspaceWire.ReconnectOriginal.method:
            try beginReconnect(WorkspaceWire.ReconnectOriginal(call.arguments), result: result)
            case "processMetadata":
                let arguments = try Self.arguments(call.arguments)
                let id = try Self.identifier(arguments, "sessionId")
                let patch = try Self.metadataPatch(arguments)
                try perform(result: result) {
                    let session = try await self.store.processMetadata(sessionID: id, patch: patch)
                    return try await self.store.bridgeMap(session)
                }
            case "reserveOutputNames":
                let arguments = try Self.arguments(call.arguments)
                let ids = try Self.reservationIdentifiers(arguments)
                try perform(result: result) { try await self.store.reserveOutputNames(sessionIDs: ids) }
            case "verifyOriginal":
                let arguments = try Self.arguments(call.arguments)
                let id = try Self.identifier(arguments, "sessionId")
                let processingID = try Self.identifier(arguments, "processingId")
                try presentVerification(sessionID: id, processingID: processingID, result: result)
            case "process":
                let arguments = try Self.arguments(call.arguments)
                let id = try Self.identifier(arguments, "sessionId")
                let patch = try Self.patch(arguments)
                try perform(result: result) {
                    let session = try await self.store.process(sessionID: id, patch: patch)
                    return try await self.store.bridgeMap(session)
                }
            case WorkspaceWire.DeliveryHistory.method:
                _ = try WorkspaceWire.DeliveryHistory(call.arguments)
                try perform(result: result) { WorkspaceWire.reply(try await self.store.deliveryHistory()) }
            case WorkspaceWire.ResolveDelivery.method:
                let request = try WorkspaceWire.ResolveDelivery(call.arguments)
                try perform(result: result) { WorkspaceWire.reply(try await self.store.resolveDelivery(request)) }
            case WorkspaceWire.Deliver.method:
                let request = try WorkspaceWire.Deliver(call.arguments)
                guard let kind = DeliveryDestination(rawValue: request.kind), kind != .automatic,
                      Set(request.selection.keys) == ["items"] else { throw NativeMediaError.invalidArgument }
                let items = try Self.parseBatchItems(request.selection)
                try deliver(kind, items: items, includeReceipt: true) { outcome in
                    if let reply = outcome as? [String: Any] { result(WorkspaceWire.reply(reply)) }
                    else { result(outcome) }
                }
            case "exportFiles":
                try deliver(.files, items: Self.singleDelivery(call.arguments), result: result)
            case "exportFilesBatch":
                try deliver(.files, items: Self.parseBatchItems(Self.arguments(call.arguments)), result: result)
            case "shareFiles":
                try deliver(.share, items: Self.singleDelivery(call.arguments), result: result)
            case "shareFilesBatch":
                try deliver(.share, items: Self.parseBatchItems(Self.arguments(call.arguments)), result: result)
            case "cancel":
                gate.requestCancellation(); task?.cancel()
                // Dismiss only a waiting picker. Once extraction/processing is
                // underway, cancellation waits for its true native completion.
                if task == nil, let picker = presentedPicker, let token = gate.token {
                    // Dismissal alone does not tell us whether the provider wrote a copy.
                    let error = currentDelivery == nil
                        ? FlutterError(code: "canceled", message: "Operation canceled.", details: nil)
                        : Self.flutterError(DeliveryFailure.uncertain)
                    picker.dismiss(animated: true) { self.finish(token, value: error) }
                }
                result(nil)
            case "deleteSession":
                let id = try Self.identifier(Self.arguments(call.arguments), "sessionId")
                try perform(result: result) { try await self.store.delete(id); return nil }
            case "clearSessions":
                try perform(result: result) { try await self.store.clear(); return nil }
            case "openICloud":
                guard !gate.busy else { throw NativeMediaError.busy }
                UIApplication.shared.open(URL(string: "https://www.icloud.com/photos/")!, options: [:]) { opened in
                    result(opened ? nil : FlutterError(code: "unsupported", message: "Safari could not open iCloud Photos.", details: nil))
                }
            case "openUrl":
                guard !gate.busy else { throw NativeMediaError.busy }
                let rawUrl = try Self.string(Self.arguments(call.arguments), "url")
                guard let url = URL(string: rawUrl), url.scheme?.lowercased() == "https" else {
                    throw NativeMediaError.unsupported("Only secure web links can be opened.")
                }
                UIApplication.shared.open(url, options: [:]) { opened in
                    result(opened ? nil : FlutterError(code: "unsupported", message: "Could not open URL.", details: nil))
                }
            case "openSupportEmail":
                guard !gate.busy else { throw NativeMediaError.busy }
                UIApplication.shared.open(Self.supportEmailURL, options: [:]) { opened in
                    result(opened ? nil : FlutterError(code: "email_unavailable",
                        message: "No email app could open. Install or configure an email app, then try again, or email vxti.dev@gmail.com with the subject Metadata Editor Support.", details: nil))
                }
            case "openLocationPicker":
                guard !gate.busy else { throw NativeMediaError.busy }
                let args = try Self.arguments(call.arguments)
                guard Set(args.keys) == Set(["latitude", "longitude", "appearance"]) else { throw NativeMediaError.invalidArgument }
                let appearance = try Self.locationAppearance(args["appearance"])
                let (initialLat, initialLng) = try Self.locationPoint(args)
                try presentLocationPicker(initialLat: initialLat, initialLng: initialLng,
                                          appearance: appearance, result: result)
            case "getHostDevice":
                result(Self.detectHostDevice())
            default: result(FlutterMethodNotImplemented)
            }
        } catch { result(Self.flutterError(error)) }
    }

    private func start(_ result: @escaping FlutterResult) throws -> UUID {
        let token = try gate.begin()
        pendingResult = result
        return token
    }

    static func reservationIdentifiers(_ arguments: [String: Any]) throws -> [UUID] {
        guard Set(arguments.keys) == ["sessionIds"], let raw = arguments["sessionIds"] as? [String],
              !raw.isEmpty, raw.count <= NativeSessionStore.maximumSessions else { throw NativeMediaError.invalidArgument }
        let ids = try raw.map { try identifier(["sessionId": $0], "sessionId") }
        guard Set(ids).count == ids.count else { throw NativeMediaError.invalidArgument }
        return ids
    }

    private func perform(result: @escaping FlutterResult, operation: @escaping @MainActor () async throws -> Any?) throws {
        let token = try start(result)
        task = Task {
            do {
                let value = try await operation()
                // A completed journal deletion is reported even if cancellation
                // arrived during it; imports/process explicitly check before commit.
                finish(token, value: value)
            } catch { finish(token, value: Self.flutterError(error)) }
        }
    }

    private static func singleDelivery(_ raw: Any?) throws -> [DeliveryItem] {
        let data = try arguments(raw)
        return try parseBatchItems(["items": [data]])
    }

    private func deliver(_ kind: DeliveryDestination, items: [DeliveryItem], includeReceipt: Bool = false,
                         result: @escaping FlutterResult) throws {
        let token = try start(result)
        task = Task {
            do {
                if kind == .photos {
                    try await PhotosResource.addPermission()
                    try Task.checkCancellation()
                }
                let intent = try await store.prepareDelivery(kind, items: items)
                currentDelivery = (intent, includeReceipt)
                try Task.checkCancellation()
                guard gate.isCurrent(token), !gate.canceled else { throw NativeMediaError.canceled }
                switch kind {
                case .files, .archive:
                    try presentExport(urls: intent.files, token: token)
                    task = nil
                case .share:
                    try presentShare(urls: intent.files, token: token)
                    task = nil
                case .photos:
                    guard self.license.allowsAccess else {
                        throw NativeMediaError.unsupported("Activate your Zlarp license to export.")
                    }
                    try await PhotosResource.add(intent.files)
                    // PhotoKit confirms one atomic change. A late UI cancellation
                    // cannot undo a committed library addition.
                    finish(token, value: ["completed": true])
                case .automatic:
                    throw NativeMediaError.invalidArgument
                }
            } catch {
                finish(token, value: Self.flutterError(error))
            }
        }
    }

    private func finish(_ token: UUID, value: Any?) {
        guard gate.isCurrent(token), finishingDelivery == nil else { return }
        guard let (intent, includeReceipt) = currentDelivery else { releaseGate(token, value: value); return }
        finishingDelivery = token
        let outcome: DeliveryOutcome
        if let error = value as? FlutterError {
            if error.code == "canceled" { outcome = .canceled }
            else if error.code == "save_uncertain" { outcome = .pending }
            else { outcome = .failed }
        } else if let done = (value as? [String: Any])?["completed"] as? Bool {
            outcome = done ? (intent.kind == .share ? .handedOff : .saved) : .canceled
        } else { outcome = .pending }
        task = Task {
            var response = value
            do {
                try await store.finishDelivery(intent, outcome: outcome)
                if outcome == .pending {
                    response = Self.flutterError(DeliveryFailure.uncertain)
                } else if includeReceipt, var reply = value as? [String: Any] {
                    reply["receipt"] = intent.receipt.uuidString
                    response = reply
                }
            } catch {
                response = Self.flutterError(DeliveryFailure.uncertain)
            }
            intent.releaseArchive()
            releaseGate(token, value: response)
        }
    }

    private func releaseGate(_ token: UUID, value: Any?) {
        guard gate.finish(token) else { return }
        importMeter = nil
        currentDelivery = nil
        finishingDelivery = nil
        if let (document, file) = documentToRelease {
            document.release(file)
            documentToRelease = nil
        }
        let completion = pendingResult
        pendingResult = nil; task = nil; pickerDelegate = nil; presentedPicker = nil
        completion?(value)
    }

    private func presenter() throws -> UIViewController {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.filter({ $0.activationState == .foregroundActive }).flatMap(\.windows).first(where: \.isKeyWindow),
              var controller = window.rootViewController else { throw NativeMediaError.unsupported("The app has no active presentation window.") }
        while let next = controller.presentedViewController { controller = next }
        guard !controller.isBeingDismissed, !controller.isBeingPresented else { throw NativeMediaError.busy }
        return controller
    }

    private typealias RecoveryPicker = (lease: UUID, request: WorkspaceWire.ReconnectOriginal)

    private func beginReconnect(_ request: WorkspaceWire.ReconnectOriginal, result: @escaping FlutterResult) throws {
        let completed: FlutterResult = { value in
            if let record = value as? [String: Any] { result(WorkspaceWire.reply(record)) }
            else if value == nil { result(WorkspaceWire.reply(["canceled": true])) }
            else { result(value) }
        }
        let token = try start(completed)
        task = Task {
            do {
                // A previous pick might already be durable even if its reply was lost.
                let prior = try await store.confirmedReconnect(request)
                if let prior {
                    let record = try await store.bridgeMap(prior)
                    try Task.checkCancellation()
                    finish(token, value: record)
                    return
                }
                try Task.checkCancellation()
                guard gate.isCurrent(token), !gate.canceled else { throw NativeMediaError.canceled }
                let recovery: RecoveryPicker = (token, request)
                if request.photos {
                    try presentPhotos(result: completed, recovery: recovery)
                } else {
                    try presentFiles(result: completed, recovery: recovery)
                    task = nil
                }
            } catch { finish(token, value: Self.flutterError(error)) }
        }
    }

    // Opening, reconnecting and verifying an original all accept the same file types.
    static let editableTypes: [UTType] = [.jpeg, .heic, .heif, .png, .mpeg4Movie, .quickTimeMovie]

    private func presentFiles(result: @escaping FlutterResult, batch: Bool = false, request: UUID? = nil,
                              inspection: Bool = false, recovery: RecoveryPicker? = nil) throws {
        let controller = try presenter()
        let token = try recovery?.lease ?? start(result)
        let types: [UTType] = inspection ? [.image, .movie, .rawImage] : Self.editableTypes
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = batch
        let delegate = NativePickerDelegate(token: token)
        delegate.onFiles = { [weak self, weak picker] token, urls in
            guard let self, self.gate.isCurrent(token), !self.gate.canceled else { return }
            picker?.dismiss(animated: true)
            self.presentedPicker = nil
            if inspection, let request { self.inspectFiles(urls, token: token, request: request) }
            else { self.acquire(urls.map { Selection.file($0) }, token: token, request: request, batch: batch, recovery: recovery?.request) }
        }
        delegate.onCancel = { [weak self] token in
            if inspection { self?.finish(token, value: WorkspaceWire.reply(["reports": []])) }
            else { self?.finish(token, value: batch ? ["sessions": [], "errors": [], "canceled": true] : nil) }
        }
        #if targetEnvironment(simulator)
        if let selectDocuments {
            let documents = selectDocuments()
            if documents.isEmpty { delegate.onCancel?(token) }
            else { delegate.onFiles?(token, documents) }
            return
        }
        #endif
        picker.delegate = delegate; pickerDelegate = delegate; presentedPicker = picker
        picker.presentationController?.delegate = delegate
        controller.present(picker, animated: true)
        picker.presentationController?.delegate = delegate
    }

    private func presentPhotos(result: @escaping FlutterResult, batch: Bool = false,
                               source: ImportSource = .original, request: UUID? = nil, inspection: Bool = false,
                               recovery: RecoveryPicker? = nil) throws {
        let original = try presenter()
        let token = try recovery?.lease ?? start(result)
        task = Task {
            do {
                var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                if authorization == .notDetermined { authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                try Task.checkCancellation()
                guard authorization == .authorized || authorization == .limited else { throw NativeMediaError.permission }
                try await gate.awaitPresentation(token) {
                    (try? self.presenter()) === original
                }
                try Task.checkCancellation()
                guard gate.isCurrent(token), !gate.canceled, try presenter() === original else {
                    throw NativeMediaError.canceled
                }
                var configuration = PHPickerConfiguration(photoLibrary: .shared())
                configuration.selectionLimit = batch ? NativeSessionStore.maximumSessions : 1
                configuration.selection = .ordered
                configuration.filter = .any(of: [.images, .videos])
                configuration.preferredAssetRepresentationMode = .current
                let picker = PHPickerViewController(configuration: configuration)
                let delegate = NativePickerDelegate(token: token)
                delegate.onPhotos = { [weak self, weak picker] token, results in
                    guard let self, self.gate.isCurrent(token), !self.gate.canceled else { return }
                    picker?.dismiss(animated: true); self.presentedPicker = nil
                    if inspection, let request {
                        self.inspectPhoto(results, token: token, request: request)
                        return
                    }
                    let selection = results.map { Selection.photo($0.assetIdentifier, source) }
                    self.acquire(selection, token: token, request: request, batch: batch, recovery: recovery?.request)
                }
                delegate.onCancel = { [weak self] token in
                    if inspection { self?.finish(token, value: WorkspaceWire.reply(["reports": []])) }
                    else { self?.finish(token, value: batch ? ["sessions": [], "errors": [], "canceled": true] : nil) }
                }
                picker.delegate = delegate
                pickerDelegate = delegate; presentedPicker = picker
                original.present(picker, animated: true)
                picker.presentationController?.delegate = delegate
                task = nil
            } catch { finish(token, value: Self.flutterError(error)) }
        }
    }

    private func presentExport(urls: [URL], token: UUID) throws {
        guard self.license.allowsAccess else {
            throw NativeMediaError.unsupported("Activate your Zlarp license to export.")
        }
        let controller = try presenter()
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        let delegate = NativePickerDelegate(token: token)
        let expected = urls.count
        delegate.onFiles = { [weak self] token, destinations in
            guard let self, self.gate.isCurrent(token) else { return }
            let confirmed = self.currentDelivery?.request.providerOutcome(count: destinations.count)
                ?? (destinations.count == expected ? .saved : .pending)
            if confirmed == .pending {
                self.finish(token, value: Self.flutterError(DeliveryFailure.uncertain))
            } else {
                self.finish(token, value: ["completed": true])
            }
        }
        delegate.onCancel = { [weak self] token in self?.finish(token, value: ["completed": false]) }
        #if targetEnvironment(simulator)
        if let exportDocuments {
            let files = try exportDocuments(urls)
            // Match the asynchronous ordering of document picker callbacks.
            Task { @MainActor in delegate.onFiles?(token, files) }
            return
        }
        #endif
        picker.delegate = delegate; pickerDelegate = delegate; presentedPicker = picker
        controller.present(picker, animated: true)
        picker.presentationController?.delegate = delegate
    }

    private func presentShare(urls: [URL], token: UUID) throws {
        guard self.license.allowsAccess else {
            throw NativeMediaError.unsupported("Activate your Zlarp license to share.")
        }
        let controller = try presenter()
        let activity = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        activity.completionWithItemsHandler = { [weak self] _, completed, _, error in
            Task { @MainActor in
                guard let self, self.gate.isCurrent(token) else { return }
                guard error == nil else {
                    self.finish(token, value: Self.flutterError(DeliveryFailure.destination))
                    return
                }
                self.finish(token, value: ["completed": completed])
            }
        }
        presentedPicker = activity
        controller.present(activity, animated: true)
    }

    static func locationPoint(_ args: [String: Any]) throws -> (latitude: Double?, longitude: Double?) {
        if args["latitude"] is NSNull, args["longitude"] is NSNull { return (nil, nil) }
        guard let lat = args["latitude"] as? NSNumber, let lon = args["longitude"] as? NSNumber,
              CFGetTypeID(lat) != CFBooleanGetTypeID(), CFGetTypeID(lon) != CFBooleanGetTypeID(),
              abs(lat.doubleValue) <= 90, abs(lon.doubleValue) <= 180
        else { throw NativeMediaError.invalidArgument }
        return (lat.doubleValue, lon.doubleValue)
    }

    static func locationAppearance(_ raw: Any?) throws -> UIUserInterfaceStyle {
        guard let value = raw as? String else { throw NativeMediaError.invalidArgument }
        switch value {
        case "system": return .unspecified
        case "light": return .light
        case "dark": return .dark
        default: throw NativeMediaError.invalidArgument
        }
    }

    private func presentLocationPicker(initialLat: Double?, initialLng: Double?,
                                       appearance: UIUserInterfaceStyle, result: @escaping FlutterResult) throws {
        let controller = try presenter()
        let token = try start(result)
        let pickerVC = LocationPickerViewController(initialLat: initialLat, initialLng: initialLng) { [weak self] coord in
            guard let self, self.gate.isCurrent(token) else { return }
            if let c = coord {
                self.finish(token, value: ["latitude": c.latitude, "longitude": c.longitude])
            } else {
                self.finish(token, value: nil)
            }
        }
        let nav = UINavigationController(rootViewController: pickerVC)
        nav.overrideUserInterfaceStyle = appearance
        pickerVC.overrideUserInterfaceStyle = appearance
        let delegate = NativePickerDelegate(token: token)
        delegate.onCancel = { [weak self] token in self?.finish(token, value: nil) }
        pickerDelegate = delegate
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presentedPicker = nav
        controller.present(nav, animated: true)
        nav.presentationController?.delegate = delegate
    }

    static func arguments(_ value: Any?) throws -> [String: Any] {
        guard let map = value as? [String: Any] else { throw NativeMediaError.invalidArgument }
        return map
    }

    static func metadataPatch(_ arguments: [String: Any]) throws -> MetadataPatch {
        guard let map = arguments["patch"] as? [String: Any],
              Set(map.keys) == Set(["values", "removals"]) else { throw NativeMediaError.invalidArgument }
        do {
            let data = try JSONSerialization.data(withJSONObject: map)
            guard data.count <= 16_384 else { throw NativeMediaError.invalidArgument }
            let patch = try JSONDecoder().decode(MetadataPatch.self, from: data)
            try patch.validate()
            return patch
        } catch { throw NativeMediaError.invalidArgument }
    }

    static func parseBatchItems(_ arguments: [String: Any]) throws -> [(id: UUID, output: UUID, acknowledged: Bool)] {
        guard let items = arguments["items"] as? [[String: Any]], !items.isEmpty, items.count <= 100 else {
            throw NativeMediaError.invalidArgument
        }
        let parsed = try items.map { item -> (id: UUID, output: UUID, acknowledged: Bool) in
            let id = try Self.identifier(item, "sessionId"), output = try Self.identifier(item, "processingId")
            guard Set(item.keys) == ["sessionId", "processingId", "acknowledgeIncomplete"],
                  let raw = item["acknowledgeIncomplete"] as? NSNumber,
                  CFGetTypeID(raw) == CFBooleanGetTypeID() else { throw NativeMediaError.invalidArgument }
            return (id, output, raw.boolValue)
        }
        guard Set(parsed.map { $0.id }).count == parsed.count,
              Set(parsed.map { $0.output }).count == parsed.count else { throw NativeMediaError.invalidArgument }
        return parsed
    }

    private func inspectPhoto(_ results: [PHPickerResult], token: UUID, request: UUID) {
        guard let selected = results.first else {
            finish(token, value: WorkspaceWire.reply(["reports": []]))
            return
        }
        guard results.count == 1 else {
            finish(token, value: Self.flutterError(NativeMediaError.invalidArgument))
            return
        }
        task = Task {
            do {
                let reports = try await store.observePhoto(selected.assetIdentifier) { [weak self] index, total, step in
                    Task { @MainActor [weak self] in
                        guard let self, self.gate.isCurrent(token), !self.gate.canceled else { return }
                        if self.importMeter == nil { self.importMeter = ImportMeter(id: request, total: total) }
                        self.report(token, index, step)
                    }
                }
                try Task.checkCancellation()
                finish(token, value: WorkspaceWire.reply(["reports": reports.map { $0.bridgeMap() }]))
            } catch {
                finish(token, value: Self.flutterError(error))
            }
        }
    }

    private func inspectFiles(_ urls: [URL], token: UUID, request: UUID) {
        guard urls.count <= 2 else {
            finish(token, value: Self.flutterError(ReadOnlyIssue.count))
            return
        }
        importMeter = ImportMeter(id: request, total: urls.count)
        task = Task {
            do {
                var reports = [[String: Any]]()
                for (index, url) in urls.enumerated() {
                    try Task.checkCancellation()
                    let number = index + 1
                    report(token, number, ImportStep(.preparing))
                    let value = try await store.observeFile(url) { [weak self] phase, percent in
                        let step = ImportStep(phase, percent)
                        Task { @MainActor [weak self] in self?.report(token, number, step) }
                    }
                    try Task.checkCancellation()
                    reports.append(value.bridgeMap())
                }
                finish(token, value: WorkspaceWire.reply(["reports": reports]))
            } catch {
                finish(token, value: Self.flutterError(error))
            }
        }
    }

    private enum Selection {
        case file(URL)
        case photo(String?, ImportSource)
    }

    private func acquire(_ items: [Selection], token: UUID, request: UUID?, batch: Bool,
                         recovery: WorkspaceWire.ReconnectOriginal?) {
        guard !items.isEmpty else {
            finish(token, value: batch ? ["sessions": [], "errors": [], "canceled": true] : nil)
            return
        }
        guard items.count <= (batch ? NativeSessionStore.maximumSessions : 1) else {
            finish(token, value: FlutterError(code: "unsupported", message: "Select up to 100 items at a time.", details: nil))
            return
        }
        if let request { importMeter = ImportMeter(id: request, total: items.count) }
        task = Task {
            var sessions = [[String: Any]](), errors = [[String: String]]()
            for (offset, item) in items.enumerated() {
                if Task.isCancelled || gate.canceled { break }
                let number = offset + 1
                let feedback: ImportFeedback = { [weak self] phase, value in
                    let step = ImportStep(phase, value)
                    Task { @MainActor [weak self] in self?.report(token, number, step) }
                }
                report(token, number, ImportStep(.preparing))
                do {
                    guard self.license.allowsAccess else {
                        finish(token, value: FlutterError(code: "license_required",
                            message: "Activate your license to continue.", details: nil))
                        return
                    }
                    let session: NativeSession
                    switch item {
                    case .file(let url):
                    session = try await store.importFile(url, progress: feedback, recovery: recovery)
                    case .photo(let identifier, let source):
                        let resource = try await Self.photoResource(identifier, source: source)
                        try Task.checkCancellation()
                    session = try await store.importPhotoResource(resource, source: source, progress: feedback, recovery: recovery)
                    }
                    let value = try await store.bridgeMap(session)
                    if !batch { finish(token, value: value); return }
                    sessions.append(value)
                } catch {
                    if error is CancellationError || Task.isCancelled { break }
                    let failure = Self.flutterError(error)
                    if !batch { finish(token, value: failure); return }
                    errors.append(["name": "Item \(number)", "message": failure.message ?? "Select this item again."])
                }
            }
            let canceled = Task.isCancelled || gate.canceled
            if batch { finish(token, value: ["sessions": sessions, "errors": errors, "canceled": canceled]) }
            else { finish(token, value: Self.flutterError(NativeMediaError.canceled)) }
        }
    }

    private func report(_ token: UUID, _ item: Int, _ step: ImportStep) {
        guard gate.isCurrent(token), !gate.canceled,
              let value = importMeter?.advance(item, step) else { return }
        channel.invokeMethod("workspace.importProgress", arguments: value)
    }

    private nonisolated static func photoResource(_ identifier: String?, source: ImportSource) async throws -> PHAssetResource {
        guard let identifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
            throw NativeMediaError.permission
        }
        guard asset.mediaType == .image || asset.mediaType == .video else { throw ImportIssue.format }
        let resources = PHAssetResource.assetResources(for: asset)
        let index = try source.photoIndex(video: asset.mediaType == .video,
            live: asset.mediaSubtypes.contains(.photoLive), types: resources.map(\.type))
        return resources[index]
    }

    private func sendDocument(_ document: WorkspaceDocument, payload: [String: Any],
                              share: Bool, result: @escaping FlutterResult) throws {
        let token = try start { response in
            if let reply = response as? [String: Any] { result(WorkspaceWire.reply(reply)) }
            else { result(response) }
        }
        task = Task {
            do {
                let output = try await document.stage(payload)
                documentToRelease = (document, output)
                try Task.checkCancellation()
                if share { try presentShare(urls: [output], token: token) }
                else { try presentExport(urls: [output], token: token) }
                task = nil
            } catch { finish(token, value: Self.flutterError(error)) }
        }
    }

    private func presentPresetImport(result: @escaping FlutterResult) throws {
        try presentSingleFile(types: [.json], result: result) { url in
            try await WorkspaceDocument.readLegacyPreset(url)
        }
    }

    private func presentVerification(sessionID: UUID, processingID: UUID, result: @escaping FlutterResult) throws {
        try presentSingleFile(types: Self.editableTypes, result: result) { url in
            try await self.store.verifyOriginal(sessionID: sessionID, processingID: processingID, providerURL: url)
        }
    }

    private func presentSingleFile(types: [UTType], result: @escaping FlutterResult,
                                   operation: @escaping @MainActor (URL) async throws -> Any?) throws {
        let controller = try presenter(), token = try start(result)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = false
        let delegate = NativePickerDelegate(token: token)
        delegate.onFiles = { [weak self, weak picker] token, urls in
            guard let self, self.gate.isCurrent(token), !self.gate.canceled else { return }
            picker?.dismiss(animated: true); self.presentedPicker = nil
            guard urls.count == 1 else { self.finish(token, value: Self.flutterError(NativeMediaError.invalidArgument)); return }
            self.task = Task {
                do {
                    let value = try await operation(urls[0]); try Task.checkCancellation()
                    self.finish(token, value: value)
                } catch { self.finish(token, value: Self.flutterError(error)) }
            }
        }
        delegate.onCancel = { [weak self] token in self?.finish(token, value: nil) }
        picker.delegate = delegate; pickerDelegate = delegate; presentedPicker = picker
        controller.present(picker, animated: true); picker.presentationController?.delegate = delegate
    }

    static func identifier(_ map: [String: Any], _ key: String) throws -> UUID {
        guard let raw = map[key] as? String, let id = UUID(uuidString: raw) else { throw NativeMediaError.invalidArgument }
        return id
    }

    static func string(_ map: [String: Any], _ key: String) throws -> String {
        guard let raw = map[key] as? String, !raw.isEmpty else { throw NativeMediaError.invalidArgument }
        return raw
    }

    static func patch(_ arguments: [String: Any]) throws -> CameraPatch {
        guard let map = arguments["patch"] as? [String: Any], let make = map["make"] as? String,
              let model = map["model"] as? String else { throw NativeMediaError.invalidArgument }
        let lens: String?
        if let value = map["lens"], !(value is NSNull) {
            guard let text = value as? String else { throw NativeMediaError.invalidArgument }
            lens = text.isEmpty ? nil : text
        } else { lens = nil }
        let patch = CameraPatch(make: make, model: model, lens: lens)
        try patch.validate()
        return patch
    }

    static func detectHostDevice() -> [String: String] {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        var identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        #if targetEnvironment(simulator)
        if let simModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simModel.isEmpty {
            identifier = simModel
        }
        #endif
        return hostDevice(identifier: identifier)
    }

    static func hostDevice(identifier: String) -> [String: String] {
        let mapping: [String: (profileId: String, model: String)] = [
            "iPhone12,1": ("apple-iphone-11", "iPhone 11"),
            "iPhone12,3": ("apple-iphone-11-pro", "iPhone 11 Pro"),
            "iPhone12,5": ("apple-iphone-11-pro-max", "iPhone 11 Pro Max"),
            "iPhone12,8": ("apple-iphone-se-2nd-generation", "iPhone SE (2nd generation)"),
            "iPhone13,1": ("apple-iphone-12-mini", "iPhone 12 mini"),
            "iPhone13,2": ("apple-iphone-12", "iPhone 12"),
            "iPhone13,3": ("apple-iphone-12-pro", "iPhone 12 Pro"),
            "iPhone13,4": ("apple-iphone-12-pro-max", "iPhone 12 Pro Max"),
            "iPhone14,2": ("apple-iphone-13-pro", "iPhone 13 Pro"),
            "iPhone14,3": ("apple-iphone-13-pro-max", "iPhone 13 Pro Max"),
            "iPhone14,4": ("apple-iphone-13-mini", "iPhone 13 mini"),
            "iPhone14,5": ("apple-iphone-13", "iPhone 13"),
            "iPhone14,6": ("apple-iphone-se-3rd-generation", "iPhone SE (3rd generation)"),
            "iPhone14,7": ("apple-iphone-14", "iPhone 14"),
            "iPhone14,8": ("apple-iphone-14-plus", "iPhone 14 Plus"),
            "iPhone15,2": ("apple-iphone-14-pro", "iPhone 14 Pro"),
            "iPhone15,3": ("apple-iphone-14-pro-max", "iPhone 14 Pro Max"),
            "iPhone15,4": ("apple-iphone-15", "iPhone 15"),
            "iPhone15,5": ("apple-iphone-15-plus", "iPhone 15 Plus"),
            "iPhone16,1": ("apple-iphone-15-pro", "iPhone 15 Pro"),
            "iPhone16,2": ("apple-iphone-15-pro-max", "iPhone 15 Pro Max"),
            "iPhone17,1": ("apple-iphone-16-pro", "iPhone 16 Pro"),
            "iPhone17,2": ("apple-iphone-16-pro-max", "iPhone 16 Pro Max"),
            "iPhone17,3": ("apple-iphone-16", "iPhone 16"),
            "iPhone17,4": ("apple-iphone-16-plus", "iPhone 16 Plus"),
            "iPhone17,5": ("apple-iphone-16e", "iPhone 16e"),
            "iPhone18,1": ("apple-iphone-17-pro", "iPhone 17 Pro"),
            "iPhone18,2": ("apple-iphone-17-pro-max", "iPhone 17 Pro Max"),
            "iPhone18,3": ("apple-iphone-17", "iPhone 17"),
            "iPhone18,4": ("apple-iphone-air", "iPhone Air"),
            "iPhone18,5": ("apple-iphone-17e", "iPhone 17e"),
        ]
        var result = ["brand": "Apple", "model": "iPhone", "hardware": identifier]
        if let matched = mapping[identifier] { result["profileId"] = matched.profileId; result["model"] = matched.model }
        return result
    }

    static func startupError(_ error: Error) -> FlutterError {
        let native = error as NSError
        if (error as? WorkspaceLedger.OpenFailure)?.full == true ||
            (native.domain == NSCocoaErrorDomain && native.code == NSFileWriteOutOfSpaceError) {
            return FlutterError(code: "disk_full", message: "Free space on your iPhone, then retry startup.", details: nil)
        }
        if error is WorkspaceLedger.OpenFailure {
            return FlutterError(code: "workspace_open", message: "Couldn’t open the project database. Retry startup.", details: nil)
        }
        if case NativeMediaError.storage = error {
            return FlutterError(code: "workspace_read", message: "Couldn’t open local projects. Retry startup.", details: nil)
        }
        if native.domain == NSCocoaErrorDomain {
            return FlutterError(code: "workspace_read", message: "Couldn’t access local files. Retry startup.", details: nil)
        }
        return flutterError(error)
    }

    static func flutterError(_ error: Error) -> FlutterError {
        let code: String, message: String
        if error is CancellationError { return FlutterError(code: "canceled", message: "Operation canceled.", details: nil) }
        switch error {
        case let issue as ReadOnlyIssue:
            code = "inspection"; message = issue.message
        case let issue as ImportIssue:
            code = "import"; message = issue.message
        case DeliveryFailure.addAccess: code = "photo_add_access"; message = "Allow adding to Photos in Settings, or export to Files."
        case DeliveryFailure.photos: code = "photo_save"; message = "Photos could not add the selected copies. Check storage and access or use Files."
        case DeliveryFailure.destination: code = "handoff"; message = "Sharing could not finish. Try another destination."
        case DeliveryFailure.uncertain, DeliveryFailure.previous: code = "save_uncertain"; message = "Check the destination before saving again."
        case DeliveryFailure.limit: code = "zip_limit"; message = "This ZIP needs to be under 4 GB. Choose fewer copies or export files separately."
        case NativeMediaError.busy: code = "busy"; message = "Wait for the current native operation to finish."
        case NativeMediaError.canceled: code = "canceled"; message = "Operation canceled."
            case NativeMediaError.permission: code = "permission"; message = "Allow access to the selected item in Settings → Photos, or browse Files."
        case NativeMediaError.invalidArgument, ProbeError.invalidPatch: code = "invalid_argument"; message = "Check the selected metadata values and current file."
        case NativeMediaError.notFound: code = "not_found"; message = "The selected session or current processed output is unavailable."
        case CleanupFailure.pending:
            code = "cleanup_pending"
            message = "Project removed. Open Storage to retry clearing temporary files."
        case NativeMediaError.sourceChanged:
            code = "source_changed"
            message = "The working file changed. Select the original again."
        case NativeMediaError.outputNameTaken:
            code = "name_in_use"
            message = "This filename is taken. Check Processed Media in Files before trying again."
        case NativeMediaError.storage: code = "storage"; message = "The local media copy or session journal could not be accessed safely."
        case NativeMediaError.unsupported(let detail): code = "unsupported"; message = Self.safeUnsupportedMessage(detail)
        case ProbeError.unsupported(let detail): code = "unsupported"; message = Self.safeUnsupportedMessage(detail)
        case ProbeError.malformed: code = "malformed"; message = "The file contains damaged or inconsistent media data. Try its original version."
        case ProbeError.outputExists: code = "storage"; message = "The output copy already exists. Retry processing to create a new copy."
        case ProbeError.sameFile: code = "invalid_argument"; message = "Source and output must be different files."
        case ProbeError.writeFailed: code = "processing"; message = "The metadata writer could not finish creating the edited copy. No new output is available."
        case ProbeError.readbackFailed: code = "readback"; message = "The edited metadata could not be read back as requested. No new output is available."
        case ProbeError.integrityMismatch: code = "integrity"; message = "The edited copy failed media preservation checks. No new output is available."
        default:
            let native = error as NSError
            if native.domain == NSCocoaErrorDomain {
                code = "storage"; message = "The local file could not be read or written. Check available storage and try again."
            } else if native.domain == "PHPhotosErrorDomain" {
                code = "storage"; message = "Photos could not retrieve this item. Check access and its iCloud download."
            } else {
                code = "processing"; message = "Native media processing failed. Retry with the original file. No new output is available."
            }
        }
        // Error descriptions and userInfo may embed filenames, filesystem URLs
        // and metadata. Expose only fixed stage tokens and known numeric codes.
        var diagnostics: [String: Any] = ["stage": code]
        if case ProbeError.integrityMismatch(let names) = error {
            let failedChecks = Self.safeIntegrityCheckIDs(names)
            if !failedChecks.isEmpty { diagnostics["failedChecks"] = failedChecks }
        }
        if !(error is NativeMediaError), !(error is ProbeError) {
            let native = error as NSError
            let domains = [NSCocoaErrorDomain, NSOSStatusErrorDomain, "AVFoundationErrorDomain", "PHPhotosErrorDomain"]
            diagnostics["nativeDomain"] = domains.contains(native.domain) ? native.domain : "other"
            diagnostics["nativeCode"] = native.code
        }
        return FlutterError(code: code, message: message, details: diagnostics)
    }

    /// Only closed, code-owned identifiers cross the channel. Never return the
    /// check detail: it can contain file URLs, resource names or metadata values.
    static func safeIntegrityCheckIDs(_ names: String) -> [String] {
        guard names.utf8.count <= 8_192 else { return [] }
        var known: [String: String] = [
            "container": "container",
            "requested camera metadata": "requested_camera_metadata",
            "requested metadata": "requested_metadata",
            "retained embedded metadata": "retained_metadata",
            "exposed embedded location": "retained_location",
            "exact complete file bytes": "complete_file_bytes",
            "image presentation": "image_presentation",
            "new EXIF bytes": "added_image_fields",
            "ImageIO exposed non-target properties": "image_properties",
            "ImageIO non-target properties": "image_properties",
            "JPEG compressed scans and coding segments": "jpeg_compressed_data",
            "JPEG non-target application/color blocks": "jpeg_retained_blocks",
            "PNG compressed pixels and non-target chunks": "png_compressed_data",
            "HEIC non-Exif item bytes": "heic_compressed_items",
            "HEIC item graph and properties": "heic_item_graph",
            "HEIC item graph": "heic_item_graph",
            "video track count": "video_track_count",
            "video exposed track inventory": "video_track_inventory",
            "video exposed duration": "video_duration",
            "video compressed samples": "video_compressed_samples",
            "movie media bytes": "movie_media_bytes",
            "movie playback tables": "movie_playback_tables",
            "requested movie dates": "requested_movie_dates",
            "requested removal across movie stores": "requested_movie_removal",
            "requested location across movie stores": "requested_movie_location",
            "Processing report status mismatch": "report_status",
            "Processing returned an inconsistent integrity report": "report_consistency"
        ]
        for index in 1...64 {
            known["track \(index) compressed data / timing / format"] = "video_samples_track_\(index)"
        }
        for field in MetadataPatch.supportedKeys(for: .mov) {
            known["AVFoundation target " + field] = "video_target_" + field
        }
        for field in MetadataPatch.supportedKeys(for: .png) {
            known["ImageIO target " + field] = "image_target_" + field
            known["TIFF target " + field] = "image_target_" + field
        }
        for field in MetadataPatch.allKeys {
            known["retained metadata field " + field] = "retained_metadata_field_" + field
        }
        known["retained metadata numeric key"] = "retained_metadata_numeric_key"
        known["retained metadata unnamed key"] = "retained_metadata_unnamed_key"
        known["retained metadata unrecognized key"] = "retained_metadata_unrecognized_key"
        known["retained metadata location tuple"] = "retained_metadata_location_tuple"
        let tokens = names.split(separator: ",", omittingEmptySubsequences: true)
        guard tokens.count <= 128 else { return [] }
        var seen = Set<String>(), result = [String]()
        for token in tokens {
            let name = String(token).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = known[name], seen.insert(id).inserted else { continue }
            result.append(id)
            if result.count == 32 { break }
        }
        return result
    }

    private static func safeUnsupportedMessage(_ detail: String) -> String {
        // Match known causes without returning interpolated file content.
        if detail.contains("Free up space") { return "Free up space on this iPhone and try again." }
        if detail.contains("incomplete integrity") { return "Review and acknowledge the incomplete integrity checks before export." }
        if detail.contains("Live Photos") { return "Choose a still image with Live turned off; Live Photos are unsupported." }
        if detail.contains("time zone") { return "Video dates require an explicit time zone. Check the date and time settings." }
        if detail.contains("ISO location is opaque") || detail.contains("Legacy movie location is opaque") {
            return "This video's location cannot be changed safely with only a map pin. In Manual editing, set Altitude along with the map location, or select Remove for latitude, longitude, and altitude together."
        }
        if detail.contains("Altitude requires a movie location") {
            return "To set altitude on this video, set a map pin or enter both latitude and longitude."
        }
        if detail.contains("Altitude-only removal") || detail.contains("Removing a movie location also removes its altitude") {
            return "This video has ISO location data. To remove its location, select Remove for latitude, longitude, and altitude together."
        }
        if detail == "Supplemental movie location records cannot be checked" {
            return "This video has extra metadata that prevents a location change. Leave Location unchanged or choose another video."
        }
        if detail.contains("timed metadata tracks") {
            return "This video has a timed metadata track, so its location cannot be changed safely. Leave Location unchanged or choose another video."
        }
        if detail.contains("fragmented") || detail.contains("movie brand") || detail.contains("movie atoms") {
            return "This video's container layout is not supported for lossless metadata editing. Try another original MP4 or MOV."
        }
        if detail.contains("removal") || detail.contains("Removal") || detail.contains("Scrubbing") || detail.contains("location editing") {
            return "This file contains additional metadata that prevents safe removal of the selected fields. Change the edit selection and retry."
        }
        if detail.contains("lens editing") || detail.contains("metadata representation") { return "One or more selected fields are unsupported for this media format." }
        if detail.contains("budget") || detail.contains("exceeds") { return "This file's metadata exceeds the supported processing limits." }
        return "The selected file or operation is unsupported. Try another original JPEG, HEIC, PNG, MP4 or MOV."
    }
}

@MainActor
private final class NativePickerDelegate: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    let token: UUID
    var onFiles: ((UUID, [URL]) -> Void)?
    var onPhotos: ((UUID, [PHPickerResult]) -> Void)?
    var onCancel: ((UUID) -> Void)?
    private var completed = false
    init(token: UUID) { self.token = token }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !completed else { return }; completed = true; onFiles?(token, urls)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancel() }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard !completed else { return }; completed = true; onPhotos?(token, results)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { cancel() }
    private func cancel() { guard !completed else { return }; completed = true; onCancel?(token) }
}
