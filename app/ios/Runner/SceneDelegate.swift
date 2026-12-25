import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private let secureField = UITextField()
  private var protected = false
  private let cover = UIView()

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    protectWindow()
    cover.removeFromSuperview()
  }

  // iOS photographs the app for the app switcher just after this.
  override func sceneWillResignActive(_ scene: UIScene) {
    if let window = window {
      cover.frame = window.bounds
      cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      cover.backgroundColor = .systemBackground
      window.addSubview(cover)
    }
    super.sceneWillResignActive(scene)
  }

  /// iOS has no public way to forbid screenshots. It does leave secure text
  /// fields out of captures, so the window is drawn inside one. This is
  /// undocumented and may stop working in any iOS release: retest each time.
  /// ScreenGuard's detection is the fallback.
  private func protectWindow() {
    guard !protected, let window = window, let parent = window.layer.superlayer
    else { return }
    secureField.isSecureTextEntry = true
    secureField.isUserInteractionEnabled = false
    secureField.layoutIfNeeded()
    guard let secureLayer = secureField.layer.sublayers?.last else { return }
    parent.addSublayer(secureField.layer)
    secureLayer.addSublayer(window.layer)
    protected = true
  }
}
