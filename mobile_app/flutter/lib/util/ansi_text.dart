import 'package:flutter/material.dart';

/// 一套与当前主题亮度匹配的 ANSI 配色。
class AnsiTheme {
  final Color background;
  final Color foreground;
  final List<Color> standard;
  final List<Color> bright;
  final Map<String, Color> levelColors;

  const AnsiTheme({
    required this.background,
    required this.foreground,
    required this.standard,
    required this.bright,
    required this.levelColors,
  });
}

/// 日志页的 ANSI SGR 解析与配色：浅色主题用深色文字保证可读，深色主题用亮色终端配色。
class AnsiPalette {
  static const AnsiTheme light = AnsiTheme(
    background: Color(0xFFF7F8FA),
    foreground: Color(0xFF1F2328),
    standard: <Color>[
      Color(0xFF24292F), // 黑
      Color(0xFFCF222E), // 红
      Color(0xFF116329), // 绿
      Color(0xFF7D4E00), // 黄
      Color(0xFF0550AE), // 蓝
      Color(0xFF8250DF), // 紫
      Color(0xFF1B7C83), // 青
      Color(0xFF6E7781), // 白
    ],
    bright: <Color>[
      Color(0xFF57606A),
      Color(0xFFA40E26),
      Color(0xFF1A7F37),
      Color(0xFF953800),
      Color(0xFF0969DA),
      Color(0xFFA475F9),
      Color(0xFF3192A0),
      Color(0xFF8C959F),
    ],
    levelColors: <String, Color>{
      'DEBUG': Color(0xFF1B7C83),
      'INFO': Color(0xFF1A7F37),
      'WARN': Color(0xFF9A6700),
      'WARNING': Color(0xFF9A6700),
      'ERROR': Color(0xFFCF222E),
      'CRITICAL': Color(0xFFCF222E),
      'PRINT': Color(0xFF6E7781),
    },
  );

  static const AnsiTheme dark = AnsiTheme(
    background: Color(0xFF0C0C0C),
    foreground: Color(0xFFCCCCCC),
    standard: <Color>[
      Color(0xFF0C0C0C), // 黑
      Color(0xFFC50F1F), // 红
      Color(0xFF13A10E), // 绿
      Color(0xFFC19C00), // 黄
      Color(0xFF0037DA), // 蓝
      Color(0xFF881798), // 紫
      Color(0xFF3A96DD), // 青
      Color(0xFFCCCCCC), // 白
    ],
    bright: <Color>[
      Color(0xFF767676),
      Color(0xFFE74856),
      Color(0xFF16C60C),
      Color(0xFFF9F1A5),
      Color(0xFF3B78FF),
      Color(0xFFB4009E),
      Color(0xFF61D6D6),
      Color(0xFFF2F2F2),
    ],
    levelColors: <String, Color>{
      'DEBUG': Color(0xFF61D6D6),
      'INFO': Color(0xFF16C60C),
      'WARN': Color(0xFFF9F1A5),
      'WARNING': Color(0xFFF9F1A5),
      'ERROR': Color(0xFFE74856),
      'CRITICAL': Color(0xFFE74856),
      'PRINT': Color(0xFF9E9E9E),
    },
  );

  static AnsiTheme forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;
}

final RegExp _ansiSgrPattern = RegExp(r'\x1B\[([0-9;]*)m');
final RegExp _levelPrefixPattern =
    RegExp(r'^\[(DEBUG|INFO|WARN|WARNING|ERROR|CRITICAL|PRINT)\]\s?');

TextStyle _baseStyleFor(AnsiTheme theme) => TextStyle(
      fontSize: 12,
      fontFamily: 'monospace',
      color: theme.foreground,
      height: 1.25,
    );

String stripAnsi(String text) => text.replaceAll(_ansiSgrPattern, '');

int _channel(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

Color _ansi256Color(int n, AnsiTheme theme) {
  if (n < 0) n = 0;
  if (n > 255) n = 255;
  if (n < 8) return theme.standard[n];
  if (n < 16) return theme.bright[n - 8];
  if (n < 232) {
    final idx = n - 16;
    final r = idx ~/ 36;
    final g = (idx % 36) ~/ 6;
    final b = idx % 6;
    int component(int c) => c == 0 ? 0 : 55 + c * 40;
    return Color.fromARGB(255, component(r), component(g), component(b));
  }
  final gray = 8 + (n - 232) * 10;
  return Color.fromARGB(255, gray, gray, gray);
}

TextStyle _styleFor({
  required Color? fg,
  required Color? bg,
  required bool bold,
  required bool dim,
  required TextStyle baseStyle,
  required AnsiTheme theme,
}) {
  var color = fg;
  if (bold && color != null) {
    final idx = theme.standard.indexOf(color);
    if (idx >= 0) color = theme.bright[idx];
  }
  if (dim && color != null) {
    color = Color.lerp(color, theme.background, 0.35);
  }
  return baseStyle.copyWith(
    color: color ?? theme.foreground,
    backgroundColor: bg,
    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
  );
}

/// 把带 ANSI SGR 转义序列的文本解析为可着色渲染的 [TextSpan] 列表。
List<InlineSpan> parseAnsi(
  String text, {
  AnsiTheme theme = AnsiPalette.light,
  TextStyle? baseStyle,
}) {
  final resolvedBase = baseStyle ?? _baseStyleFor(theme);
  final spans = <InlineSpan>[];
  final buf = StringBuffer();
  Color? fg;
  Color? bg;
  bool bold = false;
  bool dim = false;

  void flush() {
    if (buf.isEmpty) return;
    spans.add(TextSpan(
      text: buf.toString(),
      style: _styleFor(
          fg: fg,
          bg: bg,
          bold: bold,
          dim: dim,
          baseStyle: resolvedBase,
          theme: theme),
    ));
    buf.clear();
  }

  void applySgr(String params) {
    final rawParts = params.isEmpty ? const <String>[] : params.split(';');
    final parts = rawParts.map((e) => int.tryParse(e) ?? 0).toList();
    if (parts.isEmpty) {
      fg = null;
      bg = null;
      bold = false;
      dim = false;
      return;
    }
    var i = 0;
    while (i < parts.length) {
      final code = parts[i];
      if (code == 0) {
        fg = null;
        bg = null;
        bold = false;
        dim = false;
      } else if (code == 1) {
        bold = true;
      } else if (code == 2) {
        dim = true;
      } else if (code == 22) {
        bold = false;
        dim = false;
      } else if (code >= 30 && code <= 37) {
        fg = theme.standard[code - 30];
      } else if (code == 39) {
        fg = null;
      } else if (code >= 40 && code <= 47) {
        bg = theme.standard[code - 40];
      } else if (code == 49) {
        bg = null;
      } else if (code >= 90 && code <= 97) {
        fg = theme.bright[code - 90];
      } else if (code >= 100 && code <= 107) {
        bg = theme.bright[code - 100];
      } else if (code == 38 || code == 48) {
        if (i + 1 < parts.length) {
          final mode = parts[i + 1];
          if (mode == 5 && i + 2 < parts.length) {
            final c = _ansi256Color(parts[i + 2], theme);
            if (code == 38) {
              fg = c;
            } else {
              bg = c;
            }
            i += 2;
          } else if (mode == 2 && i + 4 < parts.length) {
            final c = Color.fromARGB(
              255,
              _channel(parts[i + 2]),
              _channel(parts[i + 3]),
              _channel(parts[i + 4]),
            );
            if (code == 38) {
              fg = c;
            } else {
              bg = c;
            }
            i += 4;
          }
        }
      }
      i += 1;
    }
  }

  var last = 0;
  for (final match in _ansiSgrPattern.allMatches(text)) {
    if (match.start > last) {
      buf.write(text.substring(last, match.start));
    }
    flush();
    applySgr(match.group(1) ?? '');
    last = match.end;
  }
  if (last < text.length) {
    buf.write(text.substring(last));
  }
  flush();

  if (spans.isEmpty) {
    spans.add(TextSpan(text: '', style: resolvedBase));
  }
  return spans;
}

/// 渲染一行日志：`[INFO] xxx` 前缀按级别着色，其余部分按 ANSI 解析。
/// Python 侧已按 PC 控制台格式化的整行（带时间/来源/级别色）会直接走 ANSI 解析。
List<InlineSpan> buildLogLineSpans(
  String line, {
  AnsiTheme theme = AnsiPalette.light,
  TextStyle? baseStyle,
}) {
  final resolvedBase = baseStyle ?? _baseStyleFor(theme);
  final prefixMatch = _levelPrefixPattern.firstMatch(line);
  if (prefixMatch != null) {
    final level = prefixMatch.group(1)!;
    final prefix = line.substring(0, prefixMatch.end);
    final rest = line.substring(prefixMatch.end);
    return <InlineSpan>[
      TextSpan(
        text: prefix,
        style: resolvedBase.copyWith(
          color: theme.levelColors[level] ?? theme.foreground,
          fontWeight: FontWeight.bold,
        ),
      ),
      ...parseAnsi(rest, theme: theme, baseStyle: resolvedBase),
    ];
  }
  return parseAnsi(line, theme: theme, baseStyle: resolvedBase);
}

/// 手机日志列表「简洁模式」解析结果：左侧级别色条颜色 + 去掉前缀后的正文 spans（保留正文内 ANSI 颜色）。
class CompactLogLine {
  final String level; // INFO / WARN / ERROR / DEBUG / PRINT / ''（未识别）
  final Color barColor;
  final List<InlineSpan> spans;

  const CompactLogLine({
    required this.level,
    required this.barColor,
    required this.spans,
  });
}

const String _logGap = r'(?:\s|\x1b\[[0-9;]*m)*';
// PC consoleLogFormatter 行：字段之间可能是「补位空格+重置码+空格+颜色码」任意交替；冒号后只跳一个空格保留正文颜色
final RegExp _pcLogLinePattern = RegExp(
  '^$_logGap(\\d{2}:\\d{2}:\\d{2})$_logGap([^\\s\\x1b]+:\\d+)$_logGap([A-Z]+)$_logGap:\\s?([\\s\\S]*)\$',
);

String _normalizeLevel(String raw) {
  final up = raw.toUpperCase().trim();
  if (up == 'WARNI' || up == 'WARNING') return 'WARN';
  return up;
}

/// 解析日志行的简洁展示：左侧级别色条颜色 + 去掉时间/代码位置/级别前缀的正文。
CompactLogLine parseCompactLogLine(
  String line, {
  AnsiTheme theme = AnsiPalette.light,
}) {
  Color levelColor(String lv) {
    if (lv.isEmpty) {
      // 未识别行用淡灰细条，减少视觉噪音
      return (theme.levelColors['PRINT'] ?? theme.foreground)
          .withValues(alpha: 0.35);
    }
    return theme.levelColors[lv] ?? theme.foreground;
  }

  String? lv;
  String? bodyRaw;

  final pcMatch = _pcLogLinePattern.firstMatch(line);
  if (pcMatch != null) {
    lv = _normalizeLevel(pcMatch.group(3) ?? '');
    bodyRaw = pcMatch.group(4) ?? '';
  } else {
    final bracket = _levelPrefixPattern.firstMatch(line);
    if (bracket != null) {
      lv = _normalizeLevel(bracket.group(1) ?? '');
      bodyRaw = line.substring(bracket.end);
    }
  }

  if (lv != null && bodyRaw != null) {
    return CompactLogLine(
      level: lv,
      barColor: levelColor(lv),
      spans: parseAnsi(bodyRaw, theme: theme),
    );
  }

  // 未匹配前缀的行（如 Traceback 续行、纯文本输出）：保留整行颜色，尝试按错误关键字给色条提示
  final plain = stripAnsi(line);
  String inferred = '';
  if (plain.startsWith('Traceback') ||
      plain.contains('ERROR') ||
      plain.contains('Exception')) {
    inferred = 'ERROR';
  }
  return CompactLogLine(
    level: inferred,
    barColor: levelColor(inferred),
    spans: parseAnsi(line, theme: theme),
  );
}
