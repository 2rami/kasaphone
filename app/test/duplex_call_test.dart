// 키트 없이 전이중 엔진과 통화 한 통을 끝까지: 가짜 상대 대사 → 음성 서버 나쵸 전이중 엔진(듣기·대답·말하기) → 가짜 회선.
// 진짜 엔진을 쓰니 엔진이 떠 있고(음성 서버 ~/duplex-test/run-live.sh) 사무실 랜이나 넷버드일 때만 돈다:
//   flutter test test/duplex_call_test.dart --run-skipped --tags dgx
// 엔진은 한 번에 한 통화만 받는다 — 누가 통화 중이면 「다른 통화가 이어지고 있어요」로 끝난다
@Tags(['dgx'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';
import 'package:kasaphone/kit/fake_line.dart';
import 'package:kasaphone/voice/duplex.dart';
import 'package:kasaphone/voice/gateway.dart';

List<Int16List> said(String who, int n) =>
    [for (var i = 1; i <= n; i++) wavPcm(File('test/fixtures/duplex/$who$i.wav').readAsBytesSync()).$2];

Future<CallSession> call(FakeLine line, DuplexVoice duplex,
    {required bool incoming, required bool ownerLine, String brief = '', required int replies, bool dropAudio = false}) async {
  final s = CallSession(
      kit: line, voice: VoiceGateway(), number: '0000', brief: brief, incoming: incoming, duplex: duplex, ownerLine: ownerLine);
  s.lines.listen((l) => stdout.writeln('${l.who.name}: ${l.text}'));
  final done = s.run();
  final until = DateTime.now().add(const Duration(seconds: 100));
  // 나쵸가 [replies] 번 말하고 가짜 상대가 대사를 다 한 뒤 조금 더 듣고 끊는다
  while (s.phase != CallPhase.ended && DateTime.now().isBefore(until)) {
    await Future.delayed(const Duration(milliseconds: 300));
    if (s.transcript.where((l) => l.who == Who.me).length >= replies) break;
  }
  if (dropAudio) line.dropAudio();
  await Future.delayed(const Duration(seconds: 4));
  s.end();
  await done;
  return s;
}

void main() {
  final duplex = DuplexVoice();
  tearDownAll(duplex.close);

  test('주인과 하는 통화 — 아는 일정을 묻고 대답을 듣는다', () async {
    final line = FakeLine(said('owner', 3), rate: 16000, lineRate: 16000);
    final s = await call(line, duplex,
        incoming: false, ownerLine: true, brief: '오늘 오후 세 시에 치과 예약이 있음', replies: 3, dropAudio: true);
    line.close();
    expect(line.reopened, 1, reason: '통화 도중에 소리 길만 닫히면 다시 열어야 한다');
    expect(s.transcript.map((l) => l.text), contains(startsWith('통화 소리 길이 닫혔다')));
    final them = s.transcript.where((l) => l.who == Who.them).map((l) => l.text).join(' ');
    final mine = s.transcript.where((l) => l.who == Who.me).map((l) => l.text).join(' ');
    expect(them, contains('치과'), reason: '엔진이 받아쓴 상대 말이 통화 줄로 와야 한다');
    expect(mine, contains('세 시'), reason: '프롬프트로 준 일정을 대답해야 한다');
    expect(CallSession.discloses(mine), isFalse, reason: '주인과 하는 통화엔 녹음 안내를 틀지 않는다');
    expect(line.received.length, greaterThan(16000 * 3), reason: '나쵸 목소리가 3초 이상 회선으로 나가야 한다');
    expect(File(s.recordingPath).existsSync(), isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('거는 전화 — 용건의 답을 들으면 끊어도 되는지 묻고, 대답을 듣고, 인사하고 스스로 끊는다', () async {
    final line = FakeLine(said('callee', 4), rate: 16000, lineRate: 16000);
    final s = CallSession(
        kit: line,
        voice: VoiceGateway(),
        number: '0000',
        name: '예시 연락처',
        brief: '지금 어디 있는지, 뭐 하고 있는지 물어보기\n사용자가 상대의 위치와 현재 할 일을 궁금해함',
        duplex: duplex);
    s.lines.listen((l) => stdout.writeln('${l.who.name}: ${l.text}'));
    // 시험이 끊지 않는다 — 감독이 끝내야 한다
    await s.run().timeout(const Duration(seconds: 120), onTimeout: s.end);
    line.close();
    final mine = s.transcript.where((l) => l.who == Who.me).map((l) => l.text).toList();
    expect(mine.join(' '), contains('어디'), reason: '용건을 말해야 한다');
    expect(s.transcript.where((l) => l.who == Who.system).map((l) => l.text), contains(startsWith('용건이 끝나 마무리한다')));
    expect(mine, contains(CallSession.duplexAskEnd('사용자')), reason: '끊어도 되는지 물어야 한다');
    expect(mine.last, CallSession.duplexBye, reason: '「네, 들어가세요」를 듣고 인사로 끝내야 한다');
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('걸려 온 전화 — 녹음 안내를 먼저 틀고 엔진이 이어 받는다', () async {
    final line = FakeLine(said('caller', 4), rate: 16000, lineRate: 16000);
    final s = await call(line, duplex, incoming: true, ownerLine: false, brief: '택배는 문 앞에 두면 된다고 함', replies: 4);
    line.close();
    final mine = s.transcript.where((l) => l.who == Who.me).map((l) => l.text).toList();
    expect(CallSession.discloses(mine.first), isTrue, reason: '첫 마디에 AI 비서·녹음 안내가 있어야 한다');
    // 대답 글은 통화마다 다르다(맡겨 둔 「문 앞」을 세 번에 두 번쯤 전한다) — 여기선 안내 뒤에 엔진이 이어 받아 대답했는지만 본다
    expect(mine.length, greaterThan(1), reason: '안내 뒤에 엔진이 대답해야 한다');
    expect(s.transcript.where((l) => l.who == Who.them).map((l) => l.text).join(' '), contains('택배'));
    expect(line.gaps, 0, reason: '나쵸 목소리가 말 도중에 끊기면 안 된다');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
