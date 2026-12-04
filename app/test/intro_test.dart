import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';

void main() {
  test('모델이 붙인 자기소개를 뺀다', () {
    expect(
        CallSession.dropIntro('안녕하세요, 사용자 님 대신 전화드린 AI 비서입니다. 후드 샘플 1벌 제작 문의드리려고 하는데요, 가능한지 여쭤봐도 될까요?'),
        '후드 샘플 1벌 제작 문의드리려고 하는데요, 가능한지 여쭤봐도 될까요?');
    expect(CallSession.dropIntro('네, 그럼 비용이 얼마인지요?'), '네, 그럼 비용이 얼마인지요?');
  });

  test('첫 대답이 「안녕하세요, …」로 시작해도 인사를 두 번 하지 않는다', () {
    expect(CallSession.dropIntro('안녕하세요, 시험 통화라서요. 제 목소리가 또렷하게 들리시나요?'), '시험 통화라서요. 제 목소리가 또렷하게 들리시나요?');
    // 상대가 「여보세요」로 먼저 받으면 「네, 안녕하세요」로 시작한다
    expect(CallSession.dropIntro('네, 안녕하세요. 후드 샘플 한 벌 제작이 가능한지 여쭤보려고 전화드렸습니다. 품번은 SAMPLE-01입니다.'),
        '후드 샘플 한 벌 제작이 가능한지 여쭤보려고 전화드렸습니다. 품번은 SAMPLE-01입니다.');
    expect(CallSession.dropIntro('네, 안녕하세요, 후드 샘플 한 벌 제작이 가능할까요?'), '후드 샘플 한 벌 제작이 가능할까요?');
    expect(CallSession.dropIntro('네, 예시 연락처 님 안녕하세요. 후드 샘플 1벌 제작이 가능한지 여쭤보려고요.'), '후드 샘플 1벌 제작이 가능한지 여쭤보려고요.');
  });

  test('첫 마디가 AI 비서·녹음 안내를 스스로 하면 앱 안내를 덧붙이지 않는다', () {
    expect(CallSession.discloses('네 안녕하세요, 사용자 님 대신 전화드린 AI 비서예요. 통화는 녹음되고 받아쓰기돼요. 후드 샘플 여쭤보려고요.'), isTrue);
    expect(CallSession.discloses('네 안녕하세요, 후드 샘플 여쭤보려고 전화드렸어요.'), isFalse);
    expect(CallSession.discloses('AI 비서입니다. 후드 샘플 여쭤보려고요.'), isFalse);
  });

  test('앱이 하는 안내·인사는 미리 구운 말 묶음에 있다', () {
    final groups = jsonDecode(File('../clips/phone.json').readAsStringSync()) as List;
    final say = {for (final g in groups) ...(g['say'] as List).cast<String>()};
    expect(say, contains(CallSession.disclose('사용자')));
    expect(say, contains(CallSession.greeting('사용자')));
    expect(say, contains(CallSession.whoAmI('사용자')));
    expect(say, contains(CallSession.myName));
    expect(CallSession.discloses(CallSession.disclose('사용자')), isTrue);
    for (final g in groups) {
      expect((g['takes'] as List).length, 10, reason: '${g['name']} 은 말투를 바꾼 판 10개');
    }
  });

  test('맞장구 뒤의 대답은 같은 말로 다시 시작하지 않는다', () {
    expect(CallSession.dropRepeat('네, 알겠습니다. 사용자 님께 전해 드릴게요.', '네, 알겠습니다.'), '사용자 님께 전해 드릴게요.');
    expect(CallSession.dropRepeat('네, 오늘은 안 되고 내일이 좋으시군요.', '네, 잠시만요.'), '오늘은 안 되고 내일이 좋으시군요.');
    expect(CallSession.dropRepeat('아, 죄송해요. 제가 늦었죠.', '아, 죄송해요.'), '제가 늦었죠.');
    expect(CallSession.dropRepeat('네.', '네.'), '');
  });

  test('맞장구는 모두 미리 구운 말이다', () {
    final groups = jsonDecode(File('../clips/phone.json').readAsStringSync()) as List;
    final baked = {for (final g in groups) ...(g['say'] as List).cast<String>(), for (final g in groups) ...(g['takes'] as List).cast<String>()};
    for (final o in CallSession.openers.values) {
      expect(baked, contains(o.$2));
    }
  });

  test('첫 대답이 인사뿐이면 앱 안내만 한다', () {
    expect(CallSession.dropIntro('네, 안녕하세요.'), '');
    expect(CallSession.dropIntro('네, 안녕하십니까.'), '');
    expect(CallSession.dropIntro('네, 안녕하십니까. 아까 시험 통화에서 소리가 끊긴다고 하셔서 다시 걸었습니다.'), '아까 시험 통화에서 소리가 끊긴다고 하셔서 다시 걸었습니다.');
  });
}
