import 'package:djc_helper_mobile/bridge/host_server.dart';
import 'package:djc_helper_mobile/bridge/python_runtime.dart';
import 'package:djc_helper_mobile/ui/center_toast.dart';
import 'package:djc_helper_mobile/ui/config_page.dart';
import 'package:djc_helper_mobile/ui/config_widgets.dart';
import 'package:djc_helper_mobile/ui/other_tab.dart';
import 'package:djc_helper_mobile/ui/save_run_bottom_bar.dart';
import 'package:djc_helper_mobile/util/app_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 使用假的 PythonRuntime，避免 Widget 测试依赖真实 Python/原生插件。
class _FakePythonRuntime extends PythonRuntime {
  _FakePythonRuntime() : super(HostServer());

  final List<String> calls = <String>[];
  Map<String, dynamic>? savedRaw;

  final Map<String, dynamic> rawConfig = <String, dynamic>{
    'account_configs': <Map<String, dynamic>>[
      <String, dynamic>{
        'name': '风之凌殇',
        'enable': true,
        'login_mode': 'auto_login',
        'account_info': <String, dynamic>{'account': '1054073896'},
      },
      <String, dynamic>{
        'name': '小号一号',
        'enable': false,
        'login_mode': 'qr_login',
        'account_info': <String, dynamic>{'account': '123456'},
      },
    ],
  };

  @override
  Future<dynamic> call(String method,
      [Map<String, dynamic> params = const {}]) async {
    calls.add(method);
    switch (method) {
      case 'config.get':
        return rawConfig;
      case 'config.switches':
        return <String, dynamic>{};
      case 'config.meta':
        return <String, dynamic>{
          'defaultAccount': '123456789',
          'accountLoginModes': <Map<String, dynamic>>[
            {'value': 'auto_login', 'label': '账号密码自动登录'},
            {'value': 'qr_login', 'label': '扫码/点击头像登录'},
          ],
          'externalLinks': <String, dynamic>{},
          'pay': <String, dynamic>{
            'enableCardSecret': false,
            'enablePayDirectly': false,
            'enableRecommendReward': false,
            'items': <String>[],
            'types': <String>[],
            'itemMoney': <String, dynamic>{},
            'maintainingTypes': <String>[],
          },
        };
      case 'config.save':
        savedRaw = params['raw'] as Map<String, dynamic>?;
        return <String, dynamic>{'ok': true};
      default:
        return <String, dynamic>{};
    }
  }
}

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('ConfigPage 加载配置、展示账号并支持保存并运行', (tester) async {
    final runtime = _FakePythonRuntime();
    var saveAndRunCalled = false;

    await tester.pumpWidget(
      _wrap(
        ConfigPage(
          runtime: runtime,
          onSaveAndRun: () async {
            saveAndRunCalled = true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('启用 1/2 个账号'), findsOneWidget);
    expect(find.text('风之凌殇'), findsOneWidget);
    expect(find.text('1054073896（账密）'), findsOneWidget);
    expect(find.text('小号一号（未启用）'), findsOneWidget);
    expect(find.text('123456（一键）'), findsOneWidget);
    expect(find.text('账号'), findsOneWidget);
    expect(find.text('公共配置'), findsOneWidget);
    expect(find.text('付费相关'), findsOneWidget);
    expect(find.text('其他功能'), findsOneWidget);
    expect(find.text('扫码导入配置'), findsOneWidget);
    expect(find.text('保存并运行'), findsOneWidget);

    // 切换标签到公共配置：「登录」区块排在最前面
    await tester.tap(find.text('公共配置'));
    await tester.pumpAndSettle();
    expect(find.text('登录'), findsOneWidget);
    expect(find.text('角色绑定与同步'), findsOneWidget);
    expect(tester.getTopLeft(find.text('登录')).dy,
        lessThan(tester.getTopLeft(find.text('角色绑定与同步')).dy));

    // 切回账号页并点击「保存并运行」
    await tester.tap(find.text('账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并运行'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(runtime.calls, contains('config.save'));
    expect(runtime.savedRaw, isNotNull);
    expect((runtime.savedRaw!['account_configs'] as List).length, 2);
    expect(saveAndRunCalled, isTrue);
  });

  testWidgets('ConfigPage 运行中禁止保存并运行', (tester) async {
    final runtime = _FakePythonRuntime();

    await tester.pumpWidget(_wrap(ConfigPage(runtime: runtime, running: true)));
    await tester.pumpAndSettle();

    expect(find.text('任务运行中，禁止保存配置'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '任务运行中，禁止保存配置'),
    );
    expect(button.onPressed, isNull);
    expect(runtime.calls, isNot(contains('config.save')));
  });

  testWidgets('ConfigPage showBottomBar=false 时由外层底部条统一接管', (tester) async {
    final runtime = _FakePythonRuntime();
    final busy = ValueNotifier<bool>(false);
    await tester.pumpWidget(
      _wrap(
        Column(
          children: [
            Expanded(
              child: ConfigPage(
                runtime: runtime,
                showBottomBar: false,
                busyNotifier: busy,
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: busy,
              builder: (context, isBusy, _) => SaveRunBottomBar(
                running: false,
                busy: isBusy,
                onSave: () {},
                onSaveAndRun: () {},
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('保存配置'), findsOneWidget);
    expect(find.text('保存并运行'), findsOneWidget);
    // 保存配置按钮只出现一次（底部统一条）
    expect(find.widgetWithText(OutlinedButton, '保存配置'), findsOneWidget);
  });

  testWidgets('SaveRunBottomBar 未运行显示保存/运行，运行中左键变停止运行', (tester) async {
    var saved = 0;
    var run = 0;
    var stop = 0;

    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => SaveRunBottomBar(
            running: false,
            onSave: () => saved++,
            onSaveAndRun: () => run++,
            onStop: () => stop++,
          ),
        ),
      ),
    );

    await tester.tap(find.text('保存配置'));
    await tester.tap(find.text('保存并运行'));
    expect(saved, 1);
    expect(run, 1);
    expect(stop, 0);

    await tester.pumpWidget(
      _wrap(
        SaveRunBottomBar(
          running: true,
          onSave: () => saved++,
          onSaveAndRun: () => run++,
          onStop: () => stop++,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('停止运行'), findsOneWidget);
    expect(find.text('运行中...'), findsOneWidget);
    expect(find.text('保存并运行'), findsNothing);

    await tester.tap(find.text('停止运行'));
    expect(stop, 1);
    final runBtn = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '运行中...'),
    );
    expect(runBtn.onPressed, isNull);
  });

  testWidgets('showCenterToast 在屏幕中间浮出并按时消失', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => showCenterToast(
              context,
              '配置已保存',
              duration: const Duration(milliseconds: 1500),
            ),
            child: const Text('触发'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发'));
    await tester.pump();
    expect(find.text('配置已保存'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.text('配置已保存'), findsNothing);
  });

  test('extractUrls 提取正文链接并去掉尾部标点', () {
    expect(extractUrls('详见 https://example.com/a?b=1，以及 http://x.cn/y。'), [
      'https://example.com/a?b=1',
      'http://x.cn/y',
    ]);
    expect(extractUrls('没有链接'), isEmpty);
  });

  testWidgets('showMessageDialog 带链接时显示「打开网页」按钮', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showMessageDialog(
                    context, '提示', '请访问 https://example.com/doc 查看'),
                child: const Text('打开弹窗'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();

    expect(find.text('打开网页'), findsOneWidget);
    expect(find.textContaining('https://example.com/doc', findRichText: true),
        findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
  });

  testWidgets('showConfirmDialog 支持确认按钮倒计时', (tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showConfirmDialog(
                    context,
                    title: '请确认购买信息',
                    text: '请确认输入的购买信息是否无误',
                    confirmCountdown: 3,
                  );
                },
                child: const Text('打开确认'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开确认'));
    await tester.pump();

    expect(find.text('确认（3s）'), findsOneWidget);
    expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('确认（2s）'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    expect(find.text('确认'), findsWidgets);
    expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  test('HostServer.addCard 追加卡片到日志流与概览汇总', () {
    final host = HostServer();
    host.addCard(
      kind: 'run_result',
      title: '运行结果',
      group: 'result',
      data: {'ok': true},
    );
    expect(host.logs.value.length, 1);
    expect(host.logs.value.last.type, 'card');
    expect(host.logs.value.last.cardKind, 'run_result');
    expect(host.overviewCards.value.length, 1);
    host.dispose();
  });

  test('sanitizeLogSecrets 脱敏票据参数且保留非敏感参数', () {
    const raw = '收到一键登录回调: https://ssl.ptlogin2.qq.com/jump?keyindex=19'
        '&clientuin=1054073896&clientkey=ABC123&ptkey=DEF456&u1=https%3A%2F%2Fconnect.qq.com';
    final safe = sanitizeLogSecrets(raw);
    expect(safe, contains('clientkey=***'));
    expect(safe, contains('ptkey=***'));
    expect(safe, isNot(contains('ABC123')));
    expect(safe, isNot(contains('DEF456')));
    expect(safe, contains('keyindex=19'));
    expect(safe, contains('clientuin=1054073896'));
    expect(sanitizeLogSecrets('普通文本无参数'), '普通文本无参数');
    expect(sanitizeLogSecrets('apps_p_skey=xyz&skey=abc'), 'apps_p_skey=***&skey=***');
  });

  test('HostServer.addLog 自动脱敏日志中的票据参数', () {
    final host = HostServer();
    host.addLog('INFO', 'WebView URL: https://x.com/a?clientkey=secret1&p=1');
    expect(host.logs.value.last.text, contains('clientkey=***'));
    expect(host.logs.value.last.text, isNot(contains('secret1')));
    host.dispose();
  });

  test('HostServer.addPrintLine 同 key 原地替换进度行', () {
    final host = HostServer();
    host.addPrintLine('10% [>]', key: 'cr-1');
    host.addPrintLine('50% [>>>]', key: 'cr-1');
    expect(host.logs.value.length, 1);
    expect(host.logs.value.last.text, '[PRINT] 50% [>>>]');
    expect(host.logs.value.last.lineKey, 'cr-1');

    host.addPrintLine('普通输出', key: 'cr-2');
    expect(host.logs.value.length, 2);
    // 同 key 再次刷新：替换原位置且不新增行
    host.addPrintLine('100% [>>>>]', key: 'cr-1');
    expect(host.logs.value.length, 2);
    expect(host.logs.value.first.text, '[PRINT] 100% [>>>>]');
    expect(host.logs.value.last.text, '[PRINT] 普通输出');
    host.dispose();
  });

  testWidgets('ConfigPage 修改配置后显示未保存提示并可放弃修改', (tester) async {
    final runtime = _FakePythonRuntime();
    runtime.rawConfig['common'] = <String, dynamic>{
      'try_auto_bind_new_activity': false,
    };
    final dirtyNotifier = ValueNotifier<bool>(false);
    await tester.pumpWidget(
      _wrap(ConfigPage(runtime: runtime, dirtyNotifier: dirtyNotifier)),
    );
    await tester.pumpAndSettle();
    expect(dirtyNotifier.value, isFalse);
    expect(find.text('有未保存的配置修改'), findsNothing);

    // 切到公共配置并展开「角色绑定与同步」折叠块
    await tester.tap(find.text('公共配置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色绑定与同步'));
    await tester.pumpAndSettle();
    // 切换开关产生未保存修改
    await tester.tap(find.text('尝试自动绑定新活动'));
    await tester.pumpAndSettle();

    expect(dirtyNotifier.value, isTrue);
    expect(find.text('有未保存的配置修改'), findsOneWidget);
    final common = runtime.rawConfig['common'] as Map<String, dynamic>;
    expect(common['try_auto_bind_new_activity'], isTrue);

    // 点击放弃修改并确认
    await tester.tap(find.text('放弃修改').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '放弃修改'));
    await tester.pumpAndSettle();

    expect(dirtyNotifier.value, isFalse);
    expect(find.text('有未保存的配置修改'), findsNothing);
    final sw = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, '尝试自动绑定新活动'));
    expect(sw.value, isFalse);
    await tester.pump(const Duration(seconds: 2));
    dirtyNotifier.dispose();
  });

  testWidgets('SaveRunBottomBar dirty 时显示放弃修改提示条', (tester) async {
    var discard = 0;
    await tester.pumpWidget(
      _wrap(
        SaveRunBottomBar(
          running: false,
          dirty: true,
          onSave: () {},
          onSaveAndRun: () {},
          onDiscard: () => discard++,
        ),
      ),
    );
    expect(find.text('有未保存的配置修改'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    expect(discard, 1);
  });

  testWidgets('StickyScrollView 折叠块可展开并显示内容', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StickyScrollView(
            children: [
              const StickySectionCard(
                title: '区块甲',
                child: Text('区块甲内容'),
              ),
              const StickySectionCard(
                title: '区块乙',
                initiallyExpanded: true,
                child: Text('区块乙内容'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('区块甲'), findsOneWidget);
    expect(find.text('区块甲内容'), findsNothing);
    expect(find.text('区块乙内容'), findsOneWidget);

    await tester.tap(find.text('区块甲'));
    await tester.pumpAndSettle();
    expect(find.text('区块甲内容'), findsOneWidget);

    await tester.tap(find.text('区块乙'));
    await tester.pumpAndSettle();
    expect(find.text('区块乙内容'), findsNothing);
  });

  testWidgets('ConfigTextField 的 placeholder 仅空值时显示', (tester) async {
    var value = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ConfigTextField(
              label: '主QQ',
              value: value,
              placeholder: '形如 1234567',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final hintFinder = find.text('形如 1234567');
    expect(hintFinder, findsOneWidget);
    final tf = tester.widget<TextField>(find.byType(TextField));
    expect(tf.decoration?.floatingLabelBehavior, FloatingLabelBehavior.always);
    double hintOpacity() => tester
        .widget<AnimatedOpacity>(find
            .ancestor(of: hintFinder, matching: find.byType(AnimatedOpacity))
            .first)
        .opacity;
    expect(hintOpacity(), 1.0);

    await tester.enterText(find.byType(TextField), '1054073896');
    await tester.pumpAndSettle();
    // 已填写后 placeholder 隐藏（InputDecorator 以透明度 0 隐藏 hint）
    expect(hintOpacity(), 0.0);
  });

  testWidgets('外观三档分段胶囊默认跟随系统并可切换', (tester) async {
    AppSettings.themeMode.value = ThemeMode.system;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OtherTab(runtime: _FakePythonRuntime(), meta: const {}),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('跟随系统'), findsOneWidget);
    expect(find.text('浅色'), findsOneWidget);
    expect(find.text('深色'), findsOneWidget);
    expect(AppSettings.themeMode.value, ThemeMode.system);

    await tester.tap(find.text('深色'));
    await tester.pump();
    expect(AppSettings.themeMode.value, ThemeMode.dark);
    await tester.tap(find.text('浅色'));
    await tester.pump();
    expect(AppSettings.themeMode.value, ThemeMode.light);
    await tester.pump(const Duration(milliseconds: 100));
    AppSettings.themeMode.value = ThemeMode.system;
  });
}
