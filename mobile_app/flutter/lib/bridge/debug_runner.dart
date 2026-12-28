import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'host_server.dart';
import 'python_runtime.dart';

/// 调试通道：App 启动后若数据目录存在 pending_tasks.json，
/// 则依次调用其中列出的 Python 命令（[{"method": "...", "params": {...}}]），
/// 把结果写入 debug_result.json，便于通过 adb 无交互迭代验证。
Future<void> runPendingDebugTasks(HostServer host, PythonRuntime runtime) async {
  if (!PythonRuntime.debugRpcEnabled) return;
  try {
    final dir = await getApplicationDocumentsDirectory();
    final pending = File('${dir.path}/pending_tasks.json');
    if (!await pending.exists()) return;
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
