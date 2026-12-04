// 키트 없이 통화 한 통을 끝까지: 가짜 상대 대사 → 음성 서버 귀 → 빠른 모델 대답 → 나쵸 목소리 → 가짜 회선. 시험은 세션 자리에서
// follow 로 지켜본다. 진짜 음성 서버 관문과 OpenGateway 를 쓰니 사무실 랜(또는 넷버드)에서만 돈다:
//   flutter test test/simulated_call_test.dart --run-skipped --tags dgx
// 나쵸 목소리 서버가 내려가 있으면 관문이 켠다(46GB) — 음성 서버 에서 다른 일이 우선일 땐 돌리지 않는다
@Tags(['dgx'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';
import 'package:kasaphone/kit/fake_line.dart';
import 'package:kasaphone/voice/gateway.dart';

Int16List readWav8k(String path) {
  final b = File(path).readAsBytesSync();
  // RIFF 머리 뒤 「data」 덩이를 찾는다 — say 가 만든 WAV 는 앞에 다른 덩이가 붙기도 한다
  var i = 12;
  while (i + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(i, i + 4));
    final size = ByteData.sublistView(b, i + 4, i + 8).getUint32(0, Endian.little);
    if (id == 'data') {
      return Int16List.fromList(Int16List.view(Uint8List.fromList(b.sublist(i + 8, i + 8 + size)).buffer));
    }
    i += 8 + size + (size & 1);
  }
  throw StateError('data 덩이 없음: $path');
}

void main() {
  for (final rate in [8000, 16000]) {
    test('빠른 모델이 대답하고 세션이 지켜보는 통화 한 통(${rate == 16000 ? '광대역 mSBC' : '협대역'})', () async {
      final line = FakeLine(
        [for (var i = 1; i <= 4; i++) readWav8k('test/fixtures/them$i.wav')],
        lossWhileSending: 0.06,
        rate: rate,
      );
      final voice = VoiceGateway();
      final s = CallSession(kit: line, voice: voice, number: '0000', brief: '페어플레이에 후드 샘플 한 벌 제작이 되는지 여쭙는다. 품번 SAMPLE-01.');
      s.lines.listen((l) => stdout.writeln('${l.who.name}${l.tag == null ? '' : '/${l.tag}'}: ${l.text}'));
      final done = s.run();
      while (s.phase != CallPhase.talking) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      // 세션 자리: 지켜보다가, 대답 두 번이 나가면 지시를 일러 두고 한 번 더 들은 뒤 끊는다
      final seen = <CallLine>[];
      while (s.transcript.where((l) => l.who == Who.me).length < 2 && s.phase != CallPhase.ended) {
        seen.addAll(await s.follow(const Duration(seconds: 5)) ?? []);
      }
      s.hint('이번 통화는 시험이니 고맙다고 하고 마친다.');
      final until = DateTime.now().add(const Duration(seconds: 25));
      while (s.transcript.where((l) => l.who == Who.me).length < 3 && s.phase != CallPhase.ended && DateTime.now().isBefore(until)) {
        seen.addAll(await s.follow(const Duration(seconds: 5)) ?? []);
      }
      s.end();
      await done;
      seen.addAll(await s.follow(Duration.zero) ?? []);
      voice.close();
      line.close();

      expect(seen.length, s.transcript.length, reason: '세션이 통화 줄을 빠짐없이 한 번씩 받아야 한다');
      // 받아쓰기가 「페어플레이」를 「페이어플레이」로 듣기도 한다 — 이름으로 본다
      expect(s.transcript.any((l) => l.who == Who.them && l.text.contains('예시 연락처')), isTrue);
      expect(s.transcript.where((l) => l.text.startsWith('대답 ') && l.text.endsWith('ms')), isNotEmpty, reason: '빠른 모델이 대답해야 한다');
      final mine = s.transcript.where((l) => l.who == Who.me).map((l) => l.text).toList();
      expect(CallSession.discloses(mine.first), isTrue, reason: '첫 마디에 AI 비서·녹음 안내가 있어야 한다');
      final them = s.transcript.where((l) => l.who == Who.them).map((l) => l.text).toList();
      expect(them.toSet().length, them.length, reason: '같은 상대 말을 두 번 받으면 안 된다');
      if (rate == 16000) expect(s.transcript.any((l) => l.text.contains('광대역')), isTrue);
      expect(line.received.length, greaterThan(rate), reason: '나쵸 목소리가 1초 이상 회선으로 나가야 한다');
      final peak = line.received.fold<int>(0, (m, v) => v.abs() > m ? v.abs() : m);
      // 협대역은 꼭대기가 -8dBFS 를 넘으면 핸즈프리 CVSD 에서 지지직거린다. 광대역은 -2dBFS 까지
      expect(peak, lessThan(rate == 16000 ? 26000 : 13000));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
