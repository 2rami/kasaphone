import 'package:flutter/material.dart';

import '../app_state.dart';
import 'agent.dart';
import 'calls.dart';
import 'messages.dart';
import 'phone_panel.dart';
import 'theme.dart';

/// Phone Link 의 뼈대: 왼쪽 기기 판, 오른쪽 위 탭(메시지 · 통화 · 대신 전화), 그 아래 목록 판과 본문 판
class Home extends StatefulWidget {
  final AppState state;
  const Home({super.key, required this.state});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  final agentPrefill = ValueNotifier<String?>(null);

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final p = Palette.of(context);
    // 통화 중이면 어느 탭에 있든 대신 전화 탭이 그 통화를 보여 준다
    final current = s.busy ? 2 : tab;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => Scaffold(
        backgroundColor: p.rail,
        body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PhonePanel(state: s),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 0, 14, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SizedBox(
                  height: 62,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    for (final (i, name) in [(0, '메시지'), (1, '통화'), (2, '대신 전화')]) _Tab(name, current == i, () => setState(() => tab = i)),
                  ]),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: IndexedStack(index: current, children: [
                    MessagesView(state: s),
                    CallsView(
                      state: s,
                      onAgentCall: (number) => setState(() {
                        agentPrefill.value = number;
                        tab = 2;
                      }),
                    ),
                    AgentView(state: s, prefill: agentPrefill),
                  ]),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  final String name;
  final bool on;
  final VoidCallback tap;
  const _Tab(this.name, this.on, this.tap);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // 고른 자리는 연두색 칸 — Kasa Studio 의 옆 메뉴와 같은 꼴
    return InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        margin: const EdgeInsets.only(right: 6),
        decoration: BoxDecoration(color: on ? p.lime : Colors.transparent, borderRadius: BorderRadius.circular(6)),
        child: Text(name, style: TextStyle(fontSize: 14.5, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? p.onLime : p.sub)),
      ),
    );
  }
}
