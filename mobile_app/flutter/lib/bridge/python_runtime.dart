import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:serious_python/serious_python.dart';

import 'host_server.dart';

class PythonRuntime {
  final HostServer host;
  bool _started = false;

  /// release 包默认不注册 debug.* 调试命令；需要调试时改打 debug 包，
  /// 或构建时加 `--dart-define=DJC_DEBUG_RPC=true` 显式开启。
  static const bool debugRpcEnabled = kDebugMode || bool.fromEnvironment('DJC_DEBUG_RPC');

  PythonRuntime(this.host);

  Future<void> start() async {
    if (_started) return;
    _started = true;
    await host.start();

    // iOS 沙盒的 Documents 可能暴露在「文件」App 中；改用 Application Support 保存配置/票据等敏感数据
    final appDir = Platform.isIOS
        ? await getApplicationSupportDirectory()
        : await getApplicationDocumentsDirectory();
    try {
      await appDir.create(recursive: true);
    } catch (_) {}
    host.logFilePath = '${appDir.path}/runtime_log.txt';
    try {
      await File(host.logFilePath).writeAsString('');
    } catch (_) {}
    final dataDir = '${appDir.path}/djc_helper_data';
    final templatePath = '${appDir.path}/config.mobile.template.toml';
    final templateBytes = await rootBundle.load('assets/config.mobile.template.toml');
    await File(templatePath).writeAsBytes(templateBytes.buffer.asUint8List());

    String mobileAppDir = '';
    try {
      mobileAppDir = await SeriousPython.prepareApp();
    } catch (e) {
      host.addLog('WARN', 'prepareApp 失败: $e');
    }

    SeriousPython.run(
      appFileName: 'main.py',
      environmentVariables: {
        'DJC_BRIDGE_DART_URL': host.url,
        'DJC_BRIDGE_TOKEN': host.authToken,
        'DJC_MOBILE_DATA_DIR': dataDir,
        'DJC_MOBILE_CONFIG_TEMPLATE': templatePath,
        'DJC_MOBILE_APP_DIR': mobileAppDir,
        'DJC_MOBILE_DEBUG_RPC': debugRpcEnabled ? '1' : '0',
        'DJC_MOBILE_PLATFORM': Platform.operatingSystem,
      },
    ).then((result) {
      if (result != null) {
        host.addLog('ERROR', 'Python 启动失败: $result');
      }
    }).catchError((Object e) {
      host.addLog('ERROR', 'Python 运行时异常退出: $e');
    });
  }

  Future<void> waitReady({Duration timeout = const Duration(seconds: 60)}) {
    return host.readyCompleter.future.timeout(timeout);
  }

  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) {
    return host.callPython(method, params);
  }
}
