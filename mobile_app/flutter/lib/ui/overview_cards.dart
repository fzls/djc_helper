import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/host_server.dart';
import '../util/ansi_text.dart';
import 'config_widgets.dart';

/// 替代 PC show_head_line 框线的移动端分节标题条：左竖条 + 浅色圆角底 + 加粗标题。
class SectionHeaderBar extends StatelessWidget {
  final String title;

  const SectionHeaderBar({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: cs.secondaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: cs.primary, width: 4)),
      ),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.bold,
          color: cs.onSecondaryContainer,
          height: 1.25,
        ),
      ),
    );
  }
}

/// 统一概览卡片分发组件：日志流嵌入与「概览(N)」汇总窗口共用同一套组件。
class OverviewCard extends StatelessWidget {
  final LogItem item;

  const OverviewCard({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final data = item.cardData ?? const <String, dynamic>{};
    switch (item.cardKind) {
      case 'account_overview':
        return AccountOverviewCard(title: item.cardTitle, data: data);
      case 'activity_overview':
        return ActivityOverviewCard(title: item.cardTitle, data: data);
      case 'expected_activities':
        return ExpectedActivitiesCard(title: item.cardTitle, data: data);
      case 'buy_info':
        return BuyInfoCard(title: item.cardTitle, data: data);
      case 'run_result':
        return RunResultCard(title: item.cardTitle, data: data);
      default:
        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text('${item.cardTitle}\n$data',
                style: const TextStyle(fontSize: 12)),
          ),
        );
    }
  }
}

/// 可折叠外层概览卡片壳（默认展开，标题行右侧有 展开/收起 小按钮）。
class _OverviewShell extends StatefulWidget {
  final String title;
  final String? badge;
  final Color? badgeColor;
  final Widget child;

  const _OverviewShell({
    required this.title,
    required this.child,
    this.badge,
    this.badgeColor,
  });

  @override
  State<_OverviewShell> createState() => _OverviewShellState();
}

class _OverviewShellState extends State<_OverviewShell> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  Icon(Icons.analytics_outlined, size: 18, color: cs.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: cs.primary,
                      ),
                    ),
                  ),
                  if (widget.badge != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(
                        widget.badge!,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: widget.badgeColor != null
                                ? FontWeight.bold
                                : FontWeight.normal,
                            color: widget.badgeColor ?? cs.onSurfaceVariant),
                      ),
                    ),
                  Text(
                    _expanded ? '收起' : '展开',
                    style: TextStyle(fontSize: 12, color: cs.primary),
                  ),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: cs.primary,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: widget.child,
            ),
        ],
      ),
    );
  }
}

Map<String, dynamic> _asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<dynamic> _asList(dynamic v) => v is List ? v : const <dynamic>[];

/// 账号概览（sas）卡片：分组两列网格，标签使用共享列规格提供的手机补全名。
class AccountOverviewCard extends StatelessWidget {
  final String title;
  final Map<String, dynamic> data;

  const AccountOverviewCard(
      {super.key, required this.title, required this.data});

  static const List<String> _groupOrder = [
    '心悦与聚豆',
    '心悦组队',
    '编年史',
    '论坛',
  ];

  @override
  Widget build(BuildContext context) {
    final rows = _asList(data['rows']);
    final cols = _asList(data['cols']).map(_asMap).toList();

    // 分组顺序：默认已知顺序优先，规格表里后续新增的未知分组按出现顺序追加在最后
    final presentGroups = <String>{};
    for (final c in cols) {
      final g = '${c['group'] ?? ''}';
      if (g.isNotEmpty && g != 'header') presentGroups.add(g);
    }
    final orderedGroups = <String>[
      for (final g in _groupOrder)
        if (presentGroups.contains(g)) g,
      for (final g in presentGroups)
        if (!_groupOrder.contains(g)) g,
    ];

    return _OverviewShell(
      title: title,
      badge: '${rows.length} 个账号',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var ri = 0; ri < rows.length; ri++)
            _buildAccountCard(context, _asList(rows[ri]), cols, orderedGroups),
        ],
      ),
    );
  }

  Widget _buildAccountCard(
    BuildContext context,
    List<dynamic> row,
    List<Map<String, dynamic>> cols,
    List<String> orderedGroups,
  ) {
    final cs = Theme.of(context).colorScheme;
    final byKey = <String, Map<String, dynamic>>{};
    for (var i = 0; i < cols.length; i++) {
      final cell = i < row.length ? _asMap(row[i]) : const <String, dynamic>{};
      byKey['${cols[i]['key']}'] = cell;
    }

    String rawOf(String key) => '${byKey[key]?['v'] ?? ''}';
    final theme = AnsiPalette.forBrightness(Theme.of(context).brightness);

    List<Widget> groupWidgets = [];
    for (final g in orderedGroups) {
      final groupCols = <Map<String, dynamic>>[];
      for (final c in cols) {
        if ('${c['group']}' == g) groupCols.add(c);
      }
      if (groupCols.isEmpty) continue;
      groupWidgets.add(Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                g,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: cs.primary,
                ),
              ),
            ),
            Expanded(
              child: Divider(color: cs.outlineVariant, height: 1),
            ),
          ],
        ),
      ));
      groupWidgets.add(LayoutBuilder(
        builder: (context, constraints) {
          final w = (constraints.maxWidth - 10) / 2;
          return Wrap(
            spacing: 10,
            runSpacing: 5,
            children: [
              for (final c in groupCols)
                SizedBox(
                  width: w,
                  child:
                      _buildFieldCell(context, c, byKey['${c['key']}']!, theme),
                ),
            ],
          );
        },
      ));
    }

    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    style: TextStyle(fontSize: 14, color: cs.onSurface),
                    children: [
                      TextSpan(
                        text: '#${rawOf('idx')} ',
                        style: TextStyle(color: cs.primary),
                      ),
                      ...parseAnsi(rawOf('name'),
                          theme: theme,
                          baseStyle: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: cs.onSurface,
                          )),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: parseAnsi(
                        rawOf('xytype').isEmpty ? '心悦未知' : rawOf('xytype'),
                        theme: theme,
                        baseStyle: TextStyle(
                            fontSize: 11, color: cs.onPrimaryContainer),
                      ),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 11, color: cs.onPrimaryContainer),
                  ),
                ),
              ),
            ],
          ),
          ...groupWidgets,
        ],
      ),
    );
  }

  Widget _buildFieldCell(
    BuildContext context,
    Map<String, dynamic> col,
    Map<String, dynamic> cell,
    AnsiTheme theme,
  ) {
    final cs = Theme.of(context).colorScheme;
    final label = '${col['label'] ?? ''}';
    final valAnsi = '${cell['v'] ?? ''}';
    final isWarn = cell['warn'] == true;
    final baseStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: isWarn ? cs.error : cs.onSurface,
    );
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label  ',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.normal,
              color: cs.onSurfaceVariant,
            ),
          ),
          if (isWarn)
            TextSpan(
                text: stripAnsi(valAnsi).isEmpty ? '—' : stripAnsi(valAnsi),
                style: baseStyle)
          else
            ...parseAnsi(valAnsi.isEmpty ? '—' : valAnsi,
                theme: theme, baseStyle: baseStyle),
        ],
      ),
    );
  }
}

/// 活动概览（免费 / 短期付费）卡片。
class ActivityOverviewCard extends StatelessWidget {
  final String title;
  final Map<String, dynamic> data;

  const ActivityOverviewCard(
      {super.key, required this.title, required this.data});

  @override
  Widget build(BuildContext context) {
    final free = _asList(data['free']);
    final paid = _asList(data['paid']);
    final notice = '${data['notice'] ?? ''}';
    final cs = Theme.of(context).colorScheme;

    return _OverviewShell(
      title: title,
      badge: '免费${free.length} / 付费${paid.length}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (notice.trim().isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                notice,
                style:
                    TextStyle(fontSize: 12, color: cs.onSurface, height: 1.4),
              ),
            ),
          _buildCategory(context, '长期免费活动', free),
          const SizedBox(height: 8),
          _buildCategory(context, '短期付费活动', paid),
        ],
      ),
    );
  }

  Widget _buildCategory(
      BuildContext context, String name, List<dynamic> items) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            '$name（${items.length}）',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: cs.primary,
            ),
          ),
        ),
        if (items.isEmpty)
          Text('暂无活动',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        for (final it in items) _buildActRow(context, _asMap(it)),
      ],
    );
  }

  Widget _buildActRow(BuildContext context, Map<String, dynamic> it) {
    final cs = Theme.of(context).colorScheme;
    final days = (it['remaining_days'] as num?)?.toInt() ?? 0;
    final expired = it['expired'] == true || days < 0;
    final url = '${it['url'] ?? ''}';

    Color tagBg;
    Color tagFg;
    String tagText;
    if (expired) {
      tagBg = cs.outlineVariant.withValues(alpha: 0.5);
      tagFg = cs.onSurfaceVariant;
      tagText = '已过期';
    } else if (days <= 15) {
      tagBg = cs.errorContainer;
      tagFg = cs.onErrorContainer;
      tagText = '剩 $days 天';
    } else {
      tagBg = cs.secondaryContainer;
      tagFg = cs.onSecondaryContainer;
      tagText = '剩 $days 天';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: InkWell(
        onLongPress: () {
          Clipboard.setData(ClipboardData(text: url));
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已复制活动链接')),
          );
        },
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${it['idx']}. ${it['name'] ?? ''}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: expired ? cs.onSurfaceVariant : cs.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: tagBg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      tagText,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: tagFg,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '结束：${it['end_time_str'] ?? ''}',
                      style:
                          TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                    ),
                  ),
                  InkWell(
                    onTap: () => openExternalUrl(context, url),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('打开链接',
                              style:
                                  TextStyle(fontSize: 12, color: cs.primary)),
                          Icon(Icons.open_in_new, size: 13, color: cs.primary),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 未来一年常规活动预估卡片：三栏对齐。
class ExpectedActivitiesCard extends StatelessWidget {
  final String title;
  final Map<String, dynamic> data;

  const ExpectedActivitiesCard(
      {super.key, required this.title, required this.data});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = _asList(data['items']);

    Widget rowWidget(String c1, String c2, String c3,
        {bool header = false, Color? color3}) {
      final st1 = TextStyle(
        fontSize: 12.5,
        fontWeight: header ? FontWeight.bold : FontWeight.normal,
        color: header ? cs.onSurfaceVariant : cs.onSurface,
      );
      final st3 = TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.bold,
        color: color3 ?? (header ? cs.onSurfaceVariant : cs.primary),
      );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Expanded(flex: 3, child: Text(c1, style: st1)),
            Expanded(flex: 4, child: Text(c2, style: st1)),
            Expanded(flex: 3, child: Text(c3, style: st3)),
          ],
        ),
      );
    }

    return _OverviewShell(
      title: title,
      badge: '${items.length} 个周期',
      child: Column(
        children: [
          rowWidget('活动周期', '预估开始时间', '倒计时', header: true),
          Divider(height: 4, color: cs.outlineVariant),
          for (final it in items)
            () {
              final m = _asMap(it);
              final d = (m['days'] as num?)?.toInt() ?? 0;
              return rowWidget(
                '${m['name'] ?? ''}',
                '${m['start_time'] ?? ''}',
                d >= 0 ? '$d 天后' : '已到期',
                color3: d >= 0 && d <= 15 ? cs.error : null,
              );
            }(),
        ],
      ),
    );
  }
}

/// 付费信息（BuyInfo）卡片：状态摘要 + 可折叠购买记录与购买说明。
class BuyInfoCard extends StatefulWidget {
  final String title;
  final Map<String, dynamic> data;

  const BuyInfoCard({super.key, required this.title, required this.data});

  @override
  State<BuyInfoCard> createState() => _BuyInfoCardState();
}

class _BuyInfoCardState extends State<BuyInfoCard> {
  bool _showAllRecords = false;
  bool _recordsOpen = true;
  bool _notesOpen = false;

  Widget _foldTile(
    String label,
    bool open,
    VoidCallback onTap,
    Widget child,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Icon(
                  open ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                  size: 20,
                  color: cs.primary,
                ),
                const SizedBox(width: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: cs.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (open) child,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final data = widget.data;
    final active = data['active'] == true;
    final totalMonths = data['totalMonths'] ?? 0;
    final gameQqs = _asList(data['gameQqs']);
    final recDef = _asList(data['recordsDefault']);
    final recAll = _asList(data['recordsAll']);
    final records = _showAllRecords ? recAll : recDef;
    final hasFoldedMiddle = recAll.length != recDef.length;

    return _OverviewShell(
      title: widget.title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: active ? cs.secondaryContainer : cs.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  active ? '付费生效中' : '未生效 / 已过期',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color:
                        active ? cs.onSecondaryContainer : cs.onErrorContainer,
                  ),
                ),
              ),
              Text(
                '累计 $totalMonths 个月',
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
              Text(
                '${data['remainText'] ?? ''}',
                style: TextStyle(
                  fontSize: 12,
                  color: active ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '主QQ：${data['qq'] ?? ''}    到期时间：${data['expireAt'] ?? ''}',
            style: const TextStyle(fontSize: 12.5),
          ),
          if (gameQqs.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('附属QQ',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                for (final q in gameQqs)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('$q', style: const TextStyle(fontSize: 11.5)),
                  ),
              ],
            ),
          ],
          const Divider(height: 16),
          if (data['hasRecords'] == true) ...[
            _foldTile(
              '购买记录（共 ${recAll.length} 条）',
              _recordsOpen,
              () => setState(() => _recordsOpen = !_recordsOpen),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final r in records) _buildRecordRow(context, _asMap(r)),
                  if (hasFoldedMiddle)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 30),
                        ),
                        onPressed: () =>
                            setState(() => _showAllRecords = !_showAllRecords),
                        child: Text(
                          _showAllRecords
                              ? '收起部分记录'
                              : '显示全部 ${recAll.length} 条购买记录',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          _foldTile(
            '购买说明与提示',
            _notesOpen,
            () => setState(() => _notesOpen = !_notesOpen),
            Padding(
              padding: const EdgeInsets.only(bottom: 6, left: 20),
              child: Text(
                '${data['notes'] ?? ''}',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecordRow(BuildContext context, Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    if (r.containsKey('placeholder')) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 20),
        child: Text(
          '${r['placeholder'] ?? ''}',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              '${r['buyAt'] ?? ''}'.split(' ').first,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              '${r['reason'] ?? ''}',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Text(
            '${r['month'] ?? ''} 月',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}

/// 运行结果卡片：总体状态摘要 + 各账号成功/失败与失败活动明细。
class RunResultCard extends StatelessWidget {
  final String title;
  final Map<String, dynamic> data;

  const RunResultCard({super.key, required this.title, required this.data});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final okTop = data['ok'] == true;
    final stopped = data['stopped'] == true;
    final accounts = _asList(data['accounts']).map(_asMap).toList();
    final total = (data['account_count'] as num?)?.toInt() ?? accounts.length;
    final okCount = (data['ok_accounts'] as num?)?.toInt() ??
        accounts.where((a) => a['ok'] == true).length;
    final failedCount = total - okCount < 0 ? 0 : total - okCount;

    final String statusLabel;
    final Color statusColor;
    if (!okTop) {
      statusLabel = '异常';
      statusColor = cs.error;
    } else if (failedCount > 0) {
      statusLabel = '部分失败';
      statusColor = cs.error;
    } else if (stopped) {
      statusLabel = '已手动停止';
      statusColor = Colors.orange.shade700;
    } else {
      statusLabel = '全部成功';
      statusColor = Colors.green.shade700;
    }

    return _OverviewShell(
      title: title,
      badge: statusLabel,
      badgeColor: statusColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _statChip(context, '账号', '$total', cs.onSurfaceVariant),
              _statChip(
                  context,
                  '成功',
                  '$okCount',
                  okCount > 0 ? Colors.green.shade700 : cs.onSurfaceVariant),
              if (failedCount > 0)
                _statChip(context, '失败', '$failedCount', cs.error),
              if (stopped)
                _statChip(context, '状态', '已停止', Colors.orange.shade700),
            ],
          ),
          if (accounts.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('无账号运行记录',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ),
          for (final acc in accounts) _buildAccountRow(context, acc),
        ],
      ),
    );
  }

  Widget _statChip(
      BuildContext context, String label, String value, Color color) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label ',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          Text(value,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.bold, color: color)),
        ],
      ),
    );
  }

  Widget _buildAccountRow(BuildContext context, Map<String, dynamic> acc) {
    final cs = Theme.of(context).colorScheme;
    final ok = acc['ok'] == true;
    final stopped = acc['stopped'] == true;
    final activities = _asList(acc['activities']).map(_asMap).toList();
    final failedActivities =
        activities.where((a) => a['ok'] != true).toList();
    final accountError = '${acc['error'] ?? ''}'.trim();
    final okActs = activities.length - failedActivities.length;

    final Color color;
    final String label;
    if (!ok) {
      color = cs.error;
      label = '失败';
    } else if (stopped) {
      color = Colors.orange.shade700;
      label = '已停止';
    } else {
      color = Colors.green.shade700;
      label = '成功';
    }

    final parts = <String>[
      '活动 ${activities.length} 个',
      '成功 $okActs',
      if (failedActivities.isNotEmpty) '失败 ${failedActivities.length}',
      if (stopped) '已收到停止请求，剩余活动跳过',
    ];

    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(ok ? Icons.check_circle_outline : Icons.error_outline,
                  size: 16, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${acc['account'] ?? '未知账号'}',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.bold),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                      fontSize: 11, color: color, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              parts.join(' · '),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
          if (accountError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(accountError,
                  style: TextStyle(fontSize: 12, color: cs.error)),
            ),
          for (final act in failedActivities)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '• ${act['act'] ?? '未知活动'}：${act['error'] ?? '执行失败'}',
                style: TextStyle(fontSize: 12, color: cs.error),
              ),
            ),
        ],
      ),
    );
  }
}
