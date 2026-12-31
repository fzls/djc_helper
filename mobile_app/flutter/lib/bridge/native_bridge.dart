import 'dart:convert';

import 'package:flutter/services.dart';

/// Android 原生能力：前台服务、定时任务、通知/精确闹钟权限、APK 安装。
class NativeBridge {
  static const MethodChannel channel = MethodChannel('com.djchelper/native');

  static void setMethodCallHandler(
      Future<dynamic> Function(MethodCall call)? handler) {
    channel.setMethodCallHandler(handler);
  }

  static Future<T?> _invoke<T>(String method, [dynamic arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } catch (_) {
      return null;
    }
  }

  static Future<void> startRunService() async {
    await _invoke<bool>('startForegroundService');
  }

  static Future<void> stopRunService() async {
    await _invoke<bool>('stopForegroundService');
  }

  /// 运行中刷新实时通知/超级岛上的进度与文案
  static Future<void> updateRunNotification({
    required String title,
    required String text,
    required String shortText,
    required int progress,
    required int max,
  }) async {
    await _invoke<bool>('updateRunNotification', {
      'title': title,
      'text': text,
      'shortText': shortText,
      'progress': progress,
      'max': max,
    });
  }

  /// 请求停止后把常驻通知切到「正在停止」，保持进度条直到运行收尾
  static Future<void> markRunStopping() async {
    await _invoke<bool>('markRunStopping');
  }

  /// 运行收尾：展示完成态并按需投递可划掉的结果通知，随后停止前台服务
  static Future<void> finishRunService(Map<String, dynamic> payload) async {
    await _invoke<bool>('finishRunService', payload);
  }

  static Future<bool> consumeScheduledRun() async {
    return (await _invoke<bool>('consumeScheduledRun')) ?? false;
  }

  /// 本次定时触发对应的定时任务 id（无则返回 null）
  static Future<String?> consumeScheduledRunId() async {
    return await _invoke<String>('consumeScheduledRunId');
  }

  /// 用户点击结果通知后待打开的运行记录 id（消费一次后清空）
  static Future<String?> consumeOpenRunHistory() async {
    return await _invoke<String>('consumeOpenRunHistory');
  }

  static Future<bool> hasNotificationPermission() async {
    return (await _invoke<bool>('hasNotificationPermission')) ?? true;
  }

  static Future<bool> requestNotificationPermission() async {
    return (await _invoke<bool>('requestNotificationPermission')) ?? true;
  }

  static Future<bool> canScheduleExactAlarms() async {
    return (await _invoke<bool>('canScheduleExactAlarms')) ?? true;
  }

  static Future<void> openExactAlarmSettings() async {
    await _invoke<bool>('openExactAlarmSettings');
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    return (await _invoke<bool>('isIgnoringBatteryOptimizations')) ?? true;
  }

  static Future<void> requestIgnoreBatteryOptimizations() async {
    await _invoke<bool>('requestIgnoreBatteryOptimizations');
  }

  static Future<bool> openBackgroundSettings() async {
    return (await _invoke<bool>('openBackgroundSettings')) ?? false;
  }

  /// 返回键最小化到后台：不销毁 Activity/FlutterEngine，保留 Python 运行时与桥接
  static Future<bool> moveTaskToBack() async {
    return (await _invoke<bool>('moveTaskToBack')) ?? false;
  }

  /// 把本 App 任务切回前台（一键授权超时/失败后收起仍在前台的手机 QQ 授权页）
  static Future<bool> bringAppToFront() async {
    return (await _invoke<bool>('bringAppToFront')) ?? false;
  }

  /// QQ 授权页自动点击的无障碍服务是否已开启
  static Future<bool> isAccessibilityServiceEnabled() async {
    return (await _invoke<bool>('isAccessibilityServiceEnabled')) ?? false;
  }

  /// 打开系统无障碍设置页（用于开启 QQ 授权页自动点击服务）
  static Future<void> openAccessibilitySettings() async {
    await _invoke<bool>('openAccessibilitySettings');
  }

  /// 一键登录发起时打开「同意」自动点击时间窗口；服务未开启返回 false
  static Future<bool> enableConsentAutoClick({int seconds = 45}) async {
    return (await _invoke<bool>('enableConsentAutoClick', {'seconds': seconds})) ??
        false;
  }

  static Future<bool> openNotificationSettings() async {
    return (await _invoke<bool>('openNotificationSettings')) ?? false;
  }

  static Future<bool> openBatteryOptimizationSettings() async {
    return (await _invoke<bool>('openBatteryOptimizationSettings')) ?? false;
  }

  static Future<bool> canDrawOverlays() async {
    return (await _invoke<bool>('canDrawOverlays')) ?? true;
  }

  static Future<void> openOverlaySettings() async {
    await _invoke<bool>('openOverlaySettings');
  }

  static Future<bool> canInstallPackages() async {
    return (await _invoke<bool>('canInstallPackages')) ?? true;
  }

  static Future<int> getAndroidSdkInt() async {
    return (await _invoke<int>('getAndroidSdkInt')) ?? 31;
  }

  static Future<bool> openDefaultLinksSettings() async {
    return (await _invoke<bool>('openDefaultLinksSettings')) ?? false;
  }

  static Future<bool> installApk(String filepath) async {
    return (await _invoke<bool>('installApk', {'filepath': filepath})) ?? false;
  }

  static Future<List<Map<String, dynamic>>> getSchedules() async {
    final raw = await _invoke<String>('getSchedules') ?? '[]';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (_) {}
    return <Map<String, dynamic>>[];
  }

  static Future<bool> saveSchedules(
      List<Map<String, dynamic>> schedules) async {
    final json = jsonEncode(schedules);
    return (await _invoke<bool>('saveSchedules', {'json': json})) ?? true;
  }
}
