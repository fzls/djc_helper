/// 定时任务的展示文案（与「其他功能 → 后台运行与定时」列表保持一致）。
String formatScheduleLabel(Map<String, dynamic> schedule) {
  final hour =
      ((schedule['hour'] as num?)?.toInt() ?? 0).toString().padLeft(2, '0');
  final minute =
      ((schedule['minute'] as num?)?.toInt() ?? 0).toString().padLeft(2, '0');
  final days = ((schedule['weekdays'] as List?) ?? const [])
      .map((e) => (e as num).toInt())
      .toSet();
  String dayText;
  if (days.isEmpty || days.length == 7) {
    dayText = '每天';
  } else {
    const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final sorted = days.where((d) => d >= 1 && d <= 7).toList()..sort();
    dayText = sorted.map((d) => names[d - 1]).join('、');
    if (dayText.isEmpty) dayText = '每天';
  }
  return '$dayText $hour:$minute';
}
