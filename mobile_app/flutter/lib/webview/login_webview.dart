import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/host_server.dart';

/// 承载顶层 ptlogin 登录页与目标域名 SSO 采集，向 Python 暴露 CookieManager 能力。
class LoginWebView extends StatefulWidget {
  final HostServer host;
  final String initialUrl;
  final String userAgent;

  const LoginWebView({
    super.key,
    required this.host,
    this.initialUrl = 'about:blank',
    this.userAgent = '',
  });

  @override
  State<LoginWebView> createState() => _LoginWebViewState();
}

class _LoginWebViewState extends State<LoginWebView> {
  InAppWebViewController? _controller;
  String _currentUrl = 'about:blank';

  static String _shortUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null)
      return raw.length > 120 ? '${raw.substring(0, 120)}...' : raw;
    return '${uri.scheme}://${uri.host}${uri.path}';
  }

  @override
  void initState() {
    super.initState();
    final host = widget.host;
    host.onOpenUrl = (url, ua) async {
      _currentUrl = url;
      if (url.isEmpty || url == 'about:blank') return;
      final uri = WebUri(url);
      if (ua.isNotEmpty) {
        await _controller?.setSettings(
          settings: InAppWebViewSettings(
            userAgent: ua,
            javaScriptEnabled: true,
            thirdPartyCookiesEnabled: true,
            useShouldOverrideUrlLoading: true,
          ),
        );
      }
      await _controller?.loadUrl(urlRequest: URLRequest(url: uri));
    };
    host.onEvalJs = (js) async => _controller?.evaluateJavascript(source: js);
    host.onGetCookies = (url) async {
      final target = (url.isEmpty || url == 'about:blank') ? _currentUrl : url;
      if (target.isEmpty || target == 'about:blank') return [];
      try {
        final cookies =
            await CookieManager.instance().getCookies(url: WebUri(target));
        return cookies
            .map((c) => {
                  'name': c.name,
                  'value': c.value,
                  'domain': c.domain,
                  'path': c.path,
                })
            .toList();
      } catch (e) {
        host.addLog('WARN', '读取 Cookie 失败: $e');
        return [];
      }
    };
    host.onClearCookies = () async {
      await CookieManager.instance().deleteAllCookies();
    };
    host.onCurrentUrl = () async => _currentUrl;
    host.onCloseWebView = () async {
      await _controller?.loadUrl(
          urlRequest: URLRequest(url: WebUri('about:blank')));
    };
    host.onOpenExternal = (url) async {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    };
    host.onResume = () async {
      await _controller?.reload();
    };
  }

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(widget.initialUrl)),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        thirdPartyCookiesEnabled: true,
        useShouldOverrideUrlLoading: true,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        mediaPlaybackRequiresUserGesture: false,
        userAgent: widget.userAgent.isEmpty ? null : widget.userAgent,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
      },
      onUpdateVisitedHistory: (controller, url, isReload) {
        _currentUrl = url.toString();
        widget.host.addLog('INFO', 'WebView URL: ${_shortUrl(_currentUrl)}');
      },
      onLoadStop: (controller, url) {
        if (url != null && url.toString().isNotEmpty) {
          _currentUrl = url.toString();
          widget.host
              .addLog('INFO', 'WebView 主文档加载完成: ${_shortUrl(_currentUrl)}');
        }
      },
      shouldOverrideUrlLoading: (controller, navigationAction) async {
        final uri = navigationAction.request.url;
        if (uri == null) return NavigationActionPolicy.ALLOW;
        final scheme = uri.scheme.toLowerCase();
        final isMainFrame = navigationAction.isForMainFrame;
        // 网页中间跳转页常用 mqqapi://forward/url 试图拉起 QQ 浏览器；WebView 已共享 CookieManager，无需拉起外部 App
        if (scheme == 'mqqapi' && uri.host == 'forward') {
          widget.host.addLog('INFO', '忽略中间页拉起 QQ 跳转: ${_shortUrl(uri.toString())}');
          return NavigationActionPolicy.CANCEL;
        }
        // 普通网页请求放行；其余自定义 scheme（wtloginmqq://、mqq://、qq:// 等）都是要拉起外部 App
        const webSchemes = {
          'http',
          'https',
          'about',
          'data',
          'blob',
          'javascript',
          'file'
        };
        if (!webSchemes.contains(scheme)) {
          widget.host.addLog(
              'INFO',
              '拦截外部跳转(${uri.scheme}, mainFrame=$isMainFrame): ${_shortUrl(uri.toString())}');
          // 只有主文档跳转才拉起外部 App，避免子 iframe/广告请求把用户切出登录页
          if (isMainFrame) {
            try {
              final ok =
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
              if (!ok) {
                widget.host
                    .addLog('WARN', '没有 App 能处理该跳转: ${_shortUrl(uri.toString())}');
              }
            } catch (e) {
              widget.host.addLog('WARN', '拉起外部 App 失败: $e');
            }
          }
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
      onReceivedError: (controller, request, error) {
        // 只记录主文档加载失败；子资源（统计脚本/打点域名被拦截或 DNS 失败）不打 ERROR 刷屏
        if (request.isForMainFrame ?? true) {
          widget.host.addLog('ERROR',
              'WebView 主文档加载失败: ${_shortUrl(request.url.toString())} -> ${error.description}');
        }
      },
    );
  }
}
