import 'package:flutter/material.dart';

import '../app_state.dart';
import '../calls/call_log.dart';
import '../sms/sms.dart' show digits;
import 'icons.dart';
import 'theme.dart';
import 'widgets.dart';

/// Phone Link 의 통화: 왼쪽 판은 최근 통화·연락처 찾기, 오른쪽 판은 키패드.
/// 키트는 소리를 컴퓨터로 받으니 사람이 직접 말하는 통화 대신 「AI 비서로 걸기」를 둔다.
class CallsView extends StatefulWidget {
  final AppState state;
  final void Function(String number) onAgentCall;
  const CallsView({super.key, required this.state, required this.onAgentCall});

  @override
  State<CallsView> createState() => _CallsViewState();
}

class _CallsViewState extends State<CallsView> {
  final search = TextEditingController();
  String dialed = '';

  @override
  void initState() {
    super.initState();
    search.addListener(() => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final p = Palette.of(context);
    final q = search.text.trim();
    final found = q.isEmpty ? <(String, String)>[] : s.contacts.search(q, limit: 30);

    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Panel(
        width: 330,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 10), child: SearchBox(controller: search, hint: '연락처 검색')),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
            child: Text(q.isEmpty ? '최근 통화' : '연락처', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.sub)),
          ),
          Expanded(
            child: q.isNotEmpty
                ? (found.isEmpty
                    ? const EmptyNote('없음')
                    : ListView(children: [
                        for (final (name, num) in found)
                          _PersonRow(name: name, number: num, trailing: '', onTap: () => setState(() => dialed = num)),
                      ]))
                : (s.recent.isEmpty
                    ? const EmptyNote('최근 통화 없음')
                    : ListView.builder(
                        itemCount: s.recent.length,
                        itemBuilder: (_, i) {
                          final r = s.recent[i];
                          return _PersonRow(
                            name: s.nameOf(r.number),
                            number: r.number,
                            kind: r.kind,
                            trailing: when(r.at),
                            onTap: () => setState(() => dialed = digits(r.number)),
                          );
                        },
                      )),
          ),
        ]),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Panel(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: _Keypad(
                number: dialed,
                name: s.nameOf(dialed),
                onKey: (k) => setState(() => dialed = '$dialed$k'),
                onBack: () => setState(() => dialed = dialed.isEmpty ? '' : dialed.substring(0, dialed.length - 1)),
                onCall: digits(dialed).length >= 3 ? () => widget.onAgentCall(dialed) : null,
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

class _PersonRow extends StatelessWidget {
  final String? name;
  final String number;
  final CallKind? kind;
  final String trailing;
  final VoidCallback onTap;
  const _PersonRow({required this.name, required this.number, this.kind, required this.trailing, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final missed = kind == CallKind.missed;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(children: [
          Avatar(name, size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name ?? prettyNumber(number),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: missed ? p.live : p.ink)),
              Row(children: [
                if (kind != null) ...[
                  Ico.of(kind == CallKind.outgoing ? Ico.outArrow : Ico.inArrow, missed ? p.live : p.faint, size: 12, stroke: 2),
                  const SizedBox(width: 4),
                ],
                Text(
                    kind == null
                        ? prettyNumber(number)
                        : {CallKind.outgoing: '건 전화', CallKind.incoming: '받은 전화', CallKind.missed: '부재중'}[kind]! +
                            (name != null ? ' · ${prettyNumber(number)}' : ''),
                    style: TextStyle(fontSize: 11.5, color: p.sub)),
              ]),
            ]),
          ),
          if (trailing.isNotEmpty) Text(trailing, style: TextStyle(fontSize: 11, color: p.faint)),
        ]),
      ),
    );
  }
}

class _Keypad extends StatelessWidget {
  final String number;
  final String? name;
  final void Function(String) onKey;
  final VoidCallback onBack;
  final VoidCallback? onCall;
  const _Keypad({required this.number, required this.name, required this.onKey, required this.onBack, required this.onCall});

  static const keys = [
    ('1', ''), ('2', 'ABC'), ('3', 'DEF'),
    ('4', 'GHI'), ('5', 'JKL'), ('6', 'MNO'),
    ('7', 'PQRS'), ('8', 'TUV'), ('9', 'WXYZ'),
    ('*', ''), ('0', '+'), ('#', ''),
  ];

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SizedBox(
      width: 280,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          height: 44,
          child: Row(children: [
            const SizedBox(width: 40),
            Expanded(
              child: Text(number.isEmpty ? '' : prettyNumber(number),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600, letterSpacing: 0.5, color: p.ink)),
            ),
            SizedBox(
              width: 40,
              child: number.isEmpty ? null : IconButton(onPressed: onBack, icon: Ico.of(Ico.del, p.sub, size: 20)),
            ),
          ]),
        ),
        SizedBox(height: 22, child: Text(name ?? '', style: TextStyle(fontSize: 13, color: p.accent, fontWeight: FontWeight.w600))),
        const SizedBox(height: 8),
        // 창이 낮아도 한 판에 다 들어가게 동그라미 크기를 정해 둔다
        for (var row = 0; row < 4; row++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              for (final (d, letters) in keys.sublist(row * 3, row * 3 + 3))
                SizedBox(
                  width: 62,
                  height: 62,
                  child: Material(
                    color: p.rail,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => onKey(d),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Text(d, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w500, color: p.ink, height: 1.1)),
                        if (letters.isNotEmpty) Text(letters, style: TextStyle(fontSize: 8.5, letterSpacing: 1.1, color: p.sub)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        const SizedBox(height: 18),
        Btn('AI 비서로 걸기', icon: Ico.spark, bg: p.accent, fg: p.onAccent, onTap: onCall, big: true),
      ]),
    );
  }
}
