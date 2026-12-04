import 'package:flutter/material.dart';

import '../app_state.dart';
import '../sms/sms.dart';
import 'icons.dart';
import 'theme.dart';
import 'widgets.dart';

class _Thread {
  final String key; // 숫자만
  final List<Sms> items; // 오래된 것부터
  _Thread(this.key, this.items);
  Sms get last => items.last;
}

List<_Thread> _threads(List<Sms> newestFirst) {
  final by = <String, List<Sms>>{};
  for (final m in newestFirst.reversed) {
    final k = digits(m.who).isEmpty ? m.who : digits(m.who);
    by.putIfAbsent(k, () => []).add(m);
  }
  final out = [for (final e in by.entries) _Thread(e.key, e.value)];
  out.sort((a, b) => b.last.at.compareTo(a.last.at));
  return out;
}

/// Phone Link 의 메시지: 왼쪽 판은 사람별 대화 목록, 오른쪽 판은 고른 대화
class MessagesView extends StatefulWidget {
  final AppState state;
  const MessagesView({super.key, required this.state});

  @override
  State<MessagesView> createState() => _MessagesViewState();
}

class _MessagesViewState extends State<MessagesView> {
  final search = TextEditingController();
  final to = TextEditingController();
  final body = TextEditingController();
  String? openKey;
  bool composing = false;
  String? result;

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
    final all = _threads(s.messages);
    final threads = q.isEmpty
        ? all
        : all.where((t) => (s.nameOf(t.key) ?? '').contains(q) || t.key.contains(digits(q).isEmpty ? q : digits(q)) || t.items.any((m) => m.text.contains(q))).toList();
    final open = composing ? null : all.where((t) => t.key == openKey).firstOrNull ?? (all.isNotEmpty && openKey == null ? all.first : null);

    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Panel(
        width: 330,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 12, 12),
            child: Row(children: [
              Expanded(child: SearchBox(controller: search, hint: '메시지 검색')),
              const SizedBox(width: 6),
              IconButton(
                tooltip: '새 메시지',
                onPressed: s.sms == null ? null : () => setState(() => composing = true),
                icon: Ico.of(Ico.compose, p.ink, size: 19),
              ),
            ]),
          ),
          if (s.smsError != null)
            Padding(padding: const EdgeInsets.fromLTRB(18, 4, 18, 8), child: Text(s.smsError!, style: TextStyle(fontSize: 12, color: p.sub, height: 1.5))),
          Expanded(
            child: threads.isEmpty
                ? const EmptyNote('대화 없음')
                : ListView.builder(
                    itemCount: threads.length,
                    itemBuilder: (_, i) {
                      final t = threads[i];
                      final on = !composing && open?.key == t.key;
                      final name = s.nameOf(t.key);
                      return Material(
                        color: on ? p.accent.withValues(alpha: 0.18) : Colors.transparent,
                        child: InkWell(
                          onTap: () => setState(() {
                            openKey = t.key;
                            composing = false;
                            result = null;
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                            child: Row(children: [
                              Avatar(name),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Row(children: [
                                    Expanded(
                                      child: Text(name ?? prettyNumber(t.key),
                                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink)),
                                    ),
                                    Text(when(t.last.at), style: TextStyle(fontSize: 11, color: p.faint)),
                                  ]),
                                  const SizedBox(height: 2),
                                  Text('${t.last.mine ? '나: ' : ''}${t.last.text.replaceAll('\n', ' ')}',
                                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: p.sub)),
                                ]),
                              ),
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ]),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Panel(
          child: open == null && !composing
              ? const EmptyNote('대화를 고른다')
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
                    child: composing
                        ? Row(children: [
                            Text('받는 사람', style: TextStyle(fontSize: 13, color: p.sub)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextField(
                                controller: to,
                                autofocus: true,
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                                decoration: const InputDecoration(hintText: '번호'),
                              ),
                            ),
                          ])
                        : Row(children: [
                            Avatar(s.nameOf(open!.key), size: 32),
                            const SizedBox(width: 12),
                            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(s.nameOf(open.key) ?? prettyNumber(open.key),
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.ink)),
                              if (s.nameOf(open.key) != null) Text(prettyNumber(open.key), style: TextStyle(fontSize: 12, color: p.sub)),
                            ]),
                          ]),
                  ),
                  Expanded(
                    child: composing
                        ? const SizedBox.shrink()
                        : ListView(
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                            children: [for (final m in open!.items.reversed) _Bubble(m)],
                          ),
                  ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
                    decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Row(children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.line)),
                            child: TextField(
                              controller: body,
                              minLines: 1,
                              maxLines: 5,
                              style: TextStyle(fontSize: 14, color: p.ink),
                              decoration: const InputDecoration(hintText: '문자 메시지'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          onPressed: s.sms == null
                              ? null
                              : () async {
                                  final dest = composing ? to.text : open!.key;
                                  if (dest.trim().isEmpty || body.text.trim().isEmpty) return;
                                  final r = await s.sendSms(dest, body.text);
                                  setState(() {
                                    result = r;
                                    if (r.startsWith('보냄')) {
                                      body.clear();
                                      if (composing) {
                                        openKey = digits(dest);
                                        composing = false;
                                      }
                                    }
                                  });
                                },
                          icon: Ico.of(Ico.send, p.accent, size: 21),
                        ),
                      ]),
                      if (result != null)
                        Padding(padding: const EdgeInsets.only(top: 6, left: 6), child: Text(result!, style: TextStyle(fontSize: 11.5, color: p.sub))),
                    ]),
                  ),
                ]),
        ),
      ),
    ]);
  }
}

class _Bubble extends StatelessWidget {
  final Sms m;
  const _Bubble(this.m);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(crossAxisAlignment: m.mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(color: m.mine ? p.accent : p.rail, borderRadius: BorderRadius.circular(18)),
            child: SelectableText(m.text, style: TextStyle(fontSize: 14, height: 1.5, color: m.mine ? p.onAccent : p.ink)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Text(when(m.at), style: TextStyle(fontSize: 10.5, color: p.faint)),
          ),
        ]),
      ),
    );
  }
}
