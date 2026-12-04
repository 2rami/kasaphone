// 전이중 엔진에 주는 통화 프롬프트가 엔진이 배운 꼴(nacho-duplex gen_dialogues.py system_text)과 줄 하나까지 같은지
import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';

void main() {
  test('주인과 하는 시험 통화', () {
    expect(
      CallSession.duplexProfile('사용자', incoming: false, ownerLine: true, brief: '- 오늘 오후 세 시에 치과 예약이 있음\n내일 오전 열 시에 기획 회의'),
      'full-duplex phone call. speaker 0 is 나쵸, the assistant.\n'
      '역할: 사용자 님 대신 전화를 받고 거는 AI 비서. 사람인 척하지 않고, 모르는 것은 지어내지 않는다.\n'
      '지금 통화: 주인 본인과 통화\n'
      '주인 호칭: 사용자님\n'
      '미리 아는 것:\n'
      '- 오늘 오후 세 시에 치과 예약이 있음\n'
      '- 내일 오전 열 시에 기획 회의\n'
      '도구: 검색, 메모',
    );
  });

  test('걸려 온 전화 — 앱이 먼저 튼 안내를 아는 것에 적는다', () {
    final hello = CallSession.duplexGreeting('사용자');
    expect(CallSession.discloses(hello), isTrue);
    expect(
      CallSession.duplexProfile('사용자', incoming: true, name: '예시 연락처', said: hello).split('\n').sublist(2),
      [
        '지금 통화: 밖에서 걸려 온 전화를 대신 받음(상대: 예시 연락처)',
        '주인 호칭: 사용자님',
        '미리 아는 것:',
        '- 사용자님은 지금은 통화가 어려움(까닭은 모름)',
        '- 통화가 이어지자마자 「$hello」라고 이미 말했음',
        '도구: 메모',
      ],
    );
  });

  test('거는 전화 — 용건 메모의 첫 줄은 용건, 아래 줄은 아는 것', () {
    expect(
      CallSession.duplexProfile('사용자', incoming: false, name: '예시 연락처', brief: '내일 점심 같이 먹을지 물어보는 전화\n내일 점심 열두 시 반\n회사 앞 국밥집 생각 중').split('\n').sublist(2),
      [
        '지금 통화: 주인 대신 거는 전화(용건: 내일 점심 같이 먹을지 물어보는 전화)',
        '주인 호칭: 사용자님',
        '미리 아는 것:',
        '- 전화를 받는 사람: 예시 연락처',
        '- 내일 점심 열두 시 반',
        '- 회사 앞 국밥집 생각 중',
        '도구: 메모',
      ],
    );
  });

  test('「끊어도 될까요?」의 대답 — 그러라는 말뿐인지, 덧붙인 말이 있는지', () {
    for (final yes in ['네.', '네, 들어가세요.', '아 네 알겠습니다 수고하세요', '예 끊으셔도 돼요', '어 그래요 감사합니다', '']) {
      expect(CallSession.justYes(yes), isTrue, reason: yes);
    }
    for (final more in ['아 잠깐만요, 저녁에 전화하라고 전해 주세요.', '사용자는 뭐 한대요?', '네 근데 내일 몇 시에 봐요?']) {
      expect(CallSession.justYes(more), isFalse, reason: more);
    }
  });

  test('감독이 댄 말이 상대 말에 정말 있을 때만 마무리한다', () {
    final theirs = ['자료 얘기를 먼저 할게요.', '어제 보던 자료죠.', '그 표를 보면 다음 항목이 비어 있을 거예요.'];
    expect(CallSession.quoted('어제 보던 자료죠', theirs), isTrue);
    expect(CallSession.quoted('지금 문서가 열려 있어요', theirs), isFalse);
    expect(CallSession.quoted('', theirs), isFalse);
    expect(CallSession.quoted('회의실로 이동하고 있습니다', ['회의실로 이동하고 있습니다.']), isTrue);
  });

  test('아는 것이 없으면 「없음」', () {
    expect(CallSession.duplexProfile('사용자', incoming: false, ownerLine: true), contains('\n미리 아는 것: 없음\n'));
  });

  test('거는 전화의 안내도 AI 비서와 녹음을 밝힌다', () {
    expect(CallSession.discloses(CallSession.duplexDisclose('사용자')), isTrue);
  });
}
