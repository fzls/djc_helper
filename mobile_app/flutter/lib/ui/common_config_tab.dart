import 'package:flutter/material.dart';

import '../bridge/native_bridge.dart';
import '../util/app_settings.dart';
import 'config_widgets.dart';

class CommonConfigTab extends StatelessWidget {
  final JsonMap raw;
  final VoidCallback onChanged;

  /// 按路径判断是否有未保存修改（如 `common.http_timeout`，支持子树匹配）
  final bool Function(String path) isDirty;

  const CommonConfigTab(
      {super.key,
      required this.raw,
      required this.onChanged,
      this.isDirty = _neverDirty});

  static bool _neverDirty(String path) => false;

  bool _isDirtyAny(Iterable<String> paths) => paths.any(isDirty);

  static String _listToStr(dynamic value) {
    if (value is List) return value.map((e) => '$e').join(',');
    return '${value ?? ''}';
  }

  static List<String> _strToList(String text) {
    final trimmed = text.trim().replaceAll(RegExp(r'^[,\s]+|[,\s]+$'), '');
    if (trimmed.isEmpty) return <String>[];
    return trimmed.split(',').map((e) => e.trim()).toList();
  }

  @override
  Widget build(BuildContext context) {
    final common = ensureMap(raw, 'common');

    return StickyScrollView(
      children: [
        _buildLoginSection(context, common),
        StickySectionCard(
dirty: _isDirtyAny(['common.try_auto_bind_new_activity', 'common.force_sync_bind_with_djc']),
          title: '角色绑定与同步',
          child: Column(
            children: [
              ConfigSwitchTile(
dirty: isDirty('common.try_auto_bind_new_activity'),
                label: '尝试自动绑定新活动',
                value: common['try_auto_bind_new_activity'] == true,
                onChanged: (v) {
                  common['try_auto_bind_new_activity'] = v;
                  onChanged();
                },
              ),
              ConfigSwitchTile(
dirty: isDirty('common.force_sync_bind_with_djc'),
                label: '是否强制与道聚城的绑定角色同步',
                value: common['force_sync_bind_with_djc'] == true,
                onChanged: (v) {
                  common['force_sync_bind_with_djc'] = v;
                  onChanged();
                },
              ),
            ],
          ),
        ),
        StickySectionCard(
dirty: _isDirtyAny(['common.auto_send_card_target_qqs', 'common.enable_send_card_by_request', 'common.cost_all_cards_and_do_lottery_on_last_day']),
          title: '集卡',
          child: Column(
            children: [
              ConfigTextField(
dirty: isDirty('common.auto_send_card_target_qqs'),
                label: '自动赠送卡片的目标QQ数组',
                value: _listToStr(common['auto_send_card_target_qqs']),
                helper: '这些QQ将接收来自其他QQ赠送的卡片，使用英文逗号分开，示例：123, 456, 789',
                onChanged: (v) =>
                    common['auto_send_card_target_qqs'] = _strToList(v),
              ),
              ConfigSwitchTile(
dirty: isDirty('common.enable_send_card_by_request'),
                label: '集卡赠送次数耗尽后，是否尝试通过索取的方式来赠送卡片',
                value: common['enable_send_card_by_request'] == true,
                onChanged: (v) {
                  common['enable_send_card_by_request'] = v;
                  onChanged();
                },
              ),
              ConfigSwitchTile(
dirty: isDirty('common.cost_all_cards_and_do_lottery_on_last_day'),
                label: '是否在活动最后一天消耗所有卡牌来抽奖（若还有卡）',
                value:
                    common['cost_all_cards_and_do_lottery_on_last_day'] == true,
                onChanged: (v) {
                  common['cost_all_cards_and_do_lottery_on_last_day'] = v;
                  onChanged();
                },
              ),
            ],
          ),
        ),
        StickySectionCard(
dirty: _isDirtyAny(['common.xinyue_send_card_target_qq', 'common.xinyue_fixed_team_default_team_count', 'common.fixed_teams']),
          title: '心悦相关',
          child: Column(
            children: [
              ConfigTextField(
dirty: isDirty('common.xinyue_send_card_target_qq'),
                label: '心悦集卡赠送卡片目标QQ',
                value: '${common['xinyue_send_card_target_qq'] ?? ''}',
                helper: '这个QQ将接收来自其他QQ赠送的卡片',
                digitsOnly: true,
                onChanged: (v) => common['xinyue_send_card_target_qq'] = v,
              ),
              ConfigNumberRow(
dirty: isDirty('common.xinyue_fixed_team_default_team_count'),
                label: '心悦战场固定队默认配置数目\n（修改后下次启动会尝试扩张到设定的数目）',
                value:
                    (common['xinyue_fixed_team_default_team_count'] as num?) ??
                        5,
                min: 1,
                onChanged: (v) =>
                    common['xinyue_fixed_team_default_team_count'] = v.toInt(),
              ),
              ..._buildFixedTeams(common),
            ],
          ),
        ),
        StickySectionCard(
dirty: _isDirtyAny(['common.check_update_on_start', 'common.check_update_on_end', 'common.auto_update_on_start']),
          title: '更新',
          child: Column(
            children: [
              ConfigSwitchTile(
dirty: isDirty('common.check_update_on_start'),
                label: '启动时检查更新',
                value: common['check_update_on_start'] == true,
                onChanged: (v) {
                  common['check_update_on_start'] = v;
                  onChanged();
                },
              ),
              ConfigSwitchTile(
dirty: isDirty('common.check_update_on_end'),
                label: '结束前检查更新',
                value: common['check_update_on_end'] == true,
                onChanged: (v) {
                  common['check_update_on_end'] = v;
                  onChanged();
                },
              ),
              ConfigSwitchTile(
dirty: isDirty('common.auto_update_on_start'),
                label: '自动更新（需要购买DLC才可生效）',
                value: common['auto_update_on_start'] == true,
                onChanged: (v) {
                  common['auto_update_on_start'] = v;
                  onChanged();
                },
              ),
            ],
          ),
        ),
        StickySectionCard(
dirty: _isDirtyAny(['common.try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once', 'common.notify_pay_expired_in_days', 'common.enable_alipay_redpacket_v3', 'common.http_timeout', 'common.log_level', 'common.max_logs_size', 'common.keep_logs_size', 'common.disable_clear_login_status_when_duplicate_login', 'common.retry']),
          title: '其他',
          child: Column(
            children: [
              ConfigSwitchTile(
dirty: isDirty('common.try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once'),
                label: '全部账号运行完毕后再次领取编年史任务奖励',
                subtitle: '当本地两个号设置为搭档时可以领取到对方的经验，无需再运行一次',
                value: common[
                        'try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once'] ==
                    true,
                onChanged: (v) {
                  common['try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once'] =
                      v;
                  onChanged();
                },
              ),
              ConfigNumberRow(
dirty: isDirty('common.notify_pay_expired_in_days'),
                label: '提前多少天提示付费过期',
                value: (common['notify_pay_expired_in_days'] as num?) ?? 7,
                min: 0,
                onChanged: (v) =>
                    common['notify_pay_expired_in_days'] = v.toInt(),
              ),
              ConfigSwitchTile(
dirty: isDirty('common.enable_alipay_redpacket_v3'),
                label: '是否弹出支付宝红包活动图片',
                subtitle:
                    '开启且云端开关启用时，每周第一次运行会弹出一次支付宝红包活动提示；也可以随时在「付费相关」页查看红包二维码',
                value: common['enable_alipay_redpacket_v3'] != false,
                onChanged: (v) {
                  common['enable_alipay_redpacket_v3'] = v;
                  onChanged();
                },
              ),
              ConfigNumberRow(
dirty: isDirty('common.http_timeout'),
                label: 'HTTP超时（秒）',
                value: (common['http_timeout'] as num?) ?? 10,
                min: 1,
                onChanged: (v) => common['http_timeout'] = v.toInt(),
              ),
              ConfigDropdownField<String>(
dirty: isDirty('common.log_level'),
                label: '日志级别',
                value: '${common['log_level'] ?? 'info'}',
                items: const ['debug', 'info', 'warning', 'error', 'critical']
                    .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                    .toList(),
                onChanged: (v) => common['log_level'] = v ?? 'info',
              ),
              ConfigNumberRow(
dirty: isDirty('common.max_logs_size'),
                label: '日志目录最大允许大小（MiB）',
                value: (common['max_logs_size'] as num?) ?? 1024,
                min: 1,
                onChanged: (v) => common['max_logs_size'] = v.toInt(),
              ),
              ConfigNumberRow(
dirty: isDirty('common.keep_logs_size'),
                label: '日志目录保留大小（MiB）',
                value: (common['keep_logs_size'] as num?) ?? 512,
                min: 0,
                onChanged: (v) => common['keep_logs_size'] = v.toInt(),
              ),
              ConfigSwitchTile(
dirty: isDirty('common.disable_clear_login_status_when_duplicate_login'),
                label: '禁用在检测到重复登录时清除全部账号登录状态',
                subtitle: '默认关闭：检测到多个账号登录了同一个 QQ 时会清空全部登录缓存并中止运行；开启后仅提示并继续',
                value:
                    common['disable_clear_login_status_when_duplicate_login'] ==
                        true,
                onChanged: (v) {
                  common['disable_clear_login_status_when_duplicate_login'] = v;
                  onChanged();
                },
              ),
              const Divider(),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('重试配置',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                ),
              ),
              ..._buildRetry(common),
            ],
          ),
        ),
        StickySectionCard(
dirty: _isDirtyAny(['common.enable_multiprocessing', 'common.enable_super_fast_mode', 'common.multiprocessing_pool_size']),
          title: '并发',
          child: Column(
            children: [
              ConfigSwitchTile(
dirty: isDirty('common.enable_multiprocessing'),
                label: '是否启用多账号并发（多进程）',
                value: common['enable_multiprocessing'] == true,
                onChanged: (v) {
                  common['enable_multiprocessing'] = v;
                  onChanged();
                },
              ),
              ConfigSwitchTile(
dirty: isDirty('common.enable_super_fast_mode'),
                label: '是否启用活动级并行（超快速模式）',
                subtitle: '开启后所有账号的各个活动会在同一线程池内并行执行；仅启用多账号并发时，账号间并行但账号内活动串行',
                value: common['enable_super_fast_mode'] == true,
                onChanged: (v) {
                  common['enable_super_fast_mode'] = v;
                  onChanged();
                },
              ),
              ConfigNumberRow(
dirty: isDirty('common.multiprocessing_pool_size'),
                label:
                    '并发池大小\n0=CPU核数; -1=1/2; -2=1/4; -3=普通模式按账号数、超快速按4×核数; 正整数=固定值',
                value: (common['multiprocessing_pool_size'] as num?) ?? -1,
                min: -3,
                onChanged: (v) =>
                    common['multiprocessing_pool_size'] = v.toInt(),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            'PC 专属配置项（Chrome/无头登录、窗口大小、CMD/高DPI、单实例等）已在移动端隐藏，原值会继续保留在配置文件中。',
            style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _buildLoginSection(BuildContext context, JsonMap common) {
    // 本机一键登录开关只存 ui_settings.json（设备相关），不写入 config.toml，也不触发配置 dirty 状态
    return StickySectionCard(
      title: '登录',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: AppSettings.mobileOneKeyLogin,
            builder: (context, enabled, _) => ConfigSwitchTile(
              label: '手机 QQ 一键授权登录',
              subtitle:
                  '默认开启：仅影响【账密自动登录】账号，会先拉起手机 QQ 授权页（需在 QQ 页点「同意」，约 30 秒未操作自动回退账密并返回 App）；开启【其他功能 → 权限 → QQ 授权页自动点击】无障碍服务后可全自动点「同意」。若觉得麻烦可在此处关闭，关闭后账密自动登录全程自动填表无需人工。【一键登录】账号始终优先尝试一键授权。首次使用若跳浏览器未回跳，请点下方「回跳权限设置引导」做一次授权',
              value: enabled,
              onChanged: (v) async {
                await AppSettings.setMobileOneKeyLogin(v);
                if (v) {
                  final needGuide = await AppSettings.consumeOneKeyGuideOnce();
                  if (needGuide && context.mounted) {
                    await _showOneKeyGuideDialog(context);
                  }
                }
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _showOneKeyGuideDialog(context),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('回跳权限设置引导'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showOneKeyGuideDialog(BuildContext context) async {
    final sdk = await NativeBridge.getAndroidSdkInt();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('一键登录回跳设置指引'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '一键授权完成后，手机 QQ 会跳转到 https://ssl.ptlogin2.qq.com/jump。需要让系统把这个地址交回本 App，而不是交给浏览器。',
                  style: TextStyle(fontSize: 13, height: 1.4),
                ),
                const SizedBox(height: 10),
                if (sdk >= 31) ...[
                  const Text(
                    '【Android 12 及以上（当前设备适用）】\n点击下方「打开回跳设置页」直达系统设置，按下面 3 步勾选（只需设置一次）：\n1. 选择「在此应用内」\n2. 点「添加链接」→ 勾选 ssl.ptlogin2.qq.com\n3. 点「添加」\n\n（只放行这一个登录回调域名，其它网页仍然照常交给浏览器打开）',
                    style: TextStyle(fontSize: 13, height: 1.45),
                  ),
                ] else ...[
                  const Text(
                    '【Android 11 及以下（当前设备适用）】\n系统不支持单独放行域名，请在授权回跳时留意：若系统弹出「使用以下应用打开」选择框，请选择「DNF蚊子腿小助手」并点击「始终」，以后该回跳链接就会自动回到本 App。',
                    style: TextStyle(fontSize: 13, height: 1.45),
                  ),
                ],
                const SizedBox(height: 10),
                const Text(
                  '【小米 / 澎湃 OS 唤醒确认】\n首次拉起时若弹出「小助手 想要打开 QQ」或「QQ 想要打开 小助手」的系统确认框，请点击「始终允许」，之后运行便不再弹出。',
                  style: TextStyle(fontSize: 13, height: 1.45),
                ),
                const SizedBox(height: 8),
                Text(
                  '若未完成上述设置或授权超时，程序约 30 秒后会自动回退到账号密码登录，不会卡住活动流程。',
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('我知道了'),
            ),
            if (sdk >= 31)
              FilledButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  NativeBridge.openDefaultLinksSettings();
                },
                child: const Text('打开回跳设置页'),
              ),
          ],
        );
      },
    );
  }

  List<Widget> _buildFixedTeams(JsonMap common) {
    final teams = ensureList(common, 'fixed_teams');
    final widgets = <Widget>[];
    for (var i = 0; i < teams.length; i++) {
      final team = asJsonMap(teams[i]);
      widgets.add(const Divider());
      widgets.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '心悦战场固定队 - ${team['id'] ?? i + 1}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
          ),
        ),
      );
      widgets.add(
        ConfigSwitchTile(
          label: '启用',
          dirty: isDirty('common.fixed_teams.$i'),
          value: team['enable'] == true,
          onChanged: (v) {
            team['enable'] = v;
            onChanged();
          },
        ),
      );
      widgets.add(
        ConfigTextField(
          label: '队伍id（仅用于本地区分用）',
          dirty: isDirty('common.fixed_teams.$i'),
          value: '${team['id'] ?? ''}',
          onChanged: (v) => team['id'] = v,
        ),
      );
      widgets.add(
        ConfigTextField(
          label: '成员（必须是两个，使用英文逗号分隔）',
          dirty: isDirty('common.fixed_teams.$i'),
          value: _listToStr(team['members']),
          onChanged: (v) => team['members'] = _strToList(v),
        ),
      );
    }
    return widgets;
  }

  List<Widget> _buildRetry(JsonMap common) {
    final retry = ensureMap(common, 'retry');
    return [
      ConfigNumberRow(
        label: '请求间隔时间（秒）',
        dirty: isDirty('common.retry.request_wait_time'),
        value: (retry['request_wait_time'] as num?) ?? 2,
        min: 0,
        onChanged: (v) => retry['request_wait_time'] = v.toInt(),
      ),
      ConfigNumberRow(
        label: '最大重试次数',
        dirty: isDirty('common.retry.max_retry_count'),
        value: (retry['max_retry_count'] as num?) ?? 3,
        min: 0,
        onChanged: (v) => retry['max_retry_count'] = v.toInt(),
      ),
      ConfigNumberRow(
        label: '重试间隔时间（秒）',
        dirty: isDirty('common.retry.retry_wait_time'),
        value: (retry['retry_wait_time'] as num?) ?? 5,
        min: 0,
        onChanged: (v) => retry['retry_wait_time'] = v.toInt(),
      ),
    ];
  }
}
