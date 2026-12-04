import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/agent/recorder.dart';

void main() {
  test('상대는 왼쪽, 우리는 키트가 틀 시각에 오른쪽으로 들어간다', () async {
    final r = CallRecorder();
    r.them(Int16List.fromList(List.filled(1600, 1000)));
    // 키트 완충에 8kHz 표본 4000개(0.5초)가 앞서 있었다 → 16kHz 줄의 0.5초 뒤쯤에 놓인다
    r.me(Int16List.fromList(List.filled(800, 2000)), 8000, 4000);
    final f = File('${Directory.systemTemp.createTempSync('rec').path}/a.wav');
    await r.save(f);
    final b = ByteData.sublistView(f.readAsBytesSync());
    expect(String.fromCharCodes(f.readAsBytesSync().sublist(0, 4)), 'RIFF');
    expect(b.getUint16(22, Endian.little), 2);
    expect(b.getUint32(24, Endian.little), 16000);
    int left(int i) => b.getInt16(44 + i * 4, Endian.little);
    int right(int i) => b.getInt16(46 + i * 4, Endian.little);
    final n = (b.lengthInBytes - 44) ~/ 4;
    final firstThem = List.generate(n, left).indexWhere((v) => v != 0);
    final firstMe = List.generate(n, right).indexWhere((v) => v != 0);
    expect(left(firstThem), 1000);
    expect(right(firstThem), 0);
    // 만든 직후라 둘 다 시작 몇 ms 안 — 우리 소리는 거기서 0.5초(8000표본) 뒤
    expect(firstMe - firstThem, inInclusiveRange(7900, 8300));
  });

  test('말하는 동안 조각은 시계가 조금 흔들려도 빈칸 없이 이어진다', () async {
    final r = CallRecorder();
    // 앱 펌프처럼: 키트 완충 어림은 흐른 시간만큼 줄고 보낸 만큼 는다. 반올림·타이머로 ±1~2 표본 흔들린다
    final clock = Stopwatch()..start();
    for (var k = 0; k < 50; k++) {
      final queued = 8000.0 + k * 160 - clock.elapsedMicroseconds * 16000 / 1e6 + (k % 3) - 1;
      r.me(Int16List.fromList(List.filled(160, 3000)), 16000, queued);
      await Future.delayed(const Duration(milliseconds: 10));
    }
    final f = File('${Directory.systemTemp.createTempSync('rec').path}/b.wav');
    await r.save(f);
    final b = ByteData.sublistView(f.readAsBytesSync());
    final n = (b.lengthInBytes - 44) ~/ 4;
    final right = List.generate(n, (i) => b.getInt16(46 + i * 4, Endian.little));
    final first = right.indexWhere((v) => v != 0), last = right.lastIndexWhere((v) => v != 0);
    expect(right.sublist(first, last + 1).where((v) => v == 0), isEmpty);
    expect(last - first + 1, 50 * 160);
  });
}
