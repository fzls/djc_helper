import 'package:flutter/material.dart';

/// 主框架底部操作条（位于底部「配置 / 运行·日志」标签之上，两个 Tab 共用）：
/// - 未运行：[保存配置] [保存并运行]（与配置页原按钮同高同宽）；
/// - 运行中：左键原位变为红色 [停止运行]，右键禁用显示 [运行中...]，方便单手原地停止。
class SaveRunBottomBar extends StatelessWidget {
  final bool running;
  final bool busy;

  /// 配置页有未保存修改时，在按钮行上方显示一条「放弃修改」提示条
  final bool dirty;
  final VoidCallback? onSave;
  final VoidCallback? onSaveAndRun;
  final VoidCallback? onStop;
  final VoidCallback? onDiscard;

  const SaveRunBottomBar({
    super.key,
    required this.running,
    this.busy = false,
    this.dirty = false,
    this.onSave,
    this.onSaveAndRun,
    this.onStop,
    this.onDiscard,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final disabled = busy;
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dirty && !running && onDiscard != null)
              Container(
                width: double.infinity,
                color: colorScheme.errorContainer.withValues(alpha: 0.55),
                padding: const EdgeInsets.only(left: 12, right: 4),
                child: Row(
                  children: [
                    Icon(Icons.edit_note,
                        size: 16, color: colorScheme.onErrorContainer),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '有未保存的配置修改',
                        style: TextStyle(
                            fontSize: 12, color: colorScheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor: colorScheme.error,
                      ),
                      onPressed: onDiscard,
                      child: const Text('放弃修改', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: running
                        ? FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: colorScheme.error,
                              foregroundColor: colorScheme.onError,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: onStop,
                            icon: const Icon(Icons.stop_circle_outlined,
                                size: 18),
                            label: const Text('停止运行',
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          )
                        : OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: disabled ? null : onSave,
                            icon: const Icon(Icons.save_outlined, size: 18),
                            label: Text(busy ? '保存中...' : '保存配置',
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: running
                        ? FilledButton.icon(
                            style: FilledButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: null,
                            icon: const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            label: const Text('运行中...',
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          )
                        : FilledButton.icon(
                            style: FilledButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: disabled ? null : onSaveAndRun,
                            icon: busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.play_circle_outline,
                                    size: 18),
                            label: Text(busy ? '保存中...' : '保存并运行',
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
