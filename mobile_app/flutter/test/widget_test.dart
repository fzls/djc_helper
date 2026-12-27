import 'package:djc_helper_mobile/bridge/host_server.dart';
import 'package:djc_helper_mobile/bridge/python_runtime.dart';
import 'package:djc_helper_mobile/ui/config_page.dart';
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
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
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

    expect(find.text('共 2 个账号'), findsOneWidget);
    expect(find.text('风之凌殇'), findsOneWidget);
    expect(find.text('小号一号'), findsOneWidget);
    expect(find.text('账号'), findsOneWidget);
    expect(find.text('公共配置'), findsOneWidget);
    expect(find.text('付费相关'), findsOneWidget);
    expect(find.text('其他功能'), findsOneWidget);
    expect(find.text('扫码导入配置'), findsOneWidget);
    expect(find.text('保存并运行'), findsOneWidget);

    // 切换标签到公共配置
    await tester.tap(find.text('公共配置'));
    await tester.pumpAndSettle();
    expect(find.text('角色绑定与同步'), findsOneWidget);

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
}
