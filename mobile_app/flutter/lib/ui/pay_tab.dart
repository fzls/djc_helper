import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/python_runtime.dart';
import 'config_widgets.dart';

class PayTab extends StatefulWidget {
  final PythonRuntime runtime;
  final JsonMap raw;
  final JsonMap meta;

  const PayTab({super.key, required this.runtime, required this.raw, required this.meta});

  @override
  State<PayTab> createState() => _PayTabState();
}

class _PayTabState extends State<PayTab> {
  final _cardCtrl = TextEditingController();
  final _secretCtrl = TextEditingController();
  final _qqCardCtrl = TextEditingController();
  final _gameQqsCardCtrl = TextEditingController();
  final _recommenderCardCtrl = TextEditingController();
  final _qqDirectCtrl = TextEditingController();
  final _gameQqsDirectCtrl = TextEditingController();
  final _recommenderDirectCtrl = TextEditingController();

  bool _showCardSecret = false;
  bool _obscureSecret = true;
  String _payItem = '';
  String _payType = '';
  bool _payingCard = false;
  bool _payingDirect = false;
  bool _buyInfoLoading = false;
  String _dlcInfo = '';
  String _monthlyPayInfo = '';
  String _buyInfoError = '';

  JsonMap get _pay => asJsonMap(widget.meta['pay']);
  bool get _enableCardSecret => _pay['enableCardSecret'] == true;
  bool get _enablePayDirectly => _pay['enablePayDirectly'] == true;
  bool get _enableRecommendReward => _pay['enableRecommendReward'] != false;

  List<String> get _itemNames => ((_pay['items'] as List?) ?? const []).map((e) => '$e').toList();
  List<String> get _typeNames => ((_pay['types'] as List?) ?? const []).map((e) => '$e').toList();
  Map<String, dynamic> get _itemMoney => asJsonMap(_pay['itemMoney']);
  List<String> get _maintainingTypes => ((_pay['maintainingTypes'] as List?) ?? const []).map((e) => '$e').toList();

  String get _defaultAccount => '${widget.meta['defaultAccount'] ?? '123456789'}';

  @override
  void initState() {
    super.initState();
    final itemNames = _itemNames;
    _payItem = itemNames.isNotEmpty ? itemNames.first : '';
    final typeNames = _typeNames;
    _payType = typeNames.isNotEmpty ? typeNames.first : '';
    if (!_enableCardSecret) {
      _showCardSecret = false;
    } else if (!_enablePayDirectly) {
      _showCardSecret = true;
    } else {
      _showCardSecret = _pay['showCardSecretFirst'] == true;
    }
    final defaultQQ = _findDefaultQQ();
    if (defaultQQ.isNotEmpty) {
      _qqCardCtrl.text = defaultQQ;
      _qqDirectCtrl.text = defaultQQ;
    }
  }

  @override
  void dispose() {
    _cardCtrl.dispose();
    _secretCtrl.dispose();
    _qqCardCtrl.dispose();
    _gameQqsCardCtrl.dispose();
    _recommenderCardCtrl.dispose();
    _qqDirectCtrl.dispose();
    _gameQqsDirectCtrl.dispose();
    _recommenderDirectCtrl.dispose();
    super.dispose();
  }

  String _findDefaultQQ() {
    final accounts = ensureList(widget.raw, 'account_configs');
    for (final rawAcc in accounts) {
      final acc = asJsonMap(rawAcc);
      final ai = asJsonMap(acc['account_info']);
      final account = '${ai['account'] ?? ''}';
      if (account.isNotEmpty && account != _defaultAccount) return account;
    }
    return '';
  }

  bool _isValidQQ(String qq) => RegExp(r'^\d+$').hasMatch(qq);

  List<String> _parseQqs(String text) {
    final trimmed = text.trim().replaceAll(RegExp(r'^[,\s]+|[,\s]+$'), '');
    if (trimmed.isEmpty) return <String>[];
    return trimmed.split(',').map((e) => e.trim()).toList();
  }

  String? _checkQqs(String qq, List<String> gameQqs, String recommenderQQ) {
    for (final q in [qq, ...gameQqs]) {
      if (!_isValidQQ(q)) return '无效的QQ：$q';
    }
    if (gameQqs.length > 5) {
      return '最多五个QQ哦，如果有更多QQ，建议用配置工具添加多个账号一起使用（任意一个有权限就可以），无需全部填写~';
    }
    if (recommenderQQ.isNotEmpty) {
      if (!_isValidQQ(recommenderQQ)) return '推荐人QQ不是有效的QQ：$recommenderQQ';
      if (recommenderQQ == qq) return '推荐人QQ不能与当前主QQ一样：$recommenderQQ';
    }
    return null;
  }

  Future<bool> _checkMainQqInLocal(String mainQQ) async {
    final localQqs = <String>[];
    for (final rawAcc in ensureList(widget.raw, 'account_configs')) {
      final acc = asJsonMap(rawAcc);
      final ai = asJsonMap(acc['account_info']);
      final account = '${ai['account'] ?? ''}';
      if (account.isNotEmpty && account != _defaultAccount && _isValidQQ(account)) {
        localQqs.add(account);
      }
    }
    if (localQqs.isEmpty || localQqs.contains(mainQQ)) return true;
    for (var i = 1; i <= 3; i++) {
      final ok = await showConfirmDialog(
        context,
        title: '友情提示',
        text: '[$i/3] 你当前填写的主QQ并不在本地配置的QQ列表中，请确认这是你预期的行为，而不是手误填错了~\n\n'
            '当前填写主QQ：$mainQQ\n本地QQ列表：${localQqs.join(', ')}\n',
        confirmCountdown: 3,
      );
      if (!ok) return false;
    }
    return true;
  }

  Future<bool> _confirmBuyAutoUpdater() async {
    for (var i = 1; i <= 3; i++) {
      final ok = await showConfirmDialog(
        context,
        title: '友情提示',
        text: '[$i/3] 重要的事情说3遍\n\n'
            '自动更新DLC的唯一作用仅仅是【自动更新】，不会给你带来付费活动的使用资格的哦，'
            '请确认你想要购买的是这个功能后再点击【确认】按钮进行购买-。-',
        confirmCountdown: 3,
      );
      if (!ok) return false;
    }
    return showConfirmDialog(
      context,
      title: '友情提示',
      text: '自动更新DLC只需购买一次，请确认从未购买过后再点击【确认】按钮进行购买',
      confirmCountdown: 3,
    );
  }

  Future<void> _openPurchaseUrl(String kind) async {
    try {
      final res = asJsonMap(await widget.runtime.call('pay.purchaseUrl', {'kind': kind}));
      if (res['ok'] == true) {
        await openExternalUrl(context, '${res['url'] ?? ''}');
      } else if (mounted) {
        await showMessageDialog(context, '${res['title'] ?? '提示'}', '${res['message'] ?? ''}');
      }
    } catch (e) {
      if (mounted) await showMessageDialog(context, '出错了', '$e');
    }
  }

  Future<void> _payByCard() async {
    if (_payingCard) return;
    final card = _cardCtrl.text.trim();
    final secret = _secretCtrl.text.trim();
    final qq = _qqCardCtrl.text.trim();
    final gameQqs = _parseQqs(_gameQqsCardCtrl.text);
    final recommenderQQ = _recommenderCardCtrl.text.trim();

    if (card.split('-').length != 3) {
      await showMessageDialog(context, '出错了', '无效的卡号');
      return;
    }
    if (secret.length != 32) {
      await showMessageDialog(context, '出错了', '无效的卡密');
      return;
    }
    final qqError = _checkQqs(qq, gameQqs, recommenderQQ);
    if (qqError != null) {
      await showMessageDialog(context, '出错了', qqError);
      return;
    }
    final confirmed = await showConfirmDialog(
      context,
      title: '请确认账号信息',
      text: '请确认输入的账号信息是否无误，避免充错账号~\n\n'
          '主QQ：$qq\n'
          '其他QQ列表：${gameQqs.isEmpty ? '无' : '\n${gameQqs.map((e) => '\t$e').join('\n')}'}\n'
          '推荐人QQ：${recommenderQQ.isEmpty ? '无' : recommenderQQ}\n',
      confirmCountdown: 3,
    );
    if (!confirmed) return;
    if (!await _checkMainQqInLocal(qq)) return;
    if (!mounted) return;

    setState(() => _payingCard = true);
    try {
      final res = asJsonMap(await widget.runtime.call('pay.buyByCard', {
        'card': card,
        'secret': secret,
        'qq': qq,
        'gameQqs': gameQqs,
        'recommenderQq': recommenderQQ,
      }));
      if (!mounted) return;
      if (res['ok'] == true) {
        await showMessageDialog(context, '${res['title'] ?? '处理成功'}', '${res['message'] ?? ''}');
        final extra = '${res['extra_message'] ?? ''}';
        if (extra.isNotEmpty && mounted) {
          await showMessageDialog(context, '提示', extra);
        }
        _cardCtrl.clear();
        _secretCtrl.clear();
      } else {
        await showMessageDialog(context, '${res['title'] ?? '使用失败'}', '${res['message'] ?? ''}');
      }
    } catch (e) {
      if (mounted) await showMessageDialog(context, '出错了', '$e');
    } finally {
      if (mounted) setState(() => _payingCard = false);
    }
  }

  Future<void> _payDirectly() async {
    if (_payingDirect) return;
    final qq = _qqDirectCtrl.text.trim();
    final gameQqs = _parseQqs(_gameQqsDirectCtrl.text);
    final recommenderQQ = _recommenderDirectCtrl.text.trim();
    final itemName = _payItem;
    final payTypeName = _payType;
    if (itemName.isEmpty || payTypeName.isEmpty) {
      await showMessageDialog(context, '出错了', '请先选择付费内容和付款方式');
      return;
    }
    if (_maintainingTypes.contains(payTypeName)) {
      final others = _typeNames.where((t) => !_maintainingTypes.contains(t)).join('或者');
      await showMessageDialog(
        context,
        '提示',
        '支付网站的 $payTypeName 渠道暂时在维护中，请选择 $others 进行支付\n\n'
            '若卡密网站的 $payTypeName 渠道可用，可以在那边下单后再使用卡密~',
      );
      return;
    }
    final qqError = _checkQqs(qq, gameQqs, recommenderQQ);
    if (qqError != null) {
      await showMessageDialog(context, '出错了', qqError);
      return;
    }
    final money = _itemMoney[itemName];
    final confirmed = await showConfirmDialog(
      context,
      title: '请确认购买信息',
      text: '请确认输入的购买信息是否无误，避免充错账号~\n\n'
          '主QQ：$qq\n'
          '其他QQ列表：${gameQqs.isEmpty ? '无' : '\n${gameQqs.map((e) => '\t$e').join('\n')}'}\n'
          '推荐人QQ：${recommenderQQ.isEmpty ? '无' : recommenderQQ}\n\n'
          '付费内容：$itemName\n'
          '付款方式：$payTypeName\n'
          '总计金额：$money 元\n',
      confirmCountdown: 3,
    );
    if (!confirmed) return;
    if (!await _checkMainQqInLocal(qq)) return;
    if (itemName == '自动更新DLC' && !await _confirmBuyAutoUpdater()) return;
    if (!mounted) return;

    setState(() => _payingDirect = true);
    try {
      final res = asJsonMap(await widget.runtime.call('pay.submitOrder', {
        'itemName': itemName,
        'payTypeName': payTypeName,
        'qq': qq,
        'gameQqs': gameQqs,
        'recommenderQq': recommenderQQ,
      }));
      if (!mounted) return;
      if (res['ok'] == true) {
        _qqDirectCtrl.clear();
        _gameQqsDirectCtrl.clear();
        _recommenderDirectCtrl.clear();
        final orderUrl = '${res['order_url'] ?? ''}';
        if (orderUrl.isNotEmpty) {
          await openExternalUrl(context, orderUrl);
        } else {
          await showMessageDialog(context, '处理成功', '${res['message'] ?? '下单成功'}');
        }
      } else {
        await showMessageDialog(context, '${res['title'] ?? '使用失败'}', '${res['message'] ?? ''}');
      }
    } catch (e) {
      if (mounted) await showMessageDialog(context, '出错了', '$e');
    } finally {
      if (mounted) setState(() => _payingDirect = false);
    }
  }

  Future<void> _queryBuyInfo() async {
    if (_buyInfoLoading) return;
    setState(() {
      _buyInfoLoading = true;
      _buyInfoError = '';
    });
    try {
      final res = asJsonMap(await widget.runtime.call('pay.buyInfo'));
      if (!mounted) return;
      setState(() {
        _dlcInfo = '${res['dlc_info'] ?? ''}';
        _monthlyPayInfo = '${res['monthly_pay_info'] ?? ''}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _buyInfoError = '$e');
    } finally {
      if (mounted) setState(() => _buyInfoLoading = false);
    }
  }

  Future<void> _showAlipayRedpacket() async {
    final images = <String>[
      'assets/alipay_redpacket_1.jpg',
      'assets/alipay_redpacket_2.jpg',
    ];
    final asset = images[Random().nextInt(images.length)];
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Expanded(child: Text('支付宝红包活动', style: TextStyle(fontWeight: FontWeight.bold))),
                  IconButton(onPressed: () => Navigator.of(ctx).pop(), icon: const Icon(Icons.close)),
                ],
              ),
            ),
            Flexible(
              child: InteractiveViewer(
                child: Image.asset(
                  asset,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('红包图片资源缺失'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? helper,
    String? placeholder,
    bool digitsOnly = false,
    bool obscure = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: TextField(
        controller: controller,
        obscureText: obscure && _obscureSecret,
        keyboardType: digitsOnly ? TextInputType.number : null,
        inputFormatters: digitsOnly ? [FilteringTextInputFormatter.digitsOnly] : null,
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 4,
          hintText: placeholder,
          hintMaxLines: 2,
          hintStyle: TextStyle(
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38),
            fontWeight: FontWeight.normal,
          ),
          floatingLabelBehavior: (placeholder ?? '').isEmpty
              ? null
              : FloatingLabelBehavior.always,
          border: const OutlineInputBorder(),
          isDense: true,
          suffixIcon: obscure
              ? IconButton(
                  icon: Icon(_obscureSecret ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                )
              : null,
        ),
      ),
    );
  }

  Widget _buildCardSecretSection() {
    return SectionCard(
      title: '使用卡密(点击展开)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _field(
            _cardCtrl,
            '卡号',
            placeholder: '填入在卡密网站付款后得到的卡号，形如 auto_update-20210313133230-00001',
          ),
          _field(
            _secretCtrl,
            '卡密',
            obscure: true,
            placeholder: '填入在卡密网站付款后得到的密码，形如 BF8h0y1Zcb8ukY6rsn5YFhkh0Nbe9hit',
          ),
          _field(_qqCardCtrl, '主QQ', placeholder: '形如 1234567', digitsOnly: true),
          _field(
            _gameQqsCardCtrl,
            '其他要使用的QQ（新增）',
            placeholder: '最多5个，使用英文逗号分隔，形如 123,456,789,12,13',
          ),
          if (_enableRecommendReward)
            _field(
              _recommenderCardCtrl,
              '推荐人QQ（若有可填写）',
              placeholder: '完成首次购买按月付费时，推荐人将会获得一个月的小助手使用时长作为奖励',
              digitsOnly: true,
            ),
          Padding(
            padding: const EdgeInsets.all(6),
            child: FilledButton(
              onPressed: _payingCard ? null : _payByCard,
              child: Text(_payingCard ? '提交中...' : '使用卡密购买对应服务（二十分钟内生效）'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDirectSection() {
    final itemNames = _itemNames;
    final typeNames = _typeNames;
    final money = _itemMoney[_payItem];
    return SectionCard(
      title: '购买付费内容(点击展开)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _field(_qqDirectCtrl, '主QQ', placeholder: '形如 1234567', digitsOnly: true),
          _field(
            _gameQqsDirectCtrl,
            '其他要使用的QQ（新增）',
            placeholder: '最多5个，使用英文逗号分隔，形如 123,456,789,12,13',
          ),
          if (_enableRecommendReward)
            _field(
              _recommenderDirectCtrl,
              '推荐人QQ（若有可填写）',
              placeholder: '完成首次购买按月付费时，推荐人将会获得一个月的小助手使用时长作为奖励',
              digitsOnly: true,
            ),
          const Divider(),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Text('付费内容', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: itemNames
                  .map((name) => ChoiceChip(
                        label: Text(name),
                        selected: _payItem == name,
                        onSelected: (_) => setState(() => _payItem = name),
                      ))
                  .toList(),
            ),
          ),
          const Divider(),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Text('付款方式', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: typeNames
                  .map((name) => ChoiceChip(
                        label: Text(_maintainingTypes.contains(name) ? '$name（维护中）' : name),
                        selected: _payType == name,
                        onSelected: (_) => setState(() => _payType = name),
                      ))
                  .toList(),
            ),
          ),
          if (money != null)
            InfoNote('当前选择：$_payItem / $_payType，总计金额：$money 元'),
          Padding(
            padding: const EdgeInsets.all(6),
            child: FilledButton(
              onPressed: _payingDirect ? null : _payDirectly,
              child: Text(_payingDirect ? '提交中...' : '购买对应服务（点击后会跳转到付费页面，扫码支付即可，二十分钟内生效）'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final guideUrl = '${asJsonMap(widget.meta['externalLinks'])['payGuide'] ?? ''}';
    final cardSectionVisible = _enableCardSecret && _showCardSecret;
    final directSectionVisible = _enablePayDirectly && !_showCardSecret;
    return ListView(
      padding: const EdgeInsets.only(top: 6, bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(
            children: [
              OutlinedButton.icon(
                onPressed: () => openExternalUrl(context, guideUrl),
                icon: const Icon(Icons.menu_book, size: 18),
                label: const Text('查看付费指引'),
              ),
              const Spacer(),
              if (_enableCardSecret && _enablePayDirectly)
                TextButton(
                  onPressed: () => setState(() => _showCardSecret = !_showCardSecret),
                  child: Text(_showCardSecret ? '隐藏原来的卡密支付界面' : '显示原来的卡密支付界面'),
                ),
            ],
          ),
        ),
        if (cardSectionVisible)
          SectionCard(
          title: '购买卡密',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: OutlinedButton(
                  onPressed: () async {
                    if (!await _confirmBuyAutoUpdater()) return;
                    if (!mounted) return;
                    await _openPurchaseUrl('dlc');
                  },
                  child: const Text('购买自动更新DLC的卡密'),
                ),
              ),
              const InfoNote('10.24元，一次性付费，永久激活自动更新功能，详情可见付费指引'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: OutlinedButton(
                  onPressed: () => _openPurchaseUrl('month'),
                  child: const Text('购买按月付费的卡密'),
                ),
              ),
              const InfoNote('5元/月（31天），付费生效期间可以激活短期活动，可从付费信息查询中查看付费情况，详情可见付费指引'),
            ],
          ),
        ),
        if (cardSectionVisible) _buildCardSecretSection(),
        if (directSectionVisible) _buildDirectSection(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: OutlinedButton.icon(
            onPressed: _showAlipayRedpacket,
            icon: const Icon(Icons.qr_code_2),
            label: const Text('领取支付宝小红包（若使用支付宝支付可以先扫码领一下）'),
          ),
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Text('查询信息', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: FilledButton.icon(
            onPressed: _buyInfoLoading ? null : _queryBuyInfo,
            icon: _buyInfoLoading
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.search),
            label: Text(_buyInfoLoading ? '查询中，请耐心等候...' : '显示付费相关信息'),
          ),
        ),
        if (_buyInfoError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text('查询失败：$_buyInfoError', style: const TextStyle(color: Colors.redAccent)),
          ),
        if (_dlcInfo.isNotEmpty)
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                _dlcInfo,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          ),
        if (_monthlyPayInfo.isNotEmpty)
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                _monthlyPayInfo,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ),
      ],
    );
  }
}
