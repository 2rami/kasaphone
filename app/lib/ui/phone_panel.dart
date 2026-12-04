import 'package:flutter/material.dart';

import '../app_state.dart';
import 'icons.dart';
import 'matrix.dart';
import 'theme.dart';
import 'widgets.dart';

/// 왼쪽 기기 판 — Phone Link 처럼 폰 그림·이름·신호·배터리, 아래로 키트와 동기화 상태
class PhonePanel extends StatelessWidget {
  final AppState state;
  const PhonePanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final st = state.status;
    final linked = st.port != null && st.conn >= 2;
    final glyph = st.port == null
        ? MatrixGlyph.none
        : st.conn < 2
            ? MatrixGlyph.waiting
            : st.call
                ? MatrixGlyph.talking
                : MatrixGlyph.linked;
    final (title, detail) = st.label;
    String synced() {
      final at = state.contactsSyncedAt;
      return at == null ? '키트 연결 때 받아 옴' : '${when(at)} 동기화';
    }

    return SizedBox(
      width: 252,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 46),
        Center(child: _PhoneDrawing(lit: linked, accent: p.accent, line: p.faint, glass: p.panel, talking: st.call)),
        const SizedBox(height: 16),
        Center(
          child: Text(st.phoneName ?? '아이폰', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.ink, letterSpacing: -0.2)),
        ),
        const SizedBox(height: 6),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          _Bars(level: linked ? st.signal : -1, color: p.ink, off: p.line),
          const SizedBox(width: 12),
          _Battery(level: linked ? st.battery : -1, color: p.ink, off: p.line),
          const SizedBox(width: 12),
          Ico.of(Ico.bluetooth, linked ? p.accent : p.faint, size: 14, stroke: 1.8),
        ]),
        const SizedBox(height: 26),
        Divider(height: 1, color: p.line, indent: 22, endIndent: 22),
        _Row(
          leading: MatrixGlyph(glyph, on: linked ? p.accent : p.sub, off: p.line, size: 20),
          title: title,
          detail: detail,
        ),
        _Row(
          leading: Ico.of(Ico.person, p.sub, size: 18),
          title: '연락처 ${state.contacts.length}명',
          detail: synced(),
        ),
        _Row(
          leading: Ico.of(Ico.clock, p.sub, size: 18),
          title: '최근 통화 ${state.recent.length}건',
          detail: state.recent.isEmpty ? '' : '마지막 ${when(state.recent.first.at)}',
        ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 20),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            // 상표 그림은 독에 뜨는 앱 아이콘 그대로 — 독에서 본 그 앱이라는 걸 알아보게
            Container(
              width: 30,
              height: 30,
              // 아이콘 바탕이 흰색이라 크림 바탕에서는 가장자리가 묻힌다
              foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(7), border: Border.all(color: p.line)),
              child: Image.asset('assets/mark.png', filterQuality: FilterQuality.medium),
            ),
            const SizedBox(width: 10),
            Text('KASA', style: TextStyle(fontFamily: 'Anton', fontSize: 20, height: 1, color: p.ink)),
            const SizedBox(width: 6),
            Padding(
              padding: const EdgeInsets.only(bottom: 1),
              child: Text('PHONE', style: TextStyle(fontSize: 11, letterSpacing: 1.2, color: p.faint)),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _Row extends StatelessWidget {
  final Widget leading;
  final String title, detail;
  const _Row({required this.leading, required this.title, required this.detail});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 22, 0),
      child: Row(children: [
        SizedBox(width: 22, child: Center(child: leading)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink)),
            if (detail.isNotEmpty) Text(detail, style: TextStyle(fontSize: 11.5, color: p.sub)),
          ]),
        ),
      ]),
    );
  }
}

/// 폰 윤곽 — 연결되면 화면에 초록 불, 통화 중이면 가운데 수화기 표시
class _PhoneDrawing extends StatelessWidget {
  final bool lit, talking;
  final Color accent, line, glass;
  const _PhoneDrawing({required this.lit, required this.talking, required this.accent, required this.line, required this.glass});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 92,
      height: 176,
      child: Stack(alignment: Alignment.center, children: [
        Container(
          decoration: BoxDecoration(
            color: glass,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: lit ? accent : line, width: 2.4),
          ),
        ),
        Positioned(top: 9, child: Container(width: 26, height: 7, decoration: BoxDecoration(color: line, borderRadius: BorderRadius.circular(4)))),
        if (lit) Ico.of(talking ? Ico.phone : Ico.message, accent, size: 26, stroke: 1.6),
      ]),
    );
  }
}

class _Bars extends StatelessWidget {
  final int level; // 0~5, 모르면 -1
  final Color color, off;
  const _Bars({required this.level, required this.color, required this.off});

  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < 4; i++)
          Container(
            width: 3,
            height: 4.0 + i * 2.5,
            margin: const EdgeInsets.only(right: 1.5),
            decoration: BoxDecoration(color: level >= 0 && level * 4 / 5 > i ? color : off, borderRadius: BorderRadius.circular(1)),
          ),
      ]);
}

class _Battery extends StatelessWidget {
  final int level; // 0~5
  final Color color, off;
  const _Battery({required this.level, required this.color, required this.off});

  @override
  Widget build(BuildContext context) => Row(children: [
        Container(
          width: 20,
          height: 10,
          padding: const EdgeInsets.all(1.5),
          decoration: BoxDecoration(border: Border.all(color: level >= 0 ? color : off, width: 1.2), borderRadius: BorderRadius.circular(2.5)),
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: level >= 0 ? (level / 5).clamp(0.08, 1.0) : 0,
            child: Container(color: color),
          ),
        ),
        Container(width: 1.6, height: 4, color: level >= 0 ? color : off),
      ]);
}
