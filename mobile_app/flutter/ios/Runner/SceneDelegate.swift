import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    // 冷启动由 URL scheme 拉起时先缓存回调地址，等 Dart 侧 getInitialCallbackUrl 取走
    forwardOneKeyUrls(connectionOptions.urlContexts, isInitial: true)
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    // 热启动/运行中收到回跳直接转给 Flutter
    if forwardOneKeyUrls(URLContexts, isInitial: false) {
      return
    }
    super.scene(scene, openURLContexts: URLContexts)
  }

  @discardableResult
  private func forwardOneKeyUrls(_ contexts: Set<UIOpenURLContext>, isInitial: Bool) -> Bool {
    guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else {
      return false
    }
    var handled = false
    for context in contexts {
      if appDelegate.handleOneKeyCallback(url: context.url, isInitial: isInitial) {
        handled = true
      }
    }
    return handled
  }
}
