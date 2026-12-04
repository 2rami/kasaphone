import 'package:flutter/material.dart';

import '../sms/sms.dart' show digits;

/// 카사 앱들의 옷 — Kasa Studio(native/src/ui.cpp 의 colors) 값 그대로: 크림 바탕에 먹색 글, 강조는 하늘색, 고른 자리는 연두색.
/// 밤에는 남색 바탕. 그림자 없이 가는 선(line)으로 나누고 글꼴은 Paperlogy, 상표만 Anton.
class Palette {
  final Color bg, rail, panel, ink, sub, faint, line, accent, onAccent, lime, onLime, live;
  const Palette({
    required this.bg,
    required this.rail,
    required this.panel,
    required this.ink,
    required this.sub,
    required this.faint,
    required this.line,
    required this.accent,
    required this.onAccent,
    required this.lime,
    required this.onLime,
    required this.live,
  });

  static const light = Palette(
    bg: Color(0xFFFBFAF6),
    rail: Color(0xFFF4F2EC),
    panel: Color(0xFFFBFAF6),
    ink: Color(0xFF141414),
    sub: Color(0xFF555750),
    faint: Color(0xFF7C8077),
    line: Color(0xFFDAD9D0),
    accent: Color(0xFF19B7F2),
    onAccent: Color(0xFF0F1F26),
    lime: Color(0xFFDCF26A),
    onLime: Color(0xFF141F0F),
    live: Color(0xFFBA4142),
  );

  static const dark = Palette(
    bg: Color(0xFF0F1B26),
    rail: Color(0xFF1A2A38),
    panel: Color(0xFF0F1B26),
    ink: Color(0xFFF4FAFE),
    sub: Color(0xFFADBFCB),
    faint: Color(0xFF8197A8),
    line: Color(0xFF2B4257),
    accent: Color(0xFF58B6F8),
    onAccent: Color(0xFF0F1F26),
    lime: Color(0xFFDCF26A),
    onLime: Color(0xFF141F0F),
    live: Color(0xFFF68B8C),
  );

  static Palette of(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? dark : light;
}

ThemeData buildTheme(Palette p, Brightness b) {
  final base = ThemeData(
    useMaterial3: true,
    brightness: b,
    fontFamily: 'Paperlogy',
    scaffoldBackgroundColor: p.bg,
    dividerColor: p.line,
    colorScheme: ColorScheme.fromSeed(seedColor: p.accent, brightness: b, surface: p.bg, primary: p.accent),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: p.ink.withValues(alpha: 0.03),
    textSelectionTheme: TextSelectionThemeData(cursorColor: p.accent, selectionColor: p.accent.withValues(alpha: 0.2)),
    inputDecorationTheme: InputDecorationTheme(
      border: InputBorder.none,
      hintStyle: TextStyle(color: p.faint),
      isDense: true,
      contentPadding: EdgeInsets.zero,
    ),
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink, fontFamily: 'Paperlogy'),
  );
}

String prettyNumber(String raw) {
  // 해외 번호는 손대지 않는다
  if (raw.trimLeft().startsWith('+') && !raw.trimLeft().startsWith('+82')) return raw.trim();
  final n = digits(raw);
  // 국내 번호는 0(또는 8자리 대표번호 1)로 시작한다 — 아니면 국가 번호가 떨어진 해외 번호
  if (n.length >= 10 && !n.startsWith('0')) return '+$n';
  if (n.length == 11) return '${n.substring(0, 3)}-${n.substring(3, 7)}-${n.substring(7)}';
  if (n.length == 10 && n.startsWith('02')) return '${n.substring(0, 2)}-${n.substring(2, 6)}-${n.substring(6)}';
  if (n.length == 10) return '${n.substring(0, 3)}-${n.substring(3, 6)}-${n.substring(6)}';
  if (n.length == 9 && n.startsWith('02')) return '${n.substring(0, 2)}-${n.substring(2, 5)}-${n.substring(5)}';
  if (n.length == 8) return '${n.substring(0, 4)}-${n.substring(4)}';
  return raw;
}
