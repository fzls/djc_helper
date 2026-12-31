import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:djc_helper_mobile/bridge/host_server.dart';
import 'package:djc_helper_mobile/ui/run_history_page.dart';
import 'package:djc_helper_mobile/util/run_history.dart';
import 'package:djc_helper_mobile/util/schedule_format.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('RunRecord JSON 往返与状态标签', () {
    final record = RunRecord(
      id: '123',
      startedAt: DateTime.utc(2026, 12, 31, 0, 0, 0).toIso8601String(),
      finishedAt: DateTime.utc(2026, 12, 31, 0, 2, 15).toIso8601String(),
      durationMs: 135000,
      trigger: 'scheduled',
      scheduleLabel: '每天 08:00',
      status: 'partial',
      accountCount: 2,
      okAccounts: 1,
      failedCount: 1,
      summary: '账号 2 个 · 成功 1 · 失败 1 · 耗时 2 分 15 秒',
      result: {
        'ok': true,
        'account_count': 2,
        'ok_accounts': 1,
        'accounts': [
          {'account': '风之凌殇', 'ok': true, 'activities': []},
          {'account': '小号', 'ok': false, 'activities': []},
        ],
      },
      logFile: '123.log',
    );
    final restored = RunRecord.fromJson(
        jsonDecode(jsonEncode(record.toJson())) as Map<String, dynamic>);
    expect(restored.id, '123');
    expect(restored.isScheduled, isTrue);
    expect(restored.statusLabel, '部分失败');
    expect(restored.accountCount, 2);
    expect(restored.okAccounts, 1);
    expect(restored.failedCount, 1);
    expect(restored.result?['account_count'], 2);
  });

  test('运行耗时与定时标签格式化', () {
    expect(formatRunDuration(0), '不到 1 秒');
    expect(formatRunDuration(125000), '2 分 5 秒');
    expect(formatRunDuration(3660000), '1 小时 1 分');
    expect(
      formatScheduleLabel({
        'hour': 8,
        'minute': 5,
        'weekdays': [1, 2, 3, 4, 5, 6, 7],
      }),
      '每天 08:05',
    );
    expect(
      formatScheduleLabel({
        'hour': 9,
        'minute': 0,
        'weekdays': [1, 3],
      }),
      '周一、周三 09:00',
    );
  });

  test('Runtime 进度事件转换为通知文案', () {
    var args = buildRunNotificationArgs({'phase': 'preparing'});
    expect(args.text, '正在准备运行…');
    expect(args.shortText, '准备中');

    args = buildRunNotificationArgs({
      'phase': 'login',
      'account': '风之凌殇',
      'account_index': 2,
      'account_count': 3,
      'progress': 333,
    });
    expect(args.text, '正在登录 2/3：风之凌殇');
    expect(args.shortText, '登录 2/3');

    args = buildRunNotificationArgs({
      'phase': 'running',
      'account': '风之凌殇',
      'account_index': 1,
      'account_count': 2,
      'activity': '心悦战场',
      'activity_index': 2,
      'activity_count': 5,
      'progress': 123,
    });
    expect(args.title, 'DNF蚊子腿小助手正在运行');
    expect(args.text, '账号 1/2 · 风之凌殇 · 活动 2/5：心悦战场');
    expect(args.shortText, '1/2 账号');
    expect(args.progress, 123);
    expect(args.max, 1000);

    args = buildRunNotificationArgs({
      'phase': 'running',
      'account': '',
      'account_count': 4,
      'done_accounts': 2,
      'progress': 500,
    });
    expect(args.text, '已完成 2/4 个账号');
    expect(args.shortText, '2/4 账号');

    args = buildRunNotificationArgs({'phase': 'post', 'progress': 1000});
    expect(args.text, '正在执行收尾流程…');
    expect(args.shortText, '收尾中');
    expect(args.progress, 1000);
  });

  testWidgets('运行详情页展示结果摘要、结果卡片与日志', (tester) async {
    final record = RunRecord(
      id: '1',
      startedAt: DateTime(2026, 12, 31, 8, 0, 0).toUtc().toIso8601String(),
      finishedAt: DateTime(2026, 12, 31, 8, 1, 20).toUtc().toIso8601String(),
      durationMs: 80000,
      trigger: 'scheduled',
      scheduleLabel: '每天 08:00',
      status: 'ok',
      accountCount: 1,
      okAccounts: 1,
      failedCount: 0,
      summary: '账号 1 个 · 成功 1 · 耗时 1 分 20 秒',
      result: {
        'ok': true,
        'account_count': 1,
        'ok_accounts': 1,
        'accounts': [
          {
            'account': '风之凌殇',
            'ok': true,
            'activities': [
              {'act': '心悦战场', 'ok': true}
            ],
          }
        ],
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RunRecordDetailPage(
          record: record,
          logLoader: (_) async => '开始运行小助手...\n风之凌殇 完成',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('运行详情'), findsOneWidget);
    expect(find.text('全部成功'), findsWidgets);
    expect(find.text('定时 · 每天 08:00'), findsOneWidget);
    expect(find.text('账号 1 个 · 成功 1 · 耗时 1 分 20 秒'), findsOneWidget);
    expect(find.text('运行结果'), findsOneWidget);
    expect(find.text('风之凌殇'), findsOneWidget);
    expect(find.textContaining('开始运行小助手'), findsOneWidget);
  });
}
