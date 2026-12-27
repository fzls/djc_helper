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

  /// 与 Android 端 com.djchelper/onekey 通道对齐；iOS 端一键登录（wtloginmqq）不可用，保留回调入口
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
