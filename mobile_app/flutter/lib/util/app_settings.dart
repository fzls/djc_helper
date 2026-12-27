import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// 本机 UI 偏好（不写入 config.toml，避免影响 PC 配置导入/导出）。
class AppSettings {
  /// 默认使用浅色（亮色）模式；深色模式只保存在本机设置文件里。
  static final ValueNotifier<ThemeMode> themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);

  static Future<File> _settingsFile() async {
    final dir = Platform.isIOS ? await getApplicationSupportDirectory() : await getApplicationDocumentsDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}/ui_settings.json');
  }

  static Future<void> load() async {
    try {
      final file = await _settingsFile();
      if (!await file.exists()) return;
      final raw = jsonDecode(await file.readAsString());
      if (raw is Map && raw['theme'] == 'dark') {
        themeMode.value = ThemeMode.dark;
      }
    } catch (_) {
      // 读取失败保持默认浅色
    }
  }

  static Future<void> setDarkMode(bool dark) async {
    themeMode.value = dark ? ThemeMode.dark : ThemeMode.light;
    try {
      final file = await _settingsFile();
      await file.writeAsString(jsonEncode({'theme': dark ? 'dark' : 'light'}));
    } catch (_) {}
  }
}
