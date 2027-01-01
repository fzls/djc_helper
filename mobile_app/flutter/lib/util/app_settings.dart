import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// 本机 UI 偏好（不写入 config.toml，避免影响 PC 配置导入/导出）。
class AppSettings {
  /// 默认跟随系统；可选浅色 / 深色，只保存在本机设置文件里。
  static final ValueNotifier<ThemeMode> themeMode =
      ValueNotifier<ThemeMode>(ThemeMode.system);

  static Future<File> _settingsFile() async {
    final dir = Platform.isIOS
        ? await getApplicationSupportDirectory()
        : await getApplicationDocumentsDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}/ui_settings.json');
  }

  /// 手机端独立的一键登录开关（默认开启，存本机，不随配置二维码导入导出）。
  /// 与 Python mobile_adapter/qq_login.py 读取的 mobile_one_key_login_enabled 键保持一致。
  static final ValueNotifier<bool> mobileOneKeyLogin =
      ValueNotifier<bool>(true);

  static Future<Map<String, dynamic>> _readMap() async {
    try {
      final file = await _settingsFile();
      if (!await file.exists()) return <String, dynamic>{};
      final raw = jsonDecode(await file.readAsString());
      if (raw is Map) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return <String, dynamic>{};
  }

  static Future<void> _mergeSave(Map<String, dynamic> patch) async {
    try {
      final current = await _readMap();
      current.addAll(patch);
      final file = await _settingsFile();
      await file.writeAsString(jsonEncode(current));
    } catch (_) {}
  }

  static Future<void> load() async {
    try {
      final raw = await _readMap();
      final theme = raw['theme'];
      if (theme == 'dark') {
        themeMode.value = ThemeMode.dark;
      } else if (theme == 'light') {
        themeMode.value = ThemeMode.light;
      } else {
        themeMode.value = ThemeMode.system;
      }
      mobileOneKeyLogin.value = raw['mobile_one_key_login_enabled'] != false;
    } catch (_) {
      // 读取失败保持默认值
    }
  }

  static Future<void> setThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    final value = mode == ThemeMode.dark
        ? 'dark'
        : (mode == ThemeMode.light ? 'light' : 'system');
    await _mergeSave({'theme': value});
  }

  static Future<void> setDarkMode(bool dark) async {
    await setThemeMode(dark ? ThemeMode.dark : ThemeMode.light);
  }

  static Future<void> setMobileOneKeyLogin(bool enabled) async {
    mobileOneKeyLogin.value = enabled;
    await _mergeSave({'mobile_one_key_login_enabled': enabled});
  }

  /// 首次开启一键登录引导：未展示过返回 true 并记录为已展示，之后再次返回 false
  static Future<bool> consumeOneKeyGuideOnce() async {
    final raw = await _readMap();
    if (raw['mobile_one_key_guide_shown'] == true) return false;
    await _mergeSave({'mobile_one_key_guide_shown': true});
    return true;
  }

  /// 首次启动时的「扫码导入配置」引导：只弹一次
  static Future<bool> consumeFirstRunQrGuideOnce() async {
    final raw = await _readMap();
    if (raw['first_run_qr_guide_shown'] == true) return false;
    await _mergeSave({'first_run_qr_guide_shown': true});
    return true;
  }

  /// 首次运行完成后的后台/定时权限提醒：只弹一次
  static Future<bool> consumeBackgroundPermissionTipOnce() async {
    final raw = await _readMap();
    if (raw['background_permission_tip_shown'] == true) return false;
    await _mergeSave({'background_permission_tip_shown': true});
    return true;
  }

  /// 一次性介绍「手机 QQ 一键授权登录」功能：未展示过返回 true 并记录为已展示
  static Future<bool> consumeOneKeyFeatureTipOnce() async {
    final raw = await _readMap();
    if (raw['one_key_feature_tip_shown'] == true) return false;
    await _mergeSave({'one_key_feature_tip_shown': true});
    return true;
  }
}
