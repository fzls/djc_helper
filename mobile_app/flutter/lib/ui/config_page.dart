import 'package:flutter/material.dart';

import '../bridge/python_runtime.dart';

/// 结构同构复刻 config_ui.py：账号 / 公共配置 / 活动开关 / 其他功能。
class ConfigPage extends StatefulWidget {
  final PythonRuntime runtime;
  const ConfigPage({super.key, required this.runtime});

  @override
  State<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends State<ConfigPage> {
  Map<String, dynamic> _raw = {};
  Map<String, dynamic> _switches = {};
  bool _loading = true;
  String? _error;
  final _nameCtrl = TextEditingController();
  final _accountCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _uinCtrl = TextEditingController();
  final _skeyCtrl = TextEditingController();
  String _loginMode = 'qr_login';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final raw = await widget.runtime.call('config.get') as Map<String, dynamic>;
      final sw = await widget.runtime.call('config.switches') as Map<String, dynamic>;
      final accounts = (raw['account_configs'] as List?) ?? [];
      final first = accounts.isNotEmpty ? Map<String, dynamic>.from(accounts[0] as Map) : <String, dynamic>{};
      final ai = Map<String, dynamic>.from((first['account_info'] as Map?) ?? {});
      _nameCtrl.text = (first['name'] as String?) ?? '';
      _loginMode = (first['login_mode'] as String?) ?? 'qr_login';
      if (_loginMode == 'by_hand') _loginMode = 'qr_login';
      _accountCtrl.text = (ai['account'] as String?) ?? '';
      _passwordCtrl.text = (ai['password'] as String?) ?? '';
      _uinCtrl.text = (ai['uin'] as String?) ?? '';
      _skeyCtrl.text = (ai['skey'] as String?) ?? '';
      setState(() {
        _raw = raw;
        _switches = sw;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    try {
      final accounts = (_raw['account_configs'] as List?) ?? [];
      final first = accounts.isNotEmpty
          ? Map<String, dynamic>.from(accounts[0] as Map)
          : <String, dynamic>{'enable': true, 'function_switches': <String, dynamic>{}};
      first['name'] = _nameCtrl.text;
      first['login_mode'] = _loginMode;
      first['account_info'] = {
        ...((first['account_info'] as Map?) ?? {}),
        'account': _accountCtrl.text,
        'password': _passwordCtrl.text,
        'uin': _uinCtrl.text,
        'skey': _skeyCtrl.text,
      };
      final newAccounts = <dynamic>[first];
      // 保留其余账号（v1 运行时只使用第一个）
      for (var i = 1; i < accounts.length; i++) {
        newAccounts.add(accounts[i]);
      }
      _raw['account_configs'] = newAccounts;
      await widget.runtime.call('config.save', {'raw': _raw});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('配置已保存')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text('加载配置失败: $_error'));
    final active = (_switches['active'] as Map?) ?? {};
    final accounts = (_raw['account_configs'] as List?) ?? [];
    final first = accounts.isNotEmpty ? Map<String, dynamic>.from(accounts[0] as Map) : <String, dynamic>{};
    final fs = Map<String, dynamic>.from((first['function_switches'] as Map?) ?? {});

    return Scaffold(
      appBar: AppBar(title: const Text('配置工具'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)]),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(12),
        child: ElevatedButton.icon(
          onPressed: _save,
          icon: const Icon(Icons.save),
          label: const Text('保存配置'),
        ),
      ),
      body: DefaultTabController(
        length: 3,
        child: Column(
          children: [
            const TabBar(tabs: [
              Tab(text: '账号'),
              Tab(text: '活动开关'),
              Tab(text: '公共配置'),
            ]),
            Expanded(
              child: TabBarView(
                children: [
                  _buildAccountTab(),
                  _buildSwitchTab(active, fs, first),
                  _buildCommonTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccountTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Text('v1 仅支持单账号；登录态与密码仅保存在本机，不会上传。'),
          ),
        ),
        TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: '账号名称')),
        DropdownButtonFormField<String>(
          value: _loginMode,
          decoration: const InputDecoration(labelText: '登录模式'),
          items: const [
            DropdownMenuItem(value: 'qr_login', child: Text('扫码/一键授权登录')),
            DropdownMenuItem(value: 'auto_login', child: Text('账号密码自动登录')),
          ],
          onChanged: (v) => setState(() => _loginMode = v ?? 'qr_login'),
        ),
        TextField(controller: _accountCtrl, decoration: const InputDecoration(labelText: 'QQ 号（账密模式）')),
        TextField(controller: _passwordCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'QQ 密码（仅存本地）')),
        TextField(controller: _uinCtrl, decoration: const InputDecoration(labelText: 'uin（o 开头）')),
        TextField(controller: _skeyCtrl, decoration: const InputDecoration(labelText: 'skey')),
      ],
    );
  }

  Widget _buildSwitchTab(Map active, Map<String, dynamic> fs, Map<String, dynamic> first) {
    final children = <Widget>[];
    active.forEach((category, list) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Text('$category', style: const TextStyle(fontWeight: FontWeight.bold)),
      ));
      for (final item in (list as List)) {
        final desc = item[0] as String;
        final key = item[1] as String;
        children.add(SwitchListTile(
          title: Text(desc),
          value: fs[key] == true,
          onChanged: (v) => setState(() {
            fs[key] = v;
            first['function_switches'] = fs;
            final list = (_raw['account_configs'] as List?) ?? [];
            if (list.isNotEmpty) list[0] = first;
          }),
        ));
      }
    });
    return ListView(padding: const EdgeInsets.all(12), children: children);
  }

  Widget _buildCommonTab() {
    final common = Map<String, dynamic>.from((_raw['common'] as Map?) ?? {});
    return ListView(
      padding: const EdgeInsets.all(12),
      children: common.entries.map((e) {
        if (e.value is bool) {
          return SwitchListTile(
            title: Text(e.key),
            value: e.value as bool,
            onChanged: (v) => setState(() {
              common[e.key] = v;
              _raw['common'] = common;
            }),
          );
        }
        return ListTile(title: Text(e.key), subtitle: Text('${e.value}'));
      }).toList(),
    );
  }
}
