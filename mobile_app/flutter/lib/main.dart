import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bridge/auto_update.dart';
import 'bridge/debug_runner.dart';
import 'bridge/host_server.dart';
import 'bridge/native_bridge.dart';
import 'bridge/python_runtime.dart';
import 'ui/center_toast.dart';
import 'ui/config_page.dart';
import 'ui/config_widgets.dart';
import 'ui/overview_cards.dart';
import 'ui/qr_import_page.dart';
import 'ui/run_history_page.dart';
import 'ui/save_run_bottom_bar.dart';
import 'util/ansi_text.dart';
import 'util/app_settings.dart';
import 'util/run_history.dart';
import 'util/schedule_format.dart';
import 'webview/login_webview.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppSettings.load();
  runApp(const DjcHelperApp());
}

class DjcHelperApp extends StatefulWidget {
  const DjcHelperApp({super.key});

  @override
  State<DjcHelperApp> createState() => _DjcHelperAppState();
}

class _DjcHelperAppState extends State<DjcHelperApp> {
  final HostServer _host = HostServer();
  late final PythonRuntime _runtime = PythonRuntime(_host);
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<_MainTabsState> _mainTabsKey = GlobalKey<_MainTabsState>();
  final List<Map<String, String?>> _pendingAlerts = [];
  static const MethodChannel _oneKeyChannel =
      MethodChannel('com.djchelper/onekey');
  bool _showingAlert = false;
  bool _ready = false;
  String _initError = '';
  bool _slowInit = false;
  Timer? _initSlowTimer;
  Map<String, dynamic> _meta = <String, dynamic>{};
  bool _loginToastVisible = false;
  Timer? _loginToastTimer;
  String? _pendingOneKeyUrl;

  @override
  void initState() {
    super.initState();
    _initSlowTimer = Timer(const Duration(seconds: 10), () {
      if (mounted && !_ready && _initError.isEmpty) {
        setState(() => _slowInit = true);
      }
    });
    _host.loginToastTick.addListener(_showLoginToastBriefly);
    _host.onAlert = _onAlert;
    NativeBridge.setMethodCallHandler((call) async {
      if (call.method == 'onStopRequested') {
        _mainTabsKey.currentState?.stopRunFromExternal();
      } else if (call.method == 'onScheduledRun') {
        final scheduleId =
            call.arguments is String ? call.arguments as String : null;
        _mainTabsKey.currentState?.startRunFromExternal(scheduleId: scheduleId);
      } else if (call.method == 'onOpenRunHistory') {
        unawaited(_mainTabsKey.currentState?.openRunHistoryFromExternal() ??
            Future.value());
      }
      return null;
    });
    _initOneKeyChannel();
    _startRuntime();
  }

  Future<void> _initOneKeyChannel() async {
    _oneKeyChannel.setMethodCallHandler((call) async {
      if (call.method == 'onOneKeyCallback') {
        _handleOneKeyCallback(call.arguments as String? ?? '');
      }
      return null;
    });
    try {
      final initial =
          await _oneKeyChannel.invokeMethod<String>('getInitialCallbackUrl');
      if (initial != null && initial.isNotEmpty) {
        _handleOneKeyCallback(initial);
      }
    } catch (_) {}
  }

  void _handleOneKeyCallback(String raw) {
    if (raw.isEmpty) return;
    final uri = Uri.tryParse(raw);
    if (uri == null) return;
    String targetUrl;
    if (uri.scheme == 'djcmobile') {
      final index = raw.indexOf('://');
      final rest = index >= 0 ? raw.substring(index + 3) : '';
      if (rest.startsWith('http://') || rest.startsWith('https://')) {
        targetUrl = rest;
      } else {
        targetUrl = 'https://$rest';
      }
    } else if (uri.scheme == 'http' || uri.scheme == 'https') {
      targetUrl = raw;
    } else {
      return;
    }
    _pendingOneKeyUrl = targetUrl;
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushOneKeyCallback());
    _flushOneKeyCallback();
  }

  void _flushOneKeyCallback() {
    final targetUrl = _pendingOneKeyUrl;
    if (targetUrl == null || !mounted) return;
    final opener = _host.onOpenUrl;
    if (opener == null) return;
    _pendingOneKeyUrl = null;
    // 只在确实有登录流程等待回调时才打开 WebView：若用户在授权页停留很久、登录早已超时/结束后才点同意，
    // 迟到的回调不应把 WebView 弹出来无人隐藏（会挡住运行结果界面）
    if (!_host.loginActive.value) {
      _host.addLog(
          'INFO', '忽略迟到的一键登录回调（当前无登录流程在等待）: ${_shortenUrl(targetUrl)}');
      return;
    }
    _host.addLog('INFO', '收到一键登录回调: ${_shortenUrl(targetUrl)}');
    _host.webviewVisible.value = true;
    opener(targetUrl, '').catchError((Object e) {
      _host.addLog('WARN', '载入一键登录回调失败: $e');
    });
  }

  static String _shortenUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null) return raw;
    return '${uri.scheme}://${uri.host}${uri.path}';
  }

  Future<void> _onAlert(String title, String text, {String? image}) async {
    _pendingAlerts.add({'title': title, 'text': text, 'image': image});
    if (_showingAlert) return;
    _showingAlert = true;
    try {
      while (_pendingAlerts.isNotEmpty) {
        final item = _pendingAlerts.removeAt(0);
        final navContext = _navigatorKey.currentContext;
        if (navContext == null) continue;
        final image = item['image'];
        final alertText = '${item['text'] ?? ''}';
        final urls = extractUrls(alertText);
        await showDialog<void>(
          context: navContext,
          builder: (dialogContext) => AlertDialog(
            title: Text(item['title'] ?? '提示'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinkifiedText(
                      text: alertText,
                      style: Theme.of(dialogContext).textTheme.bodyMedium ??
                          const TextStyle(fontSize: 14),
                    ),
                    if (image != null && image.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Image.asset(
                        image,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('图片资源缺失'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (urls.isNotEmpty)
                TextButton.icon(
                  onPressed: () => openExternalUrl(dialogContext, urls.first),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('打开网页'),
                ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      }
    } finally {
      _showingAlert = false;
    }
  }

  Future<void> _startRuntime() async {
    try {
      await _runtime.start();
      await _runtime.waitReady();
      try {
        final meta = await _runtime.call('config.meta');
        if (meta is Map) {
          _meta = Map<String, dynamic>.from(meta);
        }
      } catch (_) {}
      if (mounted) setState(() => _ready = true);
      unawaited(runPendingDebugTasks(_host, _runtime));
      unawaited(_afterReady());
    } catch (e) {
      _initSlowTimer?.cancel();
      if (mounted) setState(() => _initError = '$e');
      _host.addLog('ERROR', '运行时启动失败: $e');
    }
  }

  void _retryInit() {
    setState(() {
      _initError = '';
      _slowInit = false;
    });
    _initSlowTimer?.cancel();
    _initSlowTimer = Timer(const Duration(seconds: 10), () {
      if (mounted && !_ready && _initError.isEmpty) {
        setState(() => _slowInit = true);
      }
    });
    unawaited(_startRuntime());
  }

  Widget _buildAppTitle() {
    final version = '${_meta['version'] ?? ''}'.trim();
    final verTime = '${_meta['ver_time'] ?? ''}'.trim();
    final author = '${_meta['author'] ?? '风之凌殇'}'.trim();
    final face = '${_meta['randomFace'] ?? ''}'.trim();
    final parts = <String>[
      'v$version',
      if (verTime.isNotEmpty) verTime,
      if (author.isNotEmpty) 'by$author',
      if (face.isNotEmpty) face,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('DNF蚊子腿小助手', maxLines: 1, overflow: TextOverflow.ellipsis),
        if (version.isNotEmpty)
          Text(
            parts.join('  '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.normal),
          ),
      ],
    );
  }

  /// Chrome 式顶部标题栏（原 AppBar 内容：两行标题 + 回到登录页按钮）
  Widget _buildTopBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surface,
      child: SizedBox(
        height: 62,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(
            children: [
              Expanded(
                child: DefaultTextStyle(
                  style: (Theme.of(context).textTheme.titleLarge ??
                          const TextStyle(fontSize: 20))
                      .copyWith(
                          color: cs.onSurface, fontWeight: FontWeight.w500),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: _buildAppTitle(),
                ),
              ),
              AnimatedBuilder(
                animation: Listenable.merge([
                  _host.loginActive,
                  _host.webviewVisible,
                ]),
                builder: (context, _) {
                  if (!_host.loginActive.value || _host.webviewVisible.value) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.orange.shade700,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                      ),
                      onPressed: () => _host.webviewVisible.value = true,
                      icon: const Icon(Icons.login, size: 18),
                      label: const Text('回到登录页'),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSplash(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surface,
      width: double.infinity,
      height: double.infinity,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: _initError.isNotEmpty
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.error_outline, size: 56, color: scheme.error),
                      const SizedBox(height: 16),
                      const Text('初始化失败',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 160),
                        child: SingleChildScrollView(
                          child: Text(_initError,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant)),
                        ),
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: _retryInit,
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试初始化'),
                      ),
                      const SizedBox(height: 8),
                      Text('也可彻底关闭应用后重新打开',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(22),
                        child: Image.asset('assets/app_icon.png',
                            width: 88, height: 88),
                      ),
                      const SizedBox(height: 20),
                      const Text('DNF蚊子腿小助手',
                          style: TextStyle(
                              fontSize: 22, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 28),
                      const SizedBox(
                        width: 200,
                        child: LinearProgressIndicator(minHeight: 3),
                      ),
                      const SizedBox(height: 14),
                      Text('正在初始化，请稍候…',
                          style: TextStyle(
                              fontSize: 13, color: scheme.onSurfaceVariant)),
                      if (_slowInit) ...[
                        const SizedBox(height: 8),
                        Text('首次初始化较慢，请耐心等待',
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Future<void> _afterReady() async {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!mounted) return;
    _flushOneKeyCallback();
    final scheduledRun = await NativeBridge.consumeScheduledRun();
    if (scheduledRun) {
      final scheduleId = await NativeBridge.consumeScheduledRunId();
      _host.addLog('INFO', '收到定时运行任务，开始运行小助手...');
      await _mainTabsKey.currentState
          ?.startRunFromExternal(scheduleId: scheduleId);
      return;
    }
    // 若本次是从结果通知点进来的，打开对应运行记录详情
    unawaited(_mainTabsKey.currentState?.openRunHistoryFromExternal() ??
        Future.value());
    unawaited(runAutoUpdateCheck(_runtime, _host,
        trigger: 'start', context: context));
    unawaited(_maybeShowFirstRunQrGuide());
  }

  Future<void> _maybeShowFirstRunQrGuide() async {
    if (!await AppSettings.consumeFirstRunQrGuideOnce()) return;
    // 稍等片刻，避免与启动时的更新提示/首次运行提示同时抢屏
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final ctx = _navigatorKey.currentContext;
    if (!mounted || ctx == null) return;
    final go = await showConfirmDialog(
      ctx,
      title: '从电脑导入已有配置',
      text:
          '如果电脑上已经配置过账号，可以在电脑的配置工具点「手机扫码导入配置」，再用本 App 的「扫码导入配置」一扫即可，省去在手机上逐项填写。\n\n即使电脑还没配置过，也可以先在电脑上配好再导入；当然只用手机本身也能完整配置，电脑不是必需的。',
      confirmText: '去扫码导入',
      cancelText: '稍后自己配',
    );
    if (go && mounted) {
      final navCtx = _navigatorKey.currentContext;
      if (navCtx != null) {
        await Navigator.of(navCtx).push<String>(
          MaterialPageRoute<String>(builder: (_) => const QrImportPage()),
        );
      }
    }
  }

  void _showLoginToastBriefly() {
    _loginToastTimer?.cancel();
    if (mounted) setState(() => _loginToastVisible = true);
    _loginToastTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) setState(() => _loginToastVisible = false);
    });
  }

  @override
  void dispose() {
    _loginToastTimer?.cancel();
    _initSlowTimer?.cancel();
    _host.loginToastTick.removeListener(_showLoginToastBriefly);
    _host.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppSettings.themeMode,
      builder: (context, themeMode, _) => MaterialApp(
        title: 'DNF蚊子腿小助手',
        navigatorKey: _navigatorKey,
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
        darkTheme: ThemeData(
            useMaterial3: true,
            colorSchemeSeed: Colors.blue,
            brightness: Brightness.dark),
        themeMode: themeMode,
        home: _InheritedHost(
          host: _host,
          child: _InheritedRuntime(
            runtime: _runtime,
            child: PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, result) {
                if (didPop) return;
                if (_host.chromeHidden.value) {
                  _host.chromeHidden.value = false;
                  return;
                }
                // 登录 WebView 可见时，系统返回键只把登录页隐藏到后台（不退出 App、不破坏登录页历史），
                // 避免退到空白页后 Python 仍在傻等登录完成
                if (_host.webviewVisible.value) {
                  _host.webviewVisible.value = false;
                  final ctx = _navigatorKey.currentContext;
                  if (ctx != null) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(
                          content: Text('登录页已隐藏到后台，登录仍在进行；如需取消请点「停止」')),
                    );
                  }
                } else {
                  // 返回键语义改为最小化到后台：只把任务退到后台，不销毁 Activity/FlutterEngine，
                  // 保留同一套 Dart 桥接与进程级 Python 运行时（再次打开秒回，也避免重建引擎后
                  // Python 无法在同一进程重新初始化而卡在启动页）
                  unawaited(NativeBridge.moveTaskToBack());
                }
              },
              child: ValueListenableBuilder<bool>(
                valueListenable: _host.webviewVisible,
                builder: (context, webviewVisible, _) {
                  final screen = MediaQuery.sizeOf(context);
                  return Scaffold(
                    backgroundColor: Theme.of(context).colorScheme.surface,
                    body: Stack(
                      children: [
                        Positioned.fill(
                          child: !_ready
                              ? _buildSplash(context)
                              : SafeArea(
                                  bottom: false,
                                  child: Column(
                                    children: [
                                      // Chrome 式标题栏：内容上滑时收起、下拉恢复（内层 Tab 保留便于切换）
                                      ValueListenableBuilder<bool>(
                                        valueListenable: _host.chromeHidden,
                                        builder: (context, hidden, _) =>
                                            AnimatedSize(
                                          duration:
                                              const Duration(milliseconds: 180),
                                          curve: Curves.easeOut,
                                          alignment: Alignment.topCenter,
                                          child: hidden
                                              ? const SizedBox(
                                                  width: double.infinity,
                                                  height: 0)
                                              : _buildTopBar(context),
                                        ),
                                      ),
                                      Expanded(
                                          child: _MainTabs(key: _mainTabsKey)),
                                    ],
                                  ),
                                ),
                        ),
                        // WebView 常驻（供登录与 Cookie 采集）；登录时铺满全屏供扫码/一键授权/滑块验证，平时缩为 1x1 隐藏。
                        // 注意保持 LoginWebView 在子树中的位置不变，避免切换可见性时重建导致页面丢失。
                        Positioned(
                          left: webviewVisible ? 0 : -10,
                          top: webviewVisible ? 0 : -10,
                          width: webviewVisible ? screen.width : 1,
                          height: webviewVisible ? screen.height : 1,
                          child: IgnorePointer(
                            ignoring: !webviewVisible,
                            child: Column(
                              children: [
                                SizedBox(
                                  height: webviewVisible
                                      ? MediaQuery.paddingOf(context).top + 48
                                      : 0,
                                  child: webviewVisible
                                      ? Material(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primaryContainer,
                                          child: Padding(
                                            padding: EdgeInsets.only(
                                                top: MediaQuery.paddingOf(
                                                        context)
                                                    .top),
                                            child: Row(
                                              children: [
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: ValueListenableBuilder<
                                                      String>(
                                                    valueListenable:
                                                        _host.webviewHint,
                                                    builder:
                                                        (context, hint, _) {
                                                      return ValueListenableBuilder<
                                                          String>(
                                                        valueListenable: _host
                                                            .loginContextLabel,
                                                        builder: (context,
                                                            ctxLabel, __) {
                                                          return Column(
                                                            mainAxisSize:
                                                                MainAxisSize
                                                                    .min,
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            mainAxisAlignment:
                                                                MainAxisAlignment
                                                                    .center,
                                                            children: [
                                                              Text(
                                                                ctxLabel.isEmpty
                                                                    ? '登录 / 授权'
                                                                    : ctxLabel,
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style:
                                                                    const TextStyle(
                                                                  fontSize: 12,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                              ),
                                                              Text(
                                                                hint.isEmpty
                                                                    ? '完成后会自动切回应用'
                                                                    : hint,
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style:
                                                                    TextStyle(
                                                                  fontSize: 11,
                                                                  fontWeight: hint.isEmpty
                                                                      ? FontWeight
                                                                          .normal
                                                                      : FontWeight
                                                                          .bold,
                                                                  color: hint
                                                                          .isEmpty
                                                                      ? Theme.of(
                                                                              context)
                                                                          .colorScheme
                                                                          .onSurfaceVariant
                                                                      : Colors
                                                                          .redAccent,
                                                                ),
                                                              ),
                                                            ],
                                                          );
                                                        },
                                                      );
                                                    },
                                                  ),
                                                ),
                                                TextButton(
                                                  onPressed: () => _host
                                                      .webviewVisible
                                                      .value = false,
                                                  child: const Text('隐藏到后台'),
                                                ),
                                              ],
                                            ),
                                          ),
                                        )
                                      : null,
                                ),
                                Expanded(child: LoginWebView(host: _host)),
                              ],
                            ),
                          ),
                        ),
                        // 新账号/新场景登录开始时在顶栏下方短暂提示约 3.5 秒（IgnorePointer 不拦截任何点击，不遮挡题目）
                        Positioned(
                          top: MediaQuery.paddingOf(context).top + 54,
                          left: 20,
                          right: 20,
                          child: IgnorePointer(
                            child: AnimatedOpacity(
                              opacity: (_loginToastVisible && webviewVisible)
                                  ? 1
                                  : 0,
                              duration: const Duration(milliseconds: 250),
                              child: Center(
                                child: Material(
                                  elevation: 8,
                                  color: Colors.black.withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(20),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 8),
                                    child: Text(
                                      _host.loginToastMessage,
                                      textAlign: TextAlign.center,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        // 出现滑块/选图/短信验证等需要用户介入时，在屏幕中央弹出醒目警示卡片。
                        // 卡片之外的区域不拦截触摸，用户可直接操作底层的验证码/登录页面。
                        if (webviewVisible)
                          ValueListenableBuilder<String>(
                            valueListenable: _host.webviewHint,
                            builder: (context, hint, _) {
                              if (hint.isEmpty) return const SizedBox.shrink();
                              // 放在中上部：水平居中且够醒目，同时避免盖住页面下方的验证码题目/图片
                              return Align(
                                alignment: const Alignment(0, -0.62),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 20),
                                  child: Material(
                                    elevation: 14,
                                    color: Colors.red.shade700,
                                    borderRadius: BorderRadius.circular(16),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          20, 18, 20, 6),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Row(
                                            children: [
                                              Icon(Icons.warning_amber_rounded,
                                                  color: Colors.white,
                                                  size: 34),
                                              SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  '需要您手动完成验证',
                                                  style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 20,
                                                      fontWeight:
                                                          FontWeight.bold),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 10),
                                          Text(hint,
                                              style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 16,
                                                  height: 1.4)),
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.end,
                                            children: [
                                              TextButton(
                                                style: TextButton.styleFrom(
                                                    foregroundColor:
                                                        Colors.white),
                                                onPressed: () => _host
                                                    .webviewHint.value = '',
                                                child: const Text('知道了，先隐藏提示'),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MainTabs extends StatefulWidget {
  const _MainTabs({super.key});

  @override
  State<_MainTabs> createState() => _MainTabsState();
}

class _MainTabsState extends State<_MainTabs> with WidgetsBindingObserver {
  final GlobalKey<ConfigPageState> _configKey = GlobalKey<ConfigPageState>();
  final ValueNotifier<bool> _configBusy = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _configDirty = ValueNotifier<bool>(false);
  int _index = 0;
  bool _running = false;
  bool _showFullLogPrefix = false;
  bool _appInBackground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appInBackground = state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _configBusy.dispose();
    _configDirty.dispose();
    super.dispose();
  }

  Future<void> startRunFromExternal({String? scheduleId}) async {
    if (!mounted) return;
    setState(() => _index = 1);
    final host = _InheritedHost.of(context);
    final runtime = _InheritedRuntime.of(context);
    await _startRun(host, runtime,
        autoSave: true, scheduled: true, scheduleId: scheduleId);
  }

  void openRunHistory(String recordId) {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RunHistoryPage(initialRecordId: recordId),
      ),
    );
  }

  Future<void> openRunHistoryFromExternal() async {
    if (!mounted) return;
    final id = await NativeBridge.consumeOpenRunHistory();
    if (!mounted || id == null || id.isEmpty) return;
    openRunHistory(id);
  }

  Future<String> _resolveScheduleLabel(String? scheduleId) async {
    if (scheduleId == null || scheduleId.isEmpty) return '定时任务';
    try {
      final schedules = await NativeBridge.getSchedules();
      for (final schedule in schedules) {
        if ('${schedule['id']}' == scheduleId) {
          return formatScheduleLabel(schedule);
        }
      }
    } catch (_) {}
    return '定时任务';
  }

  Future<void> stopRunFromExternal() async {
    if (!mounted) return;
    final host = _InheritedHost.of(context);
    final runtime = _InheritedRuntime.of(context);
    await _stopRun(host, runtime);
  }

  @override
  Widget build(BuildContext context) {
    final runtime = _InheritedRuntime.of(context);
    final host = _InheritedHost.of(context);
    return Column(
      children: [
        Expanded(
          // 统一监听所有内层页面（配置四个 Tab 与日志页）的垂直滚动手势：
          // 手指上滑超过阈值隐藏顶部标题栏/底部操作条/底部 Tab，下拉恢复（Chrome 式）
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) => _onChromeScrollNotification(host, n),
            child: IndexedStack(
              index: _index,
              children: [
                ConfigPage(
                  key: _configKey,
                  runtime: runtime,
                  running: _running,
                  showBottomBar: false,
                  busyNotifier: _configBusy,
                  dirtyNotifier: _configDirty,
                ),
                _buildLogPage(host, runtime),
              ],
            ),
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: host.chromeHidden,
          builder: (context, logFs, _) {
            if (logFs) return const SizedBox.shrink();
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildSharedBottomBar(host, runtime),
                BottomNavigationBar(
                  currentIndex: _index,
                  onTap: (i) {
                    setState(() => _index = i);
                    if (host.chromeHidden.value) {
                      host.chromeHidden.value = false;
                    }
                  },
                  items: const [
                    BottomNavigationBarItem(
                        icon: Icon(Icons.settings), label: '配置'),
                    BottomNavigationBarItem(
                        icon: Icon(Icons.play_arrow), label: '运行/日志'),
                  ],
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  double _chromeDragAccum = 0;

  /// Chrome 式滚动手势：只看最外层垂直滚动（depth==0）的手动拖动，累计上滑 >45 隐藏顶/底栏，下拉 <-40 恢复
  bool _onChromeScrollNotification(
      HostServer host, ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _chromeDragAccum = 0;
    } else if ((notification is ScrollUpdateNotification &&
            notification.dragDetails != null) ||
        (notification is OverscrollNotification &&
            notification.dragDetails != null)) {
      final double delta = notification is ScrollUpdateNotification
          ? (notification.scrollDelta ?? 0)
          : (notification as OverscrollNotification).overscroll;
      _chromeDragAccum += delta;
      if (!host.chromeHidden.value && _chromeDragAccum > 45) {
        host.chromeHidden.value = true;
        _chromeDragAccum = 0;
      } else if (host.chromeHidden.value && _chromeDragAccum < -40) {
        host.chromeHidden.value = false;
        _chromeDragAccum = 0;
      }
    } else if (notification is ScrollEndNotification) {
      _chromeDragAccum = 0;
    }
    return false;
  }

  Widget _buildSharedBottomBar(HostServer host, PythonRuntime runtime) {
    return ValueListenableBuilder<bool>(
      valueListenable: _configBusy,
      builder: (context, busy, _) => ValueListenableBuilder<bool>(
        valueListenable: _configDirty,
        builder: (context, dirty, _) => SaveRunBottomBar(
          running: _running,
          busy: busy,
          dirty: dirty,
          onSave: () {
            _configKey.currentState?.saveConfig(showMessage: true);
          },
          onSaveAndRun: () {
            setState(() => _index = 1);
            unawaited(_startRun(host, runtime, autoSave: true));
          },
          onStop: () {
            unawaited(_stopRun(host, runtime));
          },
          onDiscard: () {
            _configKey.currentState?.discardChanges();
          },
        ),
      ),
    );
  }

  Future<void> _startRun(HostServer host, PythonRuntime runtime,
      {bool autoSave = true,
      bool scheduled = false,
      String? scheduleId}) async {
    if (_running) return;
    if (autoSave) {
      final configState = _configKey.currentState;
      if (configState != null) {
        host.addLog('INFO', '运行前自动保存配置...');
        final saved = await configState.saveConfig(showMessage: false);
        if (!saved) {
          host.addLog('ERROR', '配置保存失败，已取消运行');
          return;
        }
        if (mounted) showCenterToast(context, '已自动保存配置');
      }
    }
    if (!mounted) return;
    final startedAt = DateTime.now();
    final scheduleLabel =
        scheduled ? await _resolveScheduleLabel(scheduleId) : '';
    // 每次新运行先清空上一轮界面日志与概览卡片，避免新旧日志混在一起找不到本次起点
    host.clearLogs();
    // 通知权限弹窗不应阻塞运行（iOS 上 requestAuthorization 会等待用户点击；未授权也不影响运行）
    unawaited(NativeBridge.requestNotificationPermission());
    await NativeBridge.startRunService();
    if (!mounted) return;
    setState(() => _running = true);
    Map<String, dynamic>? resultData;
    String? runError;
    try {
      host.addLog('INFO', '开始运行小助手...');
      final res = await runtime.call('runtime.start');
      if (res is Map) {
        final data = Map<String, dynamic>.from(res);
        resultData = data;
        host.addCard(
          kind: 'run_result',
          title: '运行结果',
          group: 'result',
          data: data,
        );
        host.addLog('INFO', _formatRunResultSummary(data));
      } else {
        host.addLog('INFO', '运行结果: $res');
        resultData = <String, dynamic>{'ok': true, 'message': '$res'};
      }
    } catch (e) {
      runError = '$e';
      host.addLog('ERROR', '运行失败: $e');
    } finally {
      final finishedAt = DateTime.now();
      // 先抓取本次运行日志快照，再让收尾通知/更新检查往界面写新日志
      final logSnapshot =
          host.logs.value.map((item) => stripAnsi(item.text)).join('\n');
      await _finalizeRun(
        host: host,
        startedAt: startedAt,
        finishedAt: finishedAt,
        resultData: resultData,
        runError: runError,
        scheduled: scheduled,
        scheduleLabel: scheduleLabel,
        logSnapshot: logSnapshot,
      );
      if (mounted) setState(() => _running = false);
      unawaited(
          runAutoUpdateCheck(runtime, host, trigger: 'end', context: context));
      if (Platform.isAndroid) {
        // 两个首次运行提醒错开：后台权限提醒未弹过就先弹它，下一次运行再介绍一键登录功能
        final remindedPerms = await _maybeRemindBackgroundPermissions();
        if (!remindedPerms) {
          unawaited(_maybeRemindOneKeyFeature());
        }
      }
    }
  }

  /// 运行收尾：保存本地运行记录（最近 30 条，定时/手动都记）→ 展示通知完成态并按需投递结果通知。
  Future<void> _finalizeRun({
    required HostServer host,
    required DateTime startedAt,
    required DateTime finishedAt,
    required Map<String, dynamic>? resultData,
    required String? runError,
    required bool scheduled,
    required String scheduleLabel,
    required String logSnapshot,
  }) async {
    final data = resultData;
    final okTop = data?['ok'] == true;
    final stopped =
        data?['stopped'] == true || '${data?['message'] ?? ''}'.trim() == '已停止';
    final total = (data?['account_count'] as num?)?.toInt() ?? 0;
    final okCount = (data?['ok_accounts'] as num?)?.toInt() ?? 0;
    final failed = total - okCount > 0 ? total - okCount : 0;
    final errorText = runError ??
        (okTop ? '' : '${data?['message'] ?? data?['error'] ?? ''}'.trim());

    String status;
    String statusLabel;
    if (stopped) {
      status = 'stopped';
      statusLabel = '已停止';
    } else if (runError != null || data == null || !okTop) {
      status = 'failed';
      statusLabel = '异常';
    } else if (failed > 0) {
      status = 'partial';
      statusLabel = '部分失败';
    } else {
      status = 'ok';
      statusLabel = '全部成功';
    }

    final durationMs = finishedAt.difference(startedAt).inMilliseconds;
    final parts = <String>[
      if (total > 0) '账号 $total 个',
      if (total > 0) '成功 $okCount',
      if (failed > 0) '失败 $failed',
      '耗时 ${formatRunDuration(durationMs)}',
    ];
    final summary = parts.join(' · ');

    RunRecord? record;
    try {
      record = await RunHistoryStore.saveRun(
        trigger: scheduled ? 'scheduled' : 'manual',
        scheduleLabel: scheduleLabel,
        status: status,
        summary: summary,
        startedAt: startedAt,
        finishedAt: finishedAt,
        result: data,
        error: errorText,
        logText: '$logSnapshot\n\n本次运行$statusLabel（$summary）',
      );
    } catch (e) {
      host.addLog('WARN', '保存运行记录失败: $e');
    }

    final triggerPrefix = scheduled ? '定时运行' : '运行';
    final String title;
    switch (status) {
      case 'ok':
        title = '$triggerPrefix完成：全部成功';
        break;
      case 'partial':
        title = '$triggerPrefix完成：部分失败';
        break;
      case 'stopped':
        title = '$triggerPrefix已停止';
        break;
      default:
        title = '$triggerPrefix异常';
        break;
    }
    // 前台手动运行结果已在界面可见，不重复发系统通知；定时触发或 App 退到后台时发结果通知
    final notifyResult = scheduled || _appInBackground;
    try {
      await NativeBridge.finishRunService({
        'notifyResult': notifyResult,
        'title': title,
        'summary': summary,
        'shortText': statusLabel,
        'recordId': record?.id ?? '',
      });
    } catch (e) {
      host.addLog('WARN', '收尾通知失败: $e');
      await NativeBridge.stopRunService();
    }
  }

  Future<bool> _maybeRemindBackgroundPermissions() async {
    if (!await AppSettings.consumeBackgroundPermissionTipOnce()) return false;
    if (!mounted) return false;
    final go = await showConfirmDialog(
      context,
      title: '后台运行与定时权限',
      text:
          '首次运行已完成。如果希望息屏或切到后台后仍能继续运行，或按设定的时间自动定时运行，建议在「其他功能 → 后台运行与定时」开启相关权限（通知、精确闹钟、悬浮窗、忽略电池优化及自启动等）。\n\n是否现在前往设置？',
      confirmText: '去设置',
      cancelText: '稍后再说',
    );
    if (go && mounted) {
      await NativeBridge.openBackgroundSettings();
    }
    return true;
  }

  /// 一次性介绍一键登录功能与关闭入口（默认开启；用着不顺可关，全自动需搭配无障碍服务）
  Future<void> _maybeRemindOneKeyFeature() async {
    if (!await AppSettings.consumeOneKeyFeatureTipOnce()) return;
    if (!mounted) return;
    await showMessageDialog(
      context,
      '小提示：手机 QQ 一键登录',
      '小助手默认会先尝试手机 QQ 一键授权登录，可少填密码；但需要在手机 QQ 授权页点一次「同意」，'
      '若约 30 秒未操作会自动回退账密登录。\n\n'
      '如果觉得这一步麻烦或用着不顺利，可在【公共配置 → 登录】关闭「手机 QQ 一键授权登录」开关，'
      '之后账密自动登录会全程自动填表、无需人工操作。\n\n'
      '想连「同意」也自动点的话，可在【其他功能 → 权限】开启「QQ 授权页自动点击」无障碍服务。',
    );
  }

  String _formatRunResultSummary(Map<String, dynamic> data) {
    final ok = data['ok'] == true;
    final total = (data['account_count'] as num?)?.toInt() ?? 0;
    final okCount = (data['ok_accounts'] as num?)?.toInt() ?? 0;
    final failed = total - okCount < 0 ? 0 : total - okCount;
    final stopped = data['stopped'] == true;
    final parts = <String>[
      '共 $total 个账号',
      '成功 $okCount',
      if (failed > 0) '失败 $failed',
      if (stopped) '已手动停止',
    ];
    // 失败原因（如「没有有效账号」）保留在摘要行里，用户无需点开卡片即可看到
    final message = '${data['message'] ?? data['error'] ?? ''}'.trim();
    return '运行结果: ${ok ? '已完成' : '异常'}（${parts.join('，')}）'
        '${message.isEmpty ? '' : '：$message'}';
  }

  Future<void> _stopRun(HostServer host, PythonRuntime runtime) async {
    if (mounted) {
      showCenterToast(context, '已请求停止，需等当前活动结束才会停止',
          duration: const Duration(milliseconds: 2200));
    }
    host.addLog('WARN', '请求停止运行...');
    unawaited(NativeBridge.markRunStopping());
    try {
      final res = await runtime.call('runtime.stop');
      host.addLog('INFO', '停止结果: $res');
    } catch (e) {
      host.addLog('ERROR', '停止失败: $e');
    }
  }

  Future<void> _showOverviewSummary(
      BuildContext context, List<LogItem> allCards) async {
    List<LogItem> byGroup(String g) =>
        allCards.where((e) => e.cardGroup == g).toList();
    final before = byGroup('before');
    final after = byGroup('after');
    final others = allCards
        .where((e) => e.cardGroup != 'before' && e.cardGroup != 'after')
        .toList();

    Widget groupSection(String label, List<LogItem> list) {
      if (list.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 12, 2, 8),
            child: Text('$label（${list.length}）',
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
          ),
          for (final c in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: OverviewCard(item: c),
            ),
        ],
      );
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.85,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('概览汇总',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                  children: [
                    groupSection('运行前', before),
                    groupSection('运行后', after),
                    groupSection('其他', others),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLogPage(HostServer host, PythonRuntime runtime) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _running ? '正在运行（底部可停止）' : '运行日志',
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                tooltip: '运行记录',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                iconSize: 20,
                icon: Icon(Icons.history,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const RunHistoryPage(),
                  ),
                ),
              ),
              IconButton(
                tooltip: _showFullLogPrefix
                    ? '当前为完整前缀，点击切换简洁正文'
                    : '当前为简洁正文，点击显示时间/位置前缀',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                iconSize: 20,
                icon: Icon(
                  Icons.format_list_bulleted,
                  color: _showFullLogPrefix
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                onPressed: () =>
                    setState(() => _showFullLogPrefix = !_showFullLogPrefix),
              ),
              ValueListenableBuilder<List<LogItem>>(
                valueListenable: host.overviewCards,
                builder: (context, cards, _) {
                  return TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    onPressed: cards.isEmpty
                        ? null
                        : () => _showOverviewSummary(context, cards),
                    child: Text(
                      '概览${cards.isEmpty ? '' : '(${cards.length})'}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        AnimatedBuilder(
          animation: Listenable.merge([
            host.loginActive,
            host.webviewVisible,
            host.loginContextLabel,
          ]),
          builder: (context, _) {
            if (!host.loginActive.value || host.webviewVisible.value) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Material(
                color: Colors.orange.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.login, color: Colors.deepOrange),
                  title: Text(
                    '正在等待${host.loginContextLabel.value}完成，点击返回登录页',
                    style: const TextStyle(fontSize: 13),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => host.webviewVisible.value = true,
                ),
              ),
            );
          },
        ),
        Expanded(
            child:
                _LogListView(host: host, showFullPrefix: _showFullLogPrefix)),
      ],
    );
  }
}

/// 运行日志列表：有新日志时自动跟随最底部（手动上翻查看历史后暂停跟随），并提供跳转最上/最下按钮。
class _LogListView extends StatefulWidget {
  final HostServer host;
  final bool showFullPrefix;

  const _LogListView({required this.host, this.showFullPrefix = false});

  @override
  State<_LogListView> createState() => _LogListViewState();
}

class _LogListViewState extends State<_LogListView> {
  final ScrollController _scrollController = ScrollController();
  bool _scrollScheduled = false;
  bool _stickToBottom = true;
  bool _autoScrolling = false;
  bool _userDragging = false;

  @override
  void initState() {
    super.initState();
    widget.host.logClearTick.addListener(_onLogsCleared);
  }

  void _onLogsCleared() {
    _stickToBottom = true;
    _userDragging = false;
    _autoScrolling = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.minScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    widget.host.logClearTick.removeListener(_onLogsCleared);
    _scrollController.dispose();
    super.dispose();
  }

  void _jumpToOffset(double target, {bool animate = true}) {
    if (!_scrollController.hasClients) return;
    if (animate) {
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  /// 自动跟随最底部：ListView.builder 懒加载时 maxScrollExtent 会随构建逐步增大，需逐帧推进到真正底部
  void _scheduleScrollToBottom() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoFollow(0));
  }

  void _autoFollow(int attempt) {
    if (!mounted || !_stickToBottom || !_scrollController.hasClients) {
      _autoScrolling = false;
      _scrollScheduled = false;
      return;
    }
    _autoScrolling = true;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent - pos.pixels > 0.5 && attempt < 60) {
      _scrollController.jumpTo(pos.maxScrollExtent);
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _autoFollow(attempt + 1));
      return;
    }
    _autoScrolling = false;
    _scrollScheduled = false;
  }

  void _jumpToTop() {
    _stickToBottom = false;
    _userDragging = false;
    if (!_scrollController.hasClients) return;
    _jumpToOffset(_scrollController.position.minScrollExtent);
  }

  void _jumpToBottom() {
    _stickToBottom = true;
    _scheduleScrollToBottom();
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // 用户手指开始拖动：立即终止自动跟随，避免后台新日志把用户滚动拉回底部
      // （进入/退出 Chrome 隐藏手势由外层 _MainTabs 的全局滚动监听统一处理）
      _autoScrolling = false;
      _userDragging = true;
      _stickToBottom = false;
      return false;
    }
    if (notification is ScrollEndNotification) {
      if (_userDragging) {
        _userDragging = false;
        if (!_autoScrolling && _scrollController.hasClients) {
          final pos = _scrollController.position;
          _stickToBottom = pos.maxScrollExtent - pos.pixels <= 60;
        }
      }
      return false;
    }
    return false;
  }

  Future<void> _showLogDetail(
      BuildContext context, String rawLine, AnsiTheme theme) async {
    final compact = parseCompactLogLine(rawLine, theme: theme);
    final levelText = compact.level;
    final levelColor = compact.barColor;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Text('日志详情',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                  const SizedBox(width: 8),
                  if (levelText.isNotEmpty)
                    Text(
                      levelText,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: levelColor,
                      ),
                    ),
                ],
              ),
              const Divider(height: 16),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.5,
                ),
                child: SingleChildScrollView(
                  child: SelectableText.rich(
                    TextSpan(
                      style: const TextStyle(fontSize: 13, height: 1.35),
                      children: buildLogLineSpans(rawLine, theme: theme),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(
                          ClipboardData(text: stripAnsi(rawLine)));
                      Navigator.of(ctx).pop();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已复制该条日志')),
                      );
                    },
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    label: const Text('复制该行'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _logList(List<LogItem> items, AnsiTheme ansiTheme) {
    return ListView.builder(
      controller: _scrollController,
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        if (item.type == 'section') {
          return Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
            child: SectionHeaderBar(title: item.cardTitle),
          );
        }
        if (item.type == 'card') {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: OverviewCard(item: item),
          );
        }
        final line = item.text;
        if (widget.showFullPrefix) {
          return Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _showLogDetail(context, line, ansiTheme),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                child: Text.rich(
                  TextSpan(
                    children: buildLogLineSpans(line, theme: ansiTheme),
                  ),
                ),
              ),
            ),
          );
        }
        final compact = parseCompactLogLine(line, theme: ansiTheme);
        return Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () => _showLogDetail(context, line, ansiTheme),
            child: Container(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: compact.barColor, width: 3),
                ),
              ),
              padding: const EdgeInsets.fromLTRB(8, 3, 10, 3),
              child: Text.rich(
                TextSpan(
                  style: const TextStyle(fontSize: 12.5, height: 1.3),
                  children: compact.spans,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ansiTheme = AnsiPalette.forBrightness(Theme.of(context).brightness);
    return ColoredBox(
      color: ansiTheme.background,
      child: Stack(
        children: [
          ValueListenableBuilder<List<LogItem>>(
            valueListenable: widget.host.logs,
            builder: (context, items, _) {
              _scheduleScrollToBottom();
              return NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: _logList(items, ansiTheme),
              );
            },
          ),
          Positioned(
            right: 8,
            bottom: 8,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton.small(
                  heroTag: null,
                  tooltip: '跳到最上面',
                  onPressed: _jumpToTop,
                  child: const Icon(Icons.vertical_align_top, size: 18),
                ),
                const SizedBox(height: 8),
                FloatingActionButton.small(
                  heroTag: null,
                  tooltip: '跳到最下面',
                  onPressed: _jumpToBottom,
                  child: const Icon(Icons.vertical_align_bottom, size: 18),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _InheritedRuntime extends InheritedWidget {
  final PythonRuntime runtime;
  const _InheritedRuntime({required this.runtime, required super.child});

  static PythonRuntime of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_InheritedRuntime>()!.runtime;

  @override
  bool updateShouldNotify(covariant _InheritedRuntime oldWidget) =>
      oldWidget.runtime != runtime;
}

class _InheritedHost extends InheritedWidget {
  final HostServer host;
  const _InheritedHost({required this.host, required super.child});

  static HostServer of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_InheritedHost>()!.host;

  @override
  bool updateShouldNotify(covariant _InheritedHost oldWidget) =>
      oldWidget.host != host;
}
