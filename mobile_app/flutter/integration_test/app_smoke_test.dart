// 端到端冒烟测试：记录真实 App 启动流程（Android 模拟器 / iOS 模拟器上由 flutter test integration_test 运行）。
// 不访问业务接口、不需要真实账号配置；仅验证 Python 运行时启动、页面渲染与「保存并运行」本地闭环。
import 'package:djc_helper_mobile/main.dart' as app;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 120),
  required String description,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  fail('等待超时（$description）: $finder');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('启动 → Python 就绪 → 配置页/日志页 → 保存并运行（无账号预期结果）', (tester) async {
    app.main();

    await _pumpUntilFound(
      tester,
      find.text('Python 就绪'),
      timeout: const Duration(seconds: 120),
      description: '等待 Python 运行时就绪',
    );

    // 等待配置页完成加载（首次安装为清洗后的模板配置，0 个账号）
    await _pumpUntilFound(
      tester,
      find.text('共 0 个账号'),
      timeout: const Duration(seconds: 60),
      description: '等待配置页加载完成',
    );
    expect(find.text('账号'), findsOneWidget);
    expect(find.text('公共配置'), findsOneWidget);
    expect(find.text('付费相关'), findsOneWidget);
    expect(find.text('其他功能'), findsOneWidget);
    expect(find.text('保存并运行'), findsOneWidget);
    expect(find.text('扫码导入配置'), findsOneWidget);
    expect(find.textContaining('暂无账号'), findsOneWidget);

    // 切到「运行/日志」页：应看到运行按钮与运行时就绪日志
    await tester.tap(find.text('运行/日志'));
    await _pumpUntilFound(tester, find.text('运行小助手'), description: '等待运行页');
    await _pumpUntilFound(
      tester,
      find.textContaining('Python 运行时已就绪'),
      description: '等待日志出现 Python 运行时已就绪',
    );

    // 回到配置页，点击「保存并运行」：保存配置后自动切到运行页并触发 runtime.start
    await tester.tap(find.text('配置'));
    await _pumpUntilFound(tester, find.text('保存并运行'), description: '回到配置页');
    await tester.tap(find.text('保存并运行'));

    // 无有效账号时应返回预期提示（验证 Dart→Python→Dart 全链路及自动跳转到运行/日志页）
    await _pumpUntilFound(
      tester,
      find.textContaining('没有有效账号'),
      timeout: const Duration(seconds: 60),
      description: '等待无账号预期提示',
    );

    // 运行结束后按钮恢复可用
    await _pumpUntilFound(
      tester,
      find.text('运行小助手'),
      timeout: const Duration(seconds: 30),
      description: '等待运行结束',
    );
  });
}
