import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/voice/resample.dart';

Int16List tone(double f, int rate, int n) => Int16List.fromList([for (var i = 0; i < n; i++) (8000 * sin(2 * pi * f * i / rate)).round()]);

double db(Int16List y) {
  final mid = Int16List.sublistView(y, y.length ~/ 4, y.length * 3 ~/ 4);
  final r = sqrt(mid.fold<double>(0, (a, v) => a + v * v) / mid.length);
  return 20 * log(max(r, 1e-3) / (8000 / sqrt2)) / ln10;
}

Int16List run(Resampler r, Int16List x, int chunk) {
  final out = <int>[];
  for (var i = 0; i < x.length; i += chunk) {
    out.addAll(r.process(Int16List.sublistView(x, i, min(x.length, i + chunk))));
  }
  return Int16List.fromList(out);
}

void main() {
  test('나쵸 목소리를 전화로 내릴 때 대역 안은 그대로, 밖은 접혀 들어오지 않는다', () {
    for (final f in [300.0, 1000.0, 3000.0]) {
      expect(db(run(Resampler(44100, 8000), tone(f, 44100, 44100), 4410)), closeTo(0, 1), reason: '$f Hz');
    }
    // 5k·6k·9k 는 8kHz 에서 3k·2k·1k 로 접힌다 — 옛 이동 평균은 -8~-16dB 로 새어 들어왔다
    for (final f in [4500.0, 5000.0, 6000.0, 9000.0]) {
      expect(db(run(Resampler(44100, 8000), tone(f, 44100, 44100), 4410)), lessThan(-50), reason: '$f Hz');
    }
  });

  test('조각으로 나눠 넣어도 한 번에 넣은 것과 같다', () {
    final x = tone(1234, 44100, 20000);
    final whole = run(Resampler(44100, 8000), x, x.length);
    final pieces = run(Resampler(44100, 8000), x, 333);
    expect(pieces.length, whole.length);
    expect(pieces, whole);
  });

  test('통화 소리를 귀(16kHz)로 올릴 때 말소리는 그대로다', () {
    final y = run(Resampler(8000, 16000), tone(1000, 8000, 8000), 60);
    expect(y.length, closeTo(16000, 200));
    expect(db(y), closeTo(0, 1));
  });

  test('실시간보다 넉넉히 빠르다', () {
    final r = Resampler(44100, 8000);
    final x = tone(1000, 44100, 44100 * 5);
    final sw = Stopwatch()..start();
    run(r, x, 4096);
    // 5초 분량을 0.5초 안에 — 통화 중 UI 를 막지 않게
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('미리 구운 6초짜리를 한꺼번에 바꿔도 금방이다', () {
    // 구운 안내는 한 덩이로 온다 — 옛 판은 44.1→16kHz 에 2.4초 걸려 말을 그만큼 늦게 시작했다
    final r = Resampler(44100, 16000);
    final x = tone(1000, 44100, 44100 * 6);
    final sw = Stopwatch()..start();
    final y = r.process(x);
    expect(sw.elapsedMilliseconds, lessThan(300));
    expect(y.length, closeTo(16000 * 6, 200));
    expect(db(y), closeTo(0, 1));
  });
}
