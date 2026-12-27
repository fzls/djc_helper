import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'host_server.dart';
import 'native_bridge.dart';
import 'python_runtime.dart';

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return <String, dynamic>{};
}

/// App 启动/运行结束时检查自动更新：仅当购买了自动更新 DLC 且开启相关开关时下载 APK 并拉起安装器。
/// iOS 不支持安装 APK，跳过自动下载（手动检查更新仍会引导到下载页面）。
Future<void> runAutoUpdateCheck(PythonRuntime runtime, HostServer host, {required String trigger}) async {
  if (Platform.isIOS) return;
  try {
    final res = _asMap(await runtime.call('update.autoCheck', {'trigger': trigger}));
    if (res['should_download'] != true) return;
    final version = '${res['latest_version'] ?? ''}';
    if (version.isEmpty) return;
    host.addLog('INFO', '自动更新：发现新版本 v$version，开始下载安装包...');
    final tempDir = await getTemporaryDirectory();
    final apkDir = Directory('${tempDir.path}/apk_update');
    if (!await apkDir.exists()) {
      await apkDir.create(recursive: true);
    }
    final dl = _asMap(await runtime.call('update.downloadApk', {
      'latestVersion': version,
      'downloadDir': apkDir.path,
    }));
    final filepath = '${dl['filepath'] ?? ''}';
    if (filepath.isEmpty) {
      throw Exception('未返回安装包路径');
    }
    host.addLog('INFO', '自动更新：下载完成，正在拉起系统安装器...');
    final ok = await NativeBridge.installApk(filepath);
    if (!ok) {
      host.addLog('WARN', '自动更新：未能拉起系统安装器（可能尚未授权安装未知应用或文件无效），安装包：$filepath');
    }
  } catch (e) {
    host.addLog('WARN', '自动更新失败: $e');
  }
}
