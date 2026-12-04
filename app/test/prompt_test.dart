import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';
import 'package:kasaphone/kit/fake_line.dart';
import 'package:kasaphone/voice/gateway.dart';

void main() {
  CallSession session() => CallSession(kit: FakeLine(const []), voice: VoiceGateway(), number: '0000', brief: '시험');

  test('끊긴 말은 상대가 들은 데까지만 내 말로 남고, 못 한 말은 따로 알린다', () {
    final s = session();
    s.transcript.addAll([
      CallLine(Who.them, '여보세요?'),
      CallLine(Who.me, '네, 저는 AI 비서고요, 통화는 녹음돼요. 지금 목소리 잘 들리세요?'),
      CallLine(Who.system, '지시', tag: 'hint'),
      CallLine(Who.system, '끊김', tag: 'cut', about: {'said': '네, 저는 AI 비서고요,', 'unsaid': '통화는 녹음돼요. 지금 목소리 잘 들리세요?'}),
      CallLine(Who.them, '이름이 뭐예요?', about: {'kind': 'interrupt'}),
    ]);
    final m = s.prompt(null);
    expect(m[2], {'role': 'assistant', 'content': '네, 저는 AI 비서고요,'});
    expect(m[3]['role'], 'user');
    expect(m[3]['content'], contains('못 한 말: 「통화는 녹음돼요. 지금 목소리 잘 들리세요?」'));
    expect(m[3]['content'], endsWith('[상대] 이름이 뭐예요? (내 말을 끊고)'));
  });

  test('한 마디도 못 들린 말은 내 말로 남기지 않는다', () {
    final s = session();
    s.transcript.addAll([
      CallLine(Who.them, '여보세요?'),
      CallLine(Who.me, '지금 목소리 잘 들리세요?'),
      CallLine(Who.system, '끊김', tag: 'cut', about: {'said': '', 'unsaid': '지금 목소리 잘 들리세요?'}),
      CallLine(Who.them, '끊겼나요?'),
    ]);
    expect(s.prompt(null).where((m) => m['role'] == 'assistant'), isEmpty);
  });

  test('사람이 직접 한 말은 주인의 말로 대답 모델에게 넘긴다', () {
    final s = session();
    s.transcript.addAll([
      CallLine(Who.them, '예약 시간 바꿀 수 있어요?'),
      CallLine(Who.system, '사용자 님이 직접 말한다'),
      CallLine(Who.me, '토요일 여섯 시로 바꿔 주세요.', tag: 'owner'),
      CallLine(Who.them, '네, 바꿔 드렸습니다.'),
    ]);
    final m = s.prompt(null);
    expect(m.where((x) => x['role'] == 'assistant'), isEmpty);
    expect(m.last['content'], '[상대] 예약 시간 바꿀 수 있어요?\n[사용자 님이 직접 상대에게 말했다] 토요일 여섯 시로 바꿔 주세요.\n[상대] 네, 바꿔 드렸습니다.');
  });

  test('채팅으로 시킨 말은 대답 모델의 말이 아니라 주인이 시킨 말로 넘긴다', () {
    final s = session();
    s.transcript.addAll([
      CallLine(Who.them, '뭐 해?'),
      CallLine(Who.me, '말랑말랑', tag: 'typed'),
      CallLine(Who.them, '뭐라고?'),
    ]);
    final m = s.prompt(null);
    expect(m.where((x) => x['role'] == 'assistant'), isEmpty);
    expect(m.last['content'], contains('채팅으로 써서 네 목소리로 상대에게 말했다 — 네가 지은 말이 아니다] 말랑말랑'));
  });

  test('귀가 고쳐 보낸 조각은 그 몫만 바꿔 대답 모델에게 넘긴다', () {
    final s = session();
    s.transcript.add(CallLine(Who.them, '다음 일정도 저는 잡아 주색.', about: {
      'pieces': [
        {'id': 7, 'text': '다음 일정도'},
        {'id': 8, 'text': '저는 잡아 주색.'},
      ],
    }));
    // 다른 귀(Whisper)가 고친 글 쪽을 들었을 때만 믿는다
    s.applyFix({'id': 8, 'text': '저는 잡아 주색.', 'fixed': '잡아 주세요?', 'second': '저는 잡아 주색'});
    expect(s.transcript.first.fixed, isNull);
    s.applyFix({'id': 8, 'text': '저는 잡아 주색.', 'fixed': '잡아 주세요?', 'second': '잡아 주세요'});
    expect(s.transcript.first.heard, '다음 일정도 잡아 주세요?');
    expect(s.transcript.last.text, contains('고쳐 들음'));
    expect(s.prompt(null).last['content'], startsWith('[상대] 다음 일정도 잡아 주세요?'));
    // 한두 글자 말은 고친 글을 안 믿는다
    s.transcript.add(CallLine(Who.them, '뭐?', about: {
      'pieces': [
        {'id': 9, 'text': '뭐?'},
      ],
    }));
    s.applyFix({'id': 9, 'text': '뭐?', 'fixed': '연마', 'second': '연마'});
    expect(s.transcript.where((l) => l.who == Who.them).last.heard, '뭐?');
    // 고친 글이 같으면 줄을 안 바꾼다 — 보강 줄은 기분이 붙었을 때 한 번만
    final n = s.transcript.length;
    s.applyFix({'id': 7, 'text': '다음 일정도', 'fixed': '다음 일정도.', 'second': '다음 일정도'});
    expect(s.transcript.length, n);
    s.applyFix({'id': 7, 'text': '다음 일정도', 'mood': '즐거움'});
    s.applyFix({'id': 7, 'text': '다음 일정도', 'mood': '즐거움'});
    expect(s.transcript.length, n + 1);
  });

  test('앞 대답에서 한 물음을 또 붙이면 뺀다', () {
    const before = '하하, 재미있게 받아 주셔서 감사합니다. 그런데 지금 제 목소리 잘 들리십니까?';
    expect(CallSession.dropAskedAgain('하하, 제 이름은 나쵸입니다! 그런데 지금 제 목소리 잘 들리십니까?', before), '하하, 제 이름은 나쵸입니다!');
    // 새 물음은 둔다 — 「~니까」 끝만 같은 물음을 같은 물음으로 보지 않는다
    const ok = '네, 잘 들리신다니 다행입니다! 대답은 빠르게 들리십니까?';
    expect(CallSession.dropAskedAgain(ok, '이번엔 제 소리가 끊기지 않고 잘 들리십니까?'), ok);
    expect(CallSession.dropAskedAgain('네. 괜찮으십니까?', '잘 들리십니까?'), '네. 괜찮으십니까?');
    // 물음 하나뿐이면 그대로 — 대답이 비면 안 된다
    expect(CallSession.dropAskedAgain('목소리 잘 들리십니까?', '지금 목소리 잘 들리십니까?'), '목소리 잘 들리십니까?');
  });
}
