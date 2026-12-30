import 'package:flutter/material.dart';

import '../bridge/python_runtime.dart';
import 'account_detail_page.dart';
import 'center_toast.dart';
import 'common_config_tab.dart';
import 'config_widgets.dart';
import 'other_tab.dart';
import 'pay_tab.dart';
import 'qr_import_page.dart';

/// 配置页面：账号 / 公共配置 / 付费相关 / 其他功能 + 底部常驻保存条。
class ConfigPage extends StatefulWidget {
  final PythonRuntime runtime;
  final bool running;

  /// 保存配置后触发运行（由外层切到运行/日志页并调用 runtime.start）
  final Future<void> Function()? onSaveAndRun;

  /// 外部主框架接管底部操作条时传 false，避免重复显示两条按钮栏
  final bool showBottomBar;

  /// 可选外部 busy 监听：_loading / _saving 变化时同步通知外层底部操作条禁用按钮
  final ValueNotifier<bool>? busyNotifier;

  const ConfigPage({
    super.key,
    required this.runtime,
    this.running = false,
    this.onSaveAndRun,
    this.showBottomBar = true,
    this.busyNotifier,
  });

  @override
  State<ConfigPage> createState() => ConfigPageState();
}

class ConfigPageState extends State<ConfigPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  int _tabIndex = 0;

  JsonMap _raw = <String, dynamic>{};
  JsonMap _meta = <String, dynamic>{};
  JsonMap _switches = <String, dynamic>{};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(() {
      final idx = _tabController.index;
      if (idx != _tabIndex) {
        setState(() => _tabIndex = idx);
      }
    });
    _load();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _syncBusy() {
    widget.busyNotifier?.value = _loading || _saving;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    _syncBusy();
    try {
      final results = await Future.wait([
        widget.runtime.call('config.get'),
        widget.runtime.call('config.switches'),
        widget.runtime.call('config.meta'),
      ]);
      if (!mounted) return;
      setState(() {
        _raw = Map<String, dynamic>.from(results[0] as Map);
        _switches = Map<String, dynamic>.from(results[1] as Map);
        _meta = Map<String, dynamic>.from(results[2] as Map);
        _loading = false;
      });
      _syncBusy();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
      _syncBusy();
    }
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<bool> saveConfig({bool showMessage = true}) async {
    if (_loading || _saving) return false;
    if (widget.running) {
      if (showMessage && mounted) {
        await showMessageDialog(context, '提示', '任务运行中，禁止保存配置，请等待运行结束后再保存。');
      }
      return false;
    }
    setState(() => _saving = true);
    _syncBusy();
    try {
      await widget.runtime.call('config.save', {'raw': _raw});
      if (mounted && showMessage) {
        showCenterToast(context, '配置已保存');
      }
      return true;
    } catch (e) {
      if (mounted) {
        await showMessageDialog(context, '保存失败', '$e');
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        _syncBusy();
      }
    }
  }

  Future<void> _importFromQr() async {
    if (widget.running) {
      await showMessageDialog(context, '提示', '任务运行中，禁止导入配置，请等待运行结束后再操作。');
      return;
    }
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => const QrImportPage()),
    );
    if (scanned == null || scanned.trim().isEmpty || !mounted) return;
    final confirmed = await showConfirmDialog(
      context,
      title: '导入电脑配置',
      text: '将使用扫描到的配置覆盖手机当前的全部配置，确定继续吗？\n\n导入后可继续检查和编辑配置；账号登录态会在运行前按需重新触发。',
      confirmText: '导入',
    );
    if (!confirmed || !mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5)),
            SizedBox(width: 16),
            Expanded(child: Text('正在从电脑获取并导入配置...')),
          ],
        ),
      ),
    );
    try {
      final res = asJsonMap(
          await widget.runtime.call('config.importFromQr', {'text': scanned}));
      if (!mounted) return;
      Navigator.of(context).pop();
      final names = ((res['account_names'] as List?) ?? const [])
          .map((e) => '$e')
          .join('、');
      await _load();
      if (!mounted) return;
      await showMessageDialog(
        context,
        '导入成功',
        '已导入电脑配置，共 ${res['account_count'] ?? 0} 个账号。\n\n账号列表：${names.isEmpty ? '无' : names}\n\n请检查配置后保存或直接运行。',
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      await showMessageDialog(context, '导入失败', '$e');
    }
  }

  Future<void> _clearLoginStatus() async {
    final confirmed = await showConfirmDialog(
      context,
      title: '清除登录状态',
      text: '登录错账户，或者想要登录其他账户时，点击这个即可清除登录状态。\n\n确定要清除全部账号的登录状态吗？',
    );
    if (!confirmed || !mounted) return;
    try {
      final res = asJsonMap(await widget.runtime.call('login.clearStatus'));
      if (!mounted) return;
      await showMessageDialog(
          context, '清除完毕', '${res['message'] ?? '登录状态已经清除完毕'}');
    } catch (e) {
      if (mounted) await showMessageDialog(context, '清除失败', '$e');
    }
  }

  Future<void> _addAccount() async {
    final accounts = ensureList(_raw, 'account_configs');
    final existingNames =
        accounts.map((a) => '${asJsonMap(a)['name'] ?? ''}').toSet();
    final controller =
        TextEditingController(text: '默认账号名-${accounts.length + 1}');
    String? errorText;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('添加账号'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: '要添加的账号名称',
              errorText: errorText,
              border: const OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final text = controller.text;
                if (text.isEmpty) {
                  setDialogState(() => errorText = '未填写账号名称，请重新操作~');
                  return;
                }
                if (existingNames.contains(text)) {
                  setDialogState(() => errorText = '已存在名称为 $text 的账号，请重新操作~');
                  return;
                }
                Navigator.of(ctx).pop(text);
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      final res = asJsonMap(
          await widget.runtime.call('config.newAccount', {'name': name}));
      final account = asJsonMap(res['account']);
      if (!mounted) return;
      setState(() {
        accounts.add(account);
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('添加成功，请继续编辑并记得保存')));
      _openAccount(account);
    } catch (e) {
      if (mounted) await showMessageDialog(context, '添加失败', '$e');
    }
  }

  Future<void> _deleteAccount(JsonMap account) async {
    // 删除确认由账号详情页触发，这里直接移除并提示保存
    final name = '${account['name'] ?? ''}';
    final accounts = ensureList(_raw, 'account_configs');
    setState(() {
      accounts.removeWhere(
          (a) => identical(a, account) || asJsonMap(a)['name'] == name);
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('删除成功，请记得保存配置')));
  }

  void _openAccount(JsonMap account) {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(
      builder: (_) => AccountDetailPage(
        runtime: widget.runtime,
        account: account,
        meta: _meta,
        switches: _switches,
        onSave: () => saveConfig(showMessage: true),
        onDelete: () => _deleteAccount(account),
      ),
    ))
        .then((_) {
      if (mounted) setState(() {});
    });
  }

  Widget _buildAccountsTab() {
    final accounts = ensureList(_raw, 'account_configs');
    final defaultAccount = '${_meta['defaultAccount'] ?? '123456789'}';
    final loginModeLabels = <String, String>{};
    for (final raw in ((_meta['accountLoginModes'] as List?) ?? const [])) {
      final item = asJsonMap(raw);
      loginModeLabels['${item['value'] ?? ''}'] = '${item['label'] ?? ''}';
    }

    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _clearLoginStatus,
                  icon: const Icon(Icons.logout),
                  label: const Text('清除登录状态'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _importFromQr,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('扫码导入配置'),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _addAccount,
                  icon: const Icon(Icons.add),
                  label: const Text('添加账号'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '共 ${accounts.length} 个账号',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
          child: Text(
            '点击账号可编辑完整配置；登录态会在运行前自动触发并缓存到本机。',
            style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        if (accounts.isEmpty)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: Text('暂无账号，请点击上方「添加账号」按钮添加')),
          ),
        ...accounts.map((rawAcc) {
          final acc = asJsonMap(rawAcc);
          final ai = asJsonMap(acc['account_info']);
          final name = '${acc['name'] ?? ''}';
          final enabled = acc['enable'] == true;
          final loginMode = '${acc['login_mode'] ?? 'qr_login'}';
          final modeLabel = loginModeLabels[
                  loginMode == 'by_hand' ? 'qr_login' : loginMode] ??
              loginMode;
          final qq = '${ai['account'] ?? ''}';
          final qqText = qq.isEmpty || qq == defaultAccount ? '' : ' · QQ $qq';
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: ListTile(
              leading: Icon(
                enabled ? Icons.account_circle : Icons.person_off_outlined,
                color: enabled
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.outline,
              ),
              title: Text(name.isEmpty ? '（未命名账号）' : name),
              subtitle: Text('${enabled ? '已启用' : '未启用'} · $modeLabel$qqText'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openAccount(acc),
            ),
          );
        }),
      ],
    );
  }

  Future<void> saveAndRun() async {
    final ok = await saveConfig(showMessage: false);
    if (!ok || !mounted) return;
    final callback = widget.onSaveAndRun;
    if (callback == null) {
      showCenterToast(context, '配置已保存');
      return;
    }
    await callback();
  }

  Widget _buildSaveBar() {
    final disabled = _loading || _saving || widget.running;
    final runLabel = widget.running
        ? '任务运行中，禁止保存配置'
        : _saving
            ? '保存中...'
            : '保存并运行';
    final saveLabel = widget.running
        ? '任务运行中'
        : _saving
            ? '保存中...'
            : '保存配置';
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              flex: 2,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed:
                    disabled ? null : () => saveConfig(showMessage: true),
                icon: const Icon(Icons.save_outlined, size: 18),
                label: Text(saveLabel,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: disabled ? null : saveAndRun,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.play_circle_outline, size: 18),
                label: Text(runLabel,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('加载配置失败: $_error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surface,
          child: TabBar(
            controller: _tabController,
            tabs: const [
              Tab(text: '账号'),
              Tab(text: '公共配置'),
              Tab(text: '付费相关'),
              Tab(text: '其他功能'),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _tabIndex,
            children: [
              TickerMode(enabled: _tabIndex == 0, child: _buildAccountsTab()),
              TickerMode(
                  enabled: _tabIndex == 1,
                  child: CommonConfigTab(raw: _raw, onChanged: _onChanged)),
              TickerMode(
                  enabled: _tabIndex == 2,
                  child:
                      PayTab(runtime: widget.runtime, raw: _raw, meta: _meta)),
              TickerMode(
                  enabled: _tabIndex == 3,
                  child: OtherTab(runtime: widget.runtime, meta: _meta)),
            ],
          ),
        ),
        if (widget.showBottomBar) _buildSaveBar(),
      ],
    );
  }
}
