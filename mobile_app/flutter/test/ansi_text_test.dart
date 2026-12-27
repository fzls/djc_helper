import 'package:djc_helper_mobile/util/ansi_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('stripAnsi 去除 SGR 转义并保留纯文本', () {
    expect(stripAnsi('\x1B[1;32mhello\x1B[0m world'), 'hello world');
  });

  test('parseAnsi 解析基础颜色、亮度与重置', () {
    final spans = parseAnsi('\x1B[32mgreen\x1B[0m \x1B[1;31mred\x1B[0m tail');
    expect(spans.length, 4);
    expect((spans[0] as TextSpan).text, 'green');
    expect((spans[0] as TextSpan).style?.color, AnsiPalette.light.standard[2]);
    expect((spans[1] as TextSpan).text, ' ');
    expect((spans[2] as TextSpan).text, 'red');
    expect((spans[2] as TextSpan).style?.color, AnsiPalette.light.bright[1]);
    expect((spans[2] as TextSpan).style?.fontWeight, FontWeight.bold);
    expect((spans[3] as TextSpan).text, ' tail');
    expect((spans[3] as TextSpan).style?.color, AnsiPalette.light.foreground);
  });

  test('parseAnsi 支持 90-97 与 256 色', () {
    final spans = parseAnsi('\x1B[91mbright\x1B[0m\x1B[38;5;196mred256\x1B[0m');
    expect((spans[0] as TextSpan).style?.color, AnsiPalette.light.bright[1]);
    expect((spans[1] as TextSpan).text, 'red256');
    expect((spans[1] as TextSpan).style?.color, isNotNull);
  });

  test('buildLogLineSpans 给 [LEVEL] 前缀着色且保留正文 ANSI', () {
    final spans = buildLogLineSpans('[INFO] \x1B[33mwarn body\x1B[0m');
    final prefix = spans[0] as TextSpan;
    expect(prefix.text, '[INFO] ');
    expect(prefix.style?.color, AnsiPalette.light.levelColors['INFO']);
    final body = spans[1] as TextSpan;
    expect(body.text, 'warn body');
    expect(body.style?.color, AnsiPalette.light.standard[3]);
  });

  test('深色主题使用亮色终端调色板', () {
    final spans = parseAnsi('\x1B[1;31mred\x1B[0m', theme: AnsiPalette.dark);
    expect((spans[0] as TextSpan).style?.color, AnsiPalette.dark.bright[1]);
  });
}
