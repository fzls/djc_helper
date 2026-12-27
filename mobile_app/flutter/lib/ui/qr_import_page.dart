import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// 使用相机扫描电脑配置工具显示的配置二维码。
class QrImportPage extends StatefulWidget {
  const QrImportPage({super.key});

  @override
  State<QrImportPage> createState() => _QrImportPageState();
}

class _QrImportPageState extends State<QrImportPage> {
  late final MobileScannerController _controller;
  bool _handled = false;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      formats: const [BarcodeFormat.qrCode],
      detectionSpeed: DetectionSpeed.noDuplicates,
      autoStart: true,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final value = (barcode.rawValue ?? '').trim();
      if (value.isNotEmpty) {
        _handled = true;
        _controller.stop();
        if (mounted) {
          Navigator.of(context).pop(value);
        }
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('扫描电脑配置二维码')),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.no_photography_outlined, size: 56, color: Colors.grey),
                    const SizedBox(height: 12),
                    const Text('无法使用相机', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 6),
                    Text(
                      '$error',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '请在系统设置中允许本应用使用相机，或让电脑配置工具使用较小的配置直接生成二维码。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black26,
                border: Border.all(color: Colors.white70, width: 2),
              ),
              margin: const EdgeInsets.symmetric(horizontal: 36, vertical: 150),
              child: const Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    '将电脑配置工具显示的二维码放入框内，识别后会自动返回并确认导入',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: 13, shadows: [Shadow(blurRadius: 4, color: Colors.black)]),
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
