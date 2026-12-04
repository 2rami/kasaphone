import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/voice/call_tap.dart';
import 'package:kasaphone/voice/owner_mic.dart';

Int16List tone(int n, double dbfs, {int rate = 16000, double hz = 300}) {
  final a = 32768 * pow(10, dbfs / 20) * sqrt2;
  return Int16List.fromList([for (var i = 0; i < n; i++) (a * sin(2 * pi * hz * i / rate)).round()]);
}

Int16List noise(int n, double dbfs, Random rng) {
  final a = 32768 * pow(10, dbfs / 20) * sqrt(3);
  return Int16List.fromList([for (var i = 0; i < n; i++) ((rng.nextDouble() * 2 - 1) * a).round()]);
}

void main() {
  test('듣는 귀는 상대 소리가 온 만큼 우리 소리를 꺼내 섞는다', () {
    final t = CallTap();
    t.me(Int16List.fromList([100, 200, 300]), 16000);
    // 상대 틀 둘(2표본씩) — 우리 소리는 앞에서부터 순서대로 꺼내지고, 모자라면 0
    expect(CallTap.mix(Int16List.fromList([1, 1]), Int16List.fromList([100, 200]), 1), [101, 201]);
    expect(CallTap.mix(Int16List.fromList([30000, -30000]), Int16List.fromList([10000, -10000]), 1), [32767, -32768]);
    expect(CallTap.mix(Int16List.fromList([100, 100]), Int16List(0), 0.5), [50, 50]);
    t.them(Int16List.fromList([1, 1]));
    t.them(Int16List.fromList([1, 1]));
    t.close();
  });

  test('협대역 우리 소리는 16kHz 로 올려 넣고, 1.5초 넘게 쌓이면 오래된 것부터 버린다', () {
    final t = CallTap();
    t.me(tone(8000, -20, rate: 8000), 8000);
    expect(t.queued, closeTo(16000, 100)); // 다상 필터가 반폭만큼 쥐고 있다
    t.me(tone(16000, -20, rate: 8000), 8000);
    expect(t.queued, 24000);
    t.them(Int16List(16000));
    expect(t.queued, 8000);
    t.close();
  });

  test('소리 크기 막대는 -60~0dBFS 를 0~1 로', () {
    expect(CallTap.level(tone(1600, -20)), closeTo(40 / 60, 0.02));
    expect(CallTap.level(tone(1600, -70)), 0);
    expect(CallTap.level(Int16List(1600)), 0);
  });

  test('말 덩이는 쉼으로 자르고, 짧은 소리는 버리고, 앞 0.2초를 붙인다', () {
    final rng = Random(1);
    final cut = Segmenter();
    final out = <Int16List>[];
    void feed(Int16List x) {
      for (var i = 0; i < x.length; i += 320) {
        out.addAll(cut.feed(Int16List.sublistView(x, i, min(i + 320, x.length))));
      }
    }

    feed(noise(16000, -50, rng)); // 바닥 소음 1초
    feed(tone(1600, -20)); // 0.1초 딸깍 — 말이 아니다
    feed(noise(16000, -50, rng));
    expect(out, isEmpty);
    feed(tone(16000, -22)); // 1초 말
    feed(noise(16000, -50, rng)); // 쉼 1초
    expect(out, hasLength(1));
    // 앞 0.2초 + 말 1초 + 끝을 알기까지 0.8초 남짓
    expect(out.single.length / 16000, inInclusiveRange(1.9, 2.1));
    feed(tone(8000, -22));
    expect(cut.flush()!.length / 16000, greaterThan(0.6));
    expect(cut.flush(), isNull);
  });
}
