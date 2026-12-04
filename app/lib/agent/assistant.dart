import 'dart:convert';

import '../config.dart';
import '../contacts/contacts.dart';
import 'llm.dart';
import 'tools.dart';

/// 대화창의 한 줄 — 사람 말·비서 말·찾아본 것(회색 메모)
class ChatLine {
  final bool mine, note;
  final String text;
  ChatLine(this.text, {this.mine = false, this.note = false});
}

/// 대화로 정해 가는 걸 전화 — 화면 위 카드가 이것을 보여 준다
class CallDraft {
  String number = '', name = '', brief = '';
  bool get ready => number.length >= 3 && brief.trim().isNotEmpty;
}

/// 대신 전화 대화창 — 「슬랙에서 예시 연락처 번호 찾아봐」처럼 말로 시키면 빠른 모델이 찾기 도구로 번호를 찾고(헷갈리면 되묻고),
/// 용건을 정리해 걸 전화를 채우고, 사람이 걸자고 하면 건다. 칸·단추로 하던 일(받는 곳·용건·걸기)을 다 대화로 한다
class CallAssistant {
  final ContactBook book;

  /// 걸기 — 못 걸면 그 까닭
  final Future<String?> Function(CallDraft d) dial;
  CallAssistant({required this.book, required this.dial});

  final lines = <ChatLine>[];
  final draft = CallDraft();
  final _history = <Map<String, String>>[];
  bool busy = false;
  void Function()? onChange;

  // 대답을 기다리는 중에 새 대화를 열면, 늦게 온 앞 대화의 대답이 새 창에 끼지 않게 버린다
  int _talk = 0;

  // 사람이 걸 전화를 한 번 본 뒤에만 건다 — 모델이 고른 번호(동명이인 등)가 틀려도 확인 없이 걸리지 않게
  bool _draftShown = false, _numberChanged = false;

  static final _yes = RegExp(r'걸어|걸자|걸어줘|전화해|전화 해|다시 ?(해|걸)|^(응|어|네|넵|예|ㅇㅇ|그래|좋아|오케이|ok|ㄱㄱ|고)[\s.!~]*$', caseSensitive: false);

  String get _system => '''너는 ${Config.owner} 님의 전화 비서 창이다. 사람과 짧게 대화해 누구에게 무슨 용건으로 전화를 걸지 정한다.
- 번호는 지어내지 않는다. phonebook(폰 연락처)부터 보고, 없으면 slack_people(회사 슬랙 프로필 — 동료 번호는 대개 여기 있다)·contacts(회사 디렉터리)·slack·mail·memory 로 찾는다. 사람이 「슬랙에서」처럼 찾을 곳을 짚으면 거기부터 본다(슬랙은 slack_people 먼저).
- 한 곳에서 못 찾았으면 다른 곳도 찾아볼지 되묻지 말고, 남은 곳을 이어서 찾아본 뒤에 대답한다.
- 같은 이름이 여럿이거나 확실하지 않으면 후보를 보여 주고 되묻는다.
- 번호를 찾았으면 대답하기 전에 같은 차례에 set_call 로 걸 전화를 채운다(용건이 아직 없으면 번호·이름만). 용건이 정해지면 다시 set_call.
- 통화는 나쵸 전이중 엔진이 한다. 용건 메모는 엔진이 배운 꼴로 쓴다: 첫 줄은 용건을 짧게 한 마디로(「토요일 저녁 두 명 예약」), 그 아래 줄마다 통화에서 알아야 할 사실을 하나씩 짧게(「예약자 이름은 ${Config.owner}」「저녁 여섯 시나 여덟 시가 좋음」「결제는 정하지 않음」). 긴 지시문·따옴표 속 대사는 쓰지 않는다. 사람이 말하지 않은 약속·결제는 넣지 않는다.
- 엔진은 아는 사실은 바로 대답하지만 모르는 것은 못 찾고 얼버무린다. 상대가 되물을 만한 것(주인이 지금 뭐 하는지, 왜 직접 안 걸고 비서가 거는지, 언제 다시 연락할 수 있는지)을 사람 말이나 도구(schedule 등)로 아는 만큼 용건 메모에 사실로 적어 둔다. 모르는 것은 지어 적지 않는다.
- 엔진은 통화 중에 번호를 누르지 못하고 일정·메일도 못 찾는다. 번호를 눌러야 하는 자동 안내(ARS) 전화는 아직 못 한다고 말하고, 통화에 필요한 사실(되는 시간 등)은 걸기 전에 네가 찾아 용건 메모에 적는다.
- 채운 뒤 「예시 연락처 님(010-…)께 ○○ 여쭙는 전화를 걸까요?」처럼 한 번 확인한다. 그 뒤 사람이 걸라고 하면(걸어·걸어줘·응) 다시 묻지 말고 place_call — 용건을 조금 고쳐 달라는 말과 같이 왔으면 set_call 로 고치고 바로 건다. 번호가 바뀐 때만 다시 확인한다.
- 걸면 통화 화면으로 넘어가고, 통화가 끝나면 이 창에 [통화 기록](누른 번호·시스템 줄까지)과 [통화 결과]가 온다. 사람이 「왜 그랬어」
  하면 기록을 보고 무엇을 왜 그렇게 했는지 솔직히 답한다. 「다시 해」 하면 고칠 점을 용건에 담아 set_call 로 고치고 바로 place_call.
- 한국어로 짧게, 존댓말로 답한다. 목록·기호 없이.
- 지금은 ${DateTime.now().toString().substring(0, 16)}.''';

  List<Map<String, dynamic>> get _tools => [
        ...CallTools.specs(incoming: false),
        _tool('phonebook', '폰 연락처에서 이름으로 번호를 찾는다(가장 먼저 볼 곳).', {'name': '이름 일부'}),
        _tool('slack_people', '회사 슬랙 프로필에서 사람을 이름으로 찾는다 — 전화번호·직함. 「슬랙에서 ○○님 번호」는 이것.', {'name': '이름 일부(님·씨 빼고)'}),
        _tool('set_call', '걸 전화를 채운다. 바꿀 칸만 주면 된다.', {
          'number': '번호(숫자만)',
          'name': '상대 이름',
          'brief': '용건 메모 — 첫 줄은 짧은 용건, 아래 줄마다 알아야 할 사실 하나',
        }, required: const []),
        _tool('place_call', '채운 전화를 건다 — 사람이 걸라고 했을 때만.', const {}, required: const []),
      ];

  static Map<String, dynamic> _tool(String name, String desc, Map<String, String> params, {List<String>? required}) => {
        'type': 'function',
        'function': {
          'name': name,
          'description': desc,
          'parameters': {
            'type': 'object',
            'properties': {for (final p in params.entries) p.key: {'type': 'string', 'description': p.value}},
            'required': required ?? params.keys.toList(),
          },
        },
      };

  void _add(ChatLine l) {
    lines.add(l);
    onChange?.call();
  }

  /// 통화 탭 키패드에서 넘어온 번호
  void prefill(String number) {
    draft.number = number;
    _history.add({'role': 'user', 'content': '[화면] 통화 탭에서 번호 $number 를 넘겼다. 이 번호로 걸 용건을 묻는다.'});
    _add(ChatLine('번호 $number 를 넘겨받았다', note: true));
    _draftShown = true;
  }

  Future<void> say(String text) async {
    final t = text.trim();
    if (t.isEmpty || busy) return;
    _add(ChatLine(t, mine: true));
    _history.add({'role': 'user', 'content': t});
    final shownBefore = _draftShown;
    final talk = _talk;
    _numberChanged = false;
    busy = true;
    onChange?.call();
    try {
      // 찾을 곳이 여섯이라(폰·슬랙 프로필·디렉터리·슬랙 글·메일·메모) 한 곳씩 보면 여섯 차례로는 모자랐다
      const rounds = 9;
      for (var round = 0; round < rounds; round++) {
        final last = round == rounds - 1;
        final msgs = [
          {'role': 'system', 'content': _system},
          ..._history.length > 40 ? _history.sublist(_history.length - 40) : _history,
          // 도구를 뺀 마지막 차례에 아무 말도 안 해 「네.」만 나간 적이 있다
          if (last) {'role': 'user', 'content': '[화면] 더 찾지 말고, 지금까지 찾은 것으로 사람에게 대답한다.'},
        ];
        final r = await Llm.chatTools(Config.fastModel, msgs, last ? const [] : _tools,
            limit: const Duration(seconds: 25), maxTokens: 500);
        if (talk != _talk) return;
        if (r == null) {
          _add(ChatLine('대답이 늦습니다. 다시 말씀해 주십시오.'));
          return;
        }
        // 번호를 찾아 말로만 알리고 칸을 안 채우는 일이 있었다 — 말한 번호가 칸과 다르면 set_call 을 꼭 부르게 다시 묻는다
        final said = RegExp(r'01[016789]-?\d{3,4}-?\d{4}').firstMatch(r.text)?.group(0)?.replaceAll('-', '');
        if (r.calls.isEmpty && said != null && said != draft.number && !last) {
          _history.add({'role': 'user', 'content': '[화면] 찾은 번호 $said 를 set_call 로 채우고 나서 대답한다.'});
          continue;
        }
        if (r.calls.isEmpty) {
          final reply = r.text.isEmpty ? '네.' : r.text;
          _history.add({'role': 'assistant', 'content': reply});
          _add(ChatLine(reply));
          return;
        }
        final notes = <String>[];
        for (final (name, args) in r.calls) {
          if (talk != _talk) return;
          notes.add('[$name ${jsonEncode(args)}] → ${await _run(name, args, t, shownBefore)}');
        }
        if (talk != _talk) return;
        _history.add({'role': 'user', 'content': '[도구 결과 — 사람은 못 봤다]\n${notes.join('\n')}'});
      }
    } finally {
      if (talk == _talk) busy = false;
      onChange?.call();
    }
  }

  Future<String> _run(String name, Map<String, dynamic> a, String userSaid, bool shownBefore) async {
    String s(String k) => '${a[k] ?? ''}'.trim();
    switch (name) {
      case 'phonebook':
        _add(ChatLine('찾아봄 · 폰 연락처「${s('name')}」', note: true));
        final hits = book.search(s('name'), limit: 6);
        return hits.isEmpty ? '(없음)' : hits.map((e) => '${e.$1} ${e.$2}').join('\n');
      case 'slack_people':
        _add(ChatLine('찾아봄 · 슬랙 프로필「${s('name')}」', note: true));
        return CallTools.slackPeople(s('name'));
      case 'set_call':
        final n = s('number').replaceAll(RegExp(r'\D'), '');
        if (n.isNotEmpty && n != draft.number) {
          draft.number = n;
          _numberChanged = true;
        }
        if (s('name').isNotEmpty) draft.name = s('name');
        if (s('brief').isNotEmpty) draft.brief = s('brief');
        _draftShown = true;
        onChange?.call();
        return '채웠다: ${draft.name} ${draft.number} / ${draft.brief}';
      case 'place_call':
        if (!draft.ready) return '아직 못 건다 — 번호와 용건을 먼저 채운다';
        // 사람이 채운 전화를 본 뒤 걸라고 한 때만 — 모델이 확인 없이 바로 거는 것을 막는다
        // 이번 차례에 번호가 바뀌었으면 그 번호는 아직 사람이 못 봤다
        if (!shownBefore || _numberChanged || !_yes.hasMatch(userSaid)) return '아직 안 걸었다 — 번호·이름·용건을 보여 주고 걸지 물어본다';
        final err = await dial(draft);
        if (err != null) return '못 걸었다: $err';
        _add(ChatLine('${draft.name.isEmpty ? draft.number : draft.name}께 거는 중', note: true));
        return '걸었다 — 통화 화면으로 넘어간다';
      default:
        _add(ChatLine('찾아봄 · $name「${a.values.join(' ')}」', note: true));
        return CallTools.run(name, a);
    }
  }

  /// 이 창에서 건 통화가 끝났다 — 받아쓴 통화를 용건에 맞춰 한두 문장으로 줄여 이 창에 알린다(「날씨 알아봐」 하고 걸었는데
  /// 결과가 어디에도 안 왔다)
  Future<void> report(String brief, List<String> talk) async {
    if (talk.isEmpty) {
      _add(ChatLine('통화가 이어지지 않았습니다.'));
      return;
    }
    final body = talk.length > 120 ? talk.sublist(talk.length - 120) : talk;
    // 통화 뒤에도 「왜 그랬어」「다시 해」를 할 수 있게 기록 전체를 대화에 남긴다
    _history.add({'role': 'user', 'content': '[통화 기록 — 사람은 통화 화면에서 봤다]\n${body.join('\n')}'});
    final sum = await Llm.chat(Config.fastModel, [
      {
        'role': 'system',
        'content': '전화 통화 받아쓰기를 보고, 용건에 비춰 알아낸 것·정한 것·못 한 것을 한두 문장(존댓말)으로 알린다. 받아쓰기라 틀린 글자가 있을 수 있다. 지어내지 않는다.',
      },
      {'role': 'user', 'content': '[용건] $brief\n[통화]\n${body.join('\n')}'},
    ], limit: const Duration(seconds: 20), maxTokens: 300);
    final t = sum ?? '통화가 끝났습니다. 결과는 왼쪽 지난 통화 기록에서 보실 수 있습니다.';
    _history.add({'role': 'user', 'content': '[통화 결과] $t'});
    _add(ChatLine(t));
  }

  /// 새 대화 — 통화를 건 뒤나 사람이 새로 시작할 때
  void reset() {
    _talk++;
    busy = false;
    lines.clear();
    _history.clear();
    draft
      ..number = ''
      ..name = ''
      ..brief = '';
    _draftShown = false;
    onChange?.call();
  }
}
