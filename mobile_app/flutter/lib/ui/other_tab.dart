import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../bridge/native_bridge.dart';
import '../bridge/python_runtime.dart';
import '../util/app_settings.dart';
import '../util/schedule_format.dart';
import 'config_backups_page.dart';
import 'config_widgets.dart';
import 'run_history_page.dart';

class OtherTab extends StatefulWidget {
  final PythonRuntime runtime;
  final JsonMap meta;

  const OtherTab({super.key, required this.runtime, required this.meta});

  @override
  State<OtherTab> createState() => _OtherTabState();
}

class _OtherTabState extends State<OtherTab> with WidgetsBindingObserver {
  bool _checkingUpdate = false;
  bool _updating = false;
  String _updateStatus = '';
  List<Map<String, dynamic>> _schedules = [];
  bool _exactGranted = true;
  bool _notifGranted = true;
  bool _ignoringBatteryOptimizations = true;
  bool _overlayGranted = true;
  bool _accessibilityEnabled = false;
  bool _scheduleLoaded = false;

  JsonMap get _links => asJsonMap(widget.meta['externalLinks']);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!Platform.isIOS) {
      _loadScheduleState();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissions();
    }
  }

  Future<void> _loadScheduleState() async {
    final schedules = await NativeBridge.getSchedules();
    final exactGranted = await NativeBridge.canScheduleExactAlarms();
    final notifGranted = await NativeBridge.hasNotificationPermission();
    final ignoringBattery = await NativeBridge.isIgnoringBatteryOptimizations();
    final overlayGranted = await NativeBridge.canDrawOverlays();
    final accessibilityEnabled = await NativeBridge.isAccessibilityServiceEnabled();
    if (!mounted) return;
    setState(() {
      _schedules = schedules;
      _exactGranted = exactGranted;
      _notifGranted = notifGranted;
      _ignoringBatteryOptimizations = ignoringBattery;
      _overlayGranted = overlayGranted;
      _accessibilityEnabled = accessibilityEnabled;
      _scheduleLoaded = true;
    });
  }

  Future<void> _refreshPermissions() async {
    final exactGranted = await NativeBridge.canScheduleExactAlarms();
    final notifGranted = await NativeBridge.hasNotificationPermission();
    final ignoringBattery = await NativeBridge.isIgnoringBatteryOptimizations();
    final overlayGranted = await NativeBridge.canDrawOverlays();
    final accessibilityEnabled = await NativeBridge.isAccessibilityServiceEnabled();
    if (!mounted) return;
    setState(() {
      _exactGranted = exactGranted;
      _notifGranted = notifGranted;
      _ignoringBatteryOptimizations = ignoringBattery;
      _overlayGranted = overlayGranted;
      _accessibilityEnabled = accessibilityEnabled;
    });
  }

  /// 权限卡片右侧：未开启显示授权按钮，已开启显示「可点击跳转设置」图标
  Widget _permissionTrailing(
      bool granted, String buttonLabel, Future<void> Function() onEnable) {
    if (granted) {
      return Icon(Icons.open_in_new,
          size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant);
    }
    return OutlinedButton(onPressed: onEnable, child: Text(buttonLabel));
  }

  Future<void> _saveSchedules(List<Map<String, dynamic>> schedules) async {
    final exactGranted = await NativeBridge.saveSchedules(schedules);
    if (!mounted) return;
    setState(() {
      _schedules = schedules;
      _exactGranted = exactGranted;
    });
    if (!exactGranted && mounted) {
      final go = await showConfirmDialog(
        context,
        title: '需要精确闹钟权限',
        text: '当前系统未授予「闹钟和提醒」权限，定时任务将退化为非精确调度，可能延迟触发。\n\n是否前往系统设置开启精确闹钟权限？',
        confirmText: '去设置',
      );
      if (go) {
        await NativeBridge.openExactAlarmSettings();
      }
    }
  }

  static String _weekdayLabel(int day) {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    if (day < 1 || day > 7) return '';
    return '周${names[day - 1]}';
  }

  String _formatSchedule(Map<String, dynamic> schedule) =>
      formatScheduleLabel(schedule);

  Future<void> _editSchedule([Map<String, dynamic>? existing]) async {
    var time = TimeOfDay(
      hour: (existing?['hour'] as num?)?.toInt() ?? 9,
      minute: (existing?['minute'] as num?)?.toInt() ?? 0,
    );
    var days = <int>{
      for (final raw in ((existing?['weekdays'] as List?) ?? const []))
        (raw as num).toInt(),
    };
    if (existing == null) {
      days = <int>{1, 2, 3, 4, 5, 6, 7};
    }
    String? errorText;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '添加定时运行' : '编辑定时运行'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(child: Text('运行时间')),
                    OutlinedButton(
                      onPressed: () async {
                        final picked = await showTimePicker(
                          context: ctx,
                          initialTime: time,
                          helpText: '选择运行时间',
                        );
                        if (picked != null) {
                          setDialogState(() => time = picked);
                        }
                      },
                      child: Text(
                          '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text('重复星期（至少选择一天）'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (var d = 1; d <= 7; d++)
                      FilterChip(
                        label: Text(_weekdayLabel(d)),
                        selected: days.contains(d),
                        onSelected: (selected) => setDialogState(() {
                          if (selected) {
                            days.add(d);
                          } else {
                            days.remove(d);
                          }
                        }),
                      ),
                  ],
                ),
                if (errorText != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(errorText!,
                        style: const TextStyle(color: Colors.redAccent)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消')),
            FilledButton(
              onPressed: () {
                if (days.isEmpty) {
                  setDialogState(() => errorText = '请至少选择一天');
                  return;
                }
                final sortedDays = days.toList()..sort();
                Navigator.of(ctx).pop(<String, dynamic>{
                  'id': existing?['id'] ??
                      DateTime.now().microsecondsSinceEpoch.toString(),
                  'hour': time.hour,
                  'minute': time.minute,
                  'weekdays': sortedDays,
                  'enabled': existing?['enabled'] ?? true,
                });
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    await NativeBridge.requestNotificationPermission();
    final list = _schedules.map((e) => Map<String, dynamic>.from(e)).toList();
    final index = list.indexWhere((e) => '${e['id']}' == '${result['id']}');
    if (index >= 0) {
      list[index] = result;
    } else {
      list.add(result);
    }
    await _saveSchedules(list);
    await _refreshPermissions();
  }

  Future<void> _deleteSchedule(Map<String, dynamic> schedule) async {
    final confirmed = await showConfirmDialog(
      context,
      title: '删除定时',
      text: '确定删除定时「${_formatSchedule(schedule)}」吗？',
      confirmText: '删除',
    );
    if (!confirmed || !mounted) return;
    final list = _schedules
        .where((e) => '${e['id']}' != '${schedule['id']}')
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    await _saveSchedules(list);
  }

  Future<void> _toggleSchedule(
      Map<String, dynamic> schedule, bool enabled) async {
    final list = _schedules.map((e) => Map<String, dynamic>.from(e)).toList();
    for (final item in list) {
      if ('${item['id']}' == '${schedule['id']}') {
        item['enabled'] = enabled;
      }
    }
    await _saveSchedules(list);
  }

  Future<void> _openNotices() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _NoticeDialog(runtime: widget.runtime),
    );
  }

  Future<void> _checkUpdate() async {
    if (_checkingUpdate || _updating) return;
    setState(() => _checkingUpdate = true);
    try {
      final res = asJsonMap(await widget.runtime.call('update.check'));
      if (!mounted) return;
      final current = '${res['current_version'] ?? ''}';
      final latest = '${res['latest_version'] ?? ''}';
      final needUpdate = res['need_update'] == true;
      final message = '${res['update_message'] ?? ''}';
      final link = '${res['netdisk_link'] ?? ''}';
      final passcode = '${res['netdisk_passcode'] ?? ''}';
      final hasDlc = res['has_dlc'] == true;
      if (!needUpdate) {
        await showMessageDialog(context, '无需更新', '当前已经是最新版本~（v$current）');
        return;
      }
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('发现新版本 v$latest'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: SingleChildScrollView(
              child: SelectableText(
                '当前版本为 v$current，最新版本为 v$latest。\n\n$message',
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop('cancel'),
                child: const Text('暂不更新')),
            TextButton(
                onPressed: () => Navigator.of(ctx).pop('manual'),
                child: const Text('前往下载页面')),
            if (hasDlc && !Platform.isIOS)
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop('auto'),
                child: const Text('下载并安装新版本'),
              ),
          ],
        ),
      );
      if (!mounted) return;
      if (action == 'manual') {
        if (link.isNotEmpty) {
          await openExternalUrl(context, link);
        }
        if (passcode.isNotEmpty && mounted) {
          await showMessageDialog(context, '蓝奏云网盘提取码', passcode);
        }
      } else if (action == 'auto') {
        await _downloadAndInstall(latest);
      }
    } catch (e) {
      if (mounted) {
        await showMessageDialog(context, '检查更新失败', '$e');
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _downloadAndInstall(String latestVersion) async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _updateStatus = '正在下载 v$latestVersion ...';
    });
    try {
      final tempDir = await getTemporaryDirectory();
      final apkDir = Directory('${tempDir.path}/apk_update');
      if (!await apkDir.exists()) {
        await apkDir.create(recursive: true);
      }
      final res = asJsonMap(await widget.runtime.call('update.downloadApk', {
        'latestVersion': latestVersion,
        'downloadDir': apkDir.path,
      }));
      final filepath = '${res['filepath'] ?? ''}';
      if (filepath.isEmpty) {
        throw Exception('下载未返回有效文件');
      }
      if (mounted) {
        setState(() => _updateStatus = '下载完成，正在拉起系统安装器...');
      }
      final ok = await NativeBridge.installApk(filepath);
      if (mounted) {
        if (ok) {
          await showMessageDialog(context, '提示', '已下载完成并拉起系统安装器，请按系统提示完成安装。');
        } else {
          await showMessageDialog(
            context,
            '下载完成',
            '新版本已下载到：\n$filepath\n\n未能自动拉起系统安装器：如未授权「安装未知应用」，请在系统设置中授权后重试，或前往下载页面手动更新。',
          );
        }
      }
    } catch (e) {
      if (mounted) {
        await showMessageDialog(context, '更新失败', '$e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _updateStatus = '';
        });
      }
    }
  }

  Widget _buildScheduleCard() {
    final sorted = List<Map<String, dynamic>>.from(_schedules)
      ..sort((a, b) {
        final ah = (a['hour'] as num?)?.toInt() ?? 0;
        final bh = (b['hour'] as num?)?.toInt() ?? 0;
        if (ah != bh) return ah.compareTo(bh);
        return ((a['minute'] as num?)?.toInt() ?? 0)
            .compareTo((b['minute'] as num?)?.toInt() ?? 0);
      });
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 8, 6, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: const Icon(Icons.history),
              title: const Text('运行记录', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '查看最近 30 次运行的结果与当时日志（含定时/手动触发记录）',
                style: TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const RunHistoryPage(),
                ),
              ),
            ),
            const Divider(height: 8),
            const InfoNote(
                '运行小助手时会自动启用前台服务保持后台运行；通知栏可查看状态并点击「停止」。定时到点会自动启动应用并运行（需保持精确闹钟权限与「显示在其他应用上层」权限）。\n\n小米/Redmi 等机型还需允许自启动、将省电策略设为「无限制」，否则锁屏或切后台后系统可能冻结应用，导致定时延迟或无法自动运行。'),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Icon(
                _exactGranted ? Icons.alarm_on : Icons.alarm_off,
                color: _exactGranted ? Colors.green : Colors.orange,
              ),
              title: Text(_exactGranted ? '精确闹钟权限已开启' : '精确闹钟权限未开启',
                  style: const TextStyle(fontSize: 14)),
              subtitle: Text(
                _exactGranted ? '定时任务将由系统精确触发' : '未授权时定时可能延迟，请开启「闹钟和提醒」权限',
                style: const TextStyle(fontSize: 12),
              ),
              trailing: _permissionTrailing(
                _exactGranted,
                '去开启',
                () async {
                  await NativeBridge.openExactAlarmSettings();
                  await _refreshPermissions();
                },
              ),
              onTap: () async {
                await NativeBridge.openExactAlarmSettings();
                await _refreshPermissions();
              },
            ),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Icon(
                _notifGranted
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_off_outlined,
                color: _notifGranted ? Colors.green : Colors.orange,
              ),
              title: Text(_notifGranted ? '通知权限已开启' : '通知权限未开启',
                  style: const TextStyle(fontSize: 14)),
              subtitle: Text(
                _notifGranted ? '运行时常驻通知可用' : '未开启时无法在通知栏查看运行状态与停止按钮',
                style: const TextStyle(fontSize: 12),
              ),
              trailing: _permissionTrailing(
                _notifGranted,
                '去开启',
                () async {
                  await NativeBridge.requestNotificationPermission();
                  await _refreshPermissions();
                },
              ),
              onTap: _notifGranted
                  ? NativeBridge.openNotificationSettings
                  : () async {
                      await NativeBridge.requestNotificationPermission();
                      await _refreshPermissions();
                    },
            ),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Icon(
                _ignoringBatteryOptimizations
                    ? Icons.battery_full
                    : Icons.battery_alert_outlined,
                color: _ignoringBatteryOptimizations
                    ? Colors.green
                    : Colors.orange,
              ),
              title: Text(
                _ignoringBatteryOptimizations ? '已忽略电池优化' : '未忽略电池优化',
                style: const TextStyle(fontSize: 14),
              ),
              subtitle: Text(
                _ignoringBatteryOptimizations
                    ? '系统不会因省电策略限制后台定时运行'
                    : '锁屏/切后台后可能被系统冻结，导致定时不触发',
                style: const TextStyle(fontSize: 12),
              ),
              trailing: _permissionTrailing(
                _ignoringBatteryOptimizations,
                '去忽略',
                () async {
                  await NativeBridge.requestIgnoreBatteryOptimizations();
                  await _refreshPermissions();
                },
              ),
              onTap: _ignoringBatteryOptimizations
                  ? NativeBridge.openBatteryOptimizationSettings
                  : () async {
                      await NativeBridge.requestIgnoreBatteryOptimizations();
                      await _refreshPermissions();
                    },
            ),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Icon(
                _overlayGranted
                    ? Icons.picture_in_picture_alt
                    : Icons.picture_in_picture_alt_outlined,
                color: _overlayGranted ? Colors.green : Colors.orange,
              ),
              title: Text(
                _overlayGranted ? '已允许显示在其他应用上层' : '未允许显示在其他应用上层',
                style: const TextStyle(fontSize: 14),
              ),
              subtitle: Text(
                _overlayGranted
                    ? '定时到点时可从后台拉起主界面自动运行'
                    : '未授权时系统会拦截后台拉起界面，导致定时无法自动运行（对应「后台弹出界面」权限）',
                style: const TextStyle(fontSize: 12),
              ),
              trailing: _permissionTrailing(
                _overlayGranted,
                '去开启',
                () async {
                  await NativeBridge.openOverlaySettings();
                  await _refreshPermissions();
                },
              ),
              onTap: () async {
                await NativeBridge.openOverlaySettings();
                await _refreshPermissions();
              },
            ),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Icon(
                _accessibilityEnabled
                    ? Icons.touch_app
                    : Icons.touch_app_outlined,
                color: _accessibilityEnabled ? Colors.green : Colors.orange,
              ),
              title: Text(
                  _accessibilityEnabled
                      ? 'QQ 授权页自动点击已开启'
                      : 'QQ 授权页自动点击未开启',
                  style: const TextStyle(fontSize: 14)),
              subtitle: Text(
                _accessibilityEnabled
                    ? '一键登录的「同意」按钮将自动点击（仅登录发起后约 45 秒内生效，其余时间不监听任何界面）'
                    : '开启无障碍服务后，一键授权会自动点「同意」实现全自动登录；服务只监听手机 QQ，不读取其他界面内容',
                style: const TextStyle(fontSize: 12),
              ),
              trailing: _permissionTrailing(
                _accessibilityEnabled,
                '去开启',
                () async {
                  await NativeBridge.openAccessibilitySettings();
                  await _refreshPermissions();
                },
              ),
              onTap: () async {
                await NativeBridge.openAccessibilitySettings();
                await _refreshPermissions();
              },
            ),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Icon(Icons.settings_applications_outlined,
                  color: Theme.of(context).colorScheme.primary),
              title: const Text('后台运行权限设置', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '小米/Redmi 等机型请在应用信息中开启自启动、将省电策略设为无限制，并在权限管理→其他权限中允许后台弹出界面',
                style: TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await NativeBridge.openBackgroundSettings();
              },
            ),
            const Divider(),
            if (!_scheduleLoaded)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (sorted.isEmpty)
              const InfoNote('暂无定时任务，点击下方按钮添加')
            else
              ...sorted.map((schedule) {
                final enabled = schedule['enabled'] != false;
                return ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                  leading: const Icon(Icons.schedule),
                  title: Text(_formatSchedule(schedule)),
                  subtitle: Text(enabled ? '到点自动运行小助手' : '已暂停'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(
                        value: enabled,
                        onChanged: (v) => _toggleSchedule(schedule, v),
                      ),
                      IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _deleteSchedule(schedule),
                      ),
                    ],
                  ),
                  onTap: () => _editSchedule(schedule),
                );
              }),
            Padding(
              padding: const EdgeInsets.all(6),
              child: FilledButton.icon(
                onPressed: () => _editSchedule(),
                icon: const Icon(Icons.add_alarm),
                label: const Text('添加定时'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _linkTile(
      {required IconData icon,
      required String title,
      required String url,
      String? subtitle}) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => openExternalUrl(context, url),
    );
  }

  @override
  Widget build(BuildContext context) {
    final links = _links;
    return ListView(
      padding: const EdgeInsets.only(top: 6, bottom: 24),
      children: [
        ValueListenableBuilder<ThemeMode>(
          valueListenable: AppSettings.themeMode,
          builder: (context, mode, _) => Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
            child: Row(
              children: [
                Icon(Icons.brightness_6_outlined,
                    size: 20,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('外观',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14)),
                      Text('仅本机生效',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ],
                  ),
                ),
                _ThemeModeSelector(
                  value: mode,
                  onChanged: (m) => AppSettings.setThemeMode(m),
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Text('公告与社区',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        ),
        ListTile(
          leading: const Icon(Icons.campaign_outlined),
          title: const Text('查看公告'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _openNotices,
        ),
        _linkTile(
          icon: Icons.groups_outlined,
          title: '加群反馈问题/交流',
          url: '${links['joinGroup'] ?? ''}',
        ),
        _linkTile(
          icon: Icons.send_outlined,
          title: '加入Telegram群',
          url: '${links['telegram'] ?? ''}',
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: Text('帮助与教程',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        ),
        _linkTile(
          icon: Icons.menu_book_outlined,
          title: '查看付费指引',
          url: '${links['payGuide'] ?? ''}',
        ),
        _linkTile(
          icon: Icons.article_outlined,
          title: '查看使用教程（文字版）',
          url: '${links['usageGuide'] ?? ''}',
        ),
        _linkTile(
          icon: Icons.ondemand_video_outlined,
          title: '查看使用教程（视频版）',
          url: '${links['usageVideo'] ?? ''}',
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: Text('配置与数据',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        ),
        ListTile(
          leading: const Icon(Icons.backup_outlined),
          title: const Text('配置备份管理'),
          subtitle: const Text('查看保存配置前自动生成的备份，支持立即备份与恢复任意备份'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
                builder: (_) => ConfigBackupsPage(runtime: widget.runtime)),
          ),
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: Text('后台运行与定时',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        ),
        if (Platform.isIOS)
          const InfoNote(
              'iOS 受系统后台限制，暂不支持后台常驻与定时自动运行，请保持 App 在前台运行（息屏或切后台后任务可能被系统暂停）。')
        else
          _buildScheduleCard(),
        const Divider(),
        const Padding(
          padding: EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: Text('更新',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        ),
        ListTile(
          leading: const Icon(Icons.system_update_outlined),
          title: const Text('检查更新'),
          subtitle: Text(
            Platform.isIOS
                ? '检查最新版本并前往下载页面手动更新'
                : '已购自动更新DLC时可直接在 App 内下载并安装新版本；未购买时引导前往下载页面',
          ),
          trailing: _checkingUpdate
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.chevron_right),
          onTap: _checkingUpdate || _updating ? null : _checkUpdate,
        ),
        if (_updating) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14),
            child: LinearProgressIndicator(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
            child: Text(
              _updateStatus,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }
}

class _NoticeDialog extends StatefulWidget {
  final PythonRuntime runtime;

  const _NoticeDialog({required this.runtime});

  @override
  State<_NoticeDialog> createState() => _NoticeDialogState();
}

class _NoticeDialogState extends State<_NoticeDialog> {
  final _filterCtrl = TextEditingController();
  bool _loading = true;
  String _error = '';
  List<JsonMap> _allNotices = [];
  List<JsonMap> _filtered = [];
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final res = asJsonMap(await widget.runtime.call('notice.list'));
      final notices =
          ((res['notices'] as List?) ?? const []).map(asJsonMap).toList();
      if (!mounted) return;
      setState(() {
        _allNotices = notices;
        _filtered = List<JsonMap>.from(notices);
        _selectedIndex = 0;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _applyFilter(String keyword) {
    setState(() {
      if (keyword.isEmpty) {
        _filtered = List<JsonMap>.from(_allNotices);
      } else {
        _filtered = _allNotices
            .where((n) =>
                '${n['title'] ?? ''}'.contains(keyword) ||
                '${n['message'] ?? ''}'.contains(keyword))
            .toList();
      }
      _selectedIndex = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    Widget body;
    if (_loading) {
      body = const SizedBox(
          height: 180, child: Center(child: CircularProgressIndicator()));
    } else if (_error.isNotEmpty) {
      body =
          SizedBox(height: 180, child: Center(child: Text('加载公告失败: $_error')));
    } else {
      final hasNotices = _filtered.isNotEmpty;
      final current = hasNotices
          ? _filtered[_selectedIndex.clamp(0, _filtered.length - 1)]
          : null;
      var message =
          current == null ? '没有找到包含指定关键词的公告' : '${current['message'] ?? ''}';
      final openUrl = current == null ? '' : '${current['open_url'] ?? ''}';
      if (openUrl.isNotEmpty && !message.contains(openUrl)) {
        message = '$message\n$openUrl';
      }
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _filterCtrl,
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              hintText: '在此输入关键词，即可过滤出标题或内容中包含该关键词的公告',
            ),
            onChanged: _applyFilter,
          ),
          const SizedBox(height: 8),
          if (hasNotices)
            ConfigDropdownField<String>(
              label: '选择公告',
              value: '$_selectedIndex',
              items: [
                for (var i = 0; i < _filtered.length; i++)
                  DropdownMenuItem(
                    value: '$i',
                    child: Text('${_filtered[i]['title'] ?? ''}',
                        overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) =>
                  setState(() => _selectedIndex = int.tryParse(v ?? '0') ?? 0),
            ),
          Row(
            children: [
              IconButton(
                onPressed: _filtered.isEmpty
                    ? null
                    : () => setState(() {
                          _selectedIndex =
                              (_selectedIndex - 1 + _filtered.length) %
                                  _filtered.length;
                        }),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  current == null
                      ? (hasNotices ? '' : '[0/0]')
                      : '[${_selectedIndex + 1}/${_filtered.length}] ${current['title'] ?? ''}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                onPressed: _filtered.isEmpty
                    ? null
                    : () => setState(() {
                          _selectedIndex =
                              (_selectedIndex + 1) % _filtered.length;
                        }),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          if (current != null)
            Text(
              '${current['send_at'] ?? ''}',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          const SizedBox(height: 6),
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).dividerColor),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SingleChildScrollView(child: SelectableText(message)),
            ),
          ),
          if (openUrl.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => openExternalUrl(context, openUrl),
                child: const Text('打开链接'),
              ),
            ),
        ],
      );
    }

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: SizedBox(
        width: double.infinity,
        height: screenHeight * 0.72,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('历史公告',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 17)),
                  ),
                  IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close)),
                ],
              ),
              const SizedBox(height: 4),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}

/// 外观三档分段胶囊：跟随系统 / 浅色 / 深色（横向连体椭圆，选中项填充主题色）。
class _ThemeModeSelector extends StatelessWidget {
  final ThemeMode value;
  final ValueChanged<ThemeMode> onChanged;

  const _ThemeModeSelector({required this.value, required this.onChanged});

  static const List<(ThemeMode, String)> _options = [
    (ThemeMode.system, '跟随系统'),
    (ThemeMode.light, '浅色'),
    (ThemeMode.dark, '深色'),
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant),
        color: cs.secondaryContainer.withValues(alpha: 0.35),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (mode, label) in _options)
            Material(
              color: value == mode ? cs.primary : Colors.transparent,
              child: InkWell(
                onTap: () => onChanged(mode),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          value == mode ? FontWeight.bold : FontWeight.normal,
                      color: value == mode ? cs.onPrimary : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
