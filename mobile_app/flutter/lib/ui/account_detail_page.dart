import 'dart:convert';

import 'package:flutter/material.dart';

import '../bridge/python_runtime.dart';
import 'config_widgets.dart';

class AccountDetailPage extends StatefulWidget {
  final PythonRuntime runtime;
  final JsonMap account;
  final JsonMap meta;
  final JsonMap switches;

  /// 打开时该账号的基线副本（尚未保存的修改会按与基线的差异标记在区块红点/顶部已修改标记上）
  final JsonMap? baselineAccount;
  final Future<bool> Function()? onSave;
  final Future<void> Function()? onDelete;

  const AccountDetailPage({
    super.key,
    required this.runtime,
    required this.account,
    required this.meta,
    required this.switches,
    this.baselineAccount,
    this.onSave,
    this.onDelete,
  });

  @override
  State<AccountDetailPage> createState() => _AccountDetailPageState();
}

class _AccountDetailPageState extends State<AccountDetailPage> {
  String _helperUrl = '';
  JsonMap? _baseline;

  JsonMap get _account => widget.account;

  @override
  void initState() {
    super.initState();
    final base = widget.baselineAccount;
    _baseline = base == null
        ? null
        : Map<String, dynamic>.from(jsonDecode(jsonEncode(base)) as Map);
  }

  Set<String> get _dirtyPaths {
    final base = _baseline;
    if (base == null) return const <String>{};
    return diffJsonPaths(_account, base);
  }

  bool _isDirty(String path) {
    for (final p in _dirtyPaths) {
      if (p == path || p.startsWith('$path.') || path.startsWith('$p.')) {
        return true;
      }
    }
    return false;
  }

  bool _isDirtyAny(Iterable<String> paths) => paths.any(_isDirty);
  List<dynamic> get _servers => (widget.meta['servers'] as List?) ?? const [];
  List<dynamic> get _mobileGames =>
      (widget.meta['mobileGames'] as List?) ?? const [];

  Future<List<dynamic>> _queryRoles(String serverId) async {
    final res = await widget.runtime.call('config.queryRoles', {
      'account': _account,
      'serverId': serverId,
    }) as Map<String, dynamic>;
    return (res['roles'] as List?) ?? [];
  }

  Future<void> _save() async {
    final onSave = widget.onSave;
    if (onSave == null) return;
    final ok = await onSave();
    if (ok && mounted) {
      // 保存成功后刷新当前页的基线，清除已修改标记（保留当前页面继续编辑）
      setState(() {
        _baseline = Map<String, dynamic>.from(
            jsonDecode(jsonEncode(_account)) as Map);
      });
    }
  }

  Future<void> _confirmDelete() async {
    final name = '${_account['name'] ?? ''}';
    final confirmed = await showConfirmDialog(
      context,
      title: '删除账号',
      text: '确定要删除账号「$name」吗？\n删除后记得保存配置。',
      confirmText: '删除',
    );
    if (!confirmed || !mounted) return;
    final onDelete = widget.onDelete;
    Navigator.of(context).pop();
    if (onDelete != null) {
      await onDelete();
    }
  }

  @override
  Widget build(BuildContext context) {
    final loginMode = '${_account['login_mode'] ?? 'qr_login'}';
    final effectiveLoginMode = loginMode == 'by_hand' ? 'qr_login' : loginMode;
    final ai = ensureMap(_account, 'account_info');

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
                child: Text('账号：${_account['name'] ?? ''}',
                    overflow: TextOverflow.ellipsis)),
            if (_dirtyPaths.isNotEmpty) ...[
              const SizedBox(width: 8),
              Icon(Icons.circle,
                  size: 9, color: Theme.of(context).colorScheme.error),
              const SizedBox(width: 4),
              Text('已修改',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.normal,
                      color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
        actions: [
          if (widget.onSave != null)
            TextButton(
              onPressed: _save,
              child: const Text('保存'),
            ),
        ],
      ),
      body: StickyScrollView(
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        children: [
          _buildBasicSection(ai, effectiveLoginMode),
          _buildBindRoleSection(),
          _buildDjcSection(),
          _buildDjcExchangeSection(),
          _buildXinyueTeamSection(),
          _buildXinyueExchangeSection(),
          _buildDnfHelperSection(),
          _buildComicSection(),
          _buildArkLotterySection(),
          _buildBbsSection(),
          _buildXinyueAppSection(),
          _buildVipMentorSection(),
          _buildSwitchesSection(),
          if (widget.onDelete != null) _buildDeleteSection(),
        ],
      ),
    );
  }

  Widget _buildBasicSection(JsonMap ai, String effectiveLoginMode) {
    final modeItems = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: 'qr_login', child: Text('一键登录')),
      const DropdownMenuItem(value: 'auto_login', child: Text('账密自动登录')),
    ];
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  if (_isDirtyAny([
                    'enable',
                    'name',
                    'login_mode',
                    'account_info',
                  ]))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: SectionCard.dirtyDot(context, size: 8),
                    ),
                  const Text('账号信息',
                      style: TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 15)),
                ],
              ),
            ),
            ConfigSwitchTile(
              label: '启用该账号',
              value: _account['enable'] == true,
              onChanged: (v) => setState(() => _account['enable'] = v),
            ),
            ConfigTextField(
              label: '账号名称',
              value: '${_account['name'] ?? ''}',
              placeholder: '账号名称，仅用于区分不同账号，请确保不同账号名称不一样',
              onChanged: (v) => _account['name'] = v,
            ),
            ConfigDropdownField<String>(
              label: '登录方式',
              value: effectiveLoginMode,
              items: modeItems,
              onChanged: (v) =>
                  setState(() => _account['login_mode'] = v ?? 'qr_login'),
            ),
            ConfigTextField(
              label: 'QQ账号',
              value: '${ai['account'] ?? ''}',
              digitsOnly: true,
              helper: effectiveLoginMode == 'auto_login'
                  ? '用于账号密码自动登录；开启公共「手机 QQ 一键授权登录」开关时会先尝试一键授权（需在 QQ 页点同意）'
                  : '用于核对一键授权是否登录到同一 QQ，以及一键失败后的账密兜底',
              onChanged: (v) => ai['account'] = v,
            ),
            ConfigTextField(
              label: 'QQ密码',
              value: '${ai['password'] ?? ''}',
              obscure: true,
              helper: effectiveLoginMode == 'auto_login'
                  ? '使用账号密码自动登录有风险，请理解后再使用（仅保存在本机）'
                  : '可选：填写后若一键授权失败/超时自动回退账密登录；不填则一键失败后由你手动在网页完成',
              onChanged: (v) => ai['password'] = v,
            ),
            const InfoNote('uin / skey 由登录流程自动维护并缓存到本机，无需手动填写'),
          ],
        ),
      ),
    );
  }

  Widget _buildBindRoleSection() {
    final bindRole = ensureMap(_account, 'bind_role');
    return StickySectionCard(
      title: '角色绑定（若不配置，则使用道聚城中绑定的角色）',
      dirty: _isDirty('bind_role'),
      child: RoleSelectorWidget(
        ctx: '领奖角色',
        servers: _servers,
        serverId: '${bindRole['dnf_server_id'] ?? ''}',
        roleId: '${bindRole['dnf_role_id'] ?? ''}',
        onServerChanged: (v) => setState(() => bindRole['dnf_server_id'] = v),
        onRoleIdChanged: (v) => setState(() => bindRole['dnf_role_id'] = v),
        onQueryRoles: _queryRoles,
      ),
    );
  }

  Widget _buildDjcSection() {
    final roleInfo = ensureMap(_account, 'mobile_game_role_info');
    final games = _mobileGames.map((e) => e.toString()).toList();
    if (games.isEmpty) games.addAll(const ['无', '任意手游']);
    final current = '${roleInfo['game_name'] ?? '任意手游'}';
    return StickySectionCard(
      title: '道聚城',
      dirty: _isDirtyAny(['cannot_bind_dnf_v2', 'mobile_game_role_info']),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigSwitchTile(
            label: '无法在道聚城绑定dnf',
            subtitle: '!!! 如果你不能理解这句话是什么意思，就千万不要勾选这个开关 !!!\n'
                '开启后将跳过检查是否已在道聚城app绑定dnf角色，主要给无法绑定dnf的小号配合【禁用绝大部分活动】使用',
            value: _account['cannot_bind_dnf_v2'] == true,
            onChanged: (v) async {
              if (v) {
                final ok = await showConfirmDialog(
                  context,
                  title: '请确认',
                  text: '!!! 如果你不能理解下面这几句话是什么意思，就千万不要勾选这个开关 !!!\n\n'
                      '勾选这个开关后，将跳过检查dnf角色绑定流程，在未绑定道聚城的情况下可以继续使用。\n'
                      '如果真的没有在道聚城中绑定dnf的角色，将导致后续流程中无法获取角色绑定信息，从而无法完成自动绑定活动角色以及领取奖励。\n\n'
                      '这个开关主要用于被风控不能注册dnf账号的小号（作为抽卡等活动的工具人），请确认这是你预期的行为。',
                );
                if (!ok) return;
              }
              setState(() => _account['cannot_bind_dnf_v2'] = v);
            },
          ),
          ConfigDropdownField<String>(
            label: '完成礼包达人任务的手游名称（不玩手游可直接选 无）',
            value: current,
            items: games
                .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                .toList(),
            onChanged: (v) => roleInfo['game_name'] = v ?? '无',
          ),
        ],
      ),
    );
  }

  Widget _buildDjcExchangeSection() {
    final items = ensureList(_account, 'exchange_items');
    return StickySectionCard(
      title: '道聚城兑换（填 0 就是不兑换）（已支持 命运方舟）',
      dirty: _isDirty('exchange_items'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: items.isEmpty
            ? const [InfoNote('暂无可配置条目')]
            : items.map((raw) {
                final item = asJsonMap(raw);
                return ConfigNumberRow(
                  label: '${item['sGoodsName'] ?? item['iGoodsId'] ?? ''}',
                  value: (item['count'] as num?) ?? 0,
                  max: 10,
                  onChanged: (v) => item['count'] = v.toInt(),
                );
              }).toList(),
      ),
    );
  }

  Widget _buildXinyueTeamSection() {
    return StickySectionCard(
      title: '心悦组队',
      dirty: _isDirty('enable_auto_match_xinyue_team'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigSwitchTile(
            label: '是否心悦自动匹配组队',
            subtitle: '在同时配置本地组队的情况下，若勾选本开关且满足条件，会优先在线匹配',
            value: _account['enable_auto_match_xinyue_team'] == true,
            onChanged: (v) =>
                setState(() => _account['enable_auto_match_xinyue_team'] = v),
          ),
          const InfoNote(
              '需要满足这些条件：\n1. 在付费生效期间\n2. 当前QQ是特邀会员或者心悦会员\n3. 前两周心悦战场荣耀镖局完成运镖任务并领取奖励 6 次'),
        ],
      ),
    );
  }

  Widget _buildXinyueExchangeSection() {
    final items = ensureList(_account, 'xinyue_operations_v2');
    final children = <Widget>[];
    for (final raw in items) {
      final item = asJsonMap(raw);
      final flowId = (item['iFlowId'] as num?)?.toInt() ?? 0;
      if (flowId < 0) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
            child: Text(
              '${item['sFlowName'] ?? ''}',
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).colorScheme.primary),
            ),
          ),
        );
        continue;
      }
      children.add(
        ConfigNumberRow(
          label: '${item['sFlowName'] ?? flowId}',
          value: (item['count'] as num?) ?? 0,
          max: 999,
          onChanged: (v) => item['count'] = v.toInt(),
        ),
      );
    }
    return StickySectionCard(
      title: '心悦特权专区兑换（填 0 就是不兑换）',
      dirty: _isDirty('xinyue_operations_v2'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children.isEmpty ? const [InfoNote('暂无可配置条目')] : children,
      ),
    );
  }

  Future<void> _parseHelperUrl() async {
    final info = ensureMap(_account, 'dnf_helper_info');
    try {
      final res = await widget.runtime
              .call('config.parseDnfHelperUrl', {'url': _helperUrl})
          as Map<String, dynamic>;
      setState(() {
        if ((res['userId'] as String?)?.isNotEmpty == true)
          info['userId'] = res['userId'];
        if ((res['nickname'] as String?)?.isNotEmpty == true)
          info['nickName'] = res['nickname'];
        if ((res['token'] as String?)?.isNotEmpty == true)
          info['token'] = res['token'];
        if ((res['uniqueRoleId'] as String?)?.isNotEmpty == true)
          info['uniqueRoleId'] = res['uniqueRoleId'];
      });
      if (!mounted) return;
      final found = ['userId', 'nickname', 'token', 'uniqueRoleId']
          .any((k) => (res[k] as String?)?.isNotEmpty == true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(found ? '已解析并填充助手参数' : '未从链接中识别到助手参数，请检查链接')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('解析链接失败: $e')));
    }
  }

  Widget _buildDnfHelperSection() {
    final info = ensureMap(_account, 'dnf_helper_info');
    final exchanges = ensureList(info, 'chronicle_exchange_items');
    final tokenDoc =
        '${asJsonMap(widget.meta['externalLinks'])['tokenDoc'] ?? ''}';
    return StickySectionCard(
      title: 'dnf助手（每月的编年史）',
      dirty: _isDirty('dnf_helper_info'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigSwitchTile(
            label: '编年史开启抽奖',
            value: info['chronicle_lottery'] == true,
            onChanged: (v) => setState(() => info['chronicle_lottery'] = v),
          ),
          ConfigSwitchTile(
            label: '不尝试获取编年史新鉴权参数',
            subtitle: '勾选后签到奖励 / 领取等级奖励 / 兑换奖励等功能将无法完成',
            value: info['disable_fetch_access_token'] == true,
            onChanged: (v) =>
                setState(() => info['disable_fetch_access_token'] = v),
          ),
          ConfigTextField(
            label: '助手生日活动链接',
            value: _helperUrl,
            placeholder: '填入助手生日活动链接，点击右侧按钮即可自动解析下面四个参数',
            onChanged: (v) => _helperUrl = v,
            action: TextButton(
              onPressed: _parseHelperUrl,
              child: const Text('解析'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => openExternalUrl(context, tokenDoc),
                icon: const Icon(Icons.help_outline, size: 18),
                label: const Text('查看获取方式文档'),
              ),
            ),
          ),
          ConfigTextField(
            label: '社区ID(userId)',
            value: '${info['userId'] ?? ''}',
            placeholder: 'dnf助手->我的->编辑->社区ID',
            onChanged: (v) => info['userId'] = v,
          ),
          ConfigTextField(
            label: '昵称(nickname)',
            value: '${info['nickName'] ?? ''}',
            placeholder: 'dnf助手->我的->编辑->昵称',
            onChanged: (v) => info['nickName'] = v,
          ),
          ConfigTextField(
            label: '登陆票据(token)',
            value: '${info['token'] ?? ''}',
            placeholder: '形如 sSfsEtDH，抓包或分享链接可得',
            onChanged: (v) => info['token'] = v,
          ),
          ConfigTextField(
            label: '唯一角色ID(uniqueRoleId)',
            value: '${info['uniqueRoleId'] ?? ''}',
            placeholder: '形如 3482436497，抓包或分享链接可得',
            onChanged: (v) => info['uniqueRoleId'] = v,
          ),
          const Divider(),
          ConfigTextField(
            label: '固定搭档的名称(仅本地区分用)',
            value: '${info['pNickName'] ?? ''}',
            onChanged: (v) => info['pNickName'] = v,
          ),
          ConfigTextField(
            label: '固定搭档的社区ID',
            value: '${info['pUserId'] ?? ''}',
            onChanged: (v) => info['pUserId'] = v,
          ),
          ConfigSwitchTile(
            label: '是否自动匹配编年史搭档',
            subtitle: '优先级高于固定搭档；需要付费生效期间且上个月达到30级',
            value: info['enable_auto_match_dnf_chronicle'] == true,
            onChanged: (v) =>
                setState(() => info['enable_auto_match_dnf_chronicle'] = v),
          ),
          if (exchanges.isNotEmpty) ...[
            const Divider(),
            const InfoNote('---- 要兑换的道具（等级/碎片/次数/名称），优先换前面的已配置兑换次数的奖励 ----'),
            ...exchanges.map((raw) {
              final item = asJsonMap(raw);
              final label =
                  '${item['iLevel'] ?? ''} ${item['iCard'] ?? ''} ${item['iNum'] ?? ''} ${item['sName'] ?? ''}';
              return ConfigNumberRow(
                label: label,
                value: (item['count'] as num?) ?? 0,
                max: 99,
                onChanged: (v) => item['count'] = v.toInt(),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildComicSection() {
    final comic = ensureMap(_account, 'comic');
    final items = ensureList(comic, 'exchange_items');
    return StickySectionCard(
      title: '漫画',
      dirty: _isDirty('comic'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigSwitchTile(
            label: '是否自动抽奖（建议领完需要的奖励后开启该开关）',
            value: comic['enable_lottery'] == true,
            onChanged: (v) => setState(() => comic['enable_lottery'] = v),
          ),
          if (items.isNotEmpty) ...[
            const Divider(),
            const InfoNote('---- 要兑换的道具，优先换前面的已配置兑换次数的奖励 ----'),
            ...items.map((raw) {
              final item = asJsonMap(raw);
              final label =
                  '${item['name'] ?? ''} - 星星*${item['need_star'] ?? ''}';
              return ConfigNumberRow(
                label: label,
                value: (item['count'] as num?) ?? 0,
                max: 99,
                onChanged: (v) => item['count'] = v.toInt(),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildArkLotterySection() {
    final ark = ensureMap(_account, 'ark_lottery');
    final actId = '${widget.meta['arkLotteryActId'] ?? 10018}';
    final costMap = ensureMap(ark, 'act_id_to_cost_all_cards_and_do_lottery');
    return StickySectionCard(
      title: '集卡',
      dirty: _isDirty('ark_lottery'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RoleSelectorWidget(
            ctx: '幸运勇士',
            servers: _servers,
            serverId: '${ark['lucky_dnf_server_id'] ?? ''}',
            roleId: '${ark['lucky_dnf_role_id'] ?? ''}',
            onServerChanged: (v) =>
                setState(() => ark['lucky_dnf_server_id'] = v),
            onRoleIdChanged: (v) =>
                setState(() => ark['lucky_dnf_role_id'] = v),
            onQueryRoles: _queryRoles,
          ),
          ConfigSwitchTile(
            label: '领取礼包',
            value: ark['need_take_awards'] == true,
            onChanged: (v) => setState(() => ark['need_take_awards'] = v),
          ),
          ConfigSwitchTile(
            label: '是否消耗所有卡牌来抽奖',
            subtitle: '建议在兑换完所有礼包后再开启',
            value: costMap[actId] == true,
            onChanged: (v) => setState(() => costMap[actId] = v),
          ),
        ],
      ),
    );
  }

  Widget _buildBbsSection() {
    final links = asJsonMap(widget.meta['externalLinks']);
    return StickySectionCard(
      title: 'dnf论坛',
      dirty: _isDirtyAny(['dnf_bbs_cookie', 'colg_cookie']),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigTextField(
            label: 'dnf论坛cookie',
            value: '${_account['dnf_bbs_cookie'] ?? ''}',
            multiline: true,
            placeholder: '请填写论坛请求的完整cookie串',
            onChanged: (v) => _account['dnf_bbs_cookie'] = v,
            action: TextButton(
              onPressed: () =>
                  openExternalUrl(context, '${links['dnfBbsCookieDoc'] ?? ''}'),
              child: const Text('文档'),
            ),
          ),
          ConfigTextField(
            label: 'colg cookie',
            value: '${_account['colg_cookie'] ?? ''}',
            multiline: true,
            placeholder: '请填写论坛请求的完整cookie串',
            onChanged: (v) => _account['colg_cookie'] = v,
            action: TextButton(
              onPressed: () =>
                  openExternalUrl(context, '${links['colgCookieDoc'] ?? ''}'),
              child: const Text('文档'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildXinyueAppSection() {
    final ops = ensureList(_account, 'xinyue_app_operations');
    return StickySectionCard(
      title: '心悦app',
      dirty: _isDirty('xinyue_app_operations'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: OutlinedButton(
              onPressed: () => showMessageDialog(
                context,
                '获取方式',
                '以下流程相当复杂，需要了解【https抓包、手机抓包、调试】等背景知识，建议手动打开心悦app领取。\n\n'
                    '1. 使用抓包软件抓取手机心悦app中G分兑换的请求\n'
                    '2. 从请求中找到请求body大小为150左右的请求\n'
                    '3. 右侧点Inspector/HexView，选中Http Body部分的字节码，复制为十六进制字节，形如 0x58, 0x59, 0x01, 0x00\n'
                    '4. 对每个需要的兑换进行抓包，然后粘贴到对应兑换的输入框中（每个兑换当天只能完成一次）',
              ),
              child: const Text('点击查看心悦app的加密http请求体获取方式'),
            ),
          ),
          ...ops.map((raw) {
            final op = asJsonMap(raw);
            final name = '${op['name'] ?? ''}';
            return ConfigTextField(
              label: name,
              value: bytesToHexStr(op['encrypted_raw_http_body']),
              multiline: true,
              placeholder: '抓包获取的加密http请求体，形如 0x58, 0x59, 0x01, 0x00, 0x00',
              onChanged: (v) {
                final bytes = hexStrToBytesOrNull(v);
                if (bytes != null) op['encrypted_raw_http_body'] = bytes;
              },
            );
          }),
        ],
      ),
    );
  }

  Widget _buildVipMentorSection() {
    final vm = ensureMap(_account, 'vip_mentor');
    return StickySectionCard(
      title: '会员关怀',
      dirty: _isDirty('vip_mentor'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigNumberRow(
            label: '兑换数目（1/2/3，一般第二个最好）',
            value: (vm['take_index'] as num?) ?? 2,
            min: 1,
            max: 3,
            onChanged: (v) => vm['take_index'] = v.toInt(),
          ),
          RoleSelectorWidget(
            ctx: '会员关怀',
            servers: _servers,
            serverId: '${vm['guanhuai_dnf_server_id'] ?? ''}',
            roleId: '${vm['guanhuai_dnf_role_id'] ?? ''}',
            onServerChanged: (v) =>
                setState(() => vm['guanhuai_dnf_server_id'] = v),
            onRoleIdChanged: (v) =>
                setState(() => vm['guanhuai_dnf_role_id'] = v),
            onQueryRoles: _queryRoles,
          ),
        ],
      ),
    );
  }

  Widget _buildSwitchesSection() {
    final fs = ensureMap(_account, 'function_switches');
    final activeMap = asJsonMap(widget.switches['active']);
    final children = <Widget>[];

    children.add(
      ConfigSwitchTile(
        label: '禁用绝大部分活动',
        subtitle: '!!! 如果你不能理解这句话是什么意思，就千万不要勾选这个开关 !!!\n'
            '勾选后几乎不能领取任何活动（道聚城/许愿/心悦特权专区/集卡需单独关闭）',
        value: fs['disable_most_activities_v2'] == true,
        onChanged: (v) async {
          if (v) {
            final ok = await showConfirmDialog(
              context,
              title: '请确认',
              text: '!!! 如果你不能理解下面这几句话是什么意思，就千万不要勾选这个开关 !!!\n\n'
                  '勾选这个开关后，将导致无法领取绝大部分活动，请确认这是你想要做的。\n\n'
                  '这个开关主要用于小号，被风控不能注册dnf账号，但是不影响用来当抽卡等活动的工具人。',
            );
            if (!ok) return;
          }
          setState(() => fs['disable_most_activities_v2'] = v);
        },
      ),
    );
    children.add(
      ConfigSwitchTile(
        label: '禁用分享功能',
        subtitle: '影响各种活动中需要实际分享才能领奖的部分',
        value: fs['disable_share'] == true,
        onChanged: (v) => setState(() => fs['disable_share'] = v),
      ),
    );

    children.add(const Padding(
      padding: EdgeInsets.fromLTRB(8, 12, 8, 4),
      child: Text('登录类型开关',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
    ));

    const loginSwitches = [
      ['普通', 'disable_login_mode_normal', '绝大部分活动'],
      ['QQ空间', 'disable_login_mode_qzone', '集卡、QQ会员、黄钻、会员关怀等'],
      ['爱玩', 'disable_login_mode_iwan', 'qq视频蚊子腿-爱玩'],
      ['心悦', 'disable_login_mode_xinyue', 'dnf助手专属、编年史、心悦战场等各类wpe活动'],
      ['超享玩', 'disable_login_mode_supercore', '超享玩'],
      ['道聚城', 'disable_login_mode_djc', '道聚城任务、兑换、查询道聚城绑定角色信息'],
      ['井盖杯', 'disable_login_mode_jinggai', '井盖杯、闪光杯、公益节、kol勇士召回等'],
    ];
    for (final item in loginSwitches) {
      final key = item[1];
      children.add(
        ConfigSwitchTile(
          label: '【禁用 ${item[0]} 登录】${item[2]}',
          value: fs[key] == true,
          onChanged: (v) => setState(() => fs[key] = v),
        ),
      );
    }
    children.add(ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
      title: Text(
        '【禁用 安全管家 登录】手机端不支持，将自动跳过',
        style: TextStyle(
            fontSize: 14, color: Theme.of(context).colorScheme.outline),
      ),
      subtitle: Text(
        'Wegame / 安全管家登录模式在手机端暂不支持',
        style: TextStyle(
            fontSize: 12, color: Theme.of(context).colorScheme.outline),
      ),
    ));

    for (final entry in activeMap.entries) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
          child: Text('${entry.key}',
              style:
                  const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        ),
      );
      final switchList = entry.value is List ? entry.value as List : const [];
      for (final rawSwitch in switchList) {
        if (rawSwitch is! List || rawSwitch.length < 2) continue;
        final desc = '${rawSwitch[0]}';
        final key = '${rawSwitch[1]}';
        children.add(
          ConfigSwitchTile(
            label: desc,
            value: fs[key] == true,
            onChanged: (v) => setState(() => fs[key] = v),
          ),
        );
      }
    }

    return StickySectionCard(
      title: '活动开关',
      dirty: _isDirty('function_switches'),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }

  Widget _buildDeleteSection() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 8),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '危险操作',
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: Colors.redAccent),
              ),
              const SizedBox(height: 6),
              Text(
                '仅在确认要移除该账号时操作；删除后需要返回列表点击保存才会写入配置文件。',
                style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  side: const BorderSide(color: Colors.redAccent),
                ),
                onPressed: _confirmDelete,
                icon: const Icon(Icons.delete_forever_outlined),
                label: const Text('删除该账号'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
