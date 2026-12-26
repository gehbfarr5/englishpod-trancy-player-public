import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private var launchCover: UIViewController?

  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)
    // iOS may animate the switcher snapshot even when it discards the process.
    // Capture the same artwork used by the system launch screen in that case.
    guard launchCover == nil, let window,
          let cover = UIStoryboard(name: "LaunchScreen", bundle: nil)
            .instantiateInitialViewController() else { return }
    launchCover = cover
    UIView.performWithoutAnimation {
      cover.view.frame = window.bounds
      cover.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      cover.view.isUserInteractionEnabled = false
      window.addSubview(cover.view)
      cover.view.layoutIfNeeded()
    }
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    // Resume the current Flutter screen without replaying the startup animation.
    launchCover?.view.removeFromSuperview()
    launchCover = nil
    super.sceneWillEnterForeground(scene)
  }
}
