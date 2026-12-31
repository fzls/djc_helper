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

  static Future<bool> consumeScheduledRun() async {
    return (await _invoke<bool>('consumeScheduledRun')) ?? false;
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
