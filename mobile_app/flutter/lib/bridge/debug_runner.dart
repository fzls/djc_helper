import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'host_server.dart';
import 'python_runtime.dart';

/// 调试通道：App 启动后若以下任一目录存在 pending_tasks.json，
/// 依次调用其中列出的 Python 命令（[{"method": "...", "params": {...}}]），
/// 把结果写入同目录 debug_result.json，便于通过 adb 无交互迭代验证（release 包也适用）。
/// 1) 内部文档目录（debug 包可 run-as 写入）
/// 2) 应用私有外部目录 /sdcard/Android/data/<包名>/files（adb push 可直接写入，无需 root）
Future<void> runPendingDebugTasks(HostServer host, PythonRuntime runtime) async {
  try {
    Directory? dir;
    final internalDir = await getApplicationDocumentsDirectory();
    final internalPending = File('${internalDir.path}/pending_tasks.json');
    if (await internalPending.exists()) {
      dir = internalDir;
    } else {
      final externalDir = Directory('/sdcard/Android/data/com.djchelper.djc_helper_mobile/files');
      if (await File('${externalDir.path}/pending_tasks.json').exists()) {
        dir = externalDir;
      }
    }
    if (dir == null) return;
    final pending = File('${dir.path}/pending_tasks.json');
    final raw = await pending.readAsString();
    await pending.delete();
    final tasks = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    final results = <Map<String, dynamic>>[];
    for (final t in tasks) {
      final method = t['method'] as String;
      final params = (t['params'] as Map?)?.cast<String, dynamic>() ?? {};
      final entry = <String, dynamic>{'method': method, 'params': params};
      final sw = Stopwatch()..start();
      try {
        entry['result'] = await runtime.call(method, params);
        entry['ok'] = true;
      } catch (e) {
        entry['ok'] = false;
        entry['error'] = '$e';
      }
      entry['ms'] = sw.elapsedMilliseconds;
      results.add(entry);
      host.addLog('DEBUG', '$method -> ok=${entry['ok']} (${entry['ms']}ms)');
    }
    await File('${dir.path}/debug_result.json').writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'tasks': results,
        'at': DateTime.now().toIso8601String(),
      }),
    );
  } catch (e) {
    host.addLog('ERROR', '调试任务执行失败: $e');
  }
}
