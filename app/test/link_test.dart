import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/kit/link.dart';

void main() {
  test('보낸 틀을 그대로 되읽는다', () {
    final d = FrameDecoder();
    final f = d.feed(encodeCommand('dial 01000000333'));
    expect(f.single.type, FrameType.command);
    expect(f.single.text, 'dial 01000000333');
  });

  test('앞의 부트 글과 조각난 도착을 견딘다', () {
    final bytes = [
      ...'ets Jun  8 2016 rst:0x1'.codeUnits,
      ...encodeFrame(FrameType.event, 'conn 2 aa:bb'.codeUnits),
      ...encodeFrame(FrameType.audio, Uint8List(120)),
    ];
    final d = FrameDecoder();
    final got = <Frame>[];
    for (var i = 0; i < bytes.length; i += 7) {
      got.addAll(d.feed(bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7)));
    }
    expect(got.map((f) => f.type), [FrameType.event, FrameType.audio]);
    expect(KitEvent.parse(got.first.text).name, 'conn');
    expect(got.last.payload.length, 120);
  });

  test('검사합이 틀린 틀은 버리고 다음 틀을 찾는다', () {
    final bad = encodeCommand('hangup');
    bad[bad.length - 1] ^= 0xff;
    final d = FrameDecoder();
    final f = d.feed([...bad, ...encodeCommand('status')]);
    expect(f.single.text, 'status');
    expect(d.dropped, greaterThan(0));
  });

  test('μ-law 는 크기를 반으로 줄이고 소리는 거의 그대로다', () {
    final pcm = Int16List.fromList([0, 1, -1, 100, -100, 1000, -1000, 8000, -8000, 32767, -32768]);
    final u = ulawEncode(pcm);
    expect(u.length, pcm.length);
    final back = ulawDecode(u);
    for (var i = 0; i < pcm.length; i++) {
      // μ-law 오차는 값의 약 3% 이내(작은 값은 ±8)
      expect((back[i] - pcm[i]).abs(), lessThanOrEqualTo(pcm[i].abs() * 0.04 + 8), reason: '${pcm[i]} → ${back[i]}');
    }
    // 표준 표 몇 개: 0 → 0xFF, 침묵 바이트 0xFF → 0
    expect(u[0], 0xFF);
    expect(ulawDecode([0xFF]).single, 0);
    expect(ulawDecode([0x7F]).single, 0);
    expect(ulawDecode([0x00]).single, -32124);
    expect(ulawDecode([0x80]).single, 32124);
  });

  test('빠진 소리 틀 자리를 앞 소리를 이어 줄이며 메운다', () {
    final c = Concealer();
    Int16List f(int v) => Int16List.fromList(List.filled(60, v));
    expect(c.take(254, f(1000)).length, 1);
    final got = c.take(1, f(2000)); // 255·0 이 빠졌다(순번은 한 바이트로 돈다)
    expect(got.length, 3);
    expect(got.every((t) => t.length == 60), isTrue);
    expect(got[0].first, 1000);
    expect(got[1].first, 600);
    expect(got[2].first, 360); // 진짜 틀 머리는 이어 만든 소리에서 넘어온다
    expect(got[2].last, 2000);
    expect(c.lost, 2);
    expect(c.take(2, f(3000)).length, 1);
  });

  test('메운 자리 이음매에서 파형이 끊기지 않는다', () {
    // 200Hz(주기 80샘플)는 120샘플 틀과 어긋나, 앞 틀을 통째로 되풀이하면 경계에서 파형이 뒤집혀 2차 차분이 1005 까지 튄다
    const n = 120;
    final wave = [for (var i = 0; i < n * 20; i++) (8000 * math.sin(2 * math.pi * 200 * i / 16000)).round()];
    final c = Concealer();
    final out = <int>[];
    for (var k = 0; k < 20; k++) {
      if (k == 10 || k == 11) continue;
      for (final t in c.take(k, Int16List.fromList(wave.sublist(k * n, (k + 1) * n)))) {
        out.addAll(t);
      }
    }
    expect(out.length, wave.length);
    var d2 = 0;
    for (var i = 1; i < out.length - 1; i++) {
      d2 = math.max(d2, (out[i + 1] - 2 * out[i] + out[i - 1]).abs());
    }
    expect(d2, lessThan(300));
  });
}
