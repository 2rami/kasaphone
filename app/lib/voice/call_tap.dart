import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'resample.dart';

/// 통화를 사람이 같이 듣는 귀 — 상대 소리와 우리 소리를 한 줄(모노, 오른쪽 이어폰 하나로도 다 들리게)로 섞어 맥 스피커로
/// 틀고, 두 쪽 소리 크기를 화면 막대에 준다.
///
/// 상대 소리는 폰 시계로 빈틈없이 오니(빠진 틀은 메워서) 그것을 박자로 삼아, 온 만큼 우리 소리를 꺼내 더한다. 우리 소리는
/// 키트 완충을 0.5초 앞서 채우며 오는데, 같은 양을 상대 박자로 꺼내면 이 줄에도 그만큼 쌓여 상대가 듣는 때와 맞는다.
class CallTap {
  static const rate = 16000;

  /// 최근 소리 크기(0~1, -60~0dBFS). 화면이 막대로 그린다
  final themLevel = ValueNotifier<double>(0), meLevel = ValueNotifier<double>(0);

  /// 듣는 소리 크기 배수(0~2)
  double volume = 1;

  final _me = ListQueue<int>();
  Resampler? _meUp;
  int _meRate = rate;
  Process? _player;
  final _meters = <ValueNotifier<double>, (Stopwatch, double)>{};

  bool get playing => _player != null;

  @visibleForTesting
  int get queued => _me.length;

  /// 파인더에서 띄우면 PATH 에 홈브루가 없다
  static String get sox =>
      ['/opt/homebrew/bin/sox', '/usr/local/bin/sox'].firstWhere((p) => File(p).existsSync(), orElse: () => 'sox');

  Future<void> play(bool on) async {
    if (on == playing) return;
    if (!on) {
      _player?.kill();
      _player = null;
      return;
    }
    try {
      // --buffer 640: 20ms 씩 넘긴다. 기본(8KB = 0.26초)이면 그만큼 늦게 들린다
      final p = await Process.start(sox, [
        '-q', '--buffer', '640', '-t', 'raw', '-r', '$rate', '-e', 'signed-integer', '-b', '16', '-c', '1', '-', '-d',
      ]);
      _player = p;
      unawaited(p.exitCode.then((_) {
        if (identical(_player, p)) _player = null;
      }));
      unawaited(p.stdin.done.catchError((_) {}));
    } catch (_) {
      _player = null;
    }
  }

  /// 키트로 보낸 우리 소리([kitRate])
  void me(Int16List pcm, int kitRate) {
    if (kitRate != _meRate) {
      _meRate = kitRate;
      _meUp = kitRate == rate ? null : Resampler(kitRate, rate);
    }
    _me.addAll(_meUp?.process(pcm) ?? pcm);
    // 완충(0.5초)보다 한참 쌓이면 상대 소리가 끊겨 박자가 멈춘 것이다 — 오래된 것부터 버려 늦게 들리지 않게
    while (_me.length > rate * 3 ~/ 2) {
      _me.removeFirst();
    }
  }

  /// 상대 소리(16kHz) — 이만큼 우리 소리를 꺼내 섞어 튼다
  void them(Int16List pcm) {
    final mine = Int16List(pcm.length);
    for (var i = 0; i < mine.length && _me.isNotEmpty; i++) {
      mine[i] = _me.removeFirst();
    }
    meter(themLevel, pcm);
    meter(meLevel, mine);
    final p = _player;
    if (p == null) return;
    p.stdin.add(mix(pcm, mine, volume).buffer.asUint8List());
  }

  static Int16List mix(Int16List a, Int16List b, double volume) {
    final out = Int16List(a.length);
    for (var i = 0; i < a.length; i++) {
      out[i] = ((a[i] + (i < b.length ? b[i] : 0)) * volume).round().clamp(-32768, 32767);
    }
    return out;
  }

  /// 소리 크기를 막대 값으로 — 틀마다(7.5ms) 화면을 다시 그리지 않게 40ms 동안 가장 큰 값을 모아 한 번 넘긴다
  void meter(ValueNotifier<double> n, Int16List pcm) {
    final (clock, peak) = _meters[n] ?? (Stopwatch()..start(), 0.0);
    final v = max(peak, level(pcm));
    if (clock.elapsedMilliseconds < 40) {
      _meters[n] = (clock, v);
      return;
    }
    // 내려갈 땐 천천히 — 말 사이 짧은 쉼마다 막대가 바닥까지 떨어지면 깜빡거려 보인다
    n.value = max(v, n.value - 0.08);
    _meters[n] = (Stopwatch()..start(), 0.0);
  }

  static double level(Int16List pcm) {
    if (pcm.isEmpty) return 0;
    var sum = 0.0;
    for (final s in pcm) {
      sum += s * s;
    }
    final rms = sqrt(sum / pcm.length);
    if (rms < 1) return 0;
    final db = 20 * log(rms / 32768) / ln10;
    return ((db + 60) / 60).clamp(0.0, 1.0);
  }

  void close() {
    _player?.kill();
    _player = null;
    _me.clear();
    themLevel.value = meLevel.value = 0;
  }
}
