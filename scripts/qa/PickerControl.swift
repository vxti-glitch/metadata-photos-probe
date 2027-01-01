// Swift 5 · PickerControl.swift · UIKit control, disposable iPhone Simulator only.
#if targetEnvironment(simulator)
import UIKit
import UniformTypeIdentifiers

@main
@MainActor
final class App: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Lab", sessionRole: session.role)
        configuration.delegateClass = Scene.self
        return configuration
    }
}

@MainActor
final class Scene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = TestPicker()
        self.window = window
        window.makeKeyAndVisible()
    }
}

@MainActor
final class TestPicker: UIViewController, UIDocumentPickerDelegate {
    let status = UILabel()
    var opened = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.frame = view.bounds
        status.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        status.textAlignment = .center
        status.text = "Waiting for delegate"
        view.addSubview(status)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !opened else { return }
        opened = true
        let flags = ProcessInfo.processInfo.arguments
        let types: [UTType] = [.jpeg, .heic, .png, .mpeg4Movie, .quickTimeMovie]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types,
                                                    asCopy: flags.contains("--copy"))
        picker.allowsMultipleSelection = !flags.contains("--single")
        if !flags.contains("--external") {
            picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        }
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        status.text = "Delegate returned"
        guard urls.count == 1, let source = urls.first else { return }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: source), let image = UIImage(data: data),
              image.size == CGSize(width: 1125, height: 2436) else {
            status.text = "Unreadable selection"
            return
        }
        status.text = "Opened control PNG"
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        status.text = "System cancellation"
    }
}
#endif
