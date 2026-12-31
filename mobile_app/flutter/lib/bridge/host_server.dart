import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'native_bridge.dart';
import '../util/ansi_text.dart';

/// 日志文本里 URL / 键值对中的票据参数名（值会被替换成 `***`，避免 clientkey/ptkey 等明文进屏幕与落盘日志）
final RegExp _logSecretParam = RegExp(
  r'''\b(clientkey|ptkey|skey|p_skey|apps_p_skey|pskey|access_token|qc_k|cookies|password)=([^&\s"'\],;，；）)】]+)''',
  caseSensitive: false,
);

String sanitizeLogSecrets(String text) {
  if (text.isEmpty || !text.contains('=')) return text;
  return text.replaceAllMapped(_logSecretParam, (m) => '${m.group(1)}=***');
}

/// 日志流中的一项：普通文本行、分节标题条或结构化概览卡片。
class LogItem {
  final String type; // 'line' | 'section' | 'card'
  final String text; // line 时为日志文本；section/card 时作为占位摘要（落盘用）
  final String lineKey; // 非空表示可被同 key 的后续 print 原地替换（\r 进度条/倒计时）
  final String cardKind;
  final String cardTitle;
  final String cardGroup; // 'before' | 'after' | ''
  final Map<String, dynamic>? cardData;

  const LogItem.line(this.text, {this.lineKey = ''})
      : type = 'line',
        cardKind = '',
        cardTitle = '',
        cardGroup = '',
        cardData = null;

  LogItem.section(String title)
      : type = 'section',
        text = title,
        lineKey = '',
        cardKind = '',
        cardTitle = title,
        cardGroup = '',
        cardData = null;

  LogItem.card({
    required String kind,
    required String title,
    required String group,
    required Map<String, dynamic> data,
  })  : type = 'card',
        text = '[概览卡片] $title',
        lineKey = '',
        cardKind = kind,
        cardTitle = title,
        cardGroup = group,
        cardData = data;
}

/// Python 侧通过本地 HTTP JSON-RPC 调用 Flutter 宿主能力。
/// 把 Python 的 runtime.progress 结构化事件转换为通知标题/正文/短文本/进度
({String title, String text, String shortText, int progress, int max})
    buildRunNotificationArgs(Map<String, dynamic> p) {
  final phase = '${p['phase'] ?? ''}';
  final account = '${p['account'] ?? ''}'.trim();
  final idx = (p['account_index'] as num?)?.toInt() ?? 0;
  final total = (p['account_count'] as num?)?.toInt() ?? 0;
  final activity = '${p['activity'] ?? ''}'.trim();
  final actIdx = (p['activity_index'] as num?)?.toInt() ?? 0;
  final actTotal = (p['activity_count'] as num?)?.toInt() ?? 0;
  final doneAccounts = (p['done_accounts'] as num?)?.toInt();
  final progress = ((p['progress'] as num?)?.toInt() ?? 0).clamp(0, 1000);

  String text;
  var shortText = '运行中';
  switch (phase) {
    case 'preparing':
      text = '正在准备运行…';
      shortText = '准备中';
      break;
    case 'login':
      if (idx > 0 && total > 0) {
        text = '正在登录 $idx/$total${account.isEmpty ? '' : '：$account'}';
        shortText = '登录 $idx/$total';
      } else {
        text = '正在登录账号…';
        shortText = '登录中';
      }
      break;
    case 'post':
      text = '正在执行收尾流程…';
      shortText = '收尾中';
      break;
    case 'running':
    default:
      if (account.isNotEmpty) {
        text =
            idx > 0 && total > 0 ? '账号 $idx/$total · $account' : '账号 $account';
        if (activity.isNotEmpty) {
          text += actIdx > 0 && actTotal > 0
              ? ' · 活动 $actIdx/$actTotal：$activity'
              : ' · $activity';
        }
        shortText = idx > 0 && total > 0 ? '$idx/$total 账号' : '运行中';
      } else if (doneAccounts != null && total > 0) {
        text = '已完成 $doneAccounts/$total 个账号';
        shortText = '$doneAccounts/$total 账号';
      } else {
        text = '正在运行活动…';
        shortText = '运行中';
      }
      break;
  }
  return (
    title: 'DNF蚊子腿小助手正在运行',
    text: text,
    shortText: shortText,
    progress: progress,
    max: 1000,
  );
}

class HostServer {
  HttpServer? _server;
  int? _pythonPort;

  /// 每次启动随机生成的本地通信令牌：Dart→Python 与 Python→Dart 都必须在请求头携带 X-DJC-Token，
  /// 防止同设备其他 App 扫描 loopback 端口调用桥接接口。
  final String authToken = _generateToken();
  static String _generateToken() {
    final rng = Random.secure();
    return List<int>.generate(32, (_) => rng.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  final Completer<int> readyCompleter = Completer<int>();
  final ValueNotifier<List<LogItem>> logs = ValueNotifier<List<LogItem>>([]);

  /// 当前日志缓冲中累积的概览卡片（供工具行「概览(N)」汇总窗口复用同一组件展示）
  final ValueNotifier<List<LogItem>> overviewCards =
      ValueNotifier<List<LogItem>>([]);

  /// 每次清空界面日志时递增，通知日志列表恢复自动跟随并回到底部
  final ValueNotifier<int> logClearTick = ValueNotifier<int>(0);

  /// 登录/授权时展示全屏 WebView，供用户扫码/输入/滑块验证；browser.open(visible=true) 打开，browser.close 隐藏
  final ValueNotifier<bool> webviewVisible = ValueNotifier<bool>(false);

  /// 登录页顶部横幅提示（例如需要用户完成滑块/选图/短信验证）；空字符串表示无提示
  final ValueNotifier<String> webviewHint = ValueNotifier<String>('');

  /// 当前是否有登录流程正在进行（用于「隐藏到后台」后显示回到登录页入口）
  final ValueNotifier<bool> loginActive = ValueNotifier<bool>(false);

  /// Chrome 式滚动隐藏：任意页面手动上滑超过阈值时收起顶部标题栏与底部操作条/底部 Tab（下拉恢复）
  final ValueNotifier<bool> chromeHidden = ValueNotifier<bool>(false);

  /// 当前登录的「【账号】场景 · 方式」短标签（登录页顶栏左侧常驻显示）
  final ValueNotifier<String> loginContextLabel = ValueNotifier<String>('');

  /// 新登录上下文开始时递增，驱动一次约 3.5 秒自动消失的浮动提示
  final ValueNotifier<int> loginToastTick = ValueNotifier<int>(0);
  String loginToastMessage = '';
  final List<LogItem> _logBuffer = [];
  String logFilePath = '';
  double _lastProgressNotifyMs = 0;
  String _lastProgressPhase = '';

  /// 由 WebView 页面注册的实现
  Future<void> Function(String url, String userAgent)? onOpenUrl;
  Future<dynamic> Function(String js)? onEvalJs;
  Future<List<Map<String, dynamic>>> Function(String url)? onGetCookies;
  Future<void> Function()? onClearCookies;
  Future<String> Function()? onCurrentUrl;
  Future<void> Function()? onCloseWebView;
  Future<void> Function(String url)? onOpenExternal;
  Future<void> Function()? onResume;
  Future<void> Function(String title, String text, {String? image})? onAlert;

  String get url => _server == null ? '' : 'http://127.0.0.1:${_server!.port}/';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleRequest);
  }

  void _appendItem(LogItem item, String fileText) {
    _logBuffer.add(item);
    if (_logBuffer.length > 1000) {
      _logBuffer.removeRange(0, _logBuffer.length - 1000);
    }
    logs.value = List<LogItem>.from(_logBuffer);
    if (logFilePath.isNotEmpty) {
      // 调试用：同步追加到文件，方便 adb 直接读取运行日志；落盘文件保留纯文本，去掉 ANSI 颜色码
      try {
        File(logFilePath).writeAsStringSync(
            '${DateTime.now().toIso8601String()} ${stripAnsi(fileText)}\n',
            mode: FileMode.append);
      } catch (_) {}
    }
  }

  void addLog(String level, String text, {bool raw = false}) {
    final safeText = sanitizeLogSecrets(text);
    final line = raw ? safeText : '[$level] $safeText';
    _appendItem(LogItem.line(line), line);
  }

  /// 支持终端式 `\r` 行内刷新：同 key 的打印行在日志流中原地替换文本（进度条/倒计时不刷屏）；
  /// 首次出现时按普通行追加并落盘第一版，后续替换只更新内存界面。
  void addPrintLine(String text, {required String key}) {
    final safeText = sanitizeLogSecrets(text);
    if (key.isNotEmpty) {
      for (var i = _logBuffer.length - 1; i >= 0; i--) {
        final item = _logBuffer[i];
        if (item.type == 'line' && item.lineKey == key) {
          _logBuffer[i] = LogItem.line('[PRINT] $safeText', lineKey: key);
          logs.value = List<LogItem>.from(_logBuffer);
          return;
        }
      }
    }
    final line = '[PRINT] $safeText';
    _appendItem(LogItem.line(line, lineKey: key), line);
  }

  /// Flutter 侧（如运行结果）直接追加一张结构化卡片到日志流与「概览(N)」汇总
  void addCard({
    required String kind,
    required String title,
    required String group,
    required Map<String, dynamic> data,
  }) {
    final item =
        LogItem.card(kind: kind, title: title, group: group, data: data);
    _appendItem(item, item.text);
    overviewCards.value = <LogItem>[...overviewCards.value, item];
  }

  Future<void> _handleRequest(HttpRequest req) async {
    if (req.headers.value('x-djc-token') != authToken) {
      _respond(req, {'ok': false, 'error': 'unauthorized'}, statusCode: 403);
      return;
    }
    Map<String, dynamic> body = {};
    try {
      final raw = await utf8.decoder.bind(req).join();
      body = jsonDecode(raw) as Map<String, dynamic>;
      final method = body['method'] as String? ?? '';
      final params = (body['params'] as Map<String, dynamic>?) ?? {};
      final result = await _dispatch(method, params);
      _respond(req, {'ok': true, 'result': result});
    } catch (e) {
      _respond(req, {'ok': false, 'error': '$e'});
    }
  }

  void _respond(HttpRequest req, Map<String, dynamic> payload,
      {int statusCode = 200}) {
    req.response.statusCode = statusCode;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(payload));
    req.response.close();
  }

  Future<dynamic> _dispatch(String method, Map<String, dynamic> p) async {
    switch (method) {
      case 'runtime.ready':
        final port = p['port'] as int;
        _pythonPort = port;
        if (!readyCompleter.isCompleted) readyCompleter.complete(port);
        addLog('INFO', 'Python 运行时已就绪 (port=$port)');
        return true;
      case 'runtime.log':
        addLog(p['level'] as String? ?? 'INFO', p['text'] as String? ?? '',
            raw: p['formatted'] == true);
        return true;
      case 'runtime.print':
        final text = p['text'] as String? ?? '';
        final key = p['key'] as String? ?? '';
        if (key.isEmpty) {
          addLog('PRINT', text);
        } else {
          addPrintLine(text, key: key);
        }
        return true;
      case 'ui.alert':
        // 仅入队展示，不等待用户关闭：后台/定时运行时若无人点“知道了”，阻塞会卡住整个活动线程
        if (onAlert != null) {
          unawaited(onAlert!(
            p['title'] as String? ?? '提示',
            p['text'] as String? ?? '',
            image: p['image'] as String?,
          ));
        }
        return true;
      case 'ui.hint':
        webviewHint.value = p['text'] as String? ?? '';
        return true;
      case 'ui.bringToFront':
        // 一键授权超时/失败时手机 QQ 授权页可能仍在前台：把本 App 任务切回前台，避免用户看到卡住的同意页
        unawaited(NativeBridge.bringAppToFront());
        return true;
      case 'ui.enableConsentAutoClick':
        // 发起一键登录前打开自动点击「同意」的时间窗口（需已开启无障碍服务）
        final seconds = (p['seconds'] as num?)?.toInt() ?? 45;
        unawaited(NativeBridge.enableConsentAutoClick(seconds: seconds));
        return true;
      case 'ui.loginContext':
        final active = p['active'] == true;
        loginActive.value = active;
        if (!active) {
          // 登录流程整体结束：确保残留的登录 WebView 一起隐藏，避免结束后还停在登录页挡住运行结果
          webviewVisible.value = false;
        }
        if (active) {
          final account = p['account'] as String? ?? '';
          final scene = p['scene'] as String? ?? '';
          final modeDesc = p['modeDesc'] as String? ?? '';
          final label = '【$account】$scene';
          final full = '$label${modeDesc.isEmpty ? '' : ' · $modeDesc'}';
          loginContextLabel.value = label;
          if (p['notify'] != false) {
            loginToastMessage = '正在登录：$full';
            loginToastTick.value++;
          }
        }
        return true;
      case 'runtime.progress':
        _handleRunProgress(p);
        return true;
      case 'runtime.section':
        final title = (p['title'] as String? ?? '').trim();
        if (title.isNotEmpty) {
          _appendItem(LogItem.section(title), '=== $title ===');
        }
        return true;
      case 'runtime.card':
        final dataRaw = p['data'];
        final data = dataRaw is Map
            ? Map<String, dynamic>.from(dataRaw)
            : <String, dynamic>{};
        final item = LogItem.card(
          kind: p['kind'] as String? ?? '',
          title: p['title'] as String? ?? '概览',
          group: p['group'] as String? ?? '',
          data: data,
        );
        _appendItem(item, item.text);
        overviewCards.value = <LogItem>[...overviewCards.value, item];
        return true;
      case 'browser.open':
        if (p['visible'] == true) webviewVisible.value = true;
        if (p['visible'] == false) webviewVisible.value = false;
        if (onOpenUrl != null) {
          await onOpenUrl!(
              p['url'] as String? ?? '', p['userAgent'] as String? ?? '');
        }
        return true;
      case 'browser.eval':
        if (onEvalJs != null) return await onEvalJs!(p['js'] as String? ?? '');
        return null;
      case 'browser.cookies':
        if (onGetCookies != null)
          return await onGetCookies!(p['url'] as String? ?? '');
        return [];
      case 'browser.clear':
        if (onClearCookies != null) await onClearCookies!();
        return true;
      case 'browser.currentUrl':
        if (onCurrentUrl != null) return await onCurrentUrl!();
        return '';
      case 'browser.close':
        webviewVisible.value = false;
        if (onCloseWebView != null) await onCloseWebView!();
        return true;
      case 'browser.hide':
        webviewVisible.value = false;
        return true;
      case 'browser.show':
        webviewVisible.value = true;
        return true;
      case 'browser.openExternal':
        if (onOpenExternal != null)
          await onOpenExternal!(p['url'] as String? ?? '');
        return true;
      case 'browser.onResume':
        if (onResume != null) await onResume!();
        return true;
      case 'native.installApk':
        return await NativeBridge.installApk(p['filepath'] as String? ?? '');
      default:
        throw Exception('未知宿主方法: $method');
    }
  }

  Future<dynamic> callPython(String method,
      [Map<String, dynamic> params = const {}]) async {
    final port = _pythonPort;
    if (port == null) throw Exception('Python 运行时尚未就绪');
    final client = HttpClient();
    try {
      final req = await client.post('127.0.0.1', port, '/');
      req.headers.contentType = ContentType.json;
      req.headers.set('x-djc-token', authToken);
      final payload =
          utf8.encode(jsonEncode({'method': method, 'params': params}));
      req.contentLength = payload.length;
      req.add(payload);
      final resp = await req.close();
      final text = await utf8.decoder.bind(resp).join();
      final data = jsonDecode(text) as Map<String, dynamic>;
      if (data['ok'] != true) throw Exception(data['error'] ?? 'Python 调用失败');
      return data['result'];
    } finally {
      client.close();
    }
  }

  /// 把 Python 上报的运行进度转换成人话，刷新前台服务实时通知/超级岛与进度条。
  /// 事件较密时做 700ms 节流，但阶段切换（准备/登录/运行/收尾）总是立即刷新。
  void _handleRunProgress(Map<String, dynamic> p) {
    final phase = '${p['phase'] ?? ''}';
    final now = DateTime.now().millisecondsSinceEpoch.toDouble();
    if (phase == _lastProgressPhase && now - _lastProgressNotifyMs < 700) {
      return;
    }
    _lastProgressNotifyMs = now;
    _lastProgressPhase = phase;
    final args = buildRunNotificationArgs(p);
    unawaited(NativeBridge.updateRunNotification(
      title: args.title,
      text: args.text,
      shortText: args.shortText,
      progress: args.progress,
      max: args.max,
    ));
  }

  /// 清空界面日志缓冲与概览卡片汇总（重新运行时调用；落盘日志保留并写入分隔标记，方便排查）
  void clearLogs() {
    _logBuffer.clear();
    logs.value = <LogItem>[];
    overviewCards.value = <LogItem>[];
    logClearTick.value++;
    _lastProgressNotifyMs = 0;
    _lastProgressPhase = '';
    if (logFilePath.isNotEmpty) {
      try {
        File(logFilePath).writeAsStringSync(
            '${DateTime.now().toIso8601String()} ===== 新一轮运行开始（上方界面日志已清空） =====\n',
            mode: FileMode.append);
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    logClearTick.dispose();
    await _server?.close(force: true);
  }
}
