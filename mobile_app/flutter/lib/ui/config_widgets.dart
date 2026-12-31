import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

typedef JsonMap = Map<String, dynamic>;

JsonMap ensureMap(JsonMap parent, String key) {
  final existing = parent[key];
  if (existing is Map<String, dynamic>) return existing;
  if (existing is Map) {
    final m = existing.cast<String, dynamic>();
    parent[key] = m;
    return m;
  }
  final m = <String, dynamic>{};
  parent[key] = m;
  return m;
}

List<dynamic> ensureList(JsonMap parent, String key) {
  final existing = parent[key];
  if (existing is List) return existing;
  final list = <dynamic>[];
  parent[key] = list;
  return list;
}

JsonMap asJsonMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return <String, dynamic>{};
}

final RegExp _urlPattern = RegExp(r'''https?://[^\s<>"'，。；、）】]+''');
final RegExp _urlTrailingPunct = RegExp(r'[.,;:!?)]+$');

/// 从文本中提取 http(s) 链接（去掉末尾常见标点），供弹窗正文可点链接与「打开网页」按钮使用
List<String> extractUrls(String text) {
  final result = <String>[];
  for (final m in _urlPattern.allMatches(text)) {
    final url = m.group(0)!.replaceFirst(_urlTrailingPunct, '');
    if (url.isNotEmpty) result.add(url);
  }
  return result;
}

/// 把文本中的 http(s) 链接渲染为可点击（跳系统浏览器）的富文本，其余文字保持原样式
class LinkifiedText extends StatefulWidget {
  final String text;
  final TextStyle style;

  const LinkifiedText({
    super.key,
    required this.text,
    this.style = const TextStyle(fontSize: 14),
  });

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _clearRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clearRecognizers();
    final linkColor = Theme.of(context).colorScheme.primary;
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _urlPattern.allMatches(widget.text)) {
      final raw = m.group(0)!;
      final url = raw.replaceFirst(_urlTrailingPunct, '');
      final tail = raw.substring(url.length);
      if (m.start > last) {
        spans.add(TextSpan(text: widget.text.substring(last, m.start)));
      }
      final recognizer = TapGestureRecognizer()
        ..onTap = () => openExternalUrl(context, url);
      _recognizers.add(recognizer);
      spans.add(TextSpan(
        text: url,
        style: TextStyle(color: linkColor, decoration: TextDecoration.underline),
        recognizer: recognizer,
      ));
      if (tail.isNotEmpty) spans.add(TextSpan(text: tail));
      last = m.end;
    }
    if (last < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(last)));
    }
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

Widget _dialogBody(BuildContext context, String text) {
  final style =
      (Theme.of(context).textTheme.bodyMedium ?? const TextStyle(fontSize: 14));
  return ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 420),
    child: SingleChildScrollView(
        child: LinkifiedText(text: text, style: style)),
  );
}

Future<void> showMessageDialog(BuildContext context, String title, String text) async {
  final urls = extractUrls(text);
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: _dialogBody(ctx, text),
      actions: [
        if (urls.isNotEmpty)
          TextButton.icon(
            onPressed: () => openExternalUrl(ctx, urls.first),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: const Text('打开网页'),
          ),
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('知道了')),
      ],
    ),
  );
}

Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String text,
  String confirmText = '确认',
  String cancelText = '取消',
  int confirmCountdown = 0,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _ConfirmDialog(
      title: title,
      text: text,
      confirmText: confirmText,
      cancelText: cancelText,
      confirmCountdown: confirmCountdown,
    ),
  );
  return result ?? false;
}

/// 确认弹窗：`confirmCountdown > 0` 时确认按钮先禁用并显示倒计时（对齐 PC show_confirm_message_box 的 3 秒）
class _ConfirmDialog extends StatefulWidget {
  final String title;
  final String text;
  final String confirmText;
  final String cancelText;
  final int confirmCountdown;

  const _ConfirmDialog({
    required this.title,
    required this.text,
    required this.confirmText,
    required this.cancelText,
    required this.confirmCountdown,
  });

  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  Timer? _timer;
  int _remaining = 0;

  @override
  void initState() {
    super.initState();
    _remaining = widget.confirmCountdown < 0 ? 0 : widget.confirmCountdown;
    if (_remaining > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {
          _remaining = _remaining > 0 ? _remaining - 1 : 0;
        });
        if (_remaining <= 0) timer.cancel();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _remaining > 0;
    return AlertDialog(
      title: Text(widget.title),
      content: _dialogBody(context, widget.text),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(widget.cancelText),
        ),
        FilledButton(
          onPressed: waiting ? null : () => Navigator.of(context).pop(true),
          child: Text(
              waiting ? '${widget.confirmText}（${_remaining}s）' : widget.confirmText),
        ),
      ],
    );
  }
}

Future<void> openExternalUrl(BuildContext context, String url) async {
  if (url.isEmpty) return;
  final uri = Uri.tryParse(url);
  if (uri == null) return;
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开链接: $url')));
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开链接失败: $e')));
    }
  }
}

String bytesToHexStr(dynamic value) {
  if (value is List) {
    return value.map((b) => '0x${(b as num).toInt().toRadixString(16).padLeft(2, '0').toUpperCase()}').join(', ');
  }
  if (value is String) return value;
  return '';
}

List<int>? hexStrToBytesOrNull(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return <int>[];
  final parts = trimmed.split(RegExp(r'[,\s]+')).where((p) => p.isNotEmpty).toList();
  final result = <int>[];
  for (final part in parts) {
    var token = part.trim();
    if (token.toLowerCase().startsWith('0x')) token = token.substring(2);
    final v = int.tryParse(token, radix: 16);
    if (v == null || v < 0 || v > 255) return null;
    result.add(v);
  }
  return result;
}

class SectionCard extends StatelessWidget {
  final String title;
  final Widget child;
  final bool initiallyExpanded;

  const SectionCard({
    super.key,
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
          children: [child],
        ),
      ),
    );
  }
}

class ConfigTextField extends StatefulWidget {
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final String? helper;

  /// 对应 PC 的 placeholder：仅当输入框为空时以灰色占位文本显示，已填写后隐藏
  final String? placeholder;
  final bool obscure;
  final bool multiline;
  final bool digitsOnly;
  final bool enabled;
  final Widget? action;
  final TextInputType? keyboardType;

  const ConfigTextField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.helper,
    this.placeholder,
    this.obscure = false,
    this.multiline = false,
    this.digitsOnly = false,
    this.enabled = true,
    this.action,
    this.keyboardType,
  });

  @override
  State<ConfigTextField> createState() => _ConfigTextFieldState();
}

class _ConfigTextFieldState extends State<ConfigTextField> {
  late final TextEditingController _controller;
  late bool _obscureText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _obscureText = widget.obscure;
  }

  @override
  void didUpdateWidget(covariant ConfigTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: _controller,
      enabled: widget.enabled,
      obscureText: widget.obscure && _obscureText,
      maxLines: widget.multiline ? 4 : 1,
      minLines: widget.multiline ? 2 : 1,
      keyboardType: widget.keyboardType ?? (widget.multiline ? TextInputType.multiline : null),
      inputFormatters: widget.digitsOnly ? [FilteringTextInputFormatter.digitsOnly] : null,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        labelText: widget.label.isEmpty ? null : widget.label,
        helperText: widget.helper,
        helperMaxLines: 5,
        hintText: widget.placeholder,
        hintMaxLines: widget.multiline ? 4 : 2,
        hintStyle: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38),
          fontWeight: FontWeight.normal,
        ),
        // 有 placeholder 时让标签始终浮在边框上沿，空值时输入区就能看到灰色占位文本
        floatingLabelBehavior: (widget.placeholder ?? '').isEmpty
            ? null
            : FloatingLabelBehavior.always,
        border: const OutlineInputBorder(),
        isDense: true,
        suffixIcon: widget.obscure
            ? IconButton(
                icon: Icon(_obscureText ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _obscureText = !_obscureText),
              )
            : null,
      ),
    );
    if (widget.action == null) {
      return Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), child: field);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: field),
          const SizedBox(width: 6),
          widget.action!,
        ],
      ),
    );
  }
}

class ConfigNumberField extends StatefulWidget {
  final String label;
  final num value;
  final ValueChanged<num> onChanged;
  final bool isInt;
  final num? min;
  final num? max;
  final String? helper;

  const ConfigNumberField({
    super.key,
    this.label = '',
    required this.value,
    required this.onChanged,
    this.isInt = true,
    this.min,
    this.max,
    this.helper,
  });

  @override
  State<ConfigNumberField> createState() => _ConfigNumberFieldState();
}

class _ConfigNumberFieldState extends State<ConfigNumberField> {
  late final TextEditingController _controller;

  String _format(num v) => widget.isInt ? v.toInt().toString() : v.toString();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _format(widget.value));
  }

  @override
  void didUpdateWidget(covariant ConfigNumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final formatted = _format(widget.value);
    if (formatted != _controller.text) {
      _controller.text = formatted;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleChanged(String text) {
    num? parsed;
    if (widget.isInt) {
      parsed = int.tryParse(text);
    } else {
      parsed = double.tryParse(text);
    }
    if (parsed == null) return;
    num value = parsed;
    if (widget.min != null && value < widget.min!) value = widget.min!;
    if (widget.max != null && value > widget.max!) value = widget.max!;
    widget.onChanged(widget.isInt ? value.toInt() : value);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: TextField(
        controller: _controller,
        keyboardType: TextInputType.numberWithOptions(decimal: !widget.isInt, signed: true),
        onChanged: _handleChanged,
        decoration: InputDecoration(
          labelText: widget.label.isEmpty ? null : widget.label,
          helperText: widget.helper,
          helperMaxLines: 4,
          border: const OutlineInputBorder(),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        ),
      ),
    );
  }
}

class ConfigNumberRow extends StatelessWidget {
  final String label;
  final num value;
  final ValueChanged<num> onChanged;
  final num? min;
  final num? max;
  final bool isInt;

  const ConfigNumberRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max,
    this.isInt = true,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
          SizedBox(
            width: 92,
            child: ConfigNumberField(
              value: value,
              isInt: isInt,
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class ConfigSwitchTile extends StatelessWidget {
  final String label;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  const ConfigSwitchTile({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
      value: value,
      onChanged: enabled ? onChanged : null,
    );
  }
}

class ConfigDropdownField<T> extends StatelessWidget {
  final String label;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  final String? helper;

  const ConfigDropdownField({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    this.helper,
  });

  @override
  Widget build(BuildContext context) {
    final hasValue = value != null && items.any((item) => item.value == value);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 4,
          border: const OutlineInputBorder(),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: hasValue ? value : null,
            isExpanded: true,
            items: items,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }
}

class InfoNote extends StatelessWidget {
  final String text;
  final Color? color;

  const InfoNote(this.text, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
          height: 1.4,
        ),
      ),
    );
  }
}

class RoleSelectorWidget extends StatefulWidget {
  final List<dynamic> servers;
  final String serverId;
  final String roleId;
  final ValueChanged<String> onServerChanged;
  final ValueChanged<String> onRoleIdChanged;
  final Future<List<dynamic>> Function(String serverId) onQueryRoles;
  final String ctx;

  const RoleSelectorWidget({
    super.key,
    required this.servers,
    required this.serverId,
    required this.roleId,
    required this.onServerChanged,
    required this.onRoleIdChanged,
    required this.onQueryRoles,
    required this.ctx,
  });

  @override
  State<RoleSelectorWidget> createState() => _RoleSelectorWidgetState();
}

class _RoleSelectorWidgetState extends State<RoleSelectorWidget> {
  bool _loading = false;
  List<dynamic> _roles = [];
  String? _message;

  Future<void> _query() async {
    if (widget.serverId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('请先选择${widget.ctx}服务器')),
      );
      return;
    }
    setState(() {
      _loading = true;
      _message = null;
      _roles = [];
    });
    try {
      final roles = await widget.onQueryRoles(widget.serverId);
      if (!mounted) return;
      setState(() {
        _roles = roles;
        _message = roles.isEmpty ? '未查到角色信息，请确认区服正确或先完成登录' : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _message = '查询角色失败: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final serverItems = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: '', child: Text('（默认：使用道聚城绑定角色）')),
    ];
    for (final raw in widget.servers) {
      final m = asJsonMap(raw);
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty) continue;
      final name = '${m['name'] ?? ''}';
      final area = '${m['area_name'] ?? ''}';
      serverItems.add(DropdownMenuItem(value: id, child: Text(area.isEmpty ? name : '$name（$area）')));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConfigDropdownField<String>(
          label: '${widget.ctx}区服',
          value: widget.serverId,
          items: serverItems,
          onChanged: (v) {
            widget.onServerChanged(v ?? '');
            setState(() {
              _roles = [];
              _message = null;
            });
          },
        ),
        ConfigTextField(
          label: '${widget.ctx}角色ID',
          value: widget.roleId,
          digitsOnly: true,
          placeholder: '角色ID（不是角色名称），形如 1282822，可点击下面按钮查询后选择',
          onChanged: widget.onRoleIdChanged,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _loading ? null : _query,
                  icon: _loading
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.search),
                  label: Text(_loading ? '查询中...' : '查询角色（需要登录）'),
                ),
              ),
            ],
          ),
        ),
        if (_roles.isNotEmpty)
          ConfigDropdownField<String>(
            label: '选择${widget.ctx}角色',
            value: null,
            items: _roles.map((raw) {
              final role = asJsonMap(raw);
              final roleId = '${role['roleid'] ?? ''}';
              return DropdownMenuItem(
                value: roleId,
                child: Text(
                  '${role['rolename'] ?? ''}（${role['force_name'] ?? ''} Lv.${role['level'] ?? ''}）',
                  overflow: TextOverflow.ellipsis,
                ),
              );
            }).toList(),
            onChanged: (v) {
              if (v != null) widget.onRoleIdChanged(v);
            },
          ),
        if (_message != null) InfoNote(_message!, color: Colors.redAccent),
      ],
    );
  }
}
