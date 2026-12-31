import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 一次运行的本地记录（定时/手动都存档，保留最近 30 条）。
class RunRecord {
  final String id;
  final String startedAt;
  final String finishedAt;
  final int durationMs;

  /// 'scheduled'（定时触发）或 'manual'（手动触发）
  final String trigger;

  /// 定时触发的任务展示标签（如「每天 08:00」）；手动运行为空
  final String scheduleLabel;

  /// 'ok' | 'partial' | 'failed' | 'stopped'
  final String status;
  final int accountCount;
  final int okAccounts;
  final int failedCount;
  final String summary;
  final String error;
  final Map<String, dynamic>? result;
  final String logFile;

  const RunRecord({
    required this.id,
    required this.startedAt,
    required this.finishedAt,
    required this.durationMs,
    required this.trigger,
    required this.scheduleLabel,
    required this.status,
    required this.accountCount,
    required this.okAccounts,
    required this.failedCount,
    required this.summary,
    this.error = '',
    this.result,
    this.logFile = '',
  });

  bool get isScheduled => trigger == 'scheduled';

  DateTime get startedTime =>
      DateTime.tryParse(startedAt)?.toLocal() ?? DateTime.now();

  String get statusLabel {
    switch (status) {
      case 'ok':
        return '全部成功';
      case 'partial':
        return '部分失败';
      case 'stopped':
        return '已停止';
      default:
        return '异常';
    }
  }

  factory RunRecord.fromJson(Map<String, dynamic> json) {
    final rawResult = json['result'];
    return RunRecord(
      id: '${json['id'] ?? ''}',
      startedAt: '${json['startedAt'] ?? ''}',
      finishedAt: '${json['finishedAt'] ?? ''}',
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      trigger: '${json['trigger'] ?? 'manual'}',
      scheduleLabel: '${json['scheduleLabel'] ?? ''}',
      status: '${json['status'] ?? 'failed'}',
      accountCount: (json['accountCount'] as num?)?.toInt() ?? 0,
      okAccounts: (json['okAccounts'] as num?)?.toInt() ?? 0,
      failedCount: (json['failedCount'] as num?)?.toInt() ?? 0,
      summary: '${json['summary'] ?? ''}',
      error: '${json['error'] ?? ''}',
      result: rawResult is Map ? Map<String, dynamic>.from(rawResult) : null,
      logFile: '${json['logFile'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'startedAt': startedAt,
        'finishedAt': finishedAt,
        'durationMs': durationMs,
        'trigger': trigger,
        'scheduleLabel': scheduleLabel,
        'status': status,
        'accountCount': accountCount,
        'okAccounts': okAccounts,
        'failedCount': failedCount,
        'summary': summary,
        'error': error,
        'result': result,
        'logFile': logFile,
      };
}

/// 运行记录持久化：应用私有目录 `run_history/index.json` + 每次运行一个 `*.log` 文本快照。
class RunHistoryStore {
  static const int keepCount = 30;

  static Future<Directory> _dir() async {
    final base = Platform.isIOS
        ? await getApplicationSupportDirectory()
        : await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}run_history');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<List<RunRecord>> loadIndex() async {
    try {
      final dir = await _dir();
      final file = File('${dir.path}${Platform.pathSeparator}index.json');
      if (!await file.exists()) return const <RunRecord>[];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return const <RunRecord>[];
      final list = <RunRecord>[];
      for (final item in raw) {
        if (item is Map) {
          list.add(RunRecord.fromJson(Map<String, dynamic>.from(item)));
        }
      }
      return list;
    } catch (_) {
      return const <RunRecord>[];
    }
  }

  static Future<RunRecord> saveRun({
    required String trigger,
    required String scheduleLabel,
    required String status,
    required String summary,
    required DateTime startedAt,
    required DateTime finishedAt,
    Map<String, dynamic>? result,
    String error = '',
    required String logText,
  }) async {
    final dir = await _dir();
    final id = '${DateTime.now().microsecondsSinceEpoch}';
    final logName = '$id.log';
    try {
      await File('${dir.path}${Platform.pathSeparator}$logName')
          .writeAsString(logText);
    } catch (_) {}
    final data = result;
    final record = RunRecord(
      id: id,
      startedAt: startedAt.toUtc().toIso8601String(),
      finishedAt: finishedAt.toUtc().toIso8601String(),
      durationMs: finishedAt.difference(startedAt).inMilliseconds,
      trigger: trigger,
      scheduleLabel: scheduleLabel,
      status: status,
      accountCount: (data?['account_count'] as num?)?.toInt() ?? 0,
      okAccounts: (data?['ok_accounts'] as num?)?.toInt() ?? 0,
      failedCount: _failedCount(data),
      summary: summary,
      error: error,
      result: data,
      logFile: logName,
    );
    final list = await loadIndex();
    final next = <RunRecord>[record, ...list];
    final kept = next.take(keepCount).toList();
    for (final dropped in next.skip(keepCount)) {
      await _deleteLog(dir, dropped.logFile);
    }
    try {
      final file = File('${dir.path}${Platform.pathSeparator}index.json');
      await file.writeAsString(
        jsonEncode(kept.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
    return record;
  }

  static int _failedCount(Map<String, dynamic>? data) {
    if (data == null) return 0;
    final total = (data['account_count'] as num?)?.toInt() ?? 0;
    final ok = (data['ok_accounts'] as num?)?.toInt() ?? 0;
    return total - ok > 0 ? total - ok : 0;
  }

  static Future<String> loadLog(RunRecord record) async {
    try {
      final dir = await _dir();
      final name =
          record.logFile.isNotEmpty ? record.logFile : '${record.id}.log';
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      if (!await file.exists()) return '';
      return await file.readAsString();
    } catch (_) {
      return '';
    }
  }

  static Future<void> _deleteLog(Directory dir, String logFile) async {
    if (logFile.isEmpty) return;
    try {
      final file = File('${dir.path}${Platform.pathSeparator}$logFile');
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

String formatRunDateTime(DateTime dt) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
      '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
}

String formatRunDuration(int ms) {
  if (ms <= 0) return '不到 1 秒';
  final totalSeconds = ms ~/ 1000;
  if (totalSeconds < 1) return '不到 1 秒';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '$hours 小时 ${minutes > 0 ? '$minutes 分' : ''}'.trim();
  }
  if (minutes > 0) {
    return '$minutes 分${seconds > 0 ? ' $seconds 秒' : ''}';
  }
  return '$seconds 秒';
}
