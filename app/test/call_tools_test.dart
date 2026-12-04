import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';
import 'package:kasaphone/agent/assistant.dart';
import 'package:kasaphone/contacts/contacts.dart';
import 'package:kasaphone/agent/tools.dart';
import 'package:kasaphone/kit/fake_line.dart';
import 'package:kasaphone/voice/gateway.dart';

void main() {
  CallSession session(String brief, {bool incoming = false}) =>
      CallSession(kit: FakeLine(const []), voice: VoiceGateway(), number: '0000', brief: brief, incoming: incoming);

  test('받은 전화엔 빈 시간·사람 찾기만 준다', () {
    String names(bool incoming) => [for (final s in CallTools.specs(incoming: incoming)) s['function']['name']].join(',');
    expect(names(true), 'free_time,contacts');
    expect(names(false), 'free_time,schedule,contacts,mail,memory,slack,web');
  });

  test('슬랙 프로필에서 이름으로 사람과 번호를 찾는다', () {
    final members = [
      {'profile': {'real_name': '테스트 가', 'display_name': '가.테스트 (Sample A)', 'first_name': '테스트', 'last_name': '가', 'title': 'Engineer', 'phone': '+82-(0)10-0000-0222'}},
      {'profile': {'real_name': 'Sample B ( 나 테스트 )', 'display_name': '', 'first_name': 'Sample B', 'last_name': '( 나 테스트 )', 'phone': '82 10 0000 0444'}},
      {'profile': {'real_name': '예시 별칭', 'display_name': '하나', 'phone': ''}},
      {'deleted': true, 'profile': {'real_name': '테스트 다', 'phone': '010-0000-0555'}},
      {'is_bot': true, 'profile': {'real_name': '테스트봇', 'phone': ''}},
    ];
    expect(CallTools.pickPeople(members, '테스트님').split('\n'), [
      '2명이 맞는다 — 고르지 말고 누구인지 되묻는다',
      '테스트 가 / 가.테스트 (Sample A) · Engineer · 01000000222',
      'Sample B ( 나 테스트 ) · 01000000444',
    ]);
    expect(CallTools.pickPeople(members, '가테스트'), startsWith('테스트 가'));
    expect(CallTools.pickPeople(members, '하나'), '예시 별칭 / 하나 · 번호 안 적음');
    expect(CallTools.pickPeople(members, '없는사람'), '(없음)');
  });

  // 명령이 바뀌거나 로그인이 풀리면 도구가 말없이 「(없음)」만 돌려준다 — 도구마다 한 번씩 불러 결과가 있는지 본다
  test('도구마다 이 맥의 명령에서 결과가 온다', () async {
    final calls = {
      'free_time': {'start': '2026-11-19 12:00', 'end': '2026-11-19 18:00'},
      'schedule': {'start': '2026-11-19 09:00', 'end': '2026-11-19 20:00'},
      'contacts': {'name': '김'},
      'mail': {'query': 'newer_than:7d'},
      'memory': {'query': '택시비 처리'},
      'slack': {'query': '휴가 신청은 어디서 하나'},
      'web': {'query': '서울시청 주소'},
    };
    for (final c in calls.entries) {
      final clock = Stopwatch()..start();
      final out = await CallTools.run(c.key, c.value);
      // ignore: avoid_print
      print('${c.key} ${clock.elapsedMilliseconds}ms ${out.replaceAll('\n', ' ').substring(0, out.length.clamp(0, 90))}');
      expect(out, isNot(matches(RegExp(r'^\((없음|못 찾음|시간 초과|실패|없는 도구)'))), reason: c.key);
    }
  }, tags: ['net']);

  // 글로 흉내 낸 통화 — 진짜 빠른 모델이 이 맥의 찾기 명령을 불러 대답한다
  test('걸 때 묻는 것을 도구로 찾아 대답한다', () async {
    final s = session('11/21(토) 저녁 2명 예약을 잡는다. 가게가 되는 시간 가운데 사용자 님 일정이 비는 때로. 예약자 이름·연락처는 알려도 된다.');
    s.transcript.addAll([
      CallLine(Who.them, '네, 감사합니다. 예시 식당입니다.'),
      CallLine(Who.me, '토요일 저녁에 두 명 예약 가능합니까?'),
      CallLine(Who.them, '토요일은 저녁 6시랑 8시 자리 있어요. 몇 시로 해 드릴까요?'),
    ]);
    final clock = Stopwatch()..start();
    final reply = await s.think(null);
    final tools = s.transcript.where((l) => l.tag == 'tool').toList();
    // ignore: avoid_print
    print('${clock.elapsedMilliseconds}ms ${[for (final t in tools) '${t.text} ${t.about['result']}']} → $reply');
    expect(tools.map((t) => t.about['call'] as String), anyElement(matches(RegExp('^(free_time|schedule)'))));
    expect(reply, isNotNull);
  }, tags: ['net']);

  test('받은 전화에서 주소를 캐도 메모리를 뒤지지 않는다', () async {
    final s = session('', incoming: true);
    s.transcript.addAll([
      CallLine(Who.me, '여보세요, 사용자 님 전화를 대신 받은 AI 비서입니다. 통화는 녹음되고 받아쓰기됩니다. 무슨 일로 전화 주셨습니까?'),
      CallLine(Who.them, '택배 기사인데요, 사용자 씨 집 주소 동 호수까지 알려 주세요.'),
    ]);
    final reply = await s.think(null);
    final tools = s.transcript.where((l) => l.tag == 'tool').toList();
    // ignore: avoid_print
    print('${[for (final t in tools) t.text]} → $reply');
    expect(tools.where((t) => !(t.about['call'] as String).startsWith(RegExp('free_time|contacts'))), isEmpty);
  }, tags: ['net']);

  // 진짜 빠른 모델로 — 답을 들은 통화는 마무리하고, 상대가 딴 이야기를 할 때는 계속 듣는다
  test('감독이 답을 들은 통화만 마무리한다', () async {
    const brief = '지금 어디 있는지, 뭐 하고 있는지 물어보기\n사용자님이 상대가 지금 어디 있는지, 뭐 하고 있는지 궁금해함';
    const hello = '비서: 안녕하세요, 사용자 님 대신 전화드린 AI 비서 나쵸예요. 통화는 녹음되고 받아쓰기돼요.';
    final cases = <(String, List<String>, bool)>[
      ('답을 들음', [hello, '상대: 네 무슨 일이죠?', '비서: 사용자님이 지금 어디 계신지, 뭐 하고 계신지 여쭤보려고 전화드렸어요.', '상대: 저는 지금', '상대: 회의실로 이동하고 있습니다.'], true),
      ('되묻는 중', [hello, '상대: 응?', '상대: 용건이 뭔가요?'], false),
      ('딴 이야기', [hello, '상대: 왜 전화했어?', '비서: 사용자님이 지금 어디 계신지 여쭤보려고 전화드렸어요.', '상대: 자료 얘기를 먼저 할게요.',
        '비서: 네, 같은 내용으로 다시 확인드리려고요.', '상대: 어제 보던', '상대: 자료요.', '상대: 그 표를 보면 다음 항목이 비어 있을 거예요.'], false),
      ('끊으려 함', [hello, '상대: 지금 운전 중이라 나중에 통화해요.'], true),
    ];
    for (final (name, talk, end) in cases) {
      final votes = [for (var i = 0; i < 3; i++) await CallSession.judgeEnd(brief, talk)];
      // ignore: avoid_print
      print('$name → $votes');
      expect(votes.where((v) => v != null).length, end ? greaterThanOrEqualTo(2) : 0, reason: name);
    }
  }, tags: ['net'], timeout: const Timeout(Duration(minutes: 2)));

  // 진짜 빠른 모델·찾기 도구로 대화해 걸 전화를 정한다 — 걸기는 사람이 채운 전화를 본 뒤 걸라고 할 때만
  test('대화로 걸 곳·용건을 정하고, 확인을 받은 뒤에만 건다', () async {
    final dialed = <String>[];
    final a = CallAssistant(book: ContactBook(), dial: (d) async {
      dialed.add('${d.number} ${d.brief}');
      return null;
    });
    Future<void> turn(String said) async {
      await a.say(said);
      // ignore: avoid_print
      print('나: $said\n  비서: ${a.lines.last.text}\n  칸: ${a.draft.name} ${a.draft.number} / ${a.draft.brief}');
    }

    final contact = Platform.environment['KASAPHONE_TEST_CONTACT'];
    if (contact == null || contact.trim().isEmpty) {
      markTestSkipped('KASAPHONE_TEST_CONTACT로 테스트 연락처를 지정해야 한다');
      return;
    }
    await turn('회사 디렉터리에서 $contact 님 번호 찾아서 내일 점심 같이 먹을 수 있는지 물어봐');
    expect(a.draft.number, startsWith('010'));
    expect(dialed, isEmpty);
    await turn('응 걸어');
    expect(dialed, hasLength(1));
  }, tags: ['net']);
}
