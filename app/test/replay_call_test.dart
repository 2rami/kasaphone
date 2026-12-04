// 사람과 한 통화의 상대 쪽 소리(녹음 왼쪽)를 원래 시간 그대로 가짜 회선에 흘려, 지금 판이 같은 상황(끼어듦·웃음·옆 사람 말)에
// 어떻게 대처하는지 본다. 개인 통화라 녹음은 레포에 두지 않고 경로로만 받는다. 진짜 음성 서버 관문과 OpenGateway 를 쓴다:
//   REPLAY_WAV=통화.wav REPLAY_FROM=받은_초 REPLAY_BRIEF='용건' [REPLAY_NAME=상대이름] flutter test test/replay_call_test.dart --run-skipped --tags dgx
@Tags(['dgx'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/call_session.dart';
import 'package:kasaphone/kit/fake_line.dart';
import 'package:kasaphone/voice/gateway.dart';

/// 통화 녹음(16kHz 스테레오, 왼쪽 상대)의 왼쪽을 [fromSec] 초부터
Int16List theirSide(String path, double fromSec) {
  final b = File(path).readAsBytesSync();
  var i = 12;
  while (i + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(i, i + 4));
    final size = ByteData.sublistView(b, i + 4, i + 8).getUint32(0, Endian.little);
    if (id == 'data') {
      final st = Int16List.view(Uint8List.fromList(b.sublist(i + 8, i + 8 + size)).buffer);
      final from = (fromSec * 16000).round();
      return Int16List.fromList([for (var k = from * 2; k < st.length; k += 2) st[k]]);
    }
    i += 8 + size + (size & 1);
  }
  throw StateError('data 덩이 없음: $path');
}

void main() {
  final path = Platform.environment['REPLAY_WAV'];
  test('녹음한 상대 소리로 다시 통화', () async {
    final them = theirSide(path!, double.parse(Platform.environment['REPLAY_FROM'] ?? '0'));
    final line = FakeLine([them], rate: 16000, lineRate: 16000, answerAfter: const Duration(milliseconds: 500));
    final voice = VoiceGateway();
    final s = CallSession(
        kit: line, voice: voice, number: 'replay', brief: Platform.environment['REPLAY_BRIEF'] ?? '시험 통화', name: Platform.environment['REPLAY_NAME']);
    final t0 = DateTime.now();
    s.lines.listen((l) {
      final t = (l.at.difference(t0).inMilliseconds / 1000).toStringAsFixed(1).padLeft(5);
      final a = l.about;
      final note = [
        if (a['kind'] == 'interrupt') '끼어듦',
        if (a['speaker'] != null) '화자 ${a['speaker']}',
        if (a['said'] != null) '들린 데 「${a['said']}」',
      ];
      stdout.writeln('$t ${l.tag ?? l.who.name}: ${l.text}${note.isEmpty ? '' : ' (${note.join(', ')})'}');
    });
    final done = s.run();
    await Future.delayed(Duration(milliseconds: 500 + them.length * 1000 ~/ 16000 + 6000));
    s.end();
    await done;
    voice.close();
    line.close();
    expect(s.transcript.where((l) => l.who == Who.me), isNotEmpty);
  }, skip: path == null ? 'REPLAY_WAV 없음' : false, timeout: const Timeout(Duration(minutes: 4)));
}
