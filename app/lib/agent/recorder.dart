import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../voice/resample.dart';

/// 통화 소리를 두 줄(왼쪽 상대, 오른쪽 우리)로 모아 끝나면 16kHz 스테레오 WAV 로 쓴다. 두 줄 다 통화 시작부터의 시간으로
/// 자리를 잡는다 — 상대 소리는 폰 시계로 끊김 없이 오니(빠진 틀은 메워서) 받은 양으로 잇고, 우리 소리는 키트가 그걸 틀
/// 시각(보낸 시각 + 키트 완충에 앞서 있던 양)에 놓는다.
class CallRecorder {
  static const rate = 16000;
  final _them = _Track(), _me = _Track();
  final _clock = Stopwatch()..start();
  int? _themAt, _meAt;
  Resampler? _meUp;
  int _meRate = rate;

  int get _now => (_clock.elapsedMicroseconds * rate / 1e6).round();

  bool get isEmpty => _them.length == 0 && _me.length == 0;

  /// 상대 소리(16kHz)
  void them(Int16List pcm) {
    final at = _themAt ??= _now;
    _them.put(at, pcm);
    _themAt = at + pcm.length;
  }

  /// 키트로 보낸 우리 소리 — [kitRate] 빠르기, 키트 완충에 [queued] 표본(kitRate)이 앞서 있었다
  void me(Int16List pcm, int kitRate, double queued) {
    if (kitRate != _meRate) {
      _meRate = kitRate;
      _meUp = kitRate == rate ? null : Resampler(kitRate, rate);
    }
    final p = _meUp?.process(pcm) ?? pcm;
    // 말하는 동안엔 앞 조각 바로 뒤에 잇는다 — 조각마다 시계로 자리를 다시 잡으면 반올림으로 한 표본씩 비거나 겹쳐
    // 10ms 마다 「틱」 소리가 났다(지지직). 키트도 받은 조각을 빈틈없이 이어 튼다. 0.1초 넘게 어긋나면(쉼·바닥남 뒤) 시계 자리로
    final target = _now + (queued * rate / kitRate).round();
    final at = _meAt != null && (target - _meAt!).abs() < rate ~/ 10 ? _meAt! : target;
    _me.put(at, p);
    _meAt = at + p.length;
  }

  Future<void> save(File f) async {
    final n = max(_them.length, _me.length);
    final b = ByteData(44 + n * 4);
    void text(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        b.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    b.setUint32(4, 36 + n * 4, Endian.little);
    text(8, 'WAVE');
    text(12, 'fmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little);
    b.setUint16(22, 2, Endian.little);
    b.setUint32(24, rate, Endian.little);
    b.setUint32(28, rate * 4, Endian.little);
    b.setUint16(32, 4, Endian.little);
    b.setUint16(34, 16, Endian.little);
    text(36, 'data');
    b.setUint32(40, n * 4, Endian.little);
    for (var i = 0; i < n; i++) {
      b.setInt16(44 + i * 4, _them[i], Endian.little);
      b.setInt16(46 + i * 4, _me[i], Endian.little);
    }
    await f.writeAsBytes(b.buffer.asUint8List());
  }
}

class _Track {
  var _buf = Int16List(CallRecorder.rate * 60);
  int length = 0;

  void put(int at, Int16List pcm) {
    final end = at + pcm.length;
    if (end > _buf.length) {
      _buf = Int16List(max(end, _buf.length * 2))..setRange(0, length, _buf);
    }
    _buf.setRange(at, end, pcm);
    if (end > length) length = end;
  }

  int operator [](int i) => i < length ? _buf[i] : 0;
}
