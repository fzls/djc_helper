// 端到端冒烟测试：记录真实 App 启动流程（Android 模拟器 / iOS 模拟器上由 flutter test integration_test 运行）。
// 不访问业务接口、不需要真实账号配置；仅验证启动封面、配置加载、底部统一按钮条、「保存并运行」与重跑清日志闭环。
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

  testWidgets('启动 → 封面/标题 → 底部统一按钮条 → 保存并运行 → 重跑清日志', (tester) async {
    app.main();

    // 启动封面（可能一闪而过，不做强制出现断言；但不出现 Python 字样）
    expect(find.textContaining('Python'), findsNothing);

    // 顶部标题无「（移动端）」后缀，且版本副行出现作者与颜文字；等待配置页完成加载
    // 第 5 组起顶部计数为「启用 X/Y 个账号」（0 账号时为「启用 0/0 个账号」）
    await _pumpUntilFound(
      tester,
      find.text('启用 0/0 个账号'),
      timeout: const Duration(seconds: 120),
      description: '等待配置页加载完成（Python 就绪）',
    );
    expect(find.text('DNF蚊子腿小助手'), findsOneWidget);
    expect(find.text('DNF蚊子腿小助手（移动端）'), findsNothing);
    expect(find.text('Python 就绪'), findsNothing);
    expect(find.textContaining('by风之凌殇'), findsOneWidget);

    // 首次启动的「从电脑导入已有配置」引导卡（CI 全新安装必弹）：点「稍后自己配」关闭，
    // 避免弹窗挡住后续对底部操作条与 Tab 的 tap（弹窗在 Python 就绪后异步出现，轮询几次）
    for (var i = 0; i < 6; i++) {
      final later = find.text('稍后自己配');
      if (later.evaluate().isNotEmpty) {
        await tester.tap(later);
        await tester.pump(const Duration(milliseconds: 400));
        break;
      }
      await tester.pump(const Duration(milliseconds: 500));
    }

    // 首次配置 0 账号，底部统一操作条显示 [保存配置] [保存并运行]
    expect(find.text('账号'), findsOneWidget);
    expect(find.text('保存配置'), findsOneWidget);
    expect(find.text('保存并运行'), findsOneWidget);

    // 切到「运行/日志」页：底部仍是同一个 [保存配置] [保存并运行] 操作条
    await tester.tap(find.text('运行/日志'));
    await _pumpUntilFound(tester, find.text('运行日志'), description: '等待运行日志页');
    expect(find.text('保存并运行'), findsOneWidget);
    expect(find.text('运行小助手'), findsNothing);

    // 点击底部「保存并运行」：自动保存 + 中间 toast + 启动运行（0 账号返回预期提示）
    await tester.tap(find.text('保存并运行'));
    await _pumpUntilFound(
      tester,
      find.textContaining('没有有效账号'),
      timeout: const Duration(seconds: 60),
      description: '等待无账号预期提示',
    );
    await _pumpUntilFound(tester, find.text('保存并运行'),
        timeout: const Duration(seconds: 30), description: '等待运行结束');
    expect(find.textContaining('开始运行小助手'), findsOneWidget);

    // 再次运行：先清空上次日志再输出新日志（界面中只有 1 条「开始运行小助手」）
    await tester.tap(find.text('保存并运行'));
    await _pumpUntilFound(
      tester,
      find.text('保存并运行'),
      timeout: const Duration(seconds: 30),
      description: '等待第二次运行结束',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('开始运行小助手'), findsOneWidget);
    expect(find.textContaining('没有有效账号'), findsOneWidget);
  });
}
