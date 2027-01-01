// Swift 5 · SceneDelegate.swift · iOS 17 · retain the launch artwork through Flutter presentation.
import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {}

final class EditorViewController: FlutterViewController {
    private(set) weak var launchBackdrop: UIView?

    override func viewDidLoad() {
        super.viewDidLoad()
        // Flutter fades its splash as soon as rendering starts. Metal may still
        // present a black surface until the view-rendered callback.
        guard !isDisplayingFlutterUI, let splash = splashScreenView,
              splash.superview === view,
              let backdrop = UIStoryboard(name: "LaunchScreen", bundle: .main)
                .instantiateInitialViewController()?.view else { return }
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.isUserInteractionEnabled = false
        backdrop.accessibilityElementsHidden = true
        view.insertSubview(backdrop, belowSubview: splash)
        launchBackdrop = backdrop
        setFlutterViewDidRenderCallback { [weak backdrop] in
            backdrop?.removeFromSuperview()
        }
        // A failed engine or a replaced callback must never leave a cover.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak backdrop] in
            backdrop?.removeFromSuperview()
        }
    }
}
