import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../agent/call_session.dart';
import '../agent/assistant.dart';
import '../app_state.dart';
import '../config.dart';
import 'icons.dart';
import 'theme.dart';
import 'widgets.dart';

/// 대신 전화: 왼쪽 판은 지난 AI 통화, 오른쪽 판은 새 통화 쓰기 · 통화 중 · 지난 통화 보기
class AgentView extends StatefulWidget {
  final AppState state;
  final ValueNotifier<String?> prefill; // 통화 탭 키패드에서 넘어온 번호
  const AgentView({super.key, required this.state, required this.prefill});

  @override
  State<AgentView> createState() => _AgentViewState();
}

class _AgentViewState extends State<AgentView> {
  final input = TextEditingController();
  final chatScroll = ScrollController();
  String? openPath;
  int seen = 0;

  @override
  void initState() {
    super.initState();
    widget.prefill.addListener(_takePrefill);
    _takePrefill();
  }

  void _takePrefill() {
    final n = widget.prefill.value;
    if (n == null) return;
    widget.state.assistant.prefill(n);
    openPath = null;
    widget.prefill.value = null;
    if (mounted) setState(() {});
  }

  void _send() {
    final t = input.text;
    input.clear();
    widget.state.assistant.say(t);
  }

  @override
  void dispose() {
    widget.prefill.removeListener(_takePrefill);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final p = Palette.of(context);
    final files = s.history();
    Widget right;
    if (s.call != null) {
      right = LiveCall(state: s);
    } else if (openPath != null && File(openPath!).existsSync()) {
      right = _Record(file: File(openPath!), state: s);
    } else {
      right = _compose(s, p);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Panel(
        width: 330,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Material(
              color: openPath == null && s.call == null ? p.accent.withValues(alpha: 0.18) : p.bg,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                // 누르면 늘 새 대화다 — 끝난 통화 화면에서 누를 때만 비웠더니, 대화가 남은 창에서는 눌러도 아무 일이 없었다.
                // 통화 중엔 그 통화를 그대로 보여 준다
                onTap: () => setState(() {
                  openPath = null;
                  if (s.busy) return;
                  s.call = null;
                  s.assistant.reset();
                }),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(children: [
                    Ico.of(Ico.spark, p.accent, size: 17),
                    const SizedBox(width: 10),
                    Text('새 대신 전화', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink)),
                  ]),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
            child: Text('지난 통화', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.sub)),
          ),
          Expanded(
            child: files.isEmpty
                ? const EmptyNote('아직 없음')
                : ListView.builder(
                    itemCount: files.length,
                    itemBuilder: (_, i) {
                      final f = files[i];
                      final m = RegExp(r'^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})-(.+)\.md$').firstMatch(f.uri.pathSegments.last);
                      final at = m == null
                          ? f.statSync().modified
                          : DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!));
                      final num = m?[7] ?? '';
                      final text = f.readAsStringSync();
                      final sum = RegExp(r'결과: ?(.+)').firstMatch(text)?.group(1) ?? RegExp(r'용건: ?(.+)').firstMatch(text)?.group(1) ?? '';
                      final on = openPath == f.path;
                      return Material(
                        color: on ? p.accent.withValues(alpha: 0.18) : Colors.transparent,
                        child: InkWell(
                          onTap: () => setState(() => openPath = f.path),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                            child: Row(children: [
                              Avatar(s.nameOf(num), size: 34),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Row(children: [
                                    Expanded(
                                      child: Text(s.nameOf(num) ?? prettyNumber(num),
                                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink)),
                                    ),
                                    Text(when(at), style: TextStyle(fontSize: 11, color: p.faint)),
                                  ]),
                                  const SizedBox(height: 2),
                                  Text(sum, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: p.sub)),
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
      Expanded(child: Panel(child: right)),
    ]);
  }

  /// 새 통화는 대화로 정한다 — 받는 곳·용건·목소리·걸기를 칸과 단추 대신 말로 시킨다
  Widget _compose(AppState s, Palette p) {
    final a = s.assistant, d = a.draft;
    if (a.lines.length != seen) {
      seen = a.lines.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (chatScroll.hasClients) {
          chatScroll.animateTo(chatScroll.position.maxScrollExtent, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
        }
      });
    }
    final ready = s.kit != null && s.status.conn >= 2;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.fromLTRB(24, 16, 20, 14),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(
                d.number.isEmpty ? '걸 곳을 아직 안 정함' : '${d.name.isEmpty ? '' : '${d.name} · '}${prettyNumber(d.number)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: d.number.isEmpty ? p.faint : p.ink),
              ),
            ),
          ]),
          if (d.brief.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(d.brief, maxLines: 4, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, height: 1.5, color: p.sub)),
          ],
          if (!ready) ...[
            const SizedBox(height: 6),
            Text(s.status.label.$1, style: TextStyle(fontSize: 12, color: p.live)),
          ],
        ]),
      ),
      Expanded(
        child: a.lines.isEmpty
            ? const EmptyNote('누구에게 무슨 일로 걸까요?\n「슬랙에서 예시 연락처 번호 찾아봐」처럼 말해 주세요')
            : ListView(controller: chatScroll, padding: const EdgeInsets.fromLTRB(20, 16, 20, 12), children: [
                for (final l in a.lines) _ChatBubble(l),
                if (a.busy) Padding(padding: const EdgeInsets.only(top: 6), child: Text('…', style: TextStyle(color: p.faint))),
              ]),
      ),
      Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
        child: Row(children: [
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.line)),
              child: TextField(
                controller: input,
                style: TextStyle(fontSize: 14, color: p.ink),
                decoration: const InputDecoration(hintText: '비서에게 말하기'),
                onSubmitted: (_) => _send(),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(onPressed: a.busy ? null : _send, icon: Ico.of(Ico.send, a.busy ? p.faint : p.accent, size: 21)),
        ]),
      ),
    ]);
  }
}

class _ChatBubble extends StatelessWidget {
  final ChatLine l;
  const _ChatBubble(this.l);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (l.note) {
      return Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(l.text, style: TextStyle(fontSize: 12, color: p.faint)));
    }
    return Align(
      alignment: l.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        constraints: const BoxConstraints(maxWidth: 420),
        decoration: BoxDecoration(color: l.mine ? p.accent : p.rail, borderRadius: BorderRadius.circular(14)),
        child: SelectableText(l.text, style: TextStyle(fontSize: 14, height: 1.5, color: l.mine ? p.onAccent : p.ink)),
      ),
    );
  }
}

class _Record extends StatelessWidget {
  final File file;
  final AppState state;
  const _Record({required this.file, required this.state});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = file.readAsStringSync();
    final lines = text.split('\n');
    final sumAt = lines.indexWhere((l) => l.startsWith('## 요약'));
    final body = sumAt < 0 ? lines : lines.sublist(0, sumAt);
    final summary = sumAt < 0 ? '' : lines.sublist(sumAt + 1).join('\n').trim();
    final wav = file.path.replaceFirst(RegExp(r'\.md$'), '.wav');
    final hasWav = File(wav).existsSync();
    final playing = state.playingPath == wav;
    return ListView(padding: const EdgeInsets.fromLTRB(28, 24, 28, 24), children: [
      Row(children: [
        if (hasWav)
          Btn(playing ? '멈추기' : '녹음 듣기',
              icon: Ico.headphones,
              bg: playing ? p.accent : p.rail,
              fg: playing ? p.onAccent : p.ink,
              onTap: () => state.playRecording(playing ? null : wav)),
        const SizedBox(width: 8),
        Btn('파일 보기', bg: p.rail, fg: p.ink, onTap: () => Process.run('open', ['-R', hasWav ? wav : file.path])),
      ]),
      const SizedBox(height: 16),
      if (summary.isNotEmpty) ...[
        Text('요약', style: TextStyle(fontSize: 12, color: p.accent, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        SelectableText(summary, style: TextStyle(fontSize: 14, height: 1.7, color: p.ink)),
        const SizedBox(height: 18),
        Divider(height: 1, color: p.line),
        const SizedBox(height: 10),
      ],
      // 기록의 시각은 「[20:58:27.2]」처럼 소수점까지 적힌다 — 「[\d:]+」 로만 맞추면 한 줄도 안 읽혀 전사가 빈 화면이었다
      for (final l in body.where((l) => l.trim().isNotEmpty))
        if (RegExp(r'^\[[\d:.]+\] ([^:]+): (.*)$').firstMatch(l) case final m?)
          _Utterance(switch (m[1]) {
            '상대' => CallLine(Who.them, m[2]!),
            '나' => CallLine(Who.me, m[2]!),
            Config.owner => CallLine(Who.me, m[2]!, tag: 'owner'),
            '${Config.owner}(채팅)' => CallLine(Who.me, m[2]!, tag: 'typed'),
            '용건' => CallLine(Who.system, '용건 · ${m[2]}'),
            _ => CallLine(Who.system, m[1] == '지시' ? '지시 · ${m[2]}' : m[2]!),
          }),
    ]);
  }
}

class LiveCall extends StatefulWidget {
  final AppState state;
  const LiveCall({super.key, required this.state});

  @override
  State<LiveCall> createState() => _LiveCallState();
}

class _LiveCallState extends State<LiveCall> {
  final inject = TextEditingController();
  final scroll = ScrollController();
  Timer? tick;
  int seen = 0;

  @override
  void initState() {
    super.initState();
    tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final c = s.call!;
    final p = Palette.of(context);
    final ended = c.phase == CallPhase.ended;
    final live = c.phase == CallPhase.talking;
    if (s.lines.length != seen) {
      seen = s.lines.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      });
    }
    String elapsed() {
      final d = DateTime.now().difference(c.connectedAt!);
      return '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
    }

    final name = s.nameOf(c.number);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.fromLTRB(24, 18, 20, 16),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
        child: Row(children: [
          Avatar(name, size: 40),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name ?? prettyNumber(c.number), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.ink)),
              const SizedBox(height: 2),
              Row(children: [
                Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: live ? p.live : p.faint)),
                const SizedBox(width: 7),
                Text(_phaseName(c.phase), style: TextStyle(fontSize: 12, color: live ? p.live : p.sub, fontWeight: FontWeight.w600)),
                if (c.connectedAt != null) ...[
                  const SizedBox(width: 8),
                  Text(elapsed(), style: TextStyle(fontSize: 12, color: p.sub, fontFeatures: const [FontFeature.tabularFigures()])),
                ],
                if (name != null) ...[
                  const SizedBox(width: 8),
                  // 「닫기」 단추가 들어오면 자리가 줄어 번호가 넘쳤다
                  Flexible(child: Text(prettyNumber(c.number), maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.faint))),
                ],
              ]),
            ]),
          ),
          if (!ended) Btn('끊기', icon: Ico.end, bg: p.live, fg: Colors.white, onTap: s.endCall),
          if (ended) Btn('닫기', bg: p.ink, fg: p.bg, onTap: () => s.closeCall()),
        ]),
      ),
      if (!ended) _Controls(state: s, call: c),
      Expanded(
        child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(24, 16, 24, 20), children: [
          for (final l in s.lines) _Utterance(l),
        ]),
      ),
      if (!ended)
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
          child: Row(children: [
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.line)),
                child: TextField(
                  controller: inject,
                  style: TextStyle(fontSize: 14, color: p.ink),
                  decoration: const InputDecoration(hintText: '대신 말하기 — 바로 이 말을 한다'),
                  onSubmitted: (_) => _inject(),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton(onPressed: _inject, icon: Ico.of(Ico.send, p.accent, size: 21)),
          ]),
        ),
    ]);
  }

  void _inject() {
    widget.state.sayNow(inject.text);
    inject.clear();
  }

  static String _phaseName(CallPhase ph) => switch (ph) {
        CallPhase.preparing => '준비',
        CallPhase.dialing => '거는 중',
        CallPhase.ringing => '신호 가는 중',
        CallPhase.talking => '통화 중',
        CallPhase.ending => '끊는 중',
        CallPhase.ended => '끝남',
      };
}

/// 같이 듣기·소리 크기·직접 말하기
class _Controls extends StatelessWidget {
  final AppState state;
  final CallSession call;
  const _Controls({required this.state, required this.call});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = state, owner = call.ownerTalking;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Btn('듣기',
              icon: Ico.headphones,
              bg: s.listening ? p.accent : p.rail,
              fg: s.listening ? p.onAccent : p.ink,
              onTap: () => s.setListening(!s.listening)),
          // 창이 좁으면(폭 500 남짓) 음량 막대와 소리 크기가 먼저 줄어든다 — 고정 폭이면 오른쪽 단추가 넘쳤다
          Flexible(
            flex: 2,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(trackHeight: 2, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
                child: Slider(value: s.volume, max: 2, activeColor: p.accent, inactiveColor: p.line, onChanged: s.setVolume),
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  _Meter('상대', call.tap.themLevel, p.sub),
                  const SizedBox(width: 14),
                  _Meter(owner ? '나' : '비서', call.tap.meLevel, owner ? p.live : p.accent),
                ]),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Btn(owner ? '비서에게 넘기기' : '직접 말하기',
              icon: Ico.mic,
              bg: owner ? p.live : p.rail,
              fg: owner ? Colors.white : p.ink,
              onTap: () => s.setTakeOver(!owner)),
        ]),
        if (s.ownerError != null)
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(s.ownerError!, style: TextStyle(fontSize: 12, color: p.live))),
      ]),
    );
  }
}

class _Meter extends StatelessWidget {
  final String label;
  final ValueNotifier<double> level;
  final Color color;
  const _Meter(this.label, this.level, this.color);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.sub)),
      const SizedBox(width: 7),
      Container(
        width: 64,
        height: 6,
        decoration: BoxDecoration(color: p.line, borderRadius: BorderRadius.circular(3)),
        alignment: Alignment.centerLeft,
        child: ValueListenableBuilder<double>(
          valueListenable: level,
          builder: (_, v, _) => FractionallySizedBox(
            widthFactor: v,
            child: Container(decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
          ),
        ),
      ),
    ]);
  }
}

class _Utterance extends StatelessWidget {
  final CallLine l;
  const _Utterance(this.l);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (l.who == Who.system) {
      return Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(l.text, style: TextStyle(fontSize: 12, color: p.faint)));
    }
    final me = l.who == Who.me, owner = l.tag == 'owner' || l.tag == 'typed';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 46,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(owner ? '나' : (me ? '비서' : '상대'),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: owner ? p.live : (me ? p.accent : p.sub))),
          ),
        ),
        Expanded(child: SelectableText(l.heard, style: TextStyle(fontSize: 14.5, height: 1.6, color: p.ink))),
      ]),
    );
  }
}
