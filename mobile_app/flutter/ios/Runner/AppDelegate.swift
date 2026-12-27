import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var nativeChannel: FlutterMethodChannel?
  private var oneKeyChannel: FlutterMethodChannel?
  private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
  private var runTimerDisabled = false
  private var pendingCallbackUrl: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    registerNativeChannel(messenger: messenger)
    registerOneKeyChannel(messenger: messenger)
  }

  /// 与 Android 端 MainActivity 的 com.djchelper/native 通道对齐（不支持的能力返回安全默认值）
  private func registerNativeChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.djchelper/native", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "consumeScheduledRun":
        result(false)
      case "startForegroundService":
        self.beginRunBackgroundTask()
        result(true)
      case "stopForegroundService":
        self.endRunBackgroundTask()
        result(true)
      case "getSchedules":
        result("[]")
      case "saveSchedules":
        // iOS 暂无与 Android AlarmManager 等价的后台定时调度能力
        result(false)
      case "canScheduleExactAlarms":
        result(false)
      case "openExactAlarmSettings":
        result(true)
      case "requestNotificationPermission":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          DispatchQueue.main.async { result(granted) }
        }
      case "hasNotificationPermission":
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          let granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
          DispatchQueue.main.async { result(granted) }
        }
      case "isIgnoringBatteryOptimizations":
        result(true)
      case "requestIgnoreBatteryOptimizations":
        result(true)
      case "canDrawOverlays":
        result(true)
      case "openOverlaySettings":
        result(true)
      case "openBackgroundSettings":
        result(false)
      case "canInstallPackages":
        result(false)
      case "installApk":
        result(false)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    nativeChannel = channel
  }

  /// 与 Android 端 com.djchelper/onekey 通道对齐：接收手机 QQ 一键登录回跳（djcmobile:// 或 ssl.ptlogin2.qq.com/jump）
  private func registerOneKeyChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.djchelper/onekey", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "getInitialCallbackUrl" {
        let url = self?.pendingCallbackUrl
        self?.pendingCallbackUrl = nil
        result(url)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    oneKeyChannel = channel
  }

  /// 处理 QQ 一键登录回跳 URL，返回是否为需要接管的回调地址（供 SceneDelegate 转发）。
  /// isInitial 为 true 表示冷启动时由 URL 拉起：先缓存，等 Dart 侧 getInitialCallbackUrl 取走；
  /// 否则直接推给 Flutter；若 channel 尚未建立同样先缓存。
  func handleOneKeyCallback(url: URL, isInitial: Bool) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    let host = url.host?.lowercased() ?? ""
    let path = url.path
    let isOneKeyURL = scheme == "djcmobile" || (scheme == "https" && host == "ssl.ptlogin2.qq.com" && path.hasPrefix("/jump"))
    guard isOneKeyURL else { return false }
    let raw = url.absoluteString
    if isInitial {
      pendingCallbackUrl = raw
    } else if let channel = oneKeyChannel {
      channel.invokeMethod("onOneKeyCallback", arguments: raw)
    } else {
      pendingCallbackUrl = raw
    }
    return true
  }

  /// 对齐 Android 前台服务：运行期间申请后台执行时间，并保持屏幕常亮（避免 iOS 息屏后立即挂起任务）
  private func beginRunBackgroundTask() {
    UIApplication.shared.isIdleTimerDisabled = true
    runTimerDisabled = true
    if backgroundTaskId == .invalid {
      backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "djc_helper_run") { [weak self] in
        guard let self = self else { return }
        if self.backgroundTaskId != .invalid {
          UIApplication.shared.endBackgroundTask(self.backgroundTaskId)
          self.backgroundTaskId = .invalid
        }
      }
    }
  }

  private func endRunBackgroundTask() {
    if runTimerDisabled {
      UIApplication.shared.isIdleTimerDisabled = false
      runTimerDisabled = false
    }
    if backgroundTaskId != .invalid {
      UIApplication.shared.endBackgroundTask(backgroundTaskId)
      backgroundTaskId = .invalid
    }
  }
}
