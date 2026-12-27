import 'package:flutter/material.dart';

/// PC 控制台风格的 ANSI SGR 解析与配色（深色终端主题）。
class AnsiPalette {
  static const Color background = Color(0xFF0C0C0C);
  static const Color foreground = Color(0xFFCCCCCC);

  /// 30-37 / 40-47
  static const List<Color> standard = <Color>[
    Color(0xFF0C0C0C), // 黑
    Color(0xFFC50F1F), // 红
    Color(0xFF13A10E), // 绿
    Color(0xFFC19C00), // 黄
    Color(0xFF0037DA), // 蓝
    Color(0xFF881798), // 紫
    Color(0xFF3A96DD), // 青
    Color(0xFFCCCCCC), // 白
  ];

  /// 90-97 / 100-107
  static const List<Color> bright = <Color>[
    Color(0xFF767676),
    Color(0xFFE74856),
    Color(0xFF16C60C),
    Color(0xFFF9F1A5),
    Color(0xFF3B78FF),
    Color(0xFFB4009E),
    Color(0xFF61D6D6),
    Color(0xFFF2F2F2),
  ];

  static const Map<String, Color> levelColors = <String, Color>{
    'DEBUG': Color(0xFF61D6D6),
    'INFO': Color(0xFF16C60C),
    'WARN': Color(0xFFF9F1A5),
    'WARNING': Color(0xFFF9F1A5),
    'ERROR': Color(0xFFE74856),
    'CRITICAL': Color(0xFFE74856),
    'PRINT': Color(0xFF9E9E9E),
  };
}

final RegExp _ansiSgrPattern = RegExp(r'\x1B\[([0-9;]*)m');
final RegExp _levelPrefixPattern = RegExp(r'^\[(DEBUG|INFO|WARN|WARNING|ERROR|CRITICAL|PRINT)\]\s?');

const TextStyle consoleBaseStyle = TextStyle(
  fontSize: 12,
  fontFamily: 'monospace',
  color: AnsiPalette.foreground,
  height: 1.25,
);

String stripAnsi(String text) => text.replaceAll(_ansiSgrPattern, '');

int _channel(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

Color _ansi256Color(int n) {
  if (n < 0) n = 0;
  if (n > 255) n = 255;
  if (n < 8) return AnsiPalette.standard[n];
  if (n < 16) return AnsiPalette.bright[n - 8];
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
}) {
  var color = fg;
  if (bold && color != null) {
    final idx = AnsiPalette.standard.indexOf(color);
    if (idx >= 0) color = AnsiPalette.bright[idx];
  }
  if (dim && color != null) {
    color = Color.lerp(color, AnsiPalette.background, 0.35);
  }
  return baseStyle.copyWith(
    color: color ?? AnsiPalette.foreground,
    backgroundColor: bg,
    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
  );
}

/// 把带 ANSI SGR 转义序列的文本解析为可着色渲染的 [TextSpan] 列表。
List<InlineSpan> parseAnsi(String text, {TextStyle baseStyle = consoleBaseStyle}) {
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
      style: _styleFor(fg: fg, bg: bg, bold: bold, dim: dim, baseStyle: baseStyle),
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
        fg = AnsiPalette.standard[code - 30];
      } else if (code == 39) {
        fg = null;
      } else if (code >= 40 && code <= 47) {
        bg = AnsiPalette.standard[code - 40];
      } else if (code == 49) {
        bg = null;
      } else if (code >= 90 && code <= 97) {
        fg = AnsiPalette.bright[code - 90];
      } else if (code >= 100 && code <= 107) {
        bg = AnsiPalette.bright[code - 100];
      } else if (code == 38 || code == 48) {
        if (i + 1 < parts.length) {
          final mode = parts[i + 1];
          if (mode == 5 && i + 2 < parts.length) {
            final c = _ansi256Color(parts[i + 2]);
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
    spans.add(TextSpan(text: '', style: baseStyle));
  }
  return spans;
}

/// 渲染一行日志：`[INFO] xxx` 前缀按级别着色，其余部分按 ANSI 解析。
/// Python 侧已按 PC 控制台格式化的整行（带时间/来源/级别色）会直接走 ANSI 解析。
List<InlineSpan> buildLogLineSpans(String line, {TextStyle baseStyle = consoleBaseStyle}) {
  final prefixMatch = _levelPrefixPattern.firstMatch(line);
  if (prefixMatch != null) {
    final level = prefixMatch.group(1)!;
    final prefix = line.substring(0, prefixMatch.end);
    final rest = line.substring(prefixMatch.end);
    return <InlineSpan>[
      TextSpan(
        text: prefix,
        style: baseStyle.copyWith(
          color: AnsiPalette.levelColors[level] ?? AnsiPalette.foreground,
          fontWeight: FontWeight.bold,
        ),
      ),
      ...parseAnsi(rest, baseStyle: baseStyle),
    ];
  }
  return parseAnsi(line, baseStyle: baseStyle);
}
