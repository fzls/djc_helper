import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'host_server.dart';
import 'native_bridge.dart';
import 'python_runtime.dart';

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return <String, dynamic>{};
}

/// App 启动/运行结束时检查更新：
/// - 已购买自动更新 DLC：Android 下载 APK 并拉起安装器；
/// - 非 DLC：对齐 PC 的启动/结束检查，提示发现新版本并可跳转下载页（iOS 同样提示，只是不自动安装）。
Future<void> runAutoUpdateCheck(
  PythonRuntime runtime,
  HostServer host, {
  required String trigger,
  BuildContext? context,
}) async {
  try {
    final res = _asMap(await runtime.call('update.autoCheck', {
      'trigger': trigger,
      'platform': Platform.operatingSystem,
    }));
    final shouldDownload = res['should_download'] == true;
    if (res['should_notify'] == true || (shouldDownload && Platform.isIOS)) {
      final latest = '${res['latest_version'] ?? ''}';
      if (latest.isNotEmpty && context != null && context.mounted) {
        await _showUpdateNotifyDialog(context, res, host);
      }
      return;
    }
    if (!shouldDownload) return;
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

Future<void> _showUpdateNotifyDialog(BuildContext context, Map<String, dynamic> res, HostServer host) async {
  final latest = '${res['latest_version'] ?? ''}';
  final current = '${res['current_version'] ?? ''}';
  final message = '${res['update_message'] ?? ''}';
  final link = '${res['netdisk_link'] ?? ''}';
  final passcode = '${res['netdisk_passcode'] ?? ''}';
  final action = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('发现新版本 v$latest'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: SingleChildScrollView(
          child: SelectableText('当前版本为 v$current，最新版本为 v$latest。\n\n$message'),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop('cancel'), child: const Text('暂不更新')),
        if (link.isNotEmpty)
          TextButton(onPressed: () => Navigator.of(ctx).pop('manual'), child: const Text('前往下载页面')),
      ],
    ),
  );
  if (action != 'manual') return;
  if (link.isNotEmpty) {
    try {
      await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
    } catch (e) {
      host.addLog('WARN', '打开下载页面失败: $e');
    }
  }
  if (passcode.isNotEmpty && context.mounted) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('蓝奏云网盘提取码'),
        content: SelectableText(passcode),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('知道了')),
        ],
      ),
    );
  }
}
