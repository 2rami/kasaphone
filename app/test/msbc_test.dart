import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasaphone/voice/msbc.dart';

// 픽스처: 나쵸 목소리 0.6초(16kHz)와 그것을 ffmpeg(-c:a sbc -msbc 1)로 지은 틀, ffmpeg 이 그 틀을 푼 소리
Int16List raw(String name) => Int16List.view(Uint8List.fromList(File('test/fixtures/$name').readAsBytesSync()).buffer);

double segSnr(Int16List ref, Int16List got, int delay) {
  final s = <double>[];
  for (var i = 0; i + 320 + delay <= got.length && i + 320 <= ref.length; i += 320) {
    var e = 0.0, n = 0.0;
    for (var k = 0; k < 320; k++) {
      final r = ref[i + k].toDouble();
      e += r * r;
      n += pow(r - got[i + k + delay], 2);
    }
    if (e / 320 < pow(32768 * pow(10, -45 / 20), 2)) continue;
    s.add(10 * log(e / (n + 1)) / ln10);
  }
  return s.reduce((a, b) => a + b) / s.length;
}

void main() {
  test('ffmpeg 이 지은 틀을 ffmpeg 처럼 푼다', () {
    final frames = File('test/fixtures/msbc_ff.msbc').readAsBytesSync();
    final ref = raw('msbc_ffdec.raw');
    final d = MsbcDecoder();
    var worst = 0;
    for (var f = 0; f * msbcFrameBytes < frames.length; f++) {
      final pcm = d.decode(Uint8List.sublistView(frames, f * msbcFrameBytes, (f + 1) * msbcFrameBytes))!;
      for (var i = 0; i < msbcFrameSamples; i++) {
        worst = max(worst, (pcm[i] - ref[f * msbcFrameSamples + i]).abs());
      }
    }
    expect(worst, lessThanOrEqualTo(4));
  });

  test('지은 틀을 다시 풀면 원음과 36dB 안팎', () {
    final pcm = raw('msbc_in.raw');
    final e = MsbcEncoder(), d = MsbcDecoder();
    final out = <int>[];
    for (var at = 0; at + msbcFrameSamples <= pcm.length; at += msbcFrameSamples) {
      final frame = e.encode(Int16List.sublistView(pcm, at, at + msbcFrameSamples));
      expect(frame.length, msbcFrameBytes);
      out.addAll(d.decode(frame)!); // CRC 가 틀리면 null 이라 여기서 터진다
    }
    // 분석·합성 필터가 73표본 늦춘다(ffmpeg 도 같다)
    expect(segSnr(pcm, Int16List.fromList(out), 73), greaterThan(33));
  });

  test('조용한 틀은 BlueZ·PipeWire 가 쓰는 mSBC 무음 틀과 같다', () {
    final f = MsbcEncoder().encode(Int16List(msbcFrameSamples));
    expect(f.sublist(0, 12), [0xad, 0x00, 0x00, 0xc5, 0x00, 0x00, 0x00, 0x00, 0x77, 0x6d, 0xb6, 0xdd]);
    expect(f.last, 0x6c);
  });

  test('틀이 깨지면 null', () {
    final f = MsbcEncoder().encode(Int16List(msbcFrameSamples));
    f[5] ^= 0x10; // 배율 칸 — CRC 가 잡는다
    expect(MsbcDecoder().decode(f), isNull);
  });

  test('1초를 짓고 푸는 데 0.1초 안', () {
    final pcm = Int16List(16000);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = (8000 * sin(i * 0.07)).round();
    }
    final e = MsbcEncoder(), d = MsbcDecoder();
    final sw = Stopwatch()..start();
    for (var at = 0; at + msbcFrameSamples <= pcm.length; at += msbcFrameSamples) {
      d.decode(e.encode(Int16List.sublistView(pcm, at, at + msbcFrameSamples)));
    }
    expect(sw.elapsedMilliseconds, lessThan(100));
  });
}
