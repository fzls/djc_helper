import 'package:flutter/material.dart';

import '../bridge/python_runtime.dart';
import 'config_widgets.dart';

/// 配置备份管理：查看保存配置前的自动备份，支持立即备份与恢复任意备份。
class ConfigBackupsPage extends StatefulWidget {
  final PythonRuntime runtime;

  const ConfigBackupsPage({super.key, required this.runtime});

  @override
  State<ConfigBackupsPage> createState() => _ConfigBackupsPageState();
}

class _ConfigBackupsPageState extends State<ConfigBackupsPage> {
  bool _loading = true;
  bool _busy = false;
  String _error = '';
  List<Map<String, dynamic>> _backups = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<Map<String, dynamic>> _parseBackups(dynamic res) {
    return ((asJsonMap(res)['backups'] as List?) ?? const []).map(asJsonMap).toList();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final res = await widget.runtime.call('config.listBackups');
      if (!mounted) return;
      setState(() {
        _backups = _parseBackups(res);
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

  Future<void> _backupNow() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final res = await widget.runtime.call('config.backupNow');
      if (!mounted) return;
      setState(() {
        _backups = _parseBackups(res);
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已备份当前配置')));
    } catch (e) {
      if (mounted) {
        await showMessageDialog(context, '备份失败', '$e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreBackup(Map<String, dynamic> backup) async {
    if (_busy) return;
    final name = '${backup['name'] ?? ''}';
    if (name.isEmpty) return;
    final confirmed = await showConfirmDialog(
      context,
      title: '恢复配置备份',
      text: '将使用备份「$name」覆盖当前配置（恢复前会先自动备份当前配置），并重新加载配置。\n\n确定要恢复吗？',
      confirmText: '恢复',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      final res = asJsonMap(await widget.runtime.call('config.restoreBackup', {'name': name}));
      if (!mounted) return;
      setState(() {
        _backups = _parseBackups(res);
      });
      await showMessageDialog(
        context,
        '恢复成功',
        '已恢复备份：$name\n\n当前配置已重新加载，请返回配置页检查各账号设置后保存或运行。',
      );
    } catch (e) {
      if (mounted) {
        await showMessageDialog(context, '恢复失败', '$e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _formatSize(dynamic rawSize) {
    final size = (rawSize as num?)?.toInt() ?? 0;
    if (size >= 1024 * 1024) return '${(size / 1024 / 1024).toStringAsFixed(2)} MB';
    if (size >= 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '$size B';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('配置备份'),
        actions: [
          TextButton(
            onPressed: _busy ? null : _backupNow,
            child: const Text('立即备份'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('加载配置备份失败: $_error', textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _load, child: const Text('重试')),
                      ],
                    ),
                  ),
                )
              : _backups.isEmpty
                  ? const Center(child: Text('暂无配置备份；点击右上角「立即备份」可手动创建备份'))
                  : ListView.separated(
                      padding: const EdgeInsets.only(top: 6, bottom: 24),
                      itemCount: _backups.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final backup = _backups[i];
                        final name = '${backup['name'] ?? ''}';
                        final mtime = '${backup['mtime'] ?? ''}';
                        return ListTile(
                          leading: const Icon(Icons.backup_outlined),
                          title: Text(mtime.isEmpty ? name : mtime),
                          subtitle: Text('$name · ${_formatSize(backup['size'])}'),
                          trailing: OutlinedButton(
                            onPressed: _busy ? null : () => _restoreBackup(backup),
                            child: const Text('恢复'),
                          ),
                        );
                      },
                    ),
    );
  }
}
