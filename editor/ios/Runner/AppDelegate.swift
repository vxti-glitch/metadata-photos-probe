import Flutter
import UIKit
#if targetEnvironment(simulator) && EDITOR_DISPOSABLE_PHOTOS
import Photos
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var mediaBridge: NativeMediaBridge?
  private var licenseBridge: ZlarpLicenseBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    #if targetEnvironment(simulator) && EDITOR_DISPOSABLE_PHOTOS
    if ProcessInfo.processInfo.arguments.contains("--editor-qa-photos") {
      Task { @MainActor in await self.requestSimulatorAccess() }
    }
    #endif
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  #if targetEnvironment(simulator) && EDITOR_DISPOSABLE_PHOTOS
  // Runs in its own hosted UI test launch. Only iOS can grant the permission.
  @MainActor private func requestSimulatorAccess() async {
    for _ in 0..<200 {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      if let window = scenes.filter({ $0.activationState == .foregroundActive })
          .flatMap(\.windows).first(where: \.isKeyWindow) {
        let read = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        let add = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        let status = UILabel(frame: CGRect(x: 12, y: 84, width: 285, height: 44))
        status.text = "Library access \(read.rawValue) \(add.rawValue)"
        status.accessibilityIdentifier = "editor.library.\(read.rawValue).\(add.rawValue)"
        #if EDITOR_REMOTE_QA
        if read == .limited {
          let visible = PHAsset.fetchAssets(with: nil).count
          status.accessibilityIdentifier = "editor.limited.\(visible)"
        }
        #endif
        status.backgroundColor = .systemBackground
        status.isAccessibilityElement = true
        window.addSubview(status)
        return
      }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
  }
  #endif

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    licenseBridge = ZlarpLicenseBridge(messenger: engineBridge.applicationRegistrar.messenger())
    mediaBridge = NativeMediaBridge(messenger: engineBridge.applicationRegistrar.messenger())
    #if targetEnvironment(simulator) && EDITOR_REMOTE_QA
    if let mediaBridge {
      SimulatorProvider.mountFixtures(on: mediaBridge, messenger: engineBridge.applicationRegistrar.messenger())
    }
    #endif
  }
}
