import 'package:djc_helper_mobile/bridge/host_server.dart';
import 'package:djc_helper_mobile/ui/overview_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('账号概览警告字段强制红色且分组标签补全正确展示', (tester) async {
    final item = LogItem.card(
      kind: 'account_overview',
      title: '账号概览',
      group: 'before',
      data: {
        'cols': [
          {'key': 'idx', 'label': '序号', 'group': 'header'},
          {'key': 'name', 'label': '账号名', 'group': 'header'},
          {'key': 'xytype', 'label': '心悦类型', 'group': 'header'},
          {'key': 'last_month', 'label': '上月编年史等级', 'group': '编年史'},
          {'key': 'chronicle', 'label': '编年史', 'group': '编年史'},
        ],
        'rows': [
          [
            {'v': '1'},
            {'v': '风之凌殇'},
            {'v': '游戏家PRO'},
            {'v': '17'},
            {'v': 'token已过期', 'warn': true},
          ],
        ],
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(child: OverviewCard(item: item))),
    ));
    await tester.pumpAndSettle();

    var labelFound = false;
    final cs =
        Theme.of(tester.element(find.byType(AccountOverviewCard))).colorScheme;
    var foundRed = false;
    for (final w in tester.widgetList<Text>(find.byType(Text))) {
      final s = w.textSpan;
      if (s == null) continue;
      if (s.toPlainText().contains('上月编年史等级')) labelFound = true;
      s.visitChildren((child) {
        if (child is TextSpan && (child.text ?? '') == 'token已过期') {
          if (child.style?.color == cs.error) foundRed = true;
        }
        return true;
      });
    }
    expect(labelFound, isTrue);
    expect(foundRed, isTrue, reason: 'warn 字段必须使用 colorScheme.error 红色显示');
  });

  testWidgets('付费信息卡片支持前2后3折叠与显示全部切换', (tester) async {
    final recs = List<Map<String, dynamic>>.generate(
      8,
      (i) => {'buyAt': '2024-01-0${i + 1}', 'reason': '购买', 'month': i + 1},
    );
    final item = LogItem.card(
      kind: 'buy_info',
      title: '付费信息',
      group: 'after',
      data: {
        'active': true,
        'expireAt': '2099-01-01',
        'totalMonths': 36,
        'remainText': '剩余 30天',
        'qq': '123',
        'gameQqs': ['456', '789'],
        'hasRecords': true,
        'recordsDefault': [
          recs[0],
          recs[1],
          {'placeholder': '...省略...'},
          recs[5],
          recs[6],
          recs[7]
        ],
        'recordsAll': recs,
        'notes': '说明文本',
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(child: OverviewCard(item: item))),
    ));
    await tester.pumpAndSettle();

    expect(find.text('显示全部 8 条购买记录'), findsOneWidget);
    await tester.ensureVisible(find.text('显示全部 8 条购买记录'));
    await tester.tap(find.text('显示全部 8 条购买记录'));
    await tester.pumpAndSettle();
    expect(find.text('收起部分记录'), findsOneWidget);
  });

  testWidgets('运行结果卡片展示成功失败状态与失败活动明细', (tester) async {
    final item = LogItem.card(
      kind: 'run_result',
      title: '运行结果',
      group: 'result',
      data: {
        'ok': true,
        'account_count': 2,
        'ok_accounts': 1,
        'stopped': false,
        'accounts': [
          {
            'account': '风之凌殇',
            'ok': true,
            'stopped': false,
            'activities': [
              {'act': '签到', 'ok': true}
            ],
          },
          {
            'account': '小号七号',
            'ok': false,
            'stopped': false,
            'activities': [
              {'act': '签到', 'ok': false, 'error': 'boom'}
            ],
          },
        ],
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(child: OverviewCard(item: item))),
    ));
    await tester.pumpAndSettle();

    expect(find.text('部分失败'), findsOneWidget);
    expect(find.text('风之凌殇'), findsOneWidget);
    expect(find.text('小号七号'), findsOneWidget);
    expect(find.text('活动 1 个 · 成功 0 · 失败 1'), findsOneWidget);
    expect(find.text('• 签到：boom'), findsOneWidget);
  });

  testWidgets('运行结果卡片展示已手动停止状态', (tester) async {
    final item = LogItem.card(
      kind: 'run_result',
      title: '运行结果',
      group: 'result',
      data: {
        'ok': true,
        'account_count': 1,
        'ok_accounts': 1,
        'stopped': true,
        'accounts': [
          {
            'account': '风之凌殇',
            'ok': true,
            'stopped': true,
            'activities': [
              {'act': '签到', 'ok': true}
            ],
          },
        ],
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(child: OverviewCard(item: item))),
    ));
    await tester.pumpAndSettle();

    expect(find.text('已手动停止'), findsOneWidget);
    expect(find.textContaining('已收到停止请求，剩余活动跳过'), findsOneWidget);
  });
}
