import 'package:flutter/material.dart';

import 'icons.dart';
import 'theme.dart';

/// 한 겹짜리 둥근 판 — Phone Link 처럼 목록과 본문을 판 두 장으로 나눈다(판 안에 판은 두지 않는다)
class Panel extends StatelessWidget {
  final Widget child;
  final double? width;
  const Panel({super.key, required this.child, this.width});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: width,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(10), border: Border.all(color: p.line)),
      child: child,
    );
  }
}

/// 단추 — Kasa Studio 처럼 모서리만 조금 굴린 네모
class Btn extends StatelessWidget {
  final String label;
  final String? icon;
  final Color bg, fg;
  final VoidCallback? onTap;
  final bool big;
  const Btn(this.label, {super.key, this.icon, required this.bg, required this.fg, this.onTap, this.big = false});

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap != null ? 1 : 0.35,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        child: InkWell(
          customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: big ? 26 : 16, vertical: big ? 13 : 9),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Ico.of(icon!, fg, size: big ? 18 : 15, stroke: 1.8), SizedBox(width: big ? 10 : 7)],
              Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: big ? 15 : 13)),
            ]),
          ),
        ),
      ),
    );
  }
}

class SearchBox extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  const SearchBox({super.key, required this.controller, required this.hint});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.line)),
      child: Row(children: [
        Ico.of(Ico.search, p.faint, size: 15),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(controller: controller, style: TextStyle(fontSize: 13.5, color: p.ink), decoration: InputDecoration(hintText: hint)),
        ),
      ]),
    );
  }
}

/// 이름 첫 글자 동그라미. 이름이 없으면 사람 윤곽
class Avatar extends StatelessWidget {
  final String? name;
  final double size;
  const Avatar(this.name, {super.key, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = name?.trim() ?? '';
    // 이름마다 같은 색이 나오게 — 목록에서 사람을 눈으로 구분한다
    final hue = n.isEmpty ? 150.0 : (n.codeUnits.fold<int>(0, (a, c) => a + c) % 360).toDouble();
    final bg = n.isEmpty ? p.line : HSLColor.fromAHSL(1, hue, 0.32, Theme.of(context).brightness == Brightness.dark ? 0.32 : 0.82).toColor();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: bg),
      child: n.isEmpty
          ? Ico.of(Ico.person, p.sub, size: size * 0.5)
          : Text(n.characters.first, style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w600, color: p.ink)),
    );
  }
}

String when(DateTime at) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  String two(int v) => v.toString().padLeft(2, '0');
  if (at.isAfter(today)) return '${at.hour < 12 ? '오전' : '오후'} ${at.hour % 12 == 0 ? 12 : at.hour % 12}:${two(at.minute)}';
  if (at.isAfter(today.subtract(const Duration(days: 1)))) return '어제';
  if (at.isAfter(today.subtract(const Duration(days: 6)))) return '${['월', '화', '수', '목', '금', '토', '일'][at.weekday - 1]}요일';
  return '${at.month}.${at.day}';
}

/// 비었을 때 판 가운데 한 줄
class EmptyNote extends StatelessWidget {
  final String text;
  const EmptyNote(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Center(child: Text(text, style: TextStyle(color: Palette.of(context).faint, fontSize: 13)));
}
