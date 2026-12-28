import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'host_server.dart';
import 'python_runtime.dart';

/// 调试通道：
/// - 启动后把当前 Python 桥接端口与令牌写入应用私有目录 debug_bridge.json（供 run-as 调试脚本直连诊断）；
/// - 若应用文档目录存在 pending_tasks.json（debug 包或 --debuggable-release 包可用 run-as 写入），
///   依次调用其中列出的 Python 命令（[{"method": "...", "params": {...}}]），结果写入同目录 debug_result.json。
/// 桥接本身仍有随机令牌鉴权，正式 release 包不可 debuggable 时外部无法读取私有目录与令牌。
/// 注意：不要扫描 /data/local/tmp，应用进程无权限删除该目录下 adb push 的文件，会每次启动报错。
Future<void> runPendingDebugTasks(
    HostServer host, PythonRuntime runtime) async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    final pythonPort = await host.readyCompleter.future;
    await File('${dir.path}/debug_bridge.json').writeAsString(
      jsonEncode({'port': pythonPort, 'token': host.authToken}),
    );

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
