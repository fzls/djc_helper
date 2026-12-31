import 'package:djc_helper_mobile/bridge/host_server.dart';
import 'package:djc_helper_mobile/bridge/python_runtime.dart';
import 'package:djc_helper_mobile/ui/center_toast.dart';
import 'package:djc_helper_mobile/ui/config_page.dart';
import 'package:djc_helper_mobile/ui/save_run_bottom_bar.dart';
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
}
