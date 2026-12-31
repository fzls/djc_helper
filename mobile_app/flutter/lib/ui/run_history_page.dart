import 'package:flutter/material.dart';

import '../util/run_history.dart';
import 'overview_cards.dart';

/// 运行记录列表：本地保留最近 30 次运行，可按全部/定时/手动筛选，点开查看结果与当时完整日志。
class RunHistoryPage extends StatefulWidget {
  /// 从结果通知点进来时传入对应记录 id，加载完成后自动打开详情
  final String? initialRecordId;

  const RunHistoryPage({super.key, this.initialRecordId});

  @override
  State<RunHistoryPage> createState() => _RunHistoryPageState();
}

class _RunHistoryPageState extends State<RunHistoryPage> {
  List<RunRecord> _records = const [];
  bool _loading = true;
  String _filter = 'all';
  bool _openedInitial = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await RunHistoryStore.loadIndex();
    if (!mounted) return;
    setState(() {
      _records = list;
      _loading = false;
    });
    final initialId = widget.initialRecordId;
    if (!_openedInitial && initialId != null && initialId.isNotEmpty) {
      _openedInitial = true;
      final index = list.indexWhere((r) => r.id == initialId);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (index >= 0) {
          _openDetail(list[index]);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('未找到对应运行记录（可能已超过 30 条被清理）')),
          );
        }
      });
    }
  }

  List<RunRecord> get _filtered {
    switch (_filter) {
      case 'scheduled':
        return _records.where((r) => r.isScheduled).toList();
      case 'manual':
        return _records.where((r) => !r.isScheduled).toList();
      default:
        return _records;
    }
  }

  void _openDetail(RunRecord record) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RunRecordDetailPage(record: record),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _filtered;
    final scheduledCount = _records.where((r) => r.isScheduled).length;
    final manualCount = _records.length - scheduledCount;
    return Scaffold(
      appBar: AppBar(
        title: const Text('运行记录'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _reload,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: Row(
                    children: [
                      _filterChip('all', '全部（${_records.length}）'),
                      const SizedBox(width: 8),
                      _filterChip('scheduled', '定时（$scheduledCount）'),
                      const SizedBox(width: 8),
                      _filterChip('manual', '手动（$manualCount）'),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 2, 14, 4),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline,
                          size: 14, color: cs.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '本地保留最近 ${RunHistoryStore.keepCount} 次运行，超过后自动清理最旧的记录与日志',
                          style: TextStyle(
                              fontSize: 11.5, color: cs.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _reload,
                    child: filtered.isEmpty
                        ? ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [
                              SizedBox(
                                  height: MediaQuery.of(context).size.height *
                                      0.45),
                              Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.history_toggle_off,
                                        size: 44, color: cs.outline),
                                    const SizedBox(height: 10),
                                    Text(
                                      _records.isEmpty
                                          ? '暂无运行记录\n完成一次运行后会自动保存在这里'
                                          : '当前筛选下没有运行记录',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: cs.onSurfaceVariant),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(10, 4, 10, 24),
                            itemCount: filtered.length,
                            itemBuilder: (context, i) {
                              final record = filtered[i];
                              return _recordCard(context, record);
                            },
                          ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _filterChip(String value, String label) {
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      selected: selected,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _recordCard(BuildContext context, RunRecord record) {
    final cs = Theme.of(context).colorScheme;
    final color = _statusColor(cs, record.status);
    final sourceText = record.isScheduled
        ? '定时${record.scheduleLabel.isEmpty ? '' : ' · ${record.scheduleLabel}'}'
        : '手动运行';
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDetail(record),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(_statusIcon(record.status), size: 19, color: color),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      formatRunDateTime(record.startedTime),
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      record.statusLabel,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          color: color),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(Icons.chevron_right, size: 18, color: cs.outline),
                ],
              ),
              const SizedBox(height: 7),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  _chip(
                    context,
                    sourceText,
                    tint: record.isScheduled ? cs.primary : cs.onSurfaceVariant,
                  ),
                  if (record.accountCount > 0)
                    _chip(context, '账号 ${record.accountCount}'),
                  if (record.accountCount > 0)
                    _chip(context, '成功 ${record.okAccounts}',
                        tint: Colors.green.shade700),
                  if (record.failedCount > 0)
                    _chip(context, '失败 ${record.failedCount}', tint: cs.error),
                  _chip(context, '耗时 ${formatRunDuration(record.durationMs)}'),
                ],
              ),
              if (record.error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    record.error,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: cs.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, String text, {Color? tint}) {
    final cs = Theme.of(context).colorScheme;
    final color = tint ?? cs.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(text, style: TextStyle(fontSize: 11.5, color: color)),
    );
  }
}

/// 单次运行详情：结果摘要 + 运行结果卡片 + 当时完整日志文本。
class RunRecordDetailPage extends StatelessWidget {
  final RunRecord record;

  /// 日志加载器（默认从本地 run_history 目录读取；测试可注入）
  final Future<String> Function(RunRecord record)? logLoader;

  const RunRecordDetailPage({super.key, required this.record, this.logLoader});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = _statusColor(cs, record.status);
    final result = record.result;
    return Scaffold(
      appBar: AppBar(title: const Text('运行详情')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 28),
        children: [
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(_statusIcon(record.status), size: 20, color: color),
                      const SizedBox(width: 6),
                      Text(
                        record.statusLabel,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: color),
                      ),
                      const Spacer(),
                      Text(
                        record.isScheduled
                            ? '定时${record.scheduleLabel.isEmpty ? '' : ' · ${record.scheduleLabel}'}'
                            : '手动运行',
                        style: TextStyle(
                            fontSize: 12.5, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                  const Divider(height: 18),
                  _metaRow(
                      context, '开始时间', formatRunDateTime(record.startedTime)),
                  _metaRow(
                      context,
                      '结束时间',
                      formatRunDateTime(
                          DateTime.tryParse(record.finishedAt)?.toLocal() ??
                              record.startedTime)),
                  _metaRow(context, '耗时', formatRunDuration(record.durationMs)),
                  if (record.summary.isNotEmpty)
                    _metaRow(context, '结果摘要', record.summary),
                ],
              ),
            ),
          ),
          if (record.error.isNotEmpty)
            Card(
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              color: cs.errorContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  record.error,
                  style: TextStyle(fontSize: 12.5, color: cs.error),
                ),
              ),
            ),
          if (result != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: RunResultCard(title: '运行结果', data: result),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 14, 6, 6),
            child: Row(
              children: [
                const Icon(Icons.notes, size: 18),
                const SizedBox(width: 6),
                const Text('运行日志',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                const Spacer(),
                Text('仅保留本次运行的界面日志',
                    style:
                        TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ],
            ),
          ),
          FutureBuilder<String>(
            future: (logLoader ?? RunHistoryStore.loadLog)(record),
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final text = snapshot.data ?? '';
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.6)),
                ),
                child: SelectableText(
                  text.isEmpty ? '（本次运行没有日志记录）' : text,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _metaRow(BuildContext context, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(label,
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ),
          Expanded(
            child:
                SelectableText(value, style: const TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
    );
  }
}

Color _statusColor(ColorScheme cs, String status) {
  switch (status) {
    case 'ok':
      return Colors.green.shade700;
    case 'partial':
      return cs.error;
    case 'stopped':
      return Colors.orange.shade700;
    default:
      return cs.error;
  }
}

IconData _statusIcon(String status) {
  switch (status) {
    case 'ok':
      return Icons.check_circle_outline;
    case 'partial':
      return Icons.warning_amber_rounded;
    case 'stopped':
      return Icons.stop_circle_outlined;
    default:
      return Icons.error_outline;
  }
}
