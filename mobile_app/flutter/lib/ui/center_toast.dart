import 'dart:async';

import 'package:flutter/material.dart';

OverlayEntry? _activeEntry;
Timer? _activeTimer;

/// 屏幕正中间短暂浮出的轻提示（不遮挡底部按钮、不拦截触摸、不进入弹窗栈）。
void showCenterToast(
  BuildContext context,
  String message, {
  Duration duration = const Duration(milliseconds: 1800),
}) {
  final overlay = Overlay.of(context, rootOverlay: true);
  _activeTimer?.cancel();
  _activeEntry?.remove();
  _activeEntry = null;

  final entry = OverlayEntry(
    builder: (ctx) => Positioned.fill(
      child: IgnorePointer(
        child: Center(
          child: Material(
            color: Colors.transparent,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 320),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  decoration: TextDecoration.none,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  _activeEntry = entry;
  overlay.insert(entry);
  _activeTimer = Timer(duration, () {
    if (_activeEntry == entry) {
      entry.remove();
      _activeEntry = null;
    }
  });
}
